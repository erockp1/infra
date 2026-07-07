# ===========================================================================
# Chunk 1 — the simulated hybrid boundary: two VNets joined by peering, plus a
# private DNS zone for the realm and NSG shells. All networking lives in the
# long-lived networking/shared RG.
# ===========================================================================

# --- Networking RG: create (rig) or reference (corporate) ------------------
resource "azurerm_resource_group" "net" {
  count    = var.create_resource_groups ? 1 : 0
  name     = var.rg_net_name
  location = var.location
  tags     = var.tags
}

data "azurerm_resource_group" "net" {
  count = var.create_resource_groups ? 0 : 1
  name  = var.rg_net_name
}

locals {
  rg_name     = var.create_resource_groups ? azurerm_resource_group.net[0].name : data.azurerm_resource_group.net[0].name
  rg_location = var.create_resource_groups ? azurerm_resource_group.net[0].location : data.azurerm_resource_group.net[0].location
}

# --- Cloud VNet + delegated app subnet -------------------------------------
resource "azurerm_virtual_network" "cloud" {
  name                = "vnet-${var.name_prefix}-cloud"
  location            = local.rg_location
  resource_group_name = local.rg_name
  address_space       = [var.cloud_vnet_cidr]
  # Cloud VNet DNS, three mechanisms (the on-prem VNet always keeps the DC):
  #   option A (dns_resolver_enabled): -> the DNS Private Resolver inbound endpoint,
  #     which forwards the AD domain to the DCs and defaults the rest to Azure DNS
  #     (corporate: multi-DC SRV discovery).
  #   option B (decouple_cloud_dns):   -> [] = Azure-default DNS; the DC FQDN resolves
  #     via the pinned A record below (rig: single DC by name).
  #   default:                         -> the DC serves all cloud DNS (var.vnet_dns_servers).
  # When dns_resolver_enabled=false the expression is identical to before -> zero-churn.
  dns_servers = var.dns_resolver_enabled ? [var.dns_resolver_inbound_ip] : (var.decouple_cloud_dns ? [] : var.vnet_dns_servers)
  tags        = var.tags
}

