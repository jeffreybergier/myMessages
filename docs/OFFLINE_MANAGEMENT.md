# Offline management and guarded media — development follow-up

This checkout implements the offline-management follow-up to `DESIGN.md`.
**Live Messages integration, native UI/device validation, and server deployment
are deferred. No real imsg process was run for this follow-up.** Send-path tests
use fake callers; sending remains separately opt-in and disabled by default.

## Freshness and coverage

`GET /v2/status` now includes `upstream`:

- `state`: `starting`, `ready`, or `unavailable`.
- `last_attempt` / `last_success`: Unix seconds; zero means not established.
- `error` and `watch_error`: fixed, redacted diagnostic codes, never RPC text.
- `scan`: `not_started`, `catching_up`, or `caught_up`.
- `messages`, `chats`, `oldest`, `newest`: the server's imported projection.
- `mutation_coverage`: `recent_history_and_observed_events_only`.

The last successful ingestion survives server restart; readiness deliberately
returns to `starting`. A usable replica is served even when Messages is
unavailable. An HTTP 200, an empty snapshot, or a completed client snapshot is
NOT evidence of healthy upstream access or a complete archive.

`caught_up` means the most recent append-cursor scan reported no more rows. It
is not proof of full historic edits/deletions, contiguous date coverage, or a
permanent upstream checkpoint. An ingestion error can coexist with a previously
caught-up scan; read `state`, diagnostics, and timestamps together.

Clients persist the last successful replica contact and observed upstream
status. Status says **Replica contact** and **Messages ingestion** separately.
An unfinished bounded bootstrap/catch-up pass is labeled download-in-progress.
Offline startup shows the last observed status, not a new connection claim.
The next foreground refresh determines current reachability.

**History Coverage** shows downloaded counts, earliest/latest cached timestamps,
participants, and local read positions per conversation. These are explicitly
bounds on a downloaded subset, not an assertion that every message between
them exists locally. Configurable import windows and scoped older-history RPC
requests remain future work; Older/Newer navigate downloaded messages.

## Independent browsing and local state

Older pages capture up to 100 stable message identities in an app-owned table.
Incoming messages and older backfill cannot shift an already captured page.
Edits and authoritative deletions still affect its content. This holds no
long-lived SQLite snapshot/WAL reader. Automatic foreground sync continues while
reading older pages; explicit Refresh or returning to latest clears the browse
pages. Reopening a conversation also starts at latest.

Opening a conversation records the latest downloaded timestamp/message ID as
its device-owned read position. New incoming records after that point contribute
to the local unread count. Before a conversation has a local marker, its imported
upstream unread count is used. This never invokes a read-state RPC, changes Apple
Messages read receipts, or synchronizes read positions to other devices.

Queueing and draft writes no longer wait for a network worker to finish. Their
SQLite transactions validate the generation displayed by the UI so an upstream
reset cannot redirect an old draft/send to a reused conversation ID. A queued
operation clears its draft atomically. Brief SQLite contention can still fail a
local action; the UI reports failure rather than dropping its draft silently.

## Outbox and recovery interfaces

Mac: **View → Outbox, Recovery & Storage…**

iPhone: **Outbox & Storage** on the conversation list toolbar, or **Storage** in
a conversation. Management lists load 50 items per page, without cell networking.

- **Outbox** displays individual operation IDs, destination chat GUIDs, bodies,
  generation, states, and persistent submission diagnostics.
- **Retry** targets that exact operation, requires a duplicate-delivery warning,
  creates a new UUID, and preserves the original. Pending operations in the same
  chat, generation mismatches, identity conflicts, and prior retries prevent it.
- **Discard** only affects a locally queued operation which has **never** been
  submitted. A durable attempt marker is written before HTTP. Lost-response
  operations cannot be discarded as if they were unsent; there is no server
  cancellation endpoint.
- **Copy text to draft** appends an operation's text to the conversation selected
  in the main UI. It neither sends nor removes the original operation. Use this
  to edit rejected content instead of repeating it unchanged.
- **Recovered Drafts** exposes generation-quarantined drafts. Recovery appends
  to the selected conversation's current draft, keeps the quarantined original,
  checks the current generation, and refuses an over-64-KB result.

Client and server reject whitespace-only text; the client also rejects malformed
UTF-8. Encoded HTTP request limits accommodate the 16-KB text limit even when JSON
escaping expands the body. Permanent HTTP 400/413/422 submission rejections are
persisted and no longer block later queue entries. An identity conflict becomes
unknown and cannot be automatically retried. A rejection after a previous
submission attempt remains unknown because that earlier attempt may have been
accepted. Authentication/network failures retain the same UUID for resubmission.
No uncertain operation is automatically dispatched as a new send.

## Media: implemented path and explicit upstream blocker

