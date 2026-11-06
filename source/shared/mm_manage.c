#include "mm_private.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Bounded, device-owned management pages. IDs are opaque to native UI. */
char *mm_manage_list(mm_store *s, const char *section, size_t offset, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  cJSON *array = cJSON_CreateArray();
  const char *sql = NULL;
  char *result = NULL;
  int rc = SQLITE_DONE;
  if (!strcmp(section, "outbox")) sql =
    "SELECT o.id,o.chat,o.state,o.text || char(10) || 'Operation: ' || o.id || "
    "char(10) || 'Server generation: ' || o.generation || char(10) || "
    "COALESCE((SELECT code FROM outbox_errors WHERE id=o.id),'') FROM outbox o ORDER BY rowid DESC LIMIT 50 OFFSET ?";
  else if (!strcmp(section, "drafts")) sql =
    "SELECT generation || ':' || chat_id,'Recovered draft from chat ' || chat_id,"
    "'quarantined',text FROM orphan_drafts ORDER BY generation,chat_id LIMIT 50 OFFSET ?";
  else if (!strcmp(section, "coverage")) sql =
    "SELECT CAST(c.id AS TEXT),c.title,'downloaded subset',"
    "'Downloaded messages: ' || (SELECT count(*) FROM messages WHERE chat_id=c.id) || char(10) || "
    "'Earliest cached: ' || COALESCE((SELECT MIN(created) FROM messages WHERE chat_id=c.id),'none') || char(10) || "
    "'Latest cached: ' || COALESCE((SELECT MAX(created) FROM messages WHERE chat_id=c.id),'none') || char(10) || "
    "'Local read position: ' || COALESCE((SELECT created FROM read_positions WHERE chat_id=c.id),'not opened') || char(10) || "
    "'Participants: ' || COALESCE((SELECT json_extract(data,'$.participants') FROM replica_records WHERE kind='chat' AND key=CAST(c.id AS TEXT)),'not reported') || char(10) || "
    "'These bounds do not prove continuous or complete upstream history. Apple read receipts are unchanged.' "
    "FROM chats c ORDER BY updated DESC,id DESC LIMIT 50 OFFSET ?";
  else if (!strcmp(section, "media")) {
    cJSON_Delete(array);
    return mm_media_list(s, offset, e);
  }
  if (!sql || !array || offset > 100000000 ||
      sqlite3_prepare_v2(s->db, sql, -1, &q, NULL) != SQLITE_OK) goto done;
  sqlite3_bind_int64(q, 1, (sqlite3_int64)offset);
  while ((rc = sqlite3_step(q)) == SQLITE_ROW) {
    cJSON *item = cJSON_CreateObject();
    const char *keys[] = {"id", "title", "state", "detail"};
    int k;
    if (!item) goto done;
    for (k = 0; k < 4; k++) {
      const char *text = (const char *)sqlite3_column_text(q, k);
      cJSON_AddStringToObject(item, keys[k], text ? text : "");
    }
    cJSON_AddItemToArray(array, item);
  }
  if (rc == SQLITE_DONE) result = cJSON_PrintUnformatted(array);
 done:
  sqlite3_finalize(q); cJSON_Delete(array);
  if (!result) mm_error_set(e, 3, "Could not load this local management page.");
  return result;
}
int mm_manage_action(mm_store *s, const char *action, const char *id,
  long long chat, const char *expected, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  char *current = NULL, *draft = NULL, *orphan = NULL, *combined = NULL;
  int ok = 0;
  if (!strcmp(action, "retry")) return mm_outbox_retry_id(s, id, e);
  if (!strcmp(action, "preview") || !strcmp(action, "download") ||
      !strcmp(action, "pin") || !strcmp(action, "unpin") || !strcmp(action, "budget"))
    return mm_media_action(s, action, id, e);
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) return 0;
  current = mm_replica_identity(s);
  if (!current || !expected || strcmp(current, expected)) goto done;
  if (!strcmp(action, "discard")) {
    /* A lost acceptance reply may leave 'queued' locally. Never cancel those:
     * only an operation that has NEVER been submitted can be discarded. */
    if (sqlite3_prepare_v2(s->db, "UPDATE outbox SET state='cancelled' WHERE id=? "
        "AND state='queued' AND NOT EXISTS(SELECT 1 FROM outbox_submitted WHERE id=outbox.id)",
        -1, &q, NULL) != SQLITE_OK) goto done;
    sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(q) == SQLITE_DONE && sqlite3_changes(s->db) == 1;
  } else if (!strcmp(action, "recover") || !strcmp(action, "copy")) {
    if (chat <= 0 || sqlite3_prepare_v2(s->db, !strcmp(action,"copy") ?
        "SELECT text FROM outbox WHERE id=? AND EXISTS(SELECT 1 FROM chats WHERE id=?)" :
        "SELECT text FROM orphan_drafts WHERE generation || ':' || chat_id=? "
        "AND EXISTS(SELECT 1 FROM chats WHERE id=?)", -1, &q, NULL) != SQLITE_OK) goto done;
    sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT); sqlite3_bind_int64(q, 2, chat);
    if (sqlite3_step(q) == SQLITE_ROW) orphan = mm_copy((const char *)sqlite3_column_text(q, 0));
    sqlite3_finalize(q); q = NULL;
    draft = mm_draft(s, chat);
    if (!orphan || !draft || strlen(draft) + strlen(orphan) + 2 > 65536) goto done;
    combined = malloc(strlen(draft) + strlen(orphan) + 3);
    if (!combined) goto done;
    sprintf(combined, "%s%s%s", draft, draft[0] ? "\n\n" : "", orphan);
    ok = mm_save_draft(s, chat, combined, e);
    /* Original remains recoverable, even if the user chose the wrong target. */
  }
  if (ok) ok = mm_sql(s, "COMMIT", e);
 done:
  sqlite3_finalize(q); free(current); free(draft); free(orphan); free(combined);
  if (!ok) {
    sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
    mm_error_set(e, 3, "Action refused. Reopen the conversation after a reset. Discard requires a never-submitted operation; recovery needs a selected chat and space in its draft.");
  }
  return ok;
}
