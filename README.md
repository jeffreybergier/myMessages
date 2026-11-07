# myMessages

An offline-first Messages client for retro Macs and iPhones. A modern Mac runs
Apple Messages and the Go server; native clients maintain private local SQLite
caches through an adapter that accesses Messages only via `imsg rpc`.

**This unreleased checkout adds opt-in durable sync and persistent outboxes to
the original read-only v0.1.0 baseline. Sending remains disabled by default.**
No real messages were sent, edited, deleted, or marked read during development.
Send-path tests use synthetic upstreams; real sending must be verified later
with the owner. See [durable sync and outbox details](docs/DURABLE_SYNC.md),
including migration precautions, safe startup, and remaining upstream limits.
The offline-management follow-up adds health/coverage reporting, local read
positions, stable browsing, outbox/draft recovery interfaces, and guarded media
caching. See [offline management and media](docs/OFFLINE_MANAGEMENT.md).
Live Messages validation of this follow-up remains deferred. The new
[SSE live updates and local notifications](docs/LIVE_UPDATES.md) use the durable
sync path, with ENIL-style best-effort legacy iPhone background execution.
iPhone runtime coverage remains deferred; see the current validation record.

## What works

- Native AppKit conversation sidebar, search, message bubbles, local drafts,
  settings, compact native toolbar controls, and older/newer downloaded-history pages.
- Equivalent phone-oriented UIKit screens, cross-built but not device-tested.
- Opt-in server-owned SQLite projection, stable identity mapping, transactional
  change log, consistent paginated snapshots, long polling and resnapshot recovery.
- Persistent client/server outboxes, idempotent acceptance, conservative unknown
  outcomes, explicit warned retries, and a separate real-sending enable flag.
- Local SQLite browsing without the server; network failures preserve the cache.
- Authenticated SSE hints trigger immediate, coalesced sync, including while
  reading older pages. Reconnect/activation catches up using durable cursors.
  Fallback refresh is 120 seconds while streaming, 20 seconds otherwise.
  Captured message identities preserve older pages during arrivals/backfill.
- Private, generic local alerts for newly committed incoming messages, with
  snapshot/backfill/replay suppression, foreground cleanup, and profile-safe
  activation. Tiger has no native banner backend. iPhone background execution
  uses legacy keep-alives/assertions where available, not guaranteed OS push.
- Separate replica-contact and upstream-ingestion status, persisted freshness,
  explicit downloaded-history coverage, and device-only read positions.
- Native Outbox/Recovery/Storage screens with operation-specific retry, safe
  discard, copy-to-draft, quarantined-draft recovery, and confirmed profile removal.
- Normalized participants/reactions/attachment metadata, authorized media serving,
  JPEG previews, on-demand originals, pinning and configurable client budgets.
  **Live attachment byte acquisition remains unavailable in the imsg-only adapter;
  the byte pipeline is exercised with synthetic providers, not host-file access.**
- A portable C core for HTTP, JSON, transactions, paging, drafts, and safe HTML.
  The core is tested on Linux and contains no Apple/Darwin framework dependencies.
- Narrow Objective-C facades around C. AppKit/shared Objective-C use MRC;
  UIKit uses ARC. UI controllers do not call C/SQL/HTTP directly.
- Keychain credentials, isolated per-origin cache profiles, a bundled offline
  demo, and escaped transcripts without remote resources.

ENIL inspired the split-view layout and lifecycle conventions. Altivec supplies
build products, portable libraries, snapshot/paged-row infrastructure, Keychain
mechanics, compatibility UI components, and packaged artwork. The engine and ENIL
were not modified.

## Try the demo

Release packages from this checkout:

```text
build/macOS/release/myMessages/myMessages.zip
build/iOS/release/myMessages/myMessages.ipa
```

Open the Mac app and choose **Offline Demo**. Everything shown there is synthetic,
including names, messages, unread dots, Unicode examples, and attachment placeholders.
The demo uses a separate cache and never contacts Messages.

The final Mac test apps are also staged at
`~/Desktop/myMessages-toolbar-final/myMessages.app` on `x4-vm` and `x9-vm`.
Tests stop their apps afterward; these are not installed services.

## Connect to the host Mac

Build and run the server **from the working SSH/tmux shell context**:

```sh
make server-test check-server build
make check-access
./build/mymessages-server --init-token .local/token   # once; refuses overwrite
./build/mymessages-server --token-file .local/token
```

The server listens only on `127.0.0.1:8098`. For a VM, keep a second host-shell
session running a reverse SSH tunnel:

```sh
ssh -NT -o ExitOnForwardFailure=yes \
  -R 127.0.0.1:8098:127.0.0.1:8098 x4-vm
```

On that VM, open **Settings**, use `http://127.0.0.1:8098`, and enter the token
from `.local/token` through a private channel. Use `x9-vm` for the other VM.
Do not put the token in command arguments, screenshots, commits, or shared logs.
Saved settings store the token in Keychain, not preferences.

The client rejects plaintext HTTP except literal loopback addresses, redirects,
URL credentials, and non-origin URLs. HTTPS certificate/hostname verification is
required. The current server does not serve TLS or bind directly to LAN/Tailscale;
SSH is the verified remote transport. Do not expose it publicly.

No new macOS permissions were granted. Independent launchd hosting and sending
permissions remain deferred. See [server details](docs/SERVER.md).

## Build and test