The adapter requests attachment metadata and normalizes participants, reactions,
and attachments. Attachments have opaque, generation-scoped SHA-256 IDs, names,
MIME hints, sizes, availability, and preview availability. Source filesystem
paths are not exposed in normalized records. Existing app-owned projections
are upgraded in bounded, replayable transactions before service startup; this
never opens Apple's database or changes the source checkpoint. Reactions render as escaped text;
participants appear in History Coverage. Original sender handles remain visible.

The inspected upstream `imsg` RPC documentation describes `attachments: true`
as metadata (including filenames/missing state); it does not establish a byte
transport. Reference: `https://github.com/steipete/imsg/blob/main/docs/rpc.md`.
**The production adapter does not open those filenames. Live attachment byte
acquisition is not implemented, not merely untested.** Metadata normally reports
`byte_transport_unavailable` or `missing_upstream` until a trusted byte provider
is integrated. This preserves the CLI-only boundary.

The following path is implemented and tested with synthetic bytes:

1. `Store.ImportMedia` accepts a bounded reader from a trusted in-process byte
   provider. It is not an HTTP upload endpoint or a command-line file importer.
2. The server keeps originals separately in its app-owned SQLite cache. It can
   decode JPEG/PNG/GIF first frames and produce JPEG previews, at most 512 pixels
   on the long edge and 256 KB. Decode input is limited to 16 million pixels.
3. `GET /v2/media/{opaque-id}/{original|preview}` requires the same bearer token
   and browser-Origin restrictions as text. It never accepts host paths. A
   message tombstone revokes access and removes its server cached bytes.
4. Clients automatically queue available small previews, at most two media jobs
   per foreground pass. Originals are explicitly downloaded or pinned by the
   user. Downloads are limited to 8 MB each, with TLS checks and cancellation.
5. Previews render as app-owned local JPEG files. Original export is explicit,
   uses an opaque `.bin` filename, and is never embedded as active HTML.

Unknown codecs, HEIC, video/audio conversion, and original files above 8 MB are
not supported by this initial conversion path. No conversion tools are installed
or invoked. Original bytes are never replaced by a lossy derivative. Availability
must be checked instead of assuming every image/movie has a compatible preview.

### Storage policy

- Client media payload budget: **64 MB**, adjustable to **8–2048 MB** in Storage.
- LRU unpinned cache entries are evicted first. Pins protect existing payloads;
  pinning also queues the original, but does not imply a successful download.
- Pinned content can exceed the budget; the storage summary says so. It is never
  silently deleted to force the accounting under budget.
- Retained cached media without a current message remains visible in the media
  list so it can be exported or unpinned after a reset/deletion.
- Jobs distinguish queued, downloading, downloaded, unavailable, failed, and
  evicted. Failed/unavailable jobs require explicit retry. A new server metadata
  update does not itself authorize reading host files.
- Server media payload budget: **256 MB**; bounded LRU eviction republishes
  availability. This is separate from client pins and message/change-log retention.
- Budgets measure cached payload bytes, not total filesystem use. SQLite free
  pages/WAL, temporary decoded images, and explicit export copies need additional
  space. Eviction is not secure erasure or a promise of immediate file shrinkage.

## Local removal, backup, and privacy

**Remove Local Profile** requires confirmation, no active worker, and a connected
non-demo origin. It removes only that origin's Keychain item and hashed private
profile directory, including text, media, drafts, quarantined copies, and local
operations. It does not delete other profiles, modify Messages, revoke a server
token, cancel accepted server operations, or erase backups. Credential/file
removal failures are reported; partial removal is not represented as success.

Text, drafts, operations, and pins are otherwise not automatically deleted.
Cache files and exported originals contain sensitive data and are **not encrypted
by this app**. Keychain storage does not encrypt the message database. Use the
OS/device protection appropriate to the target. New encryption-at-rest and a
backup/export UI remain separate design work.

Before migration/reset/removal, quit the app and make a private backup of the
entire profile directory, including any SQLite sidecar files. Treat the copy as
sensitive; do not include it in Git or diagnostic uploads. Restoring an old
outbox can resurrect pending operations: start offline and inspect it before
reconnecting. UUID idempotency applies only while the corresponding server store
and operation history are preserved. Do not downgrade a migrated cache.

## Validation boundary

Offline coverage includes permanent rejection/queue progression, Unicode and
UTF-8 validation, upstream-failure health reporting, persistent timestamps,
generation-guarded draft/send writes, recovery, safe discard, stable pages during
arrivals/backfill, local unread markers, pinned budget protection, media path
sanitization, authorization, conversion, tombstones, and actual C-to-Go media HTTP.

The Go fixtures cannot launch imsg. Portable HTTP fixtures use synthetic loopback
servers. No live access probes, smoke sends, SSH/VM/device runners, LaunchAgent
jobs, or permission changes were performed for this follow-up. Native behavior,
live imsg integration, and deployment must be validated later with the owner.
See `VALIDATION.md` for the exact checks and remaining coverage.
