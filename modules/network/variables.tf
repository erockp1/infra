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

variable "create_resource_groups" {
  type        = bool
  description = "true = create the networking RG; false = reference an existing one (corporate port)."
}

variable "rg_net_name" {
  type        = string
  description = "Networking/shared RG name (holds both VNets, peering, private DNS, NSGs)."
}

variable "cloud_vnet_cidr" {
  type        = string
  description = "Cloud VNet address space."
}

variable "onprem_vnet_cidr" {
  type        = string
  description = "On-prem-sim VNet address space."
}

variable "app_subnet_cidr" {
  type        = string
  description = "Container Apps infra subnet (delegated to Microsoft.App/environments)."
}

variable "dc_subnet_cidr" {
  type        = string
  description = "DC subnet."
}

variable "mgmt_subnet_cidr" {
  type        = string
  description = "Management / jump subnet."
}

variable "vnet_dns_servers" {
  type        = list(string)
  description = "Custom DNS servers on both VNets (point at the DC's reserved static IP). Empty = Azure default DNS."
  default     = []
}

variable "domain_realm" {
  type        = string
  description = "AD realm — also the private DNS zone name."
}

variable "simulate_onprem" {
  type        = bool
  description = "true (default, rig) = build the on-prem SIMULATION (on-prem VNet, dc/mgmt subnets, dc/mgmt NSGs, the on-prem private-DNS link). false (corporate cloud-only) = build only the cloud side; the real on-site network is corporate's own, reached over the VPN. Only valid with deploy_dc=false and enable_peering=false."
  default     = true
}

variable "enable_peering" {
  type        = bool
  description = "true (default) = join the cloud + on-prem-sim VNets with bidirectional peering (the rig's simulated hybrid link). false = drop the peering (real VPN gateway carries traffic, or cloud-only with simulate_onprem=false). Must be false when simulate_onprem=false."
  default     = true
}

variable "decouple_cloud_dns" {
  type        = bool
  description = "false (default) = cloud VNet uses vnet_dns_servers (the DC) for all lookups. true = cloud VNet uses Azure-default DNS + a pinned A record for the DC FQDN, so public/Azure name resolution no longer depends on the DC."
  default     = false
}

variable "dc_hostname" {
  type        = string
  description = "DC short hostname (the A-record name in the realm zone when decouple_cloud_dns=true)."
  default     = ""
}

variable "dc_static_ip" {
  type        = string
  description = "DC private IP (the A-record value when decouple_cloud_dns=true)."
  default     = ""
}

# --- Option A: Azure DNS Private Resolver + conditional forwarding ----------
# The CORPORATE DNS mechanism (multi-DC SRV discovery). Same pattern as option B
# (VNet DNS != DC; AD domain resolved via the DC, everything else via Azure DNS)
# but via a resolver + forwarding ruleset instead of a single pinned A record, so
# it handles _ldap._tcp.<domain> SRV records and DC failover. Gated OFF by default
# so the rig (option B, pinned A record) stays zero-churn. Validated during the
# corporate build against corporate's real network (subnet ranges must fit their
# landing zone; DC IPs from recon: ALTOP-DC01 10.0.10.10, ALTOP-DC02 10.0.10.104,
# domain corp.altopenergy.com — recorded here, finalized in the corporate tfvars).
variable "dns_resolver_enabled" {
  type        = bool
  description = "Option A on. When true the cloud VNet's DNS points at the resolver inbound endpoint, which conditional-forwards ad_forward_domain to ad_dns_servers and defaults everything else to Azure DNS. Off = option B (pinned A record) / DC-DNS."
  default     = false
}

variable "dns_resolver_inbound_subnet_cidr" {
  type        = string
  description = "Dedicated /28 subnet in the cloud VNet for the resolver INBOUND endpoint (delegated to Microsoft.Network/dnsResolvers). Must not overlap app_subnet_cidr. Only used when dns_resolver_enabled=true."
  default     = ""
}

variable "dns_resolver_outbound_subnet_cidr" {
  type        = string
  description = "Dedicated /28 subnet in the cloud VNet for the resolver OUTBOUND endpoint (delegated to Microsoft.Network/dnsResolvers). Must not overlap app_subnet_cidr or the inbound subnet."
  default     = ""
}

variable "dns_resolver_inbound_ip" {
  type        = string
  description = "Static private IP for the resolver inbound endpoint (must lie in dns_resolver_inbound_subnet_cidr, above the .0-.3 reserved range). This is what the VNet dns_servers points at when dns_resolver_enabled=true."
  default     = ""
}

variable "ad_forward_domain" {
  type        = string
  description = "AD DNS domain conditional-forwarded to the DCs (rig: poc0.lab; corporate: corp.altopenergy.com). Empty -> defaults to domain_realm."
  default     = ""
}

variable "ad_dns_servers" {
  type        = list(string)
  description = "DC DNS server IPs the AD domain is forwarded to. CORPORATE (from recon): [\"10.0.10.10\", \"10.0.10.104\"] (ALTOP-DC01/DC02). Placeholder until finalized against corporate's network."
  default     = []
}
