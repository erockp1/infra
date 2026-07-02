"""
Chunk 9 — Entra External ID (CIAM) login demo.

The proof artifact for the standalone external-identity prototype: a tiny,
self-contained web app (NOT QuickSignals) that runs the OIDC Authorization-Code
+ PKCE flow against the External ID tenant and, on success, renders the
signature-validated JWT + its decoded claims. That page IS the proof that an
admin-created user with a base password can sign in and receive a valid token.

Deliberately decoupled: nothing here imports from AltopTradeSupport, mints an
Altop SimpleJWT, or touches AltopPermissions. Wiring the token into a real Altop
session is a separate, later step.

Flow:
  GET /          landing page ("Sign in") OR the signed-in view + logout
  GET /login     msal.initiate_auth_code_flow (PKCE + state + nonce) -> redirect
  GET /callback  msal.acquire_token_by_auth_code_flow -> validates the ID token
                 (signature via JWKS, issuer, nonce) -> stores it -> back to /
  GET /logout    clears the local session

Session note: we persist ONLY the id_token (a compact JWT that already carries
the claims). Storing the full MSAL result (access + refresh tokens) overflows the
~4 KB browser cookie limit, so the browser silently drops the cookie and the app
looks logged-out on every reload. The cookie is also renamed off the default
'session' so a stale localhost cookie can't collide.

Config is read from the environment (populate validate/entra/.env from
`terraform output entra_external_id` + the tail of scripts/entra_setup.sh).
"""
import base64
import json
import os

import msal
from dotenv import load_dotenv
from flask import Flask, redirect, render_template_string, request, session, url_for

# Load validate/entra/.env (populated from `terraform output entra_external_id`
# + scripts/entra_setup.sh) so `python app.py` works without exporting vars.
load_dotenv()

app = Flask(__name__)
app.secret_key = os.environ.get("FLASK_SECRET_KEY", "dev-only-not-a-secret")
# Distinct cookie name so a stale localhost 'session' cookie can't interfere.
app.config["SESSION_COOKIE_NAME"] = "altop_entra_demo"

AUTHORITY = os.environ["ENTRA_AUTHORITY"]          # https://<sub>.ciamlogin.com/<tenant-guid>
CLIENT_ID = os.environ["ENTRA_CLIENT_ID"]
CLIENT_SECRET = os.environ["ENTRA_CLIENT_SECRET"]
REDIRECT_URI = os.environ.get("ENTRA_REDIRECT_URI", "http://localhost:8000/callback")
# Reserved scopes (openid/profile/offline_access) are added by MSAL automatically.
SCOPES = [s for s in os.environ.get("ENTRA_SCOPES", "").split(",") if s.strip()]


def _msal_app():
    # A confidential client: the External ID authority validates the ID token's
    # signature/issuer for us inside acquire_token_by_auth_code_flow.
    return msal.ConfidentialClientApplication(
        CLIENT_ID,
        authority=AUTHORITY,
        client_credential=CLIENT_SECRET,
    )


def _decode_jwt_payload(jwt):
    """Decode a JWT's payload for DISPLAY only (MSAL already validated it at
    callback). Returns the claims dict, or None if it can't be parsed."""
    try:
        payload_b64 = jwt.split(".")[1]
        payload_b64 += "=" * (-len(payload_b64) % 4)  # restore base64 padding
        return json.loads(base64.urlsafe_b64decode(payload_b64))
    except Exception:
        return None


PAGE = """
<!doctype html><meta charset="utf-8">
<title>Altop External Access — login demo</title>
<style>
 body{font:15px/1.5 system-ui,sans-serif;max-width:820px;margin:6vh auto;padding:0 20px;color:#1a1a2e}
 .btn{display:inline-block;background:#2d5be3;color:#fff;padding:11px 22px;border-radius:8px;text-decoration:none;font-weight:600;border:0;cursor:pointer}
 .btn.secondary{background:#eceeffe;color:#2d5be3;border:1px solid #cdd6f5}
 .card{border:1px solid #e2e4ee;border-radius:12px;padding:22px 24px;margin:18px 0}
 pre{background:#0f1226;color:#d6def7;padding:16px;border-radius:8px;overflow:auto;font-size:12.5px}
 h1{font-size:22px} h2{font-size:15px;color:#556} .muted{color:#667}
 code{background:#eef;padding:1px 5px;border-radius:4px}
 .row{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap}
 .badge{display:inline-block;background:#e7f7ee;color:#137a43;padding:3px 10px;border-radius:999px;font-size:12.5px;font-weight:600}
</style>
<h1>Altop External Access <span class="muted">— CIAM login demo</span></h1>
{% if not claims %}
  <div class="card">
    <p>Sign in with an <strong>admin-created external account</strong> (base password
    supplied out-of-band). First sign-in forces a password change.</p>
    <p><a class="btn" href="{{ url_for('login') }}">Sign in</a></p>
  </div>
  <p class="muted">Tenant authority: <code>{{ authority }}</code></p>
{% else %}
  <div class="card">
    <div class="row">
      <div>
        <span class="badge">✓ You are signed in</span>
        <p style="margin:.5em 0 0"><strong>{{ claims.get('name') or claims.get('preferred_username') or 'user' }}</strong>
           &lt;{{ claims.get('email') or claims.get('preferred_username') or '—' }}&gt;</p>
      </div>
      <a class="btn secondary" href="{{ url_for('logout') }}">Log out</a>
    </div>
  </div>
  <div class="card">
    <h2>Decoded ID-token claims (MSAL validated the signature at sign-in)</h2>
    <pre>{{ claims_json }}</pre>
  </div>
  <div class="card">
    <h2>Raw ID token (JWT)</h2>
    <pre style="white-space:pre-wrap;word-break:break-all">{{ id_token }}</pre>
  </div>
{% endif %}
"""


@app.get("/")
def index():
    id_token = session.get("id_token")
    claims = _decode_jwt_payload(id_token) if id_token else None
    return render_template_string(
        PAGE,
        authority=AUTHORITY,
        claims=claims,
        claims_json=json.dumps(claims, indent=2, sort_keys=True) if claims else "",
        id_token=id_token or "",
    )


@app.get("/login")
def login():
    flow = _msal_app().initiate_auth_code_flow(scopes=SCOPES, redirect_uri=REDIRECT_URI)
    session["flow"] = flow  # carries the PKCE verifier + state + nonce to /callback
    return redirect(flow["auth_uri"])


@app.get("/callback")
def callback():
    flow = session.get("flow")
    if not flow:
        return redirect(url_for("index"))
    result = _msal_app().acquire_token_by_auth_code_flow(flow, dict(request.args))
    if "error" in result:
        return (
            f"<pre>Auth error: {result.get('error')}\n"
            f"{result.get('error_description', '')}</pre>",
            400,
        )
    # Persist ONLY the id_token (compact JWT, carries the claims). Storing the full
    # result overflows the 4 KB cookie limit and the browser drops the session.
    session.pop("flow", None)
    session["id_token"] = result.get("id_token")
    return redirect(url_for("index"))


@app.get("/logout")
def logout():
    session.clear()
    return redirect(url_for("index"))


@app.get("/healthz")
def healthz():
    return {"status": "ok"}, 200


if __name__ == "__main__":
    # Port 8000 matches the default redirect URI (http://localhost:8000/callback).
    app.run(host="localhost", port=int(os.environ.get("PORT", "8000")), debug=True)
