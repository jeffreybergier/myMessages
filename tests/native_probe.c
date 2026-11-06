#include "mm_core.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *read_file(const char *path)
{
  FILE *file = fopen(path, "rb");
  long size;
  char *text;
  if (!file) return NULL;
  if (fseek(file, 0, SEEK_END) || (size = ftell(file)) < 0 || size > 8388608 || fseek(file, 0, SEEK_SET)) { fclose(file); return NULL; }
  text = malloc((size_t)size + 1);
  if (!text) { fclose(file); return NULL; }
  if (fread(text, 1, (size_t)size, file) != (size_t)size) { free(text); fclose(file); return NULL; }
  text[size] = 0; fclose(file); return text;
}
int main(int argc, char **argv)
{
  const char *database = NULL, *fixture = NULL, *url = NULL, *token_path = NULL, *ca = NULL;
  mm_store *store;
  mm_rows *rows;
  mm_chat *chats;
  mm_error error = { 0, "" };
  size_t count = 0, chat_count;
  long long messages = 0;
  int i, ok = 1;
  for (i = 1; i + 1 < argc; i += 2) {
    if (!strcmp(argv[i], "--db")) database = argv[i + 1];
    else if (!strcmp(argv[i], "--seed")) fixture = argv[i + 1];
    else if (!strcmp(argv[i], "--url")) url = argv[i + 1];
    else if (!strcmp(argv[i], "--token-file")) token_path = argv[i + 1];
    else if (!strcmp(argv[i], "--ca")) ca = argv[i + 1];
    else return 2;
  }
  if (!database || i != argc || !mm_initialize()) return 2;
  store = mm_store_open(database, &error);
  if (!store) { fprintf(stderr, "%s\n", error.message); return 1; }
  if (fixture) {
    char *json = read_file(fixture);
    ok = json && mm_seed(store, json, &error); free(json);
  }
  if (url && ok) {
    char *token = token_path ? read_file(token_path) : NULL;
    mm_connection connection;
    if (!token) { mm_store_close(store); return 2; }
    token[strcspn(token, "\r\n")] = 0;
    connection.url = url; connection.token = token; connection.ca_file = ca; connection.cancel = NULL;
    ok = mm_sync(store, &connection, 0, &error);
    if (ok) {
      rows = mm_rows_open(database, "", &error);
      if (!rows) ok = 0;
      else {
        chats = mm_rows_page(rows, 0, 1, &count, &error);
        if (!chats) ok = 0;
        else if (count) ok = mm_sync(store, &connection, chats[0].id, &error);
        mm_chats_free(chats, count); mm_rows_close(rows);
      }
    }
    free(token);
  }
  if (!ok) { fprintf(stderr, "%s\n", error.message); mm_store_close(store); return 1; }
  rows = mm_rows_open(database, "", &error);
  if (!rows) { mm_store_close(store); return 1; }
  chat_count = mm_rows_count(rows);
  chats = mm_rows_page(rows, 0, 1, &count, &error);
  if (chats && count) {
    char *html;
    messages = mm_message_count(store, chats[0].id);
    html = mm_render(store, chats[0].id, 100, chats[0].title, &error);
    if (!html) ok = 0;
    mm_free(html);
  }
  printf("{\"chats\":%lu,\"sample_cached_messages\":%lld,\"rendered\":%s,\"read_only\":true}\n",
    (unsigned long)chat_count, messages, ok ? "true" : "false");
  mm_chats_free(chats, count); mm_rows_close(rows); mm_store_close(store);
  return ok ? 0 : 1;
}
