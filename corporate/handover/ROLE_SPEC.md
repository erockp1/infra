# Cloud Port deploy principal — RBAC request (for security review)

**What is being requested:** a single service principal ("Cloud Port deploy SP") that a
Terraform pipeline uses to deploy the Cloud Port application surface into resource groups
you provision. The set below is **least-privilege** and was **empirically validated**: in a
fresh subscription, a zero-privilege SP granted *exactly* these roles reached a clean
`terraform apply` (Container Apps env + apps, ACR, Log Analytics, managed identities, SPA
storage, Front Door + WAF) with **zero `AuthorizationFailed`**. No `Contributor`, no `Owner`.

## The grants

| # | Role | Scope | Why |
|---|------|-------|-----|
| 1 | **`Cloud Port Deploy (app RG)`** (custom, JSON below) | the **app resource group** | the app-tier resource writes — Container Apps, ACR, Log Analytics, managed identities, SPA storage, Front Door + WAF, **and the shared Key Vault** (`Microsoft.KeyVault/vaults/*`) |
| 2 | **Network Contributor** (built-in) | the **network resource group** | VNet, subnets, NSGs, private DNS, peering/links |
| 3 | **Storage Blob Data Contributor** (built-in) | the **Terraform state blob container** | read/write remote state (data-plane; management-plane roles do NOT grant this) |
| 4 | **Reader** (built-in) | each RG above | resolve the RGs as data sources (optional — subsumed by #1/#2, included for clarity) |
| 5 | **`Microsoft.Authorization/roleAssignments/write`** (via **User Access Administrator**) | the app RG | **DECISION A** — see below. Now also carries the **Key Vault** grants (below) |

All grants are validated. Key Vault is **integrated + validated end-to-end** (secret written to
the vault → running container resolved `DJANGO_SECRET_KEY` from it via its identity).

The deploy pipeline runs **as the SP**, authenticating with its client secret or (preferred)
a **federated credential / OIDC** — no interactive login, no standing Owner.

## Key Vault — integrated + validated

Secrets now live in **one shared Key Vault** (RBAC mode) that all apps read from. The
**validated** model has the deploy SP do it all, in one apply:
- **Create the vault** — `Microsoft.KeyVault/vaults/*`, in the custom role (grant #1).
- **Self-grant `Key Vault Secrets Officer`** (data-plane) so it can write secrets, then **write
  each app's secret** into the vault. RBAC propagation is handled by a ~90s wait.
- **Grant each app's managed identity `Key Vault Secrets User`** so the running container
  resolves its secret at startup.

The two grants are `roleAssignments/write`, so **Key Vault requires Decision A1** (grant #5). If
security withholds `roleAssignments/write` (A2), an admin must pre-create the vault + the two
role assignments out-of-band. `create-deploy-sp.sh` also grants `Key Vault Secrets Officer` when
`KEY_VAULT_ID` is set (useful if you pre-create the vault instead).

**DEFERRED security decision — shared vault, shared read.** Every app identity gets Secrets User
on the *whole* vault, so any app can read any app's secret. That's fine for validation; the
production posture is likely **per-app scoping** (a vault per app, or secret-scoped grants).
Flagged, not silently assumed.

**Networking dependency (a finding — addressed; one corporate decision remains).** Reading a secret
at runtime needs more than the RBAC grant: the app must **resolve DNS** for two *public* endpoints —
Entra ID (`login.microsoftonline.com`, for a token) and the vault (`<name>.vault.azure.net`).

- **The old shortcut (rig default):** the cloud VNet pointed **all** DNS at the on-site DC, so
  every public lookup forwarded over the WAN through the DC. That couples cloud-native services
  (Key Vault, Entra, ACR, Storage) to the DC + hybrid link being up, and adds latency. (A DC-less
  test failed exactly here — the container couldn't resolve `login.microsoftonline.com`.)
- **Fix — implemented + validated (`decouple_cloud_dns=true`, "option B"):** the cloud VNet uses
  **Azure-default DNS** for public/Azure names and resolves the DC FQDN via a **pinned private-zone
  A record**, so public DNS no longer depends on the DC. Validated end-to-end: a running container
  resolved **both** `dc01.<realm>` (private zone → `10.60.1.10`) **and** `login.microsoftonline.com`
  (Azure DNS), and read its Key Vault secret over that path.
- **Corporate decision — B vs A.** B fits a **single DC referenced by FQDN** (today's `LDAP_HOST`).
  If corporate AD expects standard **SRV-based DC discovery** (multiple DCs, `_ldap._tcp.<domain>`),
  a single A record isn't enough — use **option A: an Azure DNS Private Resolver + a forwarding
  ruleset** that conditional-forwards the AD zone to real DNS servers and defaults everything else
  to Azure DNS. **Ask corporate AD: a named DC, or SRV-based discovery?**
- **Build-time constraint — decide before building the corporate ACA env.** A Container Apps
  environment reads the VNet's DNS **once, at creation**; changing it later requires **recreating
  the environment**. So the DNS strategy (B or A) must be set *before* the ACA env is built.

## Not covered by this deploy role (separate grants — flag for planning)
- **CI image push + SPA upload (data-plane).** This deploy role is **control-plane only**. The
  pipeline steps that **push container images to ACR** and **upload the SPA to the `$web`
  container** need **AcrPush** (on the ACR) and **Storage Blob Data Contributor** (on each app's
  SPA storage account) — data-plane roles on whichever identity runs those steps (often this
  same SP). They can only be granted **after** the ACR / storage exist (first apply creates
  them), so they're a post-first-apply step, not part of SP creation.
- **Entra External ID / CIAM prototype (`deploy_entra`, Chunk 9) — DIRECTORY roles, net-new.**
  Standing up the external-user pool needs **directory** permissions this deploy role deliberately
  does **not** carry (it is RG-scoped, no directory roles):
  1. **Create the external tenant** (`Microsoft.AzureActiveDirectory/ciamDirectories`) — the ARM
     call requires a **delegated user token**, i.e. an **admin user**, *not* the deploy SP /
     app-only token. Register the `Microsoft.AzureActiveDirectory` resource provider up front
     (Decision B list).
  2. **Application Administrator** *in the external tenant* — to create the app registration +
     client secret (`scripts/entra_setup.sh`).
  3. **User Administrator** *in the external tenant* — to create the admin-managed external users.

  These are done by an admin against the **external tenant** (a separate directory from the
  workforce tenant), not by the RG-scoped pipeline SP. The user-flow step is portal-manual. See
  `modules/entra_external_id/README.md`. This is a distinct access request to raise for the
  corporate port; it does not change the deploy SP's role set above.

## Two decisions security must make

**Decision A — `roleAssignments/write`.** Terraform self-creates two role assignments during
deploy: **AcrPull** for each app's managed identity (to pull its image) and **Key Vault
Secrets User** for each app identity (to read its secret). That requires the SP to hold
`Microsoft.Authorization/roleAssignments/write` on the app RG (grant #5, via User Access
Administrator).
- **Option A1 (grant it):** simplest; the pipeline is self-contained. The SP can assign roles
  **only within the app RG** (grant #5 is RG-scoped, not subscription-wide).
- **Option A2 (withhold it):** more restrictive, and **not free** — note the sequencing. The
  AcrPull assignment targets the ACR, which the *pipeline* creates, so you can't simply
  pre-create the assignment up front. Withholding requires **both**:
  1. a **Terraform change** by the deploy team — the app module must *reference* pre-created
     managed identities and **not** create the AcrPull / Key Vault Secrets User assignments
     itself; and
  2. an **admin** to create those two assignments out-of-band **after** the ACR / Key Vault
     exist (i.e. a staged first deploy, or pre-created shared identities).

  Most teams choose **A1** (RG-scoped) unless security forbids any `roleAssignments/write` on
  an automation principal. `create-deploy-sp.sh` sets the grant via
  `GRANT_ROLE_ASSIGNMENTS_WRITE=true|false`; choosing `false` commits you to the A2 work above.

**Decision B — provider registration + budget (subscription-scoped).** A fresh subscription
needs these resource providers registered (the minimum this deployment uses): **Microsoft.Network,
App, ContainerRegistry, OperationalInsights, ManagedIdentity, Storage, Cdn** — plus
**Microsoft.KeyVault** once secrets move to Key Vault. The deploy SP does **not** register them
(the deployment runs with `manage_subscription_singletons=false`). **You pre-register them**
(one-time, `az provider register`), and you own any subscription budget. No subscription-scoped
grant to the SP. (`Microsoft.Compute`/`Consumption`/`Insights` are not needed for this scope —
VM-only / budget / monitoring, which you own separately.)
> Validated aside: an SP *can* self-register with `*/register/action`, but the recommended
> corporate posture is admin pre-registration — so no `*/register/action` on the deploy SP.

## The custom role (grant #1)

`cloudport-deploy-role.json` (replace the subscription ID in `AssignableScopes`):

```jsonc
{
  "Name": "Cloud Port Deploy (app RG)",
  "IsCustom": true,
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
    "Microsoft.Cdn/profiles/*",                                    // Front Door
    "Microsoft.Network/frontdoorWebApplicationFirewallPolicies/*", // Front Door WAF
    "Microsoft.KeyVault/vaults/*"                                  // shared Key Vault
  ],
  "AssignableScopes": [ "/subscriptions/<sub-id>" ]
}
```

The `*` verbs can be narrowed to explicit `read`/`write`/`delete`/`action` sets if you prefer;
the wildcards above are what was validated. `assign/action` on managed identities is required
so the Container App can attach its identity.

## Honest scope

This set is **RBAC-proven** — sufficient for the SP to build the surface with least privilege.
Two boundaries to keep in mind:
- **No Azure Policy layer** in the validation subscription (yours will have one). Policy denials
  (naming, allowed SKUs/regions, required tags, etc.) are a separate axis from RBAC and may
  surface on the first real apply — those are Policy exceptions to request, not missing role
  actions.
- **No subscription-scoped grant.** The SP holds only RG- and resource-scoped roles. This is
  intentional and matched validation, but the validated SP happened to also carry a
  subscription-scoped registration role; a pure RG-only SP was not independently exercised. If a
  subscription-level *read* denial appears on the first apply, add built-in **Reader at
  subscription scope** (read-only, low-risk).
