#include "mm_private.h"
#include <ai_query.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

char *mm_copy(const char *value)
{
  size_t length = strlen(value ? value : "");
  char *copy = malloc(length + 1);
  if (copy) memcpy(copy, value ? value : "", length + 1);
  return copy;
}
const char *mm_json_string(const cJSON *object, const char *key)
{
  const cJSON *value = cJSON_GetObjectItemCaseSensitive(object, key);
  return cJSON_IsString(value) && value->valuestring ? value->valuestring : "";
}
int mm_json_id(const cJSON *object, const char *key, long long *value)
{
  const cJSON *item = cJSON_GetObjectItemCaseSensitive(object, key);
  if (!cJSON_IsNumber(item) || item->valuedouble < 0 ||
      item->valuedouble > 9007199254740991.0) return 0;
  *value = (long long)item->valuedouble;
  return (double)*value == item->valuedouble;
}
int mm_sql(mm_store *store, const char *sql, mm_error *error)
{
  if (sqlite3_exec(store->db, sql, NULL, NULL, NULL) == SQLITE_OK) return 1;
  mm_error_set(error, 3, "Could not update the local cache. Check disk space and permissions.");
  return 0;
}
mm_store *mm_store_open(const char *path, mm_error *error)
{
  mm_store *store = calloc(1, sizeof(*store));
  if (!store) { mm_error_set(error, 3, "Not enough memory."); return NULL; }
  if (sqlite3_open(path, &store->db) != SQLITE_OK) goto failed;
  if (chmod(path, S_IRUSR | S_IWUSR) != 0) goto failed;
  sqlite3_busy_timeout(store->db, 2000);
  if (!mm_sql(store,
    "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;"
    "CREATE TABLE IF NOT EXISTS chats("
    " id INTEGER PRIMARY KEY,title TEXT NOT NULL,updated TEXT NOT NULL,"
    " unread INTEGER NOT NULL DEFAULT 0,cursor INTEGER NOT NULL DEFAULT 0);"
    "CREATE INDEX IF NOT EXISTS chats_order ON chats(updated DESC,id DESC);"
    "CREATE TABLE IF NOT EXISTS messages("
    " chat_id INTEGER NOT NULL REFERENCES chats(id),id INTEGER NOT NULL,"
    " guid TEXT NOT NULL,sender TEXT NOT NULL,text TEXT NOT NULL,"
    " created TEXT NOT NULL,outgoing INTEGER NOT NULL,PRIMARY KEY(chat_id,id));"
    "CREATE INDEX IF NOT EXISTS messages_order ON messages(chat_id,created DESC,id DESC);"
    "CREATE TABLE IF NOT EXISTS drafts(chat_id INTEGER PRIMARY KEY,text TEXT NOT NULL);"
    "PRAGMA user_version=1;", error)) goto failed;
  if (!mm_replica_schema(store, error)) goto failed;
  return store;
 failed:
  mm_error_set(error, 3, "Cannot open the local message cache.");
  mm_store_close(store); return NULL;
}
void mm_store_close(mm_store *store)
{
  if (store) { if (store->db) sqlite3_close(store->db); free(store); }
}

