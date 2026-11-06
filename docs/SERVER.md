# myMessages read-only server

This document records the original read-only server and its permission spike.
The `/v1` API and default source-only launch mode retain those boundaries.
For the opt-in normalized store, `/v2` replication API, and independently gated
outbox, see [DURABLE_SYNC.md](DURABLE_SYNC.md). Real sending has not been tested.
See the [client README](../README.md) and [DESIGN.md](../DESIGN.md) for scope.
The implementation/dependency descriptions below record the historical PoC.
The current binary also links the Go SQLite driver, even in source-only mode;
current `/v2` health and media behavior is documented in
[OFFLINE_MANAGEMENT.md](OFFLINE_MANAGEMENT.md). No new live access or deployment
validation was performed for that follow-up.

The **read-only server proof of concept** was implemented to
answer one question: can a server read chats and history by launching the
installed `imsg` CLI, without accessing Apple's database itself?

## Permission finding: CLI-only is not permission-free

**The PoC works from the current SSH/tmux session, without new permissions.
The same executable's read-access check fails as a temporary GUI LaunchAgent.**

The server never opens Apple's Messages database or attachment files. All
Messages access goes through a child `imsg rpc` process. Nevertheless, `imsg`
still needs macOS authorization in its actual launch context. Wrapping the CLI
does not bypass TCC or establish that the server can run independently without
an authorized process context.

The LaunchAgent test successfully starts `imsg` version `0.17.0`, but its
initialization response reports `database.ready = false`. This demonstrates a
launch-context-dependent access failure; it does not identify exactly which
TCC attribution or grant would resolve it. No permission settings were changed.

**If no additional permissions are acceptable, the currently verified option is
to run the server from the working SSH/tmux context.** A standalone background
service remains an unresolved deployment requirement, not a passed milestone.
This is a read-access finding only; sending and Automation permission have not
been tested.

## Implemented scope

- A Go HTTP server using the standard library, with no external Go dependencies.
- One long-running `imsg rpc` subprocess, shared by serialized requests.
- Read-only RPC allowlist: initialization, chat listing, history, and catch-up.
- Bearer-token authentication on every endpoint, with constant-time digest
  comparison and a private token file.
- Loopback-only listening. LAN, tailnet, wildcard, and hostname binds are rejected.
- Bounded page sizes, request deadlines, response-frame limits, and input checks.
- Child-process cleanup, timeouts, and recovery on a subsequent request after a
  failed transport. No automatic request retries.
- Redacted status/errors; no message bodies, accounts, or tokens in service logs.
- Offline tests using a synthetic CLI, and opt-in live read-only probes.

Not implemented: sending, mutation endpoints, Apple read receipts, a durable
sync database/change log, snapshot bootstrap, an outbox, subscriptions, media
serving, device enrollment/revocation, TLS, or permanent service installation. This PoC uses one token; the full per-device token design remains
future work.

## Requirements

- A modern Mac with Messages configured and a working `imsg` installation.
- Go 1.24 or newer for building and offline tests.
- Python 3 for the optional live smoke and LaunchAgent probes.

This is a native host CLI, not a retro Apple app target. It does not require an
Apple SDK, Docker, SQLite linkage, or changes to the Altivec engine.

## Build and offline checks

```sh
make help
make server-test check-server build
```

`server-test` runs Go's race detector and uses only synthetic fixtures. It does
not execute the real `imsg` binary. `check-server` checks Go formatting and runs
`go vet`. The output binary is `build/mymessages-server`.

## Check the permissions hurdle

Run from the same shell/session that will host the server:

```sh
make check-access
```

This starts the real `imsg rpc`, initializes it, and requests at most one chat.
It prints only readiness, version, and count information, never chat names,
addresses, or message text. It exits nonzero when access fails. It does not
start HTTP or request changes to macOS permissions.

To test an independent GUI user service context on macOS:

```sh
make check-launchagent
```

This requires an existing GUI login session. The script registers a uniquely
named temporary LaunchAgent that runs only `--check`, waits for its result,
and removes the job afterward. It does not install a persistent login item,
start an HTTP listener, modify TCC, or grant Full Disk Access. Temporary files
contain only the redacted diagnostic and are removed afterward.

A nonzero result is a failed access probe, not a request to automatically change
permissions. Verify the intended deployment context rather than assuming that
a working terminal invocation proves service access.

## Live HTTP smoke test

```sh
make smoke
```

The smoke test:

1. Creates an ephemeral private token file.
2. Starts the server on a dynamically assigned loopback port.
3. Verifies missing credentials are rejected.
4. Verifies a write request is rejected before reaching the CLI.
5. Reads status, up to three chats, and up to two recent messages in one chat.
6. Uses a selected message's source row ID to verify bounded catch-up.
7. Prints counts/booleans only, stops the server, and deletes the token.

