#include "mm_private.h"
#include <stdlib.h>
#include <string.h>

/* Bounded candidates committed with the replica cursor. Content never enters
 * a notification. Tombstones/read positions can suppress candidates before
 * submission; snapshots, metadata updates and historical imports are silent. */
int mm_notifications_schema(mm_store *s, mm_error *e)
{
  return mm_sql(s,
    "CREATE TABLE IF NOT EXISTS notification_state("
    "id INTEGER PRIMARY KEY CHECK(id=1),since TEXT NOT NULL);"
    "INSERT OR IGNORE INTO notification_state(id,since) VALUES(1,'');"
    "CREATE TABLE IF NOT EXISTS notification_candidates("
    "key TEXT PRIMARY KEY,chat_id INTEGER NOT NULL);", e);
}
int mm_notifications_observe(mm_store *s, const cJSON *r)
{
  const cJSON *data = cJSON_GetObjectItemCaseSensitive(r, "data");
  const char *kind = mm_json_string(r, "kind"), *key = mm_json_string(r, "key");
  sqlite3_stmt *q = NULL;
  int ok;
  long long chat;
  if (cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(r, "deleted"))) {
    if (!strcmp(kind, "message")) {
      if (sqlite3_prepare_v2(s->db, "DELETE FROM notification_candidates WHERE key=?",
          -1, &q, NULL) != SQLITE_OK) return 0;
      sqlite3_bind_text(q, 1, key, -1, SQLITE_TRANSIENT);
    } else if (!strcmp(kind, "chat")) {
      if (sqlite3_prepare_v2(s->db, "DELETE FROM notification_candidates WHERE chat_id=?",
          -1, &q, NULL) != SQLITE_OK) return 0;
      sqlite3_bind_int64(q, 1, strtoll(key, NULL, 10));
    } else return 1;
  } else {
    if (strcmp(kind, "message") ||
        !cJSON_IsFalse(cJSON_GetObjectItemCaseSensitive(data, "is_from_me"))) return 1;
    if (!mm_json_id(data, "chat_id", &chat)) return 0;
    if (sqlite3_prepare_v2(s->db,
        "INSERT OR IGNORE INTO notification_candidates SELECT ?,? "
        "FROM notification_state WHERE id=1 AND since!='' AND julianday(?)>=julianday(since) "
        "AND (SELECT count(*) FROM notification_candidates)<999 "
        "AND NOT EXISTS(SELECT 1 FROM replica_records WHERE kind='message' AND key=?)",
        -1, &q, NULL) != SQLITE_OK) return 0;
    sqlite3_bind_text(q, 1, key, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(q, 2, chat);
    sqlite3_bind_text(q, 3, mm_json_string(data, "created_at"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(q, 4, key, -1, SQLITE_TRANSIENT);
  }
  ok = sqlite3_step(q) == SQLITE_DONE;
  sqlite3_finalize(q); return ok;
}
int mm_notifications_clock(mm_store *s, const char *time, int reset)
{
  sqlite3_stmt *q = NULL;
  int ok;
  /* Server UTC, not the device clock (retro devices may be days off). Missing
   * or malformed clocks suppress notifications rather than flood old history. */
  if (!time || strlen(time) != 20) time = "";
  if (sqlite3_prepare_v2(s->db, reset ?
      "UPDATE notification_state SET since=CASE WHEN julianday(?) IS NULL THEN '' ELSE ? END WHERE id=1" :
      "UPDATE notification_state SET since=CASE WHEN julianday(?) IS NULL THEN '' ELSE ? END WHERE id=1 AND since=''",
      -1, &q, NULL) != SQLITE_OK) return 0;
  sqlite3_bind_text(q, 1, time, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 2, time, -1, SQLITE_TRANSIENT);
  ok = sqlite3_step(q) == SQLITE_DONE;
  sqlite3_finalize(q); return ok;
}
int mm_notifications_reset(mm_store *s, const char *time, mm_error *e)
{
  return mm_sql(s, "DELETE FROM notification_candidates", e) &&
    mm_notifications_clock(s, time, 1);
}
int mm_notifications_take(mm_store *s, const char *generation)
{
  sqlite3_stmt *q = NULL;
  mm_error e;
  int count = 0, ok = 0;
  if (!generation || !mm_sql(s, "BEGIN IMMEDIATE", &e)) return 0;
  if (sqlite3_prepare_v2(s->db,
      "SELECT (SELECT count(*) FROM notification_candidates n "
      "JOIN replica_records r ON r.kind='message' AND r.key=n.key "
      "LEFT JOIN read_positions p ON p.chat_id=n.chat_id "
      "WHERE p.chat_id IS NULL OR (json_extract(r.data,'$.created_at'),"
      "json_extract(r.data,'$.id'))>(p.created,p.id)) "
      "FROM replica_meta WHERE key='generation' AND value=?",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, generation, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(q) == SQLITE_ROW) {
      count = sqlite3_column_int(q, 0); ok = 1;
    }
  }
  sqlite3_finalize(q);
  if (ok && mm_sql(s, "DELETE FROM notification_candidates;COMMIT", &e)) return count;
  sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL); return 0;
}
