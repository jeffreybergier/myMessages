# Durable synchronization and persistent outboxes

This development checkout implements the replication and outbox foundations from
`DESIGN.md`. The original v0.1 read-only API remains available. The durable server
is explicitly opted into; sending is independently disabled by default.
See [offline management and guarded media](OFFLINE_MANAGEMENT.md) for the newer
health, coverage, local read, stable paging, recovery, storage and media contracts.
Live/native follow-up validation remains deferred.

**No real messages were sent, edited, deleted, or marked read in this work.** All
send-path tests use fake RPC callers that cannot launch imsg. Live send validation
must be performed later with the owner, with explicit authorization.

## Run the durable server without sending

```sh
make build
./build/mymessages-server --token-file .local/token \
  --store .local/sync.sqlite --source-generation host-messages-1
```

Use the already verified SSH/tmux launch context and loopback SSH transport from
`SERVER.md`. This change does not implement HTTPS hosting, per-device enrollment,
or fix LaunchAgent permission attribution. Do not expose the listener publicly.

`--source-generation` is an operator-maintained label for this exact upstream
Messages database instance, not a path to Apple's database. A different label
against an existing store fails closed. `imsg` does not supply a durable database
instance identifier in the inspected RPC status contract; the application must
not pretend a row-ID checkpoint can detect every restore/replacement.

The server reads Messages exclusively through `imsg rpc`. Its SQLite database is
its **own** projection, identity map, source checkpoint, change log, snapshots,
and operations. Native clients never open or receive Apple's database.

## Server ingestion and identities

- One bounded global `messages.after` page (100 messages) per ingestion pass,
  independently of selected client conversations. Recent conversation metadata
  and up to four recent 100-message histories are also reconciled each pass.
- Ingestion is scheduled every five seconds, subject to RPC deadlines. The
  reconciliation rotation is independent of whether the source cursor advances.
- A separate read-only watch subprocess receives message/edit/unsend events.
  Disconnects, overflow, and malformed notifications restart the stream; global
  source catch-up continues independently. Watch events never advance the source
  checkpoint by themselves.
- Upstream GUIDs map to app-owned numeric IDs. Provisional chat identities are
  upgraded when `chats.get` supplies a GUID. Source row IDs remain inside the
  adapter/identity map, not the v2 replication keys.
- Source row-ID reuse with a conflicting known GUID fails closed. Projection
  writes, identity mappings, change-log entries, and source checkpoint changes
  commit in one transaction.
- Authoritative unsend events create persistent message tombstones. A stale
  history result cannot resurrect them. Absence from a limited query never
  means deletion. This is mirror behavior for **observed** unsends, not a claim
  that imsg exposes every deletion or historical mutation.

## Replication contract

All routes require the existing bearer-token authentication and reject browser
Origins. There is still one server token, not independently revocable device
credentials. Source-only `/v1` endpoints remain read-only.

| Route | Contract |
| --- | --- |
| `GET /v2/status` | Protocol version, generation, sending gate, redacted upstream health/coverage, server UTC time |
| `GET /v2/events` | Authenticated SSE update hints; no message payload or durable cursor |
| `GET /v2/snapshot[?token=…&offset=…]` | Consistent materialized snapshot, generation, bridging change cursor, next offset, `has_more` |
| `GET /v2/sync?generation=…&cursor=…&wait=0..10` | At most 100 ordered changes, next cursor, `has_more`; optional long poll |
| `POST /v2/operations` | Durably accept immutable `id`, `generation`, `chat` GUID and `text`; disabled unless sending is explicitly enabled |
| `GET /v2/operations/{id}` | Latest durable operation state |
| `GET /v2/media/{id}/{original\|preview}` | Authorized app-owned cached bytes; no host paths; 404 if unavailable |

Records have `kind` (`chat`, `message`, `operation`), `key`, `data`, and `deleted`.
Incremental records additionally carry a monotonic `seq`. Cursors are scoped to
one server generation. HTTP 410 requires a new snapshot; conflicting operation
content returns 409. Normal successful responses use HTTP 200.

Snapshot pages read a materialized view, not changing live queries. At most 16
snapshot tokens can be retained simultaneously. Active transfers renew a one-hour
idle expiry; completed transfers retain their bridge for one minute. Replayed
pages do not change content. The log keeps 100,000 changes plus the changes needed
by unexpired snapshots. Expired cursors cannot silently skip ahead.

A client stages snapshot pages separately from its visible replica. Only the
final page replaces the visible projection and advances the cursor. Incremental
batches update affected rows and their cursor in one transaction. Replayed batches
are harmless. Work is bounded to eight 100-record pages per client pass, then
continues in another scheduled pass. The live-update client uses non-waiting
sync requests and a separate SSE hint stream; server long polling remains for
older clients. UI networking stays on worker threads. Snapshot pages now also
carry a stable `server_time` for clock-independent notification filtering.
See `LIVE_UPDATES.md` for reconnect, fallback, notification and lifecycle rules.

Do not interpret a completed replica snapshot as proof that upstream history
import is complete. It is a consistent view of what the server has imported so
far. Additional imported history appears through the change log.

