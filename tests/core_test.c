#include "mm_core.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv)
{
  mm_error error;
  mm_store *store;
  mm_rows *snapshot, *fresh;
  mm_chat *page;
  mm_connection connection;
  mm_cancel *cancel;
  char *html, *draft;
  size_t count;
  char key1[65], key2[65];
  const char *chats = "{\"chats\":[{\"id\":1,\"display_name\":\"Alex & <friends>\",\"last_message_at\":\"2026-11-06T01:00:00Z\",\"unread_count\":2}]}";
  const char *messages = "{\"messages\":[{\"id\":10,\"chat_id\":1,\"guid\":\"ten\",\"sender\":\"Alex\",\"text\":\"Hello <script>alert(1)</script> & friends\\nSecond line\",\"created_at\":\"2026-11-06T01:00:00Z\",\"is_from_me\":false}],\"next_rowid\":10,\"has_more\":false}";
  assert(argc == 2);
  assert(mm_initialize());
  store = mm_store_open(argv[1], &error); assert(store);
  assert(mm_import_chats(store, chats, &error));
  snapshot = mm_rows_open(argv[1], "", &error); assert(snapshot);
  assert(mm_rows_count(snapshot) == 1);
  assert(mm_import_messages(store, 1, messages, 1, &error));
  assert(mm_cursor(store, 1) == 10 && mm_message_count(store, 1) == 1);
  /* History reconciliation may replay an existing row without duplicating it. */
  assert(mm_import_messages(store, 1, messages, 0, &error));
  assert(mm_message_count(store, 1) == 1);
  assert(!mm_import_messages(store, 1,
    "{\"messages\":[{\"id\":11,\"chat_id\":1,\"text\":\"must roll back\"},{\"id\":12,\"chat_id\":2}],\"next_rowid\":12,\"has_more\":false}", 1, &error));
  assert(mm_cursor(store, 1) == 10 && mm_message_count(store, 1) == 1);
  assert(!mm_import_messages(store, 1, "{\"messages\":[],\"next_rowid\":9,\"has_more\":false}", 1, &error));
  assert(!mm_import_chats(store, "{\"chats\":[{\"id\":2},{\"id\":-1}]}", &error));
  fresh = mm_rows_open(argv[1], "", &error); assert(fresh);
  assert(mm_rows_count(fresh) == 1); mm_rows_close(fresh);
  html = mm_render(store, 1, 100, "Alex <friends>", &error); assert(html);
  assert(strstr(html, "&lt;script&gt;alert(1)&lt;/script&gt;"));
  assert(!strstr(html, "<script>alert(1)"));
  assert(strstr(html, "Alex &lt;friends&gt;")); mm_free(html);
  assert(mm_save_draft(store, 1, "An offline draft 日本語", &error));
  draft = mm_draft(store, 1); assert(draft && !strcmp(draft, "An offline draft 日本語")); mm_free(draft);
  assert(mm_import_chats(store, "{\"chats\":[{\"id\":2,\"display_name\":\"Other\",\"last_message_at\":\"2026-11-07\"}]}", &error));
  assert(mm_rows_count(snapshot) == 1);
  page = mm_rows_page(snapshot, 0, 32, &count, &error); assert(page && count == 1 && page[0].id == 1);
  mm_chats_free(page, count); mm_rows_close(snapshot);
  fresh = mm_rows_open(argv[1], "", &error); assert(fresh);
  assert(mm_rows_count(fresh) == 2 && mm_rows_index(fresh, 1) == 1 && mm_rows_index(fresh, 99) == -1);
  mm_rows_close(fresh);
  fresh = mm_rows_open(argv[1], "Alex", &error); assert(fresh && mm_rows_count(fresh) == 1); mm_rows_close(fresh);
  connection.url = "http://127.0.0.1:8098";
  connection.token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  connection.ca_file = NULL; connection.cancel = NULL;
  assert(mm_validate_connection(&connection, &error));
  connection.url = "https://example.test"; assert(mm_validate_connection(&connection, &error));
  connection.url = "http://192.168.1.2"; assert(!mm_validate_connection(&connection, &error));
  connection.url = "https://user:secret@example.test"; assert(!mm_validate_connection(&connection, &error));
  connection.url = "https://example.test/path"; assert(!mm_validate_connection(&connection, &error));
  connection.url = "https://example.test?token=secret"; assert(!mm_validate_connection(&connection, &error));
  connection.url = "https://example.test#fragment"; assert(!mm_validate_connection(&connection, &error));
  cancel = mm_cancel_new(); assert(cancel); mm_cancel_set(cancel, 1);
  connection.url = "http://127.0.0.1:1"; connection.cancel = cancel;
  assert(mm_http_get(&connection, "/v1/status", &error) == NULL); mm_cancel_free(cancel);
  mm_endpoint_key("https://one", key1); mm_endpoint_key("https://two", key2);
  assert(strlen(key1) == 64 && strcmp(key1, key2));
  mm_store_close(store);
  store = mm_store_open(argv[1], &error); assert(store);
  assert(mm_cursor(store, 1) == 10 && mm_message_count(store, 1) == 1);
  draft = mm_draft(store, 1); assert(draft && !strcmp(draft, "An offline draft 日本語")); mm_free(draft);
  {
    char *batch = malloc(160000);
    size_t used = 0;
    int index;
    assert(batch);
    used += (size_t)snprintf(batch, 160000, "{\"messages\":[");
    for (index = 0; index < 300; index++) {
      used += (size_t)snprintf(batch + used, 160000 - used,
        "%s{\"id\":%d,\"chat_id\":1,\"text\":\"page-%06d\",\"created_at\":\"2026-12-01T00:00:00Z\"}",
        index ? "," : "", 1000 + index, index);
    }
    snprintf(batch + used, 160000 - used, "]}");
    assert(mm_import_messages(store, 1, batch, 0, &error));
    free(batch);
    html = mm_render_page(store, 1, 100, 100, "Paging", &error); assert(html);
    assert(strstr(html, "page-000199") && strstr(html, "page-000100"));
    assert(!strstr(html, "page-000200") && !strstr(html, "page-000099"));
    mm_free(html);
    for (index = 0; index < 10000; index += 100) {
      int row;
      batch = malloc(16000); assert(batch);
      used = (size_t)snprintf(batch, 16000, "{\"chats\":[");
      for (row = 0; row < 100; row++) {
        used += (size_t)snprintf(batch + used, 16000 - used,
          "%s{\"id\":%d,\"display_name\":\"Fixture %d\",\"last_message_at\":\"2026-12-01\"}",
          row ? "," : "", 1000 + index + row, index + row);
      }
      snprintf(batch + used, 16000 - used, "]}");
      assert(mm_import_chats(store, batch, &error)); free(batch);
    }
    fresh = mm_rows_open(argv[1], "", &error); assert(fresh);
    assert(mm_rows_count(fresh) == 10002);
    page = mm_rows_page(fresh, 9990, 32, &count, &error);
    assert(page && count == 12);
    mm_chats_free(page, count); mm_rows_close(fresh);
  }
  mm_store_close(store);
  puts("PASS: atomic pages, rollback, replay, snapshots, escaping, drafts, URL policy, cancellation, persistence, history paging, 10,000-chat bounded reads");
  return 0;
}
