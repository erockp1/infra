# ===========================================================================
# Variable surface for the whole rig. The corporate port is a different
# terraform.tfvars over these — never an edit inside a module.
# Grouped by the chunk that first consumes each variable.
# ===========================================================================

# --- Identity / subscription (Chunk 0) -------------------------------------
variable "subscription_id" {
  type        = string
  description = "Azure subscription ID (GUID). From `az account show` .id."
}

variable "tenant_id" {
  type        = string
  description = "Azure tenant ID (GUID). From `az account show` .tenantId."
}

# --- Naming & tags (cross-cutting) -----------------------------------------
variable "name_prefix" {
  type        = string
  description = "Short prefix seeding all names. 2-9 lowercase alphanumerics starting with a letter."
  default     = "altop"
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,8}$", var.name_prefix))
    error_message = "name_prefix must be 2-9 lowercase alphanumeric chars starting with a letter."
  }
}

variable "location" {
  type        = string
  description = "Azure region for all resources."
  default     = "eastus"
}

variable "tags" {
  type        = map(string)
  description = "Extra tags merged onto the base tag set."
  default     = {}
}

variable "owner" {
  type        = string
  description = "owner tag value."
  default     = "erockp1"
}

variable "env" {
  type        = string
  description = "env tag value."
  default     = "rig"
}

variable "delete_after" {
  type        = string
  description = "delete_after tag (YYYY-MM-DD) — a teardown nudge against a forgotten VM."
  default     = ""
}

# --- Resource groups (cross-cutting; the key porting affordance) -----------
variable "create_resource_groups" {
  type        = bool
  description = "true = create the RGs (this rig). false = reference existing RGs by name (corporate, where you get RGs with Contributor and no create rights)."
  default     = true
}

variable "rg_net_name" {
  type        = string
  description = "Networking/shared RG name. Null -> rg-<prefix>-net."
  default     = null
}

variable "rg_onprem_name" {
  type        = string
  description = "On-prem-sim RG name (DC VM, disks, jump). Null -> rg-<prefix>-onprem."
  default     = null
}

variable "rg_app_name" {
  type        = string
  description = "Cloud-app RG name (Container Apps env, ACR, Log Analytics). Null -> rg-<prefix>-app."
  default     = null
}

# --- Subscription-scoped singletons gate (porting / discovery affordance) --
# The RP registrations (providers.tf) and the consumption budget (budget.tf) are
# the only SUBSCRIPTION-scoped resources. In a sub where the RPs are already
# registered and a budget exists, they are no-ops that never surface their
# permission requirement — invisible to the permission-discovery harness (and a
# likely DENY in the corporate sub, where security pre-registers RPs and withholds
# the registration action). Set false to drop them from the plan entirely: for the
# disco harness (same sub, already registered) and for a corporate apply where
# those actions are out of scope. Default true keeps the rig's behavior identical.
variable "manage_subscription_singletons" {
  type        = bool
  description = "true (rig): manage the subscription-scoped RP registrations + budget. false (disco harness / corporate where these are pre-done or denied): drop them from the plan."
  default     = true
}

variable "use_key_vault" {
  type        = bool
  description = "true = provision a shared Key Vault (RBAC mode) and source all app secrets from it. false (rig default) = inline secret values, no Key Vault (zero-churn)."
  default     = false
}

variable "manage_role_assignments" {
  type        = bool
  description = "true (default, rig) = the deploy creates its own role assignments (AcrPull etc.). false (corporate) = the SP can't do roleAssignments/write (ABAC blocks UAA), so an Owner creates AcrPull/KV grants out-of-band."
  default     = true
}

variable "decouple_cloud_dns" {
  type        = bool
  description = "Cloud-VNet DNS strategy. false (rig default) = cloud VNet uses the DC as its DNS server (all lookups, incl. public, forward through the DC). true = cloud VNet uses Azure-default DNS for public/Azure names and resolves the DC's FQDN via a pinned A record in the private DNS zone — so cloud-native DNS no longer depends on the DC. NOTE: option B (single DC by name); standard multi-DC AD SRV discovery needs a resolver + conditional forwarding (option A)."
  default     = false
}

