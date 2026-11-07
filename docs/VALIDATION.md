# Validation

## SSE, local alerts and legacy background support — November 7, 2026

Implemented authenticated commit hints, portable bounded SSE/reconnection,
non-waiting/coalesced durable sync, private transactional notification candidates,
shared local-notification integration, settings, Mac sleep/activation handling,
and ENIL-style legacy iPhone keep-alives/background assertions. The exact
contract and limitations are in `LIVE_UPDATES.md`.

Passed:

- Host and Linux Go race tests; formatting and vet. New coverage includes
  authentication/Origin/query/body/method rejection, fanout, no-op suppression,
  rollback, stream capacity, cancellation, idle write-deadline override,
  heartbeat formatting and broken-writer cleanup.
- Portable parser tests for fragmented LF/CRLF/CR, comments, unknown events,
  incomplete frames, NUL and size limits. Notification tests cover replay,
  rollback, server-time baselines, outgoing/history/metadata suppression,
  tombstones, local read positions, persistence and generation reset.
- Actual C-to-Go HTTP/SSE integration using a server with **no imsg Caller**:
  initial sync, commit hints, disconnect/reconnect and missed-change catch-up,
  notifications, cancellation, 401/404, redirects and incorrect MIME types.
- Full portable suite and all C-to-Go integrations under ASan/UBSan.
- All four Mac and both iPhone architectures: debug/release cross-builds;
  package validation; four archive inspections. Both signed iPhone slices
  contain the requested legacy entitlement and `voip` background declaration.
  This proves packaging, not OS acceptance of the entitlement.
- Mac x86_64/arm64 and iPhone armv7/arm64 static analysis, including the UIKit
  background-policy harness. Final builds/analyzers contain no compiler
  warnings or analyzer diagnostics.
- **Native Tiger 10.4.11/PPC (`x4-vm`) and Mavericks 10.9.5/x86_64 (`x9-vm`):**
  portable SSE/parser/notification tests; actual C-to-Go events over temporary
  SSH tunnels; production MMStore notifications through a recording backend;
  reconnect/catch-up, privacy, foreground suppression, payload validation,
  live-update toggles, pause/resume, stale-profile callbacks and teardown.
- Both VMs: production offline-demo cache/offline restart, draft/filter tests,
  close/reopen and new Settings screenshots. Screenshots were inspected and
  clipped help text was shortened. Existing toolbar/busy/selection/server-reset
  isolation regressions also passed on both VMs.
- Native notification capability probe: Tiger reports Unsupported; Mavericks
  reports Unknown (the legacy API cannot inspect user notification settings).

Native testing caught the VMs' differing clocks: using device time suppressed
real-time fixture alerts on Tiger. Snapshot/status timestamps now establish
server-clock notification baselines. No system clocks were changed. An early
native test also used an invalid KVC name; the harness was corrected, rerun, and
its own Mavericks crash dialog was dismissed. Final native runs passed.

Evidence (ignored local files):

```text
build/tests/push-complete-go.log
build/tests/push-complete-tests.log
build/tests/push-complete-build.log
build/tests/push-layout-final.log
build/tests/push-phone-entitlements.plist
build/tests/push-toolbar-build.log
build/tests/native/{x4-vm,x9-vm}-myMessages-events-final-core-20261107/
build/tests/native/{x4-vm,x9-vm}-myMessages-events-final-ui-20261107/
build/tests/native/{x4-vm,x9-vm}-myMessages-events-settings-final-20261107/
```

Both VMs retain owned `~/Desktop/myMessages-events-final-core-20261107`,
`myMessages-events-final-ui-20261107`, `myMessages-events-settings-final-20261107`
and `myMessages-toolbar-test-events-20261107` stages and logs. Test apps/tunnels
were stopped; no permanent service was installed.

**Deferred / not claimed:** no iPhone was available. The armv7/arm64 background
policy executable was cross-built/analyzed, not executed on a device. Actual
VoIP wakes, assertion duration, OS acceptance of the private entitlement,
lock/unlock, phone permission/display/sound/badge behavior, battery use and
production installation need device testing. Native Mac notification tests used
recorders/capability probes, not visual OS banner verification. Mac physical
sleep/wake and prolonged network/power behavior also remain separate checks.
No live Messages reads/sends/mutations, TCC changes, LaunchAgent installation,
HTTPS/Tailscale deployment, engine edits or pushes were performed. These results
do not retroactively validate all management/media interfaces from the prior
follow-up.

## Offline management/media follow-up — offline checks only

Implemented health/coverage reporting, permanent-outbox-rejection recovery,
local read positions, stable older pages during synchronization, generation-
guarded local writes, native management screens, profile removal, and bounded
media metadata/cache/preview/transport support. See `OFFLINE_MANAGEMENT.md`.

