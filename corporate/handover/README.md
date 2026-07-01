# Cloud Port deploy SP — admin handover package

Hand this folder to the Azure admin who provisions service principals and role
assignments in the corporate subscription. It creates **one least-privilege deploy SP**
that the Cloud Port Terraform pipeline runs as. The permission set is **empirically
validated** — a zero-privilege SP with exactly these roles reached a clean `terraform
apply` (Container Apps, ACR, Log Analytics, identities, SPA storage, Front Door + WAF)
with **zero authorization failures**; no `Contributor`, no `Owner`.

## What the deploy creates — and which role authorizes it

The Terraform builds the full application surface across the two resource groups you provision.
This is *why* each role is requested — every resource type below maps to a specific grant, so the
SP holds exactly what it needs to create these and nothing more.

**Networking RG — authorized by `Network Contributor` (grant #2)**
- **Virtual networks** + **subnets** (including the subnet delegated to the Container Apps environment)
- **VNet peering** to the on-site network, a **private DNS zone**, and its VNet links
- **Network security groups** + subnet associations

**App RG — authorized by the custom `Cloud Port Deploy` role (grant #1); the role *assignments* need `roleAssignments/write` (grant #5)**

This RG is the **application tier** — everything that runs the apps and everything they depend on.
The **compute** is a single shared Container Apps environment hosting one Container App per app.
Around it sit the **supporting services** each app needs: the **ACR** that stores their images, a
**Log Analytics** workspace that collects their logs, a **managed identity per app** (its runtime
credential), a **storage account per app** that serves the SPA frontend, and the **shared Key
Vault** holding their secrets. Fronting all of it is the **edge** — an **Azure Front Door** profile
+ **WAF**. Finally, the **role assignments** that wire each app's identity to the ACR (pull) and
Key Vault (read) — plus the deployer's own secret-write grant — are created here too, which is the
one thing that needs `roleAssignments/write` (grant #5). In detail:

| Azure resource | Resource provider | What it's for |
|---|---|---|
| **Log Analytics workspace** | `Microsoft.OperationalInsights` | container logs + metrics |
| **Container Registry (ACR)** | `Microsoft.ContainerRegistry` | stores the app container images |
| **User-assigned managed identities** (one per app) | `Microsoft.ManagedIdentity` | each app's runtime identity — pulls its image, reads its secret |
| **Container Apps environment** | `Microsoft.App/managedEnvironments` | the shared, VNet-integrated compute host |
| **Container Apps** (one per app) | `Microsoft.App/containerApps` | the running Django apps |
| **Storage accounts** (one per app) | `Microsoft.Storage` | serves each app's SPA frontend from the `$web` container |
| **Front Door** profile, endpoints, origin groups, origins, routes, security policy | `Microsoft.Cdn` | the global edge — TLS, caching, path routing |
| **Front Door WAF policy** | `Microsoft.Network/frontdoorWebApplicationFirewallPolicies` | web application firewall |
| **Shared Key Vault** + per-app secrets | `Microsoft.KeyVault` | holds every app's secrets (`use_key_vault=true`) |
| **Role assignments** — AcrPull + Key Vault Secrets User per app identity, plus the deployer's Secrets Officer | `Microsoft.Authorization/roleAssignments` | let each app pull its image + read its secret (**this is grant #5 / Decision A**) |

**Terraform state — authorized by `Storage Blob Data Contributor` (grant #3)**
- Reads/writes the state blob in the pre-created state container (data-plane).

**Not everything above is created on every apply** — a few things are controlled by on/off flags
in the Terraform config:
- **Front Door** (`deploy_frontdoor`) and the **shared Key Vault + secrets** (`use_key_vault`) are
  optional features — both turned **on** for the corporate surface.
- The **Container Apps** come in a **second apply**: the first apply builds everything else, you
  push the app images to the ACR, then set `*_image_pushed=true` and apply again to create the
  running apps. (That second step's image push / SPA upload is why the data-plane grants noted
  later come *after* the first apply.)
- The on-site **DC / VM is never built in corporate** (`deploy_dc=false`) — the apps point at the
  real `ALTOP-DC01`. That's why the role needs no `Microsoft.Compute`.

Full role list + scopes: `ROLE_SPEC.md`.

## Files
| File | For | What |
|------|-----|------|
| `ROLE_SPEC.md` | **security review** | the grant list, the custom-role JSON, the two decisions, honest scope |
| `cloudport-deploy-role.json` | the custom role | app-RG least-privilege role definition |
| `create-deploy-sp.sh` | the admin to run | creates the SP + custom role + all grants; prints an audit list |

## Before running

### The admin creates these first (the SP has no permission to create them)
The deploy SP is deliberately not allowed to create resource groups, register providers, or
stand up storage — those are left out of the least-privilege set. So the admin provisions the
following up front, and the SP is scoped to them:
- **Two resource groups.** The SP builds *into* these (it can't create them):
  - a **networking RG** — will hold the VNet, subnets, NSGs, and private DNS;
  - an **app RG** — will hold the Container Apps environment + apps, ACR, Log Analytics,
    managed identities, SPA storage, and Front Door.
  Name them per your convention; you'll pass the names to the script as `RG_NET` / `RG_APP`.
  ```sh
  az group create -n <rg-net-name> -l <region>
  az group create -n <rg-app-name> -l <region>
  ```
- **A Terraform state** storage account + blob container. Create it once (a dedicated RG is
  cleanest), then pass the **container's full resource id** as `STATE_CONTAINER_ID`:
  ```sh
  SUB=<subscription-id>; LOC=<region>; SA=<globally-unique-name>   # 3-24 lowercase alphanumerics
  az account set --subscription "$SUB"
  az group create -n rg-cloudport-tfstate -l "$LOC"
  az storage account create -n "$SA" -g rg-cloudport-tfstate -l "$LOC" \
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 --allow-blob-public-access false
  az storage account blob-service-properties update -n "$SA" -g rg-cloudport-tfstate --enable-versioning true
  # Create the container via the account KEY — Owner can list keys, but does NOT get blob
  # data-plane by default, so `--auth-mode login` would fail here. (The deploy SP uses AAD
  # at runtime via the Storage Blob Data Contributor grant this package assigns.)
  KEY=$(az storage account keys list -n "$SA" -g rg-cloudport-tfstate --query '[0].value' -o tsv)
  az storage container create -n tfstate --account-name "$SA" --account-key "$KEY"

  # STATE_CONTAINER_ID to pass to the script:
  echo "/subscriptions/$SUB/resourceGroups/rg-cloudport-tfstate/providers/Microsoft.Storage/storageAccounts/$SA/blobServices/default/containers/tfstate"
  ```
- **Pre-registered resource providers** (one-time). The SP does not self-register — Decision B
  in ROLE_SPEC.md. The minimum the deployment needs:
  ```sh
  for rp in Microsoft.Network Microsoft.App Microsoft.ContainerRegistry \
            Microsoft.OperationalInsights Microsoft.ManagedIdentity Microsoft.Storage \
            Microsoft.Cdn; do
    az provider register --namespace "$rp" --wait
  done
  # Add Microsoft.KeyVault when use_key_vault=true (secrets on the shared Key Vault).
  ```
  (Not needed for this scope: `Microsoft.Compute` — only if you ever build a VM;
  `Microsoft.Consumption`/`Microsoft.Insights` — budget/monitoring you own separately, and
  usually auto-registered.)
- **Key Vault — nothing to pre-create.** When secrets are on Key Vault (`use_key_vault=true`),
  the **deploy creates the shared vault itself** (`Microsoft.KeyVault/vaults/*` is in the custom
  role), self-grants Secrets Officer to write secrets, and grants each app identity Secrets User
  to read them — all validated. So the admin does **not** pre-create a vault; just **pre-register
  `Microsoft.KeyVault`** (above) and leave `KEY_VAULT_ID` empty. (Set `KEY_VAULT_ID` only for the
  alternative posture where an admin pre-creates a vault outside the SP's control — see the Key
  Vault note in ROLE_SPEC.md.)

### Decisions to settle before the admin runs the script
These aren't resources — they're answers the admin needs first:
- **Which subscription** Cloud Port deploys into — the deploy team and admin agree on the
  target subscription ID.
- **Decision A — may the deploy pipeline grant roles to the apps?**
  The apps run as managed identities that need two small role grants to work: **AcrPull** (so
  an app can pull its container image from the registry) and, once Key Vault is used, **Key
  Vault Secrets User** (so an app can read its secret). Terraform normally creates these grants
  automatically — but that requires the deploy SP to hold the sensitive *"can assign roles"*
  permission (`Microsoft.Authorization/roleAssignments/write`) on the app RG. Choose one:
  - **Grant it** (`GRANT_ROLE_ASSIGNMENTS_WRITE=true`) — the pipeline creates those two grants
    itself. Simplest; the deploy is self-contained. Trade-off: the SP can assign roles within
    the app RG.
  - **Withhold it** (`GRANT_ROLE_ASSIGNMENTS_WRITE=false`) — more restrictive, but not free:
    it requires a **Terraform change** (the app module must reference pre-created identities
    and not create the assignments) **and** an admin to create those assignments after the ACR
    / Key Vault exist. See the A2 details in ROLE_SPEC.md before choosing it.

  Most teams choose **grant it** (it's RG-scoped, not subscription-wide) unless security
  forbids any role-assignment rights on an automation principal. Security decision — ROLE_SPEC.md.
- **Security sign-off.** Security reviews `ROLE_SPEC.md` (the exact roles being requested)
  and approves before the admin runs anything.

## Run

**Who runs it:** an admin who has **both** (the script checks and fails with a clear message
if not): Entra **Application Administrator** (or Cloud Application Administrator) to create the
SP, and **Owner** or **User Access Administrator** on the subscription to create the custom
role and assign roles. The script also checks up front that the two RGs and the state storage
account already exist (see the prerequisites above) and aborts with a clear message if not.

```sh
export SUBSCRIPTION_ID="<sub>"
export RG_NET="rg-...-net"
export RG_APP="rg-...-app"
export STATE_CONTAINER_ID="/subscriptions/<sub>/resourceGroups/<rg>/providers/Microsoft.Storage/storageAccounts/<acct>/blobServices/default/containers/<container>"
export KEY_VAULT_ID=""                       # leave empty (deploy creates the vault); set only if an admin pre-creates one
export GRANT_ROLE_ASSIGNMENTS_WRITE=false    # Decision A (see ROLE_SPEC.md)
export CREATE_CLIENT_SECRET=true             # true prints a client secret; false = wire OIDC yourself

./create-deploy-sp.sh
```
The script is safe to re-run (it updates the role and re-attaches grants, with retries for
propagation). It prints the SP's full role-assignment list at the end — **verify it matches
ROLE_SPEC.md** before handing the SP identity to the pipeline. Removal commands are printed at
the end too.

**Credential (`CREATE_CLIENT_SECRET`).** `true` (default) resets and prints a client secret —
capture it once and store it in your CI secret store. `false` creates the identity only; you
then add a **federated credential (OIDC)** so the pipeline authenticates with no stored secret,
e.g.:
```sh
az ad app federated-credential create --id <appId> --parameters '{
  "name":"cloudport-ci","issuer":"<your-CI-OIDC-issuer-url>",
  "subject":"<repo:org/repo:ref:refs/heads/main or your CI subject>",
  "audiences":["api://AzureADTokenExchange"]}'
```
OIDC is the recommended posture for CI (no long-lived secret to rotate/leak).

## After the SP is created — the deploy team runs Terraform as the SP

The admin hands back to the deploy team:
- the SP's **app (client) ID** and **client secret** (or the configured federated/OIDC credential),
- the **subscription ID**, **tenant ID**, the two **RG names**, and the **state container id**,
- the **Decision A** choice (and, if withheld, confirmation the A2 setup in ROLE_SPEC.md —
  the Terraform change + the out-of-band assignments — is in place).

The deploy team then runs the Cloud Port Terraform **as the SP** (never as an admin/Owner):
1. **Authenticate as the SP** — set `ARM_CLIENT_ID` / `ARM_CLIENT_SECRET` / `ARM_TENANT_ID` /
   `ARM_SUBSCRIPTION_ID` (or wire OIDC in the CI pipeline).
2. **Backend** — point `terraform init -backend-config=...` at the admin's state
   account/container (`use_azuread_auth = true`; the SP's Storage Blob Data Contributor grant
   covers it).
3. **tfvars** — a corporate `terraform.tfvars` with: the sub/tenant IDs, `name_prefix`, region,
   `create_resource_groups = false`, `manage_subscription_singletons = false`, and the
   handed-over RG names (`rg_net_name`, `rg_app_name`).
4. **Images + SPA** — build + push the app container images to the corporate ACR, upload the
   SPA build to each app's `$web` container, then flip the `*_image_pushed` gates (two-phase
   apply). **Note:** these are **data-plane** actions the deploy *role* does not cover — the
   identity running them needs **AcrPush** (on the ACR) and **Storage Blob Data Contributor**
   (on the SPA storage), granted **after** the first apply creates those resources. See
   "Not covered by this deploy role" in ROLE_SPEC.md.
5. **Deploy** — `terraform plan` then `terraform apply`, as the SP.

A clean apply = the app surface is live under least privilege. **Expect possible Azure Policy
denials on this first real apply** (naming, allowed SKUs/regions, required tags) — those are
Policy exceptions to request from your platform team, separate from RBAC (which this SP has
already proven sufficient).

> Full variable list + the corporate tfvars/backend swaps: **`../../CORPORATE_PORT.md`**.

## Scope note
This proves **RBAC-sufficiency**, not **Azure Policy** compatibility (the validation sub had
no Policy layer; your tenant will). Expect possible Policy denials on the first real apply —
those are Policy exceptions to request, separate from these role actions.
