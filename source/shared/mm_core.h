#ifndef MM_CORE_H
#define MM_CORE_H
#include <stddef.h>

/* Portable C boundary. All returned strings/rows are owned; use the matching
 * free function. Stores and snapshots are serialized by their caller. No Apple
 * framework or system Messages database is used anywhere in this library. */
typedef struct mm_store mm_store;
typedef struct mm_rows mm_rows;
typedef struct mm_cancel mm_cancel;
typedef struct {
  int code;
  char message[256];
} mm_error;
typedef struct {
  const char *url;
  const char *token;
  const char *ca_file;
  mm_cancel *cancel;
} mm_connection;
typedef struct {
  long long id;
  char *title;
  char *preview;
  char *updated;
  int unread;
} mm_chat;

/* Initialize once before worker threads; no corresponding cleanup is needed
 * until every network worker has stopped. */
int mm_initialize(void);
void mm_free(void *value);
void mm_error_set(mm_error *error, int code, const char *message);
mm_cancel *mm_cancel_new(void);
void mm_cancel_set(mm_cancel *cancel, int value);
int mm_cancelled(mm_cancel *cancel);
void mm_cancel_free(mm_cancel *cancel);
/* Interruptible sleep; returns nonzero when cancelled. */
int mm_cancel_wait(mm_cancel *cancel, unsigned milliseconds);

/* One independent streaming worker per profile. Never accesses SQLite. run
 * blocks until cancellation or a terminal 401/403/404; callback/context and
 * connection strings must outlive it. No callbacks after return. Free cancel
 * only after the worker exits. Notifications are hints, NOT sync cursors. */
typedef enum {
  MM_EVENTS_CONNECTING, MM_EVENTS_LIVE, MM_EVENTS_UPDATE, MM_EVENTS_RETRY,
  MM_EVENTS_AUTH, MM_EVENTS_UNSUPPORTED, MM_EVENTS_STOPPED
} mm_event_state;
typedef void (*mm_event_callback)(mm_event_state state, void *context);
void mm_events_run(const mm_connection *connection,
  mm_event_callback callback, void *context);
/* Bounded SSE parser, also used by offline protocol tests. A false feed means
 * invalid/oversized input; discard this parser and reconnect. */
typedef struct mm_event_parser mm_event_parser;
mm_event_parser *mm_event_parser_new(mm_event_callback callback, void *context);
int mm_event_parser_feed(mm_event_parser *parser, const char *bytes, size_t size);
void mm_event_parser_free(mm_event_parser *parser);
/* Requires an origin URL, no credentials/query/fragment/path. HTTP is accepted
 * only for literal loopback hosts; HTTPS always verifies host and certificate. */
int mm_validate_connection(const mm_connection *connection, mm_error *error);
void mm_endpoint_key(const char *url, char output[65]);
char *mm_http_get(const mm_connection *connection, const char *path,
                  mm_error *error);

/* Portable durable replication/outbox. Caller serializes a store; worker
 * connections may coexist with the facade's main-thread connection. Returned
 * strings are owned and must be freed. No operation here marks Messages read. */
char *mm_http_request(const mm_connection *connection, const char *path,
                      const char *body, mm_error *error);
int mm_replica_schema(mm_store *store, mm_error *error);
char *mm_replica_identity(mm_store *store);
/* Atomically consume a bounded incoming-message summary for this generation.
 * At-most-once OS submission, not guaranteed display. Snapshots are silent. */
int mm_notifications_take(mm_store *store, const char *generation);
/* True when another bounded pass is needed to drain the durable replica. */
int mm_replica_pending(mm_store *store);
int mm_replica_apply(mm_store *store, const char *json, int snapshot,
                      mm_error *error);
int mm_replica_sync(mm_store *store, const mm_connection *connection,
                     mm_error *error);
char *mm_outbox_enqueue(mm_store *store, long long chat_id, const char *text,
                         mm_error *error);
/* UI writes must match the generation currently displayed, even while a
 * background resnapshot commits. NULL is reserved for non-UI callers. */
