# Effort estimate — wire Entra login into QuickSignals, preserving permissions by Username/Email

**Question this answers:** how much work is it to wire the Entra External ID pool into
QuickSignals so a user (e.g. `epeterson`) can log in through Entra and get the **same
`AltopPermissions` roles they get over LDAPS**?

**Bottom line:** ~**1 day of focused work** for a working proof (log in via Entra as
`epeterson` → land in QuickSignals with the real `HRTool_User` permission). It's small
because every *risky* unknown is already retired — what remains is mostly plumbing.

> Companion docs: **[`WIRING_CONTRACT.md`](WIRING_CONTRACT.md)** (the identity-matching rule
> this effort implements) and **[`README.md`](README.md)** (the proven prototype). Estimates
> here are engineering judgment for planning, not a formal task-tracker figure.

---

## Why it's small — what's already proven / reusable

- **OIDC mechanics are proven.** `validate/entra/app.py` is a working auth-code + PKCE
  client against the live tenant; the QuickSignals callback view is ~90% the same code.
- **Tenant, app registration, client secret, sign-in user flow, and a user all exist.**
- **The clean handoff exists.** The callback resolves the `Users` row and calls the
  existing `create_tokens_for_user` (`QuickSignals/backend/login/views.py:51`), so every
  downstream endpoint (`CustomJWTAuthentication`, permission checks, refresh cookie,
  `TokenVersion` revocation) is unchanged.
- **The matching rule is already specified** ([`WIRING_CONTRACT.md`](WIRING_CONTRACT.md)),
  and `epeterson`'s row is **unique** (`Username='epeterson'`, `Email='eric.peterson@
  altopenergy.com'`, one row) — so **no data-hardening is required for this login to
  resolve correctly.**
- **Front Door already routes it.** `/login/entra/*` falls under the existing `/login/*`
  API route to the container app — no edge/routing change.

## What's left (the ~1 day)

| Piece | Work | Size |
|---|---|---|
| Backend: `entra_auth.py` + two views (`/login/entra/start`, `/login/entra/callback`) + route in `login/urls.py` | Adapt the proven demo into the `login` app; carry PKCE state in a stateless, signed, HttpOnly cookie (honors the stateless-replica invariant) | ~½ day |
| Resolve-user (the contract) | `WHERE Username=@user OR Email=@email`, require exactly **1** row (fail closed otherwise), reuse the existing role/permission queries → `create_tokens_for_user` | ~1 hr |
| Infra: feed `ENTRA_*` config + client secret into the QuickSignals container app (`modules/django_app` `extra_env` + a new secret, like `ldap-bind-password`); add the Front Door callback URL to the app registration's redirect URIs | tfvars + one module edit + one `az ad app update` | ~1–2 hrs |
| Build image + deploy + test the round trip | Per the deploy gotchas: build local + push (ACR Tasks blocked on the rig sub), DC VM up for VNet DNS | ~1–2 hrs |
| Frontend: a public "Sign in with your Altop account" page/button hitting `/login/entra/start/` | Optional for the proof — the callback sets the refresh cookie and the existing silent-refresh logs the user in | ~½ hr or skip |

## What would expand it (toward production — NOT needed for the proof)

Roughly another **1–2 days**:

- **Data hardening so *everyone* resolves safely, not just `epeterson`:** a filtered
  `UNIQUE` index on `Email` (or `lower(Email)`) and/or an `AuthSource`/IdP marker column
  (the schema has 3 duplicate emails and no uniqueness constraint today — see the contract).
- **Secret management:** move the Entra client secret to Key Vault (`use_key_vault=true`)
  instead of an inline container-app secret.
- **A QuickSignals-specific app registration** (the prototype reuses the demo app reg).
- **Hosted-page branding + MFA**, error/edge handling, and **BalDay parity** (its `login`
  app is a byte-identical twin — a near-mechanical copy).
- **Tests** for the resolve-by-Username-OR-Email path (including the unique-or-fail guard).

## Net

The bulk of the ~1 day is the ~½-day backend view plus the deploy/test loop; the auth logic
itself is largely a copy of the proven demo plus the ~1-hour resolve-by-`Username OR Email`
step. This is the step that first modifies QuickSignals' `login` app (new views/route/
config) — it should be designed deliberately (see the app repo's `CLAUDE.md` §5 invariants),
not folded in ad hoc.
