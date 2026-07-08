output "front_door_id" {
  description = "The profile resource_guid — the value Front Door sends as X-Azure-FDID (shared across all app endpoints). Feed it to each app's FRONT_DOOR_ID so the origin-lock middleware accepts FD traffic and 403s direct hits."
  value       = azurerm_cdn_frontdoor_profile.this.resource_guid
}

output "endpoints" {
  description = "Per-app public Front Door hostname."
  value       = { for k, ep in azurerm_cdn_frontdoor_endpoint.this : k => ep.host_name }
}

output "endpoint_urls" {
  description = "Per-app public Front Door URL."
  value       = { for k, ep in azurerm_cdn_frontdoor_endpoint.this : k => "https://${ep.host_name}" }
}

output "custom_domain_validation" {
  description = "Per-app custom domain: host + the _dnsauth TXT validation token to publish at the DNS provider."
  # dnsauth record = "_dnsauth." + the sub-domain labels BELOW the DNS zone. We
  # assume a 2-label apex zone (e.g. altopenergy.com), so strip the last 2 labels
  # and keep the rest. Single-label subdomains (galaxy) -> "_dnsauth.galaxy";
  # multi-label (galaxy.quicksignals) -> "_dnsauth.galaxy.quicksignals". (The old
  # split(".")[0] was only correct for single-label subdomains.)
  value = {
    for k, cd in azurerm_cdn_frontdoor_custom_domain.this : k => {
      host_name        = cd.host_name
      dnsauth_txt_name = "_dnsauth.${join(".", slice(split(".", cd.host_name), 0, length(split(".", cd.host_name)) - 2))}"
      validation_token = cd.validation_token
    }
  }
}
