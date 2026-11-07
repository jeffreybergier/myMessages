# Development log

## SSE live updates and local alerts — November 7, 2026

- Added authenticated `/v2/events` commit hints, bounded fanout/coalescing,
  heartbeat/write deadlines, cancellation and stream limits. Durable sync
  remains the only source of replication truth; sending stays disabled.
- Added an independent portable SSE worker with bounded parsing, TLS/origin
  guards, jittered backoff, cancellation, foreground/fallback recovery and
  worker-identity checks. Sync is non-waiting and drains bounded passes.
- Added transactional, bounded incoming-message notification candidates;
  snapshots, history, replay, metadata/outgoing updates, tombstones and local
  read positions suppress inappropriate alerts. Generic local alerts contain
  no message previews and route only to the matching profile/generation.
- Integrated AILocalNotificationCenter, live/alert preferences, Mac lifecycle,
  and ENIL-style iPhone legacy keep-alives plus a single background assertion.
  Expiration ends cleanly without renewal loops; late callbacks are invalidated.
  The legacy private entitlement is packaged but OS acceptance is not claimed.
- Native testing exposed VM clock skew; notification baselines now use stable
  server snapshot timestamps rather than device time. Fixed a harness KVC error
  and shortened clipped Settings text, then reran the native checks.
- Passed Go race/vet/formatting, portable and C-to-Go SSE tests, sanitizers,
  six-slice debug/release builds, both analyzer configurations and package checks.
  Tiger PPC and Mavericks x86_64 passed SSE/core, production-facade notification
  recorder/lifecycle tests, offline demo/Settings screenshots and toolbar
  regressions. No final compiler warnings or analyzer diagnostics.
- No iPhone available: background-policy harness cross-builds only. Native OS
  banner display, actual phone residency/permissions/power, physical Mac
  sleep/wake and live Messages/deployment remain deferred. No real imsg access,
  sends/mutations, permanent services, permission/engine changes or pushes.

See `docs/LIVE_UPDATES.md` for the contract and `docs/VALIDATION.md` for evidence
and the exact native stages. Nothing was published.

## Offline management, health and guarded media follow-up

- Separated persisted replica contact from upstream ingestion health; exposed
  append-scan and downloaded-subset coverage without claiming full history.
- Fixed whitespace/permanent-submission rejection blocking the local outbox;
  preserved unknown outcomes after earlier submission attempts.
- Added local read positions, identity-frozen older pages, and generation checks
  for local writes while network synchronization continues independently.
- Added Mac/iPhone Outbox, Recovered Drafts, Coverage and Attachments interfaces,
  exact-operation retry/copy/discard, cache budgets/pins and confirmed per-origin
  credential/cache removal. Text/drafts/operations are not automatically pruned.
- Normalized participants/reactions/attachments and added replayable projection
  migration. Added authorized app-owned media serving, bounded JPEG conversion,
  client jobs/cache/export and preview rendering. Real imsg byte transport is
  explicitly unavailable; no Apple attachment path is opened. Synthetic-only
  provider integration exercises the complete implemented byte path.
- Updated design, README and contracts; documented cache/backup policy and
  remaining codec, acquisition, deployment and native-validation limits.
- All automated tests, sanitizers, six-slice debug/release builds, package checks
  and both analyzer configurations passed. Initial compiler findings and a
  sanitizer-detected management allocation leak were fixed before final checks.

No real imsg process, live reads/sends/mutations, native device/VM runs, service
installation, permission changes, engine edits or pushes were performed. The
owner explicitly deferred live/native validation and deployment. Evidence and
remaining checks are recorded in `docs/VALIDATION.md`.

## Durable replication and guarded outboxes — November 6, 2026

Implemented the requested sync/outbox foundations in the existing app structure.
Client protocol, SQLite projection, staging, queueing, idempotent submission and
explicit retry live in portable C; MMStore remains the designated Objective-C
boundary. The Go server owns its normalized SQLite projection, identity mapping,
transactional source/checkpoint/change log, snapshot retention, long polling,
read-only watch adapter and durable send state machine.

Real sending is independently disabled by default. All send tests used fake
callers, including native C-to-Go integration through temporary SSH tunnels.
No real imsg sends, reads marked, edits or deletions were performed. No engine,
SDK, TCC, LaunchAgent or system application directory changes were made.

Validation passed: Go race/vet/formatting; portable C and actual Go API integration;
ASan/UBSan; all six debug/release slices; both modern analysis configurations;
package/artifact checks with no warnings/diagnostics. Tiger PPC and Mavericks
x86_64 passed native SQLite/outbox, networking, offline and synthetic UI checks.
No iPhone was online; native iPhone coverage remains skipped.

Final native stages:
- `x4-vm:~/Desktop/myMessages-durable-verified-net-20261106`
- `x9-vm:~/Desktop/myMessages-durable-verified-net-20261106`
- `x4-vm:~/Desktop/myMessages-durable-complete-ui-20261106`
- `x9-vm:~/Desktop/myMessages-durable-complete-ui-20261106`
- Both VMs: `~/Desktop/myMessages-toolbar-test-durable-20261106`, including
  stale-selection and cross-profile server-reset isolation regression checks.

