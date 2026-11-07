# myMessages Design

Status: architecture proposal with an implemented read-only v0.1 baseline and
an unreleased durable-replication/outbox implementation plus offline management
and a guarded, synthetic-tested media pipeline. See
[offline management and remaining media limits](docs/OFFLINE_MANAGEMENT.md),
[implementation contracts and limitations](docs/DURABLE_SYNC.md),
[README.md](README.md), and [validation results](docs/VALIDATION.md).
Real sending remains disabled by default and untested; complete upstream
mutation coverage, HTTPS serving, and per-device enrollment are not established.
Live attachment-byte acquisition is unavailable under the current imsg-only
adapter; host paths are never treated as an authorized download mechanism.
Native/live validation of the management/media follow-up is deferred.
Authenticated SSE hints and private local alerts are now implemented; see
[live updates and legacy background limits](docs/LIVE_UPDATES.md). Their native
Mac regression coverage does not establish iPhone background delivery.

## Purpose

myMessages is a native messaging app for retro Apple devices. A modern Mac
running Apple Messages hosts a server that uses `imsg` to read and send messages.
Clients connect over the local network or Tailscale, using per-device,
personal-access-token-style authentication. The server is not publicly exposed.

The app is offline-first, not merely a remote interface to the CLI. Each device
reads its own local database. Synchronization updates that database when the
server is reachable. Downloaded conversations remain readable without a network
connection, and outgoing messages can wait in a persistent outbox.

## Goals and initial boundaries

- Native AppKit and UIKit interfaces for retro Macs and iPhones.
- Reliable text history synchronization and offline browsing.
- Sending through the host Mac's existing Messages account.
- Recovery from dropped connections, process restarts, and long offline periods.
- Bounded memory, database paging, and configurable attachment storage.
- Simple device enrollment and independently revocable tokens.
- No public Internet endpoint, peer-to-peer sync, or Apple account credentials
  stored on clients.
- No requirement to disable SIP or inject code into Messages for version one.

The initial design assumes one host Mac and its Messages account. It is not a
multi-user messaging service. Background delivery on old iPhones is not an
initial promise: synchronize while open and catch up when reopened.

## Architecture

```text
Apple Messages on the host Mac
              |
           imsg rpc
              |
      myMessages Server
      +-- Normalized SQLite database
      +-- Persistent sync change log
      +-- Outgoing message queue
      +-- Attachment cache and conversions
              |
     HTTPS + per-device token
         LAN / Tailscale
              |
        myMessages App
        +-- Local SQLite database
        +-- Downloaded attachments
        +-- Persistent outbox and drafts
        +-- Native AppKit / UIKit interface
```

Apple Messages is the upstream authority for message history. The server owns a
normalized projection of that history, its synchronization protocol, and durable
send operations. Clients maintain local replicas plus app-owned state such as
drafts, pending sends, download preferences, and local read positions.

Do not copy Apple's `chat.db` to clients or expose its schema as the client API.
Do not expose arbitrary CLI commands or shell execution over the network.

## Discovery baseline

Initial read-only inspection of the development Mac found:

- Homebrew-installed `imsg` version `0.17.0`.
- Chat listing and reading a small history sample both worked.
- RPC initialization reported the Messages database as ready.
- Advertised methods included `chats.list`, `chats.get`, `messages.history`,
  `messages.after`, `watch.subscribe`, `message.send_status`, and `send`.
- The optional injected bridge was not running.
- Sending was not tested.

These are observations of one installation, not guarantees about every host or
execution context. An integration spike must verify paging, catch-up, event
coverage, send acknowledgments, and service permissions before implementation
relies on them.

### CLI-only permission PoC findings

On November 6, 2026, the Go server successfully launched `imsg rpc` and served
chat listing, history, and source-cursor catch-up over authenticated loopback
HTTP from the existing SSH/tmux context. It did not open Apple's database or
attachment files, change permissions, or mutate Messages.

A temporary GUI LaunchAgent running the same binary's read-access check started
`imsg` successfully but received `database.ready = false`. The job was removed
afterward. This is a launch-context-dependent access failure, not proof of which
specific TCC permission or attribution caused it.

Using the CLI avoids direct database access in our server; it does not remove
macOS authorization requirements for the process that actually reads Messages.
The proposed LaunchAgent deployment remains unproven without additional access
configuration. The verified no-new-permissions deployment is currently the
working SSH/tmux context. Sending and Automation access remain untested.

