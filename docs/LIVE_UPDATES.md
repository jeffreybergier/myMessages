# Live updates and local notifications

This is app-owned SSE plus durable synchronization and local OS alerts, **not
APNs or PushKit**. It does not enable real sending. The existing `--store` /
`--source-generation` server configuration is required; source-only servers
continue to work through foreground periodic refresh. No service, permission,
public listener, or real Messages mutation is installed/performed by this work.

## Server contract

`GET /v2/events` requires the same bearer header as every other route. Browser
Origins, query parameters (including query-string tokens), request bodies and
non-GET methods are rejected. The response is HTTP/1.1-compatible
`text/event-stream`, `Cache-Control: no-store`, `X-Accel-Buffering: no`.

```text
event: updates
data: {}

```

- Send one hint immediately on connection, then after durable replica changes.
- Hints contain no message text, identifiers, credentials, or authoritative cursor.
  `Last-Event-ID` is not a replay mechanism here. `/v2/sync` is the only durable
  incremental protocol; missing/coalesced hints are harmless.
- Capture the committed head and next broadcast channel under the same lock,
  before writing. Changes during subscription/writing cannot be lost in a gap.
- Filter no-op ingestion commits; emit at most four hints/second per connection.
  There are no per-client message queues and no database transactions held open.
- Send heartbeat comments every 25 seconds. Limit streams to 32 per handler
  (shared-token deployment); excess connections receive 503 / Retry-After: 60.
- Give each write/flush five seconds. Clear the normal request write deadline
  while idle, without weakening deadlines on other routes. A slow/disconnected
  client cannot hold the ingestion mutex. Cancel on request/server shutdown.
- Rotate connections after 30 minutes. Reverse proxies must actually stream and
  must permit the heartbeat interval; disabling buffering in a header is a hint,
  not proof of an operator's proxy configuration.

Snapshot responses now include `server_time`: UTC time captured with the initial
snapshot and unchanged on later pages. A bounded auxiliary table preserves it
without changing old snapshot rows. Old retained tokens remain readable with an
empty time. `/v2/status` includes current server time for notification-baseline
initialization on existing caches. These are additive protocol-v2 fields.

## Client transport and scheduling

Portable `mm_events.c` owns SSE HTTP and bounded parsing. One independent worker
per active profile uses its own cancellation object and immutable credentials.
It never opens SQLite or shares a curl handle with sync/media/outbox requests.
TLS verification, bundled CA roots, origin validation, redirect rejection, and
literal-loopback-only HTTP are the same policies as ordinary requests.

- Recognize complete named `updates` events; tolerate fragmented packets,
  LF/CRLF/CR, comments and unknown fields. Bound each line to 1 KB and a frame to
  8 KB; reject NUL/oversized frames rather than accumulating an unbounded body.
  Payloads and any server `id`/`retry` values do not affect cursors or retry policy.
- Require HTTP 200 and the correct MIME type before accepting stream bytes.
- Reconnect after EOF, malformed data, network failure or 90 seconds without
  bytes. Backoff grows from 1 to 60 seconds plus up to approximately one second
  of jitter, and resets only after a connection survives a minute. Cancellation
  interrupts the backoff without a polling loop. Short successful responses
  cannot create a reconnect hot loop.
- 401/403 stop stream retries until activation/manual recovery or settings changes;
  404 reports a server without streaming. Periodic sync remains available.
- On every connection, synchronize even if the original hints were missed.
  Coalesce hints on the main thread, including hints arriving during sync.
- Normal sync no longer long-polls: it uses `wait=0`. Server long polling remains
  available for older clients. Each pass is still bounded to eight 100-record
  pages; a successful unfinished pass schedules another after 250 ms.
- Fallback refresh is 120 seconds with a connected stream, 20 seconds otherwise.
  Activation/resume synchronizes immediately and preserves older-page browsing.
- Sleep, suspension/expiration, profile replacement/removal, demo mode and
  invalidation cancel the stream. Stale callbacks are rejected by worker identity.
  Teardown does not join a network thread on the UI thread. Workers release their
  last facade reference on the main thread.

Settings switches save immediately and are device-wide: live updates, local
alerts, and (iPhone only) legacy background mode. Turning off live updates does
not disable ordinary foreground sync. Status text distinguishes connected,
reconnecting, unsupported and authentication-blocked streaming.

## Notification policy

`AILocalNotificationCenter` is initialized at launch and remains responsible for
OS permission mapping, foreground suppression and app-wide activation cleanup.
Applications retain routing/lifecycle ownership; no second notification backend
was introduced.

Notifications come from **newly committed incoming message records**, never from
raw SSE hints. The portable replica transaction records at most 999 candidate
keys, not message bodies. The notification baseline uses the server's clock:
retro device clocks can be minutes or days wrong. Candidates must be at or after
that baseline. Missing/malformed server timestamps conservatively suppress
alerts until a valid baseline is available.

