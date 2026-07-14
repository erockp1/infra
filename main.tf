# Stable random suffix for globally-unique names (ACR, etc.). Defined once so
# names never churn across chunks/re-applies.
resource "random_string" "suffix" {
  length  = 6
  lower   = true
  upper   = false
  numeric = true
  special = false
}

# ---------------------------------------------------------------------------
# Modules are wired in additively, one per chunk (each gated so a chunk is a
# clean `terraform apply -var ...` increment on one repo):
#
#   Chunk 1 -> module "network"  (RG, VNets, peering, private DNS, NSG shells)
#   Chunk 2 -> module "dc"        (DC VM + jump; gated by var.deploy_dc)
#   Chunk 5 -> module "app"       (Container Apps env + bind app; var.deploy_app)
# ---------------------------------------------------------------------------

# Chunk 1 — the simulated hybrid boundary.
module "network" {
  source = "./modules/network"

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  create_resource_groups = var.create_resource_groups
  rg_net_name            = local.rg_net_name

  # Build the on-prem simulation on the rig (default true); a cloud-only build
  # (corporate) sets simulate_onprem=false. Peering exists only when we simulate
  # the on-prem side AND haven't replaced it with the real VPN gateway.
  simulate_onprem = var.simulate_onprem
  enable_peering  = var.simulate_onprem && !var.deploy_vpn

  cloud_vnet_cidr  = var.cloud_vnet_cidr
  onprem_vnet_cidr = var.onprem_vnet_cidr
  app_subnet_cidr  = var.app_subnet_cidr
  dc_subnet_cidr   = var.dc_subnet_cidr
  mgmt_subnet_cidr = var.mgmt_subnet_cidr

  # Point both VNets' DNS at the DC's reserved static IP (resolution comes online
  # in Chunk 3 once Samba serves DNS; harmless until then — no VMs yet).
  vnet_dns_servers = [var.dc_static_ip]
  domain_realm     = var.domain_realm

  # DNS decoupling (option B, gated): when true, the cloud VNet uses Azure-default
  # DNS + a pinned A record for the DC FQDN instead of routing all lookups via the DC.
  decouple_cloud_dns = var.decouple_cloud_dns
  dc_hostname        = var.dc_hostname
  dc_static_ip       = var.dc_static_ip

  # DNS conditional forwarding (option A, gated): the corporate mechanism. Off on
  # the rig -> zero-churn. When on, the cloud VNet DNS -> a Private Resolver that
  # forwards the AD domain to the DCs and defaults the rest to Azure DNS.
  dns_resolver_enabled              = var.dns_resolver_enabled
  dns_resolver_inbound_subnet_cidr  = var.dns_resolver_inbound_subnet_cidr
  dns_resolver_outbound_subnet_cidr = var.dns_resolver_outbound_subnet_cidr
  dns_resolver_inbound_ip           = var.dns_resolver_inbound_ip
  ad_forward_domain                 = var.ad_forward_domain
  ad_dns_servers                    = var.ad_dns_servers

  depends_on = [azurerm_resource_provider_registration.network]
}

# Chunk 1b — the REAL hybrid link: an Azure Site-to-Site VPN Gateway that
# replaces the Chunk-1 peering. Gated by deploy_vpn (default false = rig keeps
# the peering, zero-churn). When on, module.network.enable_peering flips false so
# the tunnel is the sole cloud<->on-prem transport. On the rig
# (vpn_simulate_onprem_side=true) it also stands up an on-prem-sim gateway and
# cross-connects the pair — a genuine IPsec tunnel with no real hardware. In
# corporate (false) it builds only the cloud gateway + a Local Network Gateway
# pointing at the real on-site device (values-only swap).
#
# WARNING: VPN gateways bill hourly (no scale-to-zero) and take ~30-45 min to
# create/delete. Deploy deliberately; destroy between sessions like Front Door.
module "vpn" {
  source = "./modules/vpn"
  count  = var.deploy_vpn ? 1 : 0

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  rg_name         = module.network.rg_net_name
  cloud_vnet_name = module.network.cloud_vnet_name
  cloud_vnet_cidr = var.cloud_vnet_cidr

  cloud_gateway_subnet_cidr = var.cloud_gateway_subnet_cidr