The PoC has no durable sync database, outbox, mutation endpoints, or external
listener. Its source-cursor API is not the durable replication protocol below.

## Host server

### Process and deployment

Preferred implementation: Go with SQLite, running natively on the modern Mac as
a user LaunchAgent. Keep the server build separate from the retro app builds.

Use a long-running `imsg rpc` child process instead of starting a CLI process for
every HTTP request. The adapter should own request correlation, notifications,
timeouts, child-process restarts, and capability discovery. Keep `imsg`-specific
records and behavior behind this adapter.

The server is responsible for:

- Importing available history in bounded batches.
- Monitoring incoming and outgoing messages, including messages sent from
  other Apple devices once they appear on the host Mac.
- Normalizing chats, participants, messages, reactions, and attachment metadata.
- Recording durable synchronization changes.
- Dispatching narrowly defined send operations.
- Preparing attachment thumbnails and compatible media variants.
- Exposing a versioned, authenticated API.

Full Disk Access and Messages automation permissions must be validated under
the actual service identity and launch configuration. Success from an
interactive terminal or SSH session does not establish LaunchAgent access.

Host sleep, logout, or shutdown can interrupt synchronization and sending.
Clients must remain useful offline and display that the server is unavailable.

### API boundary

Use JSON over HTTPS with HTTP/1.1 support (currently loopback over SSH). The
implemented v2 API separates durable JSON sync from authenticated `/v2/events`
SSE hints; WebSockets are not required. A representative incremental request is:

```http
GET /v2/sync?generation=<server-generation>&cursor=1044&wait=0
Authorization: Bearer <device-token>
```

The server returns a bounded batch of changes, the next cursor, and an
indication of whether more changes are immediately available. Older clients may
still request a bounded long poll. Current clients wait on a separate SSE stream
and run non-waiting sync after hints, reconnects, activation and fallback timers.

Separate API operations should cover initial snapshots, older history, outgoing
operations and their status, and attachment downloads. These are proposed API
boundaries, not finalized endpoint contracts.

## Durable synchronization

### Two independent cursors

Keep upstream ingestion separate from client replication:

| Cursor | Purpose |
| --- | --- |
| Source cursor | Where the server has reached in the Messages database |
| Device sync cursor | Which server changes a particular client has applied |

`messages.after` is the candidate for bounded source catch-up. Verify its exact
ordering and checkpoint behavior in the spike. Treat source row IDs as positions
within one database instance, not permanent global message identities. Database
replacement or restoration must trigger an explicit recovery path.

Use stable message identities, retaining upstream GUIDs where available. Keep
source row IDs internal to the adapter. A server/store generation must distinguish
cursors and identities across resets or upstream replacement.

### Server change log

Every client-visible change receives a monotonically increasing server sequence:

```text
1041  message added
1042  chat metadata updated
1043  attachment became available
1044  outgoing message status changed
```

Persist normalized record changes and their change-log entries in one database
transaction. Advance the source checkpoint only with successfully persisted
source work. Publish notifications after commit.

The log is a durable replication mechanism, not an in-memory notification queue.
It should support record upserts and explicit deletion records, with enough
information for deterministic, repeatable client application.

### Client application

A client requests changes after its saved cursor and applies each batch in one
SQLite transaction, including saving the new cursor. Replaying a batch must be
harmless. Never save a cursor before its associated records are committed.

Update the interface only after successful commit. Use bounded reads and stable
identities to preserve selection and scroll position while data changes.

### Initial download and resynchronization

The proposed bootstrap sequence is:

1. Obtain a consistent, paginated snapshot for the selected history scope,
   associated with a server checkpoint.
2. Apply the snapshot locally.
3. Apply changes after that checkpoint.
4. Continue incremental synchronization.

Snapshot pages must share a consistent view rather than independently querying
changing live data. Retain the changes needed to bridge the snapshot to ongoing
sync, or explicitly invalidate an expired bootstrap and restart it.

Define change-log retention separately from message retention. If a device's
cursor expires, require a fresh snapshot instead of silently skipping changes.
Preserve its drafts, pending outbox, and device-owned preferences during reset.

### Live events are not complete replication