Snapshots, historical backfill before the baseline, outgoing messages, edits,
reactions, media changes, outbox state changes and replayed batches do not create
alerts. Tombstones and local read positions suppress queued candidates. A
resnapshot/reset clears candidates and establishes its own server-time baseline.
Selection/filter changes do not discard genuine notifications; profile and
server-generation changes cannot deliver another profile's candidates.

After synchronization the main thread coalesces candidates for two seconds and
atomically consumes one summary. Text is deliberately generic:

- `A new message is available.`
- `New messages are available.`

No sender name, message preview, attachment path, token or server URL is exposed
on the lock screen. The small routing payload contains only the opaque local
profile hash and server generation. Activation opens the matching profile's
inbox; stale/foreign payloads never switch accounts or reuse conversation IDs.
Foreground/disabled alerts are consumed, not replayed on the next background
entry. Permission denial and unsupported platforms do not cause retry storms.

This is at-most-once attempted OS submission, **not guaranteed notification
presentation**. A crash between consuming candidates and OS submission may lose
an alert, but never loses the downloaded message. The shared backend's badge
transition supports its delivered-alert cleanup; this implementation does not
claim a continuously accurate total-unread application badge.

## Legacy iPhone background execution

The implementation follows ENIL's actual mechanism, including its limitations:

- `UIBackgroundModes = voip` and runtime-gated legacy
  `setKeepAliveTimeout:handler:` (600 seconds, only below iOS 10).
- One background-task assertion, only while a configured profile wants live
  updates and legacy background mode is enabled.
- The ENIL-style `com.apple.multitasking.unlimitedassertions` entitlement request
  in the signed package. This is private/legacy/jailbreak-oriented, not an App
  Store entitlement and **not evidence that a particular OS grants it**.
- Expiration cancels network work and ends the assertion. It never creates a
  zero-budget renewal loop. Task generations reject late expiration callbacks.
  Only foreground entry or a genuine system keep-alive wake gets a new attempt.
- Disabling the preference, entering demo/removing a profile, or terminating
  clears keep-alive registration and ends owned assertions.

Like ENIL's portable transport, this SSE connection uses libcurl, not a
VoIP-classified CFStream socket. The plist/keep-alive declaration alone therefore
does not establish continuous socket-wake behavior. If the private entitlement
is ignored, only the normal finite background allowance is available. Modern iOS
can suspend/terminate the app; opening it reconnects and catches up. No API here
can guarantee delivery to a suspended/killed app or wake a sleeping Mac.

**No iPhone runtime validation is claimed.** Still verify signing/installation,
actual assertion duration, keep-alive callbacks, lock/unlock, Wi-Fi changes,
permission combinations, visual banners/sounds, badge/tray cleanup, and battery
behavior on the intended legacy phone.

Tiger supports the stream and sync but has no native banner backend. Mavericks
has a native backend, although OS/user settings still control display. Backend
submission and recording-backend tests are not visual banner proof.

## Reproduction and evidence

All fixtures are synthetic and cannot launch `imsg`:

```sh
make server-test check-server
docker compose run --rm altivec 'make test-host check-project'
docker compose run --rm altivec 'SANITIZE=1 python3 -B tests/run_core.py'
docker compose run --rm altivec \
  'make -C source/macOS myMessages-events-check myMessages-events-net-check CONFIG=release'
python3 -B tools/test_events_native.py --host x4-vm \
  --stage Desktop/myMessages-your-events-core-run
# Repeat on x9-vm, using a fresh stage.

docker compose run --rm altivec \
  'make macOS-release BUILD_ROOT=build/tests/events-ui GROUP_ui_SOURCES=../../tests/live_mac_test.m myMessages_PLIST=../../tests/EventsInfo.plist'
python3 -B tools/test_events_native.py --host x4-vm \
  --stage Desktop/myMessages-your-events-ui-run --ui
```

The native facade harness uses a separate test bundle identity, isolated profile,
recording notification backend and real C-to-Go SSE over a temporary SSH tunnel.
It checks reconnect/catch-up, privacy, notification activation validation,
foreground suppression, toggles, pause/resume, stale profile events and teardown.
Production settings/layout screenshots use the separate offline demo runner.

The offline UIKit policy executable can be built with:

```sh
docker compose run --rm altivec \
  'make -C source/iOS myMessages-background-check CONFIG=release'
```

It uses fake UIApplication/store objects, not real background assertions or
networking. It is cross-built for armv7/arm64 but awaits execution on an iPhone.
Real OS notification/VoIP behavior remains a separate device test even after that
harness passes. Logs and native staging paths are recorded in `VALIDATION.md`.
