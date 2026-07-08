# Galaxy DNS cutover runbook — subdomain-per-app scheme

We serve each app at the **root of its own subdomain** (`galaxy.<app>.altopenergy.com`),
NOT under a shared-hostname path prefix. This keeps every app serving at `/` — **no
app-code base-path changes**. Each app has its own Front Door endpoint + its own custom
domain; DNS is one CNAME + one TXT per app.

- **QuickSignals → `https://galaxy.quicksignals.altopenergy.com`**  (records ready — below)
- **BalDay → `https://galaxy.balday.altopenergy.com`**  (records minted when BalDay deploys)

> ⚠️ **Supersedes the earlier single hub domain `galaxy.altopenergy.com`.** That custom
> domain has been deleted from Front Door. If the teammate already added the old
> `_dnsauth.galaxy` TXT and `galaxy` CNAME, **remove them** — they now point at a domain
> Front Door no longer serves.

## ✅ Tasks yet to be done (outstanding as of 2026-07-08)
The Front Door custom domain + route association are DONE (see "Already done" below); the
default `*.azurefd.net` endpoint keeps serving QuickSignals meanwhile. What's left:

- [ ] **Teammate: add the 2 GoDaddy records** for `galaxy.quicksignals` (table below), and
      **delete the old** `_dnsauth.galaxy` TXT + `galaxy` CNAME if they were ever added.
- [ ] **Confirm domain validation** flips Pending → Approved, then wait for managed-cert
      issuance (steps 1–2 below).
- [ ] **Owner/`az`: register the new Entra redirect URI** on app reg `2f706d24-…`
      (`https://galaxy.quicksignals.altopenergy.com/login/entra/callback/`) — the deploy SP
      cannot edit app regs.
- [ ] **Login cutover:** set `quicksignals_entra_redirect_uri` to the galaxy host in
      `corporate/corp.tfvars` + `run-apply.sh apply` (step 4 below).
- [ ] **Verify end-to-end** on the galaxy host (step 5 below).
### BalDay (deployed 2026-07-08 — LIVE behind Front Door; login pending DNS + redirect URI)
BalDay's container app is Running/Healthy at `ep-altop-baldaydashboard-faa7g3egakcnetb6.z02.azurefd.net`
(SPA 200, /healthz 200, /login/entra/start/ 302 → Microsoft; FDID origin-lock armed). Outstanding:
- [ ] **Teammate: add the 2 GoDaddy records** for `galaxy.balday` (BalDay table below).
- [ ] **Owner/`az`: register BalDay's redirect URI** on app reg `2f706d24-…` (append, keep existing):
      `https://galaxy.balday.altopenergy.com/login/entra/callback/`
      (optionally also the interim `…ep-altop-baldaydashboard-faa7g3egakcnetb6.z02.azurefd.net/login/entra/callback/`).
      The deploy SP cannot edit app regs; `az ad app update --web-redirect-uris` replaces the list, so
      include ALL current URIs when appending (or use the Portal → Authentication, which is additive).
- [ ] **Confirm `galaxy.balday` validation** Pending → Approved + managed cert (same flow as QS steps 1–2).
- [ ] Then browse `https://galaxy.balday.altopenergy.com/` → Microsoft sign-in → dashboard. No further apply.

## QuickSignals — the two DNS records (teammate → GoDaddy, zone `altopenergy.com`)
Enter only the **host part** in the Name field (GoDaddy appends `.altopenergy.com`); no quotes on the TXT value.

| Type | Name / Host | Value | TTL |
|---|---|---|---|
| TXT | `_dnsauth.galaxy.quicksignals` | `_i6bdfkxhf5pr5ptappjahoatygjg6mx` | 1 Hour |
| CNAME | `galaxy.quicksignals` | `ep-altop-quicksignals-aqfbfxfrc4aedrgv.z02.azurefd.net` | 1 Hour |

⏳ **The TXT token expires ~2026-07-15.** If it lapses before the record is added, regenerate
(`az afd custom-domain regenerate-validation-token -g rg-altop-app --profile-name afd-altop
--custom-domain-name cd-altop-quicksignals` / re-apply) and use the new value.

