# ===========================================================================
# POC1a — the hybrid reverse proxy, as its OWN app. A stock Caddy container
# driven ENTIRELY by a route list in a versioned blob (a deploy = editing the
# list, no image rebuild). Plus two dummy echo backends — CLOUD (the default
# route) and ONPREM (the allowlist route) — so the mechanism is proven IN
# ISOLATION, with no real app and no tunnel dependency (private reach was proven
# in POC 0). Reuses the shared substrate (Container Apps env + ACR) from
# module "app"; brings its OWN identity, like the django_app module.
# ===========================================================================

locals {
  ca_name    = "ca-${var.name_prefix}-proxy"
  image_ref  = "${var.acr_login_server}/altop-proxy:${var.image_tag}"
  proxy_fqdn = "${local.ca_name}.${var.environment_default_domain}"

  # The two dummy backends. Body text lets the verification curl prove which side
  # served the request. http-echo is a tiny public image (no build, no ACR push).
  echoes = {
    cloud  = { text = "SERVED-BY-CLOUD" }
    onprem = { text = "SERVED-BY-ONPREM" }
  }

  routes_blob_url = "https://${azurerm_storage_account.routes.name}.blob.core.windows.net/${azurerm_storage_container.routes.name}/routes.json"
}

# --- The proxy's own identity + pull rights on the SHARED registry ----------
resource "azurerm_user_assigned_identity" "proxy" {
  name                = "id-${var.name_prefix}-proxy"
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = var.tags
}

# Gated by manage_role_assignments (see modules/app): false = created out-of-band
# by an Owner (corporate ABAC blocks the deploy SP from writing role assignments).
resource "azurerm_role_assignment" "acr_pull" {
  count                = var.manage_role_assignments ? 1 : 0
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.proxy.principal_id
}

# --- Routes storage: the versioned home of the proxy route list -------------
# Versioning gives rollback for free (every upload mints an immutable version;
# rollback = copy a prior version over current). The blob CONTENT is deliberately
# NOT managed by Terraform — the whole point is "a deploy = editing the list", so
# TF must not fight out-of-band edits. It is seeded/edited via `az` (see Proxy/README.md).
resource "azurerm_storage_account" "routes" {
  name                       = substr("st${var.name_prefix}proxy${var.unique_suffix}", 0, 24)
  resource_group_name        = var.resource_group_name
  location                   = var.location
  account_tier               = "Standard"
  account_replication_type   = "LRS"
  account_kind               = "StorageV2"
  https_traffic_only_enabled = true
  min_tls_version            = "TLS1_2"
  tags                       = var.tags

  blob_properties {
    versioning_enabled = true
  }
}

resource "azurerm_storage_container" "routes" {
  name                  = "routes"
  storage_account_id    = azurerm_storage_account.routes.id
  container_access_type = "private"
}

# The proxy identity reads the routes blob at runtime. Gated like AcrPull — in
# corporate an Owner grants this out-of-band; the poller retries until it lands
# (soft dependency), so the app still starts before the grant propagates.
resource "azurerm_role_assignment" "blob_reader" {
  count                = var.manage_role_assignments ? 1 : 0
  scope                = azurerm_storage_account.routes.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.proxy.principal_id
}

# --- The two dummy echo backends (internal-only; public image) --------------
resource "azurerm_container_app" "echo" {
  for_each                     = local.echoes
  name                         = "ca-${var.name_prefix}-echo-${each.key}"
  container_app_environment_id = var.container_app_environment_id
  resource_group_name          = var.resource_group_name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  ingress {
    external_enabled = false # internal only; the proxy reaches it over env-internal DNS
    target_port      = 5678
    transport        = "auto"
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1 # keep warm so the routing demo is instant
    max_replicas = 1

    container {
      name   = "echo"
      image  = "hashicorp/http-echo:latest"
      cpu    = 0.25
      memory = "0.5Gi"
      args   = ["-text=${each.value.text}", "-listen=:5678"]
    }
  }
}

# --- The proxy (created only once its image is in ACR) ----------------------
resource "azurerm_container_app" "proxy" {
  count = var.image_pushed ? 1 : 0

  name                         = local.ca_name
  container_app_environment_id = var.container_app_environment_id
  resource_group_name          = var.resource_group_name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.proxy.id]
  }

  registry {
    server   = var.acr_login_server
    identity = azurerm_user_assigned_identity.proxy.id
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
    min_replicas = 1
    max_replicas = 3

    # Explicit HTTP scale rule so WE own the trigger (ACA's implicit default of 10
    # concurrent requests caused an autoscaler flap on the app modules 2026-07-07).
    http_scale_rule {
      name                = "http-concurrency"
      concurrent_requests = "100"
    }

    container {
      name   = "proxy"
      image  = local.image_ref
      cpu    = 0.5
      memory = "1Gi"

      env {
        name  = "ROUTES_BLOB_URL"
        value = local.routes_blob_url
      }
      # Pin the user-assigned identity for the MSI token (an app can hold several).
      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.proxy.client_id
      }
      env {
        name  = "POLL_INTERVAL"
        value = tostring(var.poll_interval_seconds)
      }
      # Two-phase FDID origin lock: empty until Front Door exists, then set + re-apply.
      dynamic "env" {
        for_each = var.front_door_id != "" ? [1] : []
        content {
          name  = "FRONT_DOOR_ID"
          value = var.front_door_id
        }
      }

      # Tolerant probes (mirrors django_app): only catch a truly hung Caddy, don't
      # kill a busy-but-alive replica. /healthz is served by base.json at boot.
      liveness_probe {
        transport               = "HTTP"
        port                    = 8080
        path                    = "/healthz"
        initial_delay           = 10
        interval_seconds        = 30
        timeout                 = 15
        failure_count_threshold = 6
      }
      readiness_probe {
        transport               = "HTTP"
        port                    = 8080
        path                    = "/healthz"
        interval_seconds        = 10
        timeout                 = 10
        failure_count_threshold = 3
        success_count_threshold = 1
      }
    }
  }

  # The image tag is TF-owned for the first apply only; rolls happen out-of-band
  # via `az containerapp update --image` (see Proxy/README.md).
  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }

  depends_on = [
    azurerm_role_assignment.acr_pull,
    azurerm_role_assignment.blob_reader,
  ]
}