Compose uses AltivecIntelligence plus the existing external SDK volumes
`enil_altivec-sdk-legacy` and `enil_altivec-sdk-modern`. Adjust those mappings for
another workspace. SDKs are not in this repository. The app was generated from
Altivec's `cocoa-shared` template, then adapted to its own product structure.

```sh
# Portable C integration tests, Go race tests, structure/artwork checks
# These do not access the real imsg or any real conversations.
docker compose run --rm altivec 'make test-host check-project'
make check-server

# All Mac and iPhone slices, debug and release
docker compose run --rm altivec 'make debug release'

# Clang analysis; the second command covers the other modern architecture
docker compose run --rm altivec 'make macOS-analyze iOS-analyze'
docker compose run --rm altivec \
  'make macOS-analyze iOS-analyze ANALYZE_ARCH=arm64'

docker compose run --rm altivec \
  'make macOS-validate-package iOS-validate-package CONFIG=debug'
docker compose run --rm altivec \
  'make macOS-validate-package iOS-validate-package CONFIG=release'
docker compose run --rm altivec 'python3 -B tools/check-artifacts.py'
docker compose run --rm altivec 'SANITIZE=1 python3 -B tests/run_core.py'
```

Native synthetic tests use an explicit host and **fresh**, owned staging path:

```sh
docker compose run --rm altivec \
  'make -C source/macOS myMessages-check myMessages-replica-check myMessages-replica-net-check CONFIG=release'
python3 -B tools/test_native.py --host x4-vm \
  --stage Desktop/myMessages-your-test-run --configuration release
# Repeat with x9-vm. Add --settings for a settings-window screenshot.
# Synthetic C/Go networking and outbox; never invokes real imsg:
python3 -B tools/test_replica_native.py --host x4-vm \
  --stage Desktop/myMessages-your-network-test
```

Screenshots, logs, fixture caches, and native reports stay under ignored `build/`
and the owned VM staging directory. The runner retains its SSH connection while
Tiger's UI runs, and terminates only its own staged executable.

Opt-in live validation reads through the real server and deletes its temporary
remote cache and token. `--gui` also checks native model/UI startup online and
again after the server/tunnel stop; it does **not** take screenshots:

```sh
make build
python3 -B tools/test_live_read.py --host x4-vm \
  --stage Desktop/myMessages-your-test-run --gui
```

## Validation

Current follow-up checks and deferred coverage are in
[VALIDATION.md](docs/VALIDATION.md). The table below describes the earlier
baseline, **not blanket validation of the new management/media interfaces**.
Current SSE/facade tests and iPhone background limitations are documented in
[the live-update contract](docs/LIVE_UPDATES.md) and the latest validation section.

| Target | Earlier baseline result |
| --- | --- |
| Tiger 10.4.11 / PowerPC (`x4-vm`) | Native app, drafts/filtering, close/reopen, synthetic screenshots inspected; real read-only sync and offline GUI restart passed |
| Mavericks 10.9.5 / x86_64 (`x9-vm`) | Same native checks passed |
| Mac ppc / i386 / x86_64 / arm64 | Clean debug/release cross-builds and package checks; zero compiler warnings |
| iPhone armv7 / arm64 | Debug/release cross-builds, analysis and package checks; **no device available, no native validation** |
| Clang analysis | Mac x86_64/arm64 and iPhone armv7/arm64: zero diagnostics |
| Portable core | Unit/integration tests, 10,000-chat bounded-page test, ASan/UBSan passed |
| Go server | Race tests, formatting, vet, read-only access/smoke checks passed |

See [validation details and local screenshot paths](docs/VALIDATION.md).
ENIL/before/after toolbar comparisons are under
`build/tests/toolbar-comparison/{x4-vm,x9-vm}/toolbar-comparison.png`.
Compiler deployment floors are not claims of native compatibility on every OS.

## Remaining limitations (including legacy v0.1 mode)

- **No production attachment-byte provider, HEIC/video/audio conversion, typing,
  Apple read-receipt mutations, enrollment/revocation, or permanent service.**
  JPEG/PNG/GIF preview conversion and media transport have synthetic coverage;
  originals are bounded to 8 MB. Metadata-only upstream files are explicitly
  unavailable, not opened by the server. Real sending remains untested.
- The server has one token, not the planned independently revocable device tokens.
- In legacy source-only mode, sync downloads up to 100 recent conversations. For a selected conversation,
  it seeds 100 recent messages and backfills at most four 100-message source
  pages per pass. Other conversations download when selected. A large archive
  therefore needs repeated active sync; this is not a complete-history guarantee.
- Downloaded history is browsed in 100-message pages. Rendering and list page
  caches are bounded; oversized/malformed network data fails without discarding
  the existing cache. A transcript exceeding its HTML size budget is not rendered.
- The legacy upstream row-ID API is not the durable sync protocol. The new v2
  mode separates source and replica checkpoints and detects server-generation
  changes, but upstream replacement still requires explicit operator generation
  management. Historical mutation coverage is not guaranteed. Read the migration
  and recovery instructions before enabling v2 on an existing cache.
- Timestamps are presented in UTC. Search filters conversations, not message text.
- Cached text/drafts are private files, **not encrypted at rest**. Tokens use
  Keychain. Media has a configurable payload budget with protected pins; text,
  drafts and operations are not automatically pruned. A confirmed per-origin
  removal action exists; backup/encryption UI and scoped history-download policy
  remain future work. Back up private profiles before migration or removal.
- iOS is phone-only/portrait. Device UI, keyboard, Keychain, launch artwork,
  memory behavior, and networking need validation on actual hardware.

The repository is local Git only. Nothing has been published or pushed.