char *mm_outbox_enqueue_expected(mm_store *store, long long chat_id,
  const char *text, const char *generation, mm_error *error);
int mm_save_draft_expected(mm_store *store, long long chat_id,
  const char *text, const char *generation, mm_error *error);
int mm_outbox_sync(mm_store *store, const mm_connection *connection,
                    mm_error *error);
char *mm_outbox_summary(mm_store *store);
/* Persistent freshness separates replica contact from upstream ingestion. */
char *mm_sync_status(mm_store *store);
char *mm_storage_status(mm_store *store);
/* Explicit user-confirmed retry of the latest failed/unknown operation in this
 * chat and generation. Creates a NEW UUID; may duplicate an unknown send. */
int mm_outbox_retry(mm_store *store, long long chat_id, mm_error *error);
int mm_outbox_retry_id(mm_store *store, const char *operation_id, mm_error *error);
/* 50-item management pages. Strings returned are owned. Action callers must
 * confirm retry/erase/recovery intent and provide the displayed generation. */
char *mm_manage_list(mm_store *store, const char *section, size_t offset, mm_error *error);
int mm_manage_action(mm_store *store, const char *action, const char *id,
  long long selected_chat, const char *generation, mm_error *error);
char *mm_media_export(mm_store *store, const char *id, const char *variant, mm_error *error);
char *mm_http_bytes(const mm_connection *connection, const char *path,
  size_t *length, mm_error *error);

mm_store *mm_store_open(const char *path, mm_error *error);
void mm_store_close(mm_store *store);
int mm_import_chats(mm_store *store, const char *json, mm_error *error);
/* A source page's messages and cursor commit atomically. Recent-history seeds
 * deliberately do not advance the archive cursor. Source resets/deletions are
 * not inferred by this v0.1 client. */
int mm_import_messages(mm_store *store, long long chat_id, const char *json,
                        int source_page, mm_error *error);
int mm_seed(mm_store *store, const char *json, mm_error *error);
int mm_sync(mm_store *store, const mm_connection *connection,
            long long chat_id, mm_error *error);
long long mm_message_count(mm_store *store, long long chat_id);
long long mm_cursor(mm_store *store, long long chat_id);
char *mm_draft(mm_store *store, long long chat_id);
int mm_save_draft(mm_store *store, long long chat_id, const char *text,
                  mm_error *error);

/* Read-only snapshots use Altivec's ai_query_snapshot. A snapshot retains one
 * SQLite view; replace promptly after sync to release old WAL history. */
mm_rows *mm_rows_open(const char *path, const char *filter, mm_error *error);
void mm_rows_close(mm_rows *rows);
size_t mm_rows_count(mm_rows *rows);
mm_chat *mm_rows_page(mm_rows *rows, size_t offset, size_t limit,
                      size_t *count, mm_error *error);
void mm_chats_free(mm_chat *chats, size_t count);
long long mm_rows_index(mm_rows *rows, long long chat_id);
/* Returns bounded, fully escaped HTML for the newest limit messages (1..1000).
 * No remote resources, message-derived markup, or executable message content. */
char *mm_render(mm_store *store, long long chat_id, size_t limit,
                const char *title, mm_error *error);
/* Device-only read marks and identity-frozen 100-message browsing pages.
 * Network ingestion continues independently. Returning to latest clears pages. */
int mm_mark_read(mm_store *store, long long chat_id, mm_error *error);
int mm_mark_read_expected(mm_store *store, long long chat_id,
  const char *generation, mm_error *error);
int mm_browse_clear(mm_store *store, mm_error *error);
int mm_browse_capture(mm_store *store, long long chat_id, size_t offset, mm_error *error);
int mm_browse_has_more(mm_store *store, long long chat_id, size_t offset);
/* Uses captured page identities when present, otherwise legacy offset paging.
 * Returned HTML is owned and freed with mm_free. */
char *mm_render_page(mm_store *store, long long chat_id, size_t limit,
                     size_t offset, const char *title, mm_error *error);
#endif
