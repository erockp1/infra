output "aca_fqdn" {
  description = "Proxy container app ingress FQDN — feed into the frontdoor apps map (null until image_pushed)."
  value       = var.image_pushed ? azurerm_container_app.proxy[0].ingress[0].fqdn : null
}

output "proxy_identity_principal_id" {
  description = "Proxy identity principal id — the object id an Owner grants AcrPull + Storage Blob Data Reader to out-of-band (corporate)."
  value       = azurerm_user_assigned_identity.proxy.principal_id
}

output "proxy_identity_client_id" {
  description = "Proxy identity client id (the AZURE_CLIENT_ID the poller uses for its MSI token)."
  value       = azurerm_user_assigned_identity.proxy.client_id
}

output "routes_storage_account_id" {
  description = "Routes storage account id — scope for the out-of-band Storage Blob Data Reader grant."
  value       = azurerm_storage_account.routes.id
}

output "routes_storage_account_name" {
  description = "Routes storage account name — used by the seed/edit `az storage blob` commands."
  value       = azurerm_storage_account.routes.name
}

output "routes_blob_url" {
  description = "Full URL of the routes.json blob the proxy polls."
  value       = local.routes_blob_url
}

output "echo_fqdns" {
  description = "Internal ACA FQDNs of the two dummy echo backends — substituted into routes.seed.json at seed time."
  value       = { for k, c in azurerm_container_app.echo : k => c.ingress[0].fqdn }
}
