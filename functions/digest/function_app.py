"""CGE-AZ pipeline — Stage 5 weekly digest.

Reads the latest POA&M, SAR, and SSP from the WORM reports container, asks an
AI Foundry deployment to describe those artifacts, and writes the prose back to
WORM. The model never sees live Azure APIs, never scores a finding, and never
opens or closes a POA&M item. AI describes, never decides.
"""

import datetime
import json
import logging
import os
import re
import time

import azure.functions as func
from azure.communication.email import EmailClient
from azure.identity import DefaultAzureCredential
from azure.storage.blob import BlobServiceClient
from openai import AzureOpenAI

app = func.FunctionApp()

SYSTEM_PROMPT = """You write a weekly GRC digest for a CISO.
Use only the report text you are given. Do not invent findings, scores, dates,
or resource IDs. Do not recommend closing, accepting, or remediating a finding.
Do not change severity or priority. Quote the collection run IDs from the
reports. If a report is missing, say so. Write 4 short sections: posture,
open weaknesses, federal artifacts, and what a human should read next."""


def _blobs():
    credential = DefaultAzureCredential()
    service = BlobServiceClient(
        account_url=os.environ["REPORTS_ACCOUNT_URL"], credential=credential
    )
    return service.get_container_client(os.environ["REPORTS_CONTAINER"]), credential


def _latest_blob(container, prefix: str, suffix: str):
    matches = [
        blob.name
        for blob in container.list_blobs(name_starts_with=prefix)
        if blob.name.endswith(suffix)
    ]
    if not matches:
        return None, None
    name = sorted(matches)[-1]
    text = container.download_blob(name).readall().decode("utf-8")
    return name, text


def _clip(text: str, limit: int = 12000) -> str:
    if text is None:
        return "(missing)"
    if len(text) <= limit:
        return text
    return text[:limit] + "\n\n[truncated for the model; the WORM artifact is complete]"


def _run_ids(*texts: str) -> list[str]:
    found = []
    for text in texts:
        if not text:
            continue
        found.extend(
            re.findall(
                r"(?:runId|run_id)[\"'\s:=]+([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})",
                text,
                flags=re.IGNORECASE,
            )
        )
    # Preserve order, drop duplicates.
    seen = set()
    ordered = []
    for item in found:
        if item not in seen:
            seen.add(item)
            ordered.append(item)
    return ordered


def _ask_foundry(credential, payload: str) -> str:
    token = credential.get_token("https://cognitiveservices.azure.com/.default")
    deployment = os.environ["FOUNDRY_DEPLOYMENT"]
    client = AzureOpenAI(
        azure_endpoint=os.environ["FOUNDRY_ENDPOINT"],
        azure_ad_token=token.token,
        api_version=os.environ.get("FOUNDRY_API_VERSION", "2025-04-01-preview"),
    )
    # GPT-5 family rejects temperature and max_tokens; reasoning tokens share the
    # completion budget, so the digest asks for a larger completion window.
    kwargs = {
        "model": deployment,
        "max_completion_tokens": 4000 if deployment.startswith("gpt-5") else 800,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": payload},
        ],
    }
    if deployment.startswith("gpt-5"):
        # Default reasoning can consume the whole completion budget and return
        # empty prose. Low effort leaves tokens for the digest itself.
        kwargs["reasoning_effort"] = "low"
    else:
        kwargs["temperature"] = 0.2
    last_error = None
    for attempt in range(3):
        try:
            response = client.chat.completions.create(**kwargs)
            content = response.choices[0].message.content
            if not content:
                raise RuntimeError("Foundry returned an empty digest")
            return content.strip()
        except Exception as exc:
            last_error = exc
            if "429" not in str(exc) or attempt == 2:
                raise
            logging.warning("Foundry rate limited; retrying digest call")
            time.sleep(20 * (attempt + 1))
    raise last_error


