#define _POSIX_C_SOURCE 200809L
#include "mm_private.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

int mm_device_schema(mm_store *s, mm_error *e)
{
  return mm_sql(s,
    "CREATE TABLE IF NOT EXISTS outbox_errors(id TEXT PRIMARY KEY,code TEXT);"
    "CREATE TABLE IF NOT EXISTS outbox_submitted(id TEXT PRIMARY KEY);"
    "CREATE TABLE IF NOT EXISTS read_positions(chat_id INTEGER PRIMARY KEY,"
    " created TEXT NOT NULL,id INTEGER NOT NULL);"
    "CREATE TABLE IF NOT EXISTS local_pages(chat_id INTEGER,page INTEGER,"
    " id INTEGER,created TEXT,PRIMARY KEY(chat_id,page,id));", e);
}
int mm_save_draft_expected(mm_store *s, long long chat, const char *text,
  const char *generation, mm_error *e)
{
  char *current;
  int ok;
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) return 0;
  current = mm_replica_identity(s);
  ok = current && (!generation || !strcmp(current, generation));
  mm_free(current);
  if (ok) ok = mm_save_draft(s, chat, text, e);
  if (ok) ok = mm_sql(s, "COMMIT", e);
  if (!ok) {
    sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
    mm_error_set(e, 3, "Draft not changed: conversation reset or storage failure. Reopen the conversation.");
  }
  return ok;
}
/* Match Unicode White_Space used by the server. Reject malformed UTF-8 too. */
int mm_text_valid(const char *text)
{
  const unsigned char *p = (const unsigned char *)text;
  int visible = 0;
  if (!text || !*text || strlen(text) > 16384) return 0;
  while (*p) {
    unsigned long cp = *p++;
    unsigned long min = 0;
    int extra = 0;
    if (cp >= 0xc2 && cp <= 0xdf) { cp &= 31; extra = 1; min = 0x80; }
    else if (cp >= 0xe0 && cp <= 0xef) { cp &= 15; extra = 2; min = 0x800; }
    else if (cp >= 0xf0 && cp <= 0xf4) { cp &= 7; extra = 3; min = 0x10000; }
    else if (cp >= 0x80) return 0;
    while (extra--) {
      if ((*p & 0xc0) != 0x80) return 0;
      cp = (cp << 6) | (*p++ & 63);
    }
    if (cp < min || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) return 0;
    if (!(cp == 0x20 || (cp >= 9 && cp <= 13) || cp == 0x85 || cp == 0xa0 ||
        cp == 0x1680 || (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 ||
        cp == 0x2029 || cp == 0x202f || cp == 0x205f || cp == 0x3000)) visible = 1;
  }
  return visible;
}
int mm_note_submission(mm_store *s, const char *id)
{
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (sqlite3_prepare_v2(s->db, "INSERT OR IGNORE INTO outbox_submitted VALUES(?)",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(q) == SQLITE_DONE) ok = sqlite3_changes(s->db) ? 1 : 2;
  }
  sqlite3_finalize(q); return ok;
}
int mm_outbox_failure(mm_store *s, const char *id, int status, int prior, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  int ok = 0;
  const char *state = status == 409 || prior ? "unknown" : "failed";
  const char *reason = status == 409 ? "identity_conflict" :
    (prior ? "prior_submission_outcome_unknown" : "submission_rejected");
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) return 0;
  if (sqlite3_prepare_v2(s->db, "UPDATE outbox SET state=? WHERE id=? AND state='queued'",
      -1, &q, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_text(q, 1, state, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 2, id, -1, SQLITE_TRANSIENT);
  if (sqlite3_step(q) != SQLITE_DONE) goto done;
  sqlite3_finalize(q); q = NULL;
  if (sqlite3_prepare_v2(s->db, "INSERT OR REPLACE INTO outbox_errors VALUES(?,?)",
      -1, &q, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 2, reason, -1, SQLITE_TRANSIENT);
  if (sqlite3_step(q) != SQLITE_DONE) goto done;
  ok = mm_sql(s, "COMMIT", e);
 done:
  sqlite3_finalize(q);
  if (!ok) sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
  return ok;
}
int mm_sync_record(mm_store *s, const char *status, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  int ok = 0;
  cJSON *root = cJSON_Parse(status);
  if (!cJSON_IsObject(root)) { cJSON_Delete(root); return 0; }
  cJSON_Delete(root);
  if (sqlite3_prepare_v2(s->db, "INSERT OR REPLACE INTO replica_meta VALUES('health',?),('last_replica_sync',?)",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, status, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(q, 2, (sqlite3_int64)time(NULL));
    ok = sqlite3_step(q) == SQLITE_DONE;
  }
  sqlite3_finalize(q);
  if (!ok) mm_error_set(e, 3, "Could not persist synchronization status.");
  return ok;
}
static void date_text(long long epoch, char output[32])
{
  time_t value = (time_t)epoch;
  struct tm date;
  strcpy(output, "never");
  if (epoch > 0 && gmtime_r(&value, &date))
    strftime(output, 32, "%Y-%m-%d %H:%M UTC", &date);
}
char *mm_sync_status(mm_store *s)
{
  sqlite3_stmt *q = NULL;
  char text[1024], client[32], upstream[32];
  cJSON *root = NULL, *health;
  long long when = 0, last = 0;
  int pending = 0;
  const char *state, *scan;
  if (sqlite3_prepare_v2(s->db, "SELECT value,COALESCE((SELECT value FROM replica_meta WHERE key='last_replica_sync'),'0'),COALESCE((SELECT value FROM replica_meta WHERE key='replica_pending'),'0') FROM replica_meta WHERE key='health'",
      -1, &q, NULL) == SQLITE_OK && sqlite3_step(q) == SQLITE_ROW) {
    root = cJSON_Parse((const char *)sqlite3_column_text(q, 0));
    when = sqlite3_column_int64(q, 1);
    pending = sqlite3_column_int(q, 2);
  }
  sqlite3_finalize(q);
  health = cJSON_GetObjectItemCaseSensitive(root, "upstream");
  state = mm_json_string(health, "state"); scan = mm_json_string(health, "scan");
  mm_json_id(health, "last_success", &last);
  date_text(when, client); date_text(last, upstream);
  snprintf(text, sizeof(text),
    "Replica contact: %s%s • Messages ingestion (last observed): %s (last success %s) • Import: %s%s%s%s",
    client, pending ? " (download in progress)" : "", state[0] ? state : "not reported", upstream,
    scan[0] ? scan : "coverage unknown",
    mm_json_string(health, "watch_error")[0] ? " • Last live-watch attempt reported an error" : "",
    mm_json_string(health, "error")[0] ? " • Source error: " : "",
    mm_json_string(health, "error"));
  cJSON_Delete(root); return mm_copy(text);
}
