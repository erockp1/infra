# galaxy.altopenergy.com — DNS cutover runbook

What must happen for **https://galaxy.altopenergy.com** to serve QuickSignals through
Azure Front Door, and what's left once the teammate adds the GoDaddy records.

## The two DNS records (teammate → GoDaddy, zone `altopenergy.com`)
Enter only the host part in the Name field (GoDaddy appends the domain); no quotes on the TXT.

| Type | Name / Host | Value | TTL |
|---|---|---|---|
| TXT | `_dnsauth.galaxy` | `_3baazicn5vd84sefob584926vncynp7` | 1 Hour |
| CNAME | `galaxy` | `ep-altop-quicksignals-aqfbfxfrc4aedrgv.z02.azurefd.net` | 1 Hour |

⏳ **The TXT token expires ~2026-07-15.** If it lapses before the record is added, regenerate it
(`az afd custom-domain regenerate-validation-token` / re-apply) and use the new value.

## Already done (Azure side)
- [x] Front Door custom domain `cd-altop-quicksignals` created for `galaxy.altopenergy.com`
      (ManagedCertificate), state **Pending** — awaiting the TXT above.
- [x] `galaxy` callback + root registered on the Entra app reg (`2f706d24-…`) redirect URIs.
- [x] **Route association** applied — `galaxy` is on the SPA `/*` + API `/login/*…` routes
      (`cdn_frontdoor_custom_domain_ids`). Verified: both routes list `cd-altop-quicksignals`.

## Steps once the GoDaddy records are in

1. **Confirm DNS propagated** (a few min–1 hr):
   ```
   nslookup -type=TXT _dnsauth.galaxy.altopenergy.com
   nslookup -type=CNAME galaxy.altopenergy.com
   ```
   (or via DoH: `curl -s "https://cloudflare-dns.com/dns-query?name=_dnsauth.galaxy.altopenergy.com&type=TXT" -H "accept: application/dns-json"`)

2. **Confirm Azure validated the domain** (flips Pending → Approved):
   ```
   az afd custom-domain show -g rg-altop-app --profile-name afd-altop \
     --custom-domain-name cd-altop-quicksignals \
     --query "{state:domainValidationState, cert:deploymentStatus}" -o json
   ```
   Managed cert issuance can take ~15 min to a few hours after validation.

3. **Ensure the route association is applied** (if not already):
   `bash corporate/run-apply.sh apply` — associates `galaxy` with the QuickSignals routes.
   Verify: `az afd route show … --query "customDomains"` lists the galaxy domain.

4. **Login cutover** — point Entra at galaxy so sign-in stays on the galaxy host (the cookie must
   land on the same origin as the SPA). In `corporate/corp.tfvars` set
   `quicksignals_entra_redirect_uri = "https://galaxy.altopenergy.com/login/entra/callback/"`, then
   `bash corporate/run-apply.sh apply` (rolls the container env). The galaxy callback is already
   registered on the app reg. NOTE: after this, login initiated from the raw `*.azurefd.net` host
   will bounce to galaxy — expected; galaxy becomes the canonical URL.

5. **Verify end-to-end:**
   ```
   curl -s -o /dev/null -w "%{http_code}\n" https://galaxy.altopenergy.com/healthz     # 200
   curl -s -o /dev/null -w "%{http_code}\n" https://galaxy.altopenergy.com/             # 200 (SPA)
   ```
   Then in a browser: `https://galaxy.altopenergy.com/` → Microsoft sign-in → dashboard.

## Notes
- The default `*.azurefd.net` endpoint keeps working throughout (routes keep `link_to_default_domain`).
- Optional hardening later: add `galaxy` to the Front Door WAF security policy (it currently covers
  the default endpoint domains); arm the FDID origin-lock.
