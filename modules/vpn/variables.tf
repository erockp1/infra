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
variable "onprem_device_public_ip" {
  type        = string
  description = "Public IP of the REAL on-site VPN device (corporate). Used as the Local Network Gateway address when simulate_onprem_side=false."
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
  description = "Virtual network gateway SKU (RouteBased). VpnGw1 is the smallest production-grade S2S SKU; Basic is cheaper but legacy and blocks some features."
  default     = "VpnGw1"
}

variable "vpn_shared_key" {
  type        = string
  description = "IPsec pre-shared key for the S2S connection(s). TEST-ONLY on the rig; corporate sources it from Key Vault / is agreed with the network team."
  sensitive   = true
}
