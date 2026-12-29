# Spundee

Personal spending tracker built with Flutter. Inspired by Spendee, aiming to be better.
Targets: Android (primary), Web, Windows. Package id `cz.ropack.spundee`. License MIT.

## Communication

- Chat with the user in **caveman mode (full)** by default: invoke the `caveman` skill at session start.
  The user can switch with `/caveman lite|full|ultra|off` or "normal mode".
- Caveman applies to chat only. Code, comments, commit messages, PR descriptions, docs and
  Trekker task/comment text are written in normal, clear English.

## Read before working

- [docs/WORKFLOW.md](docs/WORKFLOW.md) — how work is split into single-task sessions, task tracking, git flow. **Mandatory.**
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — layers, state, data, sync, testing, conventions.
- [docs/PRODUCT.md](docs/PRODUCT.md) — vision, scope, feature backlog source.
- [docs/decisions/](docs/decisions/README.md) — decision records (ADRs). Every important decision
  gets a record; review related previous records before making a new decision. **Mandatory.**

## Task tracking: Trekker

All work is tracked in Trekker (`.trekker/trekker.db`, local, gitignored). Use the `trekker` CLI
(the Trekker plugin teaches the workflow; there is no MCP server). Do not use TodoWrite / built-in task lists for project work.

- `trekker quickstart` — reference. `trekker ready` — unblocked todo tasks. `trekker search "<kw>"` before creating anything.
- `trekker serve --open` — local web board (drag cards, edit tasks) on the same DB, http://127.0.0.1:3000.
- One Trekker task = one session = one branch = one PR.
- In a git worktree, `.trekker` is a directory junction to the main checkout's `.trekker`
  (created by the SessionStart hook). Never delete it with a recursive delete. Remove only the link:
  PowerShell `cmd /c rmdir "<worktree>\.trekker"`, Git Bash `cmd //c rmdir "<worktree>\.trekker"`.

## Commands

```bash
flutter pub get
dart format .
flutter analyze
flutter test
flutter run -d windows        # fastest dev loop
flutter run -d chrome
flutter run -d emulator-5554  # Android emulator (start via `flutter emulators --launch <id>`)
dart run build_runner build --delete-conflicting-outputs   # after changing codegen sources
cd packages/spundee_ledger; dart test                       # tests of the pure-Dart ledger package
cd packages/spundee_invest; dart test                       # tests of the Trading 212 import package
cd server; dotnet format --verify-no-changes; dotnet build; dotnet test   # server (.NET 10 SDK, see server/README.md)
cd frontend; corepack pnpm install; corepack pnpm check      # web frontend (Node 24, see frontend/README.md)
```

Definition of done for any change: `dart format --set-exit-if-changed .`, `flutter analyze` (no issues)
and `flutter test` all pass (plus `dart test` in each changed package under `packages/`, and
`dotnet format --verify-no-changes`, `dotnet build` and `dotnet test` in `server/` when it changed, and
`pnpm check` in `frontend/` when it or the server's OpenAPI document changed; run `pnpm api:generate` first in the second case).

## Environment notes (Windows dev machine)

- Flutter SDK: `C:\dev\flutter` (stable). .NET 10 SDK in `C:\Program Files\dotnet` (machine-wide). Bun + Trekker (`@obsfx/trekker` >= 1.12) in `~/.bun/bin`.
- `TEMP` is on a RAM disk (`R:`) which breaks winget; set `TEMP`/`TMP` to `C:\dev\_tmp` for installers.
- Shell tools: PowerShell 5.1 and Git Bash are both available.
