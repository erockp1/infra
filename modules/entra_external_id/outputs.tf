output "external_tenant_id" {
  description = "GUID of the External ID (CIAM) tenant. Feed to scripts/entra_setup.sh (TENANT_ID) and the demo app (ENTRA_TENANT_ID)."
  value       = azapi_resource.ciam.output.properties.tenantId
}

output "external_tenant_domain" {
  description = "Default domain of the external tenant, e.g. <prefix>.onmicrosoft.com."
  value       = try(azapi_resource.ciam.output.properties.defaultDomainName, local.external_tenant_name)
}

output "external_tenant_subdomain" {
  description = "The <prefix> portion — used to build the ciamlogin.com authority host."
  value       = var.external_tenant_domain_prefix
}

# The OIDC authority the demo app (and, later, QuickSignals) points MSAL at.
# External ID uses the <subdomain>.ciamlogin.com/<tenant-guid> form.
output "authority" {
  description = "OIDC authority for MSAL: https://<subdomain>.ciamlogin.com/<tenant-guid>."
  value       = "https://${var.external_tenant_domain_prefix}.ciamlogin.com/${azapi_resource.ciam.output.properties.tenantId}"
}

output "resource_group_name" {
  description = "RG holding the ciamDirectories resource."
  value       = local.rg_identity_name
}
