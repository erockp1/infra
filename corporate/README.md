# Corporate manifest-validation (`corporate/`)

Validates the least-privilege RBAC in `../disco/discovered-roles.md` by the mirror of
discovery: create a **zero-privilege SP** in the NEW subscription, grant it **only** the
manifest roles (a **tight custom role** on the app RG — **not `Contributor`**), and run
`terraform apply` **as that SP** against **fresh state**. A clean apply proves the set is
complete & sufficient; an `AuthorizationFailed` names a missing action to add and re-run.

## What makes the test valid (and how it's enforced)

1. **SP has only the manifest.** `create-sp.sh` aborts unless the SP starts with **0** role
   assignments. `grant-manifest.sh` grants a hardcoded allowlist — no `Contributor`/Owner
   anywhere; the app RG gets the enumerated custom role. It prints the final assignments to audit.
2. **Apply runs as the SP, not you.** `run-apply.sh` authenticates via the SP's `ARM_*` and
   preflight-asserts the resolved identity is `servicePrincipal`/appId before running.

If either is violated the scripts abort — a green apply then actually means something.

## Run order

```sh
cp corporate/corp.tfvars.example corporate/corp.tfvars   # fill in NEW sub + tenant IDs
az login --tenant <NEW_TENANT_ID>                        # select the new sub
az account set --subscription <NEW_SUBSCRIPTION_ID>

./corporate/00-prep.sh          # OWNER: pre-register RPs, fresh state backend, RGs
./corporate/create-sp.sh        # OWNER: zero-priv SP (asserts 0 assignments)
./corporate/grant-manifest.sh   # OWNER: grant ONLY the manifest; prints the audit list
./corporate/run-apply.sh apply  # AS THE SP: build it; a clean apply = RBAC-proven
```

## Scope

Full manifest **minus container-apps-with-image**: network, ACR, Log Analytics, identities,
ACA env, SPA storage, **Front Door + WAF**, and the AcrPull `roleAssignments/write`.
`*_image_pushed=false` so no images are needed. `manage_subscription_singletons=true` so a
truly fresh sub exercises **RP registration + the budget for real** (closes discovery's
same-sub blind spot).

## Reading the result

- **Clean apply** → the tight custom role + the other grants are **complete & sufficient**
  = a shippable least-privilege app-RG role (not `Contributor`). **RBAC-PROVEN.**
- **AuthorizationFailed** → the custom role is missing an action: add it to the role in
  `../disco/discovered-roles.md`, re-run `grant-manifest.sh`, re-apply. Expect this first on
  a Cdn/WAF action (the JSON's known gap) — the test working, not a setback.
- **Provider-registration failure** → tells us whether RP registration is **SP-grantable**
  (worked with the granted `*/register/action`) or **admin-only** (failed despite it) → flag
  for corporate. `00-prep.sh` pre-registers the four RPs `providers.tf` OMITS
  (Cdn/Storage/KeyVault/Insights) — an incomplete-list finding documented in the manifest.

## ⚠️ Honest scope — do NOT over-claim

A green apply proves **RBAC-sufficiency only**: the deploy SP can build the whole surface
with exactly these roles. It does **NOT** prove **Azure Policy compatibility** — this new sub
has no Policy layer and corporate will. Policy remains a corporate-only unknown. Green here is
**"RBAC-proven"**, not **"corporate-ready."**

## Files

| File | Committed? | What |
|---|---|---|
| `lib.sh` | yes | shared helpers (config parse, `az rest` grants, custom-role create) |
| `00-prep.sh` | yes | Owner: RP pre-register, state backend, RGs |
| `create-sp.sh` | yes | Owner: zero-priv SP (asserts 0 assignments) |
| `grant-manifest.sh` | yes | Owner: grant ONLY the manifest; audit print |
| `run-apply.sh` | yes | apply as the SP (identity preflight) |
| `corp.tfvars.example`, `backend.corp.hcl.example` | yes | templates |
| `corp.tfvars`, `backend.corp.hcl`, `sp.env`, `last-apply.log` | **no** | real/secret, git-ignored |
