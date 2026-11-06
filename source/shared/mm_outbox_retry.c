#include "mm_private.h"
#include <openssl/rand.h>
#include <stdio.h>

int mm_outbox_retry(mm_store *s, long long chat_id, mm_error *e)
{
  unsigned char bytes[16]; char id[33]; size_t i;
  sqlite3_stmt *q = NULL;
  int ok = 0;
  if (RAND_bytes(bytes, sizeof(bytes)) != 1) goto done;
  bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
  for (i = 0; i < 16; i++) snprintf(id + i * 2, 3, "%02x", bytes[i]);
  if (!mm_sql(s, "BEGIN IMMEDIATE", e)) goto done;
  /* The original operation remains immutable for audit and status updates.
   * Retry never consumes or alters the user's current draft. */
  if (sqlite3_prepare_v2(s->db,
      "INSERT INTO outbox(id,generation,chat,text,state) "
      "SELECT ?,generation,chat,text,'queued' FROM outbox "
      "WHERE state IN ('unknown','failed') AND NOT EXISTS "
      "(SELECT 1 FROM outbox_retries WHERE original=outbox.id) AND generation="
      "(SELECT value FROM replica_meta WHERE key='generation') "
      "AND chat=(SELECT json_extract(data,'$.guid') FROM replica_records "
      "WHERE kind='chat' AND json_extract(data,'$.id')=?) "
      "AND NOT EXISTS(SELECT 1 FROM outbox pending WHERE "
      "pending.chat=outbox.chat AND pending.generation=outbox.generation "
      "AND pending.state IN ('queued','accepted','sending')) "
      "ORDER BY rowid DESC LIMIT 1", -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(q, 2, chat_id);
    ok = sqlite3_step(q) == SQLITE_DONE && sqlite3_changes(s->db) == 1;
  }
  sqlite3_finalize(q); q = NULL;
  if (ok) {
    ok = 0;
    if (sqlite3_prepare_v2(s->db,
        "INSERT INTO outbox_retries SELECT original.id,? FROM outbox original "
        "JOIN outbox retry ON retry.id=? AND retry.chat=original.chat "
        "AND retry.generation=original.generation "
        "WHERE original.state IN ('unknown','failed') AND NOT EXISTS "
        "(SELECT 1 FROM outbox_retries WHERE outbox_retries.original=original.id) "
        "ORDER BY original.rowid DESC LIMIT 1", -1, &q, NULL) == SQLITE_OK) {
      sqlite3_bind_text(q, 1, id, -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(q, 2, id, -1, SQLITE_TRANSIENT);
      ok = sqlite3_step(q) == SQLITE_DONE && sqlite3_changes(s->db) == 1;
    }
    sqlite3_finalize(q); q = NULL;
  }
  if (ok) ok = mm_sql(s, "COMMIT", e);
  if (!ok) sqlite3_exec(s->db, "ROLLBACK", NULL, NULL, NULL);
 done:
  sqlite3_finalize(q);
  if (!ok) mm_error_set(e, 3, "No retryable operation in this chat, or a send is already pending. Sync first.");
  return ok;
}