# --- Option A: DNS Private Resolver + conditional forwarding (corporate) -----
# The corporate DNS mechanism (multi-DC SRV discovery). Rig stays on option B
# (decouple_cloud_dns) and leaves this off -> zero-churn. Corporate flips this on
# and finalizes the ranges/DC IPs against its real network (values-only swap).
variable "dns_resolver_enabled" {
  type        = bool
  description = "Option A on: cloud VNet DNS -> a DNS Private Resolver that conditional-forwards ad_forward_domain to ad_dns_servers and defaults the rest to Azure DNS. Off (default) = option B / DC-DNS. Needs its own ACA-env-from-creation (see decouple_cloud_dns build-time note)."
  default     = false
}

variable "dns_resolver_inbound_subnet_cidr" {
  type        = string
  description = "/28 in the cloud VNet for the resolver inbound endpoint (must not overlap app_subnet_cidr). Corporate sizes this against its landing zone."
  default     = "10.50.1.0/28"
}

variable "dns_resolver_outbound_subnet_cidr" {
  type        = string
  description = "/28 in the cloud VNet for the resolver outbound endpoint (no overlap with app/inbound)."
  default     = "10.50.2.0/28"
}

variable "dns_resolver_inbound_ip" {
  type        = string
  description = "Static IP for the resolver inbound endpoint (in dns_resolver_inbound_subnet_cidr, above .3). The cloud VNet dns_servers points here when dns_resolver_enabled=true."
  default     = "10.50.1.4"
}

variable "ad_forward_domain" {
  type        = string
  description = "AD domain conditional-forwarded to the DCs. Empty -> domain_realm (rig poc0.lab). CORPORATE: corp.altopenergy.com."
  default     = ""
}

variable "ad_dns_servers" {
  type        = list(string)
  description = "DC DNS server IPs to forward the AD domain to. CORPORATE (recon): [\"10.0.10.10\" ALTOP-DC01, \"10.0.10.104\" ALTOP-DC02]. Placeholder until finalized against corporate's network."
  default     = []
}

# --- Budget / cost guardrail (Chunk 0) -------------------------------------
variable "budget_alert_email" {
  type        = string
  description = "Email for the cost-alert notifications."
  default     = "erockp1@gmail.com"
}

variable "budget_amount" {
  type        = number
  description = "Monthly budget amount (USD) for the subscription alert."
  default     = 5
}

variable "budget_start_date" {
  type        = string
  description = "Budget start (RFC3339, first of a month). Must not be in the past beyond the allowed window."
  default     = "2026-06-01T00:00:00Z"
}

# --- Networking / address space (Chunk 1) ----------------------------------
variable "cloud_vnet_cidr" {
  type        = string
  description = "Cloud VNet address space."
  default     = "10.50.0.0/16"
}

variable "onprem_vnet_cidr" {
  type        = string
  description = "On-prem-sim VNet address space (disjoint from cloud, and off common corporate ranges)."
  default     = "10.60.0.0/16"
}

variable "app_subnet_cidr" {
  type        = string
  description = "Container Apps infra subnet. /27 min for a workload-profiles env, /23 for consumption-only."
  default     = "10.50.0.0/27"
}

variable "dc_subnet_cidr" {
  type        = string
  description = "DC subnet (on-prem VNet)."
  default     = "10.60.1.0/24"
}

variable "mgmt_subnet_cidr" {
  type        = string
  description = "Management / jump subnet (on-prem VNet)."
  default     = "10.60.2.0/24"
}

variable "dc_static_ip" {
  type        = string
  description = "Reserved static private IP for the DC (>= .4 in dc_subnet). VNet DNS points here."
  default     = "10.60.1.10"
}

variable "aca_env_type" {
  type        = string
  description = "Container Apps environment type."
  default     = "workload_profiles"
  validation {
    condition     = contains(["workload_profiles", "consumption_only"], var.aca_env_type)
    error_message = "aca_env_type must be 'workload_profiles' or 'consumption_only'."
  }
}

# --- On-prem simulation gate (rig vs cloud-only corporate) -----------------
variable "simulate_onprem" {
  type        = bool
  description = "true (default, rig) = build the on-prem simulation (on-prem VNet, dc/mgmt subnets + NSGs, on-prem private-DNS link). false = cloud-only build (corporate): the real on-site network is corporate's own, reached over the VPN. Requires deploy_dc=false."
  default     = true
}

