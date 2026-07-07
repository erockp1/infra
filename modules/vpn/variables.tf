variable "name_prefix" {
  type        = string
  description = "Short name prefix."
}

variable "location" {
  type        = string
  description = "Azure region."
}

variable "tags" {
  type        = map(string)
  description = "Tags applied to every resource."
}

variable "rg_name" {
  type        = string
  description = "Networking/shared RG that holds the VNets (the gateways live here too)."
}

# --- Cloud side (always built when the module is enabled) -------------------
variable "cloud_vnet_name" {
  type        = string
  description = "Cloud VNet name — the GatewaySubnet is added to it."
}

variable "cloud_vnet_cidr" {
  type        = string
  description = "Cloud VNet address space (advertised to the far end as the cloud site)."
}

variable "cloud_gateway_subnet_cidr" {
  type        = string
  description = "CIDR for the cloud VNet's GatewaySubnet (must be named exactly 'GatewaySubnet'; /27 recommended). Must not overlap the app/other subnets."
}

# --- On-prem far end -------------------------------------------------------
# simulate_onprem_side=true (rig): build a SECOND gateway on the on-prem-sim VNet
# and cross-connect the two so a real IPsec tunnel comes up end-to-end on the rig.
# simulate_onprem_side=false (corporate): build ONLY the cloud gateway + a Local
# Network Gateway pointing at corporate's REAL on-site VPN device.
variable "simulate_onprem_side" {
  type        = bool
  description = "true (rig) = also stand up an on-prem-sim gateway and cross-connect (self-contained tunnel). false (corporate) = cloud gateway only, pointing a Local Network Gateway at the real on-site device."
  default     = true
}

variable "onprem_vnet_name" {
  type        = string
  description = "On-prem-sim VNet name (only used when simulate_onprem_side=true)."
  default     = ""
}

variable "onprem_vnet_cidr" {
  type        = string
  description = "On-prem-sim VNet address space (rig): the far-side address range advertised over the tunnel when simulating."
  default     = ""
}

variable "onprem_gateway_subnet_cidr" {
  type        = string
  description = "CIDR for the on-prem-sim VNet's GatewaySubnet (rig only; /27 recommended)."
  default     = ""
}

# --- Corporate real device (only when simulate_onprem_side=false) ----------
# Provide EITHER onprem_device_public_ip (static IP) OR onprem_device_fqdn (dynamic
# IP behind dynamic DNS). If onprem_device_fqdn is set it wins and the LNG peers by
# FQDN (Azure re-resolves it) — the right choice for a Meraki MX on *.dynamic-m.com.
variable "onprem_device_public_ip" {
  type        = string
  description = "STATIC public IP of the REAL on-site VPN device (corporate). Used as the Local Network Gateway address when simulate_onprem_side=false and onprem_device_fqdn is empty."
  default     = ""
}

variable "onprem_device_fqdn" {
  type        = string
  description = "FQDN of the REAL on-site VPN device (corporate) when it has a DYNAMIC public IP (e.g. a Meraki MX at <name>.dynamic-m.com). When set, the LNG peers by gateway_fqdn instead of gateway_address. Takes precedence over onprem_device_public_ip."
  default     = ""
}

variable "onprem_address_spaces" {
  type        = list(string)
  description = "On-site network CIDRs reachable over the tunnel (corporate). The Local Network Gateway's address space when simulate_onprem_side=false. Empty in the rig (the sim advertises onprem_vnet_cidr)."
  default     = []
}

# --- Gateway sizing / IPsec ------------------------------------------------
variable "vpn_sku" {
  type        = string
  description = "Virtual network gateway SKU (RouteBased). VpnGw1AZ is the smallest current production S2S SKU — Azure retired the non-AZ VpnGw1-5 SKUs (must be VpnGw1-5AZ). Requires a Standard (zone-redundant) public IP."
  default     = "VpnGw1AZ"
}

variable "vpn_shared_key" {
  type        = string
  description = "IPsec pre-shared key for the S2S connection(s). TEST-ONLY on the rig; corporate sources it from Key Vault / is agreed with the network team."
  sensitive   = true
}

variable "use_policy_based_traffic_selectors" {
  type        = bool
  description = "true = present policy-based (subnet-specific) traffic selectors on the connection. Required when the far end is a policy-based device (e.g. a Meraki MX non-Meraki peer). false (default) = route-based any-to-any."
  default     = false
}

variable "use_custom_ipsec_policy" {
  type        = bool
  description = "true = pin an explicit IKEv2 proposal on the cloud-side connection (AES256/SHA256/DHGroup14 phase 1; AES256/SHA256/PFS14 phase 2, 3600s SA). Required for a peer that mandates PFS (e.g. Meraki PFS group 14), which Azure's default policy does not offer. false (default) = Azure default policy."
  default     = false
}
