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
#endif
