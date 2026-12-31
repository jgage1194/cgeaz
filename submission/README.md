# Submission evidence package

The grader cannot log into Azure. This folder is the proof the live pipeline ran.

Capture these files from the running subscription **before** teardown. Do not commit
`plan.json`, `*.tfplan`, or `.terraform/`.

```
submission/
  plans/                    human-readable terraform plan per stage
  identities.json           az role assignment list
  reports/                  generated POA&M, SAR, SSP, and digest artifacts
  run-history.json          timer run history
  worm-denied.json          the blocked delete
  gate-denied.json          Federal Conftest gate failures and the blocked merge
  nsg-denied.json           Azure Policy Deny of a new SSH-from-Internet NSG rule
  policy-compliance.json    live Azure Policy results for the Federal controls
```

## Capture

```bash
mkdir -p submission/plans submission/reports

for stage in 01-foundation 02-activation 03-evidence-store 04-reporting 05-narrative 06-enforcement; do
  terraform -chdir="stages/$stage" plan -no-color -input=false \
    > "submission/plans/${stage}.txt"
done

az role assignment list --all --include-inherited -o json > submission/identities.json
```

Redact user principal names in `identities.json` before commit. Keep `principalId`,
`principalType`, role, and scope. Replace personal UPNs with `deployer`.

Copy the latest objects from the WORM `reports` container into `submission/reports/`,
including the weekly digest. Keep the dated POA&M files: Cosmos upserts overwrite
`collectedAt`, so those WORM dates are the durable timer history. If a same-day
WORM blob already exists, generate the artifacts locally from Cosmos and write
them into `submission/reports/` — reports still read the store only.

Write `run-history.json` from Cosmos `runId` / `collectedAt` values and the dated
WORM report names. Write `worm-denied.json` from the Lab 4 delete that fails with
`BlobImmutableDueToPolicy`.

`gate-denied.json` records the do-not-merge pull request that attempted a Key Vault
without purge protection, TLS 1.0 on the reporter, and SSH/RDP open to the internet.
Required checks failed and GitHub refused the merge. `nsg-denied.json` records the
live Azure Policy Deny of a new SSH-from-Internet rule. `policy-compliance.json`
records the live findings for the seed vault, TLS 1.0 web app, and open NSG rule.
