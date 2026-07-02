provider "azurerm" {
  features {}

  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id

  # We register resource providers EXPLICITLY below, so disable azurerm's
  # automatic registration. (azurerm 4.x otherwise auto-registers a default set,
  # which collides with the azurerm_resource_provider_registration resources for
  # providers already in that set — e.g. Microsoft.Network / Microsoft.Compute.)
  resource_provider_registrations = "none"
}

# azapi shares azurerm's Azure auth (CLI / SP). Used only by Chunk 9's
# Entra External ID (CIAM) tenant creation. IMPORTANT: the ciamDirectories ARM
# call requires a DELEGATED USER token — run that apply under `az login` as a
# user with rights to create tenants, not under a service principal.
provider "azapi" {
  subscription_id = var.subscription_id
  tenant_id       = var.tenant_id
}

# ---------------------------------------------------------------------------
# Explicit resource-provider registration. A fresh subscription leaves many
# unregistered; the first resource of a given provider fails until it is.
# Registration is async (minutes) — let Chunk 0 settle before Chunk 1.
#
# The five required by the spec, plus two the rig's resources also need:
#   Microsoft.ManagedIdentity  -> user-assigned identity for the Container App (Chunk 5)
#   Microsoft.Consumption      -> the subscription budget (Chunk 0, below)
# ---------------------------------------------------------------------------
# count = var.manage_subscription_singletons ? 1 : 0 gates these subscription-scoped
# singletons off for the discovery harness (same sub: already registered, so they
# no-op and never surface their perms). The `moved` blocks below keep the rig's
# existing state zero-churn through the count addition.
resource "azurerm_resource_provider_registration" "network" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.Network"
}

resource "azurerm_resource_provider_registration" "compute" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.Compute"
}

resource "azurerm_resource_provider_registration" "app" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.App"
}

resource "azurerm_resource_provider_registration" "containerregistry" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.ContainerRegistry"
}

resource "azurerm_resource_provider_registration" "operationalinsights" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.OperationalInsights"
}

resource "azurerm_resource_provider_registration" "managedidentity" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.ManagedIdentity"
}

resource "azurerm_resource_provider_registration" "consumption" {
  count = var.manage_subscription_singletons ? 1 : 0
  name  = "Microsoft.Consumption"
}

# Chunk 9 (deploy_entra): the Entra External ID (CIAM) tenant is a
# Microsoft.AzureActiveDirectory/ciamDirectories resource; that provider must be
# registered first. Gated on BOTH deploy_entra (so an apply with the module OFF
# stays completely zero-churn — no new resource appears) AND
# manage_subscription_singletons (a corporate sub pre-registers RPs / withholds
# the action — see ROLE_SPEC.md Decision B). The registration resource blocks
# until the RP reports Registered, so module.entra_external_id's depends_on makes
# tenant creation race-free. New resource -> no `moved` needed.
resource "azurerm_resource_provider_registration" "azureactivedirectory" {
  count = var.manage_subscription_singletons && var.deploy_entra ? 1 : 0
  name  = "Microsoft.AzureActiveDirectory"
}

# Zero-churn migration of the rig state from the un-counted addresses to [0].
moved {
  from = azurerm_resource_provider_registration.network
  to   = azurerm_resource_provider_registration.network[0]
}
moved {
  from = azurerm_resource_provider_registration.compute
  to   = azurerm_resource_provider_registration.compute[0]
}
moved {
  from = azurerm_resource_provider_registration.app
  to   = azurerm_resource_provider_registration.app[0]
}
moved {
  from = azurerm_resource_provider_registration.containerregistry
  to   = azurerm_resource_provider_registration.containerregistry[0]
}
moved {
  from = azurerm_resource_provider_registration.operationalinsights
  to   = azurerm_resource_provider_registration.operationalinsights[0]
}
moved {
  from = azurerm_resource_provider_registration.managedidentity
  to   = azurerm_resource_provider_registration.managedidentity[0]
}
moved {
  from = azurerm_resource_provider_registration.consumption
  to   = azurerm_resource_provider_registration.consumption[0]
}
