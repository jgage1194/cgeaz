# CGE-AZ Pipeline Architecture

How the starter pipeline is put together: the stage flow, the contracts between
stages, where data goes, and which identity is allowed to touch what. The capstone
rubric asks for an architecture doc "showing stage flow and identity boundaries" —
this is the starter's. Yours should describe *your* pipeline, including every place
you departed from this one and why.

## 1. Stage flow

```
            ┌──────────────┐    ┌──────────────┐    ┌──────────────────┐
  Lab 1-3   │ 01 foundation│───▶│ 02 activation│    │ 03 evidence store│
            │ MG hierarchy │    │ discover gap │    │ Cosmos + WORM    │
            │ policies     │    │ enable plans │    │ blob + collector │
            │ remediation  │    │ CSF 2.0 std  │    └────────┬─────────┘
            │ identity     │    └──────────────┘             │
            └──────┬───────┘                                 ▼
                   │                                ┌──────────────────┐
                   │                                │ 04 reporting     │
                   │                                │ POA&M + SAR from │
                   │                                │ the store ONLY   │
                   ▼                                └────────┬─────────┘
            ┌──────────────┐                                 ▼
            │ 06 enforce   │                        ┌──────────────────┐
            │ Modify effect│                        │ 05 narrative     │
            │ audit→dry-run│                        │ AI Foundry digest│
            │ →enforce     │                        │ of 04 WORM       │
            └──────────────┘                        └──────────────────┘
```

Each stage is a Terraform root module with its own state file in the shared
`tfstate` container (bootstrapped once by `labs/03-foundation/bootstrap.sh`, the one
piece that cannot manage itself). The state account is versioned, TLS 1.2, public
blob access off, and shared-key access off; Terraform talks to it with Azure AD
(`use_azuread_auth = true`). Stages are applied in number order and destroyed in
reverse. Stage 05 reads stage 04's WORM artifacts and produces prose. It never
decides anything. This fork implements that stage: an AI Foundry deployment, a
digest Function, and Communication Services delivery.

### The contract between stages

Downstream stages read upstream **outputs** through `terraform_remote_state`. Outputs
are the interface; everything else is private implementation.

| Stage | Reads from | Publishes |
|---|---|---|
| 01 foundation | nothing | `subscription_id`, `management_group_id`, `log_analytics_workspace_id`, `evidence_resource_group_name`, `remediation_identity_id`, `remediation_identity_principal_id` |
| 02 activation | nothing (discovers live state with `azapi` data sources) | Defender plan tiers, the NIST CSF 2.0 assignment |
| 03 evidence store | 01 | `cosmos_endpoint`, `cosmos_account_id/name`, `evidence_storage_account`, `reports_container`, `collector_function_app`, `collector_principal_id` |
| 04 reporting | 01, 03 | `reporting_function_app`, `reporter_principal_id` |
| 05 narrative | 01, 03, 04 | `digest_function_app`, `digest_principal_id`, `foundry_endpoint` |
| 06 enforcement | 01 | `remediation_mode` |

Stage 01 adopts the Lab 1–2 resources (management groups, sandbox resource group,
Log Analytics workspace) with `terraform import` rather than recreating them. Stage 02
is discovery-first: `azapi` data sources read every Defender plan's current tier
before any write. Activation then keeps every baseline plan at Standard. That is
deliberate. Keying `for_each` on the live gap would destroy a plan Terraform had
just enabled on the next run, because the gap would be empty. The measured gap is
published as `activation_needed`; a plan already at Standard stays Standard and
becomes change-managed.

## 2. Data flow

```
 Defender for Cloud ──(assessments API)──▶ collector Function ──▶ Cosmos: assessments
       │                                   nightly 05:00 UTC          /subscriptionId
 Key Vault ARM ──(vault metadata)────────▶ same identity        ──▶ Cosmos: keyvaults
       │                                   runId + collectedAt        /subscriptionId
  Azure Policy ──────────────────────────▶ compliance states (portal / KQL)
                                                                    │
                 frameworks ◀── seed_frameworks.py + seed_federal.py │
                 mappings   ◀── the 800-53 crosswalk, as data        │
                                                                    ▼
                                           reporting Function ◀── reads Cosmos ONLY
                                           POA&M daily, SAR weekly, OSCAL SSP weekly
                                                                    │
                                                                    ▼
                                           WORM `reports` container (immutable blob)
                                                                    │
                                                                    ▼
                                           Stage 05 digest reads WORM reports only
```

