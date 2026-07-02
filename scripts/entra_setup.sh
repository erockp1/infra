#!/usr/bin/env bash
# =============================================================================
# Chunk 9 — create the objects INSIDE the Entra External ID (CIAM) tenant that
# Terraform can't reliably manage: app registration, client secret, sign-in user
# flow, and a seed admin-created user. Run this AFTER
# `terraform apply -var deploy_entra=true` has created the tenant.
#
# WHY A SCRIPT (not Terraform): the azuread provider can't reliably target an
# External ID external tenant via a provider alias — app registrations silently
# land in the WRONG (home) tenant (hashicorp/terraform-provider-azuread#1772).
# We call Microsoft Graph directly with a token scoped to the external tenant.
#
# NON-INTERACTIVE (proven): because the user who CREATED the tenant is auto-admin
# of it, `az account get-access-token --tenant <external>` mints a Graph token for
# it from your EXISTING `az login` session — no `az login --tenant` switch needed.
# (If you are NOT that user, or the token call is denied, run
# `az login --tenant <external-tenant-id> --allow-no-subscriptions` first; this
# script then still works because it only uses the minted Graph token.)
#
# Idempotent: re-running reuses the app / user flow by display name and the user
# by sign-in email; it always mints a FRESH client secret (printed once).
#
# USAGE:
#   EXTERNAL_TENANT_ID=<guid> \        # terraform output -json entra_external_id | jq -r .tenant_id
#   TENANT_SUBDOMAIN=<prefix> \        # the <prefix> of <prefix>.onmicrosoft.com
#   DEMO_USER_PASSWORD='<base-pw>' \   # the base password to hand the user
#   ./scripts/entra_setup.sh
# =============================================================================
set -euo pipefail
AZ="${AZ:-az}"

# --- CONFIG ------------------------------------------------------------------
EXTERNAL_TENANT_ID="${EXTERNAL_TENANT_ID:?set EXTERNAL_TENANT_ID (terraform output entra_external_id)}"
TENANT_SUBDOMAIN="${TENANT_SUBDOMAIN:?set TENANT_SUBDOMAIN (the <prefix> of <prefix>.onmicrosoft.com)}"
APP_NAME="${APP_NAME:-altop-external-login-demo}"
REDIRECT_URI="${REDIRECT_URI:-http://localhost:8000/callback}"
FLOW_NAME="${FLOW_NAME:-Altop External Sign-in}"
DEMO_USER_NAME="${DEMO_USER_NAME:-Demo External User}"
DEMO_USER_MAIL="${DEMO_USER_MAIL:-demo.external@example.com}"   # the sign-in email
DEMO_USER_PASSWORD="${DEMO_USER_PASSWORD:?set DEMO_USER_PASSWORD (the base password to hand the user)}"

TENANT_DOMAIN="${TENANT_SUBDOMAIN}.onmicrosoft.com"
AUTHORITY="https://${TENANT_SUBDOMAIN}.ciamlogin.com/${EXTERNAL_TENANT_ID}"
G="https://graph.microsoft.com/v1.0"
GB="https://graph.microsoft.com/beta"

jqpy() { python -c "import sys,json;d=json.load(sys.stdin);print($1)"; }

# --- Graph token scoped to the EXTERNAL tenant -------------------------------
echo ">> minting a Graph token for ${TENANT_DOMAIN} from the current az session"
TOKEN="$($AZ account get-access-token --tenant "$EXTERNAL_TENANT_ID" --resource https://graph.microsoft.com --query accessToken -o tsv 2>/dev/null || true)"
if [[ -z "$TOKEN" ]]; then
  echo "ERROR: couldn't get a Graph token for tenant ${EXTERNAL_TENANT_ID}." >&2
  echo "       Are you an admin of it? If not, run:" >&2
  echo "         az login --tenant ${EXTERNAL_TENANT_ID} --allow-no-subscriptions" >&2
  exit 1
fi
auth=(-H "Authorization: Bearer ${TOKEN}" -H "Content-Type: application/json")
qauth=(-H "Authorization: Bearer ${TOKEN}")

# --- 1. App registration (idempotent by display name) ------------------------
APP_OID="$(curl -sG "${qauth[@]}" "${G}/applications" \
  --data-urlencode "\$filter=displayName eq '${APP_NAME}'" --data-urlencode "\$select=id" \
  | jqpy 'd.get("value",[{}])[0].get("id","") if d.get("value") else ""')"
if [[ -z "$APP_OID" ]]; then
  echo ">> creating app registration ${APP_NAME}"
  RESP="$(curl -s "${auth[@]}" -X POST "${G}/applications" -d "{
    \"displayName\": \"${APP_NAME}\",
    \"signInAudience\": \"AzureADMyOrg\",
    \"web\": { \"redirectUris\": [\"${REDIRECT_URI}\"] }
  }")"
  APP_OID="$(echo "$RESP" | jqpy 'd["id"]')"
else
  echo ">> reusing app registration (${APP_OID}); ensuring redirect URI"
  curl -s "${auth[@]}" -X PATCH "${G}/applications/${APP_OID}" \
    -d "{\"web\":{\"redirectUris\":[\"${REDIRECT_URI}\"]}}" >/dev/null
fi
APP_ID="$(curl -sG "${qauth[@]}" "${G}/applications/${APP_OID}" --data-urlencode "\$select=appId" | jqpy 'd["appId"]')"
echo "   appId (client_id) = ${APP_ID}"

# --- 2. Service principal (needed to sign in) --------------------------------
SP_ID="$(curl -sG "${qauth[@]}" "${G}/servicePrincipals" \
  --data-urlencode "\$filter=appId eq '${APP_ID}'" --data-urlencode "\$select=id" \
  | jqpy 'd.get("value",[{}])[0].get("id","") if d.get("value") else ""')"