# --- Real hybrid link: Site-to-Site VPN (Chunk 1b) -------------------------
variable "deploy_vpn" {
  type        = bool
  description = "Gate Chunk 1b (the real S2S VPN gateway that replaces the simulated peering). Default false = rig keeps the peering (zero-churn). WARNING: VPN gateways bill hourly (no scale-to-zero) and take ~30-45 min to create/delete."
  default     = false
}

variable "vpn_simulate_onprem_side" {
  type        = bool
  description = "true (rig): also build an on-prem-sim VPN gateway and cross-connect it to the cloud gateway, so a real IPsec tunnel comes up end-to-end with no hardware. false (corporate): build only the cloud gateway + a Local Network Gateway pointing at the real on-site device."
  default     = true
}

variable "vpn_sku" {
  type        = string
  description = "VPN gateway SKU (RouteBased). VpnGw1AZ is the smallest current production S2S SKU (Azure retired the non-AZ VpnGw1-5 SKUs)."
  default     = "VpnGw1AZ"
}

variable "vpn_shared_key" {
  type        = string
  description = "IPsec pre-shared key for the S2S connection(s) (TEST-ONLY on the rig; git-ignored tfvars). Corporate sources it from Key Vault / agrees it with the network team."
  sensitive   = true
  default     = null
}

variable "cloud_gateway_subnet_cidr" {
  type        = string
  description = "GatewaySubnet CIDR carved from the cloud VNet (must not overlap app_subnet_cidr; /27 recommended)."
  default     = "10.50.255.0/27"
}

variable "onprem_gateway_subnet_cidr" {
  type        = string
  description = "GatewaySubnet CIDR carved from the on-prem-sim VNet (rig only; /27 recommended)."
  default     = "10.60.255.0/27"
}

variable "vpn_onprem_device_public_ip" {
  type        = string
  description = "CORPORATE: STATIC public IP of the real on-site VPN device (used when vpn_simulate_onprem_side=false and vpn_onprem_device_fqdn is empty)."
  default     = ""
}

variable "vpn_onprem_device_fqdn" {
  type        = string
  description = "CORPORATE: FQDN of the real on-site VPN device when it has a DYNAMIC public IP (e.g. a Meraki MX at <name>.dynamic-m.com). Takes precedence over vpn_onprem_device_public_ip; the LNG peers by gateway_fqdn (Azure re-resolves it)."
  default     = ""
}

variable "vpn_use_policy_based_traffic_selectors" {
  type        = bool
  description = "true = policy-based (subnet-specific) traffic selectors on the S2S connection — required for a policy-based far-end device like a Meraki MX. false (default) = route-based any-to-any."
  default     = false
}

variable "vpn_use_custom_ipsec_policy" {
  type        = bool
  description = "true = pin an explicit IKEv2 proposal (AES256/SHA256/DHGroup14 · AES256/SHA256/PFS14 · 3600s) on the S2S connection — required for a peer that mandates PFS (e.g. Meraki PFS group 14), which Azure's default policy omits. false (default) = Azure default."
  default     = false
}

variable "vpn_onprem_address_spaces" {
  type        = list(string)
  description = "CORPORATE: on-site network CIDRs reachable over the tunnel (Local Network Gateway address space when vpn_simulate_onprem_side=false)."
  default     = []
}

# --- Domain / realm (Chunks 1,3,4,5) ---------------------------------------
variable "domain_realm" {
  type        = string
  description = "AD realm / DNS domain (clearly-test; avoid bare .local). Drives DC FQDN, cert SAN, base DN."
  default     = "poc0.lab"
}

variable "domain_netbios" {
  type        = string
  description = "NetBIOS / short domain name."
  default     = "POC0"
}

variable "base_dn" {
  type        = string
  description = "LDAP base DN matching the realm."
  default     = "DC=poc0,DC=lab"
}

variable "dc_hostname" {
  type        = string
  description = "DC short hostname. dc_fqdn = <hostname>.<realm>."
  default     = "dc01"
}

variable "ou_name" {
  type        = string
  description = "OU created to hold the test identities."
  default     = "POC0"
}

