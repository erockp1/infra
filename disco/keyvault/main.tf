# =============================================================================
# Key Vault permission-discovery pass (standalone, LOCAL state — fully isolated).
# Mirrors the corporate secrets change (CORPORATE_PORT.md §3): a Key Vault in
# RBAC-authorization mode holding an app secret, plus the app's managed identity
# granted data-plane read. Run as a fresh zero-priv SP to surface the Key Vault
# deploy RBAC — especially the data-plane grant the DEPLOYER needs to write a
# secret in RBAC mode (Contributor does NOT cover data-plane).
# =============================================================================
terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4" }
  }
}

provider "azurerm" {
  features {}
  subscription_id                 = var.subscription_id
  tenant_id                       = var.tenant_id
  resource_provider_registrations = "none"
}

variable "subscription_id" { type = string }
variable "tenant_id" { type = string }
variable "location" {
  type    = string
  default = "eastus"
}
variable "rg_name" {
  type    = string
  default = "rg-disco-kv"
}
variable "suffix" { type = string } # 6 lowercase alnum for the globally-unique vault name

# RG is pre-created by Owner and referenced (mirrors corporate create_resource_groups=false).
data "azurerm_resource_group" "kv" {
  name = var.rg_name
}

resource "azurerm_key_vault" "this" {
  name                       = "kvdisco${var.suffix}"
  resource_group_name        = data.azurerm_resource_group.kv.name
  location                   = data.azurerm_resource_group.kv.location
  tenant_id                  = var.tenant_id
  sku_name                   = "standard"
  enable_rbac_authorization  = true # RBAC mode (corporate-secure). Set false for access-policy mode.
  purge_protection_enabled   = false
  soft_delete_retention_days = 7
}

# The app's managed identity (stand-in for a cloud app that reads its secret).
resource "azurerm_user_assigned_identity" "app" {
  name                = "id-disco-kv-app"
  resource_group_name = data.azurerm_resource_group.kv.name
  location            = data.azurerm_resource_group.kv.location
}

# App identity reads the secret at runtime -> Key Vault Secrets User (data-plane).
# This is a roleAssignments/write (the already-known headline finding).
resource "azurerm_role_assignment" "secrets_user" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app.principal_id
}

# Terraform writes the secret. In RBAC mode this is a DATA-PLANE write, so the
# deploy principal itself needs "Key Vault Secrets Officer" on the vault — the
# subtle requirement Contributor does not satisfy.
resource "azurerm_key_vault_secret" "bind" {
  name         = "ldap-bind-password"
  value        = "disco-test-not-a-real-secret"
  key_vault_id = azurerm_key_vault.this.id
  depends_on   = [azurerm_role_assignment.secrets_user]
}

output "vault_uri" { value = azurerm_key_vault.this.vault_uri }
