#!/usr/bin/env bash
# =============================================================================
# Shared helpers for the corporate manifest-validation harness.
# Sourced by 00-prep.sh, create-sp.sh, grant-manifest.sh, run-apply.sh.
# =============================================================================
AZ="${AZ:-az}"
CORP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- config parsing ---------------------------------------------------------
# Single source of truth for identity/naming: corp.tfvars (copied from example).
# Parse a `key = "value"` (or key = value) line from an HCL/tfvars file.
hcl_get() { # file key
  grep -E "^[[:space:]]*$2[[:space:]]*=" "$1" 2>/dev/null | head -1 \
    | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*(#.*)?$//; s/^"//; s/"$//'
}
tfvar() { hcl_get "$CORP_DIR/corp.tfvars" "$1"; }

require_corp_tfvars() {
  [[ -f "$CORP_DIR/corp.tfvars" ]] || {
    echo "ERROR: $CORP_DIR/corp.tfvars not found. Copy corp.tfvars.example -> corp.tfvars and fill in the new sub/tenant."; exit 1; }
}

# Assert the active az context is the NEW subscription/tenant (never the rig).
assert_new_sub() {
  local want_sub want_ten cur_sub cur_ten
  want_sub="$(tfvar subscription_id)"; want_ten="$(tfvar tenant_id)"
  cur_sub="$("$AZ" account show --query id -o tsv 2>/dev/null)"
  cur_ten="$("$AZ" account show --query tenantId -o tsv 2>/dev/null)"
  if [[ "$cur_sub" != "$want_sub" || "$cur_ten" != "$want_ten" ]]; then
    echo "ERROR: active az context is not the target subscription."
    echo "  want: sub=$want_sub tenant=$want_ten"
    echo "  have: sub=$cur_sub tenant=$cur_ten"
    echo "Run:  az login --tenant $want_ten   &&   az account set --subscription $want_sub"
    exit 1
  fi
  echo "Context OK: sub=$cur_sub tenant=$cur_ten"
}

# --- built-in role definition GUIDs (stable across tenants) -----------------
ROLE_READER=acdd72a7-3385-48ef-bd42-f606fba81ae7
ROLE_NETWORK_CONTRIBUTOR=4d97b98b-1d4f-4787-a291-c67834d212e7
ROLE_UAA=18d7d88d-d35e-4fb5-a5c3-7773c20a72d9
ROLE_BLOB_CONTRIB=ba92f5b4-2d11-453d-a403-e96b0029c9fe

# --- REST grant helpers (az role assignment create is broken on az 2.87.0) --
# Create a role ASSIGNMENT. args: principalId  roleGuidOrFullDefId  scope
put_role_assignment() {
  local pid="$1" role="$2" scope="$3" sub roledef ra i
  sub="$(echo "$scope" | sed -E 's#/subscriptions/([^/]+).*#\1#')"
  if [[ "$role" == /* ]]; then roledef="$role"
  else roledef="/subscriptions/$sub/providers/Microsoft.Authorization/roleDefinitions/$role"; fi
  for i in 1 2 3 4 5 6; do
    ra="$(python -c 'import uuid;print(uuid.uuid4())')"
    if "$AZ" rest --method put \
      --url "https://management.azure.com${scope}/providers/Microsoft.Authorization/roleAssignments/${ra}?api-version=2022-04-01" \
      --body "{\"properties\":{\"roleDefinitionId\":\"${roledef}\",\"principalId\":\"${pid}\",\"principalType\":\"ServicePrincipal\"}}" \
      -o none 2>/dev/null; then
      return 0
    fi
    echo "    ...retry $i (principal/roledef may be propagating)"; sleep 10
  done
  echo "    FAILED to assign $roledef @ $scope"; return 1
}

# Create/update a custom role DEFINITION. args: sub roleName actionsCsv description
# Echoes the role definition GUID (deterministic from name so re-runs update).
put_role_definition() {
  local sub="$1" name="$2" actions_csv="$3" desc="${4:-}" guid actions_json
  guid="$(python -c "import uuid,sys;print(uuid.uuid5(uuid.NAMESPACE_DNS,'corp-validate:'+sys.argv[1]))" "$name")"
  actions_json="$(python -c 'import json,sys;print(json.dumps([a for a in sys.argv[1].split(",") if a]))' "$actions_csv")"
  "$AZ" rest --method put \
    --url "https://management.azure.com/subscriptions/${sub}/providers/Microsoft.Authorization/roleDefinitions/${guid}?api-version=2022-04-01" \
    --body "{\"properties\":{\"roleName\":\"${name}\",\"description\":\"${desc}\",\"type\":\"CustomRole\",\"permissions\":[{\"actions\":${actions_json},\"notActions\":[],\"dataActions\":[],\"notDataActions\":[]}],\"assignableScopes\":[\"/subscriptions/${sub}\"]}}" \
    -o none >/dev/null || { echo "FAILED to create role definition '$name'" >&2; return 1; }
  echo "$guid"
}