variable "bind_account_cn" {
  type        = string
  description = "CN of the bind service account."
  default     = "svc-bind"
}

# --- Sensitive identities (Chunks 3,5) — keep in git-ignored tfvars only ----
variable "domain_admin_password" {
  type        = string
  description = "Domain Administrator password set at provision (TEST-ONLY; never a real credential)."
  sensitive   = true
  default     = null
}

variable "dns_forwarder" {
  type        = string
  description = "Upstream DNS forwarder for Samba's internal DNS (Azure-provided DNS by default)."
  default     = "168.63.129.16"
}

variable "bind_account_password" {
  type        = string
  description = "Bind service-account password (TEST-ONLY; never a real credential)."
  sensitive   = true
  default     = null
}

variable "test_users" {
  type        = map(object({ password = string }))
  description = "Test users keyed by sAMAccountName (TEST-ONLY passwords). e.g. { alice = { password = \"...\" } }"
  sensitive   = true
  default     = {}
}

# --- DC / jump VMs (Chunk 2) -----------------------------------------------
variable "dc_vm_size" {
  type        = string
  description = "DC VM size (small B-series)."
  default     = "Standard_B2s"
}

variable "jump_vm_size" {
  type        = string
  description = "Jump VM size."
  default     = "Standard_B1s"
}

variable "dc_data_disk_gb" {
  type        = number
  description = "Data disk size for /var/lib/samba (caching None)."
  default     = 16
}

