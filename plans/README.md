# Implementation Plans

## Archive — plans 001–021 (all DONE, files removed 2026-12-02)

Every plan from the 2026-10-02 (001–010) and 2026-11-06 (011–021) batches was
executed, reviewed and released (v1.0.3 → v1.0.5). The plan files and their
verification records were deleted to keep this directory current; recover any of
them with `git show 5c47975:plans/<file>` (e.g. `git show 5c47975:plans/README.md`
for the full historical index and verification notes).

| Plan | Title | Status |
|------|-------|--------|
| 001 | Safe action type picker | DONE |
| 002 | Debounce manifest saves | DONE |
| 003 | ProcessRunner off the Host main thread | DONE |
| 004 | CI + shell-action integration tests | DONE |
| 005 | Host re-validates execute requests | DONE |
| 006 | Spike: authenticated Extension → Host IPC (ADR 0001) | DONE (spike only) |
| 007 | Log script output tail | DONE |
| 008 | Status-menu action count | DONE |
| 009 | Remove dead snapshot fallbacks | DONE |
| 010 | Shared configuration bootstrap | DONE |
| 011 | Preserve invalid configuration + app test target | DONE |
| 012 | Validate published website manifest | DONE |
| 013 | Strict DMG release | DONE |
| 014 | Refresh Settings logs | DONE |
| 015 | Centralize release links | DONE |
| 016 | Request validation off the main actor | DONE |
| 017 | Bound snapshot transport | DONE |
| 018 | Web toolchain + web CI | DONE |
| 019 | Design: Live Test inputs (implemented in 021) | DONE |
| 020 | Design: authenticated IPC integration gates | DONE (design only) |
| 021 | Product workflows (Live Test, templates, onboarding, feedback, packages) | DONE |

New plans continue numbering at **022**.

## Still open (not a plan — needs a maintainer decision)

- **Authenticated IPC.** `docs/adr/0001-authenticated-host-ipc.md` is still
  "Recommendation, needs maintainer sign-off". Production transport remains
  distributed notifications with plan 005's request validation. Plan 020's 42
  integration gates are NOT_RUN. Do not describe the transport as authenticated.

## Findings considered and rejected (do not re-audit)

- Split the large Settings views: mechanical, low payoff; revisit when a feature
  needs to change several of them.
- `ExecLogStore` cross-process append race (Host + Settings): rare, loses at most
  one log line.
- Notarization credentials: correctly use a `notarytool` keychain profile;
  `.release.env` is gitignored and never committed.
- Minor clipboard-success timing and locale-default observations: low leverage.
