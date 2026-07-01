#!/usr/bin/env bash
# =============================================================================
# Corporate manifest-validation — run terraform AS THE ZERO-PRIV SP.
#   ./corporate/run-apply.sh            # plan
#   ./corporate/run-apply.sh apply      # apply
#
# INVALIDATOR GUARD (b): the apply MUST run as the SP, never as Owner. Terraform
# authenticates via ARM_* (SP client-secret) from sp.env. A preflight SP-login into
# a throwaway AZURE_CONFIG_DIR asserts the resolved identity is the SP itself
# (type=servicePrincipal, name=appId) — abort otherwise. No CLI/Owner fallback.
# Isolated state (backend.corp.hcl, key corp.tfstate) + TF_DATA_DIR=.terraform-corp.
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
ROOT="$(cd "$HERE/.." && pwd)"
TERRAFORM="${TERRAFORM:-/c/Terraform/terraform.exe}"; command -v "$TERRAFORM" >/dev/null 2>&1 || TERRAFORM="terraform"
ACTION="${1:-plan}"
LOG="$HERE/last-apply.log"

[[ -f "$HERE/sp.env" ]] || { echo "Missing sp.env — run create-sp.sh + grant-manifest.sh first."; exit 1; }
source "$HERE/sp.env"
[[ -n "${ARM_CLIENT_ID:-}" && -n "${ARM_CLIENT_SECRET:-}" ]] || { echo "sp.env missing ARM_CLIENT_ID/SECRET."; exit 1; }
BACKEND="$HERE/backend.corp.hcl"; TFVARS="$HERE/corp.tfvars"
[[ -f "$BACKEND" ]] || { echo "Missing backend.corp.hcl — run 00-prep.sh."; exit 1; }
[[ -f "$TFVARS" ]]  || { echo "Missing corp.tfvars."; exit 1; }

# --- Preflight: prove the creds resolve to the SP (in an isolated az config) ---
TMP_AZ="$(mktemp -d)"
export AZURE_CONFIG_DIR="$TMP_AZ"
cleanup() { rm -rf "$TMP_AZ" 2>/dev/null || true; }
trap cleanup EXIT
"$AZ" login --service-principal -u "$ARM_CLIENT_ID" -p "$ARM_CLIENT_SECRET" --tenant "$ARM_TENANT_ID" --allow-no-subscriptions -o none
WHO="$("$AZ" account show --query 'user.name' -o tsv 2>/dev/null)"
TYPE="$("$AZ" account show --query 'user.type' -o tsv 2>/dev/null)"
if [[ "$TYPE" != "servicePrincipal" || "$WHO" != "$ARM_CLIENT_ID" ]]; then
  echo "ABORT: preflight identity is not the deploy SP (type=$TYPE name=$WHO). Refusing to run."
  exit 1
fi
echo "AUTH: servicePrincipal $ARM_CLIENT_ID  (sub $ARM_SUBSCRIPTION_ID)"

# --- Isolation: separate data dir + hide the rig's terraform.tfvars during the run
export TF_DATA_DIR=".terraform-corp"
cd "$ROOT"
RIGVARS="$ROOT/terraform.tfvars"; HIDDEN="$ROOT/terraform.tfvars.corp-hidden"
if [[ -f "$RIGVARS" ]]; then mv "$RIGVARS" "$HIDDEN"; trap 'mv "$HIDDEN" "$RIGVARS" 2>/dev/null || true; cleanup' EXIT INT TERM; fi

if [[ ! -d "$TF_DATA_DIR" ]]; then
  echo "Initializing corp backend (key corp.tfstate)..."
  "$TERRAFORM" init -reconfigure -input=false -backend-config="$BACKEND"
fi

echo "Running terraform $ACTION as SP $ARM_CLIENT_ID ..."
case "$ACTION" in
  plan)    "$TERRAFORM" plan    -input=false -no-color -var-file="$TFVARS" 2>&1 | tee "$LOG" ;;
  apply)   "$TERRAFORM" apply   -input=false -no-color -auto-approve -var-file="$TFVARS" 2>&1 | tee "$LOG" ;;
  destroy) "$TERRAFORM" destroy -input=false -no-color -auto-approve -var-file="$TFVARS" 2>&1 | tee "$LOG" ;;
  *)       echo "Usage: $0 [plan|apply|destroy]"; exit 2 ;;
esac
echo
echo "Saved to $LOG. If it failed with AuthorizationFailed, add the action to the custom role"
echo "in disco/discovered-roles.md, re-run grant-manifest.sh, then re-apply."
