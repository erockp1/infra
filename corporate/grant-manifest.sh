#!/usr/bin/env bash
# =============================================================================
# Corporate manifest-validation — grant EXACTLY the manifest, nothing more (Owner).
# This is the single, auditable place where the SP receives privilege. Discipline:
#   - NO Contributor / Owner anywhere. The app RG gets a TIGHT custom role.
#   - Every grant below is a line item from disco/discovered-roles.md, scoped as
#     the manifest specifies. If the manifest is incomplete, the apply FAILS —
#     that's the test working; add the action to the custom role and re-run.
# Prints the SP's full assignment list at the end for your audit.
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
require_corp_tfvars
assert_new_sub
[[ -f "$HERE/sp.env" ]] || { echo "Missing sp.env — run ./corporate/create-sp.sh first."; exit 1; }
source "$HERE/sp.env"
OID="$CORP_SP_OBJECT_ID"
SUB="$(tfvar subscription_id)"; PREFIX="$(tfvar name_prefix)"
[[ -f "$HERE/backend.corp.hcl" ]] || { echo "Missing backend.corp.hcl — run ./corporate/00-prep.sh first."; exit 1; }
SA="$(hcl_get "$HERE/backend.corp.hcl" storage_account_name)"

RG_NET="/subscriptions/$SUB/resourceGroups/rg-${PREFIX}-net"
RG_APP="/subscriptions/$SUB/resourceGroups/rg-${PREFIX}-app"
SUB_SCOPE="/subscriptions/$SUB"
STATE_CONTAINER="/subscriptions/$SUB/resourceGroups/rg-${PREFIX}-tfstate/providers/Microsoft.Storage/storageAccounts/${SA}/blobServices/default/containers/tfstate"

# --- The tight app-RG resource role (NOT Contributor). Excludes roleAssignments/*
#     (delivered by the separate UAA grant), keeping resource + assignment distinct.
APP_ROLE_ACTIONS="Microsoft.Resources/subscriptions/resourceGroups/read,\
Microsoft.OperationalInsights/workspaces/*,\
Microsoft.ContainerRegistry/registries/*,\
Microsoft.ManagedIdentity/userAssignedIdentities/read,\
Microsoft.ManagedIdentity/userAssignedIdentities/write,\
Microsoft.ManagedIdentity/userAssignedIdentities/delete,\
Microsoft.ManagedIdentity/userAssignedIdentities/assign/action,\
Microsoft.App/managedEnvironments/*,\
Microsoft.App/containerApps/*,\
Microsoft.Storage/storageAccounts/*,\
Microsoft.Cdn/profiles/*,\
Microsoft.Network/frontdoorWebApplicationFirewallPolicies/*,\
Microsoft.Insights/actionGroups/*,\
Microsoft.Insights/metricAlerts/*"

# --- The subscription singletons role (register RPs + budget). Tests SP self-registration.
SINGLETON_ACTIONS="*/register/action,\
Microsoft.Consumption/budgets/read,\
Microsoft.Consumption/budgets/write,\
Microsoft.Consumption/budgets/delete"

echo "=== creating custom role definitions ==="
APP_ROLE_GUID="$(put_role_definition "$SUB" "Cloud Port Deploy (app RG) [validate]" "$APP_ROLE_ACTIONS" "Least-privilege app-RG deploy role — manifest validation")"
SINGLETON_GUID="$(put_role_definition "$SUB" "Cloud Port Subscription Singletons [validate]" "$SINGLETON_ACTIONS" "RP registration + budget — manifest validation")"
echo "  app role:       $APP_ROLE_GUID"
echo "  singleton role: $SINGLETON_GUID"
echo "  (waiting for role-definition propagation)"; sleep 20

echo "=== granting the manifest (and NOTHING else) ==="
echo "-> Reader @ net RG";                          put_role_assignment "$OID" "$ROLE_READER"              "$RG_NET"
echo "-> Reader @ app RG";                          put_role_assignment "$OID" "$ROLE_READER"              "$RG_APP"
echo "-> Network Contributor @ net RG";             put_role_assignment "$OID" "$ROLE_NETWORK_CONTRIBUTOR" "$RG_NET"
echo "-> Cloud Port Deploy (custom) @ app RG";      put_role_assignment "$OID" "$APP_ROLE_GUID"            "$RG_APP"
echo "-> User Access Administrator @ app RG";       put_role_assignment "$OID" "$ROLE_UAA"                 "$RG_APP"
echo "-> Storage Blob Data Contributor @ state";    put_role_assignment "$OID" "$ROLE_BLOB_CONTRIB"        "$STATE_CONTAINER"
echo "-> Subscription Singletons (custom) @ sub";   put_role_assignment "$OID" "$SINGLETON_GUID"           "$SUB_SCOPE"

echo
echo "=== AUDIT: the SP's full role assignments (must equal the manifest, nothing more) ==="
"$AZ" role assignment list --assignee "$ARM_CLIENT_ID" --all \
  --query "[].{role:roleDefinitionName, scope:scope}" -o table
echo
echo "Next: ./corporate/run-apply.sh apply   (runs AS THE SP)"
