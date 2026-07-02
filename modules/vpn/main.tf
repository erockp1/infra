# ===========================================================================
# The REAL hybrid link — an Azure Site-to-Site VPN Gateway, replacing the rig's
# azurerm_virtual_network_peering stand-in (modules/network). This is what the
# cloud VNet uses to reach the on-site network in production.
#
# Two modes (var.simulate_onprem_side):
#   true  (rig)       — build a gateway on the on-prem-SIM VNet too and cross-
#                       connect the pair, so a genuine IPsec tunnel comes up
#                       end-to-end on the rig with no real hardware. Both sides
#                       use Local Network Gateways + IPsec connections — the EXACT
#                       resource shape corporate uses, just with the "remote
#                       device" being our own sim gateway's public IP.
#   false (corporate) — build ONLY the cloud gateway and point a Local Network
#                       Gateway at corporate's real on-site VPN device. The single
#                       structural swap is values-only (device IP + on-prem CIDRs).
#
# NOTE: VPN gateways are billed hourly (no scale-to-zero) and take ~30-45 min to
# create/delete. Gate with var.deploy_vpn at the root; apply deliberately.
# ===========================================================================

# --- Cloud-side GatewaySubnet (name MUST be exactly "GatewaySubnet") --------
resource "azurerm_subnet" "cloud_gateway" {
  name                 = "GatewaySubnet"
  resource_group_name  = var.rg_name
  virtual_network_name = var.cloud_vnet_name
  address_prefixes     = [var.cloud_gateway_subnet_cidr]
}

resource "azurerm_public_ip" "cloud_gw" {
  name                = "pip-${var.name_prefix}-vpngw-cloud"
  resource_group_name = var.rg_name
  location            = var.location
  allocation_method   = "Static" # Standard SKU PIPs are always Static
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_virtual_network_gateway" "cloud" {
  name                = "vpngw-${var.name_prefix}-cloud"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  type     = "Vpn"
  vpn_type = "RouteBased"
  sku      = var.vpn_sku

  active_active = false
  enable_bgp    = false

  ip_configuration {
    name                          = "vnetGatewayConfig"
    public_ip_address_id          = azurerm_public_ip.cloud_gw.id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.cloud_gateway.id
  }
}

# --- On-prem-SIM gateway (rig only) ----------------------------------------
resource "azurerm_subnet" "onprem_gateway" {
  count                = var.simulate_onprem_side ? 1 : 0
  name                 = "GatewaySubnet"
  resource_group_name  = var.rg_name
  virtual_network_name = var.onprem_vnet_name
  address_prefixes     = [var.onprem_gateway_subnet_cidr]
}

resource "azurerm_public_ip" "onprem_gw" {
  count               = var.simulate_onprem_side ? 1 : 0
  name                = "pip-${var.name_prefix}-vpngw-onprem"
  resource_group_name = var.rg_name
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_virtual_network_gateway" "onprem" {
  count               = var.simulate_onprem_side ? 1 : 0
  name                = "vpngw-${var.name_prefix}-onprem"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  type     = "Vpn"
  vpn_type = "RouteBased"
  sku      = var.vpn_sku

  active_active = false
  enable_bgp    = false

  ip_configuration {
    name                          = "vnetGatewayConfig"
    public_ip_address_id          = azurerm_public_ip.onprem_gw[0].id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.onprem_gateway[0].id
  }
}

# --- Local Network Gateways (the "far end" definitions) --------------------
# On the CLOUD side, the far end is the on-site network. In the rig sim it is our
# own on-prem gateway's public IP + the on-prem-sim CIDR; in corporate it is the
# real device IP + the real on-site CIDRs.
resource "azurerm_local_network_gateway" "onprem_from_cloud" {
  name                = "lng-${var.name_prefix}-onprem"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  gateway_address = var.simulate_onprem_side ? azurerm_public_ip.onprem_gw[0].ip_address : var.onprem_device_public_ip
  address_space   = var.simulate_onprem_side ? [var.onprem_vnet_cidr] : var.onprem_address_spaces
}

# On the ON-PREM-SIM side (rig only), the far end is the cloud VNet.
resource "azurerm_local_network_gateway" "cloud_from_onprem" {
  count               = var.simulate_onprem_side ? 1 : 0
  name                = "lng-${var.name_prefix}-cloud"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  gateway_address = azurerm_public_ip.cloud_gw.ip_address
  address_space   = [var.cloud_vnet_cidr]
}

# --- IPsec connections ------------------------------------------------------
# Cloud gateway -> on-site (the connection that exists in BOTH rig and corporate).
resource "azurerm_virtual_network_gateway_connection" "cloud_to_onprem" {
  name                = "cn-${var.name_prefix}-cloud-to-onprem"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  type                       = "IPsec"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.cloud.id
  local_network_gateway_id   = azurerm_local_network_gateway.onprem_from_cloud.id
  shared_key                 = var.vpn_shared_key
}

# On-prem-sim gateway -> cloud (rig only; corporate's real device owns this side).
resource "azurerm_virtual_network_gateway_connection" "onprem_to_cloud" {
  count               = var.simulate_onprem_side ? 1 : 0
  name                = "cn-${var.name_prefix}-onprem-to-cloud"
  resource_group_name = var.rg_name
  location            = var.location
  tags                = var.tags

  type                       = "IPsec"
  virtual_network_gateway_id = azurerm_virtual_network_gateway.onprem[0].id
  local_network_gateway_id   = azurerm_local_network_gateway.cloud_from_onprem[0].id
  shared_key                 = var.vpn_shared_key
}
