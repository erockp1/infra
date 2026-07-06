#!/usr/bin/env bash
# =============================================================================
# DNS-decoupling validation — runs the REAL root Terraform to build a FRESH,
# fully isolated substrate whose ACA environment is created ON DECOUPLED DNS
# from the start (the whole point: prove ACA picks up the new VNet DNS at
# creation). Isolation, identical to kvval:
#   - separate state key : dnsval.tfstate  (NOT poc0.tfstate)
#   - separate data dir  : .terraform-dnsval
#   - separate RGs       : rg-dnsval-*  (name_prefix=dnsval)
#   - rig terraform.tfvars hidden for the duration (restored on exit)
#
# Proves (with NO DC in the substrate = the "DC unreachable" condition):
#   - the container resolves Key Vault, Entra (login.microsoftonline.com +
#     <tenant>.ciamlogin.com), ACR, and Azure SQL via Azure DNS — no DC;
#   - it still resolves dc01.<realm> via the pinned private-zone A record;
#   - the runtime Key Vault read succeeds through Azure DNS;
#   - only an actual LDAP *connection* to the DC fails (nothing to connect to).
#
#   ./dnsval/run.sh            # plan  (review before apply)
#   ./dnsval/run.sh apply
#   ./dnsval/run.sh destroy
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
TF="${TERRAFORM:-/c/Terraform/terraform.exe}"; command -v "$TF" >/dev/null 2>&1 || TF="terraform"
ACTION="${1:-plan}"
cd "$ROOT"

export TF_DATA_DIR=.terraform-dnsval
RIGVARS="$ROOT/terraform.tfvars"; HIDDEN="$ROOT/terraform.tfvars.dnsval-hidden"
if [[ -f "$RIGVARS" ]]; then mv "$RIGVARS" "$HIDDEN"; trap 'mv "$HIDDEN" "$RIGVARS" 2>/dev/null || true' EXIT INT TERM; fi

if [[ ! -d "$TF_DATA_DIR" ]]; then
  echo "init (key dnsval.tfstate) ..."
  "$TF" init -reconfigure -input=false -backend-config="$HERE/backend.hcl"
fi

case "$ACTION" in
  plan)    "$TF" plan    -input=false -no-color -var-file="$HERE/dnsval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  apply)   "$TF" apply   -input=false -no-color -auto-approve -var-file="$HERE/dnsval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  destroy) "$TF" destroy -input=false -no-color -auto-approve -var-file="$HERE/dnsval.tfvars" 2>&1 | tee "$HERE/last.log" ;;
  *)       echo "Usage: $0 [plan|apply|destroy]"; exit 2 ;;
esac
