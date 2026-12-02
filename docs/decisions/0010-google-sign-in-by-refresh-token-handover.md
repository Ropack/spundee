# ADR-0010: Google sign-in by handing over a web session's refresh token

- **Status**: Accepted (owner, 2026-12-02)
- **Date**: 2026-12-02
- **Trekker**: TREK-65

## Context

The ledger CLI (`packages/spundee_ledger`, ADR-0005, ADR-0006) signs in with email and password
(`accounts:signInWithPassword`), runs the Spendee backend login (`v3/auth/login`) and stores only
the Firebase refresh token. The owner's real Spendee account uses **Google sign-in**, so it has no
password. Google sign-in is one of the gates before the real account is connected (TREK-38).

Hard rules from the owner: Claude never sees, types or logs the password, the Google credentials
or the refresh token; the owner runs `login` in their own terminal; only the refresh token is
stored, in `%APPDATA%\spundee`.

How the Spendee web app signs in with Google (investigated 2026-12-02, see
[research](../research/spendee-api.md#google-sign-in)): it calls the Firebase JS SDK
`signInWithPopup` with a `GoogleAuthProvider`. The OAuth client is the Firebase-managed web client
of the `spendee-app` project (`320191066468-i8ubo2on46vekd6i8739j0ifch1g5sqh`), whose only
redirect URI is `https://spendee-app.firebaseapp.com/__/auth/handler`. The SDK stores the
signed-in user, including `stsTokenManager.refreshToken`, in the browser's IndexedDB
`firebaseLocalStorageDb`.

## Related decisions

- ADR-0005 (Spendee integration via Firestore): consistent; same Firebase tokens and Spendee login,
  only the first step differs.
- ADR-0006 (Claude chat as entry engine): consistent; the owner keeps running `login`, Claude
  never handles secrets, the test account comes first.
- ADR-0009 (ledger batch journal): unaffected; batches record the account, so `undo-batch` refuses
  batches of the other account after a login switch.

## Options considered

1. **Browser OAuth with a loopback redirect, then `accounts:signInWithIdp`.**
   `accounts:createAuthUri` with `providerId: google.com` and `continueUri:
   http://localhost:<port>/...` is accepted by Firebase (`localhost` is an authorized domain), but
   Google refuses the resulting authorization URL with **`Error 400: redirect_uri_mismatch`**
   (tested with `http://localhost:8765/callback` and `http://localhost`). Spendee's OAuth client
   cannot be changed by us. Not possible.
2. **Own Google OAuth client (installed app) and `signInWithIdp` with its ID token.** Firebase
   accepts Google ID tokens only from client ids allowed in the project's Google provider config,
   which Spendee controls. Not possible without Spendee.
3. **Go through the Firebase auth handler page (`/__/auth/handler`) with a local redirect.**
   The handler hands the result back to the app through an iframe and `postMessage` on the
   `firebaseapp.com` origin, which a CLI cannot host. Fragile, depends on SDK internals.
4. **Refresh token handover.** The owner signs in to `app.spendee.com` with Google in a private
   browser window, copies the Firebase refresh token of that session with a DevTools console
   snippet and pastes it at a no-echo prompt of `ledger login --google`. The CLI checks it with a
   token refresh, runs the Spendee login if the `user_uuid` claim is missing and stores the
   rotated refresh token. Manual, but uses only documented Firebase behaviour and the same token
   store and refresh flow as today.

## Decision

Option 4: `ledger login --google` asks for the refresh token of a Google-signed-in Spendee web
session at an interactive prompt without echo. There is no environment-variable or file input for
the token. The owner does it in a private window and closes the window without signing out, so the
CLI's session is separate from their everyday browser session (signing out of the web app does not
revoke refresh tokens anyway). Only the refresh token is stored, in the same file as before.

There is one stored login. A login of another account replaces it: `login` reports
`replacedPreviousLogin`, and `whoami` shows `email`, `signInProvider` (`password` or
`google.com`) and the token store path.

## Consequences

- The owner can sign in to the Google test account now and to the real account later (TREK-38),
  without any password or Google credentials passing through the CLI or Claude.
- The handover is a manual DevTools step and depends on the Firebase JS SDK keeping its IndexedDB
  layout (`firebaseLocalStorageDb`, `stsTokenManager.refreshToken`). If Spendee changes it, the
  README describes the manual path through the Application tab; revisit then.
- The token passes through the clipboard; the instructions tell the owner to overwrite the
  clipboard afterwards.
- The refresh token has no fixed lifetime. It stops working only when Firebase revokes it
  (the Spendee user is deleted or disabled, or Spendee revokes its tokens). Changing the Google
  password does not revoke it, so a leaked token stays valid; it is kept only in
  `%APPDATA%\spundee`, and Spendee support would have to revoke it.
- Switching between the email test account and the Google test account needs a new `login` each
  time. Supporting several stored accounts is not needed now; revisit if it becomes routine.