Three rules make this defensible:

- **Collect once.** One assessment document serves every framework through the
  `mappings` crosswalk. Adding a framework is a data change, not a collector change.
- **Reports read from the store only.** No report touches a live API. Every number is
  reproducible tomorrow with a stored query against a pinned `runId`.
- **Immutability is a platform guarantee, not an access rule.** The `reports`
  container carries a time-based immutability policy. Unlocked for the course so
  teardown works; production locks it.

### Partition keys, justified

| Container | Partition key | Why |
|---|---|---|
| `assessments` | `/subscriptionId` | Every query the reports run is "this subscription, this run". A second and third subscription land as new partitions with no reshaping — the scale-by-scope requirement in the capstone brief. |
| `frameworks` | `/frameworkId` | A catalog is read whole, one framework at a time. |
| `mappings` | `/frameworkId` | The crosswalk is queried per target framework when a report resolves which controls an assessment satisfies. |
| `keyvaults` | `/subscriptionId` | Same query shape as assessments: this subscription, this run. A second FAFO subscription is a new partition. |

Document IDs in `assessments` are a hash of `assessmentId|resourceId`, so a re-run
upserts rather than duplicates; lineage comes from `runId` and `collectedAt` on every
document. If you change a partition key in your capstone, this table is where you
defend it. A schema you cannot justify is a schema you copied.

## 3. Identity boundaries

Zero stored credentials anywhere in the design. Every actor is a managed identity or
an OIDC federation, and every identity's roles are a whitelist of its job.