  simulate_onprem_side       = var.vpn_simulate_onprem_side
  onprem_vnet_name           = module.network.onprem_vnet_name
  onprem_vnet_cidr           = var.onprem_vnet_cidr
  onprem_gateway_subnet_cidr = var.onprem_gateway_subnet_cidr

  # Corporate real-device inputs (ignored when simulate_onprem_side=true).
  # Provide EITHER a static IP OR an FQDN (for a dynamic-IP device like a Meraki MX).
  onprem_device_public_ip = var.vpn_onprem_device_public_ip
  onprem_device_fqdn      = var.vpn_onprem_device_fqdn
  onprem_address_spaces   = var.vpn_onprem_address_spaces

  vpn_sku        = var.vpn_sku
  vpn_shared_key = var.vpn_shared_key

  use_policy_based_traffic_selectors = var.vpn_use_policy_based_traffic_selectors
  use_custom_ipsec_policy            = var.vpn_use_custom_ipsec_policy

  depends_on = [azurerm_resource_provider_registration.network]
}

# Chunk 2 — the DC VM (bare) + jump admin access. Gated by deploy_dc.
module "dc" {
  source = "./modules/dc"
  count  = var.deploy_dc ? 1 : 0

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  create_resource_groups = var.create_resource_groups
  rg_onprem_name         = local.rg_onprem_name
  rg_net_name            = module.network.rg_net_name

  dc_subnet_id   = module.network.dc_subnet_id
  mgmt_subnet_id = module.network.mgmt_subnet_id
  dc_nsg_name    = module.network.dc_nsg_name
  mgmt_nsg_name  = module.network.mgmt_nsg_name

  mgmt_subnet_cidr = var.mgmt_subnet_cidr
  app_subnet_cidr  = var.app_subnet_cidr
  dc_static_ip     = var.dc_static_ip

  dc_vm_size      = var.dc_vm_size
  jump_vm_size    = var.jump_vm_size
  dc_data_disk_gb = var.dc_data_disk_gb
  dc_image        = var.dc_image
  admin_username  = var.admin_username
  ssh_public_key  = var.ssh_public_key
  home_ip_cidr    = var.home_ip_cidr

  dc_hostname  = var.dc_hostname
  domain_realm = var.domain_realm

  # Chunk 3 — Samba-AD provisioning inputs.
  domain_netbios        = var.domain_netbios
  base_dn               = var.base_dn
  ou_name               = var.ou_name
  dns_forwarder         = var.dns_forwarder
  bind_account_cn       = var.bind_account_cn
  domain_admin_password = var.domain_admin_password
  bind_account_password = var.bind_account_password
  test_users            = var.test_users

  depends_on = [azurerm_resource_provider_registration.compute]
}

# Chunk 5 — the Container App that performs the bind. Gated by deploy_app.
module "app" {
  source = "./modules/app"
  count  = var.deploy_app ? 1 : 0

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  create_resource_groups = var.create_resource_groups
  rg_app_name            = local.rg_app_name
  app_subnet_id          = module.network.app_subnet_id

  acr_name         = local.acr_name
  acr_sku          = var.acr_sku
  app_image_tag    = var.app_image_tag
  app_image_pushed = var.app_image_pushed

  # Shared Key Vault substrate (gated by use_key_vault; off = rig zero-churn).
  tenant_id               = var.tenant_id
  unique_suffix           = random_string.suffix.result
  use_key_vault           = var.use_key_vault
  manage_role_assignments = var.manage_role_assignments

  dc_fqdn               = local.dc_fqdn
  base_dn               = var.base_dn
  domain_realm          = var.domain_realm
  bind_account_dn       = local.bind_account_dn
  bind_account_password = var.bind_account_password

  depends_on = [
    azurerm_resource_provider_registration.app,
    azurerm_resource_provider_registration.containerregistry,
    azurerm_resource_provider_registration.operationalinsights,
  ]
}

# Chunk 6 — QuickSignals (POC 1), the first cloud-native app. Reuses the Chunk-5
# substrate (Container Apps env + ACR) but brings its OWN identity. Gated by
# deploy_quicksignals; requires deploy_app=true (it consumes module.app[0]).
module "quicksignals" {
  source = "./modules/django_app"
  count  = var.deploy_quicksignals ? 1 : 0