Do not assume a new-message watcher observes every subsequent edit, deletion,
read-state change, or delayed attachment update.

Use a combination of:

- Watching for responsiveness.
- Cursor-based catch-up after interruptions.
- Periodic reconciliation of recent history and chat metadata.
- Explicit testing of older-record changes and late-arriving content.

The protocol should support updates and deletion records from the start, but
full upstream change coverage remains an open integration question. Older
history may require additional reconciliation or adapter capabilities.

Never infer deletion because a record is absent from a limited history result.
Only apply authoritative deletions. Decide mirror-versus-archive semantics
before claiming that deletes and unsends propagate faithfully.

## Offline client behavior

All conversation and message screens read local SQLite, not live HTTP responses.
The synchronization worker writes local changes independently of UI rendering.

Proposed initial policy:

- Download recent text history first, perhaps 90 days; make the window
  configurable rather than a protocol limitation.
- Offer explicit older-history downloads and conversation offline controls.
- Keep downloaded text readable while disconnected.
- Persist drafts and outgoing messages across app restarts.
- Show connection status and the last successful sync time.
- Distinguish downloaded history from history not yet fetched.
- Catch up automatically when connectivity returns or the app reopens.

The app must not imply that its local history is complete when only a selected
window has been synchronized. Display and persist history coverage separately
from the incremental sync cursor.

For version one, opening a conversation updates a myMessages-owned read
position. Do not automatically mark the conversation read in Apple Messages.
Global read receipts and cross-device read-position policy can be added later.

## Persistent outbox and sending

Pressing Send first creates a durable local operation with a client-generated
UUID. A proposed visible state progression is:

```text
Queued locally -> Accepted by server -> Sending
                                     -> Sent
                                     -> Failed
                                     -> Outcome unknown
```

Each submission includes the same operation UUID across reconnects and retries.
The server persists the operation before dispatching it and returns the existing
operation for duplicate submissions. Reusing an ID with different content must
be rejected rather than silently sending something else.

This handles a lost HTTP response without creating another outgoing operation.
It does not, by itself, guarantee exactly-once delivery through Messages.

A crash or timeout around the upstream send can leave the server unable to tell
whether Messages accepted it. Therefore:

- Persist dispatch attempts and available upstream identifiers.
- Reconcile using reliable message GUIDs or send status where supported.
- Do not blindly redispatch an operation with an uncertain upstream outcome.
- Show an explicit unknown state and provide a user-controlled retry path that
  warns about the possibility of a duplicate.
- Distinguish server acceptance, upstream send success, and recipient delivery.
- Default to iMessage rather than silently falling back to SMS.

The initial spike must establish what the non-injected send path actually
acknowledges and how reliably it can be reconciled. Stronger bridge-specific
sending features are not a version-one dependency.

## Attachments

Synchronize attachment metadata separately from file content:

- Download small thumbnails automatically within a budget.
- Download originals on demand.
- Offer explicit keep-offline controls.
- Enforce a configurable cache budget without evicting pinned content silently.
- Generate JPEG previews and suitable media variants on the server.
- Preserve originals separately from converted derivatives.
- Distinguish not-downloaded, unavailable upstream, downloading, and failed
  states.

Expose authorized attachment IDs, not arbitrary host filesystem paths. All
attachment and derivative requests require the same access controls as text.

Conversion policy should be validated on actual retro devices. A compatible
preview is preferable to forcing a PowerPC Mac to download and decode a large
modern original simply to browse a conversation.

## Authentication, networking, and privacy

### Per-device tokens

Issue a separate high-entropy random token for each device, with a descriptive
name such as PowerBook G4 or iPhone 4.

- Store a token hash on the server, not the reusable plaintext token.
- Store client credentials in the device Keychain.
- Support individual revocation and replacement.
- Consider read-only tokens as a simple optional permission scope.
- Never put tokens in request URLs.
- Do not log tokens or message bodies by default.

Revocation prevents future server access; it cannot erase messages already
cached on a device that is offline. Local databases, attachments, and backups
remain sensitive data. Provide an explicit local removal/reset operation, and
keep encryption-at-rest policy separate from token storage.

### Private connectivity

Use HTTPS even on the LAN. Validate the server certificate; do not make disabled
certificate verification the compatibility workaround. Establish a certificate
and trust configuration that works with the bundled retro networking stack.

