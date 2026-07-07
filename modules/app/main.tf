# ===========================================================================
# Chunk 5 — the stateless, non-domain-joined, scale-to-zero Container App that
# performs the LDAPS bind across the peering. Log Analytics + ACR + a
# VNet-integrated Container Apps environment (Consumption workload profile).
# ===========================================================================

# --- Cloud-app RG: create (rig) or reference (corporate) -------------------
resource "azurerm_resource_group" "app" {
  count    = var.create_resource_groups ? 1 : 0
  name     = var.rg_app_name
  location = var.location
  tags     = var.tags
}

data "azurerm_resource_group" "app" {
  count = var.create_resource_groups ? 0 : 1
  name  = var.rg_app_name
}

locals {
  rg_name     = var.create_resource_groups ? azurerm_resource_group.app[0].name : data.azurerm_resource_group.app[0].name
  rg_location = var.create_resource_groups ? azurerm_resource_group.app[0].location : data.azurerm_resource_group.app[0].location
  image_ref   = "${azurerm_container_registry.acr.login_server}/ldap-binder:${var.app_image_tag}"
}

# --- Observability ---------------------------------------------------------
resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${var.name_prefix}"
  location            = local.rg_location
  resource_group_name = local.rg_name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = var.tags
}

# --- Registry + managed-identity pull (the corporate RBAC pattern) ---------
resource "azurerm_container_registry" "acr" {
  name                = var.acr_name
  resource_group_name = local.rg_name
  location            = local.rg_location
  sku                 = var.acr_sku
  admin_enabled       = false
  tags                = var.tags
}

resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${var.name_prefix}-binder"
  resource_group_name = local.rg_name
  location            = local.rg_location
  tags                = var.tags
}

# Gated by manage_role_assignments: false = the deploy principal can't create role
# assignments (e.g. corporate, where an ABAC condition blocks it), so an operator
# creates this AcrPull out-of-band. Default true = rig behaviour.
resource "azurerm_role_assignment" "acr_pull" {
  count                = var.manage_role_assignments ? 1 : 0
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

moved {
  from = azurerm_role_assignment.acr_pull
  to   = azurerm_role_assignment.acr_pull[0]
}

# --- VNet-integrated Container Apps environment (Consumption profile) -------
resource "azurerm_container_app_environment" "this" {
  name                       = "cae-${var.name_prefix}"
  resource_group_name        = local.rg_name
  location                   = local.rg_location
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  # VNet integration: egress routes over the peering to the DC. The subnet is
  # delegated to Microsoft.App/environments (Chunk 1).
  infrastructure_subnet_id       = var.app_subnet_id
  internal_load_balancer_enabled = false

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  tags = var.tags
}

# --- The bind app (created only once the image is in ACR) ------------------
resource "azurerm_container_app" "binder" {
  count = var.app_image_pushed ? 1 : 0

  name                         = "ca-${var.name_prefix}-binder"
  container_app_environment_id = azurerm_container_app_environment.this.id
  resource_group_name          = local.rg_name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = azurerm_container_registry.acr.login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  secret {
    name  = "bind-pw"
    value = var.bind_account_password
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    transport        = "auto"
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 0 # scale to zero — sits in the free grant
    max_replicas = 1

    container {
      name   = "binder"
      image  = local.image_ref
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "DC_FQDN"
        value = var.dc_fqdn
      }
      env {
        name  = "BASE_DN"
        value = var.base_dn
      }
      env {
        name  = "REALM"
        value = var.domain_realm
      }
      env {
        name  = "BIND_DN"
        value = var.bind_account_dn
      }
      env {
        name        = "BIND_PW"
        secret_name = "bind-pw"
      }

      liveness_probe {
        transport = "HTTP"
        path      = "/healthz"
        port      = 8080
      }
    }
  }

  depends_on = [azurerm_role_assignment.acr_pull]
}

# ===========================================================================
# Shared Key Vault (use_key_vault=true) — one vault for ALL apps' secrets,
# RBAC-authorization mode. Each app's managed identity is granted Key Vault
# Secrets User on THIS vault in modules/django_app (so every app can read every
# secret in the shared vault). Whether that shared-read model is right for
# production, or whether to scope per-app (a vault per app, or secret-scoped
# grants), is a DEFERRED corporate-security decision — flagged here and in
# ROLE_SPEC.md / disco/discovered-roles.md, not a silent default.
# All resources are gated off (count=0) when use_key_vault=false → rig zero-churn.
# ===========================================================================
data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "shared" {
  count                      = var.use_key_vault ? 1 : 0
  name                       = substr("kv${var.name_prefix}${var.unique_suffix}", 0, 24)
  resource_group_name        = local.rg_name
  location                   = local.rg_location
  tenant_id                  = var.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = false
  soft_delete_retention_days = 7
  tags                       = var.tags
}

# The deployer (the principal running Terraform — the SP in cloud) needs Key Vault
# Secrets Officer to WRITE secrets in RBAC mode. Self-granted here; requires the
# deployer to hold roleAssignments/write (Decision A1 in the handover).
resource "azurerm_role_assignment" "deployer_secrets_officer" {
  count                = (var.use_key_vault && var.manage_role_assignments) ? 1 : 0
  scope                = azurerm_key_vault.shared[0].id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# RBAC data-plane propagation is not immediate; wait before the per-app secret
# writes (which live in modules/django_app and run after this module via the
# root's `depends_on = [module.app]`).
resource "time_sleep" "kv_rbac" {
  count           = var.use_key_vault ? 1 : 0
  create_duration = "90s"
  depends_on      = [azurerm_role_assignment.deployer_secrets_officer]
}
