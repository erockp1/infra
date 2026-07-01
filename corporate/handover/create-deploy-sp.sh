#!/usr/bin/env bash
# =============================================================================
# Cloud Port — create the deploy service principal and grant it the least-privilege
# RBAC. RUN AS an Azure admin in the CORPORATE subscription. The caller needs:
#   - Entra: Application Administrator (or Cloud Application Administrator) — to
#     create the app registration / service principal.
#   - Azure RBAC: Owner OR User Access Administrator on the subscription — to
#     create the custom role definition and assign roles.
# Reviewed permission set: see ROLE_SPEC.md.
#
#   SUBSCRIPTION_ID=... RG_NET=... RG_APP=... STATE_CONTAINER_ID=... ./create-deploy-sp.sh
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AZ="${AZ:-az}"

# --- CONFIG (corporate values) ----------------------------------------------
SP_NAME="${SP_NAME:-cloudport-deploy}"
SUBSCRIPTION_ID="${SUBSCRIPTION_ID:?set SUBSCRIPTION_ID}"
RG_NET="${RG_NET:?set RG_NET (networking resource group name)}"
RG_APP="${RG_APP:?set RG_APP (app resource group name)}"
# Full resource id of the Terraform state BLOB CONTAINER, e.g.
#   /subscriptions/<s>/resourceGroups/<rg>/providers/Microsoft.Storage/storageAccounts/<acct>/blobServices/default/containers/<container>
STATE_CONTAINER_ID="${STATE_CONTAINER_ID:?set STATE_CONTAINER_ID (tfstate container resource id)}"
# Optional: Key Vault resource id — if set, grant the SP Key Vault Secrets Officer.
KEY_VAULT_ID="${KEY_VAULT_ID:-}"
# DECISION A (see ROLE_SPEC.md): grant roleAssignments/write via User Access Administrator?
GRANT_ROLE_ASSIGNMENTS_WRITE="${GRANT_ROLE_ASSIGNMENTS_WRITE:-false}"
# Create a client secret and print it? (Default true so the run yields a usable credential.
# Set false if you will instead configure a federated credential / OIDC for the pipeline.)
CREATE_CLIENT_SECRET="${CREATE_CLIENT_SECRET:-true}"

APP_ROLE_NAME="Cloud Port Deploy (app RG)"
SUB="/subscriptions/${SUBSCRIPTION_ID}"
# Built-in role definition GUIDs (stable across tenants).
R_READER=acdd72a7-3385-48ef-bd42-f606fba81ae7
R_NETWORK=4d97b98b-1d4f-4787-a291-c67834d212e7
R_BLOB=ba92f5b4-2d11-453d-a403-e96b0029c9fe
R_UAA=18d7d88d-d35e-4fb5-a5c3-7773c20a72d9
R_KV_SECRETS_OFFICER=b86a8fe4-44ce-4948-aee5-eccb2c155cd7

die() { echo "ERROR: $*" >&2; exit 1; }

# --- 0. preflight: context + admin-created prerequisites must exist ----------
echo "=== 0. preflight ==="
"$AZ" account show -o none 2>/dev/null || die "not logged in. Run: az login"
"$AZ" account set --subscription "$SUBSCRIPTION_ID" 2>/dev/null || die "cannot select subscription $SUBSCRIPTION_ID (wrong tenant, or no access)."
for rg in "$RG_NET" "$RG_APP"; do
  "$AZ" group show -n "$rg" -o none 2>/dev/null || die "resource group '$rg' does not exist. The admin must create it first (see README 'The admin creates these first')."
done
SA_NAME="$(echo "$STATE_CONTAINER_ID" | sed -nE 's#.*/storageAccounts/([^/]+)/.*#\1#p')"
[[ -n "$SA_NAME" ]] || die "STATE_CONTAINER_ID doesn't look like a container resource id (no /storageAccounts/<name>/...)."
"$AZ" storage account show -n "$SA_NAME" -o none 2>/dev/null || die "state storage account '$SA_NAME' not found. Create the Terraform state backend first (see README)."
echo "  context + prerequisites OK (RGs: $RG_NET, $RG_APP; state account: $SA_NAME)"

# --- grant helper: retries (fresh SP/role propagation) + REST fallback -------
# args: roleGuid  scope  label   (role must be a GUID; custom role is resolved to its GUID)
grant() {
  local role="$1" scope="$2" label="${3:-$1}" defid ra i
  defid="${SUB}/providers/Microsoft.Authorization/roleDefinitions/${role}"
  for i in 1 2 3 4 5 6; do
    if "$AZ" role assignment create --assignee-object-id "$SP_OID" --assignee-principal-type ServicePrincipal \
         --role "$role" --scope "$scope" -o none 2>/dev/null; then echo "  granted: $label"; return 0; fi
    # REST fallback for the `MissingSubscription` az bug — always uses the GUID-based id.
    ra="$(python -c 'import uuid;print(uuid.uuid4())')"
    if "$AZ" rest --method put \
        --url "https://management.azure.com${scope}/providers/Microsoft.Authorization/roleAssignments/${ra}?api-version=2022-04-01" \
        --body "{\"properties\":{\"roleDefinitionId\":\"${defid}\",\"principalId\":\"${SP_OID}\",\"principalType\":\"ServicePrincipal\"}}" \
        -o none 2>/dev/null; then echo "  granted: $label (REST)"; return 0; fi
    echo "  ...retry $i for '$label' (principal/role may still be propagating)"; sleep 10
  done
  die "could not grant '$label' @ $scope after retries. Confirm you have Owner / User Access Administrator here."
}

