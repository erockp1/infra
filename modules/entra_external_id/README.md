# `entra_external_id` — Entra External ID (CIAM) prototype

A **standalone, gated proof** of a *second* identity source for the Altop apps: a
cloud-native **user pool** (the Azure equivalent of an AWS Cognito user pool) for
users who are **not** in the on-prem Active Directory — contractors, external
partners, guest analysts. The existing LDAPS-to-on-prem-AD login is untouched;
this is purely additive and, for now, entirely decoupled from the apps.

**Goal proven here:** as an admin I create a user with a base password, hand it to
the user, and that user can open a login page and receive a **valid JWT**.

**Product:** Microsoft **Entra External ID** (CIAM) — *not* Azure AD B2C, which is
no longer purchasable for new tenants as of May 2025. External ID runs in its own
**external tenant** and natively supports admin-created local accounts with a
temporary password + forced reset on first sign-in.

> This is a POC-gated prototype. Wiring the resulting token into a real Altop
> session (QuickSignals) is a **separate, later step** — deliberately out of scope
> here. The rules that step must follow (how external users map to `AltopPermissions`
> roles) are in **[`WIRING_CONTRACT.md`](WIRING_CONTRACT.md)**, and an effort estimate for
> it is in **[`Entra-preserve-by-username-effort.md`](Entra-preserve-by-username-effort.md)**.
> See also the app repo's `CLAUDE.md` §5 invariants.

> **Status: proven end-to-end on the rig (2026-07-02).** Terraform stood up the
> tenant zero-churn (`3 add / 0 change / 0 destroy`); the script created the app,
> user flow, and admin user; and a real admin-created user signed in through the
> demo (forced password change → validated JWT). The values below are the ones
> actually exercised.

---

## What Terraform owns vs. what the script owns (and why)

| Piece | How it's created | Why |
|---|---|---|
| External ID **tenant** (`ciamDirectories`) | **Terraform** (`azapi`, this module) | Clean ARM resource; the valuable, corporate-swappable IaC. |
| App registration + client secret | **`scripts/entra_setup.sh`** (Graph) | The `azuread` provider can't reliably target an external tenant — app regs land in the WRONG tenant (provider issue #1772). |
| Seed **admin-created user** | `scripts/entra_setup.sh` (Graph `POST /users`) | Local-account `identities` shape isn't modelled by `az ad user create`. |
| Sign-in **user flow** + app association | `scripts/entra_setup.sh` (Graph **beta**) | Wizard-driven in the portal, but the `authenticationEventsFlows` beta API works — the script creates it (`isSignUpAllowed=false` = admin-only). Portal is the fallback if the beta call fails. |
| **Login demo** (login page → JWT) | `validate/entra/` (Flask + MSAL) | The proof artifact. |

This split keeps the Terraform correct and safe (no risk of creating objects in
the wrong tenant) while the whole in-tenant setup is a single reproducible script.

**Non-interactive auth (why the script needs no `az login --tenant`):** the user
who *creates* the tenant is auto-admin of it, so `az account get-access-token
--tenant <external>` mints a Graph token for the external tenant straight from
your existing `az login` session. The script uses that token for every Graph call.

---

## Run order

Everything is gated by `deploy_entra` (default `false`, zero-churn). Set the
rig-only values in your git-ignored `terraform.tfvars` first:

```hcl
deploy_entra               = true
entra_tenant_domain_prefix = "altopx7q3k"   # globally unique, <=10 chars; -> <prefix>.onmicrosoft.com
# entra_tenant_display_name  = "Altop External Access (POC)"
# entra_tenant_country_code  = "US"               # immutable data residency
# entra_tenant_location      = "United States"    # GEO, not an Azure region
```

### 1. Create the tenant (Terraform)

> **Auth:** creating a `ciamDirectories` resource requires a **delegated user
> token** — run this under `az login` **as a user** (not a service principal), in
> the scratch subscription.

```bash
terraform apply -var deploy_entra=true
terraform output entra_external_id      # tenant_id, tenant_domain, authority, resource_group
```

### 2. Create the in-tenant objects (one script)

Run the setup script from the repo root (see its header for all options). No
`az login --tenant` is needed — it mints a Graph token for the new tenant from
your existing session (you're its admin because you created it):

```bash
EXTERNAL_TENANT_ID="$(terraform output -json entra_external_id | python -c 'import sys,json;print(json.load(sys.stdin)["tenant_id"])')" \
TENANT_SUBDOMAIN=altopx7q3k \
DEMO_USER_MAIL=demo.external@example.com \
DEMO_USER_PASSWORD='Base-Password-123!' \
./scripts/entra_setup.sh
```

In one pass it creates the **app registration**, a **client secret** (printed
once), the **service principal**, the admin-only **sign-in user flow** (app
associated, self-service sign-up disabled), and the seed **user** with
`forceChangePasswordNextSignIn = true` — the literal admin-create flow. It writes
a ready-to-run `validate/entra/.env`.

> If the beta user-flow call fails (the API occasionally changes), create it once
> in the portal instead: Entra admin center → **External ID → User flows** →
> *New user flow* → **Email + password** → associate the `altop-external-login-demo`
> app → **disable self-service sign-up**. Everything else the script still does.

### 3. Run the login demo (proves login → JWT)

```bash
cd validate/entra
python -m venv .venv && . .venv/bin/activate    # (Windows: .venv\Scripts\activate)
pip install -r requirements.txt
# .env was written by the script in step 2 (or: cp .env.example .env and fill it)
python app.py               # http://localhost:8000
```

Browse to `http://localhost:8000` → **Sign in** → the External ID hosted page →
sign in as the seed user with the base password → **forced password change** →
you land back on the demo showing **"✓ You are signed in"**, the **validated JWT +
decoded claims**, and a **Log out** button. That page is the proof, and it
survives reloads.

> **Demo session note:** the app persists only the compact **id_token** in a
> renamed cookie. Storing the full MSAL result (access + refresh tokens ≈ 5 KB)
> overflows the ~4 KB browser cookie limit, so the browser silently drops it and
> the app looks logged-out on reload — the bug we hit and fixed.

To also demonstrate the **admin creating a user by hand**, create another user in
the portal (External ID → Users → New user → set a base password, tick
"must change on next sign-in") and sign in as that user.

---

## Corporate port notes

- **Directory RBAC (new ask):** creating the tenant, app registration, and users
  needs **directory** permissions (tenant creation; *Application Administrator* +
  *User Administrator* in the external tenant). The current deploy service
  principal is scoped to resource groups with **no directory roles**
  (`corporate/handover/ROLE_SPEC.md`). This is a net-new access request — see the
  note added there.
- **Values-only swap:** the corporate port is a different `terraform.tfvars`
  (`create_resource_groups=false`, corporate `entra_tenant_*` values) over this
  module — no edits inside the module, per the repo convention.
- **DNS:** runtime token validation resolves `*.ciamlogin.com` /
  `login.microsoftonline.com`; the existing `decouple_cloud_dns=true` path already
  gives the cloud VNet public-name resolution.
- **Redirect URI:** the demo uses `http://localhost:8000/callback`. A hosted
  version (or the eventual QuickSignals wiring) registers its real Front Door
  callback URL instead — add it with `az ad app update --web-redirect-uris`.

## SKU note

`external_tenant_sku_{name,tier}` default to `Standard` / `A0` (the External ID /
CIAM external-tenant SKU; B2C by contrast is `PremiumP1/P2`). If Azure rejects the
SKU in your region/subscription, correct these two vars — they're exposed for
exactly that reason.
