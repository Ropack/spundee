# ADR-0028: Web frontend implementation: `frontend/` folder, in-memory sessions, own token requests over loopback, one owner

- **Status**: Accepted (owner, 2026-12-31)
- **Date**: 2026-12-29
- **Trekker**: TREK-106

## Context

ADR-0023 decided the web frontend's stack and its cookie sign-in (BFF), and left some points to
TREK-106: session lifetime, whether styles need `'unsafe-inline'`, and how the build gets into
the server. Building it raised three more:

- `web/`, the folder ADR-0023 names, already exists: it is the web platform folder of the
  Flutter app. Flutter fixes that name, and CI runs `flutter build web`. Both projects need
  their own `index.html` there.
- The server is a client of its own OAuth endpoints. Token requests it makes over HTTP come from
  the server itself, so the sign-in limit per address (TREK-117) would count all web users as
  one. Loopback cannot be exempt, because every tunnelled request also arrives from loopback.
- Both allow-listed accounts are equal on the server, but the investment tables hold one
  person's data and have no owner column (ADR-0027).

## Related decisions

- ADR-0023 (web frontend stack): implemented here. This record changes its folder name (`web/`
  to `frontend/`) and its build output folder (`web/dist` to the server's `wwwroot`), and fills
  in what it left open. The rest is unchanged.
- ADR-0021 (backend): consistent. Every data endpoint still needs a sign-in.
- ADR-0025 (sign-in): uses its `spundee-web` client. The fallback policy now accepts a web
  session as well as an app API token; `/mcp` still accepts tokens only.
- ADR-0024 (backups): web sessions and their tokens are not in the database, so not in backups.
- ADR-0027 (Trading 212 on the server, in PR #47): the owner policy is the protection it asks for.

## Options considered

### Folder

1. **`frontend/` (chosen).** Nothing else moves.
2. **A subfolder of `web/`.** Flutter copies everything in `web/` into its own build.

### Sessions

1. **In memory (chosen).** No table with tokens, nothing to encrypt, prune or revoke after a
   restore. A server restart signs web users out; signing in again takes two clicks.
2. **In the database, encrypted.** Survives a restart, but puts refresh tokens in the database
   and in every backup.

### The server's own token requests

1. **Loopback HTTP with the user's address in the forwarded header (chosen).** The server
   already believes that header from loopback. Each request counts against the user it is made
   for, and the standard OpenID Connect handler and OpenIddict stay as they are.
2. **Through the public name.** Out through the tunnel and back; all web users share one budget.
3. **Exempt the server's requests by a secret header.** A second way past the limit to protect.

### Who is the owner

1. **A setting that names one allowed subject (chosen).** Not set means that nobody is the owner.
2. **The first entry of the allow-list.** No new setting, but reordering the list would silently
   hand the data to the other account.

## Decision

- The React app lives in **`frontend/`**. `pnpm build` writes to `server/src/Spundee.Server/wwwroot`
  (not in git), which the server's build and publish take along. It runs in a normal console:
  `install-service.ps1` is elevated, so it only checks that the build is there and up to date.
- **Sessions** are kept in memory. A session ends after 12 hours without use and at most 7 days
  after the sign-in (`Spundee:Web:IdleTimeout`, `Spundee:Web:MaxLifetime`). Every sign-in gets a
  new session key. It ends the old session only if the browser sends its cookie. Browsers normally
  do not, because the cookie is `SameSite=Strict` and the sign-in comes back from another site, so
  after a second sign-in without a sign-out the old session stays valid until one of these limits.
  The access token is refreshed on the server, once for parallel requests. The refresh is
  what applies the allow-list and revocations to a running session, so both take effect within 15
  minutes, as for the app.
- **Cookie**: `__Host-Http-spundee-web`, with the attributes of ADR-0023. Browsers that do not
  know the `__Host-Http-` prefix apply the `__Host-` rules. It is a browser session cookie.
- **CSRF**: the check is part of cookie authentication. Without the `X-Spundee-Csrf` header the
  cookie does not count, and the answer is 401, on every endpoint and method.
- The authorization response uses `response_mode=query`. The default, `form_post`, needs an
  inline script, which the CSP blocks. The code is single-use, bound to PKCE and not logged.
- **Sign-in limit**: `/bff/login` and `/bff/signin-oidc` are sign-in paths. A web sign-in takes six
  requests instead of four, so the default goes from 10 to **20 per minute and address**.
- **Owner**: `Spundee:Auth:OwnerGoogleSubject` names the owner. Endpoints with investment data
  use the policy `OAuthServerInfo.OwnerPolicy`; the other account gets 403.
- **CSP**: `style-src` has `'unsafe-inline'`. Mantine writes `<style>` elements for its theme and
  responsive properties. A nonce would mean generating `index.html` for each request, and the
  chart library's tooltips would still need inline styles. Scripts stay at `'self'`.
- **TypeScript 5.9**, not 7: `openapi-typescript` and `typescript-eslint` do not support 7 yet.
- Apache ECharts and TanStack Table are added with the first screens that use them.

## Consequences

- The owner must set `Spundee:Auth:OwnerGoogleSubject`, or nobody sees investment data.
- Updating the service needs Node.js 24 on the PC (or `-SkipFrontend`) and one more step.
- Dependabot covers `frontend/` (npm) only. ADR-0023 also names NuGet and pub, which have no
  Dependabot configuration yet; adding them is separate work.
- Redeploying or restarting the server signs web users out.
- The server must listen on a loopback HTTP address, as it does now. With HTTPS only on Kestrel
  the web sign-in would fail.
- Injected styles are possible if a page ever renders untrusted HTML; React escapes by default.
- Revisit when: restarts sign people out too often; TypeScript 7 is supported by the tools; data
  needs more than "owner or not" (TREK-52).
