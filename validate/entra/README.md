# `validate/entra` — Entra External ID login demo

The proof artifact for the CIAM prototype: a tiny Flask + MSAL app (not
QuickSignals) that runs OIDC auth-code + PKCE against the External ID tenant and
renders **"✓ You are signed in"**, the **signature-validated JWT + claims**, and a
**Log out** button.

Full run order (tenant → app reg/secret/user flow/user → this app) lives in
[`../../modules/entra_external_id/README.md`](../../modules/entra_external_id/README.md).

Quick start once `scripts/entra_setup.sh` has written `.env` (or `cp .env.example
.env` and fill it):

```bash
python -m venv .venv && . .venv/bin/activate     # Windows: .venv\Scripts\activate
pip install -r requirements.txt
python app.py                                     # http://localhost:8000
```

`.env` holds the client secret and is git-ignored — never commit it.

**Session note:** the app persists only the compact `id_token` in a renamed
cookie. Storing the full MSAL result (access + refresh tokens ≈ 5 KB) overflows
the ~4 KB browser cookie limit, so the browser silently drops it and the app looks
logged-out on reload — a bug to avoid if you lift this pattern elsewhere.