# --- 1. create the zero-privilege SP ----------------------------------------
echo "=== 1. create the zero-privilege SP ==="
APP_ID="$("$AZ" ad app list --display-name "$SP_NAME" --query '[0].appId' -o tsv 2>/dev/null || true)"
if [[ -z "$APP_ID" || "$APP_ID" == "null" ]]; then
  APP_ID="$("$AZ" ad app create --display-name "$SP_NAME" --query appId -o tsv)" \
    || die "could not create the app registration. You need Entra 'Application Administrator'."
fi
"$AZ" ad sp show --id "$APP_ID" -o none 2>/dev/null || "$AZ" ad sp create --id "$APP_ID" -o none
SP_OID="$("$AZ" ad sp show --id "$APP_ID" --query id -o tsv)"
echo "  SP appId=$APP_ID  objectId=$SP_OID"

# --- 2. create/update the custom role, then resolve its GUID -----------------
echo "=== 2. create/update the custom role (app-RG least-privilege) ==="
TMP="$(mktemp)"; sed "s#REPLACE_WITH_SUBSCRIPTION_ID#${SUBSCRIPTION_ID}#" "$HERE/cloudport-deploy-role.json" > "$TMP"
if "$AZ" role definition list --name "$APP_ROLE_NAME" --query '[0].roleName' -o tsv 2>/dev/null | grep -q .; then
  "$AZ" role definition update --role-definition "$TMP" -o none || die "could not update the custom role (need Owner / User Access Administrator: roleDefinitions/write)."
  echo "  updated custom role '$APP_ROLE_NAME'"
else
  "$AZ" role definition create --role-definition "$TMP" -o none || die "could not create the custom role (need Owner / User Access Administrator: roleDefinitions/write)."
  echo "  created custom role '$APP_ROLE_NAME'"
fi
rm -f "$TMP"
# Resolve name -> GUID (a role definition's "name" field IS its GUID), retrying for propagation.
APP_ROLE_GUID=""
for i in 1 2 3 4 5 6; do
  APP_ROLE_GUID="$("$AZ" role definition list --name "$APP_ROLE_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
  [[ -n "$APP_ROLE_GUID" ]] && break
  echo "  ...waiting for custom-role propagation ($i)"; sleep 10
done
[[ -n "$APP_ROLE_GUID" ]] || die "custom role did not become resolvable."
echo "  custom role GUID=$APP_ROLE_GUID"

# --- 3. grant the manifest (and nothing else) -------------------------------
echo "=== 3. grant the manifest ==="
grant "$R_READER"       "${SUB}/resourceGroups/${RG_NET}" "Reader @ $RG_NET"
grant "$R_READER"       "${SUB}/resourceGroups/${RG_APP}" "Reader @ $RG_APP"
grant "$R_NETWORK"      "${SUB}/resourceGroups/${RG_NET}" "Network Contributor @ $RG_NET"
grant "$APP_ROLE_GUID"  "${SUB}/resourceGroups/${RG_APP}" "$APP_ROLE_NAME @ $RG_APP"
grant "$R_BLOB"         "$STATE_CONTAINER_ID"             "Storage Blob Data Contributor @ state container"
if [[ -n "$KEY_VAULT_ID" ]]; then
  grant "$R_KV_SECRETS_OFFICER" "$KEY_VAULT_ID" "Key Vault Secrets Officer @ vault"
else
  echo "  (KEY_VAULT_ID not set — default: the deploy creates the shared vault itself"
  echo "   (Microsoft.KeyVault/vaults/* is in the custom role) and self-grants Secrets Officer."
  echo "   Set KEY_VAULT_ID only if an admin pre-creates a vault out-of-band.)"
fi
if [[ "$GRANT_ROLE_ASSIGNMENTS_WRITE" == "true" ]]; then
  grant "$R_UAA" "${SUB}/resourceGroups/${RG_APP}" "User Access Administrator @ $RG_APP"
  echo "  (Decision A: GRANTED — pipeline self-creates AcrPull / KV-Secrets-User assignments)"
else
  echo "  (Decision A: WITHHELD — the pipeline CANNOT create the AcrPull / KV-Secrets-User"
  echo "   assignments; the deploy team must adapt the Terraform to reference pre-created"
  echo "   identities+assignments, and an admin creates them. See ROLE_SPEC.md.)"
fi

# --- 4. audit ---------------------------------------------------------------
echo
echo "=== 4. AUDIT — the SP's role assignments (must equal the manifest, nothing more) ==="
"$AZ" role assignment list --assignee "$APP_ID" --all --query "[].{role:roleDefinitionName, scope:scope}" -o table

# --- 5. credential ----------------------------------------------------------
if [[ "$CREATE_CLIENT_SECRET" == "true" ]]; then
  echo "=== 5. client secret (capture now — shown once; prefer OIDC for CI, see README) ==="
  SECRET="$("$AZ" ad app credential reset --id "$APP_ID" --query password -o tsv)"
  echo "  ARM_CLIENT_ID=$APP_ID"
  echo "  ARM_CLIENT_SECRET=$SECRET"
  echo "  ARM_TENANT_ID=$("$AZ" account show --query tenantId -o tsv)"
  echo "  ARM_SUBSCRIPTION_ID=$SUBSCRIPTION_ID"
else
  echo "Identity only (no secret). Configure a federated credential / OIDC (see README), or"
  echo "re-run with CREATE_CLIENT_SECRET=true. SP appId: $APP_ID"
fi

echo
echo "To remove everything this created:"
echo "  az ad app delete --id $APP_ID"
echo "  az role definition delete --name \"$APP_ROLE_NAME\"   # after its assignments are gone"
