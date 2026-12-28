# CGE-AZ Capstone Pipeline

The lab and capstone repo for **CGE-AZ: Certified GRC Engineer — Azure Specialty**
(GRC Engineering Club Training Academy).

Over six labs you build a complete, automated GRC engineering pipeline in your own
Azure subscription:

```
1 Discovery → 2 Activation → 3 Evidence Store → 4 Reporting → 5 Narrative → 6 Enforcement ↺
   detect        enable         Cosmos + WORM      SAR/POA&M      AI digest     Azure Policy
   what runs     what's         Blob + collector   OSCAL SSP      (describes,   + remediation
                 missing        Functions          from the       never         identity
                                                   store ONLY     decides)
```

Automated, continuous, defensible, self-correcting. Most tooling reports findings —
this pipeline reports them **and fixes them**, and every fix shows up, documented, in
the next collection.

## Start here

1. **[docs/SETUP.md](docs/SETUP.md)** — one-time setup (free account, providers,
   regional quirks, cost guardrails). Do not skip it.
2. **labs/01-sandbox → labs/06-loop** — one lab per course domain, in order.
3. **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** — stage flow, data flow, partition
   keys, and identity boundaries. Read it before Lab 3; extend it for your capstone.
4. **[docs/VALIDATION-LOG.md](docs/VALIDATION-LOG.md)** — every lab was run end-to-end
   on a brand-new free account before shipping; this is what broke and how the labs
   route around it. If a step surprises you, look here first.

## Layout

```
stages/     one directory per pipeline stage — each a Terraform root module with its own state
functions/  the collector and report generators (Python, timer-triggered, managed identity)
labs/       the six lab guides + helper scripts
policy/     OPA/conftest rules that gate this repo's own changes
docs/       setup guide, architecture, control mappings, validation log
queries/    FAFO KQL saved into Log Analytics
submission/ evidence package the grader can read without Azure access
.github/    the compliance gate (PR) and drift detection (nightly)
```

## The rules the repo lives by

- **Discovers first, then acts.** Stage 02 reads every Defender plan tier before it
  writes. Activation keeps the full baseline at Standard so a later drift back to
  Free is corrected; the gap map is the `activation_needed` output.
- **Collect once.** One assessment document serves every framework through the
  mappings crosswalk.
- **Reports read from Cosmos only.** Every number is a fact with a receipt.
- **Zero keys.** Managed identity end to end; the evidence store disables shared keys
  entirely.
- **Automation acts; humans authorize.** Escalation (audit → dry-run → enforce) is a
  reviewed one-line diff.
- **Changes go through the repo, never the portal.** The drift detectors are watching —
  that's the point of them.

## Capstone

This fork is the CGE-AZ capstone: the starter pipeline plus a Federal framework
track. FAFO has three buyers: HIPAA for a hospital network, SOC 2 for enterprise
buyers, and NIST SP 800-53 artifacts for a federal pilot. The federal ask names
both the catalog and the artifact, so evidence is collected once, crosswalked to
800-53 Rev 5, and reported as an OSCAL 1.1.2 SSP in FedRAMP Moderate shape.
SOC 2 and HIPAA stay future mapping rows: this sandbox can evidence technical
800-53 controls, and it cannot honestly produce a SOC 2 attestation or a HIPAA
ePHI assessment. CSF 2.0 stays in the store; adding a framework is a data
change. The longer rationale is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

What this fork adds beyond the starter:

- Three Federal policies: Key Vault purge protection and App Service TLS 1.2 on
  Audit, NSG SSH/RDP from the internet on Deny, with matching Conftest rules in
  `policy/main/`
- A Key Vault configuration collector and a `keyvaults` Cosmos container
- Two FAFO KQL queries in `queries/`
- An OSCAL SSP generator that reads Cosmos only
- Stage 05: AI Foundry weekly digest that reads the WORM reports and describes
  them. The model does not score findings or decide remediation.
- `submission/` as the evidence package the grader can read without Azure access

## Deploy from an empty subscription

Do [docs/SETUP.md](docs/SETUP.md) first: `az login`, register providers, and probe
Function quota. Then, from the repo root:

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
export TF_VAR_owner_email=you@example.com

./labs/03-foundation/bootstrap.sh
export TF_VAR_state_storage_account=$(awk '/storage_account_name/ {print $3}' labs/03-foundation/backend.hcl | tr -d '"')
```

Stage 01 adopts the Lab 1–2 management groups, sandbox resource group, and Log
Analytics workspace. On a truly empty subscription, create those with Labs 1–2
first, or apply stage 01 and import if the names already exist. Then:

```bash
# 01 foundation
cd stages/01-foundation
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
cd ../..

# 02 activation — discovers Defender tiers, then keeps the baseline at Standard
cd stages/02-activation
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
cd ../..

./seed-estate.sh

# 03 evidence store — Function apps in this subscription run in westus3
cd stages/03-evidence-store
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
cd ../..

# zip-deploy the collector (labs/04-evidence step 2), then seed catalogs
export COSMOS_ENDPOINT=$(cd stages/03-evidence-store && terraform output -raw cosmos_endpoint)
python3 labs/04-evidence/seed_frameworks.py
python3 labs/04-evidence/seed_federal.py

# 04 reporting, then zip-deploy functions/reports (labs/05-reports)
cd stages/04-reporting
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
cd ../..

# 05 narrative — Foundry digest of the WORM reports; AI describes, never decides
export TF_VAR_digest_email_to="$TF_VAR_owner_email"
cd stages/05-narrative
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
cd ../..
# zip-deploy functions/digest the same way as the collector and reporter

# 06 enforcement defaults to dry-run; a human still approves remediation tasks
cd stages/06-enforcement
terraform init -backend-config=../../labs/03-foundation/backend.hcl
terraform apply
```

Leave the collector (05:00 UTC), POA&M (06:00 UTC), SAR (Mondays 07:00 UTC), SSP
(Mondays 07:30 UTC), digest (Mondays 08:00 UTC), and drift workflow (08:00 UTC)
running so history accumulates. Capture `submission/` before teardown — the
grader cannot log in. Rubric: `docs/RUBRIC.md`. `./seed-estate.sh --teardown`
removes the FAFO findings after the score is back.

---

*Built by the community, for the community · www.grcengclub.com*