int mm_import_chats(mm_store *store, const char *json, mm_error *error)
{
  cJSON *root = cJSON_ParseWithOpts(json, NULL, 1);
  cJSON *array = cJSON_GetObjectItemCaseSensitive(root, "chats"), *item;
  sqlite3_stmt *statement = NULL;
  int ok = 0, started = 0;
  if (!cJSON_IsArray(array) || cJSON_GetArraySize(array) > 1000) goto done;
  started = sqlite3_get_autocommit(store->db);
  if (started && !mm_sql(store, "BEGIN IMMEDIATE", error)) goto done;
  if (sqlite3_prepare_v2(store->db,
    "INSERT INTO chats(id,title,updated,unread) VALUES(?,?,?,?) "
    "ON CONFLICT(id) DO UPDATE SET title=excluded.title,updated=excluded.updated,unread=excluded.unread",
    -1, &statement, NULL) != SQLITE_OK) goto done;
  cJSON_ArrayForEach(item, array) {
    long long id;
    const char *title = mm_json_string(item, "display_name");
    cJSON *unread = cJSON_GetObjectItemCaseSensitive(item, "unread_count");
    if (!mm_json_id(item, "id", &id) || id <= 0) goto done;
    if (!title[0]) title = mm_json_string(item, "name");
    if (!title[0]) title = mm_json_string(item, "contact_name");
    if (!title[0]) title = mm_json_string(item, "identifier");
    if (!title[0]) title = "Unnamed conversation";
    sqlite3_bind_int64(statement, 1, id);
    sqlite3_bind_text(statement, 2, title, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 3, mm_json_string(item, "last_message_at"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(statement, 4, cJSON_IsNumber(unread) && unread->valueint > 0 ? unread->valueint : 0);
    if (sqlite3_step(statement) != SQLITE_DONE) goto done;
    sqlite3_reset(statement); sqlite3_clear_bindings(statement);
  }
  sqlite3_finalize(statement); statement = NULL;
  ok = !started || mm_sql(store, "COMMIT", error);
 done:
  if (statement) sqlite3_finalize(statement);
  if (started && !ok) sqlite3_exec(store->db, "ROLLBACK", NULL, NULL, NULL);
  cJSON_Delete(root);
  if (!ok) mm_error_set(error, 3, "Invalid chat data or local cache write failure.");
  return ok;
}
long long mm_cursor(mm_store *store, long long chat_id)
{
  sqlite3_stmt *statement = NULL;
  long long value = 0;
  if (sqlite3_prepare_v2(store->db, "SELECT cursor FROM chats WHERE id=?", -1, &statement, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(statement, 1, chat_id);
    if (sqlite3_step(statement) == SQLITE_ROW) value = sqlite3_column_int64(statement, 0);
  }
  sqlite3_finalize(statement); return value;
}
int mm_import_messages(mm_store *store, long long chat_id, const char *json,
                        int source_page, mm_error *error)
{
  cJSON *root = cJSON_ParseWithOpts(json, NULL, 1);
  cJSON *array = cJSON_GetObjectItemCaseSensitive(root, "messages"), *item;
  sqlite3_stmt *statement = NULL;
  long long next = 0, last = mm_cursor(store, chat_id);
  int ok = 0, started = 0;
  if (chat_id <= 0 || !cJSON_IsArray(array) || cJSON_GetArraySize(array) > 1000) goto done;
  if (source_page && (!mm_json_id(root, "next_rowid", &next) || next < last ||
      !cJSON_IsBool(cJSON_GetObjectItemCaseSensitive(root, "has_more")))) goto done;
  started = sqlite3_get_autocommit(store->db);
  if (started && !mm_sql(store, "BEGIN IMMEDIATE", error)) goto done;
  if (sqlite3_prepare_v2(store->db,
    "INSERT INTO messages(chat_id,id,guid,sender,text,created,outgoing) VALUES(?,?,?,?,?,?,?) "
    "ON CONFLICT(chat_id,id) DO UPDATE SET guid=excluded.guid,sender=excluded.sender,"
    "text=excluded.text,created=excluded.created,outgoing=excluded.outgoing",
    -1, &statement, NULL) != SQLITE_OK) goto done;
  cJSON_ArrayForEach(item, array) {
    long long id, source_chat;
    const char *text = mm_json_string(item, "text");
    if (!mm_json_id(item, "id", &id) || id <= 0 ||
        !mm_json_id(item, "chat_id", &source_chat) || source_chat != chat_id) goto done;
    if (source_page && (id <= last || id > next)) goto done;
    if (source_page) last = id;
    if (!text[0] || !strcmp(text, "\xef\xbf\xbc")) text = "[Attachment — preview not available in v0.1]";
    sqlite3_bind_int64(statement, 1, chat_id);
    sqlite3_bind_int64(statement, 2, id);
    sqlite3_bind_text(statement, 3, mm_json_string(item, "guid"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 4, mm_json_string(item, "sender"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 5, text, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(statement, 6, mm_json_string(item, "created_at"), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(statement, 7, cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(item, "is_from_me")));
    if (sqlite3_step(statement) != SQLITE_DONE) goto done;
    sqlite3_reset(statement); sqlite3_clear_bindings(statement);
  }
  sqlite3_finalize(statement); statement = NULL;
  if (source_page) {
    if (sqlite3_prepare_v2(store->db, "UPDATE chats SET cursor=? WHERE id=?", -1, &statement, NULL) != SQLITE_OK) goto done;
    sqlite3_bind_int64(statement, 1, next); sqlite3_bind_int64(statement, 2, chat_id);
    if (sqlite3_step(statement) != SQLITE_DONE || sqlite3_changes(store->db) != 1) goto done;
    sqlite3_finalize(statement); statement = NULL;
  }
  ok = !started || mm_sql(store, "COMMIT", error);
 done:
  if (statement) sqlite3_finalize(statement);
  if (started && !ok) sqlite3_exec(store->db, "ROLLBACK", NULL, NULL, NULL);
  cJSON_Delete(root);
  if (!ok) mm_error_set(error, 3, "Invalid history page. The previous sync checkpoint was retained.");
  return ok;
}
long long mm_message_count(mm_store *store, long long chat_id)
{
  sqlite3_stmt *statement = NULL;
  long long count = 0;
  if (sqlite3_prepare_v2(store->db, "SELECT count(*) FROM messages WHERE chat_id=?", -1, &statement, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(statement, 1, chat_id);
    if (sqlite3_step(statement) == SQLITE_ROW) count = sqlite3_column_int64(statement, 0);
  }
  sqlite3_finalize(statement); return count;
}
char *mm_draft(mm_store *store, long long chat_id)
{
  sqlite3_stmt *statement = NULL;
  char *text = NULL;
  if (sqlite3_prepare_v2(store->db, "SELECT text FROM drafts WHERE chat_id=?", -1, &statement, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(statement, 1, chat_id);
    if (sqlite3_step(statement) == SQLITE_ROW) text = mm_copy((const char *)sqlite3_column_text(statement, 0));
  }
  sqlite3_finalize(statement); return text ? text : mm_copy("");
}
int mm_save_draft(mm_store *store, long long chat_id, const char *text, mm_error *error)
{
  sqlite3_stmt *statement = NULL;
  int ok = 0;
  if (chat_id <= 0 || !text || strlen(text) > 65536) goto done;
  if (sqlite3_prepare_v2(store->db, "INSERT OR REPLACE INTO drafts(chat_id,text) VALUES(?,?)", -1, &statement, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_int64(statement, 1, chat_id);
  sqlite3_bind_text(statement, 2, text, -1, SQLITE_TRANSIENT);
  ok = sqlite3_step(statement) == SQLITE_DONE;
 done:
  sqlite3_finalize(statement);
  if (!ok) mm_error_set(error, 3, "The draft could not be saved (maximum 64 KB).");
  return ok;
}
int mm_seed(mm_store *store, const char *json, mm_error *error)
{
  cJSON *root = cJSON_ParseWithOpts(json, NULL, 1);
  cJSON *histories = cJSON_GetObjectItemCaseSensitive(root, "histories"), *item;
  int ok = cJSON_IsArray(histories) && mm_import_chats(store, json, error);
  cJSON_ArrayForEach(item, histories) {
    long long chat_id;
    char *page;
    if (!ok) break;
    if (!mm_json_id(item, "chat_id", &chat_id)) { ok = 0; break; }
    page = cJSON_PrintUnformatted(item);
    ok = page && mm_import_messages(store, chat_id, page, 0, error);
    cJSON_free(page);
  }
  cJSON_Delete(root); return ok;
}

int mm_sync(mm_store *store, const mm_connection *connection,
            long long chat_id, mm_error *error)
{
  char *json, path[192];
  cJSON *root;
  int ok, page;
  json = mm_http_get(connection, "/v2/status", error);
  if (json) {
    int sending;
    root = cJSON_ParseWithOpts(json, NULL, 1);
    sending = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root, "sending_enabled"));
    if (!mm_notifications_clock(store, mm_json_string(root, "server_time"), 0)) {
      cJSON_Delete(root); free(json);
      mm_error_set(error, 3, "Cannot update the notification baseline."); return 0;
    }
    cJSON_Delete(root);
    ok = mm_replica_sync(store, connection, error);
    if (ok) ok = mm_sync_record(store, json, error);
    if (ok) {
      char *identity = mm_replica_identity(store);
      root = cJSON_ParseWithOpts(json, NULL, 1);
      if (!identity || strcmp(identity, mm_json_string(root, "generation"))) {
        mm_free(identity); cJSON_Delete(root); free(json); return 1;
      }
      mm_free(identity); cJSON_Delete(root);
    }
    free(json);
    if (!ok) return 0;
    if (sending && !mm_outbox_sync(store, connection, error)) return 0;
    return mm_media_sync(store, connection, error);
  }
  if (!error || error->code != 404) return 0;
  {
    sqlite3_stmt *query = NULL;
    int legacy = 0;
    if (sqlite3_prepare_v2(store->db, "SELECT count(*) FROM replica_meta WHERE key='generation' AND value!=''",
        -1, &query, NULL) == SQLITE_OK && sqlite3_step(query) == SQLITE_ROW)
      legacy = sqlite3_column_int(query, 0) == 0;
    sqlite3_finalize(query);
    if (!legacy) {
      mm_error_set(error, 2, "This cache requires the durable sync server; refusing a legacy protocol downgrade.");
      return 0;
    }
  }
  json = mm_http_get(connection, "/v1/status", error);
  if (!json) return 0;
  root = cJSON_ParseWithOpts(json, NULL, 1); free(json);
  ok = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root, "database_ready"));
  cJSON_Delete(root);
  if (!ok) { mm_error_set(error, 2, "The server is not ready to read Messages."); return 0; }
  json = mm_http_get(connection, "/v1/chats?limit=100", error);
  if (!json) return 0;
  ok = mm_import_chats(store, json, error); free(json);
  if (!ok || chat_id <= 0) return ok;
  snprintf(path, sizeof(path), "/v1/chats/%lld/messages?limit=100", chat_id);
  json = mm_http_get(connection, path, error);
  if (!json) return 0;
  ok = mm_import_messages(store, chat_id, json, 0, error); free(json);
  if (!ok) return 0;
  /* Seed recent history first, then backfill in bounded batches. The source
   * cursor is independent of the newest cached row, so older rows are not lost. */
  for (page = 0; page < 4; page++) {
    int more;
    long long before = mm_cursor(store, chat_id);
    snprintf(path, sizeof(path), "/v1/messages/after?since_rowid=%lld&chat_id=%lld&limit=100", before, chat_id);
    json = mm_http_get(connection, path, error);
    if (!json) return 0;
    root = cJSON_ParseWithOpts(json, NULL, 1);
    more = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(root, "has_more"));
    cJSON_Delete(root);
    ok = mm_import_messages(store, chat_id, json, 1, error); free(json);
    if (!ok) return 0;
    if (!more) break;
    if (mm_cursor(store, chat_id) <= before) {
      mm_error_set(error, 2, "The server returned a non-advancing history cursor."); return 0;
    }
  }
  return 1;
}

struct mm_rows { ai_query_snapshot *snapshot; size_t count; char *filter; };
mm_rows *mm_rows_open(const char *path, const char *filter, mm_error *error)
{
  mm_rows *rows = calloc(1, sizeof(*rows));
  sqlite3_stmt *statement = NULL;
  size_t length = strlen(filter ? filter : "");
  if (!rows) goto failed;
  if (length > 1024) goto failed;
  rows->filter = malloc(length + 3);
  if (!rows->filter) goto failed;
  snprintf(rows->filter, length + 3, "%%%s%%", filter ? filter : "");
  if (ai_query_snapshot_open(path, &rows->snapshot) != SQLITE_OK) goto failed;
  if (ai_query_snapshot_prepare(rows->snapshot, "SELECT count(*) FROM chats WHERE title LIKE ?", &statement) != SQLITE_OK) goto failed;
  sqlite3_bind_text(statement, 1, rows->filter, -1, SQLITE_TRANSIENT);
  if (sqlite3_step(statement) != SQLITE_ROW) goto failed;
  rows->count = (size_t)sqlite3_column_int64(statement, 0);
  ai_query_snapshot_return(rows->snapshot, statement);
  return rows;
 failed:
  if (statement && rows && rows->snapshot) ai_query_snapshot_return(rows->snapshot, statement);
  mm_rows_close(rows);
  mm_error_set(error, 3, "Could not read the local conversation list."); return NULL;
}
void mm_rows_close(mm_rows *rows)
{
  if (rows) { ai_query_snapshot_close(rows->snapshot); free(rows->filter); free(rows); }
}
size_t mm_rows_count(mm_rows *rows) { return rows ? rows->count : 0; }
void mm_chats_free(mm_chat *chats, size_t count)
{
  size_t i;
  if (!chats) return;
  for (i = 0; i < count; i++) { free(chats[i].title); free(chats[i].preview); free(chats[i].updated); }
  free(chats);
}
mm_chat *mm_rows_page(mm_rows *rows, size_t offset, size_t limit,
                      size_t *count, mm_error *error)
{
  sqlite3_stmt *statement = NULL;
  mm_chat *items = NULL;
  size_t used = 0;
  int result = SQLITE_ERROR;
  *count = 0;
  if (!rows || !limit || limit > 32 || offset > rows->count) goto failed;
  items = calloc(limit, sizeof(*items));
  if (!items) goto failed;
  if (ai_query_snapshot_prepare(rows->snapshot,
    "SELECT id,title,updated,CASE WHEN EXISTS(SELECT 1 FROM read_positions WHERE chat_id=c.id) "
    "THEN (SELECT count(*) FROM messages m JOIN read_positions p ON p.chat_id=m.chat_id "
    "WHERE m.chat_id=c.id AND m.outgoing=0 AND (m.created,m.id)>(p.created,p.id)) ELSE unread END,"
    "COALESCE((SELECT substr(text,1,180) FROM messages m WHERE m.chat_id=c.id "
    "ORDER BY created DESC,id DESC LIMIT 1),'Open to download messages') FROM chats c "
    "WHERE title LIKE ? ORDER BY updated DESC,id DESC LIMIT ? OFFSET ?", &statement) != SQLITE_OK) goto failed;
  sqlite3_bind_text(statement, 1, rows->filter, -1, SQLITE_TRANSIENT);
  sqlite3_bind_int64(statement, 2, (sqlite3_int64)limit);
  sqlite3_bind_int64(statement, 3, (sqlite3_int64)offset);
  while ((result = sqlite3_step(statement)) == SQLITE_ROW && used < limit) {
    mm_chat *item = &items[used++];
    item->id = sqlite3_column_int64(statement, 0);
    item->title = mm_copy((const char *)sqlite3_column_text(statement, 1));
    item->updated = mm_copy((const char *)sqlite3_column_text(statement, 2));
    item->unread = sqlite3_column_int(statement, 3);
    item->preview = mm_copy((const char *)sqlite3_column_text(statement, 4));
    if (!item->title || !item->preview || !item->updated) goto failed;
  }
  if (result != SQLITE_DONE) goto failed;
  ai_query_snapshot_return(rows->snapshot, statement);
  *count = used; return items;
 failed:
  if (statement) ai_query_snapshot_return(rows->snapshot, statement);
  mm_chats_free(items, used);
  mm_error_set(error, 3, "Could not read a local conversation page."); return NULL;
}
long long mm_rows_index(mm_rows *rows, long long chat_id)
{
  sqlite3_stmt *statement = NULL;
  long long index = -1;
  if (ai_query_snapshot_prepare(rows->snapshot,
    "SELECT count(*) FROM chats WHERE title LIKE ? AND (updated > (SELECT updated FROM chats WHERE id=?) "
    "OR (updated=(SELECT updated FROM chats WHERE id=?) AND id>?)) "
    "HAVING EXISTS(SELECT 1 FROM chats WHERE id=? AND title LIKE ?)", &statement) != SQLITE_OK) return -1;
  sqlite3_bind_text(statement, 1, rows->filter, -1, SQLITE_TRANSIENT);
  sqlite3_bind_int64(statement, 2, chat_id); sqlite3_bind_int64(statement, 3, chat_id);
  sqlite3_bind_int64(statement, 4, chat_id); sqlite3_bind_int64(statement, 5, chat_id);
  sqlite3_bind_text(statement, 6, rows->filter, -1, SQLITE_TRANSIENT);
  if (sqlite3_step(statement) == SQLITE_ROW) index = sqlite3_column_int64(statement, 0);
  ai_query_snapshot_return(rows->snapshot, statement); return index;
}
