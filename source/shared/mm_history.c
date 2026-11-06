#include "mm_private.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Device-owned read markers. No upstream RPC is involved. A marker records
 * only the latest downloaded message observed when a conversation is opened. */
int mm_mark_read(mm_store *s, long long chat, mm_error *e)
{
  return mm_mark_read_expected(s, chat, NULL, e);
}
int mm_mark_read_expected(mm_store *s, long long chat, const char *expected, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  char *generation;
  int ok = 0;
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) return 0;
  generation = mm_replica_identity(s);
  if (!generation || (expected && strcmp(expected, generation))) {
    free(generation); sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL); return 0;
  }
  free(generation);
  if (sqlite3_prepare_v2(s->db,
      "INSERT OR REPLACE INTO read_positions SELECT chat_id,created,id FROM messages "
      "WHERE chat_id=? ORDER BY created DESC,id DESC LIMIT 1", -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(q, 1, chat); ok = sqlite3_step(q) == SQLITE_DONE;
  }
  sqlite3_finalize(q);
  if (ok) ok = mm_sql(s, "COMMIT", e);
  if (!ok) {
    sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
    mm_error_set(e, 3, "Could not save the local read position.");
  }
  return ok;
}
/* Freeze identities, not a long-lived SQLite read transaction. Incoming
 * messages/backfill do not move an existing page; edits/deletions remain live.
 * Pages are private UI state, cleared when returning to the latest history. */
int mm_browse_clear(mm_store *s, mm_error *e)
{
  return mm_sql(s, "DELETE FROM local_pages", e);
}
int mm_browse_capture(mm_store *s, long long chat, size_t offset, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (offset % 100 || offset > 100000000) return 0;
  if (offset && mm_browse_exists(s, chat, offset)) return 1;
  if (sqlite3_prepare_v2(s->db, offset ?
      "INSERT OR IGNORE INTO local_pages SELECT chat_id,?,id,created FROM messages "
      "WHERE chat_id=? AND (created,id)<(SELECT created,id FROM local_pages "
      "WHERE chat_id=? AND page=? ORDER BY created,id LIMIT 1) "
      "ORDER BY created DESC,id DESC LIMIT 100" :
      "INSERT OR IGNORE INTO local_pages SELECT chat_id,0,id,created FROM messages "
      "WHERE chat_id=? ORDER BY created DESC,id DESC LIMIT 100",
      -1, &q, NULL) == SQLITE_OK) {
    if (offset) {
      sqlite3_bind_int64(q, 1, (sqlite3_int64)offset);
      sqlite3_bind_int64(q, 2, chat); sqlite3_bind_int64(q, 3, chat);
      sqlite3_bind_int64(q, 4, (sqlite3_int64)offset - 100);
    } else sqlite3_bind_int64(q, 1, chat);
    ok = sqlite3_step(q) == SQLITE_DONE;
  }
  sqlite3_finalize(q);
  if (!ok) mm_error_set(e, 3, "Could not preserve this history page.");
  return ok;
}
int mm_browse_has_more(mm_store *s, long long chat, size_t offset)
{
  sqlite3_stmt *q = NULL;
  int more = 0;
  if (!offset) return mm_message_count(s, chat) > 100;
  if (sqlite3_prepare_v2(s->db,
      "SELECT EXISTS(SELECT 1 FROM messages WHERE chat_id=? AND (created,id)<"
      "(SELECT created,id FROM local_pages WHERE chat_id=? AND page=? "
      "ORDER BY created,id LIMIT 1))", -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(q, 1, chat); sqlite3_bind_int64(q, 2, chat);
    sqlite3_bind_int64(q, 3, (sqlite3_int64)offset);
    if (sqlite3_step(q) == SQLITE_ROW) more = sqlite3_column_int(q, 0);
  }
  sqlite3_finalize(q); return more;
}
int mm_browse_exists(mm_store *s, long long chat, size_t offset)
{
  sqlite3_stmt *q = NULL;
  int found = 0;
  if (!offset) return 0;
  if (sqlite3_prepare_v2(s->db, "SELECT 1 FROM local_pages WHERE chat_id=? AND page=? LIMIT 1",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(q, 1, chat); sqlite3_bind_int64(q, 2, (sqlite3_int64)offset);
    found = sqlite3_step(q) == SQLITE_ROW;
  }
  sqlite3_finalize(q); return found;
}