**No real imsg process was invoked in this follow-up. No real messages were
sent, read, edited, deleted, or marked read.** All send paths used fake callers;
media integration used generated images and an in-process fake source. Sending
remains disabled by default. Server setup and live/native validation were
explicitly deferred by the owner.

Passed:

- Host Go race tests, formatting and vet; Linux Go race tests.
- Portable C/SQLite tests, Python fault-fixture HTTP, and actual C-to-Go
  HTTP integration for outbox and media, including offline cache reopening.
- New regression tests: whitespace/UTF-8 validation, rejected-operation queue
  progression, conservative uncertainty after previous submissions, upstream
  health failure/restart, local read markers, stable paging with arrivals and
  backfill, draft recovery, safe discard, generation guards, pinned budgets,
  media normalization/path stripping, migration replay, authorization, JPEG
  conversion, and message-tombstone media revocation.
- ASan/UBSan including both Go HTTP integrations. A new early-return allocation
  leak in media management was found and fixed; the final sanitizer run passed.
- Mac ppc/i386/x86_64/arm64 and iPhone armv7/arm64 debug/release cross-builds.
- Mac and iPhone package validation in both configurations; four archive checks.
- Mac x86_64/arm64 and iPhone armv7/arm64 Clang analysis. Final build/analyzer logs
  contain no compiler warnings or analyzer diagnostics.
- Project metadata/artwork and portable-C/native-UI boundary checks.

Local ignored evidence:

```text
build/tests/offline-improvements-final-tests.log
build/tests/offline-improvements-final-build.log
```

**Not performed:** native Mac/iPhone runs, new UI screenshot/layout/keyboard or
accessibility checks, real Keychain deletion/profile-removal interaction, live
Messages metadata/watch/send tests, HTTPS/Tailscale/LaunchAgent deployment,
real attachment acquisition, and large-archive/long-duration performance tests.
The production byte-provider integration remains absent, not merely unverified;
no direct host-file fallback was introduced. HEIC/video/audio conversion and
originals above 8 MB remain unsupported. Existing native results below apply to
the earlier baseline, not these new interfaces.

## Durable sync/outbox development — November 6, 2026

All new send-path coverage used synthetic data and fake RPC callers. **No real
imsg sends, read-state changes, edits, or deletions were performed.** The actual
Messages ingestion/watch behavior and real send acknowledgments were not tested
in this change; they remain separate, opt-in integration work.

Passed:

- Go race tests, gofmt and vet, including consistent snapshots during changes,
  retention/expiry, failed-log rollback, source-ID mapping/conflicts, observed
  unsend tombstones, long polling, watch cancellation, operation idempotence,
  explicit refusal, uncertain outcomes, and accepted/interrupted-send restart.
- Portable C unit and HTTP integration tests; ASan/UBSan with no findings.
  The C client also ran against the actual Go HTTP/SQLite server with a fake-only
  upstream, covering lost acceptance replies, restart/resubmit, status changes,
  and explicit new-UUID retry.
- Mac ppc/i386/x86_64/arm64 and iPhone armv7/arm64 debug/release cross-builds.
- Both modern analysis architectures, Mac/iOS package validation and artifact
  inspection. No compiler warnings or analyzer diagnostics were reported.
- Native Tiger 10.4.11/PowerPC (`x4-vm`) and Mavericks 10.9.5/x86_64 (`x9-vm`):
  replica/outbox SQLite harness; native C-to-Go HTTP integration through an owned
  SSH tunnel; offline cache restart; synthetic UI drafts/filtering/close/reopen.
  Synthetic screenshots were inspected on both VMs. The separate toolbar
  harness also passed on both VMs, including stale-selection and cross-profile
  reset isolation: a delayed result cannot preserve a reused conversation ID.

No iPhone was online: **no native iPhone validation**. Cross-build/analysis
results are not device-runtime evidence. Real sending remains disabled by
default and requires a later joint session with the owner.

Evidence stays untracked under `build/tests/durable-validation.log` and
`build/tests/native/`. Reproduction commands are in `README.md` and the explicit
`tools/test_native.py` / `tools/test_replica_native.py` runners. Native staging is
restricted to fresh `~/Desktop/myMessages-...` directories; logs are retained.
No changes were made to AltivecIntelligence or remote system application folders.

## Original v0.1.0 validation — November 6, 2026

These are observations from this checkout, not universal compatibility claims.
The working host is macOS 15.7.3 / arm64 with `imsg` 0.17.0. The server was run
from the existing SSH/tmux context. No additional permissions were granted.

## Automated checks

- Portable C compiled as C99 with `-Wall -Wextra -Wpedantic -Werror` on Linux.
- Transaction rollback on invalid pages; idempotent message replay; atomic source
  checkpoints; recent-history seeding independent of archive cursors.
