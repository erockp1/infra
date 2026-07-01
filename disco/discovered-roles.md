# Discovered roles — the deliverable

> Result of running the permission-discovery harness (zero-priv SP, first pass:
> network + substrate + one app) on **2026-06-30**, subscription
> `13ea9848-c07f-4dff-ba3f-e3c7153390d7`. The harness applied the rig's root
> Terraform as a no-privilege SP and granted only what each `AuthorizationFailed`
> demanded, until a clean authorization path (no permission denials remained).
>
> This is the minimal RBAC the **corporate, non-Owner deploy principal** needs.

## TL;DR — what to request in corporate

| # | Grant | Scope | Notes |
|---|---|---|---|
| 1 | **Reader** | network RG | read the RG (data source); without it Azure 404s |
| 2 | **Reader** | app RG | same |
| 3 | **Storage Blob Data Contributor** | TF state **container** | AAD-auth backend; mgmt-plane Owner does NOT grant blob data plane |
| 4 | **Network Contributor** | network RG | all `Microsoft.Network/*` writes |
| 5 | **Contributor** | app RG | covers Log Analytics + ACR + identity + ACA env/apps + storage (see below) |
| 6 | **`Microsoft.Authorization/roleAssignments/write`** | app RG | ⚠️ **the one to negotiate** — `User Access Administrator` / `RBAC Administrator`, or pre-create assignments out-of-band |
| 7 | **Key Vault Secrets Officer** (deploy principal) | Key Vault (app RG) | write secrets via Terraform in **RBAC mode** — `Contributor` does NOT grant KV data-plane (see Key Vault pass) |
| 8 | **Key Vault Secrets User** (each app identity) | Key Vault | app reads its secret at runtime; assigned via #6 |

Plus subscription-scoped singletons (§ below), which corporate normally pre-owns.
Rows 7–8 apply when `use_key_vault=true` — now **integrated into the modules + validated
end-to-end** (see the Key Vault section below); the rig stays on inline secrets (flag default
off). In the integrated model the deploy also needs `Microsoft.KeyVault/vaults/*` (creates the
vault) and self-grants Secrets Officer via #6.

## ✅ VALIDATED in a fresh subscription (2026-07-01)

The mirror test (`../corporate/`) granted a zero-priv SP **exactly** this manifest — a
**tight custom role, NOT `Contributor`** — and ran `terraform apply` **as the SP** against
fresh state in an empty sub. Result: **clean apply, ZERO `AuthorizationFailed`.** The
enumerated least-privilege set was complete on the first try (network, ACR, Log Analytics,
identities, ACA env, SPA storage, **Front Door + WAF**, AcrPull via UAA, RP registration,
budget). Confirmed empirically:
- **`Contributor` is NOT required** — the tight `Cloud Port Deploy (app RG)` custom role suffices.
- **WAF resource type = `Microsoft.Network/frontdoorWebApplicationFirewallPolicies`** (the
  action added to the custom role — correct).
- **RP registration IS SP-grantable** (not admin-only): `*/register/action` let the SP
  self-register all providers. So corporate *can* delegate registration, or pre-register.
- **`terraform destroy` as the SP** removed the whole surface cleanly (Front Door, ACA env,
  ACR, identities, storage, budget, role assignments) — the custom role's `delete` actions
  are validated too.
- **Non-RBAC / singletons gotchas** (all point to `manage_subscription_singletons=false` for
  corporate): `Microsoft.Consumption` is pre-registered even in a "fresh" sub (apply conflict
  → import); on destroy, `azurerm_resource_provider_registration` calls
  `Microsoft.<RP>/unregister/action`, which the singletons role (register-only) lacks — the
  only destroy denials, and moot when corporate doesn't manage registrations via the SP; a
  transient VNet-peering race clears on re-apply; budget start-date must be ≥ current month.

**Honest scope:** this proves **RBAC-sufficiency** only. The validation sub has **no Azure
Policy**; corporate will. Green here = *RBAC-proven*, not *corporate-ready* (Policy remains
a corporate-only unknown).

## Baseline (set by `00-prep.sh`, prerequisites — not loop-discovered)

