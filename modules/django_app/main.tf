# ===========================================================================
# Generalized cloud-app module (POC 1). One definition of "a Django app on
# Azure Container Apps", instantiated per app from the root. Replaces the
# per-app copies. Each instance:
#   - brings its OWN user-assigned identity (per-app AcrPull now, Key Vault later)
#   - reuses the SHARED substrate (Container Apps env + ACR) from module "app"
#   - serves its SPA from its own Blob static-website ($web)
# All names derive from var.app_name / var.app_short so they exactly match the
# pre-generalization per-app modules (proven by `moved` blocks + a zero-churn plan).
# ===========================================================================

locals {
  ca_name   = "ca-${var.name_prefix}-${var.app_name}"
  image_ref = "${var.acr_login_server}/${var.app_name}:${var.image_tag}"
  app_fqdn  = "${local.ca_name}.${var.environment_default_domain}"
}

# --- SPA static website -----------------------------------------------------
resource "azurerm_storage_account" "spa" {
  name                       = "st${var.name_prefix}${var.app_short}${var.unique_suffix}"
  resource_group_name        = var.resource_group_name
  location                   = var.location
  account_tier               = "Standard"
  account_replication_type   = "LRS"
  account_kind               = "StorageV2"
  https_traffic_only_enabled = true
  min_tls_version            = "TLS1_2"
  tags                       = var.tags

  static_website {
    index_document     = "index.html"
    error_404_document = "index.html"
  }
}

# --- This app's OWN identity + pull rights on the SHARED registry -----------
resource "azurerm_user_assigned_identity" "app" {
  name                = "id-${var.name_prefix}-${var.app_name}"
  resource_group_name = var.resource_group_name
  location            = var.location
  tags                = var.tags
}