- Snapshot isolation, filter/index lookups, bounded row materialization over
  10,000 additional synthetic chats, and bounded older-message rendering.
- Draft persistence, cache reopening, HTML escaping, URL validation and cancellation.
- Real libcurl → synthetic loopback HTTP → JSON → SQLite integration, repeated
  sync, authentication failure and offline reopening.
- AddressSanitizer/UndefinedBehaviorSanitizer: passed, no findings.
- Go server race tests, formatting/vet, read-only access probe and HTTP smoke.
- Project metadata, portable-C/UI boundary, artwork, plist/resource checks.

Local log: `build/logs/host-final.log`. Sanitizer results are in
`build/logs/analyze-arm64-sanitize.log`.

## Cross-build and package inspection

Clean debug **and** release builds passed:

| Product | Architectures | Compiler deployment floors |
| --- | --- | --- |
| Mac app and native probe | ppc, i386, x86_64, arm64 | 10.4, 10.4, 10.9, 11.0 |
| iPhone app | armv7, arm64 | iOS 5.0, iOS 7.0 |

The final clean build log contains **zero GCC/Clang compiler warnings**, including
zero non-deprecation warnings. Project compilation uses `-Werror` in addition to
Altivec's normal warning flags. No engine changes or blanket warning suppression
were added to achieve this.

Both configurations' four app archives passed shared Make validation and
`tools/check-artifacts.py`: slices, minimum deployment load commands, system-only
dynamic dependencies, identifiers, executable symbols, resource declarations,
archive integrity and executable entitlements.

Local log: `build/logs/build-final.log`. Packages:

```text
build/macOS/{debug,release}/myMessages/myMessages.zip
build/iOS/{debug,release}/myMessages/myMessages.ipa
```

Matching debug information/intermediates remain under `build/`. The iPhone IPA
uses the generated development/ad-hoc packaging flow; this is not an App Store
or provisioning/deployment validation.

## Static analysis

Clang analyzed the app sources and native probe:

- Mac x86_64 and arm64.
- iPhone armv7 and arm64.
- 25 plist reports per pass; **zero diagnostics** in either pass.

Local logs: `build/logs/analyze-final.log` and
`build/logs/analyze-arm64-sanitize.log`. Reports under `build/analyze/` contain the
last (arm64) pass; logs retain both architecture selections. GCC legacy slices
were compiled, not run through a nonexistent GCC equivalent of Clang analysis.

## Native Mac checks

| Check | x4-vm | x9-vm |
| --- | --- | --- |
| OS / running architecture | Mac OS X 10.4.11 / PowerPC | OS X 10.9.5 / x86_64 |
| Release C cache/import/render probe | Passed | Passed |
| Cache survives separate offline process | Passed | Passed |
| Native app launch | Passed | Passed |
| Per-chat draft isolation through Objective-C facade | Passed | Passed |
| Conversation filtering and restoring the list | Passed | Passed |
| Window close/reopen | Passed | Passed |
| Main and Settings screenshots captured and inspected | Passed | Passed |
| Real server → C probe, over SSH | Passed | Passed |
| Real server → native GUI/model/worker/cache | Passed | Passed |
| GUI restart after server and tunnel stop | Passed | Passed |

The live test observed 62 conversations and 162 downloaded messages in the
sampled conversation on each VM, through both the C probe and actual GUI/model.
That is a bounded sample, not proof of a complete archive. Reports contain only
counts/booleans. Temporary live caches, HTML, configuration files and credentials
were deleted; no real-message screenshots were taken. Apps, server subprocesses
and SSH tunnels created by the tests were stopped.

### Screenshots inspected

All of these use the six-conversation synthetic fixture:

```text
build/tests/native/x4-vm-myMessages-v01-final/app.png
build/tests/native/x9-vm-myMessages-v01-final/app.png
build/tests/native/x4-vm-myMessages-v01-settings/app.png
build/tests/native/x9-vm-myMessages-v01-settings/app.png
```

Each directory also contains the full desktop capture, app log, native fixture
report, offline report, OS identity and UI lifecycle plist. Screenshots/logs are
local ignored artifacts, not checked into Git. Cropped `app.png` files avoid
including unrelated desktop windows. VM clocks are not the source of test dates;
the demo deliberately uses fixed synthetic timestamps.

The final owned staging directories are `~/Desktop/myMessages-v01-final` and
`~/Desktop/myMessages-v01-settings` on each VM. They retain the app and synthetic
fixtures/logs. Earlier development stages also remain for diagnosis. Nothing was
installed into a system Applications directory.

### Issues found and fixed natively

- Tiger lacks the string `boolValue` implementation used by an early environment
  check; replaced it with an explicit string comparison.