| Grant | Scope |
|---|---|
| Reader | `rg-disco-net` |
| Reader | `rg-disco-app` |
| Storage Blob Data Contributor | `…/storageAccounts/altoptfn95qtf/blobServices/default/containers/tfstate` |

## Loop-discovered control-plane writes

Each row is a write the zero-priv SP was denied until granted. `Granted role` is
the built-in we used to proceed; `Actions covered` is what goes in a custom role.

| Provider area | Granted role | Scope | Actions covered |
|---|---|---|---|
| Network | **Network Contributor** | network RG | `Microsoft.Network/virtualNetworks/*`, `…/networkSecurityGroups/*`, `…/privateDnsZones/*` (+ subnets, peerings, vnet links, NSG associations) |
| Log Analytics | **Contributor** (app RG) | app RG | `Microsoft.OperationalInsights/workspaces/write` |
| Container Registry | **Contributor** (app RG) | app RG | `Microsoft.ContainerRegistry/registries/write` |
| Managed Identity | **Contributor** (app RG) | app RG | `Microsoft.ManagedIdentity/userAssignedIdentities/write` (+ `…/assign/action`) |
| Container Apps | **Contributor** (app RG) | app RG | `Microsoft.App/managedEnvironments/write`, `Microsoft.App/containerApps/write` |
| Storage (SPA) | **Contributor** (app RG) | app RG | `Microsoft.Storage/storageAccounts/write` |
| **Front Door + WAF** ✅ | **Contributor** (app RG) | app RG | `Microsoft.Cdn/profiles/*` (profile, endpoints, originGroups, origins, routes, securityPolicies) + the Front Door WAF policy — **verified: 17 resources created clean, no new role** |
| **Role assignment** | **User Access Administrator** | app RG | **`Microsoft.Authorization/roleAssignments/write`** |

### Why `Contributor` for the app RG (and the alternative)

ACR and Container Apps have **no narrow built-in control-plane role**, and their
resources don't pre-exist to scope a grant to — so the practical answer for the app
RG is `Contributor`. Log Analytics / Managed Identity / Storage all have narrower
roles, but they're **subsets of `Contributor`**, so once ACR/ACA force `Contributor`
they're redundant. If security wants least-privilege instead of `Contributor`, use
the **custom role** at the bottom (enumerates exactly the actions above).

### ⚠️ The headline finding — `roleAssignments/write`

The app modules self-create an **AcrPull** assignment for each app's managed identity
(`modules/app/main.tf:53`, `modules/django_app/main.tf:44`). `Contributor` excludes
`Microsoft.Authorization/roleAssignments/write`, so this failed loudly — exactly the
grant corporate security most often **withholds**. Two resolutions:
1. Grant `User Access Administrator` (or `RBAC Administrator`) on the app RG, **or**
2. **Pre-create** the identities + AcrPull assignments out-of-band (privileged
   one-time step) and have Terraform reference them — so the deploy principal never
   needs `roleAssignments/write`.

## Documented-not-surfaced — subscription-scoped singletons

Gated off for discovery (`manage_subscription_singletons=false`); they no-op in a sub
where the RPs are already registered, so they can't fail. They need **subscription**
scope:

| Action | Source |
|---|---|
| `Microsoft.{Network,Compute,App,ContainerRegistry,OperationalInsights,ManagedIdentity,Consumption}/register/action` | `providers.tf` |
| `Microsoft.Consumption/budgets/write` | `budget.tf` |

Corporate almost always pre-registers RPs and **denies** the register action → run
there with `manage_subscription_singletons=false` too, and let corporate own the
budget. (See `CORPORATE_PORT.md`.)

## Coverage status

- **Network + substrate + ACR + both apps' identities/SPA + Front Door + WAF:**
  ✅ **verified** — reached a clean `terraform apply` (`17 added, 0 changed,
  0 destroyed`, no permission denials) as the zero-priv SP with exactly the grants
  above. The granted set is both **necessary** (each came from a denial) and
  **sufficient** (clean apply).