  app_name  = "quicksignals"
  app_short = "qs"

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  resource_group_name          = module.app[0].rg_app_name
  container_app_environment_id = module.app[0].environment_id
  environment_default_domain   = module.app[0].environment_default_domain
  acr_login_server             = module.app[0].acr_login_server
  acr_id                       = module.app[0].acr_id
  unique_suffix                = random_string.suffix.result
  key_vault_id                 = module.app[0].key_vault_id
  use_key_vault                = var.use_key_vault
  manage_role_assignments      = var.manage_role_assignments

  image_tag         = var.quicksignals_image_tag
  image_pushed      = var.quicksignals_image_pushed
  django_secret_key = var.quicksignals_django_secret_key

  # Duality (Phase B): the shared LDAP config (local.cloud_app_env) + this app's
  # rig-only stub flag + its two-phase Front Door ID (origin lock).
  extra_env = merge(
    local.cloud_app_env,
    var.quicksignals_stub_permissions ? { AUTH_STUB_PERMISSIONS = "true" } : {},
    var.quicksignals_front_door_id != "" ? { FRONT_DOOR_ID = var.quicksignals_front_door_id } : {},
    var.quicksignals_spp_ace_proxy_url != "" ? { SPP_ACE_PROXY_URL = var.quicksignals_spp_ace_proxy_url } : {},
    # Cloud Entra login (POC pilot). When enabled, the app serves /login/entra/* and
    # resolves users by email against AltopPermissions (so keep stub_permissions=false).
    var.quicksignals_entra_enabled ? {
      ENTRA_ENABLED      = "true"
      ENTRA_AUTHORITY    = var.quicksignals_entra_authority
      ENTRA_CLIENT_ID    = var.quicksignals_entra_client_id
      ENTRA_REDIRECT_URI = var.quicksignals_entra_redirect_uri
      ENTRA_SCOPES       = var.quicksignals_entra_scopes
    } : {},
  )
  ldap_bind_password  = var.bind_account_password
  entra_client_secret = var.quicksignals_entra_client_secret
  onprem_jwt_key      = var.quicksignals_onprem_jwt_key != "" ? var.quicksignals_onprem_jwt_key : null

  # Two warm replicas: redundancy so a restart/roll/node-loss is masked, and load
  # spreads instead of saturating a single replica (which triggered health-probe
  # kills + a restart storm on 2026-07-07). Set 0 to scale-to-zero for the rig budget.
  min_replicas = 2

  # Alerts ride along (nested in the app module) — same receivers across all apps.
  deploy_alerts          = var.deploy_alerts
  alert_emails           = var.alert_emails
  alert_sms_country_code = var.alert_sms_country_code
  alert_sms_phone        = var.alert_sms_phone

  depends_on = [module.app]
}

# Chunk 7 — Front Door (POC 1, Phase C). The shared public edge. Gated by
# deploy_frontdoor; requires deploy_quicksignals=true. Consumes QuickSignals'
# SPA storage host + ACA FQDN (module.quicksignals outputs that don't depend on
# Front Door — no cycle). FRONT_DOOR_ID flows BACK to the app via the two-phase
# var.quicksignals_front_door_id (apply FD, read its front_door_id, re-apply).
module "frontdoor" {
  source = "./modules/frontdoor"
  count  = var.deploy_frontdoor ? 1 : 0

  name_prefix         = var.name_prefix
  tags                = local.tags
  resource_group_name = module.app[0].rg_app_name

