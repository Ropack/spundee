# ADR-0004: Pin the Flutter version and upgrade it explicitly

- **Status**: Accepted
- **Date**: 2026-11-30
- **Trekker**: TREK-56

## Context

CI used `subosito/flutter-action@v2` with `channel: stable` and no version, so every run used
whatever Flutter stable was newest that day. Flutter 3.50 deprecated
`package:flutter/material.dart` in favour of the `material_ui` package. The next CI run after
that release failed `flutter analyze` with `deprecated_member_use`, which blocked every open PR,
including a docs-only one. The local SDK (3.47.7) was older than the CI one, so the failure did
not reproduce locally.

We need builds that only change when we change something, and the same Flutter version locally
and in CI.

## Related decisions

- ADR-0001 (record decisions as ADRs) — consistent; this record follows that process.
- ADR-0002 (product scope) and ADR-0003 (role-based sessions and review), open in PR #1 — not
  affected. Under ADR-0003, a Flutter upgrade is an ordinary infra task.

## Options considered

1. **Keep floating on `stable`** — no maintenance, but any Flutter release can break unrelated
   PRs at a random time, and local and CI versions drift. Rejected; this is what broke CI.
2. **Pin `flutter-version` in the workflow file** — simple, but the version lives only in CI.
   Nothing makes the local SDK match.
3. **Pin in `pubspec.yaml` (`environment.flutter`) and let CI read it with
   `flutter-version-file: pubspec.yaml`** — one source of truth. `flutter pub get` fails on any
   other Flutter version, so local mismatches show up at once instead of as CI-only failures.
   The cost is that every developer machine must run exactly the pinned version.
4. **FVM (`.fvmrc`)** — per-project SDK management. Adds a tool to install and learn; overkill
   for a single-developer project with one shared SDK at `C:\dev\flutter`.

## Decision

Option 3. `pubspec.yaml` declares an exact `environment.flutter` version (currently `3.50.1`).
CI installs that version through `flutter-version-file: pubspec.yaml`. The Flutter SDK is
upgraded only by an explicit Trekker task, following the procedure in `docs/WORKFLOW.md`
("Upgrading Flutter").

## Consequences

- New Flutter stable releases no longer break CI or unrelated PRs.
- Local and CI versions match; `flutter pub get` reports a mismatch.
- Upgrades are deliberate work: someone has to notice new releases and create a task. Check for
  a new stable when grooming the backlog (roughly monthly) and before starting a milestone.
- All worktrees share `C:\dev\flutter`, so upgrading the local SDK affects every session at
  once. An upgrade task should land quickly, and other sessions rebase onto it.
