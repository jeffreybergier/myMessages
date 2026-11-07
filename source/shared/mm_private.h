#ifndef MM_PRIVATE_H
#define MM_PRIVATE_H
#include "mm_core.h"
#include <sqlite3.h>
#include <cJSON.h>
struct mm_store { sqlite3 *db; };
char *mm_copy(const char *value);
const char *mm_json_string(const cJSON *object, const char *key);
int mm_json_id(const cJSON *object, const char *key, long long *value);
int mm_sql(mm_store *store, const char *sql, mm_error *error);
int mm_project_change(mm_store *store, const cJSON *record, mm_error *error);
int mm_device_schema(mm_store *store, mm_error *error);
int mm_notifications_schema(mm_store *store, mm_error *error);
int mm_notifications_observe(mm_store *store, const cJSON *record);
int mm_notifications_reset(mm_store *store, const char *time, mm_error *error);
int mm_notifications_clock(mm_store *store, const char *time, int reset);
int mm_browse_exists(mm_store *store, long long chat_id, size_t offset);
int mm_media_schema(mm_store *store, mm_error *error);
int mm_media_project(mm_store *store, const cJSON *data, mm_error *error);
int mm_media_rebuild(mm_store *store, mm_error *error);
char *mm_media_list(mm_store *store, size_t offset, mm_error *error);
int mm_media_action(mm_store *store, const char *action, const char *id, mm_error *error);
int mm_media_trim(mm_store *store, mm_error *error);
int mm_media_sync(mm_store *store, const mm_connection *connection, mm_error *error);
int mm_text_valid(const char *text);
int mm_note_submission(mm_store *store, const char *id);
int mm_outbox_failure(mm_store *store, const char *id, int status, int prior, mm_error *error);
int mm_sync_record(mm_store *store, const char *status, mm_error *error);
#endif