Deployment must explicitly restrict listeners and firewall access to the
intended LAN and tailnet. Apply Tailscale access policy for selected devices.
Do not configure public forwarding or Tailscale Funnel.

Tailscale Serve is a candidate for tailnet-only HTTPS. A direct LAN endpoint
requires its own listener, certificate, and access policy. Select the deployment
arrangement during the networking spike rather than assuming one endpoint
serves both paths automatically.

Retro devices that cannot run Tailscale need an appropriate gateway and routing
configuration for remote access. Direct local access does not require a
Tailscale client on each retro device.

## Retro client implementation

Use shared C/Objective-C code for storage, sync, and the outbox, with separate
native AppKit and UIKit interfaces. Follow the existing Altivec conventions for
legacy compatibility, MRC, background work, and main-thread UI publication.

Preferred shared components:

- AltivecCore libcurl/OpenSSL for networking and cJSON for JSON.
- SQLite for message storage, outbox state, and synchronization checkpoints.
- `AIKeychainStore` for token storage.
- Altivec SQLite snapshots and collection helpers for bounded list reads.
- The shared local store change feed for post-commit UI invalidation.

The Altivec store change feed is not a network replication protocol or durable
row audit log. Use it to refresh local views after a successful sync transaction;
maintain the server's durable network change log separately.

Keep paging, memory limits, cancellation, stale-generation checks, stable row
identities, and teardown ownership explicit. Cross-build success is not a
substitute for testing on the intended retro OS and architecture.

## Implementation sequence

### 1. Integration spike

Before building the full app, verify against the actual host installation:

- Bounded history import and catch-up through `messages.after`.
- Reconnection without lost or duplicate source records.
- Incoming and outgoing watcher behavior.
- Edits, unsends, deletions, reactions, read state, and late attachments.
- Non-injected sending, returned identifiers, and uncertain outcomes.
- Messages access and automation under the intended LaunchAgent setup.
- LAN and Tailscale HTTPS access from representative retro devices.

Keep live-message tests opt-in and separate from offline fixtures. Reading
capabilities does not authorize test sends or modifications to conversations.

### 2. Read-only vertical slice

- Token-authenticated Mac server.
- Normalized database, snapshot bootstrap, and durable incremental sync.
- One retro client with chat lists and text history.
- Offline browsing, coverage indicators, and reconnect recovery.

### 3. Reliable text sending

- Persistent client and server outboxes.
- Idempotent API submissions.
- Explicit failed and uncertain states.
- Reconciliation and user-controlled retry behavior.

### 4. Media and polish

- Thumbnails, attachment downloads, conversions, and offline pinning.
- Storage budgets, older-history downloads, and improved status UI.
- Additional retro platforms after validating the shared core.

Defer typing indicators, global read receipts, group administration, editing,
and unsending until the basic synchronization and sending contracts are proven.

## Validation priorities

Use synthetic data for portable protocol and database tests. Cover:

- Interrupted initial snapshots and changes arriving during bootstrap.
- Replayed batches and crashes before or after transaction commit.
- Expired cursors, source database replacement, and server/store resets.
- Long offline periods and bounded-memory history import.
- Lost send responses, duplicate submissions, and uncertain upstream dispatch.
- Outbox and draft preservation during resynchronization.
- Delayed attachments, unavailable files, and cache eviction.
- Revoked tokens, authorization on media endpoints, and TLS failures.
- Unicode content, large conversations, and stable paging order.

Run native UI, networking, scrolling, and offline tests on representative retro
hardware or VMs. Report native coverage separately from build and host-test
results.

## Decisions still open

- First target device and OS, and the order of Mac versus iPhone clients.
- Exact upstream mutation coverage available without the injected bridge.
- Reliable non-injected send acknowledgment and reconciliation behavior.
- Default history window, full-history download policy, and storage budgets.
- Mirror-versus-archive behavior for confirmed upstream deletes and unsends.
- Retention sizing and snapshot performance for real archives. Consistent
  materialized snapshots and protected change-log retention are implemented.
- HTTPS certificate provisioning and the exact LAN/tailnet topology.
- Local cache encryption and backup policy for sensitive message history.

The central recommendation is to get the durable synchronization log and
persistent outbox right first. With those foundations, the retro interfaces can
remain small, responsive, and useful even when the host Mac is unreachable.
