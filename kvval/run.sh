#!/usr/bin/env bash
# =============================================================================
# Integrated shared-Key-Vault validation — runs the REAL root Terraform with
# use_key_vault=true, FULLY ISOLATED from the running rig:
#   - separate state key   : kvval.tfstate  (NOT poc0.tfstate)
#   - separate data dir    : .terraform-kvval
#   - separate RGs         : rg-kvval-*  (name_prefix=kvval)
#   - rig terraform.tfvars hidden for the duration (restored on exit)
# Runs as the current az identity (Owner in the rig sub). Discipline: it can only
# ever create/destroy kvval-prefixed resources; the separate state means it
# cannot read or modify poc0.tfstate.
#
#   ./kvval/run.sh            # plan  (review before apply)
#   ./kvval/run.sh apply
#   ./kvval/run.sh destroy
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TF="${TERRAFORM:-/c/Terraform/terraform.exe}"; command -v "$TF" >/dev/null 2>&1 || TF="terraform"
ACTION="${1:-plan}"
cd "$ROOT"

export TF_DATA_DIR=.terraform-kvval
RIGVARS="$ROOT/terraform.tfvars"; HIDDEN="$ROOT/terraform.tfvars.kvval-hidden"
if [[ -f "$RIGVARS" ]]; then mv "$RIGVARS" "$HIDDEN"; trap 'mv "$HIDDEN" "$RIGVARS" 2>/dev/null || true' EXIT INT TERM; fi

if [[ ! -d "$TF_DATA_DIR" ]]; then
  echo "init (key kvval.tfstate) ..."
  "$TF" init -reconfigure -input=false -backend-config="$HERE/backend.hcl"
fi

case "$ACTION" in
  plan)    "$TF" plan    -input=false -no-color -var-file="$HERE/kvval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  apply)   "$TF" apply   -input=false -no-color -auto-approve -var-file="$HERE/kvval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  destroy) "$TF" destroy -input=false -no-color -auto-approve -var-file="$HERE/kvval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  *)       echo "Usage: $0 [plan|apply|destroy]"; exit 2 ;;
esac