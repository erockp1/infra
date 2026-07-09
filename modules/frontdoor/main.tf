# ===========================================================================
# Chunk 7 — Front Door (POC 1, Phase C). The single public front door, now
# MULTI-APP: a shared profile + WAF, and one endpoint (hostname) PER app via
# for_each over var.apps. Per app:
#   /*                       -> that app's SPA static-website origin (Blob $web)
#   /login|/<app-prefix>|... -> that app's ACA (the Django API), same-origin
# Standard tier + one CUSTOM WAF rule (managed rulesets + Private Link are
# corporate-deferred). The FD->ACA hop is secured by the X-Azure-FDID header
# (the profile resource_guid), enforced by app middleware. terraform destroy
# between sessions — Front Door has a base fee and no scale-to-zero.
# ===========================================================================

resource "azurerm_cdn_frontdoor_profile" "this" {
  name                = "afd-${var.name_prefix}"
  resource_group_name = var.resource_group_name
  sku_name            = "Standard_AzureFrontDoor"
  tags                = var.tags
}

# Apps that actually have a SPA static-website origin. An app with has_spa=false
# (e.g. the POC1a proxy) owns /* on its ACA origin instead, so it gets NO SPA
# origin/route. Keyed on the STATIC has_spa flag (not spa_web_host) so the key set is
# known at plan time even for a new app whose $web storage host is created this apply.
# For every existing SPA app this equals var.apps -> zero churn.
locals {
  spa_apps = { for k, v in var.apps : k => v if v.has_spa }
}

# --- One endpoint per app ----------------------------------------------------
resource "azurerm_cdn_frontdoor_endpoint" "this" {
  for_each                 = var.apps
  name                     = "ep-${var.name_prefix}-${each.key}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  tags                     = var.tags
}

# --- Custom domain (optional, per app) --------------------------------------
# Gated on the app declaring a custom_domain. Azure emits a validation_token to
# publish as a _dnsauth.<host> TXT record; the free managed cert issues after DNS
# validation. The ROUTE association (which makes the domain actually serve) is a
# SEPARATE step done once the domain shows Validated — so creating this is
# impact-free on the live default endpoint.
resource "azurerm_cdn_frontdoor_custom_domain" "this" {
  for_each                 = { for k, v in var.apps : k => v if v.custom_domain != "" }
  name                     = "cd-${var.name_prefix}-${each.key}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  host_name                = each.value.custom_domain

  tls {
    certificate_type = "ManagedCertificate"
  }
}

# --- SPA origin group + origin (per app) ------------------------------------
resource "azurerm_cdn_frontdoor_origin_group" "spa" {
  for_each                 = local.spa_apps
  name                     = "og-spa-${each.key}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {
    sample_size                        = 4
    successful_samples_required        = 3
    additional_latency_in_milliseconds = 50
  }
  health_probe {
    path                = "/"
    request_type        = "HEAD"
    protocol            = "Https"
    interval_in_seconds = 120
  }
}

resource "azurerm_cdn_frontdoor_origin" "spa" {
  for_each                       = local.spa_apps
  name                           = "origin-spa-${each.key}"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.spa[each.key].id
  enabled                        = true
  host_name                      = each.value.spa_web_host
  origin_host_header             = each.value.spa_web_host
  http_port                      = 80
  https_port                     = 443
  priority                       = 1
  weight                         = 1000
  certificate_name_check_enabled = true
}

# --- ACA (API) origin group + origin (per app) ------------------------------
resource "azurerm_cdn_frontdoor_origin_group" "aca" {
  for_each                 = var.apps
  name                     = "og-aca-${each.key}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  load_balancing {
    sample_size                        = 4
    successful_samples_required        = 3
    additional_latency_in_milliseconds = 50
  }
  # The unauthenticated, FDID-exempt health route.
  health_probe {
    path                = "/healthz"
    request_type        = "GET"
    protocol            = "Https"
    interval_in_seconds = 120
  }
}

resource "azurerm_cdn_frontdoor_origin" "aca" {
  for_each                       = var.apps
  name                           = "origin-aca-${each.key}"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.aca[each.key].id
  enabled                        = true
  host_name                      = each.value.aca_fqdn
  origin_host_header             = each.value.aca_fqdn
  http_port                      = 80
  https_port                     = 443
  priority                       = 1
  weight                         = 1000
  certificate_name_check_enabled = true
}

# --- Routes (per app): API patterns to ACA, everything else to the SPA ------
resource "azurerm_cdn_frontdoor_route" "aca" {
  for_each                      = var.apps
  name                          = "route-aca-${each.key}"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this[each.key].id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.aca[each.key].id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.aca[each.key].id]

  supported_protocols    = ["Http", "Https"]
  patterns_to_match      = each.value.api_route_patterns
  forwarding_protocol    = "HttpsOnly"
  https_redirect_enabled = true
  # Keep serving the default *.azurefd.net host; ADD the custom domain (if any) so the
  # same route also serves it. Additive — the default domain is untouched.
  link_to_default_domain          = true
  cdn_frontdoor_custom_domain_ids = each.value.custom_domain != "" ? [azurerm_cdn_frontdoor_custom_domain.this[each.key].id] : []
}