- Registered bundled fonts via the Mac plist, removing missing-icon-font logs.
- Installed the Tiger application menu through the compatibility helper, avoiding
  a duplicate application menu.
- Kept the test SSH session alive for Tiger GUI bootstrap-port lifetime; simply
  detaching with `nohup` caused CFMessagePort failures after the session ended.
- Corrected native test cleanup to use recorded PIDs and an exact-stage guard
  with wide `ps` output; Tiger truncates ordinary command listings. Stopped the
  leftover owned test processes, then repeated cleanup-verified native runs.
- Inspected regenerated icons and changed artwork to a reliably rendered blue
  fill rather than the incorrectly rendered gradient.

Final native app logs contain ordinary window initialization messages, not those
earlier compatibility/bootstrap/font errors.

## Explicitly not validated

- **No iPhone was available.** UIKit layout, keyboard behavior, device performance,
  Keychain access, lifecycle, launch/icon behavior and device networking remain
  untested despite successful cross-builds, analysis and package validation.
- No native i386 or arm64 Mac test. No claim that every OS above the compiler
  deployment floor works.
- No live HTTPS endpoint/certificate-chain test. The tested private transport is
  SSH between loopback endpoints; client TLS verification is enabled in code.
- GUI credential saving to Keychain was not exercised with real credentials.
  Automated GUI live tests use temporary private configuration files instead.
- No sending, Apple read receipts, mutation, automation-permission, TCC changes,
  launchd deployment, full replication/reconciliation, or public-network tests.
- No cache encryption-at-rest, indefinite long-run memory test, or native leak
  instrumentation claim. C sanitizer and Clang analysis results are narrower.

## Toolbar follow-up — ENIL comparison

Captured ENIL's production Mac controllers from commit `2eed265` on both VMs
using a separate preview entry point, bundle identifier and empty account. Sync
startup was disabled and every application curl transfer was compiled to refuse
network access. No real LINE account, session or credentials were loaded; ENIL
and the Altivec engine were not modified.

The myMessages toolbar now follows ENIL's compact native control treatment:

- Momentary segmented buttons, with 14-point glyphs on 20-point canvases rather
  than tightly cropped images expanded into the standard toolbar image slots.
- Icon-only display; outline Cancel and Demo icons; native borders and tinting.
- Window backing scale passed to the renderer, with a Tiger-safe 1x fallback.
- Tooltips and labeled menu/overflow actions, plus per-segment busy validation.

The comparison images contain native-size crops, not rescaled icons:

```text
build/tests/toolbar-comparison/x4-vm/toolbar-comparison.png
build/tests/toolbar-comparison/x9-vm/toolbar-comparison.png
```

Each directory also contains `enil.png`, `mymessages-before.png` and
`mymessages-after.png`. The final app screenshots were captured and inspected
again under `build/tests/native/{x4-vm,x9-vm}-myMessages-toolbar-final/`.
The updated app is staged at `~/Desktop/myMessages-toolbar-final/myMessages.app`
on both VMs. Cropped reference/before/after images were also copied and
checksum-verified in `adorable:~/Downloads/myMessages-toolbar-comparison/`.

Validation for this Mac-only change:

- Clean debug/release builds of ppc, i386, x86_64 and arm64; zero warnings.
- Both Mac packages validated; portable tests and project checks passed.
- Clang analysis of the app and toolbar harness: 28 reports per architecture,
  x86_64 and arm64, zero diagnostics.
- Native synthetic release-app smoke and screenshot inspection passed on both
  VMs. The isolated toolbar harness also exercised actual mouse tracking,
  Refresh/Cancel/Demo/Settings dispatch, disabled/busy states, menu actions,
  logical canvas sizing at scale 1 and 2, and actions after window reopening.
- No real Messages reads or mutations were needed for this follow-up. iPhone
  code was unchanged and not rebuilt; actual Retina display quality and native
  Objective-C leak instrumentation remain untested.

Build/run the separate toolbar harness (it replaces main.m only in its own build
root and never starts a network worker):

```sh
docker compose run --rm altivec \
  'make macOS-debug BUILD_ROOT=build/tests/toolbar-check \
    GROUP_ui_SOURCES="../../tests/toolbar_mac_test.m MMWindow.m MMSettings.m XPAppKit.m"'
python3 -B tools/test_toolbar.py --host x4-vm \
  --stage Desktop/myMessages-toolbar-test-your-run
# Repeat with x9-vm; each stage must be fresh.
```

Final logs: `build/logs/toolbar-final-build.log`,
`build/logs/toolbar-final-analysis.log`, and
`build/tests/native/{x4-vm,x9-vm}-myMessages-toolbar-test-20261106-h/app.log`.