  # One endpoint per app, each with its own SPA origin (/*) and API origin
  # (the app's route prefixes). Apps share the profile + WAF + FDID. Each entry is
  # gated on its own deploy flag so a subset (e.g. corporate = QuickSignals only)
  # is valid; on the rig both flags are true -> identical map (zero churn).
  apps = merge(
    var.deploy_quicksignals ? {
      quicksignals = {
        spa_web_host       = module.quicksignals[0].spa_web_host
        aca_fqdn           = module.quicksignals[0].app_fqdn
        api_route_patterns = ["/login/*", "/quicksignal/*", "/healthz", "/static/*", "/admin/*"]
        custom_domain      = var.quicksignals_custom_domain
      }
    } : {},
    var.deploy_baldaydashboard ? {
      baldaydashboard = {
        spa_web_host       = module.baldaydashboard[0].spa_web_host
        aca_fqdn           = module.baldaydashboard[0].app_fqdn
        api_route_patterns = ["/login/*", "/balday/*", "/healthz", "/static/*", "/admin/*"]
        custom_domain      = var.baldaydashboard_custom_domain
      }
    } : {},
    # Galaxy portal (CommonComponents/Login) — the hub at galaxy.altopenergy.com. Its
    # whole API is under /login/*; no app-specific namespace.
    var.deploy_galaxy ? {
      galaxy = {
        spa_web_host       = module.galaxy[0].spa_web_host
        aca_fqdn           = module.galaxy[0].app_fqdn
        api_route_patterns = ["/login/*", "/healthz", "/static/*", "/admin/*"]
        custom_domain      = var.galaxy_custom_domain
      }
    } : {},
    # HR-Dashboard (HR-Dashboard/) — hr.galaxy.altopenergy.com. Unlike the other apps,
    # its API spans FIVE namespaces (verified against each app's urls.py; note the exact
    # case: /employeeDashboard camelCase, /payrolldashboard lowercase). Every prefix must
    # be routed to ACA — an unlisted path would fall through to the SPA origin and 404.
    var.deploy_hr ? {
      hr = {
        spa_web_host       = module.hr[0].spa_web_host
        aca_fqdn           = module.hr[0].app_fqdn
        api_route_patterns = ["/login/*", "/onoffboardingtool/*", "/employeedetails/*", "/processlineitems/*", "/employeeDashboard/*", "/payrolldashboard/*", "/healthz", "/static/*", "/admin/*"]
        custom_domain      = var.hr_custom_domain
      }
    } : {},
    # POC1a proxy: NO SPA (spa_web_host=""), so it owns /* on its ACA origin. Only
    # wired once the proxy image is pushed (its aca_fqdn is null until then).
    var.deploy_proxy && var.proxy_image_pushed ? {
      proxy = {
        spa_web_host       = ""
        has_spa            = false
        aca_fqdn           = module.proxy[0].aca_fqdn
        api_route_patterns = ["/*"]
        custom_domain      = var.proxy_custom_domain
      }
    } : {},
  )

  depends_on = [module.quicksignals, module.baldaydashboard, module.galaxy, module.hr, module.proxy]
}

# Chunk 8 — BalDayDashboard (POC 1, Phase D). The second cloud-native app; same
# module shape as QuickSignals (Chunk 6), reusing the shared LDAP config. Gated
# by deploy_baldaydashboard; requires deploy_app=true.
module "baldaydashboard" {
  source = "./modules/django_app"
  count  = var.deploy_baldaydashboard ? 1 : 0

  app_name  = "baldaydashboard"
  app_short = "bd"

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  resource_group_name          = module.app[0].rg_app_name
  container_app_environment_id = module.app[0].environment_id
  environment_default_domain   = module.app[0].environment_default_domain
  acr_login_server             = module.app[0].acr_login_server
  acr_id                       = module.app[0].acr_id
  unique_suffix                = random_string.suffix.result
  key_vault_id                 = module.app[0].key_vault_id
  use_key_vault                = var.use_key_vault
  manage_role_assignments      = var.manage_role_assignments

  image_tag         = var.baldaydashboard_image_tag
  image_pushed      = var.baldaydashboard_image_pushed
  django_secret_key = var.baldaydashboard_django_secret_key

  extra_env = merge(
    local.cloud_app_env,
    var.baldaydashboard_stub_permissions ? { AUTH_STUB_PERMISSIONS = "true" } : {},
    var.baldaydashboard_front_door_id != "" ? { FRONT_DOOR_ID = var.baldaydashboard_front_door_id } : {},
    # Cloud Entra login (POC pilot). When enabled, the app serves /login/entra/* and
    # resolves users by email against AltopPermissions (so keep stub_permissions=false).
    var.baldaydashboard_entra_enabled ? {
      ENTRA_ENABLED      = "true"
      ENTRA_AUTHORITY    = var.baldaydashboard_entra_authority
      ENTRA_CLIENT_ID    = var.baldaydashboard_entra_client_id
      ENTRA_REDIRECT_URI = var.baldaydashboard_entra_redirect_uri
      ENTRA_SCOPES       = var.baldaydashboard_entra_scopes
    } : {},
  )
  ldap_bind_password  = var.bind_account_password
  entra_client_secret = var.baldaydashboard_entra_client_secret