## BalDay — the two DNS records (teammate → GoDaddy, zone `altopenergy.com`)
Host part only in the Name field; no quotes on the TXT value.

| Type | Name / Host | Value | TTL |
|---|---|---|---|
| TXT | `_dnsauth.galaxy.balday` | `_v5j0wzoekm90resawe3t3jpj3bkrv5z` | 1 Hour |
| CNAME | `galaxy.balday` | `ep-altop-baldaydashboard-faa7g3egakcnetb6.z02.azurefd.net` | 1 Hour |

⏳ **BalDay's TXT token also expires ~2026-07-15** (regenerate via `… --custom-domain-name cd-altop-baldaydashboard` if it lapses).

## Already done (Azure side)
- [x] Front Door custom domain `cd-altop-quicksignals` = `galaxy.quicksignals.altopenergy.com`
      (ManagedCertificate), state **Pending** — awaiting the TXT above.
- [x] **Route association applied** — the new domain is on both the SPA `/*` and the API
      routes (verified: both routes list `cd-altop-quicksignals`). `link_to_default_domain`
      stays true, so `ep-…azurefd.net` keeps serving throughout.
- [ ] **Entra redirect URI** for the new host is **NOT yet registered** (needs Owner/`az` —
      the deploy SP can't edit app regs). Register
      `https://galaxy.quicksignals.altopenergy.com/login/entra/callback/` on app reg
      `2f706d24-bdb4-44e2-83f7-924f88786c68` before the login cutover (step 4).

## Steps once the GoDaddy records are in

1. **Confirm DNS propagated** (a few min–1 hr):
   ```
   nslookup -type=TXT _dnsauth.galaxy.quicksignals.altopenergy.com
   nslookup -type=CNAME galaxy.quicksignals.altopenergy.com
   ```
   (or via DoH: `curl -s "https://cloudflare-dns.com/dns-query?name=_dnsauth.galaxy.quicksignals.altopenergy.com&type=TXT" -H "accept: application/dns-json"`)

2. **Confirm Azure validated the domain** (flips Pending → Approved):
   ```
   az afd custom-domain show -g rg-altop-app --profile-name afd-altop \
     --custom-domain-name cd-altop-quicksignals \
     --query "{state:domainValidationState, cert:deploymentStatus}" -o json
   ```
   Managed cert issuance can take ~15 min to a few hours after validation. (Multi-label
   subdomains validate via the same `_dnsauth` TXT flow as a single-label one.)

3. **Route association is already applied** — no action. Verify if desired:
   `az afd route show … --query "customDomains"` lists `cd-altop-quicksignals`.

4. **Login cutover** — point Entra at the galaxy host so sign-in stays same-origin as the SPA
   (the auth cookie must land on the same origin). Register the redirect URI (see above),
   then in `corporate/corp.tfvars` set
   `quicksignals_entra_redirect_uri = "https://galaxy.quicksignals.altopenergy.com/login/entra/callback/"`
   and `bash corporate/run-apply.sh apply` (rolls the container env). After this, login started
   from the raw `*.azurefd.net` host bounces to galaxy — expected; galaxy becomes canonical.

5. **Verify end-to-end:**
   ```
   curl -s -o /dev/null -w "%{http_code}\n" https://galaxy.quicksignals.altopenergy.com/healthz  # 200
   curl -s -o /dev/null -w "%{http_code}\n" https://galaxy.quicksignals.altopenergy.com/          # 200 (SPA)
   ```
   Then in a browser: `https://galaxy.quicksignals.altopenergy.com/` → Microsoft sign-in → dashboard.

## Notes
- The default `*.azurefd.net` endpoint keeps working throughout (routes keep `link_to_default_domain`).
- **BalDay** gets `galaxy.balday.altopenergy.com` when it deploys — its Front Door endpoint
  hostname and TXT token don't exist until then, so its two records are minted as part of the
  BalDay port (same shape as above).
- Optional hardening later: add the galaxy domains to the Front Door WAF security policy; arm
  the FDID origin-lock.