if [[ -z "$SP_ID" ]]; then
  echo ">> creating service principal"
  curl -s "${auth[@]}" -X POST "${G}/servicePrincipals" -d "{\"appId\":\"${APP_ID}\"}" >/dev/null
else
  echo ">> service principal already present"
fi

# --- 3. Sign-in user flow (admin-only; associate the app) --------------------
# Graph BETA. isSignUpAllowed=false => only admin-created users can sign in.
FLOW_ID="$(curl -sG "${qauth[@]}" "${GB}/identity/authenticationEventsFlows" \
  --data-urlencode "\$filter=displayName eq '${FLOW_NAME}'" --data-urlencode "\$select=id" \
  | jqpy 'd.get("value",[{}])[0].get("id","") if d.get("value") else ""' 2>/dev/null || true)"
if [[ -z "$FLOW_ID" ]]; then
  echo ">> creating sign-in user flow '${FLOW_NAME}' (admin-only) + associating the app"
  FRESP="$(curl -s "${auth[@]}" -X POST "${GB}/identity/authenticationEventsFlows" -d "{
    \"@odata.type\": \"#microsoft.graph.externalUsersSelfServiceSignUpEventsFlow\",
    \"displayName\": \"${FLOW_NAME}\",
    \"priority\": 500,
    \"onInteractiveAuthFlowStart\": { \"@odata.type\": \"#microsoft.graph.onInteractiveAuthFlowStartExternalUsersSelfServiceSignUp\", \"isSignUpAllowed\": false },
    \"onAuthenticationMethodLoadStart\": { \"@odata.type\": \"#microsoft.graph.onAuthenticationMethodLoadStartExternalUsersSelfServiceSignUp\", \"identityProviders\": [ { \"id\": \"EmailPassword-OAUTH\" } ] },
    \"onAttributeCollection\": { \"@odata.type\": \"#microsoft.graph.onAttributeCollectionExternalUsersSelfServiceSignUp\", \"attributes\": [ { \"id\": \"email\" } ], \"attributeCollectionPage\": { \"views\": [ { \"inputs\": [ { \"attribute\": \"email\", \"label\": \"Email\", \"inputType\": \"text\", \"hidden\": true, \"editable\": false, \"writeToDirectory\": true, \"required\": true, \"validationRegEx\": \"^.*\" } ] } ] } },
    \"conditions\": { \"applications\": { \"includeApplications\": [ { \"appId\": \"${APP_ID}\" } ] } }
  }")"
  echo "$FRESP" | python -c 'import sys,json;d=json.load(sys.stdin);print("   flow id =",d["id"]) if "id" in d else print("   FLOW ERROR (create in portal instead):",json.dumps(d.get("error",d)))' || true
else
  echo ">> user flow '${FLOW_NAME}' already present (${FLOW_ID})"
fi

# --- 4. Seed demo user (admin-created, base password, force change) -----------
echo ">> creating admin-managed user ${DEMO_USER_MAIL} (must change password on first sign-in)"
URESP="$(curl -s "${auth[@]}" -X POST "${G}/users" -d "{
  \"accountEnabled\": true,
  \"displayName\": \"${DEMO_USER_NAME}\",
  \"mailNickname\": \"$(echo "$DEMO_USER_MAIL" | cut -d@ -f1)\",
  \"identities\": [ {\"signInType\":\"emailAddress\",\"issuer\":\"${TENANT_DOMAIN}\",\"issuerAssignedId\":\"${DEMO_USER_MAIL}\"} ],
  \"passwordProfile\": {\"password\":\"${DEMO_USER_PASSWORD}\",\"forceChangePasswordNextSignIn\": true}
}")"
echo "$URESP" | python -c 'import sys,json;d=json.load(sys.stdin);print("   user id =",d["id"]) if "id" in d else print("   note:",json.dumps(d.get("error",d).get("message",d) if isinstance(d.get("error"),dict) else d))' || true

# --- 5. Client secret (fresh; printed once) ----------------------------------
echo ">> adding client secret"
SECRET="$(curl -s "${auth[@]}" -X POST "${G}/applications/${APP_OID}/addPassword" -d '{"passwordCredential":{"displayName":"demo"}}' | jqpy 'd["secretText"]')"

# --- 6. Summary + demo-app .env ----------------------------------------------
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_PATH="${HERE}/validate/entra/.env"
cat > "$ENV_PATH" <<ENV
ENTRA_AUTHORITY=${AUTHORITY}
ENTRA_CLIENT_ID=${APP_ID}
ENTRA_CLIENT_SECRET=${SECRET}
ENTRA_REDIRECT_URI=${REDIRECT_URI}
ENTRA_SCOPES=email
FLASK_SECRET_KEY=$(head -c 32 /dev/urandom 2>/dev/null | base64 2>/dev/null || echo change-me-dev-only)
ENV

cat <<SUMMARY

============================================================================
 Entra External ID setup complete (wrote ${ENV_PATH}, git-ignored).

   External tenant : ${TENANT_DOMAIN}  (${EXTERNAL_TENANT_ID})
   App (client) ID : ${APP_ID}
   Authority       : ${AUTHORITY}
   Redirect URI    : ${REDIRECT_URI}
   Sign-in flow    : ${FLOW_NAME}  (admin-only; self-service sign-up disabled)
   Demo user       : ${DEMO_USER_MAIL}  (base password as supplied; reset forced)

 Next: run the login demo -> cd validate/entra && python app.py -> http://localhost:8000
 (The client secret is written to .env and shown ONCE below — copy it if needed.)
   ENTRA_CLIENT_SECRET=${SECRET}
============================================================================
SUMMARY