  # Two warm replicas: redundancy + load spread (mirrors QuickSignals; see the
  # 2026-07-07 autoscaler-flap incident note on the quicksignals module call).
  min_replicas = 2

  # Alerts ride along (nested in the app module) — same receivers across all apps.
  deploy_alerts          = var.deploy_alerts
  alert_emails           = var.alert_emails
  alert_sms_country_code = var.alert_sms_country_code
  alert_sms_phone        = var.alert_sms_phone

  depends_on = [module.app]
}

# Chunk 8c — Galaxy portal (CommonComponents/Login). The dashboard/launcher hub at
# galaxy.altopenergy.com; same django_app module, reusing the shared config. Gated by
# deploy_galaxy; requires deploy_app=true. Its API is all under /login/*.
module "galaxy" {
  source = "./modules/django_app"
  count  = var.deploy_galaxy ? 1 : 0

  app_name  = "galaxy"
  app_short = "gx"

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  resource_group_name          = module.app[0].rg_app_name
  container_app_environment_id = module.app[0].environment_id
  environment_default_domain   = module.app[0].environment_default_domain
  acr_login_server             = module.app[0].acr_login_server
  acr_id                       = module.app[0].acr_id
  unique_suffix                = random_string.suffix.result
  key_vault_id                 = module.app[0].key_vault_id
  use_key_vault                = var.use_key_vault
  manage_role_assignments      = var.manage_role_assignments

  image_tag         = var.galaxy_image_tag
  image_pushed      = var.galaxy_image_pushed
  django_secret_key = var.galaxy_django_secret_key

  extra_env = merge(
    local.cloud_app_env,
    var.galaxy_stub_permissions ? { AUTH_STUB_PERMISSIONS = "true" } : {},
    var.galaxy_front_door_id != "" ? { FRONT_DOOR_ID = var.galaxy_front_door_id } : {},
    var.galaxy_entra_enabled ? {
      ENTRA_ENABLED      = "true"
      ENTRA_AUTHORITY    = var.galaxy_entra_authority
      ENTRA_CLIENT_ID    = var.galaxy_entra_client_id
      ENTRA_REDIRECT_URI = var.galaxy_entra_redirect_uri
      ENTRA_SCOPES       = var.galaxy_entra_scopes
    } : {},
  )
  ldap_bind_password  = var.bind_account_password
  entra_client_secret = var.galaxy_entra_client_secret

  min_replicas = 2

  # Alerts ride along (nested in the app module) — same receivers across all apps.
  deploy_alerts          = var.deploy_alerts
  alert_emails           = var.alert_emails
  alert_sms_country_code = var.alert_sms_country_code
  alert_sms_phone        = var.alert_sms_phone

  depends_on = [module.app]
}

# Chunk 8d — HR-Dashboard (HR-Dashboard/). Same django_app module. Gated by deploy_hr;
# requires deploy_app=true. Cloud-native majority; its \\mars file features are
# duality-gated OFF in the app code (return 501 "on-prem only"). Served at
# hr.galaxy.altopenergy.com. Reuses the shared QuickSignals Entra app reg.
module "hr" {
  source = "./modules/django_app"
  count  = var.deploy_hr ? 1 : 0

  app_name  = "hr"
  app_short = "hr"

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  resource_group_name          = module.app[0].rg_app_name
  container_app_environment_id = module.app[0].environment_id
  environment_default_domain   = module.app[0].environment_default_domain
  acr_login_server             = module.app[0].acr_login_server
  acr_id                       = module.app[0].acr_id
  unique_suffix                = random_string.suffix.result
  key_vault_id                 = module.app[0].key_vault_id
  use_key_vault                = var.use_key_vault
  manage_role_assignments      = var.manage_role_assignments

  image_tag         = var.hr_image_tag
  image_pushed      = var.hr_image_pushed
  django_secret_key = var.hr_django_secret_key

  extra_env = merge(
    local.cloud_app_env,
    var.hr_stub_permissions ? { AUTH_STUB_PERMISSIONS = "true" } : {},
    var.hr_front_door_id != "" ? { FRONT_DOOR_ID = var.hr_front_door_id } : {},
    var.hr_entra_enabled ? {
      ENTRA_ENABLED      = "true"
      ENTRA_AUTHORITY    = var.hr_entra_authority
      ENTRA_CLIENT_ID    = var.hr_entra_client_id
      ENTRA_REDIRECT_URI = var.hr_entra_redirect_uri
      ENTRA_SCOPES       = var.hr_entra_scopes
    } : {},
  )
  ldap_bind_password  = var.bind_account_password
  entra_client_secret = var.hr_entra_client_secret

