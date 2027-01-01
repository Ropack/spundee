# Spundee web frontend

React and TypeScript app to browse the data on the Spundee server
([ADR-0023](../docs/decisions/0023-web-frontend-stack.md),
[ADR-0028](../docs/decisions/0028-web-frontend-implementation.md)). The ASP.NET server serves it
and handles the sign-in. The browser never gets an OAuth token, only a session cookie.

It is not in `web/`, because that folder belongs to the Flutter app.

## Setup

Node.js 24 with corepack, which runs the pnpm version named in `package.json`:

```bash
corepack enable        # once, may need an elevated console; or write "corepack pnpm" instead of "pnpm"
pnpm install
```

## Commands

```bash
pnpm dev               # Vite on http://localhost:5173, forwards API and sign-in to the server
pnpm check             # everything CI checks: types, lint, format, tests, build
pnpm format            # fix the formatting
pnpm build             # into server/src/Spundee.Server/wwwroot, served by the server
pnpm api:generate      # src/api/schema.d.ts, after the server's OpenAPI document changed
```

## Run it with a made-up sign-in

`server/tests/Spundee.Server.DevHost` is the real server with a fake Google page and a
temporary database that holds made-up trades. It needs no account and touches nobody's data.

```bash
cd server
SPUNDEE_ORIGIN=http://localhost:5173 dotnet run --project tests/Spundee.Server.DevHost
cd ../frontend && pnpm dev          # in a second console; open http://localhost:5173
```

Without `SPUNDEE_ORIGIN` it serves the last `pnpm build` on <http://localhost:5081>. Run `pnpm build`
first and then build or start the server: a server built before it does not know the new files and
shows a blank page.

The host answers to `localhost` only and must never be published. Stop it with Ctrl+C, so it
deletes its data folder.
To use another server, start Vite with `SPUNDEE_SERVER=http://localhost:5080`; that server's
`Spundee:Auth:Issuer` must then be `http://localhost:5173`.

## Layout

```
src/api/        client for the app API and generated types (schema.d.ts, do not edit)
src/auth/       who is signed in, sign-in address, sign-out
src/shell/      frame of every page: header, navigation, sign-in
src/pages/      one file or folder per screen
src/router.tsx  routes
src/test/       fake server for the tests
```

## Rules

- Call the server through `src/api/client.ts` only. It adds the `X-Spundee-Csrf` header, without
  which the server ignores the session cookie. Throw `ApiError` when a request fails, so an ended
  session leads back to the sign-in.
- `GET` endpoints must not change anything.
- No inline scripts and no other origins: the content security policy blocks both.
- A new runtime package needs a reason in its PR.
- pnpm runs no install scripts of packages (`pnpm-workspace.yaml`).
