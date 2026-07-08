# =============================================================================
# Alerts — action group (email + SMS) + Container App metric alerts.
#
# Signals (Microsoft.App/containerapps metrics):
#   - RestartCount : replica restarts (crash / OOM / liveness-kill). Total>0 => a
#                    restart happened; Total>2 over 15m => crash-looping.
#   - Replicas     : running replica count. Min<1 => the app has no live replica.
#
# The restart/crash-loop alerts matter most under a single warm replica
# (min_replicas=1): a restart is a brief outage with no redundancy to mask it.
# =============================================================================

locals {
  # Container Apps metric namespace for the alert criteria.
  metric_ns = "Microsoft.App/containerapps"
  # Action-group short name is capped at 12 chars by Azure.
  short_name = substr(var.app_label, 0, 12)
}

resource "azurerm_monitor_action_group" "this" {
  name                = "ag-${var.name_prefix}-${var.app_label}"
  resource_group_name = var.resource_group_name
  short_name          = local.short_name
  tags                = var.tags

  dynamic "email_receiver" {
    for_each = { for i, e in var.emails : i => e }
    content {
      name                    = "email-${email_receiver.key}"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }

  dynamic "sms_receiver" {
    for_each = (var.sms_country_code != "" && var.sms_phone != "") ? [1] : []
    content {
      name         = "sms"
      country_code = var.sms_country_code
      phone_number = var.sms_phone
    }
  }
}

# --- A replica restarted (warning) ------------------------------------------
resource "azurerm_monitor_metric_alert" "restart" {
  name                = "alert-${var.name_prefix}-${var.app_label}-restart"
  resource_group_name = var.resource_group_name
  scopes              = [var.container_app_id]
  description         = "${var.app_label}: a replica restarted (crash / OOM / liveness-kill)."
  severity            = 2 # Warning
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = var.tags

  criteria {
    metric_namespace = local.metric_ns
    metric_name      = "RestartCount"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 0
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}

# --- Crash-loop (critical) --------------------------------------------------
resource "azurerm_monitor_metric_alert" "crashloop" {
  name                = "alert-${var.name_prefix}-${var.app_label}-crashloop"
  resource_group_name = var.resource_group_name
  scopes              = [var.container_app_id]
  description         = "${var.app_label}: crash-looping (>=3 replica restarts in 15 min) — a bad image/config does not self-heal."
  severity            = 1 # Error
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = var.tags

  criteria {
    metric_namespace = local.metric_ns
    metric_name      = "RestartCount"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}

# --- No live replicas (critical) --------------------------------------------
resource "azurerm_monitor_metric_alert" "down" {
  name                = "alert-${var.name_prefix}-${var.app_label}-down"
  resource_group_name = var.resource_group_name
  scopes              = [var.container_app_id]
  description         = "${var.app_label}: no running replicas (app is down)."
  severity            = 0 # Critical
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = var.tags

  criteria {
    metric_namespace = local.metric_ns
    metric_name      = "Replicas"
    aggregation      = "Minimum"
    operator         = "LessThan"
    threshold        = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.this.id
  }
}

output "action_group_id" {
  value = azurerm_monitor_action_group.this.id
}