# Dedicated, delegated subnet for the Container Apps environment. Left EMPTY of
# other resources — delegation blocks them.
resource "azurerm_subnet" "app" {
  name                 = "snet-app"
  resource_group_name  = local.rg_name
  virtual_network_name = azurerm_virtual_network.cloud.name
  address_prefixes     = [var.app_subnet_cidr]

  delegation {
    name = "aca-delegation"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# --- On-prem-SIM VNet + dc + mgmt subnets -----------------------------------
# The entire on-prem SIMULATION is gated by var.simulate_onprem (default true =
# rig zero-churn). A cloud-only build (corporate) sets simulate_onprem=false: the
# real on-site network lives on corporate's own hardware, reached over the VPN, so
# the cloud never builds a stand-in VNet/subnets/NSGs. Valid only with
# deploy_dc=false (the DC module consumes these subnets) and enable_peering=false.
resource "azurerm_virtual_network" "onprem" {
  count               = var.simulate_onprem ? 1 : 0
  name                = "vnet-${var.name_prefix}-onprem"
  location            = local.rg_location
  resource_group_name = local.rg_name
  address_space       = [var.onprem_vnet_cidr]
  dns_servers         = var.vnet_dns_servers
  tags                = var.tags
}

resource "azurerm_subnet" "dc" {
  count                = var.simulate_onprem ? 1 : 0
  name                 = "snet-dc"
  resource_group_name  = local.rg_name
  virtual_network_name = azurerm_virtual_network.onprem[0].name
  address_prefixes     = [var.dc_subnet_cidr]
}

resource "azurerm_subnet" "mgmt" {
  count                = var.simulate_onprem ? 1 : 0
  name                 = "snet-mgmt"
  resource_group_name  = local.rg_name
  virtual_network_name = azurerm_virtual_network.onprem[0].name
  address_prefixes     = [var.mgmt_subnet_cidr]
}

# --- Bidirectional peering (stands in for the hybrid VPN/ExpressRoute) ------
# Gated by var.enable_peering. The rig default (true) keeps the simulated link.
# When the real VPN gateway is deployed (deploy_vpn=true at the root, which sets
# enable_peering=false), the peering is dropped — the S2S tunnel replaces it as
# the cloud<->on-prem transport. The `moved` blocks below keep the rig's existing
# state zero-churn through the count addition (un-indexed -> [0]).
resource "azurerm_virtual_network_peering" "cloud_to_onprem" {
  count                        = var.enable_peering ? 1 : 0
  name                         = "peer-cloud-to-onprem"
  resource_group_name          = local.rg_name
  virtual_network_name         = azurerm_virtual_network.cloud.name
  remote_virtual_network_id    = azurerm_virtual_network.onprem[0].id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  allow_gateway_transit        = false
  use_remote_gateways          = false
}

resource "azurerm_virtual_network_peering" "onprem_to_cloud" {
  count                        = var.enable_peering ? 1 : 0
  name                         = "peer-onprem-to-cloud"
  resource_group_name          = local.rg_name
  virtual_network_name         = azurerm_virtual_network.onprem[0].name
  remote_virtual_network_id    = azurerm_virtual_network.cloud.id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = true
  allow_gateway_transit        = false
  use_remote_gateways          = false
}

moved {
  from = azurerm_virtual_network_peering.cloud_to_onprem
  to   = azurerm_virtual_network_peering.cloud_to_onprem[0]
}

moved {
  from = azurerm_virtual_network_peering.onprem_to_cloud
  to   = azurerm_virtual_network_peering.onprem_to_cloud[0]
}

# --- Private DNS zone for the realm, linked to both VNets -------------------
# Belt-and-suspenders: actual realm resolution comes from Samba's internal DNS
# (VNet dns_servers point at the DC). This zone is the Azure-side stand-in and a
# place to pin an A record for the DC if name resolution needs decoupling.
resource "azurerm_private_dns_zone" "realm" {
  name                = var.domain_realm
  resource_group_name = local.rg_name
  tags                = var.tags
}

# When cloud DNS is decoupled from the DC (decouple_cloud_dns=true), pin the DC's
# FQDN here so the cloud VNet — now on Azure-default DNS — still resolves it
# (dc_hostname.domain_realm -> dc_static_ip). Azure-provided DNS answers this for
# VNets linked to the zone. Gated off by default -> rig zero-churn.
resource "azurerm_private_dns_a_record" "dc" {
  count = var.decouple_cloud_dns ? 1 : 0
  # Azure requires DNS record names lower-cased; dc_hostname may be upper (ALTOP-DC01).
  # DNS is case-insensitive, so resolution of the mixed-case FQDN is unaffected.
  name                = lower(var.dc_hostname)
  zone_name           = azurerm_private_dns_zone.realm.name
  resource_group_name = local.rg_name
  ttl                 = 300
  records             = [var.dc_static_ip]
}

resource "azurerm_private_dns_zone_virtual_network_link" "cloud" {
  name                  = "link-cloud"
  resource_group_name   = local.rg_name
  private_dns_zone_name = azurerm_private_dns_zone.realm.name
  virtual_network_id    = azurerm_virtual_network.cloud.id
  registration_enabled  = false
  tags                  = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "onprem" {
  count                 = var.simulate_onprem ? 1 : 0
  name                  = "link-onprem"
  resource_group_name   = local.rg_name
  private_dns_zone_name = azurerm_private_dns_zone.realm.name
  virtual_network_id    = azurerm_virtual_network.onprem[0].id
  registration_enabled  = false
  tags                  = var.tags
}

# ===========================================================================
# Option A — Azure DNS Private Resolver + conditional forwarding (CORPORATE).
# All gated on dns_resolver_enabled (default false) so the rig stays zero-churn.
# The cloud VNet's dns_servers points at the inbound endpoint (see the VNet
# above); the ruleset conditional-forwards ad_forward_domain to the corporate DCs
# and defaults everything else to Azure DNS. Handles multi-DC SRV discovery /
# failover that the single pinned A record (option B) cannot.
#
# Corporate values (from recon — finalized in the corporate tfvars against their
# real network so the resolver subnets don't overlap their ranges):
#   ad_forward_domain = "corp.altopenergy.com"
#   ad_dns_servers    = ["10.0.10.10" (ALTOP-DC01), "10.0.10.104" (ALTOP-DC02)]
# ===========================================================================
locals {
  ad_forward_domain = var.ad_forward_domain != "" ? var.ad_forward_domain : var.domain_realm
}

resource "azurerm_subnet" "dns_resolver_inbound" {
  count                = var.dns_resolver_enabled ? 1 : 0
  name                 = "snet-dnsr-inbound"
  resource_group_name  = local.rg_name
  virtual_network_name = azurerm_virtual_network.cloud.name
  address_prefixes     = [var.dns_resolver_inbound_subnet_cidr]

  delegation {
    name = "dnsr-delegation"
    service_delegation {
      name    = "Microsoft.Network/dnsResolvers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "dns_resolver_outbound" {
  count                = var.dns_resolver_enabled ? 1 : 0
  name                 = "snet-dnsr-outbound"
  resource_group_name  = local.rg_name
  virtual_network_name = azurerm_virtual_network.cloud.name
  address_prefixes     = [var.dns_resolver_outbound_subnet_cidr]

  delegation {
    name = "dnsr-delegation"
    service_delegation {
      name    = "Microsoft.Network/dnsResolvers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_private_dns_resolver" "cloud" {
  count               = var.dns_resolver_enabled ? 1 : 0
  name                = "dnsr-${var.name_prefix}-cloud"
  resource_group_name = local.rg_name
  location            = local.rg_location
  virtual_network_id  = azurerm_virtual_network.cloud.id
  tags                = var.tags
}

resource "azurerm_private_dns_resolver_inbound_endpoint" "cloud" {
  count                   = var.dns_resolver_enabled ? 1 : 0
  name                    = "dnsr-inbound"
  private_dns_resolver_id = azurerm_private_dns_resolver.cloud[0].id
  location                = local.rg_location
  tags                    = var.tags

  ip_configurations {
    subnet_id                    = azurerm_subnet.dns_resolver_inbound[0].id
    private_ip_allocation_method = "Static"
    private_ip_address           = var.dns_resolver_inbound_ip
  }
}

resource "azurerm_private_dns_resolver_outbound_endpoint" "cloud" {
  count                   = var.dns_resolver_enabled ? 1 : 0
  name                    = "dnsr-outbound"
  private_dns_resolver_id = azurerm_private_dns_resolver.cloud[0].id
  location                = local.rg_location
  subnet_id               = azurerm_subnet.dns_resolver_outbound[0].id
  tags                    = var.tags
}

resource "azurerm_private_dns_resolver_dns_forwarding_ruleset" "cloud" {
  count                                      = var.dns_resolver_enabled ? 1 : 0
  name                                       = "dnsr-ruleset-${var.name_prefix}"
  resource_group_name                        = local.rg_name
  location                                   = local.rg_location
  private_dns_resolver_outbound_endpoint_ids = [azurerm_private_dns_resolver_outbound_endpoint.cloud[0].id]
  tags                                       = var.tags
}

# Conditional-forward ONLY the AD domain to the DCs; everything else falls through
# to Azure DNS. domain_name must be a trailing-dot FQDN.
resource "azurerm_private_dns_resolver_forwarding_rule" "ad" {
  count                     = var.dns_resolver_enabled ? 1 : 0
  name                      = "forward-ad"
  dns_forwarding_ruleset_id = azurerm_private_dns_resolver_dns_forwarding_ruleset.cloud[0].id
  domain_name               = "${local.ad_forward_domain}."
  enabled                   = true

  dynamic "target_dns_servers" {
    for_each = var.ad_dns_servers
    content {
      ip_address = target_dns_servers.value
      port       = 53
    }
  }
}

resource "azurerm_private_dns_resolver_virtual_network_link" "cloud" {
  count                     = var.dns_resolver_enabled ? 1 : 0
  name                      = "link-cloud"
  dns_forwarding_ruleset_id = azurerm_private_dns_resolver_dns_forwarding_ruleset.cloud[0].id
  virtual_network_id        = azurerm_virtual_network.cloud.id
}

# --- NSG shells + subnet associations --------------------------------------
# Rules are added in later chunks (SSH in Chunk 2, 636 in Chunk 5/6). Default
# NSG rules already deny inbound internet while allowing intra-VNet + outbound.
resource "azurerm_network_security_group" "dc" {
  count               = var.simulate_onprem ? 1 : 0
  name                = "nsg-${var.name_prefix}-dc"
  location            = local.rg_location
  resource_group_name = local.rg_name
  tags                = var.tags
}

resource "azurerm_network_security_group" "mgmt" {
  count               = var.simulate_onprem ? 1 : 0
  name                = "nsg-${var.name_prefix}-mgmt"
  location            = local.rg_location
  resource_group_name = local.rg_name
  tags                = var.tags
}

resource "azurerm_network_security_group" "app" {
  name                = "nsg-${var.name_prefix}-app"
  location            = local.rg_location
  resource_group_name = local.rg_name
  tags                = var.tags
}

resource "azurerm_subnet_network_security_group_association" "dc" {
  count                     = var.simulate_onprem ? 1 : 0
  subnet_id                 = azurerm_subnet.dc[0].id
  network_security_group_id = azurerm_network_security_group.dc[0].id
}

resource "azurerm_subnet_network_security_group_association" "mgmt" {
  count                     = var.simulate_onprem ? 1 : 0
  subnet_id                 = azurerm_subnet.mgmt[0].id
  network_security_group_id = azurerm_network_security_group.mgmt[0].id
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app.id
  network_security_group_id = azurerm_network_security_group.app.id
}

# --- Zero-churn migration for the simulate_onprem gate ----------------------
# Adding count to the on-prem-sim resources moves their addresses to [0]. These
# blocks keep the rig's existing state churn-free (same pattern as the peering /
# RP-registration gates).
moved {
  from = azurerm_virtual_network.onprem
  to   = azurerm_virtual_network.onprem[0]
}

moved {
  from = azurerm_subnet.dc
  to   = azurerm_subnet.dc[0]
}

moved {
  from = azurerm_subnet.mgmt
  to   = azurerm_subnet.mgmt[0]
}

moved {
  from = azurerm_private_dns_zone_virtual_network_link.onprem
  to   = azurerm_private_dns_zone_virtual_network_link.onprem[0]
}

moved {
  from = azurerm_network_security_group.dc
  to   = azurerm_network_security_group.dc[0]
}

moved {
  from = azurerm_network_security_group.mgmt
  to   = azurerm_network_security_group.mgmt[0]
}

moved {
  from = azurerm_subnet_network_security_group_association.dc
  to   = azurerm_subnet_network_security_group_association.dc[0]
}

moved {
  from = azurerm_subnet_network_security_group_association.mgmt
  to   = azurerm_subnet_network_security_group_association.mgmt[0]
}
