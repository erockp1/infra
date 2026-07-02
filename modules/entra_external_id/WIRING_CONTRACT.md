# Wiring contract — Entra External ID → QuickSignals (the deferred step)

**Status: NOT built.** This prototype (the `entra_external_id` module + `scripts/
entra_setup.sh` + `validate/entra/`) proves the identity pool in isolation and issues
an *Entra* JWT. Translating that into a real Altop session — mapping an external user
to `AltopPermissions` roles and minting the internal SimpleJWT — is a separate step,
to be designed deliberately. This file records the rules that step must follow so they
aren't re-derived later.

> Companion: the same rule is in the session-memory note
> `entra-user-permissions-matching` and in the plan file `right-now-to-gain-peaceful-nova.md`
> (Part D). This repo copy is the durable, version-controlled source of truth.

## How authorization actually works (confirmed against live data, 2026-07-02)

Permissions are **not** carried by Entra or AD — those only *authenticate*. Roles live
in the DB (`AltopPermissions` schema, `MarketData` DB on `altop.database.windows.net`):

```
Users (PK UserID, Username, Email NOT NULL, Password, TokenVersion, ...)
  └─ UserRoles (UserID, RoleName)          composite PK; a user has many roles
       └─ RolePermissions (RoleName, PermissionID)   RoleName FK → Roles (controlled vocab)
            └─ Permission (PermissionID, PermissionName, IsActive)
```

An external user's access is entirely determined by **which `Users` row their login
resolves to** (→ `UserID` → `UserRoles` → permissions). QuickSignals' LDAPS path does
this in `QuickSignals/backend/login/windows_auth.py:334`; the DB-password path in
`login/backends.py:32`.

## The matching rule (what the Entra callback MUST do)

1. **Match on `Username OR Email`** — mirror the LDAPS path, not an email-only lookup.
   Derive the username candidate from the token's email local-part (`epeterson@…` →
   `epeterson`) and the email candidate from the `email` claim:
   `WHERE Username = @user OR Email = @email`.
   This is what makes an account whose *login handle* differs from its *stored email*
   still resolve to the right row.

2. **Require a UNIQUE (=1) match — fail closed.** If the query returns ≠ 1 row, deny +
   log; never take `[0]`. `Email` is `NOT NULL` and fully populated but **not unique and
   has no unique constraint** — 107 users map to only 104 distinct emails (**3 duplicated
   emails**). Taking `[0]` on a duplicate grants the wrong person's permissions.

3. **Reuse, never auto-duplicate.** On a match, reuse its `UserID` → same roles → same
   JWT as LDAPS. Only on a confident *zero-match* may you provision a new row
   (`Users(Username, Email, Password='#')` + explicit `UserRoles`), mirroring the AD
   auto-provision (`windows_auth.py:287`). A fresh row has **no roles** until an admin
   assigns them (18 of 107 users are in exactly this no-roles state today).

4. **Harden the key.** Add a filtered `UNIQUE` index on `Email` (or normalized
   `lower(Email)`) for externally-provisioned users, and/or an `AuthSource`/IdP marker
   column so external users are distinguishable and can't collide with AD users on email.
   (The 3 existing duplicate emails are a latent bug on the DB-password path already,
   independent of this work.)

## Worked example (validated against live data)

`UserID=140`, `Username='epeterson'`, `Email='eric.peterson@altopenergy.com'` (unique),
roles `['HRTool_User']`.

| Entra sign-in email | Email-only lookup | `Username OR Email` lookup | Result |
|---|---|---|---|
| `eric.peterson@altopenergy.com` | matches row 140 | matches row 140 | ✅ same perms as LDAPS |
| `epeterson@altopenergy.com` | **0 rows** (no such email) | matches row 140 via `Username` | ✅ only with the OR-Username rule |

Take-away: an email-only wiring would silently fail (and auto-provision an empty account)
for the common case where someone's handle ≠ their stored email. The `Username OR Email`
rule, with a unique-or-fail guard, is the contract.

## When this gets built

The module outputs (`authority`, `client_id`, client secret) are what the QuickSignals
callback will consume. The insertion point in the app is a new view + route in
`login/urls.py` that, after validating the Entra token, applies the matching rule above,
builds a `CustomUser`, and calls the existing `create_tokens_for_user`
(`login/views.py:51`) — leaving every other login path untouched. See the app repo's
`CLAUDE.md` §5 invariants.
