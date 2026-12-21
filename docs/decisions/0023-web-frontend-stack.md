# ADR-0023: Web frontend in React with TypeScript, served by the ASP.NET server behind a cookie BFF

- **Status**: Accepted (owner, 2026-12-22)
- **Date**: 2026-12-21
- **Trekker**: TREK-113 (EPIC-5); implementation in TREK-106

## Context

The owner wants a separate web frontend to browse the data the backend collects: Trading 212
trades, dividends and cash, the realised gains report (TREK-104), the entry records
(ADR-0011), and later bank transactions (TREK-61) and market data (TREK-62). The owner prefers a
separate app over showing this data in the Flutter desktop or web build.

The backend is decided in ADR-0021: an ASP.NET Core server (C#, .NET 10 LTS) on the owner's
Windows PC, **fully public** through Tailscale Funnel, its own OAuth 2.1 / OpenID Connect
authorization server (OpenIddict) with Google sign-in and an allowlist of two users,
pre-registered clients only, and an OpenAPI document generated at build time. ADR-0021 already
says the web frontend is "a pre-registered browser client" that "may be served by the ASP.NET
server".

### Owner answers (2026-12-21, in the TREK-113 session)

- **Frontend skills**: strong C# and ASP.NET Core, and **comfortable with React and
  TypeScript** (has built React apps).
- **Charts**: **important and interactive**: time series with zoom, tooltips and several series
  (portfolio value over time, gains per year, later spending by category). Charts are a main
  reason for the app.
- **Devices**: **mainly the desktop browser**, but usable on a phone browser for a quick look.
- **Read or write**: **read-only first**, editing later (for example categorising
  transactions, resolving sync conflicts, fixing entry records).
- **Acceptance (2026-12-22)**: the owner accepted the recommended stack (React with
  TypeScript, same-origin cookie BFF, the libraries below) and the deprioritisation of the
  Flutter web mode (TREK-47).

### Facts checked for this record (December 2026)

- **.NET**: .NET 10 is the LTS release; .NET 11 (STS) shipped in November 2026. Microsoft names
  Blazor its main investment in .NET web UI; Razor Pages and MVC stay supported.
  Blazor Web App render modes: static SSR, Interactive Server (a SignalR circuit per user),
  Interactive WebAssembly and Auto
  ([ASP.NET Core 11 release notes](https://learn.microsoft.com/en-us/aspnet/core/release-notes/aspnetcore-11)).
- **Browser-based OAuth clients**: the IETF "OAuth 2.0 for Browser-Based Applications" is now
  RFC 10017 / BCP 212 (August 2026). It ranks a **backend for frontend (BFF)** first, a
  token-mediating backend second and a browser-only public client with PKCE last. It strongly
  recommends a BFF for applications with personal or sensitive data. In a BFF the tokens never
  reach the browser; the session cookie is `__Host-` prefixed, `Secure`, `HttpOnly`,
  `SameSite=Strict`, `Path=/`, with no `Domain`
  ([datatracker](https://datatracker.ietf.org/doc/draft-ietf-oauth-browser-based-apps/)).
- **BFF without extra products**: Microsoft's "Blazor Web App with OIDC" guidance builds the BFF
  from the built-in OpenID Connect and cookie handlers (`SaveTokens`, a cookie refresher) and,
  in one sample, YARP. It needs no Duende product
  ([Microsoft Learn](https://learn.microsoft.com/en-us/aspnet/core/blazor/security/blazor-web-app-with-oidc)).
  Duende BFF is a paid product for production use. OpenIddict (7.10, December 2026) has
  official samples for an MVC client (Velusia), a Blazor WebAssembly public client (Balosar) and
  BFF setups with YARP (Dantooine, Geonosis)
  ([openiddict-samples](https://github.com/openiddict/openiddict-samples)).
- **OpenAPI document at build time**: `Microsoft.Extensions.ApiDescription.Server` writes the
  document on build; .NET 10 emits OpenAPI 3.1. `Microsoft.Extensions.ApiDescription.Client` is
  deprecated in .NET 10
  ([OpenAPI docs](https://learn.microsoft.com/aspnet/core/fundamentals/openapi/aspnetcore-openapi)).
- **TypeScript client generators**: `openapi-typescript` with `openapi-fetch` (types only plus a
  small typed `fetch` wrapper), `@hey-api/openapi-ts` (still 0.x), `orval` (TanStack Query hooks,
  large output), Kiota (also for C#). For Blazor the usual way is a shared C# DTO library with
  no generation.
- **Grids and charts**:
  - Blazor: MudBlazor 9 (MIT; DataGrid, basic charts including a time series), Radzen.Blazor
    (MIT; DataGrid, about 30 SVG chart types), Blazor-ApexCharts (MIT wrapper around ApexCharts.js;
    the best Blazor option for zoomable time series), QuickGrid (built in, minimal).
  - React: TanStack Table (MIT, headless), AG Grid Community (MIT; grouping and pivot are paid),
    Apache ECharts (Apache-2.0; zoom, brush, large data, every common chart type), TradingView
    Lightweight Charts v5 (Apache-2.0 with an attribution notice; specialised for price series).
- **Versions**: React 19.3 (September 2026), Vite 8 (Rolldown), Svelte 5 with SvelteKit 3
  (October 2026), Nuxt 4 (Vue 3), htmx 2.x as the default and htmx 4.0 released in August 2026.
- **Content Security Policy**: Blazor WebAssembly needs `script-src 'wasm-unsafe-eval'`;
  Blazor Web App needs a nonce or hash for its import map and `connect-src wss:` for circuits
  ([Blazor CSP](https://learn.microsoft.com/en-us/aspnet/core/blazor/security/content-security-policy)).
  A Vite production build emits only external, hashed scripts, so `script-src 'self'` works.
  htmx evaluates code for `hx-on` and trigger filters unless that is switched off.
- **Serving a SPA from ASP.NET Core**: `MapStaticAssets` (.NET 9 and later) fingerprints and
  precompresses files from the build; `MapFallbackToFile("index.html")` serves client-side
  routes ([static files](https://learn.microsoft.com/en-us/aspnet/core/fundamentals/static-files)).

## Related decisions

- ADR-0021 (backend and sync) — consistent with and refines it. ADR-0021 lists the web frontend
  as a pre-registered browser client of the OpenIddict server, served possibly by the ASP.NET
  server, public behind OAuth. This record makes the client a **confidential client on the
  server side (BFF)** rather than a public client in the browser, and serves the frontend from
  the same server and origin. Every data endpoint still requires authentication, the allowlist
  and the sign-in flow stay as decided there.
- ADR-0002 (product scope) — refines it. ADR-0002 puts "polished web" in scope. This record
  meets the desktop-browser need for browsing data with the separate web frontend; the
  Flutter web build stays a compile target without polishing (see *Relation to TREK-47 and
  TREK-54*). The owner confirmed this when accepting the record (2026-12-22).
- ADR-0020 (Trading 212 import CLI) and ADR-0022 (realised gains report, in review in PR #35)
  — consistent with. The frontend reads their data only after it reaches the server
  (TREK-112 for the Trading 212 import, a follow-up task for the gains calculation, see
  *Consequences*).
- ADR-0011 (entry record store) — consistent with; entry records appear in the frontend after
  they move to the server (TREK-92).
- ADR-0004 (pin Flutter version) — consistent with; the frontend pins its Node.js version and
  package manager in the same spirit.
- ADR-0003 (role-based sessions), ADR-0008 (model per session) — consistent with; frontend
  screens are frontend-role tasks, usually on Sonnet.
- ADR-0001, ADR-0005 to ADR-0007, ADR-0009, ADR-0010, ADR-0012 to ADR-0019 — reviewed; unrelated
  (process, Spendee, entry details).

## Options considered

Criteria from TREK-113: the owner's skills, the auth flow with OpenIddict, typed API clients
from OpenAPI, tables and charts for financial data, build and CI effort, how it is served,
security on a public server, and the owner's answers above (interactive charts, phone use,
editing later).

1. **Blazor Web App (C#)**, as WebAssembly, Interactive Server or Auto.
   - Pros: one language with the server; DTOs shared as a C# library, so no client generation;
     the cookie BFF is Microsoft's documented setup; CI is only `dotnet`; MudBlazor or Radzen
     give a complete component set.
   - Cons: interactive financial charts are weaker. The C# chart components draw basic
     charts. Zoomable time series come from Blazor-ApexCharts, a wrapper around a JavaScript
     library, so the hardest part of the app goes through JavaScript interop anyway.
     Interactive Server keeps a SignalR circuit per open tab. Through Funnel and on a phone
     that sleeps, this means reconnect banners and lost state. WebAssembly has a first-load cost
     of several megabytes and needs `wasm-unsafe-eval` in the CSP. Auto mode runs components in
     two places, which complicates auth and dependency injection. The React ecosystem for
     tables and charts is much larger, and the owner is comfortable with React.
2. **React with TypeScript (Vite)** as a single-page app.
   - Pros: the owner knows it; the largest ecosystem for data-heavy UIs (TanStack Table,
     TanStack Query, Apache ECharts, Lightweight Charts); a strict CSP is easy (`script-src
     'self'`); a static build that the ASP.NET server serves from the same origin; editing
     later needs no rewrite; Claude sessions write React and TypeScript well.
   - Cons: a second toolchain in the repository (Node.js, a package manager, lint, tests) and
     a CI job; a generated TypeScript client from the OpenAPI document; npm supply-chain
     risk, kept small by few dependencies, a lockfile and Dependabot.
3. **Vue (Nuxt) or Svelte (SvelteKit) with TypeScript.**
   - Pros: smaller bundles, pleasant templates; the same serving and BFF model as React.
   - Cons: the owner knows React, not these; smaller chart and grid ecosystems (they wrap the
     same JavaScript chart libraries); SvelteKit 3 and Nuxt 4 are recent majors. No advantage
     that outweighs the owner's React experience.
4. **Razor Pages with htmx** (server-rendered).
   - Pros: all C#; no SPA build; cookie auth is native; tables with filters are simple; a very
     small attack surface.
   - Cons: interactive charts still need a JavaScript library, set up again after each htmx
     swap; rich interactions (zoom linked to a table, drill-down, later editing with
     validation) become a mix of server fragments and hand-written JavaScript; htmx needs
     `allowEval` off for a strict CSP; htmx 4 changes defaults, so an upgrade is coming.
     Good for tables first, weak for "charts are a main reason".

### How the frontend authenticates

1. **Browser-only public client** (authorization code with PKCE in the browser, tokens in
   memory or storage). Simple, works with a separately hosted SPA. Cons: access and refresh
   tokens live in the browser of a fully public app that shows financial data; any script
   injection can read or use them; RFC 10017 ranks this pattern last for such apps.
2. **Token-mediating backend** (the server gets the tokens, the browser receives the access
   token). Better than 1, still tokens in the browser.
3. **Cookie BFF on the same server (chosen).** The ASP.NET server is a **confidential client** of
   its own OpenIddict server. It runs the authorization code flow with PKCE, keeps the access
   and refresh tokens on the server, and gives the browser only an `HttpOnly` session cookie.
   The browser calls the API on the same origin with that cookie. Tokens never reach the
   browser, which is what RFC 10017 recommends for this kind of app.

### Where the frontend is served

1. **Separately** (another host, a static hosting service). Needs CORS and either tokens in the
   browser or cross-site cookies; a second public name. Rejected.
2. **By the ASP.NET server, same origin (chosen).** The Vite build output is part of the server's
   published static assets. One public name, one TLS certificate, no CORS, the cookie stays
   first-party and `SameSite=Strict`.

## Decision

Build the web frontend as a **React and TypeScript single-page app (Vite)** in a new
`web/` folder of this repository. The **ASP.NET server serves it from the same origin** and acts
as its **backend for frontend with a cookie session**; the browser never holds OAuth tokens.

### Stack

| Concern | Choice |
|---|---|
| Language and build | TypeScript (strict), React 19, Vite 8 |
| Toolchain | Node.js LTS pinned in `web/.nvmrc`, pnpm pinned through the `packageManager` field, lockfile committed |
| Routing | TanStack Router (type-safe routes and search parameters, so filters live in the URL) |
| Server data | TanStack Query (caching, loading and error states; mutations when editing comes) |
| API client | `openapi-typescript` types plus `openapi-fetch`, generated from the server's build-time OpenAPI document |
| Components | Mantine (MIT; complete component set, responsive layout, dark mode, no Tailwind build step) |
| Tables | TanStack Table (headless) rendered with Mantine, with server-side paging and filters for large lists |
| Charts | Apache ECharts (zoom, tooltips, several series, bar, line, pie and treemap); TradingView Lightweight Charts may be added for price charts later, with its required attribution |
| Tests | Vitest with Testing Library; Playwright smoke tests later, when there are flows worth it |
| Lint and format | ESLint (typescript-eslint) and Prettier; `tsc --noEmit` |

Few dependencies on purpose: each new runtime package needs a reason in its PR.

### Authentication (BFF)

- The web frontend is a **pre-registered confidential client** of the OpenIddict server (TREK-26),
  with a client secret held in the server secret store (TREK-109). Its redirect URI is on the
  server's own public name.
- The server uses the standard ASP.NET Core OpenID Connect handler against its own OpenIddict
  endpoints: authorization code with PKCE, `SaveTokens`, refresh of the access token on the
  server before it expires. The Google sign-in and the allowlist are the same as for every
  other client; there is no separate login path for the web.
- The browser receives one session cookie: `__Host-` prefixed, `Secure`, `HttpOnly`,
  `SameSite=Strict`, `Path=/`, no `Domain`, a limited lifetime (sliding, with an absolute
  maximum set in TREK-106). Tokens are stored in the server-side session, not in the cookie
  itself, so the cookie stays small and a session can be ended on the server.
- **API access**: the API endpoints accept either a bearer token of the app API audience (the
  Flutter app, the CLIs) or the web session cookie, through a policy scheme that picks the
  handler from the `Authorization` header. Cookie-authenticated requests must also carry a
  custom header (for example `X-Spundee-Csrf: 1`), which a cross-site form cannot send.
  `GET` endpoints have no side effects. This keeps writes safe when editing arrives.
- `/bff/login`, `/bff/logout` (revokes the refresh token and ends the session) and
  `/bff/user` (who is signed in, no tokens) are the only frontend-specific endpoints.
- The cookie session never grants access to `/mcp`, which keeps its own audience (ADR-0021).

### Serving and security headers

- `pnpm build` writes to `web/dist`. The server's publish step builds the frontend and includes
  the output as static assets (`MapStaticAssets`), with `MapFallbackToFile("index.html")` for
  client-side routes, under no path prefix. The static shell holds no data and needs no sign-in;
  every data request goes to the API under `/api`.
- In development, the Vite dev server proxies `/api`, `/bff` and the OAuth endpoints to Kestrel,
  so the browser sees one origin as in production.
- Headers on the frontend: `Content-Security-Policy` with `default-src 'self'`,
  `script-src 'self'`, `connect-src 'self'`, `img-src 'self' data: blob:`,
  `frame-ancestors 'none'`, `base-uri 'none'`, `form-action 'self'`. Whether `style-src` needs
  `'unsafe-inline'` for Mantine or ECharts is checked in TREK-106 and documented there; scripts
  never need it. Also `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`,
  `Strict-Transport-Security` and a `Permissions-Policy` that disables unused features.
- Hashed asset files are cached long; `index.html` is not cached.

### Repository and CI

- `web/` holds the Vite project. The generated API types are committed
  (`web/src/api/schema.d.ts`) and regenerated by a script from the OpenAPI document that the
  server build writes. CI checks that the committed file matches the current document.
- A new CI job: install with the frozen lockfile, `tsc --noEmit`, ESLint, Prettier check,
  Vitest, `pnpm build`. Dependabot covers `web/` (npm) next to NuGet and pub.
- The definition of done in `CLAUDE.md` gains the `web/` checks for changes under `web/`.

### Layout and navigation

- Desktop: a left navigation bar with sections, a top bar with the signed-in user and sign-out,
  content with filters at the top. Phone: the navigation collapses into a drawer, wide tables
  turn into card lists, charts resize. Usable for a quick look, not optimised for heavy use.
- Filters, sorting and the selected year live in the URL, so a view can be bookmarked and
  reloaded.

Navigation sketch (first screens marked *first*; the rest arrive as the data reaches the
server):

```
Spundee web
├── Investments
│   ├── Trades            (first)  filters: year, account, ISIN or ticker, side; totals row
│   ├── Realised gains    (first)  tax year selector; per sale the matched lots (expandable);
│   │                              yearly totals, the 3-year test and the proceeds limit flags;
│   │                              CSV download; a gains-per-year bar chart
│   ├── Dividends and cash         dividends, interest, deposits, withdrawals, fees
│   ├── Holdings and returns       (TREK-54) holdings, value over time, returns per period
│   └── Benchmark                  (TREK-55) portfolio against the mirrored index
├── Records                        entry records (after TREK-92): filters by date, payment
│                                  source, wallet; receipt preview
├── Bank                           bank transactions (after TREK-61)
├── Market data                    prices and ČNB rates (after TREK-62)
└── Spending                       category charts by period (after sync, TREK-27)
```

The first release (TREK-106) has the shell, sign-in and sign-out, and the **Trades** screen,
plus **Realised gains** when the gains data is on the server.

### Relation to TREK-47 and TREK-54

- **TREK-47 (polished Flutter web mode)**: browsing and analysing data in a desktop browser
  moves to this frontend. The Flutter web build stays a compile target (it keeps building in
  CI and can be run), but is **not polished or deployed** for now. TREK-47 drops to the
  backlog's "someday" priority with a note to revisit if the partner or the owner need
  transaction entry in a desktop browser that the web frontend does not cover.
- **TREK-54 (portfolio overview)**: its holdings, returns and dashboard charts are built in the
  web frontend, with the calculations on the server and exposed through the API; the Flutter
  app may show a small summary later. TREK-54 becomes a web frontend task that depends on
  TREK-106, the server-side investments data (TREK-112, TREK-62) and the domain design
  (TREK-52).

## Consequences

- The owner reviews TypeScript in a stack they know, and the charts the app is for come from a
  strong library rather than a wrapper.
- The repository gains a third toolchain (Node.js and pnpm) next to Flutter and .NET, with its
  own CI job and dependency updates. Supply-chain risk is kept small by few dependencies, a
  frozen lockfile, and Dependabot.
- Two typed clients are generated from the same OpenAPI document: Dart (TREK-111) and
  TypeScript. The OpenAPI document becomes the contract; endpoints must describe their types
  well (no untyped `object` results).
- The OpenIddict setup in TREK-26 changes in one point: the web frontend is a confidential
  client used by the server's own BFF, not a public client in the browser. The API accepts the
  web session cookie alongside bearer tokens, with a CSRF header rule. This is part of the
  security review of TREK-26 / TREK-106.
- The frontend can only show data that is on the server. Trades need TREK-112. The realised
  gains report is built in Dart in `packages/spundee_invest` (TREK-104); the server needs its
  own gains calculation or an upload of the CLI results (TREK-114).
- The Flutter web build is no longer the place for desktop browsing. If both the partner and
  the owner later want transaction entry on desktop, the web frontend gains editing (planned)
  rather than the Flutter web build being polished; revisit TREK-47 then.
- Revisit when: the frontend needs offline use (then a PWA or the Flutter app is the better
  home); the server moves to hosting (no change expected, same origin); a strict CSP proves
  impossible with the chosen component or chart library (replace the library, not the stack).

### Follow-up work

1. **TREK-106** rescoped to the implementation: `web/` skeleton with the stack above, CI job,
   BFF endpoints and the cookie/bearer policy on the server, security headers, the shell with
   navigation, and the Trades screen; Realised gains when its data is on the server.
2. **TREK-26**: register the web frontend as a confidential client for the BFF (not a public
   browser client).
3. **TREK-114**: realised gains on the server (port the lot engine of TREK-104 to C#, or
   accept results from the CLI), so the frontend can show them.
4. **TREK-47** deprioritised; **TREK-54** moved to the web frontend, as above.
