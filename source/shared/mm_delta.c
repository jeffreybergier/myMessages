#include "mm_private.h"
#include <stdio.h>
#include <string.h>

/* Called only inside the replication transaction. Incremental updates touch
 * the affected rows, never rewrite the whole downloaded archive. */
int mm_project_change(mm_store *s, const cJSON *r, mm_error *e)
{
  const char *kind = mm_json_string(r, "kind");
  const char *key = mm_json_string(r, "key");
  const cJSON *data = cJSON_GetObjectItemCaseSensitive(r, "data");
  int deleted = cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(r, "deleted"));
  sqlite3_stmt *q = NULL;
  int ok = 0;
  long long chat = 0, id = 0;
  char tail;
  if (!strcmp(kind, "operation")) {
    const char *state = mm_json_string(data, "state");
    const char *keys[] = {"state", "guid", "id", "generation", "chat", "text"};
    int i;
    if (deleted) return 1; /* app-owned pending operations survive pruning */
    if (strcmp(state,"accepted") && strcmp(state,"sending") &&
        strcmp(state,"sent") && strcmp(state,"delivered") &&
        strcmp(state,"failed") && strcmp(state,"unknown")) return 0;
    if (sqlite3_prepare_v2(s->db, "UPDATE outbox SET state=?,guid=? WHERE "
        "id=? AND generation=? AND chat=? AND text=?", -1, &q, NULL) != SQLITE_OK) return 0;
    for (i = 0; i < 6; i++)
      sqlite3_bind_text(q, i + 1, mm_json_string(data, keys[i]), -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(q) == SQLITE_DONE;
    sqlite3_finalize(q); return ok;
  }
  if (deleted) {
    if (!strcmp(kind, "message")) {
      if (sscanf(key, "%lld:%lld%c", &chat, &id, &tail) != 2 || chat <= 0 || id <= 0) return 0;
      if (sqlite3_prepare_v2(s->db,"DELETE FROM local_media WHERE chat_id=? AND message_id=?",-1,&q,NULL)!=SQLITE_OK) return 0;
      sqlite3_bind_int64(q,1,chat); sqlite3_bind_int64(q,2,id);
      ok=sqlite3_step(q)==SQLITE_DONE; sqlite3_finalize(q);q=NULL;if (!ok) return 0;
      if (sscanf(key, "%lld:%lld%c", &chat, &id, &tail) != 2 || chat <= 0 || id <= 0) return 0;
      if (sqlite3_prepare_v2(s->db, "DELETE FROM messages WHERE chat_id=? AND id=?",
          -1, &q, NULL) != SQLITE_OK) return 0;
      sqlite3_bind_int64(q, 1, chat); sqlite3_bind_int64(q, 2, id);
    } else {
      if (sscanf(key, "%lld%c", &chat, &tail) != 1 || chat <= 0) return 0;
      if (sqlite3_prepare_v2(s->db, "DELETE FROM messages WHERE chat_id=?",
          -1, &q, NULL) != SQLITE_OK) return 0;
      sqlite3_bind_int64(q, 1, chat);
      if (sqlite3_step(q) != SQLITE_DONE) { sqlite3_finalize(q); return 0; }
      sqlite3_finalize(q); q = NULL;
      if (sqlite3_prepare_v2(s->db, "DELETE FROM chats WHERE id=?",
          -1, &q, NULL) != SQLITE_OK) return 0;
      sqlite3_bind_int64(q, 1, chat);
    }
    ok = sqlite3_step(q) == SQLITE_DONE;
    sqlite3_finalize(q); return ok;
  } else {
    cJSON *envelope = cJSON_CreateObject();
    cJSON *array = cJSON_CreateArray(), *copy = cJSON_Duplicate(data, 1);
    char *json;
    if (!envelope || !array || !copy) {
      cJSON_Delete(envelope); cJSON_Delete(array); cJSON_Delete(copy); return 0;
    }
    cJSON_AddItemToArray(array, copy);
    cJSON_AddItemToObject(envelope, !strcmp(kind,"chat") ? "chats" : "messages", array);
    json = cJSON_PrintUnformatted(envelope);
    if (json) {
      if (!strcmp(kind,"chat")) ok = mm_import_chats(s, json, e);
      else if (mm_json_id(data, "chat_id", &chat)) ok = mm_import_messages(s, chat, json, 0, e) && mm_media_project(s, data, e);
    }
    cJSON_free(json); cJSON_Delete(envelope); return ok;
  }
}
