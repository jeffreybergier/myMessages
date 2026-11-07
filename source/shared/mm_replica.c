#include "mm_private.h"
#include <openssl/rand.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Network records are staged separately from the visible replica. Interrupted
 * snapshots never destroy the previously committed UI data or device state. */
int mm_replica_schema(mm_store *s, mm_error *e)
{
  return mm_sql(s,
    "CREATE TABLE IF NOT EXISTS replica_meta(key TEXT PRIMARY KEY,value TEXT);"
    "CREATE TABLE IF NOT EXISTS replica_records(kind TEXT,key TEXT,data TEXT,"
    " PRIMARY KEY(kind,key));"
    "CREATE TABLE IF NOT EXISTS replica_stage(kind TEXT,key TEXT,data TEXT,"
    " PRIMARY KEY(kind,key));"
    "CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY,generation TEXT,"
    " chat TEXT,text TEXT,state TEXT,guid TEXT DEFAULT '');"
    "CREATE TABLE IF NOT EXISTS outbox_retries(original TEXT PRIMARY KEY,retry TEXT NOT NULL);"
    "CREATE TABLE IF NOT EXISTS orphan_drafts(generation TEXT,chat_id INTEGER,"
    " text TEXT,PRIMARY KEY(generation,chat_id));", e) && mm_device_schema(s, e) && mm_media_schema(s, e) &&
    mm_notifications_schema(s, e);
}
static char *meta(mm_store *s, const char *key)
{
  sqlite3_stmt *q = NULL;
  char *v = NULL;
  if (sqlite3_prepare_v2(s->db, "SELECT value FROM replica_meta WHERE key=?",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, key, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(q) == SQLITE_ROW)
      v = mm_copy((const char *)sqlite3_column_text(q, 0));
  }
  sqlite3_finalize(q); return v ? v : mm_copy("");
}
char *mm_replica_identity(mm_store *s)
{
  return meta(s, "generation");
}
int mm_replica_pending(mm_store *s)
{
  char *value = meta(s, "replica_pending");
  int pending = value && !strcmp(value, "1");
  free(value); return pending;
}
static int setmeta(mm_store *s, const char *key, const char *value)
{
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (sqlite3_prepare_v2(s->db,
      "INSERT OR REPLACE INTO replica_meta VALUES(?,?)", -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, key, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(q, 2, value, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(q) == SQLITE_DONE;
  }
  sqlite3_finalize(q); return ok;
}
static int setnumber(mm_store *s, const char *key, long long n)
{
  char text[32]; snprintf(text, sizeof(text), "%lld", n);
  return setmeta(s, key, text);
}
static int hexid(const char *value)
{
  size_t i;
  if (!value || strlen(value) != 32) return 0;
  for (i = 0; i < 32; i++)
    if (!((value[i] >= '0' && value[i] <= '9') ||
          (value[i] >= 'a' && value[i] <= 'f'))) return 0;
  return 1;
}
static int record(mm_store *s, cJSON *r, int staging)
{
  const char *kind = mm_json_string(r, "kind");
  const char *key = mm_json_string(r, "key");
  cJSON *data = cJSON_GetObjectItemCaseSensitive(r, "data");
  int deleted = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(r, "deleted"));
  sqlite3_stmt *q = NULL;
  char *text = NULL, sql[192];
  int ok = 0;
  if ((strcmp(kind, "chat") && strcmp(kind, "message") &&
      strcmp(kind, "operation")) || !key[0] || strlen(key) > 256 ||
      (!deleted && !cJSON_IsObject(data)) || (staging && deleted)) return 0;
  if (!deleted) {
    long long id, chat;
    char expected[80];
    if (!strcmp(kind, "chat") || !strcmp(kind, "message")) {
      if (!mm_json_id(data, "id", &id) || id <= 0) return 0;
      if (!strcmp(kind, "chat")) snprintf(expected, sizeof(expected), "%lld", id);
      else {
        if (!mm_json_id(data, "chat_id", &chat) || chat <= 0) return 0;
        snprintf(expected, sizeof(expected), "%lld:%lld", chat, id);
      }
      if (strcmp(key, expected)) return 0;
    } else if (!hexid(key) || strcmp(key, mm_json_string(data, "id"))) return 0;
    text = cJSON_PrintUnformatted(data);
    if (!text || strlen(text) > 65536) goto done;
  }
  snprintf(sql, sizeof(sql), deleted ?
    "DELETE FROM %s WHERE kind=? AND key=?" :
    "INSERT OR REPLACE INTO %s(kind,key,data) VALUES(?,?,?)",
    staging ? "replica_stage" : "replica_records");
  if (sqlite3_prepare_v2(s->db, sql, -1, &q, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_text(q, 1, kind, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 2, key, -1, SQLITE_TRANSIENT);
  if (!deleted) sqlite3_bind_text(q, 3, text, -1, SQLITE_TRANSIENT);
  ok = sqlite3_step(q) == SQLITE_DONE;
 done:
  sqlite3_finalize(q); cJSON_free(text); return ok;
}
/* App-owned IDs are stable within a server generation; a reset introduces a
 * new generation. Upstream GUIDs remain in the record projection.
 * All derived tables and the saved cursor change in this same transaction. */
static int project(mm_store *s, mm_error *e)
{
  return mm_sql(s,
    "DELETE FROM messages; DELETE FROM chats;"
    "INSERT INTO chats(id,title,updated,unread) SELECT "
    "json_extract(data,'$.id'),"
    "COALESCE(NULLIF(json_extract(data,'$.display_name'),''),"
    "NULLIF(json_extract(data,'$.name'),''),"
    "NULLIF(json_extract(data,'$.identifier'),''),'Unnamed conversation'),"
    "COALESCE(json_extract(data,'$.last_message_at'),''),"
    "COALESCE(json_extract(data,'$.unread_count'),0) "
    "FROM replica_records WHERE kind='chat';"
    "INSERT INTO messages SELECT json_extract(data,'$.chat_id'),"
    "json_extract(data,'$.id'),COALESCE(json_extract(data,'$.guid'),''),"
    "COALESCE(json_extract(data,'$.sender'),''),"
    "COALESCE(NULLIF(json_extract(data,'$.text'),''),'[Attachment]'),"
    "COALESCE(json_extract(data,'$.created_at'),''),"
    "COALESCE(json_extract(data,'$.is_from_me'),0) "
    "FROM replica_records WHERE kind='message';"
    "UPDATE outbox SET state=(SELECT json_extract(r.data,'$.state') "
    "FROM replica_records r WHERE r.kind='operation' AND r.key=outbox.id),"
    "guid=COALESCE((SELECT json_extract(r.data,'$.guid') "
    "FROM replica_records r WHERE r.kind='operation' AND r.key=outbox.id),'') "
    "WHERE EXISTS(SELECT 1 FROM replica_records r WHERE r.kind='operation' "
    "AND r.key=outbox.id AND json_extract(r.data,'$.generation')=outbox.generation "
    "AND json_extract(r.data,'$.chat')=outbox.chat "
    "AND json_extract(r.data,'$.text')=outbox.text);", e);
}
int mm_replica_apply(mm_store *s, const char *json, int snapshot, mm_error *e)
{
  cJSON *root = cJSON_ParseWithOpts(json, NULL, 1), *items, *r;
  const char *generation = mm_json_string(root, "generation");
  const char *token = mm_json_string(root, "token");
  char *old = meta(s, "generation"), *saved = meta(s, "cursor");
  char *stage = meta(s, "snapshot"), *stageGen = meta(s, "stage_generation");
  char *stageOffset = meta(s, "offset"), *stageCursor = meta(s, "stage_cursor");
  char *stageTime = meta(s, "stage_time");
  long long cursor, offset = 0, last = 0;
  int ok = 0, begun = 0, more;
  if (!old || !saved || !stage || !stageGen || !stageOffset || !stageCursor || !stageTime) goto done;
  last = strtoll(saved, NULL, 10);
  items = cJSON_GetObjectItemCaseSensitive(root, snapshot ? "records" : "changes");
  if (!hexid(generation) || !mm_json_id(root, "cursor", &cursor) ||
      !cJSON_IsBool(cJSON_GetObjectItemCaseSensitive(root, "has_more")) ||
      !cJSON_IsArray(items) || cJSON_GetArraySize(items) > 100) goto done;
  more = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root, "has_more"));
  if (snapshot) {
    if (!hexid(token) || !mm_json_id(root, "offset", &offset)) goto done;
    if (stage[0] && (strcmp(stage, token) || strcmp(stageGen, generation) ||
        (stageTime[0] && strcmp(stageTime, mm_json_string(root, "server_time"))) ||
        cursor != strtoll(stageCursor, NULL, 10))) goto done;
    if (stage[0] && offset == strtoll(stageOffset, NULL, 10)) { ok = 1; goto done; }
    if (offset != strtoll(stageOffset, NULL, 10) + cJSON_GetArraySize(items) ||
        (more && !cJSON_GetArraySize(items))) goto done;
  } else {
    if (strcmp(old, generation)) goto done;
    if (cursor <= last) { ok = 1; goto done; }
  }
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) goto done;
  begun = 1;
  cJSON_ArrayForEach(r, items) {
    if (!snapshot) {
      long long seq;
      if (!mm_json_id(r, "seq", &seq) || seq != last + 1 || seq > cursor) goto done;
      last = seq;
    }
    if (!strcmp(mm_json_string(r, "kind"), "operation") &&
        !cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(r, "deleted")) &&
        strcmp(mm_json_string(cJSON_GetObjectItemCaseSensitive(r, "data"), "generation"), generation)) goto done;
    if ((!snapshot && !mm_notifications_observe(s, r)) ||
        !record(s, r, snapshot) || (!snapshot && !mm_project_change(s, r, e))) goto done;
  }
  if (snapshot) {
    if (!setmeta(s, "snapshot", token) || !setmeta(s, "stage_generation", generation) ||
        !setmeta(s, "stage_time", mm_json_string(root, "server_time")) ||
        !setnumber(s, "stage_cursor", cursor) || !setnumber(s, "offset", offset)) goto done;
    if (!more) {
      if (strcmp(old, generation)) {
        /* Preserve, but never attach old drafts to reused conversation IDs. */
        if (!mm_sql(s,
          "INSERT OR REPLACE INTO orphan_drafts SELECT "
          "COALESCE((SELECT value FROM replica_meta WHERE key='generation'),'legacy'),chat_id,text FROM drafts;"
          "DELETE FROM drafts; DELETE FROM read_positions; DELETE FROM local_pages; "
          "UPDATE outbox SET state='unknown' WHERE state IN ('queued','accepted','sending');", e)) goto done;
      }
      if (!mm_notifications_reset(s, mm_json_string(root, "server_time"), e)) goto done;
      if (!mm_sql(s, "DELETE FROM replica_records;"
          "INSERT INTO replica_records SELECT * FROM replica_stage;"
          "DELETE FROM replica_stage;", e) || !project(s, e) || !mm_media_rebuild(s, e) ||
          !setmeta(s, "generation", generation) || !setnumber(s, "cursor", cursor) ||
          !setmeta(s, "snapshot", "") || !setmeta(s, "offset", "0")) goto done;
    }
  } else {
    if (last != cursor || (more && !cJSON_GetArraySize(items)) ||
        !setnumber(s, "cursor", cursor)) goto done;
  }
  if (!setmeta(s, "replica_pending", more ? "1" : "0")) goto done;
  ok = mm_sql(s, "COMMIT", e);
 done:
  if (!ok && begun) sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
  if (!ok) mm_error_set(e, 3, "Invalid replication batch; previous cache and cursor retained.");
  free(old); free(saved); free(stage); free(stageGen); free(stageOffset); free(stageCursor); free(stageTime);
  cJSON_Delete(root); return ok;
}
static int reset_stage(mm_store *s, mm_error *e)
{
  return mm_sql(s, "BEGIN IMMEDIATE; DELETE FROM replica_stage;"
    "DELETE FROM replica_meta WHERE key IN ('snapshot','offset','stage_cursor','stage_generation','stage_time');"
    "COMMIT;", e);
}
int mm_replica_sync(mm_store *s, const mm_connection *c, mm_error *e)
{
  int pass;
  for (pass = 0; pass < 8; pass++) {
    char *generation = meta(s, "generation"), *cursor = meta(s, "cursor");
    char *token = meta(s, "snapshot"), *offset = meta(s, "offset");
    char path[256], *json;
    cJSON *root;
    int snapshot, more, ok;
    if (!generation || !cursor || !token || !offset) {
      free(generation); free(cursor); free(token); free(offset);
      mm_error_set(e, 3, "Not enough memory for replication."); return 0;
    }
    snapshot = !generation[0] || token[0];
    if (snapshot) snprintf(path, sizeof(path), "/v2/snapshot?token=%s&offset=%s", token, offset[0] ? offset : "0");
    else snprintf(path, sizeof(path), "/v2/sync?generation=%s&cursor=%s&wait=0", generation, cursor[0] ? cursor : "0");
    free(generation); free(cursor); free(token); free(offset);
    json = mm_http_get(c, path, e);
    if (!json) {
      if (e && e->code == 410) {
        if (!reset_stage(s, e)) return 0;
        /* A fresh snapshot is requested explicitly without deleting the old
         * generation, needed for safe draft/outbox handling at final commit. */
        json = mm_http_get(c, "/v2/snapshot", e);
        if (!json) return 0;
        snapshot = 1;
      } else return 0;
    }
    root = cJSON_ParseWithOpts(json, NULL, 1);
    more = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root, "has_more"));
    cJSON_Delete(root);
    ok = mm_replica_apply(s, json, snapshot, e); free(json);
    if (!ok) return 0;
    if (!snapshot && !more) return 1;
  }
  return 1;
}
char *mm_outbox_enqueue(mm_store *s, long long chat_id, const char *text, mm_error *e)
{
  return mm_outbox_enqueue_expected(s, chat_id, text, NULL, e);
}
char *mm_outbox_enqueue_expected(mm_store *s, long long chat_id,
  const char *text, const char *expected, mm_error *e)
{
  unsigned char bytes[16]; char id[33]; size_t i;
  char *generation = NULL, *chat = NULL;
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) return NULL;
  generation = meta(s, "generation");
  if (expected && (!generation || strcmp(generation, expected))) goto done;
  if (!hexid(generation) || !mm_text_valid(text) ||
      RAND_bytes(bytes, sizeof(bytes)) != 1) goto done;
  bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
  for (i = 0; i < 16; i++) snprintf(id + i * 2, 3, "%02x", bytes[i]);
  if (sqlite3_prepare_v2(s->db, "SELECT json_extract(data,'$.guid') FROM replica_records "
      "WHERE kind='chat' AND json_extract(data,'$.id')=?", -1, &q, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_int64(q, 1, chat_id);
  if (sqlite3_step(q) == SQLITE_ROW && sqlite3_column_type(q, 0) == SQLITE_TEXT)
    chat = mm_copy((const char *)sqlite3_column_text(q, 0));
  sqlite3_finalize(q); q = NULL;
  if (!chat || strncmp(chat, "iMessage;", 9)) goto done;
  if (sqlite3_prepare_v2(s->db, "INSERT INTO outbox(id,generation,chat,text,state) VALUES(?,?,?,?,'queued')",
      -1, &q, NULL) != SQLITE_OK) goto rollback;
  sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 2, generation, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 3, chat, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(q, 4, text, -1, SQLITE_TRANSIENT);
  if (sqlite3_step(q) != SQLITE_DONE) goto rollback;
  sqlite3_finalize(q); q = NULL;
  if (sqlite3_prepare_v2(s->db, "DELETE FROM drafts WHERE chat_id=?", -1, &q, NULL) != SQLITE_OK) goto rollback;
  sqlite3_bind_int64(q, 1, chat_id);
  if (sqlite3_step(q) != SQLITE_DONE) goto rollback;
  sqlite3_finalize(q); q = NULL;
  ok = mm_sql(s, "COMMIT", e);
 rollback:
 done:
  if (!ok) sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
  sqlite3_finalize(q); free(generation); free(chat);
  if (!ok) mm_error_set(e, 3, "Cannot queue: sync an iMessage conversation first (text limit 16 KB).");
  return ok ? mm_copy(id) : NULL;
}
/* Submission retries reuse the exact UUID and immutable content. A lost HTTP
 * response is safe to resubmit; an uncertain UPSTREAM send is never resubmitted
 * as a new operation by this worker. Limit work per pass. */
int mm_outbox_sync(mm_store *s, const mm_connection *c, mm_error *e)
{
  int pass;
  char *generation = meta(s, "generation");
  mm_error_set(e, 3, "Outbox response was invalid; queued operation retained.");
  if (!generation) return 0;
  for (pass = 0; pass < 4; pass++) {
    sqlite3_stmt *q = NULL;
    cJSON *request = NULL, *response = NULL;
    char *body = NULL, *json = NULL, *id = NULL;
    int ok = 0, found = 0, attempt = 0;
    if (sqlite3_prepare_v2(s->db, "SELECT id,generation,chat,text FROM outbox "
        "WHERE state='queued' AND generation=? ORDER BY rowid LIMIT 1", -1, &q, NULL) != SQLITE_OK) goto done;
    sqlite3_bind_text(q, 1, generation, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(q) == SQLITE_ROW) {
      const char *keys[] = {"id", "generation", "chat", "text"}; int k;
      found = 1; request = cJSON_CreateObject();
      for (k = 0; k < 4; k++)
        cJSON_AddStringToObject(request, keys[k], (const char *)sqlite3_column_text(q, k));
      id = mm_copy((const char *)sqlite3_column_text(q, 0));
    }
    sqlite3_finalize(q); q = NULL;
    if (!found) { ok = 1; goto done; }
    body = cJSON_PrintUnformatted(request);
    if (!body || !id) goto done;
    attempt = mm_note_submission(s, id);
    if (!attempt) goto done;
    json = mm_http_request(c, "/v2/operations", body, e);
    if (!json) {
      if (e && (e->code == 400 || e->code == 409 || e->code == 413 || e->code == 422))
        ok = mm_outbox_failure(s, id, e->code, attempt > 1, e);
      goto done;
    }
    response = cJSON_ParseWithOpts(json, NULL, 1);
    if ((strcmp(mm_json_string(response,"state"),"accepted") &&
         strcmp(mm_json_string(response,"state"),"sending") &&
         strcmp(mm_json_string(response,"state"),"sent") &&
         strcmp(mm_json_string(response,"state"),"delivered") &&
         strcmp(mm_json_string(response,"state"),"failed") &&
         strcmp(mm_json_string(response,"state"),"unknown")) ||
        !id || strcmp(id, mm_json_string(response, "id")) ||
        strcmp(generation, mm_json_string(response, "generation")) ||
        strcmp(mm_json_string(request,"chat"), mm_json_string(response,"chat")) ||
        strcmp(mm_json_string(request,"text"), mm_json_string(response,"text"))) goto done;
    if (sqlite3_prepare_v2(s->db, "UPDATE outbox SET state=?,guid=? WHERE id=?", -1, &q, NULL) != SQLITE_OK) goto done;
    sqlite3_bind_text(q, 1, mm_json_string(response, "state"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(q, 2, mm_json_string(response, "guid"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(q, 3, id, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(q) == SQLITE_DONE;
 done:
    sqlite3_finalize(q); cJSON_Delete(request); cJSON_Delete(response);
    cJSON_free(body); free(json); free(id);
    if (!ok || !found) { free(generation); return ok; }
  }
  free(generation); return 1;
}
char *mm_outbox_summary(mm_store *s)
{
  sqlite3_stmt *q = NULL;
  char result[256] = "Outbox empty";
  if (sqlite3_prepare_v2(s->db, "SELECT state,count(*) FROM outbox GROUP BY state ORDER BY state",
      -1, &q, NULL) == SQLITE_OK) {
    size_t used = 0;
    while (sqlite3_step(q) == SQLITE_ROW && used < sizeof(result) - 1) {
      int n = snprintf(result + used, sizeof(result) - used, "%s%s: %d",
        used ? " | " : "Outbox: ", sqlite3_column_text(q, 0), sqlite3_column_int(q, 1));
      if (n < 0 || (size_t)n >= sizeof(result) - used) break;
      used += (size_t)n;
    }
  }
  sqlite3_finalize(q); return mm_copy(result);
}
