variable "name_prefix" {
  type        = string
  description = "Short name prefix (shared with the rest of the deployment)."
}

variable "location" {
  type        = string
  description = "Azure region."
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource."
}

variable "resource_group_name" {
  type        = string
  description = "Shared app RG (module.app rg_app_name)."
}

variable "container_app_environment_id" {
  type        = string
  description = "Shared Container Apps environment id (module.app environment_id)."
}

variable "environment_default_domain" {
  type        = string
  description = "Container Apps env default domain, for deriving the internal echo FQDNs."
}

variable "acr_login_server" {
  type        = string
  description = "Shared ACR login server (module.app acr_login_server)."
}

variable "acr_id" {
  type        = string
  description = "Shared ACR resource id, scope for the proxy identity's AcrPull."
}

variable "unique_suffix" {
  type        = string
  description = "Random suffix seeding the globally-unique routes storage account name."
}

variable "manage_role_assignments" {
  type        = bool
  description = "false (corporate) = the deploy SP can't create role assignments, so AcrPull + Storage Blob Data Reader are granted out-of-band by an Owner. true = created here (rig)."
}

variable "image_tag" {
  type        = string
  description = "Tag of the altop-proxy image in ACR (first apply only; rolled via `az containerapp update` after, via ignore_changes)."
  default     = "1"
}

variable "image_pushed" {
  type        = bool
  description = "Two-phase gate: create the proxy container app only after its image is pushed to ACR. The echo backends (public image) come up regardless."
  default     = false
}

variable "front_door_id" {
  type        = string
  description = "Front Door resource_guid -> the proxy's FRONT_DOOR_ID (origin lock). Two-phase: empty on the FD-creating apply, then set to module.frontdoor's front_door_id and re-apply to arm the FDID guard route."
  default     = ""
}

variable "poll_interval_seconds" {
  type        = number
  description = "How often the in-container poller checks the routes blob for changes."
  default     = 15
}