| Identity | Kind | Roles (scope) | Can | Cannot |
|---|---|---|---|---|
| **Deployer** (you) | `az login` user | Owner on the subscription; Storage Blob Data Contributor on the evidence account; Cosmos Data Contributor | Apply stages, seed frameworks, prove WORM | Nothing is automated through this identity |
| **Remediation** `id-grc-remediation-<env>` | User-assigned MI | Monitoring Contributor (sandbox MG); Storage Account Contributor (sandbox MG) *only* when `remediation_mode != audit` | Create diagnostic settings; flip `allowBlobPublicAccess` | Create, delete, or read data from anything |
| **Collector** `func-grc-collectors-*` | System-assigned MI | Security Reader (subscription); Key Vault Reader (subscription); Cosmos Built-in Data Contributor (evidence account) | Read Defender assessments and Key Vault metadata; write evidence | Change posture; read secret values; write reports |
| **Reporter** `func-grc-reporting-*` | System-assigned MI | Cosmos Built-in Data Reader; Storage Blob Data Contributor (`reports`) | Read evidence; write immutable reports | Read live platform data; write evidence |
| **Digest** `func-grc-digest-*` | System-assigned MI | Storage Blob Data Contributor (evidence account); Cognitive Services User (Foundry account); Communication and Email Service Owner (ACS resource) | Read WORM reports; call the Foundry deployment; write the digest; send mail | Read Cosmos; read Defender; change a finding or a score |
| **CI** (your fork's gate + drift) | GitHub OIDC federation, fork-scoped | Contributor at `mg-grc`; Storage Blob Data Contributor on the state resource group (hardening to a plan-only custom role is a documented exercise) | `terraform plan`, conftest | Write RBAC; hold a secret — there is none |

The boundaries that matter:

- **Recorder ≠ narrator.** The collector writes evidence and cannot read reports; the
  reporter reads evidence and cannot touch live services. Separation of duties is
  enforced by role scopes, not by policy text.
- **One named author for every automated change.** Filter the Activity Log by the
  remediation identity's principal ID and you have the complete history of what
  automation did. Humans and CI show up as themselves.
- **Control plane ≠ data plane.** Owner on the subscription does not read a blob or a
  Cosmos document; the deployer and both Functions hold explicit data-plane roles.
  The evidence account disables shared keys and Cosmos disables local auth, so there
  is no key-shaped way around this.
- **Upstream is unarmed.** This repo's workflows skip until `AZURE_CLIENT_ID` is set.
  Each learner federates their own fork against their own subscription
  (`labs/06-loop/arm-your-fork.sh`); a public upstream must never hold a path to a
  subscription, because `pull_request` OIDC subjects match PRs from any fork.

## 4. The two loops

**The pipeline on the environment.** Policy assignments at the sandbox management
group inherit to every current and future subscription. Effects are deliberate:
Audit for the tag rule (onboarding), Deny for public blob and internet SSH/RDP
(earned), Audit for Key Vault purge protection and TLS 1.2 (inventory first),
DeployIfNotExists for diagnostics (logging that enforces its own coverage). Stage 06 adds a Modify
effect on an escalation ladder wired to one variable — `audit` → `dry-run` → `enforce`
— where each step up is a reviewed one-line diff and dry-run keeps a human at the
remediation-task approval.

**The pipeline on itself.** The compliance gate (`.github/workflows/gate.yml`) runs
`terraform plan` per stage on every PR and refuses plans that break the repo's own
standard (`policy/main/*.rego`: no public blob, no shared keys, no broad roles, Key
Vault purge protection, TLS 1.2 floor, no internet SSH/RDP). Drift
detection (`drift.yml`) plans nightly with `-detailed-exitcode` and opens an issue
when reality has moved away from code; the KQL tripwire in Log Analytics answers the
other direction — who has been touching reality.

## 5. Where this starter stops and yours begins

This fork takes the Federal track. The FAFO federal pilot asked for machine-readable
800-53 artifacts, so the pipeline keeps collect-once and adds a Rev 5 catalog, a
FedRAMP Moderate profile pointer, and an OSCAL SSP. CSF 2.0 documents stay; the SSP
reads the 800-53 crosswalk.

### Framework choice

FAFO has three buyers on the table: a hospital network that wants HIPAA evidence,
enterprise buyers that want SOC 2, and a federal pilot that wants NIST SP 800-53
artifacts, machine-readable preferred. This fork takes the Federal track.

The federal ask is the one that names both the catalog and the artifact. 800-53
Rev 5 is a control catalog with stable IDs. The `mappings` container can join a
stored finding to `sc-8` or `cp-9` the same way it already joins CSF 2.0. The
weekly SSP is OSCAL 1.1.2, so the prime can ingest the package instead of
retyping a questionnaire. SAR and POA&M stay; the SSP is the extra report that
track requires.

SOC 2 and HIPAA are real requirements for the other two deals. They are a poor
fit as the *first* catalog this sandbox can defend.

SOC 2 is an attestation over a period. Trust Services Criteria such as CC6 and
CC7 need access reviews, change tickets, vendor reviews, and operating
effectiveness across months. This pipeline can feed those later: WORM reports,
identity split, drift, and the Key Vault secret-read query are already the kind
of evidence a SOC 2 auditor asks for. A SOC 2 report generated from one
subscription of Defender assessments would overclaim.

HIPAA is scoped to ePHI. The Security Rule wants administrative, physical, and
technical safeguards around that data: BAAs, workforce sanctions, a designated
privacy officer, contingency plans that name the systems that hold PHI. The
seed estate has a Key Vault, an NSG, and a TLS 1.0 web app. It has no ePHI
inventory. Mapping those findings to HIPAA citations would look complete and
still leave the actual HIPAA question unanswered.

800-53 is also the catalog the other two frameworks already sit on. A later
SOC 2 or HIPAA view is another `frameworkId` and another set of mapping rows.
The collector does not change. CSF 2.0 stays in the store because the rubric
maps `CONTROLS.md` to CSF; 800-53 is the second catalog, not a replacement.

The technical findings this estate actually produces line up with Rev 5
controls the pipeline can observe: public blob and open management ports to
SC-7 and AC-3, TLS and HTTPS to SC-8 and SC-13, Key Vault purge protection to
CP-9 and SC-12, diagnostics to AU-2 and AU-12, Defender coverage to RA-5 and
SI-4. Those rows live in `labs/04-evidence/seed_federal.py`.

FedRAMP Moderate shape means the SSP imports the official Moderate profile, sets
`security-sensitivity-level` to moderate, and writes implemented-requirement rows
for the 800-53 controls this pipeline can evidence. The catalog subset is the
controls this collector and these policies can speak to. It is not a FedRAMP
authorization package, and it is not an ATO.

### Policies added

Assigned through the existing `cge-grc-baseline` initiative at `mg-grc-sandbox`.
Effect is parameterized so escalation is a reviewed variable change. None of
them remediates, so they do not widen the remediation identity.

NSG management ports earned Deny. Opening 22 or 3389 to the internet is a
clear-cut boundary failure, the same class as public blob access. Deny blocks
the next write of that rule. It does not close `nsg-fafo-open`; that finding
stays on the POA&M until an owner remediates it.

Key Vault purge protection stays Audit because turning purge protection on
cannot be undone. TLS stays Audit because the seed web app is deliberately
TLS 1.0, and Deny would reject config writes on that app while it is still
being inventoried.

| Policy | Effect | Alias | Why this effect |
|---|---|---|---|
| `cge-audit-kv-purge-protection` | Audit | `Microsoft.KeyVault/vaults/enablePurgeProtection` | Purge protection cannot be turned off once enabled |
| `cge-audit-app-min-tls` | Audit | Child alias `Microsoft.Web/sites/config/minTlsVersion` on config `web` | Inventory first; the seed app is deliberately TLS 1.0 |
| `cge-audit-nsg-mgmt-ports` | Deny | Child alias `Microsoft.Network/networkSecurityGroups/securityRules` for access, direction, source, and both port forms | New 22/3389-from-Internet rules are rejected; existing open rules stay until closed |

Blast radius for each definition is in the comment block above the resource in
`stages/01-foundation/policies.tf`. Rollback is set the matching `*_policy_effect`
variable to `Disabled` and apply.

### Key Vault collector

The collector Function App gained a second sweep: list vaults, read configuration,
write `keyvaults`. Same identity as the assessments collector, plus **Key Vault
Reader** at subscription scope. That role reads vault metadata; it cannot read
secret values.

`keyvaults` is partitioned by `/subscriptionId`, the same contract as
`assessments`. Reports already query "this subscription, this run"; a second FAFO
subscription becomes a new partition.

Document IDs are a hash of the vault resource ID. Re-runs upsert. Lineage is
`runId` + `collectedAt`. Finding types (`purge-protection-disabled`,
`rbac-authorization-disabled`, `public-network-enabled`) join to `mappings`.

### KQL

`queries/kv-secret-reads.kql` asks who read Key Vault secrets if they are a human
UPN. `queries/failed-remediation-tasks.kql` asks which policy remediations failed.
Both are saved searches on `law-grc-sandbox`. Key Vault audit logs have to be
routed to that workspace before the first query returns rows.

### Reporting

The reporter still cannot call live APIs. It now also writes a weekly OSCAL 1.1.2
SSP that pins the latest assessments `runId` and keyvaults `runId`, joins findings
through `mappings`, and lands in the WORM `reports` container.

### Narrative

Stage 05 is a separate root module and state file. The digest Function reads the
latest POA&M JSON, SAR markdown, and SSP JSON from the WORM `reports` container.
It does not query Cosmos and it does not call Defender. Those three artifacts
are the human-auditable input.

The Foundry account is kind `AIServices`, local auth off, with a `gpt-5-mini`
deployment (`2025-08-07`). The earlier `gpt-4o-mini` `2024-07-18` version is
deprecating and cannot be used for new deployments in this subscription. The
digest identity holds Cognitive Services User on that account only. Foundry
Entra inference on this AIServices account requires that role; Cognitive
Services OpenAI User left chat completions blocked. The system prompt tells the
model to describe the reports, quote run IDs, and leave findings, scores, and
remediation decisions alone.

The prose and a sidecar JSON land on dated WORM paths under `digest/`.
Communication Services then emails the same text when `digest_email_to` is set.
Mail failure does not delete the WORM artifact. The weekly timer is Monday
08:00 UTC, after the SSP.

### Function region

Stages 03, 04, and 05 default `functions_location` to `westus3` in this subscription.
Consumption (Y1) quota is regional; `westus3` is where these Function Apps actually
run.
