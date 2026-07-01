#!/usr/bin/env bash
# =============================================================================
# Corporate manifest-validation — Owner prep (run once, AS OWNER in the NEW sub).
# Idempotent-ish. Does NOT create the SP or grant anything (see create-sp.sh /
# grant-manifest.sh). Steps:
#   1. Assert the active az context is the NEW subscription (guard vs the rig).
#   2. Pre-register the RPs that providers.tf OMITS (Cdn/Storage/KeyVault/Insights)
#      — the rig worked only because its sub already had them (blind-spot finding).
#      The 7 RPs in providers.tf are left for the SP to self-register during apply.
#   3. Create the fresh state backend via `az` (own RG/account/container, key
#      corp.tfstate) — NOT via bootstrap/ (its local state is the rig's).
#   4. Pre-create rg-<p>-net and rg-<p>-app (create_resource_groups=false).
#   5. Write corporate/backend.corp.hcl.
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
require_corp_tfvars

PREFIX="$(tfvar name_prefix)"; LOC="$(tfvar location)"; SUB="$(tfvar subscription_id)"
RG_TFSTATE="rg-${PREFIX}-tfstate"; RG_NET="rg-${PREFIX}-net"; RG_APP="rg-${PREFIX}-app"
BACKEND="$HERE/backend.corp.hcl"

echo "=== 1. context guard ==="
assert_new_sub

echo "=== 2. pre-register RPs missing from providers.tf (finding: incomplete list) ==="
# providers.tf explicitly registers Network/Compute/App/ContainerRegistry/
# OperationalInsights/ManagedIdentity/Consumption — but NOT these, which the config
# needs (Cdn=Front Door, Storage=SPA+state). Register as Owner so the SP apply can build.
for rp in Microsoft.Storage Microsoft.Cdn Microsoft.KeyVault Microsoft.Insights; do
  echo "  registering $rp ..."
  "$AZ" provider register --namespace "$rp" --wait
done

echo "=== 3. state backend (RG + storage + container; key corp.tfstate) ==="
"$AZ" group create -n "$RG_TFSTATE" -l "$LOC" --tags owner=erockp1 env=corp-validate role=tfstate -o none
if [[ -f "$BACKEND" ]]; then
  SA="$(hcl_get "$BACKEND" storage_account_name)"
  echo "  reusing existing state account: $SA"
else
  SA="${PREFIX}tf$(python -c 'import uuid;print(uuid.uuid4().hex[:8])')"
  SA="${SA:0:24}"
  echo "  creating state account: $SA"
  "$AZ" storage account create -n "$SA" -g "$RG_TFSTATE" -l "$LOC" \
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false -o none
fi
# Container: create via the account KEY (Owner can listKeys on the mgmt plane; Owner does
# NOT get blob data-plane by default, so --auth-mode login would fail here). The SP uses
# AAD (use_azuread_auth=true) later via its Storage Blob Data Contributor grant.
KEY="$("$AZ" storage account keys list -n "$SA" -g "$RG_TFSTATE" --query '[0].value' -o tsv)"
"$AZ" storage container create --name tfstate --account-name "$SA" --account-key "$KEY" -o none \
  && echo "  container 'tfstate' ready"

cat > "$BACKEND" <<EOF
resource_group_name  = "${RG_TFSTATE}"
storage_account_name = "${SA}"
container_name       = "tfstate"
key                  = "corp.tfstate"
use_azuread_auth     = true
EOF
echo "  wrote $BACKEND"

echo "=== 4. pre-create the deployment RGs (create_resource_groups=false) ==="
for rg in "$RG_NET" "$RG_APP"; do
  "$AZ" group create -n "$rg" -l "$LOC" --tags owner=erockp1 env=corp-validate purpose=manifest-validation -o none
  echo "  $rg ready"
done

echo
echo "Prep done. State account: $SA"
echo "Next:  ./corporate/create-sp.sh   then   ./corporate/grant-manifest.sh   then   ./corporate/run-apply.sh apply"