resource "azurerm_cdn_frontdoor_route" "spa" {
  for_each                      = local.spa_apps
  name                          = "route-spa-${each.key}"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this[each.key].id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.spa[each.key].id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.spa[each.key].id]
  # Stamp Cache-Control on the SPA responses (see rule set below). Shared across
  # all apps — the rules match on path, which is identical for every SPA.
  cdn_frontdoor_rule_set_ids = [azurerm_cdn_frontdoor_rule_set.spa_cache.id]

  supported_protocols    = ["Http", "Https"]
  patterns_to_match      = ["/*"]
  forwarding_protocol    = "HttpsOnly"
  https_redirect_enabled = true
  # Keep serving the default *.azurefd.net host; ADD the custom domain (if any) so the
  # same route also serves it. Additive — the default domain is untouched.
  link_to_default_domain          = true
  cdn_frontdoor_custom_domain_ids = each.value.custom_domain != "" ? [azurerm_cdn_frontdoor_custom_domain.this[each.key].id] : []

  # Edge compression. The SPA assets ship from Blob uncompressed (the ~1.85 MB
  # ag-grid chunk was crossing the wire raw -> Lighthouse "enormous network
  # payload"). Front Door gzip/brotli-compresses these content types on the fly,
  # roughly a 4x reduction on the JS/CSS. In AFD Standard compression lives inside
  # the route cache config, so enabling it also turns on edge caching for /* —
  # complementary to the spa_cache rules (hashed assets cache hard; index.html
  # keeps its no-cache header, which Front Door honors so deploys stay fresh).
  cache {
    compression_enabled           = true
    query_string_caching_behavior = "IgnoreQueryString"
    content_types_to_compress = [
      "application/javascript",
      "application/x-javascript",
      "text/javascript",
      "application/json",
      "text/css",
      "text/html",
      "image/svg+xml",
      "application/xml",
      "text/plain",
      "font/ttf",
      "font/otf",
    ]
  }
}

# --- Cache-Control for the SPA static assets ---------------------------------
# The SPA is served from Blob $web, which ships NO Cache-Control -> browsers
# re-download the whole bundle (~3 MB) every visit (Lighthouse: "efficient cache
# lifetimes"). These rules stamp the header at the edge. Vite emits content-hashed
# asset filenames, so /assets/* is safe to cache immutably; index.html must
# revalidate so a new deploy is picked up at once. One shared rule set (rules match
# on path only) attached to every app's SPA route above.
resource "azurerm_cdn_frontdoor_rule_set" "spa_cache" {
  name                     = "spacache"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
}

# Order matters. Rule 1 has NO conditions -> it matches EVERY request and sets
# no-cache (the safe default for index.html and anything unhashed). Rule 2 then
# matches only the hashed asset paths and OVERWRITES to immutable, and stops rule
# processing so nothing can revert it. "Contains assets/" is deliberately used over
# BeginsWith/EndsWith: Front Door's UrlPath leading-slash semantics made the earlier
# BeginsWith/EndsWith pair mismatch (everything fell through to no-cache); Contains
# is unambiguous with or without the leading slash.
resource "azurerm_cdn_frontdoor_rule" "html_no_cache" {
  name                      = "htmlNoCache"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.spa_cache.id
  order                     = 1
  behavior_on_match         = "Continue"

  actions {
    response_header_action {
      header_action = "Overwrite"
      header_name   = "Cache-Control"
      value         = "no-cache"
    }
    # Enabling route-level compression also turns ON edge caching for /*, and a no-cache
    # RESPONSE header does NOT stop Front Door from caching index.html (it cached a stale
    # build over fresh deploys — cost a long debugging session). Explicitly DISABLE edge
    # caching here (matches every request; rule 2 re-enables it for the hashed assets),
    # so a new SPA upload is served immediately with no purge.
    route_configuration_override_action {
      cache_behavior = "Disabled"
    }
  }
}

resource "azurerm_cdn_frontdoor_rule" "assets_immutable" {
  name                      = "assetsImmutable"
  cdn_frontdoor_rule_set_id = azurerm_cdn_frontdoor_rule_set.spa_cache.id
  order                     = 2
  behavior_on_match         = "Stop"

  conditions {
    url_path_condition {
      operator     = "Contains"
      match_values = ["assets/"]
    }
  }

  actions {
    response_header_action {
      header_action = "Overwrite"
      header_name   = "Cache-Control"
      value         = "public, max-age=31536000, immutable"
    }
    # Re-enable edge caching + compression for the content-hashed assets (rule 1 disabled
    # caching for everything). These filenames change on every build, so caching hard is
    # safe and never serves stale content.
    route_configuration_override_action {
      cache_behavior                = "OverrideAlways"
      cache_duration                = "365.00:00:00"
      compression_enabled           = true
      query_string_caching_behavior = "IgnoreQueryString"
    }
  }
}

# --- WAF: one shared custom rule, to prove 'WAF in the path' -----------------
resource "azurerm_cdn_frontdoor_firewall_policy" "this" {
  name                = "waf${var.name_prefix}poc"
  resource_group_name = var.resource_group_name
  sku_name            = "Standard_AzureFrontDoor"
  enabled             = true
  mode                = "Prevention"
  tags                = var.tags

  custom_rule {
    name     = "BlockSentinel"
    enabled  = true
    priority = 1
    type     = "MatchRule"
    action   = "Block"

    match_condition {
      match_variable = "RequestUri"
      operator       = "Contains"
      match_values   = [var.waf_block_sentinel]
    }
  }
}

# Associate the WAF with EVERY app endpoint via ONE security policy (a WAF policy
# can be attached to a profile only once; a single association carries all the
# endpoint domains).
resource "azurerm_cdn_frontdoor_security_policy" "this" {
  name                     = "secpol-${var.name_prefix}-poc"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id

  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.this.id
      association {
        patterns_to_match = ["/*"]
        dynamic "domain" {
          for_each = azurerm_cdn_frontdoor_endpoint.this
          content {
            cdn_frontdoor_domain_id = domain.value.id
          }
        }
      }
    }
  }
}