- **Container Apps — both writes authorized under `Contributor` (app RG):**
  - `Microsoft.App/managedEnvironments/write` — **created clean** (`cae-disco`).
  - `Microsoft.App/containerApps/write` — **passed RBAC.** A run where an image flag
    leaked `image_pushed=true` attempted `ca-disco-baldaydashboard`; the create was
    authorized and only failed downstream on image resolution
    (`failed to resolve registry … baldaydashboard:2`), **not** an `AuthorizationFailed`.
    A 403 would have appeared here if the action were denied; it wasn't.
- **DC / VM** (`deploy_dc=true` → `Microsoft.Compute/*`): **intentionally skipped.**
  N/A for corporate — they point at the real `ALTOP-DC01` and build no DC.

## Known gaps — things this harness structurally could NOT capture

The harness runs the **rig's** Terraform; corporate adds resources the rig lacks.
These are NOT in the verified manifest above:

1. **Key Vault** — the rig uses inline test secrets; corporate moves secrets + CA
   trust into Key Vault (`CORPORATE_PORT.md §3`). Captured separately in the Key Vault
   pass below.
2. **Subscription singletons** (RP registration + budget) — gated off; **documented
   from spec, not empirically proven** (can't fail in a sub where they're already done).
3. **CI/CD data-plane** — pushing images (**`AcrPush`** on the ACR) and uploading the
   SPA to `$web` (**`Storage Blob Data Contributor`** on each app storage) happen
   *outside* Terraform (docker push / `az storage blob upload`), so the deploy-RBAC
   harness never touches them. The pipeline identity needs them.
4. **DC / VM** (`Microsoft.Compute/*`) — skipped by instruction (N/A for corporate).

## Key Vault — now INTEGRATED into the modules + runtime-validated (2026-07-01)

