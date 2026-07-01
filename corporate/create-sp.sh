#!/usr/bin/env bash
# =============================================================================
# Corporate manifest-validation — create the ZERO-PRIVILEGE deploy SP (Owner).
# Explicit app+sp+secret so NO role is ever attached. Asserts the SP has 0 role
# assignments before we grant anything — if not 0, the test is INVALID; abort.
# Writes corporate/sp.env (git-ignored) with the ARM_* creds for run-apply.sh.
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
require_corp_tfvars
assert_new_sub

SP_NAME="${SP_NAME:-corp-deploy-sp}"
SUB="$(tfvar subscription_id)"; TEN="$(tfvar tenant_id)"
SP_ENV="$HERE/sp.env"

APP_ID="$("$AZ" ad app list --display-name "$SP_NAME" --query '[0].appId' -o tsv)"
if [[ -z "$APP_ID" || "$APP_ID" == "null" ]]; then
  echo "Creating app registration '$SP_NAME'..."
  APP_ID="$("$AZ" ad app create --display-name "$SP_NAME" --query appId -o tsv)"
fi
if [[ -z "$("$AZ" ad sp show --id "$APP_ID" --query id -o tsv 2>/dev/null || true)" ]]; then
  echo "Creating service principal..."
  "$AZ" ad sp create --id "$APP_ID" -o none
fi
echo "Resetting client secret..."
SECRET="$("$AZ" ad app credential reset --id "$APP_ID" --query password -o tsv)"
OID="$("$AZ" ad sp show --id "$APP_ID" --query id -o tsv)"

# --- INVALIDATOR GUARD (a): the SP must start with ZERO role assignments -----
COUNT="$("$AZ" role assignment list --assignee "$APP_ID" --all --query 'length(@)' -o tsv 2>/dev/null || echo 0)"
echo "assignments before grants: $COUNT"
if [[ "$COUNT" != "0" ]]; then
  echo "ABORT: SP already has $COUNT role assignment(s). The least-privilege test is only"
  echo "valid from a clean-zero SP. Inspect/clear them, or use a fresh SP_NAME, then re-run."
  exit 1
fi

cat > "$SP_ENV" <<EOF
# Git-ignored. Zero-priv corporate deploy SP — validation only.
export ARM_CLIENT_ID="${APP_ID}"
export ARM_CLIENT_SECRET="${SECRET}"
export ARM_TENANT_ID="${TEN}"
export ARM_SUBSCRIPTION_ID="${SUB}"
export CORP_SP_OBJECT_ID="${OID}"
EOF
echo "Wrote $SP_ENV  (appId=$APP_ID)"
echo "Next: ./corporate/grant-manifest.sh"
