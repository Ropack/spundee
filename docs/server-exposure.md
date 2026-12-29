# Server exposure and runbook

How the Spundee server on the owner's PC is published on the internet, and how to keep it
running and patched. Decision: [ADR-0021](decisions/0021-backend-and-sync.md), *Exposure*
(exposure A, fully public, chosen 2026-12-21). Task: TREK-108.

The server listens on `http://localhost:5080` only. **Tailscale Funnel** publishes it at
`https://<machine>.<tailnet>.ts.net` (TLS ends on the PC); **Cloudflare Tunnel** is the fallback
if Funnel is unreliable on Windows. The phones need nothing installed.

> Do not turn the tunnel on before authentication (TREK-26) is deployed. Until then the only
> endpoint is `GET /health`, but every endpoint added later must require a token.

## What being public means

- **Everything is on the internet.** OAuth, the allowlist, rate limiting and timely updates are
  the whole defence of the financial data. Any endpoint added later must require a token.
- **The name is found at once.** The `*.ts.net` certificate (or your domain's) is listed in
  Certificate Transparency logs; scanners start probing within minutes. Expect 404s and 400s
  for `/wp-login.php` and the like in the request log.
- **No WAF.** Funnel has no firewall or DDoS filter in front of the PC: a flood reaches the PC
  and its home connection. The server's rate limits answer 429 cheaply, but cannot protect the
  uplink. If that becomes a problem, Cloudflare Tunnel (below) adds Cloudflare's free filtering,
  at the cost of TLS ending at Cloudflare.
- **Bandwidth.** Funnel's bandwidth limits are not published (see *Bandwidth* below).
- **Turning it off** is one command: `.\server\deploy\disable-tunnel.ps1` (elevated).

## What the server does

Implemented in `server/src/Spundee.Server/Exposure/` and covered by `ExposureTests` and
`RateLimitTests`.

- **Forwarded headers, trusted only from loopback.** Every tunnelled request reaches Kestrel
  from `127.0.0.1`. Only from loopback (`127.0.0.0/8`, `::1`, plus `Spundee:Exposure:KnownProxies`)
  does the server read the client address and the scheme: `X-Forwarded-For` (Funnel; only the
  last entry, the one the tunnel appended) or `CF-Connecting-IP` (Cloudflare), and
  `X-Forwarded-Proto`. The scheme matters for the OAuth redirect URIs and the `__Host-` `Secure`
  cookie of the web frontend (ADR-0023). `X-Forwarded-Host` is ignored: both tunnels pass the
  public name in `Host` itself.
- **Loopback grants nothing.** No endpoint checks for a local caller, and there is no HTTP
  admin endpoint. Local administration goes through the secrets pipe and the scripts.
- **Host filtering.** `AllowedHosts` lists the names the server answers to; any other `Host`
  gets 400. The shipped value is `localhost;127.0.0.1;[::1]`; `enable-funnel.ps1` adds the public
  name as a service setting (machine-specific, so it is not in the repository).
- **HSTS** (one year, no subdomains, no preload) on HTTPS requests outside Development, and
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer` on
  every response, with a `Permissions-Policy` and the content security policy of the web
  frontend (scripts from the server only; inline styles allowed, ADR-0028). Answers under `/api`
  and `/bff` are never cached (`no-store`).
- **Rate limiting** (fixed windows, answer 429 with `Retry-After`):
  every request counts against its client address. The sign-in paths (`/connect/authorize`,
  `/connect/token`, `/connect/revoke`, `/signin-google`, `/bff/login` and `/bff/signin-oidc`) share a
  second, much stricter limit per address; one sign-in takes four requests, from the web six.
  The token requests the server makes to itself for a web user count against that user's address. Both run before authentication, because
  OpenIddict and the Google handler answer some of these paths there. Requests with a valid
  access token also count against their subject and OAuth client, whatever address they come
  from; this limiter runs after authorization. An IPv6 client counts as its /64 network, since
  one line usually has a whole /64; the request log keeps the full address.
- **Request log without secrets.** One line per request: method, path (no query string, which
  can hold an OAuth code), status, duration and client address; never headers, cookies or
  bodies. Category `Microsoft.AspNetCore.HttpLogging.HttpLoggingMiddleware`, level Information.
  The Windows event log keeps only warnings and errors, so on the service these lines are not
  stored by default (see *Checking the client address*).

### Settings

Set on the service with `.\server\deploy\set-service-setting.ps1 -Name <NAME> -Value <value>`
(names with `__`), then `Restart-Service SpundeeServer`.

| Setting | Default | Meaning |
|---|---|---|
| `AllowedHosts` | `localhost;127.0.0.1;[::1]` (`*` in Development) | Host names the server answers to, `;`-separated. Add the public name. |
| `Spundee:Exposure:ClientIpHeader` | `X-Forwarded-For` | `CF-Connecting-IP` with Cloudflare Tunnel. |
| `Spundee:Exposure:KnownProxies:<n>` | none | Extra trusted proxy addresses besides loopback (a container's bridge gateway). |
| `Spundee:Exposure:RateLimit:WindowSeconds` | `60` | Window length. |
| `Spundee:Exposure:RateLimit:PermitsPerIp` | `300` | Requests per window per client address (IPv6: per /64). |
| `Spundee:Exposure:RateLimit:PermitsPerClient` | `300` | Requests per window per signed-in subject and OAuth client. |
| `Spundee:Exposure:RateLimit:SignInPermitsPerIp` | `20` | Requests per window per client address (IPv6: per /64) to all sign-in paths together. |

## Setting up Tailscale Funnel (owner steps)

One time, on the PC:

1. Install Tailscale for Windows (<https://tailscale.com/download/windows>) and sign in with
   the account that owns your tailnet. Install it on the PC only; the phones need nothing.
2. In the admin console (<https://login.tailscale.com/admin>):
   - **DNS**: MagicDNS on, and **HTTPS Certificates** enabled.
   - **Access controls**: the policy must give the PC the `funnel` node attribute, for example
     `"nodeAttrs": [{"target": ["autogroup:member"], "attr": ["funnel"]}]` (new tailnets have it).
   - **Machines**: optionally rename the PC so its name says nothing about you; the public
     name is `<machine>.<tailnet>.ts.net` and becomes the OAuth issuer, so pick it before
     clients sign in.
   - **Machines → the PC → Disable key expiry**, so the tunnel does not stop after 180 days.
3. Turn on Tailscale auto-update: `tailscale set --auto-update` (elevated).
4. Once TREK-26 is deployed, in an elevated PowerShell at the repository root:

   ```powershell
   .\server\deploy\enable-funnel.ps1 -WhatIf   # shows the name and the steps
   .\server\deploy\enable-funnel.ps1
   ```

   It adds the public name to `AllowedHosts`, restarts the service and runs
   `tailscale funnel --bg --https=443 http://127.0.0.1:5080`. The setting survives reboots.

By hand, the same:

```powershell
tailscale status --json | ConvertFrom-Json | ForEach-Object { $_.Self.DNSName }   # the public name, with a trailing dot
.\server\deploy\set-service-setting.ps1 -Name AllowedHosts -Value 'localhost;127.0.0.1;[::1];<machine>.<tailnet>.ts.net'
Restart-Service SpundeeServer
tailscale funnel --bg --https=443 http://127.0.0.1:5080
tailscale funnel status
```

### Off switch

```powershell
.\server\deploy\disable-tunnel.ps1
```

It runs `tailscale funnel --https=443 off` and stops and disables the `cloudflared` service if
there is one. The server keeps running on localhost. `tailscale down` (or quitting Tailscale)
also takes Funnel off, until Tailscale starts again.

### Checks after turning it on

From a phone **on mobile data** (Wi-Fi off):

1. `https://<machine>.<tailnet>.ts.net/health` answers 200 with an empty page.
2. Any other path answers 401 without a token (after TREK-26; before it, 404).
3. From a computer outside the tailnet: `curl -sI https://<machine>.<tailnet>.ts.net/health`
   shows `strict-transport-security`, `x-content-type-options` and `x-frame-options`.
4. `curl -s -o NUL -w "%{http_code}" -H "Host: evil.example" http://localhost:5080/health` on the
   PC answers 400 (host filtering is on).

### Checking the client address

To see the request log once (for example to confirm Funnel passes the real client address in
`X-Forwarded-For`):

```powershell
.\server\deploy\set-service-setting.ps1 -Name Logging__EventLog__LogLevel__Default -Value Information
Restart-Service SpundeeServer
# open /health from the phone, then look at Event Viewer > Windows Logs > Application, source SpundeeServer
.\server\deploy\set-service-setting.ps1 -Name Logging__EventLog__LogLevel__Default -Remove
Restart-Service SpundeeServer
```

The request line must show the phone's public address as `ClientIp`, not `127.0.0.1` or a
Tailscale `100.x` address. If it shows something else, rate limiting treats every client as
one: record it on TREK-108's follow-up and keep the limits generous.

## Bandwidth (owner step)

Funnel's limits are not published, so measure with real attachment sizes. A receipt photo from
the phone is about 3.4 MB; measure 3 MB, 10 MB and 25 MB files. Funnel serves a folder on a
second public port without touching the server:

```powershell
mkdir C:\dev\_tmp\funnel-bw
fsutil file createnew C:\dev\_tmp\funnel-bw\3mb.bin 3145728
fsutil file createnew C:\dev\_tmp\funnel-bw\10mb.bin 10485760
fsutil file createnew C:\dev\_tmp\funnel-bw\25mb.bin 26214400
tailscale funnel --bg --https=8443 C:\dev\_tmp\funnel-bw
```

From a computer outside the tailnet (or a phone on mobile data with a speed-test browser page),
three times per file:

```bash
curl -s -o /dev/null -w "%{size_download} bytes in %{time_total}s = %{speed_download} B/s\n" https://<machine>.<tailnet>.ts.net:8443/10mb.bin
```

Then turn it off: `tailscale funnel --https=8443 off`. Upload speed needs the attachment
endpoint; measure it the same way when attachment sync exists. Record the results here:

| Date | File | Direction | From | Result | Notes |
|---|---|---|---|---|---|
| pending | 3 / 10 / 25 MB | download | mobile data | | |

## Fallback: Cloudflare Tunnel (owner steps)

Use it only if Funnel is unreliable. **TLS ends at Cloudflare: Cloudflare can read all traffic,
including financial data, OAuth codes, tokens and cookies.** It needs a domain whose DNS is on
Cloudflare (about 10 EUR a year). Changing the public name later makes every client sign in
again (the name is the OAuth issuer).

1. Add the domain to Cloudflare (free plan) and point its name servers there.
2. Install cloudflared: `winget install --id Cloudflare.cloudflared`.
3. In an elevated PowerShell:

   ```powershell
   cloudflared tunnel login
   cloudflared tunnel create spundee
   cloudflared tunnel route dns spundee spundee.<your-domain>
   ```

4. Copy `server/deploy/cloudflared-config.example.yml` to
   `C:\Windows\System32\config\systemprofile\.cloudflared\config.yml`, copy the tunnel's
   credentials JSON (created by `tunnel create` in your profile's `.cloudflared`) next to it, and
   fill in the placeholders.
5. `cloudflared service install`, then:

   ```powershell
   .\server\deploy\set-service-setting.ps1 -Name AllowedHosts -Value 'localhost;127.0.0.1;[::1];spundee.<your-domain>'
   .\server\deploy\set-service-setting.ps1 -Name Spundee__Exposure__ClientIpHeader -Value CF-Connecting-IP
   Restart-Service SpundeeServer
   ```

6. Turn Funnel off (`tailscale funnel --https=443 off`); run one tunnel, not both.
7. In the Cloudflare dashboard: SSL/TLS mode *Full*, *Always Use HTTPS* on; optionally a rate
   limiting rule and Bot Fight Mode (free).

Off switch: the same `disable-tunnel.ps1`. Updates: `winget upgrade --id Cloudflare.cloudflared`
monthly, then `Restart-Service cloudflared`.

## Runbook

### Rebuild and redeploy

After merging server or web frontend changes, at the repository root on `main`. First in a
**normal** PowerShell, so the npm packages of the frontend's toolchain do not run as administrator:

```powershell
git pull
Push-Location frontend; corepack pnpm install --frozen-lockfile; corepack pnpm build; Pop-Location
```

Then in an elevated one:

```powershell
.\server\deploy\install-service.ps1
```

It republishes to `%ProgramFiles%\Spundee\Server`, restarts the service and checks `/health`.
Service settings (`AllowedHosts`, certificates) live in the service's registry key and survive.
The tunnel needs no change.

### Patching

- **.NET runtime.** The service is framework-dependent: it runs on the machine-wide ASP.NET
  Core 10 runtime. Turn on *Windows Update → Advanced options → Receive updates for other
  Microsoft products* so .NET servicing updates arrive through Microsoft Update, then
  `Restart-Service SpundeeServer` after they install (`dotnet --list-runtimes` shows the
  version). The alternative is a self-contained publish, which must be rebuilt and redeployed
  for every .NET patch.
- **NuGet packages.** Dependabot only opens PRs; nothing updates until a PR is merged and the
  service redeployed. Security advisories for the server's packages need a prompt merge and
  redeploy.
- **Tailscale**: `tailscale set --auto-update` (once). **cloudflared**: `winget upgrade` monthly
  (above).
- **Windows**: automatic updates on; the service restarts with the PC.

### If something looks wrong

1. `.\server\deploy\disable-tunnel.ps1` first; the data stays on the PC.
2. Look at the Application event log (source `SpundeeServer`) and, if useful, turn the request
   log on as in *Checking the client address*.
3. Revoke tokens or rotate secrets as needed (TREK-26, `secrets set`), patch, then publish again.

## Hybrid exposure (not built)

If exposure B (ADR-0021) is ever chosen, do not rely on Funnel path mappings alone. The server
would listen on two loopback ports: the public route groups (OAuth and OpenID endpoints, `/mcp`,
the bank callback) mapped only on the port Funnel publishes, and the sync, attachment and
frontend API only on a second port published with `tailscale serve` (tailnet only). A tunnel
misconfiguration then cannot expose the sync API. The phones would need the Tailscale app.