def _send_email(credential, subject: str, body: str) -> dict:
    recipient = os.environ.get("DIGEST_EMAIL_TO", "").strip()
    endpoint = os.environ.get("ACS_ENDPOINT", "").strip()
    sender = os.environ.get("ACS_SENDER", "").strip()
    if not recipient or not endpoint or not sender:
        return {"sent": False, "reason": "email delivery is not configured"}
    client = EmailClient(endpoint, credential)
    poller = client.begin_send(
        {
            "senderAddress": sender,
            "recipients": {"to": [{"address": recipient}]},
            "content": {"subject": subject, "plainText": body},
        }
    )
    result = poller.result()
    return {"sent": True, "status": getattr(result, "status", "Succeeded")}


def generate_digest() -> dict:
    container, credential = _blobs()
    poam_path, poam = _latest_blob(container, "poam/", ".json")
    sar_path, sar = _latest_blob(container, "sar/", ".md")
    ssp_path, ssp = _latest_blob(container, "ssp/", ".json")

    payload = "\n\n".join(
        [
            f"POA&M path: {poam_path or '(missing)'}\n{_clip(poam, 6000)}",
            f"SAR path: {sar_path or '(missing)'}\n{_clip(sar, 6000)}",
            f"SSP path: {ssp_path or '(missing)'}\n{_clip(ssp, 4000)}",
        ]
    )
    prose = _ask_foundry(credential, payload)
    now = datetime.datetime.now(datetime.timezone.utc)
    digest_path = f"digest/{now:%Y/%m}/digest-{now:%Y-%m-%d}.md"
    meta_path = f"digest/{now:%Y/%m}/digest-{now:%Y-%m-%d}.json"
    run_ids = _run_ids(poam or "", sar or "", ssp or "")

    header = "\n".join(
        [
            "# Weekly GRC digest",
            "",
            "AI describes, never decides. Every claim below is grounded in the",
            "WORM reports named in the sidecar JSON.",
            "",
            f"- Generated at: {now.isoformat()}",
            f"- Model deployment: {os.environ['FOUNDRY_DEPLOYMENT']}",
            f"- Source POA&M: `{poam_path}`",
            f"- Source SAR: `{sar_path}`",
            f"- Source SSP: `{ssp_path}`",
            f"- Run IDs cited from those artifacts: {', '.join(run_ids) or '(none found)'}",
            "",
            prose,
            "",
        ]
    )
    sidecar = {
        "generatedAt": now.isoformat(),
        "model": os.environ["FOUNDRY_DEPLOYMENT"],
        "sources": {"poam": poam_path, "sar": sar_path, "ssp": ssp_path},
        "runIds": run_ids,
        "digestPath": digest_path,
        "guardrail": "describe-never-decide",
    }

    container.upload_blob(digest_path, header, overwrite=False)

    mail = {"sent": False, "reason": "not attempted"}
    try:
        mail = _send_email(
            credential,
            subject=f"FAFO weekly GRC digest {now:%Y-%m-%d}",
            body=header,
        )
    except Exception as exc:  # Delivery must not erase the WORM artifact.
        logging.exception("digest email failed")
        mail = {"sent": False, "reason": str(exc)}

    sidecar["email"] = mail
    container.upload_blob(meta_path, json.dumps(sidecar, indent=2), overwrite=False)
    logging.info("digest written to %s", digest_path)
    return sidecar


@app.timer_trigger(schedule="0 0 8 * * 1", arg_name="timer", run_on_startup=False)
def digest_weekly(timer: func.TimerRequest) -> None:
    generate_digest()


@app.route(route="digest", auth_level=func.AuthLevel.FUNCTION)
def digest_now(req: func.HttpRequest) -> func.HttpResponse:
    try:
        return func.HttpResponse(json.dumps(generate_digest()) + "\n", status_code=200)
    except Exception as exc:
        logging.exception("digest failed")
        return func.HttpResponse(
            json.dumps({"error": str(exc), "guardrail": "describe-never-decide"}) + "\n",
            status_code=500,
        )
