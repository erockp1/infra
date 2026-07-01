#!/usr/bin/env bash
# =============================================================================
# Permission-discovery harness — denial parser + granter. Reads the last apply
# log, extracts every distinct "does not have authorization to perform action
# 'X' over scope 'Y'", and for each:
#   - prints the exact action + scope (this is what becomes the custom role),
#   - suggests the least-broad built-in role to UNBLOCK the loop,
#   - (with --apply) creates that role assignment for the harness SP,
#   - appends a row to discovered-roles.md.
#
#   ./disco/grant.sh            # dry-run: show denials + the grant commands
#   ./disco/grant.sh --apply    # actually grant the suggested roles
#
# NOTE: `az role assignment create` is broken on az 2.87.0 (returns
# MissingSubscription), so we grant via the raw REST API (`az rest` PUT), which
# works. Granularity is per-provider-area; the LEDGER keeps the exact actions,
# which are the real deliverable.
# =============================================================================
set -euo pipefail

AZ="${AZ:-az}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="$HERE/last-apply.log"
LEDGER="$HERE/discovered-roles.md"
APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1

[[ -f "$LOG" ]] || { echo "No $LOG — run ./disco/run-apply.sh first."; exit 1; }
[[ -f "$HERE/sp.env" ]] && source "$HERE/sp.env"
OID="${DISCO_SP_OBJECT_ID:-}"

# Map a denied action to the least-broad built-in role that unblocks it, and to
# that role's definition GUID (stable across tenants). The ledger keeps the precise
# action; the role is only to proceed to the next denial.
suggest_role() {
  case "$1" in
    Microsoft.Network/*)                       echo "Network Contributor" ;;
    Microsoft.Storage/*)                       echo "Storage Account Contributor" ;;
    Microsoft.OperationalInsights/*)           echo "Log Analytics Contributor" ;;
    Microsoft.ManagedIdentity/*)               echo "Managed Identity Contributor" ;;
    Microsoft.Authorization/roleAssignments/*) echo "User Access Administrator" ;;
    Microsoft.App/*|Microsoft.ContainerRegistry/*) echo "Contributor" ;;  # no dedicated built-in; refine in ledger
    Microsoft.Resources/*)                     echo "Reader" ;;
    *)                                         echo "Contributor" ;;       # fallback — REFINE
  esac
}
role_guid() {
  case "$1" in
    "Network Contributor")                     echo "4d97b98b-1d4f-4787-a291-c67834d212e7" ;;
    "Storage Account Contributor")             echo "17d1049b-9a84-46fb-8f53-869881c3d3ab" ;;
    "Log Analytics Contributor")               echo "92aaf0da-9dab-42b6-94a3-d43ce8d16293" ;;
    "Managed Identity Contributor")            echo "e40ec5ca-96e0-45a2-b4ff-59039f2c2b59" ;;
    "User Access Administrator")               echo "18d7d88d-d35e-4fb5-a5c3-7773c20a72d9" ;;
    "Contributor")                             echo "b24988ac-6180-42a0-ab88-20f7382dd24c" ;;
    "Reader")                                  echo "acdd72a7-3385-48ef-bd42-f606fba81ae7" ;;
    *)                                         echo "" ;;
  esac
}

# Grant a role to the SP at a scope, via the REST API (az role assignment create
# is broken on az 2.87.0). Args: roleDefGuid scope
put_ra() {
  local guid="$1" scope="$2"
  local sub ra
  sub="$(echo "$scope" | sed -E 's#/subscriptions/([^/]+)/.*#\1#')"
  ra="$(python -c 'import uuid;print(uuid.uuid4())')"
  "$AZ" rest --method put \
    --url "https://management.azure.com${scope}/providers/Microsoft.Authorization/roleAssignments/${ra}?api-version=2022-04-01" \
    --body "{\"properties\":{\"roleDefinitionId\":\"/subscriptions/${sub}/providers/Microsoft.Authorization/roleDefinitions/${guid}\",\"principalId\":\"${OID}\",\"principalType\":\"ServicePrincipal\"}}" \
    -o none
}

# Extract distinct (action, scope) pairs from the Azure error text.
mapfile -t PAIRS < <(grep -oE "perform action '[^']+' over scope '[^']+'" "$LOG" \
  | sed -E "s/perform action '([^']+)' over scope '([^']+)'/\1\t\2/" | sort -u)

if [[ "${#PAIRS[@]}" -eq 0 ]]; then
  if grep -qiE 'No changes|Apply complete|Plan: 0 to add' "$LOG"; then
    echo "No AuthorizationFailed in $LOG — clean. The accumulated grants are the answer; see $LEDGER."
  else
    echo "No AuthorizationFailed found, but the run wasn't clean either. Inspect $LOG (could be a non-RBAC error)."
  fi
  exit 0
fi

echo "Found ${#PAIRS[@]} distinct denial(s):"
echo
for pair in "${PAIRS[@]}"; do
  ACTION="${pair%%$'\t'*}"
  SCOPE="${pair#*$'\t'}"
  ROLE="$(suggest_role "$ACTION")"
  GUID="$(role_guid "$ROLE")"
  SHORT_SCOPE="$(echo "$SCOPE" | sed -E 's#.*/resourceGroups/#rg:/#')"
  echo "  action: $ACTION"
  echo "  scope : $SHORT_SCOPE"
  echo "  unblock with: $ROLE  (def $GUID)"

  printf '| %s | %s | %s | %s |\n' "$ACTION" "$ROLE" "$SHORT_SCOPE" "$([[ $APPLY -eq 1 ]] && echo granted || echo suggested)" >> "$LEDGER"

  if [[ $APPLY -eq 1 ]]; then
    [[ -n "$OID" ]] || { echo "  -> no DISCO_SP_OBJECT_ID in sp.env; cannot grant."; continue; }
    [[ -n "$GUID" ]] || { echo "  -> no GUID mapped for '$ROLE'; grant manually."; continue; }
    echo "  -> granting..."
    if put_ra "$GUID" "$SCOPE"; then echo "     OK"; else echo "     FAILED (check your rights to assign at that scope)"; fi
  fi
  echo
done

echo "Ledger updated: $LEDGER"
[[ $APPLY -eq 0 ]] && echo "Dry run — re-run with --apply to grant, then ./disco/run-apply.sh plan again."