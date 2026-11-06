#include "mm_private.h"
#include <openssl/rand.h>
#include <stdio.h>
#include <stdlib.h>

/* Never mutates the original attempt. User confirmation is required because
 * unknown outcomes may already have delivered. Retry keeps the current draft. */
int mm_outbox_retry_id(mm_store *s, const char *original, mm_error *e)
{
  unsigned char bytes[16]; char id[33]; size_t i;
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (!original || RAND_bytes(bytes, sizeof(bytes)) != 1) goto done;
  bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
  for (i = 0; i < 16; i++) snprintf(id + i * 2, 3, "%02x", bytes[i]);
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) goto done;
  if (sqlite3_prepare_v2(s->db,
      "INSERT INTO outbox(id,generation,chat,text,state) "
      "SELECT ?,generation,chat,text,'queued' FROM outbox WHERE id=? "
      "AND state IN ('unknown','failed') AND NOT EXISTS "
      "(SELECT 1 FROM outbox_retries WHERE original=outbox.id) "
      "AND NOT EXISTS(SELECT 1 FROM outbox_errors WHERE id=outbox.id AND code='identity_conflict') "
      "AND generation=(SELECT value FROM replica_meta WHERE key='generation') "
      "AND EXISTS(SELECT 1 FROM replica_records WHERE kind='chat' AND json_extract(data,'$.guid')=outbox.chat) "
      "AND NOT EXISTS(SELECT 1 FROM outbox pending WHERE pending.chat=outbox.chat "
      "AND pending.generation=outbox.generation AND pending.state IN ('queued','accepted','sending'))",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(q, 2, original, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(q) == SQLITE_DONE && sqlite3_changes(s->db) == 1;
  }
  sqlite3_finalize(q); q = NULL;
  if (ok) {
    ok = 0;
    if (sqlite3_prepare_v2(s->db, "INSERT INTO outbox_retries VALUES(?,?)",
        -1, &q, NULL) == SQLITE_OK) {
      sqlite3_bind_text(q, 1, original, -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(q, 2, id, -1, SQLITE_TRANSIENT);
      ok = sqlite3_step(q) == SQLITE_DONE;
    }
    sqlite3_finalize(q); q = NULL;
  }
  if (ok) ok = mm_sql(s, "COMMIT", e);
  if (!ok) sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
 done:
  sqlite3_finalize(q);
  if (!ok) mm_error_set(e, 3, "Not retryable: changed server, identity conflict, prior retry, missing chat, or another send pending. Sync first.");
  return ok;
}
int mm_outbox_retry(mm_store *s, long long chat, mm_error *e)
{
  sqlite3_stmt *q = NULL;
  char *id = NULL;
  int ok;
  if (sqlite3_prepare_v2(s->db,
      "SELECT id FROM outbox WHERE state IN ('unknown','failed') AND generation="
      "(SELECT value FROM replica_meta WHERE key='generation') AND chat="
      "(SELECT json_extract(data,'$.guid') FROM replica_records WHERE kind='chat' "
      "AND json_extract(data,'$.id')=?) AND NOT EXISTS "
      "(SELECT 1 FROM outbox_retries WHERE original=outbox.id) ORDER BY rowid DESC LIMIT 1",
      -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_int64(q, 1, chat);
    if (sqlite3_step(q) == SQLITE_ROW) id = mm_copy((const char *)sqlite3_column_text(q, 0));
  }
  sqlite3_finalize(q);
  ok = mm_outbox_retry_id(s, id, e); free(id); return ok;
}
