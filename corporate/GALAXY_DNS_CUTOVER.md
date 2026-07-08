# Galaxy DNS cutover runbook — subdomain-per-app scheme

We serve each app at the **root of its own subdomain** under a shared `galaxy` node:
**`<app>.galaxy.altopenergy.com`** (app label leftmost). No shared-hostname path prefix, so
every app serves at `/` — **no app-code base-path changes**. Each app has its own Front Door
endpoint + its own custom domain; DNS is one CNAME + one TXT per app.

- **QuickSignals → `https://qs.galaxy.altopenergy.com`**
- **BalDay → `https://balday.galaxy.altopenergy.com`**

> ⚠️ **Scheme history (2026-07-08).** Ordering changed `galaxy.<app>` → `<app>.galaxy`, and
> `quicksignals` shortened to `qs`. Earlier hosts (`galaxy.altopenergy.com`,
> `galaxy.quicksignals.altopenergy.com`, `galaxy.balday.altopenergy.com`) are all DELETED from
> Front Door. If any of their DNS records (`_dnsauth.galaxy*`, `galaxy`, `galaxy.quicksignals`,
> `galaxy.balday`) were ever added at GoDaddy, **remove them** — retired.

## Current status — ✅ CUTOVER COMPLETE (2026-07-08)
- **QuickSignals — LIVE on `https://qs.galaxy.altopenergy.com`.** DNS in, domain Approved, managed
  cert issued, `ENTRA_REDIRECT_URI` flipped to the galaxy host, sign-in + sign-out verified in-browser.
- **BalDay — LIVE on `https://balday.galaxy.altopenergy.com`.** DNS in, domain Approved, cert issued
  (propagated to edge after QS — needed a strict consecutive-200 gate), `ENTRA_REDIRECT_URI` flipped,
  login 302 verified against the galaxy callback.
- App reg `2f706d24-…` pruned to 6 live redirect URIs (both galaxy callbacks + azurefd fallbacks;
  retired `galaxy.altopenergy.com` + `galaxy.balday` callbacks removed).
- The old `*.azurefd.net` endpoints keep serving as fallbacks. Steps below are the general recipe
  (already executed for both apps).

## The DNS records (admin → GoDaddy, zone `altopenergy.com`)
Host part only in the Name field; no quotes on the TXT values. TTL 1 Hour.

**QuickSignals — `qs.galaxy.altopenergy.com`**
| Type | Name / Host | Value |
|---|---|---|
| TXT | `_dnsauth.qs.galaxy` | `_ittgzdgpxxlty1dc3ebntg3knu3no91` |
| CNAME | `qs.galaxy` | `ep-altop-quicksignals-aqfbfxfrc4aedrgv.z02.azurefd.net` |

**BalDay — `balday.galaxy.altopenergy.com`**
| Type | Name / Host | Value |
|---|---|---|
| TXT | `_dnsauth.balday.galaxy` | `_hbhrzio76l995my6k94d9c8bvqhle5u` |
| CNAME | `balday.galaxy` | `ep-altop-baldaydashboard-faa7g3egakcnetb6.z02.azurefd.net` |

⏳ **Both TXT tokens expire ~2026-07-15.** If one lapses, regenerate
(`az afd custom-domain regenerate-validation-token -g rg-altop-app --profile-name afd-altop
--custom-domain-name cd-altop-<quicksignals|baldaydashboard>` / re-apply) and use the new value.

## Once the records are in (per app)
1. **Confirm DNS + validation** Pending → Approved, then managed-cert issuance (~15 min–few hrs):
   ```
   nslookup -type=TXT _dnsauth.qs.galaxy.altopenergy.com
   az afd custom-domain show -g rg-altop-app --profile-name afd-altop \
     --custom-domain-name cd-altop-quicksignals --query "{state:domainValidationState, cert:deploymentStatus}" -o json
   ```
   (Route association is already applied by the module — no separate step.)
2. **Owner/`az`: register the galaxy redirect URI** on app reg `2f706d24-…` (APPEND — keep all
   existing; `az ad app update --web-redirect-uris` replaces the whole list, so include them all,
   or use the Portal → Authentication which is additive):
   `https://qs.galaxy.altopenergy.com/login/entra/callback/` and
   `https://balday.galaxy.altopenergy.com/login/entra/callback/`.
3. **Flip the redirect env to the galaxy host** in `corporate/corp.tfvars` +
   `bash corporate/run-apply.sh apply`:
   - `quicksignals_entra_redirect_uri  = "https://qs.galaxy.altopenergy.com/login/entra/callback/"`
   - `baldaydashboard_entra_redirect_uri = "https://balday.galaxy.altopenergy.com/login/entra/callback/"`
     (BalDay currently holds an INTERIM value pointing at its `…azurefd.net` endpoint.)
4. **Verify:** browse `https://<app>.galaxy.altopenergy.com/` → Microsoft sign-in → dashboard.
   `curl -s -o /dev/null -w "%{http_code}" https://<app>.galaxy.altopenergy.com/healthz` → 200.

## Notes
- The default `*.azurefd.net` endpoints keep serving throughout (routes keep `link_to_default_domain`).
- Changing a custom domain's host is a REPLACE and AFD won't delete an associated domain — the
  route must be disassociated first (`az rest` PATCH the routes' `customDomains` to `[]`, then apply
  deletes+recreates). See [[cloud-app-deploy-playbook]].
- Optional hardening later: add the galaxy domains to the Front Door WAF security policy; the FDID
  origin-lock is already armed on both apps.