The isolated pass below discovered the KV RBAC. Key Vault is now **wired into the real modules**
(`modules/app` shared vault + `modules/django_app` per-app secrets/grants, gated by
`use_key_vault`, default off = rig zero-churn) and **validated end-to-end** in an isolated rig-sub
run (`kvval/`): shared RBAC-mode vault created; deployer self-granted `Key Vault Secrets Officer`
(+ ~90s propagation wait) and wrote each app's secret; app identity granted `Key Vault Secrets
User`; and — the runtime read path — a **running container resolved `DJANGO_SECRET_KEY` from the
vault** (SHA matched the stored value). Deploy role adds `Microsoft.KeyVault/vaults/*`; the
data-plane Secrets Officer/User come via `roleAssignments/write` (so KV needs Decision A1).
**Deferred security decision:** the shared vault gives every app read of every secret — per-app
scoping is the likely production posture. **Finding:** container apps need working VNet DNS (the
on-site DC) to reach KV/AAD, and changing VNet DNS requires recreating the ACA environment.

## Key Vault pass (RBAC-authorization mode)

> Captured with a focused standalone deploy (Key Vault + app identity + secret) as a
> fresh zero-priv SP, mirroring the corporate secrets structural change. **Mode
> matters:** RBAC-authorization mode (Azure's secure default) is assumed; access-policy
> mode avoids the deployer data-plane grant (see note).

**Verified** — reached a clean apply (vault + identity + Secrets-User assignment +
secret) as a fresh zero-priv SP. Sequence of denials:

| Step | Denied action / error | Grant to proceed | Note |
|---|---|---|---|
| Create vault | `Microsoft.KeyVault/vaults/write` | **Contributor** (app RG) — already have | control-plane, covered |
| App identity | `Microsoft.ManagedIdentity/userAssignedIdentities/write` | Contributor | already known |
| Grant identity Secrets User | `Microsoft.Authorization/roleAssignments/write` | UAA / RBAC Admin | the headline again |
| **Write the secret** | **403 `ForbiddenByRbac`** on `…/secrets/getSecret`+`setSecret` (DATA plane) | **`Key Vault Secrets Officer` on the vault, for the DEPLOY principal** | ⚠️ **NEW** — `Contributor` does **not** grant Key Vault data-plane |
| App reads secret at runtime | (n/a at deploy time) | **`Key Vault Secrets User`** on the app identity | assigned via the `roleAssignments/write` above |

**Net-new for corporate (beyond the main manifest):**
1. **`Key Vault Secrets Officer`** — the **deploy principal**, scoped to the vault
   (or app RG). Required to create/update secrets via Terraform **in RBAC mode**.
2. **`Key Vault Secrets User`** — **each app identity**, scoped to the vault (a role
   assignment → the same `roleAssignments/write` already flagged).
3. Vault **control-plane** (`Microsoft.KeyVault/vaults/*`) — already covered by
   `Contributor` on the app RG.

**Mode note.** This is **RBAC-authorization mode** (`enable_rbac_authorization=true`,
Azure's recommended mode). In **access-policy mode** the deployer instead sets an
`access_policy` block (control-plane `…/vaults/accessPolicies/write`, covered by
`Contributor`) and **no separate deployer data-plane role is needed** — simpler, but
access policies are the legacy model. Pick per corporate security's Key Vault standard.

## Operational notes from this run (not permission findings)

- `az role assignment create` is **broken on az 2.87.0** (`MissingSubscription`); the
  harness scripts grant via the raw REST API (`az rest` PUT) instead.
- The ACA env hit a transient **eastus capacity** error (`AKSCapacityHeavyUsage`) — a
  Microsoft regional issue, not RBAC. All permission denials were cleared regardless.

## Custom role JSON (least-privilege alternative to `Contributor`)

The tight app-RG role. `roleAssignments/*` is **split out** — delivered by a separate
`User Access Administrator` grant (the sensitive item corporate negotiates), so this role
is pure resource actions. Includes the **Cdn/WAF** actions (Front Door) that the first cut
omitted (Front Door was covered by `Contributor` at the time).

```jsonc
{
  "Name": "Cloud Port Deploy (app RG)",
  "IsCustom": true,
  "Description": "Minimal control-plane actions to deploy the Cloud Port app surface into a pre-provisioned RG.",
  "Actions": [
    "Microsoft.Resources/subscriptions/resourceGroups/read",
    "Microsoft.OperationalInsights/workspaces/*",
    "Microsoft.ContainerRegistry/registries/*",
    "Microsoft.ManagedIdentity/userAssignedIdentities/read",
    "Microsoft.ManagedIdentity/userAssignedIdentities/write",
    "Microsoft.ManagedIdentity/userAssignedIdentities/delete",
    "Microsoft.ManagedIdentity/userAssignedIdentities/assign/action",
    "Microsoft.App/managedEnvironments/*",
    "Microsoft.App/containerApps/*",
    "Microsoft.Storage/storageAccounts/*",
    "Microsoft.Cdn/profiles/*",                                  // Front Door (added)
    "Microsoft.Network/frontdoorWebApplicationFirewallPolicies/*" // Front Door WAF (added; exact type pending validation)
  ],
  "AssignableScopes": [ "/subscriptions/<sub-id>/resourceGroups/<app-rg>" ]
}
```

Delivered SEPARATELY (the grant to negotiate): `User Access Administrator` on the app RG,
i.e. `Microsoft.Authorization/roleAssignments/{read,write,delete}` — for the AcrPull
assignments. For the network RG, built-in `Network Contributor`
(`4d97b98b-1d4f-4787-a291-c67834d212e7`) is already minimal.

> **Status:** the Cdn/WAF actions are the harness's best enumeration from the observed
> Front Door resources; the **corporate manifest-validation run** (`../corporate/`) confirms
> the exact set (and the precise WAF resource type) by granting this role and applying.

## Finding — `providers.tf` RP-registration list is incomplete

`providers.tf` explicitly registers 7 providers (Network, Compute, App, ContainerRegistry,
OperationalInsights, ManagedIdentity, Consumption) but **omits `Microsoft.Cdn` (Front Door),
`Microsoft.Storage` (SPA + state), `Microsoft.KeyVault`, and `Microsoft.Insights`**. The rig
worked only because that subscription already had them registered — the same-sub blind spot.
A **fresh** subscription would fail "provider not registered" on Cdn/Storage. Corporate must
either extend the explicit registration list or pre-register these four (they won't
self-surface in an already-populated corporate sub either). The validation harness
(`../corporate/00-prep.sh`) pre-registers them as Owner.
