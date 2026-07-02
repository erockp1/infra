output "cloud_gateway_id" {
  value = azurerm_virtual_network_gateway.cloud.id
}

output "cloud_gateway_public_ip" {
  description = "Public IP of the cloud VPN gateway (the address corporate's on-site device peers to)."
  value       = azurerm_public_ip.cloud_gw.ip_address
}

output "onprem_gateway_public_ip" {
  description = "Public IP of the on-prem-sim VPN gateway (rig only; null in corporate)."
  value       = var.simulate_onprem_side ? azurerm_public_ip.onprem_gw[0].ip_address : null
}

output "connection_ids" {
  description = "The IPsec connection resource IDs (the onprem->cloud side is absent in corporate)."
  value = merge(
    { cloud_to_onprem = azurerm_virtual_network_gateway_connection.cloud_to_onprem.id },
    var.simulate_onprem_side ? { onprem_to_cloud = azurerm_virtual_network_gateway_connection.onprem_to_cloud[0].id } : {},
  )
}
