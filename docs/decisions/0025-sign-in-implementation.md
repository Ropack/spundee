# ADR-0025: Sign-in implementation: Google through the ASP.NET Core handler, server-made keys, one audience per resource

- **Status**: Accepted (owner, 2026-12-29)
- **Date**: 2026-12-22
- **Trekker**: TREK-26

## Context

ADR-0021 decided the shape of accounts and sign-in: the server is its own OAuth 2.1 / OpenID
Connect authorization server (OpenIddict), users sign in with Google, an allow-list of Google
subjects admits the owner and the partner, all clients are pre-registered, the app API and `/mcp`
are separate audiences, and the OAuth keys and the Google client secret live in the secret store.
ADR-0023 made the web frontend a confidential client used by the server's own cookie BFF.

Building it (TREK-26) needed choices that ADR-0021 left open and that later tasks (the app's
sign-in, the BFF in TREK-106, the MCP connector in TREK-71, the tunnel in TREK-108) build on:
how the server talks to Google, where the keys and client secrets come from, how native apps'
loopback redirects match, how the audiences are requested and checked, and where the client list
lives. OpenIddict 7.10 was checked for each point; it does not match loopback redirect ports
loosely and does not advertise `none` as a token endpoint authentication method.

## Related decisions

- ADR-0021 (backend and sync) — implements its *Accounts and authentication* section;
  consistent with it. The sign-in rate limit that its *Exposure* section requires is not part
  of this record: TREK-108 built the limiter and TREK-117 applies its sign-in policy to the
  OAuth endpoints.
- ADR-0023 (web frontend) — registers its confidential BFF client; consistent with it.
- ADR-0010 (Google sign-in by refresh token handover) — unrelated flow (Spendee's Firebase
  session); nothing shared.

## Options considered

### Talking to Google

1. **The ASP.NET Core Google handler** (`Microsoft.AspNetCore.Authentication.Google`) signing in
   to a short-lived external cookie, read by the authorization endpoint. Pros: part of ASP.NET
   Core, correlation and PKCE built in, its backchannel is replaceable, so tests run the whole
   flow against a fake Google. Cons: reads the user from the user info endpoint, not from the ID
   token (acceptable: the access token comes straight from Google's token endpoint over TLS with
   the client secret).
2. **The OpenIddict client with its Google web provider.** Pros: validates Google's ID token.
   Cons: a second OpenIddict stack with its own keys; faking Google in tests needs a signed ID
   token and a JWKS document.

### Keys and client secrets

1. **The server creates them** on first start (RSA 3072 signing and encryption keys, a random
   secret per confidential client) and keeps them in the secret store. Pros: no owner step,
   nothing to paste. Cons: no rotation yet.
2. **The owner creates them** and sets them with `secrets set`. Cons: more steps, the same result.

### Loopback redirects

1. **Accept any port on a loopback redirect registered without a port** (RFC 8252 section 7.3),
   with scheme, host, path and query matched exactly, through a small subclass of OpenIddict's
   application manager. Needed by the Windows app, the CLI and Claude Code, whose port the
   operating system picks.
2. **Register fixed ports.** Fragile (the port may be taken) and against RFC 8252.

## Decision

- Google sign-in uses the **ASP.NET Core Google handler** with the OpenID Connect user info
  endpoint. The authorization endpoint matches the allow-list on Google `sub` with
  `email_verified` true, uses the external cookie once (every authorization goes through Google
  again, with account selection), and issues its own tokens whose `sub` is a server user id
  (`users` table), never the Google subject. The token endpoint checks the allow-list again on
  every code exchange and refresh, so removing a subject ends access at the next refresh.
- The **token signing and encryption keys** and the **BFF client secret** are created by the
  server and kept in the secret store (`oauth.signing-key`, `oauth.encryption-key`,
  `oauth.client-secret.<client id>`). The owner sets only `google.client-secret`. Key rotation is
  a follow-up.
- **Clients** are listed in `appsettings.json` (`Spundee:Auth:Clients`; ids and redirect URIs are
  not secret) and the server makes its registrations match the list at every start, deleting any
  other. Each client lists the resources it may use: the app, the CLI and the BFF `api`;
  claude.ai and Claude Code `mcp`. Only the BFF is confidential; every client must use PKCE
  `S256` (`plain` is switched off). Loopback redirects match on any port as above.
- **Audiences**: the resources are `<issuer>/api` and `<issuer>/mcp`. A client asks by resource
  indicator (RFC 8707, as claude.ai does) or by the scope `api` / `mcp`; OpenIddict checks both
  against the client's permissions. A token for another resource gets 401 `invalid_token`, like
  any invalid token. The fallback authorization policy requires an app API token on every
  endpoint, including paths without one; `/health`, the OAuth endpoints, their metadata and the
  Google callback opt out.
- **Lifetimes**: access tokens 15 minutes, checked against the token table so revocation works
  at once; refresh tokens 30 days, sliding and rotating. A redeemed refresh token still works for
  30 seconds (OpenIddict's reuse leeway, set explicitly as `Spundee:Auth:RefreshTokenReuseLeeway`),
  so a client that lost the refresh response can retry; used again after that, it revokes the
  whole chain. A refresh token stolen and used within those 30 seconds is therefore not detected.
- **Bearer tokens** are read from the `Authorization` header only, never from the query string
  or a form body (OAuth 2.1; the RFC 9728 metadata says `bearer_methods_supported: header`).
- **Issuer**: `Spundee:Auth:Issuer` is the public origin and must be set; the server refuses to
  start without a valid one. Outside Development OpenIddict requires HTTPS as the server sees
  the request, so behind the tunnel it needs the forwarded headers from TREK-108.
- The **Flutter app's sign-in** (token storage, offline use, what happens to data from before
  the first sign-in) is its own task.

## Consequences

- The whole sign-in runs in tests without Google: a fake backchannel answers the token and user
  info requests.
- The owner's setup is small: a Google Cloud OAuth client, its id in the service settings, its
  secret through `secrets set`, the issuer, the allow-list (server/README.md, *Sign-in*).
- The Google client secret is read at start: setting or changing it needs a service restart.
- Changing the issuer invalidates every token and the MCP resource URL; every client signs in
  again.
- Follow-up: the sign-in rate limit on the OAuth endpoints and a per-client limiter after
  authentication (TREK-117, to finish before the tunnel is turned on); rotation of the token keys
  (TREK-116); pruning expired token and authorization rows (TREK-119); `/mcp` with its 401
  `WWW-Authenticate` pointing at the resource metadata, and a second look at `claude-ai` as a
  public client (TREK-71); the app's sign-in (TREK-115); the BFF (TREK-106).