variable "dc_image" {
  type = object({
    publisher = string
    offer     = string
    sku       = string
    version   = string
  })
  description = "DC/jump OS image. Default Ubuntu 22.04 LTS gen2 (best-trodden for Samba-AD-DC)."
  default = {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key for the DC + jump VMs (key auth only)."
  default     = ""
}

variable "home_ip_cidr" {
  type        = string
  description = "Your home public IP as /32 — the only source allowed to SSH the jump VM."
  default     = ""
}

variable "admin_username" {
  type        = string
  description = "Admin username on the Linux VMs."
  default     = "azadmin"
}

variable "enable_jit" {
  type        = bool
  description = "Seam for the corporate port: JIT VM access instead of the jump VM. Not free-tier (Defender for Servers); leave false for the rig."
  default     = false
}

# --- App / registry (Chunk 5) ----------------------------------------------
variable "acr_sku" {
  type        = string
  description = "Azure Container Registry SKU."
  default     = "Basic"
}

variable "app_image_tag" {
  type        = string
  description = "Tag of the ldap-binder image in ACR."
  default     = "1"
}

variable "app_image_pushed" {
  type        = bool
  description = "Two-phase apply gate: create the container app only after the image is pushed to ACR."
  default     = false
}

# --- Chunk gates (additive apply per chunk) --------------------------------
variable "deploy_dc" {
  type        = bool
  description = "Gate Chunks 2-4 (DC VM, Samba-AD, LDAPS)."
  default     = false
}

variable "deploy_app" {
  type        = bool
  description = "Gate Chunk 5 (Container Apps env + bind app)."
  default     = false
}

# --- QuickSignals app (Chunk 6) — requires deploy_app=true -------------------
variable "deploy_quicksignals" {
  type        = bool
  description = "Gate Chunk 6 (QuickSignals container app + its own identity). Needs deploy_app=true."
  default     = false
}

variable "quicksignals_image_pushed" {
  type        = bool
  description = "Two-phase gate: create the QuickSignals app only after its image is pushed to ACR."
  default     = false
}

variable "quicksignals_image_tag" {
  type        = string
  description = "Tag of the quicksignals image in ACR (first apply only; CI owns it after via ignore_changes)."
  default     = "1"
}

variable "quicksignals_django_secret_key" {
  type        = string
  description = "DJANGO_SECRET_KEY for QuickSignals (TEST-ONLY inline secret; keep in git-ignored tfvars only)."
  sensitive   = true
  default     = null
}

variable "quicksignals_stub_permissions" {
  type        = bool
  description = "RIG-ONLY: set AUTH_STUB_PERMISSIONS=true so Phase B proves bind+duality+JWT without the AltopPermissions DB. MUST stay false for corporate."
  default     = false
}

# --- QuickSignals cloud Entra login (POC pilot) -----------------------------
# Temporary invite-only Entra login while LDAPS can't reach the on-prem DC. When
# enabled the cloud build serves /login/entra/* and resolves users by email
# against AltopPermissions -> keep quicksignals_stub_permissions=false so real
# roles resolve. Values come from the entra_external_id module + entra_setup.sh.
variable "quicksignals_entra_enabled" {
  type        = bool
  description = "Turn on the cloud Entra login path for QuickSignals (sets ENTRA_ENABLED=true)."
  default     = false
}

variable "quicksignals_entra_authority" {
  type        = string
  description = "Entra External ID authority: https://<subdomain>.ciamlogin.com/<tenant-guid> (from `terraform output entra_external_id`)."
  default     = ""
}

variable "quicksignals_entra_client_id" {
  type        = string
  description = "Entra app-registration client id (appId) for QuickSignals."
  default     = ""
}

variable "quicksignals_entra_redirect_uri" {
  type        = string
  description = "OIDC callback URL registered on the app: https://<front-door-host>/login/entra/callback/. Two-phase, like the Front Door ID (fill once Front Door is up)."
  default     = ""
}

variable "quicksignals_entra_scopes" {
  type        = string
  description = "Extra OIDC scopes (comma-separated). openid/profile/offline_access are added by MSAL automatically."
  default     = "email"
}

variable "quicksignals_entra_client_secret" {
  type        = string
  description = "Entra app-registration client secret for QuickSignals (TEST-ONLY inline secret; git-ignored tfvars only). Null = omit. Moves to Key Vault in Task 2 (use_key_vault=true)."
  sensitive   = true
  default     = null
}

# --- Front Door (Chunk 7, Phase C) — requires deploy_quicksignals=true -------
variable "deploy_frontdoor" {
  type        = bool
  description = "Gate Chunk 7 (Front Door + WAF). DESTROY between sessions — Front Door has a base fee and no scale-to-zero."
  default     = false
}

variable "deploy_alerts" {
  type        = bool
  description = "Create the Azure Monitor action group + QuickSignals metric alerts (restart / crash-loop / down). Default false = zero-churn."
  default     = false
}

variable "alert_emails" {
  type        = list(string)
  description = "Email addresses that receive the container alerts."
  default     = []
}

variable "alert_sms_country_code" {
  type        = string
  description = "SMS country code for the alert receiver (e.g. 1 for US). Empty = no SMS."
  default     = ""
}

variable "alert_sms_phone" {
  type        = string
  description = "SMS phone number (digits only, no country code) for the alert receiver. Empty = no SMS."
  default     = ""
}

variable "quicksignals_custom_domain" {
  type        = string
  description = "Custom domain fronting QuickSignals via Front Door (e.g. galaxy.altopenergy.com). Empty = default *.azurefd.net endpoint only. Creating it mints a _dnsauth TXT validation token (frontdoor output custom_domains); route association is a later step after DNS validates."
  default     = ""
}

variable "quicksignals_front_door_id" {
  type        = string
  description = "Front Door resource_guid -> the app's FRONT_DOOR_ID (origin lock). Two-phase: empty on the FD-creating apply, then set to module.frontdoor's front_door_id output and re-apply."
  default     = ""
}

variable "quicksignals_spp_ace_proxy_url" {
  type        = string
  description = "Cloud-only URL for QuickSignals' SPP ACE fetch via the on-prem proxy (read as SPP_ACE_PROXY_URL in helpers.py). Empty on-prem -> direct FTP to pubftp.spp.org; set in the cloud to the proxy's QueryMarketConditions route."
  default     = ""
}

variable "quicksignals_onprem_jwt_key" {
  type        = string
  description = "On-prem JWT signing key for QuickSignals' SPP-proxy hop (== on-prem DJANGO_SECRET_KEY), injected as the secret env ONPREM_JWT_KEY. Empty = omit. Set in git-ignored corp.tfvars."
  sensitive   = true
  default     = ""
}

# --- BalDayDashboard app (Chunk 8, Phase D) — requires deploy_app=true --------
variable "deploy_baldaydashboard" {
  type        = bool
  description = "Gate Chunk 8 (BalDayDashboard container app + its own identity). Needs deploy_app=true."
  default     = false
}

variable "baldaydashboard_image_pushed" {
  type        = bool
  description = "Two-phase gate: create the BalDayDashboard app only after its image is pushed to ACR."
  default     = false
}

variable "baldaydashboard_image_tag" {
  type        = string
  description = "Tag of the baldaydashboard image in ACR (first apply only; CI owns it after via ignore_changes)."
  default     = "1"
}

variable "baldaydashboard_django_secret_key" {
  type        = string
  description = "DJANGO_SECRET_KEY for BalDayDashboard (TEST-ONLY inline secret; git-ignored tfvars only)."
  sensitive   = true
  default     = null
}

variable "baldaydashboard_stub_permissions" {
  type        = bool
  description = "RIG-ONLY: AUTH_STUB_PERMISSIONS=true for BalDayDashboard (GATE B without the AltopPermissions DB). MUST stay false for corporate."
  default     = false
}

variable "baldaydashboard_front_door_id" {
  type        = string
  description = "Front Door resource_guid -> BalDayDashboard's FRONT_DOOR_ID (origin lock). Two-phase, like quicksignals_front_door_id."
  default     = ""
}

variable "baldaydashboard_custom_domain" {
  type        = string
  description = "Custom domain fronting BalDayDashboard via Front Door under the subdomain-per-app scheme (e.g. galaxy.balday.altopenergy.com). Only takes effect when deploy_baldaydashboard=true; then it mints a _dnsauth TXT token (frontdoor output custom_domains) + associates the domain to BalDay's routes. Empty = default *.azurefd.net endpoint only."
  default     = ""
}

# --- Proxy (Chunk 10, POC1a) — requires deploy_app=true ----------------------
variable "deploy_proxy" {
  type        = bool
  description = "Gate Chunk 10 (POC1a: the Caddy reverse proxy + two dummy echo backends). Needs deploy_app=true."
  default     = false
}

variable "proxy_image_pushed" {
  type        = bool
  description = "Two-phase gate: create the proxy container app only after the altop-proxy image is pushed to ACR. The echo backends (public image) come up regardless."
  default     = false
}

variable "proxy_image_tag" {
  type        = string
  description = "Tag of the altop-proxy image in ACR (first apply only; rolled via `az containerapp update` after, via ignore_changes)."
  default     = "1"
}

variable "proxy_front_door_id" {
  type        = string
  description = "Front Door resource_guid -> the proxy's FRONT_DOOR_ID (origin lock). Two-phase, like quicksignals_front_door_id: empty on the FD-creating apply, then set to module.frontdoor's front_door_id and re-apply to arm the FDID guard route."
  default     = ""
}

variable "proxy_custom_domain" {
  type        = string
  description = "Custom domain fronting the proxy via Front Door. Empty = default *.azurefd.net endpoint only. For POC1a the default endpoint is sufficient."
  default     = ""
}

# --- BalDayDashboard cloud Entra login (mirrors quicksignals_entra_*) ----------
# Corporate reuses the QuickSignals workforce app registration (altop-quicksignals-poc):
# _authority / _client_id / _client_secret are the SAME values as the quicksignals_entra_*
# set; only _redirect_uri differs (BalDay's own Front Door host callback, registered on
# that shared app reg). Keep baldaydashboard_stub_permissions=false so email->AltopPermissions
# resolves real roles.
variable "baldaydashboard_entra_enabled" {
  type        = bool
  description = "Turn on the cloud Entra login path for BalDayDashboard (sets ENTRA_ENABLED=true)."
  default     = false
}

variable "baldaydashboard_entra_authority" {
  type        = string
  description = "Entra authority for BalDayDashboard: https://login.microsoftonline.com/<tenant-guid> (workforce) — same value as quicksignals_entra_authority when the app reg is shared."
  default     = ""
}

variable "baldaydashboard_entra_client_id" {
  type        = string
  description = "Entra app-registration client id (appId) for BalDayDashboard — same as quicksignals_entra_client_id when reusing the QuickSignals app reg."
  default     = ""
}

variable "baldaydashboard_entra_redirect_uri" {
  type        = string
  description = "OIDC callback URL registered on the app reg: https://<balday-front-door-host>/login/entra/callback/. Two-phase, like the Front Door ID (fill once Front Door is up)."
  default     = ""
}

variable "baldaydashboard_entra_scopes" {
  type        = string
  description = "Extra OIDC scopes (comma-separated). openid/profile/offline_access are added by MSAL automatically."
  default     = "email"
}

variable "baldaydashboard_entra_client_secret" {
  type        = string
  description = "Entra app-registration client secret for BalDayDashboard (TEST-ONLY inline secret; git-ignored tfvars only) — same as quicksignals_entra_client_secret when the app reg is shared. Null = omit."
  sensitive   = true
  default     = null
}

# --- Galaxy portal (CommonComponents/Login) app — requires deploy_app=true -----
# The dashboard/launcher hub; serves at galaxy.altopenergy.com and links to <app>.galaxy.
variable "deploy_galaxy" {
  type        = bool
  description = "Gate the Galaxy portal container app + its own identity. Needs deploy_app=true."
  default     = false
}

variable "galaxy_image_pushed" {
  type        = bool
  description = "Two-phase gate: false builds the substrate (SPA storage + identity) with no container app; true after the image is in ACR."
  default     = false
}

variable "galaxy_image_tag" {
  type        = string
  description = "Tag of the galaxy image in ACR (first apply only; CI owns it after via ignore_changes)."
  default     = "1"
}

variable "galaxy_django_secret_key" {
  type        = string
  description = "DJANGO_SECRET_KEY for the Galaxy portal (TEST-ONLY inline secret; git-ignored tfvars only)."
  sensitive   = true
  default     = null
}

variable "galaxy_stub_permissions" {
  type        = bool
  description = "RIG-ONLY: AUTH_STUB_PERMISSIONS=true. MUST stay false for corporate (real AltopPermissions)."
  default     = false
}

variable "galaxy_front_door_id" {
  type        = string
  description = "Front Door resource_guid -> the portal's FRONT_DOOR_ID (origin lock). Two-phase, like quicksignals_front_door_id."
  default     = ""
}

variable "galaxy_custom_domain" {
  type        = string
  description = "Custom domain fronting the Galaxy portal via Front Door (galaxy.altopenergy.com — the hub root). Only takes effect when deploy_galaxy=true; then it mints a _dnsauth TXT token + associates the domain to the portal's routes."
  default     = ""
}

variable "galaxy_entra_enabled" {
  type        = bool
  description = "Turn on the cloud Entra login path for the Galaxy portal (sets ENTRA_ENABLED=true)."
  default     = false
}

variable "galaxy_entra_authority" {
  type        = string
  description = "Entra authority for the Galaxy portal (workforce) — same value as quicksignals_entra_authority when the app reg is shared."
  default     = ""
}

variable "galaxy_entra_client_id" {
  type        = string
  description = "Entra app-registration client id for the Galaxy portal — same as quicksignals_entra_client_id when reusing the QuickSignals app reg."
  default     = ""
}

variable "galaxy_entra_redirect_uri" {
  type        = string
  description = "OIDC callback URL registered on the app reg: https://<galaxy-host>/login/entra/callback/. Two-phase (fill once Front Door is up)."
  default     = ""
}

variable "galaxy_entra_scopes" {
  type        = string
  description = "Extra OIDC scopes (comma-separated). openid/profile/offline_access are added by MSAL automatically."
  default     = "email"
}

variable "galaxy_entra_client_secret" {
  type        = string
  description = "Entra app-registration client secret for the Galaxy portal (TEST-ONLY inline secret; git-ignored tfvars only) — same as quicksignals_entra_client_secret when the app reg is shared. Null = omit."
  sensitive   = true
  default     = null
}

# --- HR-Dashboard (HR-Dashboard/) app — requires deploy_app=true ---------------
# Cloud-native majority; \\mars file features are duality-gated OFF in app code.
# Serves at hr.galaxy.altopenergy.com. Reuses the shared QuickSignals Entra app reg.
variable "deploy_hr" {
  type        = bool
  description = "Gate the HR-Dashboard container app + its own identity. Needs deploy_app=true."
  default     = false
}

variable "hr_image_pushed" {
  type        = bool
  description = "Two-phase gate: false builds the substrate (SPA storage + identity) with no container app; true after the image is in ACR."
  default     = false
}

variable "hr_image_tag" {
  type        = string
  description = "Tag of the hr image in ACR (first apply only; CI owns it after via ignore_changes)."
  default     = "1"
}

variable "hr_django_secret_key" {
  type        = string
  description = "DJANGO_SECRET_KEY for HR-Dashboard (TEST-ONLY inline secret; git-ignored tfvars only)."
  sensitive   = true
  default     = null
}

variable "hr_stub_permissions" {
  type        = bool
  description = "RIG-ONLY: AUTH_STUB_PERMISSIONS=true. MUST stay false for corporate (real AltopPermissions)."
  default     = false
}

variable "hr_front_door_id" {
  type        = string
  description = "Front Door resource_guid -> HR's FRONT_DOOR_ID (origin lock). Two-phase, like quicksignals_front_door_id."
  default     = ""
}

variable "hr_custom_domain" {
  type        = string
  description = "Custom domain fronting HR-Dashboard via Front Door (hr.galaxy.altopenergy.com). Only takes effect when deploy_hr=true; then it mints a _dnsauth TXT token + associates the domain to HR's routes."
  default     = ""
}

variable "hr_entra_enabled" {
  type        = bool
  description = "Turn on the cloud Entra login path for HR-Dashboard (sets ENTRA_ENABLED=true)."
  default     = false
}

variable "hr_entra_authority" {
  type        = string
  description = "Entra authority for HR-Dashboard (workforce) — same value as quicksignals_entra_authority when the app reg is shared."
  default     = ""
}

variable "hr_entra_client_id" {
  type        = string
  description = "Entra app-registration client id for HR-Dashboard — same as quicksignals_entra_client_id when reusing the QuickSignals app reg."
  default     = ""
}

variable "hr_entra_redirect_uri" {
  type        = string
  description = "OIDC callback URL registered on the app reg: https://<hr-host>/login/entra/callback/. Two-phase (fill once Front Door is up)."
  default     = ""
}

variable "hr_entra_scopes" {
  type        = string
  description = "Extra OIDC scopes (comma-separated). openid/profile/offline_access are added by MSAL automatically."
  default     = "email"
}

variable "hr_entra_client_secret" {
  type        = string
  description = "Entra app-registration client secret for HR-Dashboard (TEST-ONLY inline secret; git-ignored tfvars only) — same as quicksignals_entra_client_secret when the app reg is shared. Null = omit."
  sensitive   = true
  default     = null
}

# --- Entra External ID / CIAM prototype (Chunk 9) --------------------------
# A standalone, gated proof of a second identity source (Cognito-equivalent user
# pool) for non-AD users. Module creates ONLY the external tenant; the in-tenant
# objects + demo app are driven by scripts/entra_setup.sh + validate/entra/.
variable "deploy_entra" {
  type        = bool
  description = "Gate Chunk 9 (Entra External ID / CIAM external tenant). Default false = zero-churn. NOTE: creating the tenant needs a DELEGATED USER token — apply under `az login` as a user, not an SP."
  default     = false
}

variable "rg_identity_name" {
  type        = string
  description = "RG holding the ciamDirectories resource. Null -> rg-<prefix>-identity."
  default     = null
}

variable "entra_tenant_domain_prefix" {
  type        = string
  description = "Initial domain prefix for the external tenant -> <prefix>.onmicrosoft.com (must be globally unique across Entra). 1-10 lowercase alphanumerics (azapi caps <prefix>.onmicrosoft.com at 26 chars). e.g. altopxNNNN."
  default     = ""
}

variable "entra_tenant_display_name" {
  type        = string
  description = "Display name for the external tenant."
  default     = "Altop External Access (POC)"
}

variable "entra_tenant_country_code" {
  type        = string
  description = "ISO 3166-1 alpha-2 country code fixing the tenant's (immutable) data residency."
  default     = "US"
}

variable "entra_tenant_location" {
  type        = string
  description = "Data-residency GEO for the external tenant (NOT an Azure region): United States | Europe | Asia Pacific | Australia | Japan."
  default     = "United States"
}
