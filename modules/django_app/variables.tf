# Generalized cloud-app module (POC 1). One definition of "a Django app on ACA",
# instantiated per app. Replaces the per-app copies (quicksignals, baldaydashboard).

variable "app_name" {
  type        = string
  description = "App slug — drives the identity/container/image names (e.g. quicksignals, baldaydashboard)."
}

variable "app_short" {
  type        = string
  description = "Short token (<=4 chars) for the globally-unique SPA storage account name (e.g. qs, bd)."
}

variable "name_prefix" {
  type        = string
  description = "Short name prefix (shared with the rest of the rig)."
}

variable "location" {
  type        = string
  description = "Azure region (for this app's user-assigned identity)."
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource."
}

variable "resource_group_name" {
  type        = string
  description = "Cloud-app RG (shared with the Chunk-5 substrate)."
}

variable "container_app_environment_id" {
  type        = string
  description = "Shared Container Apps environment ID (from module.app)."
}

variable "environment_default_domain" {
  type        = string
  description = "Shared environment default domain; used to derive the app FQDN for ALLOWED_HOSTS."
}

variable "acr_login_server" {
  type        = string
  description = "Shared ACR login server (from module.app)."
}

variable "acr_id" {
  type        = string
  description = "Shared ACR resource ID — the scope for this app's OWN AcrPull grant."
}

variable "unique_suffix" {
  type        = string
  description = "Random suffix (shared with the rig) for the globally-unique SPA storage account name."
}

variable "image_tag" {
  type        = string
  description = "Image tag for the first apply only; the CI pipeline owns it afterward (see ignore_changes)."
  default     = "1"
}

variable "image_pushed" {
  type        = bool
  description = "Two-phase gate: create the container app only after its image is in ACR."
  default     = false
}

variable "django_secret_key" {
  type        = string
  description = "DJANGO_SECRET_KEY (TEST-ONLY inline secret until a Key Vault chunk exists)."
  sensitive   = true
}

variable "extra_env" {
  type        = map(string)
  description = "Additional plain (non-secret) env vars — e.g. the LDAP_* duality config, FRONT_DOOR_ID, and the rig-only AUTH_STUB_PERMISSIONS."
  default     = {}
}

variable "use_key_vault" {
  type        = bool
  description = "true = store this app's secrets in the shared Key Vault and reference them from the container app (identity granted Key Vault Secrets User). false = inline secret values (rig default)."
  default     = false
}

variable "manage_role_assignments" {
  type        = bool
  description = "true (default) = this module creates its own role assignments (AcrPull, and KV Secrets User when use_key_vault). false = the deploy principal can't create role assignments (corporate ABAC); an operator creates them out-of-band."
  default     = true
}

variable "key_vault_id" {
  type        = string
  description = "Shared Key Vault resource ID (from module.app). Required when use_key_vault=true."
  default     = null
}

variable "ldap_bind_password" {
  type        = string
  description = "LDAP service/bind account password, injected as the secret env LDAP_BIND_PASSWORD. Null = omit."
  sensitive   = true
  default     = null
}

variable "entra_client_secret" {
  type        = string
  description = "Entra External ID (CIAM) app-registration client secret for the cloud login path, injected as the secret env ENTRA_CLIENT_SECRET. Null = omit (on-prem / when the Entra login is off). Inline in the rig; sourced from the shared Key Vault when use_key_vault=true."
  sensitive   = true
  default     = null
}

variable "onprem_jwt_key" {
  type        = string
  description = "On-prem JWT signing key (== on-prem DJANGO_SECRET_KEY), injected as the secret env ONPREM_JWT_KEY. helpers.py uses it to mint the short-lived token the on-prem app accepts on the SPP-proxy hop. Null = omit (on-prem / apps without the proxy hop). Inline in the rig; sourced from the shared Key Vault when use_key_vault=true."
  sensitive   = true
  default     = null
}

variable "cpu" {
  type        = number
  description = "vCPU (Consumption ratio-locks ~2GiB/vCPU on a 0.25 grid)."
  default     = 1.0
}

variable "memory" {
  type        = string
  description = "Memory — the sizing knob."
  default     = "2Gi"
}

variable "min_replicas" {
  type        = number
  description = "1 = warm (interactive). Set 0 for scale-to-zero to stay inside the rig budget."
  default     = 1
}

variable "max_replicas" {
  type        = number
  description = "Upper bound for HTTP-driven scale-out."
  default     = 3
}

variable "http_concurrent_requests" {
  type        = number
  description = "Concurrent in-flight requests PER REPLICA that triggers scale-up. ACA's implicit default is 10 (too low — normal page loads flap the scaler). Set high so it only scales under genuine load. Set >= a plausible peak concurrency to effectively disable autoscaling."
  default     = 100
}

# --- Alerts (nested) ---------------------------------------------------------
# Every django_app provisions its own action group + metric alerts (restart /
# crash-loop / no-live-replicas) so alerting rides along with the app instead of
# being a separate, forgettable module call. Gated on deploy_alerts AND
# image_pushed (the container app must exist for a valid alert scope). Receivers
# are shared across apps — the root passes the same values into every app.
variable "deploy_alerts" {
  type        = bool
  description = "Provision this app's action group + metric alerts. Off by default = zero-churn until receivers are wired."
  default     = false
}

variable "alert_emails" {
  type        = list(string)
  description = "Email receivers for this app's action group."
  default     = []
}

variable "alert_sms_country_code" {
  type        = string
  description = "SMS receiver country code (e.g. \"1\"). Empty disables the SMS receiver."
  default     = ""
}

variable "alert_sms_phone" {
  type        = string
  description = "SMS receiver phone number. Empty disables the SMS receiver."
  default     = ""
}
