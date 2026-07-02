# ===========================================================================
# Chunk 9 — Entra External ID (CIAM) external tenant.
#
# The Azure-equivalent of an AWS Cognito user pool: a SECOND, cloud-native
# identity source for users who are NOT in the on-prem AD (contractors, external
# partners). This module stands up ONLY the tenant — the clean, IaC-able part.
#
# What is deliberately NOT here (and why): the objects INSIDE the external tenant
# (app registration, client secret, sign-in user flow, admin-created users) are
# created by scripts/entra_setup.sh, not Terraform. The azuread provider cannot
# yet reliably target an External ID external tenant with a provider alias — app
# registrations silently land in the WRONG (home) tenant (hashicorp/
# terraform-provider-azuread#1772, open as of 2025-09). Scripting those objects
# via `az` (delegated user token, authenticated against the external tenant) is
# the correct, safe path today. See README.md.
#
# Zero-churn: everything here is additive and self-contained — no other module
# references it, and it is count-gated at the root by var.deploy_entra.
# ===========================================================================

locals {
  rg_identity_name = coalesce(var.rg_identity_name, "rg-${var.name_prefix}-identity")

  # ciamDirectories resource name is the initial domain: <prefix>.onmicrosoft.com.
  external_tenant_name = "${var.external_tenant_domain_prefix}.onmicrosoft.com"
}

# --- Resource group (create on the rig, reference existing in corporate) ------
resource "azurerm_resource_group" "identity" {
  count    = var.create_resource_groups ? 1 : 0
  name     = local.rg_identity_name
  location = var.location
  tags     = var.tags
}

data "azurerm_resource_group" "identity" {
  count = var.create_resource_groups ? 0 : 1
  name  = local.rg_identity_name
}

locals {
  rg_identity_id = var.create_resource_groups ? azurerm_resource_group.identity[0].id : data.azurerm_resource_group.identity[0].id
}

# --- The External ID (CIAM) tenant -------------------------------------------
# IMPORTANT: the ciamDirectories ARM call requires a DELEGATED USER token, not an
# app-only token — run this apply under `az login` as a user allowed to create
# tenants. countryCode/location fix data residency and are IMMUTABLE.
resource "azapi_resource" "ciam" {
  type      = "Microsoft.AzureActiveDirectory/ciamDirectories@2023-05-17-preview"
  name      = local.external_tenant_name
  parent_id = local.rg_identity_id
  location  = var.external_tenant_location
  tags      = var.tags

  body = {
    properties = {
      createTenantProperties = {
        countryCode = var.external_tenant_country_code
        displayName = var.external_tenant_display_name
      }
    }
    sku = {
      name = var.external_tenant_sku_name
      tier = var.external_tenant_sku_tier
    }
  }

  # Surface the assigned tenant GUID + default domain for the outputs (and for
  # scripts/entra_setup.sh + the demo app to consume).
  response_export_values = ["properties.tenantId", "properties.defaultDomainName"]

  # The tenant's data-residency inputs are immutable; guard against churn. Also
  # ignore body.sku: Azure normalizes an External ID external tenant to sku "Base"
  # regardless of the requested value, so let Azure own it rather than fight drift.
  lifecycle {
    ignore_changes = [
      body.properties.createTenantProperties.countryCode,
      body.sku,
      location,
    ]
  }
}