If there are no chats/messages, history or catch-up coverage is explicitly
reported as skipped. No messages are sent, marked read, edited, or deleted.
History exists only in process memory during this test; it is not saved to disk.

## Run the PoC manually

From the repository root, create a token once:

```sh
./build/mymessages-server --init-token .local/token
```

The command generates a 256-bit random token, creates its file with mode `0600`,
never prints the token, and refuses to overwrite an existing file. `.local/` is
Git-ignored. The server rejects token files accessible to group/other users.

Start the server from a context where `--check` passes:

```sh
./build/mymessages-server --token-file .local/token
```

Defaults:

- Listener: `127.0.0.1:8098`.
- CLI executable: `imsg` resolved through `PATH`.
- CLI operation timeout, including queue wait: 10 seconds.

Useful flags:

```text
--listen 127.0.0.1:8099
--imsg /opt/homebrew/bin/imsg
--timeout 15s
--check
```

Run `--help` for the full list. Interrupting the server stops its CLI child.
The server does not auto-launch Messages or the optional injected bridge.

All API requests require `Authorization: Bearer <token>`. For example, in Bash
or Zsh, pass the token through a temporary file descriptor rather than placing
its value in curl's command-line arguments:

```sh
curl --header @<(printf 'Authorization: Bearer %s\n' "$(<.local/token)") \
  'http://127.0.0.1:8098/v1/chats?limit=5'
```

Unlike the smoke test, this command prints actual chat data. Do not paste its
output or the token into logs, issues, or commits.

## API

| Method and path | Behavior |
| --- | --- |
| `GET /v1/status` | Redacted `imsg` readiness/version; 503 if its database is unavailable |
| `GET /v1/chats?limit=20` | Recent chats; limit 1–100 |
| `GET /v1/chats/{id}/messages?limit=20` | Recent history; positive chat ID, limit 1–100 |
| `GET /v1/messages/after?since_rowid=0&limit=100` | Source catch-up; limit 1–500, optional positive `chat_id` |

`since_rowid` is required and nonnegative. Responses for chats and messages
preserve `imsg`'s JSON result objects. Catch-up currently includes `messages`,
`next_rowid`, and `has_more`. These are provisional upstream-shaped APIs, not
the normalized protocol in DESIGN.md.

Source row IDs are not durable myMessages sync cursors. Do not persist them
across upstream database replacement without a reset strategy. The PoC does
not detect source resets or guarantee that catch-up captures later edits,
deletions, or other mutations to older rows.

Attachments are not requested or served. Upstream message records may still
contain metadata; the server never opens attachment paths. There is no generic
RPC endpoint, arbitrary database-path option, or user-supplied command argument
surface. Unknown/duplicate query parameters are rejected.

All responses use `Cache-Control: no-store`. Write methods return 405. Browser
Origin requests are rejected and CORS is not enabled. Upstream errors are
redacted; clients may receive 502/503 for upstream failures or 504 for a timeout.

## Networking boundary

Plain HTTP is permitted **only on loopback for this local PoC**. This is not the
LAN deployment in the full design. To reach it from another trusted computer,
use an SSH tunnel, for example:

```sh
ssh -N -L 127.0.0.1:8098:127.0.0.1:8098 user@host-mac
```

Authenticate through the tunnel with the same token. A Tailscale address may be
used as the SSH destination. The token still protects the API from other local
clients that do not possess it; it is not protection from a compromised account
that can read the token file.

Direct LAN/tailnet listeners require a later HTTPS and access-policy milestone.
Do not publicly forward this server or put it behind an unauthenticated proxy.
No service is left running by the build or test commands.

## Observed validation

Initial validation on November 6, 2026, on macOS 15.7.3 / arm64, using
Go 1.27.3 and `imsg` 0.17.0:

| Check | Result |
| --- | --- |
| Offline Go tests with race detector | Passed |
| Go formatting and vet | Passed |
| Native server build | Passed |
| SSH/tmux `--check` through `imsg` 0.17.0 | Passed; one chat sampled |
| Loopback HTTP smoke | Passed; three chats, two history entries, catch-up verified |
| Missing token / write requests | Rejected as expected |
| Temporary GUI LaunchAgent | Access probe failed: `database_unavailable` |
| New permissions, Messages mutations, persistent service installation | None |

The failure is retained as a deployment finding, not hidden by changing system
settings. Run the probes again after any intentional launch-context changes.
Sending/Automation, durable synchronization, and TLS remain untested. Subsequent
native client and SSH-tunneled remote-read results are recorded in
[VALIDATION.md](VALIDATION.md).