  min_replicas = 2

  # Alerts ride along (nested in the app module) — same receivers across all apps.
  deploy_alerts          = var.deploy_alerts
  alert_emails           = var.alert_emails
  alert_sms_country_code = var.alert_sms_country_code
  alert_sms_phone        = var.alert_sms_phone

  depends_on = [module.app]
}

# Chunk 8b — Alerts now RIDE ALONG inside each django_app module (see
# modules/django_app/main.tf `module "alerts"`): action group (email + SMS) +
# Container App metric alerts (replica restart / crash-loop / no-live-replicas),
# gated on the app's own image_pushed. Adding a new app gets alerts automatically —
# no separate call to wire up or forget. The receivers are threaded into each app
# call (deploy_alerts / alert_emails / alert_sms_*). The three former top-level
# alerts modules migrate into their apps via the moved blocks below (no
# destroy/recreate of the existing action groups + metric alerts).
moved {
  from = module.alerts[0]
  to   = module.quicksignals[0].module.alerts[0]
}

moved {
  from = module.alerts_baldaydashboard[0]
  to   = module.baldaydashboard[0].module.alerts[0]
}

moved {
  from = module.alerts_galaxy[0]
  to   = module.galaxy[0].module.alerts[0]
}

# Chunk 9 — Entra External ID (CIAM) external tenant. A standalone, gated
# PROTOTYPE of a second, cloud-native identity source (the Azure equivalent of an
# AWS Cognito user pool) for users NOT in the on-prem AD. Self-contained: nothing
# else references it. Gated by deploy_entra (default false = zero-churn).
#
# This module stands up ONLY the tenant. The objects inside it (app registration,
# secret, sign-in user flow, admin-created users) are created by
# scripts/entra_setup.sh — the azuread provider can't yet reliably target an
# external tenant (provider #1772). The demo login app lives in validate/entra/.
# See modules/entra_external_id/README.md for the full run order.
#
# NOTE: creating a ciamDirectories resource needs a DELEGATED USER token — run
# this apply under `az login` as a user (not a service principal).
module "entra_external_id" {
  source = "./modules/entra_external_id"
  count  = var.deploy_entra ? 1 : 0

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  create_resource_groups = var.create_resource_groups
  rg_identity_name       = var.rg_identity_name

  external_tenant_domain_prefix = var.entra_tenant_domain_prefix
  external_tenant_display_name  = var.entra_tenant_display_name
  external_tenant_country_code  = var.entra_tenant_country_code
  external_tenant_location      = var.entra_tenant_location

  depends_on = [azurerm_resource_provider_registration.azureactivedirectory]
}

# Chunk 10 — POC1a: the hybrid reverse proxy as its OWN app + two dummy echo
# backends (CLOUD = default route, ONPREM = allowlist route). A stock Caddy
# container driven ENTIRELY by a route list in a versioned blob — a deploy is
# nothing more than editing the list (no image rebuild). Proves the "default ->
# cloud, explicit on-prem allowlist" mechanism IN ISOLATION, before any real app
# depends on it (Onyx is POC2). Reuses the Chunk-5 substrate; brings its own
# identity. Gated by deploy_proxy; requires deploy_app=true. Two-phase image gate
# (proxy_image_pushed) like the app modules; two-phase FDID (proxy_front_door_id)
# like QuickSignals once Front Door exists.
module "proxy" {
  source = "./modules/proxy"
  count  = var.deploy_proxy ? 1 : 0

  name_prefix = var.name_prefix
  location    = var.location
  tags        = local.tags

  resource_group_name          = module.app[0].rg_app_name
  container_app_environment_id = module.app[0].environment_id
  environment_default_domain   = module.app[0].environment_default_domain
  acr_login_server             = module.app[0].acr_login_server
  acr_id                       = module.app[0].acr_id
  unique_suffix                = random_string.suffix.result
  manage_role_assignments      = var.manage_role_assignments

  image_tag     = var.proxy_image_tag
  image_pushed  = var.proxy_image_pushed
  front_door_id = var.proxy_front_door_id

  depends_on = [module.app]
}