## Client ownership and reset behavior

Portable `mm_replica.c`, `mm_delta.c`, and `mm_outbox_retry.c` own protocol JSON,
SQLite transactions, bootstrap, incremental application, operation IDs, queueing,
submission, and retry semantics. They use no Darwin frameworks. `MMStore` is the
Objective-C facade; UI controllers do not access C, SQLite, or HTTP directly.

- Same-generation resnapshot preserves drafts and the local outbox.
- A changed server generation clears the active selection. Old drafts are moved
  to `orphan_drafts` with their old generation instead of attaching them to reused
  conversation IDs. Queued/accepted/sending operations become unknown and remain
  bound to their old generation; they are not sent to the replacement server.
- First migration from the source-only cache also quarantines legacy drafts,
  because normalized conversation IDs are not source row IDs.
- Quarantined drafts remain in the private SQLite file and are exposed in
  **Recovered Drafts**. Recovery appends to the selected conversation's draft
  without sending or deleting the original. Back up before migration; do not
  downgrade the old client against the migrated cache.
- Once a cache has used v2, the client refuses a silent fallback to v1 at the same
  origin. Separate origins retain their existing isolated profiles.

For upstream replacement/restoration: stop the server, retain the old private
server/client files, and start a **new** server store with a new source-generation
label. Clients resnapshot into the new server generation. Resolve old uncertain
operations manually; do not blindly copy/replay the old server queue.

## Sending safety and states

The Queue action first commits an operation and clears its draft atomically in
the local database. Operation IDs are cryptographically random UUIDv4 values
encoded as 32 lowercase hexadecimal characters. Text is bounded to 16 KB and
records to 64 KB of encoded JSON. Queued operations survive client restart and
remain queued while server sending is disabled.

The server's `--enable-sending` flag is the explicit gate for both acceptance and
real dispatch. Do not enable it for ordinary testing. Without the flag, even the
underlying request/reply RPC client refuses the `send` method. The read-only watch
process cannot send.

State progression:

```text
queued (client) -> accepted (server) -> sending -> sent -> delivered
                                           \-> failed
                                           \-> unknown
```

- Repeating a submission with the same UUID and content returns the existing
  operation. Reusing the UUID for different content is rejected.
- The server commits `sending` and an incremented attempt count **before** calling
  upstream. A restart converts interrupted `sending` operations to `unknown`.
- Transport errors, timeouts, malformed acknowledgments, and ambiguous errors
  become `unknown`, never automatic retries. Explicit upstream evidence of
  `not_started` or request validation rejection can produce `failed`.
- `sent` means upstream acceptance, not recipient delivery. A returned upstream
  GUID permits read-only `message.send_status` reconciliation. Missing GUIDs are
  never guessed by text, recipient, or timestamps.
- Dispatch targets an existing explicit `iMessage;…` chat GUID, requests iMessage,
  and disables SMS fallback. Arbitrary destinations/files/CLI commands are not
  exposed through the HTTP operation API.
- The management screens expose individual operations, warned operation-specific
  retries, copy-to-draft, and discard of never-submitted local operations only.
  Outbox counts/states remain visible in the native status area. Mac's View menu and
  iPhone's Retry button offer an explicit retry of the selected chat's latest
  failed/unknown operation, with a duplicate-delivery warning. This creates a new
  UUID, leaves the original operation intact, and preserves the current draft.
  It refuses a retry while another operation for that chat is pending.
- Cancel Sync cancels network work; it does **not** cancel an already accepted
  server operation. There is no message-cancellation endpoint.

## Validation and remaining integration uncertainty

Offline automated coverage includes consistent snapshots during concurrent
changes, repeated pages, interrupted bootstrap, transactional rollback, source-ID
isolation/conflicts, updates/tombstones, retention, cursor/generation reset,
idempotent submissions, lost acceptance responses, uncertain dispatch, server
restart recovery, explicit retry, and local draft/outbox persistence.

Portable tests exercise the C client against both a Python fault fixture and the
actual Go HTTP/SQLite implementation with a fake upstream. The native networking
runner uses that same fake-only Go fixture through a temporary SSH tunnel; it
cannot invoke real imsg. Test output and synthetic screenshots stay under ignored
`build/tests/` and explicitly owned Desktop staging directories.

Still unverified against the actual Messages installation:

- Watch availability and mutation coverage, especially historical changes while
  offline, upstream deletions not emitted as unsends, and late attachments.
- Real non-injected sending, returned GUIDs, acknowledgment meaning, and recovery
  after an uncertain real send. These require the owner's joint test session.
- Automatic identification of arbitrary upstream database replacement: explicit
  operator generation management remains necessary.
- Native iPhone behavior: no test phone was available.

This is not an exactly-once delivery guarantee or a claim of complete upstream
mutation replication. Per-device enrollment, HTTPS deployment, scoped history
policies, and real Messages media-byte acquisition remain separate work. Media
transport/cache/conversion has synthetic coverage only; native management and
media UI validation is deferred. See `OFFLINE_MANAGEMENT.md` for exact limits.
