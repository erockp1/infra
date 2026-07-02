variable "name_prefix" {
  type        = string
  description = "Short name prefix (seeds resource-group + tenant domain names)."
}

variable "location" {
  type        = string
  description = "Azure region for the resource group that HOLDS the ciamDirectories resource (a normal region, e.g. eastus). Distinct from external_tenant_location, which is the tenant's data-residency geo."
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource in this module."
}

# --- Resource group (create-or-reference, matching the repo's porting seam) ---
variable "create_resource_groups" {
  type        = bool
  description = "true (rig) = create the identity RG. false (corporate) = reference an existing RG by name."
  default     = true
}

variable "rg_identity_name" {
  type        = string
  description = "RG that holds the ciamDirectories resource. Null -> rg-<prefix>-identity."
  default     = null
}

# --- External tenant (CIAM) ---------------------------------------------------
variable "external_tenant_domain_prefix" {
  type        = string
  description = "Initial domain prefix for the external tenant -> <prefix>.onmicrosoft.com (and the ciamlogin.com subdomain). Must be globally unique across Entra. 1-10 lowercase alphanumerics: the azapi ciamDirectories schema caps the resource name (<prefix>.onmicrosoft.com) at 26 chars, and '.onmicrosoft.com' is 16."
  validation {
    condition     = can(regex("^[a-z0-9]{1,10}$", var.external_tenant_domain_prefix))
    error_message = "external_tenant_domain_prefix must be 1-10 lowercase alphanumeric characters (<prefix>.onmicrosoft.com must be <= 26 chars)."
  }
}

variable "external_tenant_display_name" {
  type        = string
  description = "Human-readable display name for the external tenant."
  default     = "Altop External Access (POC)"
}

variable "external_tenant_country_code" {
  type        = string
  description = "ISO 3166-1 alpha-2 country code that fixes the tenant's data residency (immutable). e.g. US."
  default     = "US"
}

variable "external_tenant_location" {
  type        = string
  description = "Data-residency GEO for the external tenant (NOT an Azure region). One of: United States, Europe, Asia Pacific, Australia, Japan."
  default     = "United States"
}

# --- SKU ----------------------------------------------------------------------
# External ID external tenants bill on the CIAM MAU model. The known-good SKU for
# an External ID (CIAM) external tenant is Standard/A0; exposed as vars so the
# operator can correct them if Microsoft changes the accepted values.
variable "external_tenant_sku_name" {
  type        = string
  description = "ciamDirectories SKU name. External ID (CIAM) external tenant = Standard. (B2C, by contrast, is PremiumP1/PremiumP2.)"
  default     = "Standard"
}

variable "external_tenant_sku_tier" {
  type        = string
  description = "ciamDirectories SKU tier."
  default     = "A0"
}