# Gated by manage_role_assignments (see modules/app): false = created out-of-band.
resource "azurerm_role_assignment" "acr_pull" {
  count                = var.manage_role_assignments ? 1 : 0
  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

moved {
  from = azurerm_role_assignment.acr_pull
  to   = azurerm_role_assignment.acr_pull[0]
}

# --- Shared Key Vault wiring (use_key_vault=true) ---------------------------
# SECURITY NOTE — DEFERRED DECISION: this grants the app's identity Key Vault
# Secrets User on the WHOLE shared vault, so every app can read every app's
# secret. That shared-read model is fine for this validation but is NOT the
# assumed production posture — per-app scoping (a vault per app, or secret-scoped
# grants) is the likely corporate-security call. Flagged, not silently defaulted.
resource "azurerm_role_assignment" "kv_secrets_user" {
  count                = (var.use_key_vault && var.manage_role_assignments) ? 1 : 0
  scope                = var.key_vault_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

# This app's secrets, written into the shared vault. The deployer's Secrets
# Officer grant + RBAC-propagation wait live in module.app; ordering is via the
# root's `depends_on = [module.app]` on this module.
resource "azurerm_key_vault_secret" "django" {
  count        = var.use_key_vault ? 1 : 0
  name         = "${var.app_name}-django-secret-key"
  value        = var.django_secret_key
  key_vault_id = var.key_vault_id
}

resource "azurerm_key_vault_secret" "ldap" {
  count        = (var.use_key_vault && var.ldap_bind_password != null) ? 1 : 0
  name         = "${var.app_name}-ldap-bind-password"
  value        = var.ldap_bind_password
  key_vault_id = var.key_vault_id
}

resource "azurerm_key_vault_secret" "entra" {
  count        = (var.use_key_vault && var.entra_client_secret != null) ? 1 : 0
  name         = "${var.app_name}-entra-client-secret"
  value        = var.entra_client_secret
  key_vault_id = var.key_vault_id
}

resource "azurerm_key_vault_secret" "onprem_jwt" {
  count        = (var.use_key_vault && var.onprem_jwt_key != null) ? 1 : 0
  name         = "${var.app_name}-onprem-jwt-key"
  value        = var.onprem_jwt_key
  key_vault_id = var.key_vault_id
}

# --- The app (created only once its image is in ACR) ------------------------
resource "azurerm_container_app" "app" {
  count = var.image_pushed ? 1 : 0

  name                         = local.ca_name
  container_app_environment_id = var.container_app_environment_id
  resource_group_name          = var.resource_group_name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = var.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app.id]
  }

  registry {
    server   = var.acr_login_server
    identity = azurerm_user_assigned_identity.app.id
  }

  # Secrets — inline literal values (use_key_vault=false; the rig default). The
  # env blocks below reference these by secret_name in BOTH modes, unchanged.
  dynamic "secret" {
    for_each = var.use_key_vault ? [] : [1]
    content {
      name  = "django-secret-key"
      value = var.django_secret_key
    }
  }
  dynamic "secret" {
    for_each = (!var.use_key_vault && var.ldap_bind_password != null) ? [1] : []
    content {
      name  = "ldap-bind-password"
      value = var.ldap_bind_password
    }
  }
  dynamic "secret" {
    for_each = (!var.use_key_vault && var.entra_client_secret != null) ? [1] : []
    content {
      name  = "entra-client-secret"
      value = var.entra_client_secret
    }
  }

  dynamic "secret" {
    for_each = (!var.use_key_vault && var.onprem_jwt_key != null) ? [1] : []
    content {
      name  = "onprem-jwt-key"
      value = var.onprem_jwt_key
    }
  }

  # Secrets — Key Vault references (use_key_vault=true). Same secret NAMES, so the
  # env references are unchanged; only the source becomes the shared vault.
  dynamic "secret" {
    for_each = var.use_key_vault ? [1] : []
    content {
      name                = "django-secret-key"
      key_vault_secret_id = azurerm_key_vault_secret.django[0].id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }
  dynamic "secret" {
    for_each = (var.use_key_vault && var.ldap_bind_password != null) ? [1] : []
    content {
      name                = "ldap-bind-password"
      key_vault_secret_id = azurerm_key_vault_secret.ldap[0].id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }
  dynamic "secret" {
    for_each = (var.use_key_vault && var.entra_client_secret != null) ? [1] : []
    content {
      name                = "entra-client-secret"
      key_vault_secret_id = azurerm_key_vault_secret.entra[0].id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }

  dynamic "secret" {
    for_each = (var.use_key_vault && var.onprem_jwt_key != null) ? [1] : []
    content {
      name                = "onprem-jwt-key"
      key_vault_secret_id = azurerm_key_vault_secret.onprem_jwt[0].id
      identity            = azurerm_user_assigned_identity.app.id
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8000
    transport        = "auto"
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = var.min_replicas
    max_replicas = var.max_replicas

    # Explicit HTTP scale rule so WE own the trigger. ACA's IMPLICIT default (when
    # rules is null) is 10 concurrent requests — which a single dashboard page-load
    # (several parallel API calls) trips, making the scaler flap min<->min+1 on
    # trivial traffic (observed 2026-07-07: ~12 scale up/down cycles/hour on an idle
    # app, each scale-down killing a replica). A high threshold means it only scales
    # under GENUINE concurrent load, so at normal volume it sits flat at min_replicas
    # with zero flapping, while still bursting toward max_replicas if real load hits.
    http_scale_rule {
      name                = "http-concurrency"
      concurrent_requests = tostring(var.http_concurrent_requests)
    }

    container {
      name   = var.app_name
      image  = local.image_ref
      cpu    = var.cpu
      memory = var.memory

      env {
        name  = "DJANGO_SETTINGS_MODULE"
        value = "backend.deployment"
      }
      env {
        name  = "RUNNING_IN_CLOUD"
        value = "true"
      }
      env {
        name  = "WEBSITE_HOSTNAME"
        value = local.app_fqdn
      }
      # DefaultAzureCredential must be told WHICH identity to use: the app has a
      # USER-assigned identity (no system-assigned), so without AZURE_CLIENT_ID the
      # SDK tries a nonexistent system identity and fails to get a token. Set it to
      # this app's own identity so Key Vault access works (e.g. HR's AltopInternal
      # creds via CommonFunctions.SQLMicrosoft._get_secret). Harmless for apps that
      # never touch Key Vault.
      env {
        name  = "AZURE_CLIENT_ID"
        value = azurerm_user_assigned_identity.app.client_id
      }
      env {
        name        = "DJANGO_SECRET_KEY"
        secret_name = "django-secret-key"
      }

      dynamic "env" {
        for_each = var.extra_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = var.ldap_bind_password == null ? [] : [1]
        content {
          name        = "LDAP_BIND_PASSWORD"
          secret_name = "ldap-bind-password"
        }
      }

      dynamic "env" {
        for_each = var.entra_client_secret == null ? [] : [1]
        content {
          name        = "ENTRA_CLIENT_SECRET"
          secret_name = "entra-client-secret"
        }
      }

      dynamic "env" {
        for_each = var.onprem_jwt_key == null ? [] : [1]
        content {
          name        = "ONPREM_JWT_KEY"
          secret_name = "onprem-jwt-key"
        }
      }

      # Liveness is deliberately TOLERANT: its only job is to catch a truly hung
      # process, not to kill a container that is merely busy. Killing a busy-but-alive
      # replica under load drops in-flight requests and, with the replacement hitting
      # the same load, causes a restart storm (observed 2026-07-07). ~3 min of solid
      # unresponsiveness (6 x 30s) before a kill.
      liveness_probe {
        transport               = "HTTP"
        port                    = 8000
        path                    = "/healthz"
        initial_delay           = 10
        interval_seconds        = 30
        timeout                 = 15
        failure_count_threshold = 6
      }
      # Readiness may pull a saturated replica from rotation (non-destructive); give it
      # a little slack so a brief spike doesn't flap it in and out.
      readiness_probe {
        transport               = "HTTP"
        port                    = 8000
        path                    = "/healthz"
        interval_seconds        = 10
        timeout                 = 10
        failure_count_threshold = 3
        success_count_threshold = 1
      }
    }
  }

  lifecycle {
    ignore_changes = [template[0].container[0].image]
  }

  depends_on = [
    azurerm_role_assignment.acr_pull,
    azurerm_role_assignment.kv_secrets_user,
    azurerm_key_vault_secret.django,
    azurerm_key_vault_secret.ldap,
    azurerm_key_vault_secret.entra,
  ]
}

# Alerts ride along with the app: action group (email + SMS) + Container App
# metric alerts (replica restart / crash-loop / no-live-replicas). Gated on the
# same image_pushed condition as the container app, so the alert scope is always
# valid. Adding a new app therefore gets alerts automatically — no separate call.
module "alerts" {
  source = "../alerts"
  count  = (var.deploy_alerts && var.image_pushed) ? 1 : 0

  name_prefix         = var.name_prefix
  tags                = var.tags
  resource_group_name = var.resource_group_name
  app_label           = var.app_name
  container_app_id    = azurerm_container_app.app[0].id

  emails           = var.alert_emails
  sms_country_code = var.alert_sms_country_code
  sms_phone        = var.alert_sms_phone
}