See `docs/DURABLE_SYNC.md` for migration precautions and explicit limits:
operator-managed upstream generations, uncertain historic mutation coverage,
quarantined draft recovery without a UI, and real send verification deferred to
a joint owner-authorized session. Nothing was pushed or published.

# First client implementation (historical)

## Scope and guardrails

- Use generated Altivec `cocoa-shared` starter; ENIL is architectural/UI inspiration.
- Portable C owns HTTP, JSON, SQLite, synchronization, and HTML rendering.
- Narrow Objective-C model facade; no C engine/JSON/SQL in UI controllers.
- MRC shared/macOS; ARC UIKit; no object dot syntax.
- Never send, edit, delete, or mark real Messages read during development.
- Read-only v0.1 is the first runnable milestone; explicitly document unsupported
  sending/media/full replication rather than quietly treating them as complete.
- Default offline cache; retain data on failures. Credentials in Keychain.
- Use fixture data for screenshots and all mutation-related tests.

## Plan

1. Scaffold Altivec products and portable tests.
2. Implement portable client store, bounded sync, safe rendering, fixtures.
3. Implement Objective-C facade and native Mac/iPhone interfaces.
4. Run host checks, all six architecture builds, Clang analysis, package checks.
5. Run native read-only/offline tests on Tiger PPC and Mavericks x86_64.
6. Capture and inspect synthetic-data UI screenshots; fix issues.
7. Document limitations/results and make local commits. Never push.

## Baseline

- Host server PoC already reads through `imsg rpc` only; works in SSH/tmux.
- Independent LaunchAgent permissions are deferred by the user.
- x4-vm: Mac OS X 10.4.11, PowerPC. x9-vm: 10.9.5, x86_64.
- No iPhone available; iOS validation must be described as cross-build only.
- Starter generated with `altivec-app new`, then moved outside BUILD_ROOT to
  `/tmp/myMessages-starter-20261106`; the engine rejects source inside build/.
- Existing ENIL SDK volumes contain all three SDKs; engine is not modified.

## Completed — November 6, 2026

- Native Mac and iPhone interfaces over a portable C/SQLite/libcurl/cJSON core.
- Replay-safe transactions; separate recent seeding and archive checkpoints;
  frozen chat snapshots, 100-message history pages, local drafts, safe HTML.
- Shared MRC facades with main-thread notifications, worker cancellation,
  generations, per-origin profiles and explicit Keychain settings.
- Synthetic fixture suite, 10,000-chat paging checks, loopback HTTP integration,
  ASan/UBSan, and Go race tests passed.
- Clean debug/release builds: all four Mac and both iPhone architectures.
  Final build log contains zero compiler warnings. Both configurations' archives
  passed slice, metadata, resource, entitlement and deployment-floor inspection.
- Clang analysis: x86_64/arm64 Mac and armv7/arm64 iPhone; zero diagnostics.
- Both VMs: release UI/filter/draft/close-reopen checks, synthetic screenshots,
  real read-only CLI and native UI sync, then offline restarts passed.
- Live tests downloaded 62 conversations and 162 messages in the sampled chat
  on each VM. Temporary live caches/tokens were deleted; only counts retained.
- Inspected both main-window and settings screenshots on Tiger and Mavericks.
  Fixed Tiger NSString compatibility, font registration, application-menu setup,
  icon rendering, and the SSH bootstrap-namespace lifetime in the test runner.
- No Messages mutations, TCC changes, public listener, permanent service, engine
  changes, or pushes. No iPhone/device or native i386/arm64 Mac validation.
- Current scope/limitations are in README.md; detailed evidence/paths are in
  docs/VALIDATION.md. Full-system DESIGN.md remains explicitly prospective.

## Toolbar refinement — November 6, 2026

- Captured ENIL's production toolbar on both VMs with an empty, network-disabled
  preview account. No ENIL or Altivec engine source changes.
- Replaced oversized image-only toolbar items with ENIL-style native momentary
  segmented controls, 14pt glyphs in 20pt canvases, outline variants and explicit
  per-segment validation. Kept tooltip/menu labels and safe action dispatch.
- Added isolated native button-tracking/validation/menu/window-reopen tests.
  These use a fake model and never contact imsg. Native Retina appearance and
  Objective-C leak instrumentation are not claimed by the sizing/lifecycle tests.
- Clean Mac builds/packages and x86_64/arm64 app/harness Clang analysis passed
  with zero warnings/diagnostics; both VM native runs and screenshot inspection
  passed. iOS and the portable core were unchanged.
- Before/ENIL/after images are in build/tests/toolbar-comparison and were copied
  to adorable's Downloads/myMessages-toolbar-comparison directory. Test processes
  created by this task were stopped; the pre-existing ENIL preview was untouched.
