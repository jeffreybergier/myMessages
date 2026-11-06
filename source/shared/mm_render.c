#include "mm_private.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { char *text; size_t length, capacity; int failed; } mm_html;
static void append(mm_html *html, const char *text)
{
  size_t length = strlen(text), required, capacity;
  char *next;
  if (html->failed) return;
  if (length > 4U * 1024U * 1024U - html->length) { html->failed = 1; return; }
  required = html->length + length + 1;
  if (required > html->capacity) {
    capacity = required * 2;
    next = realloc(html->text, capacity);
    if (!next) { html->failed = 1; return; }
    html->text = next; html->capacity = capacity;
  }
  memcpy(html->text + html->length, text, length + 1); html->length += length;
}
static void escape(mm_html *html, const char *text)
{
  const unsigned char *p = (const unsigned char *)(text ? text : "");
  for (; *p && !html->failed; p++) {
    char letter[2]; letter[0] = (char)*p; letter[1] = 0;
    switch (*p) {
      case '&': append(html, "&amp;"); break;
      case '<': append(html, "&lt;"); break;
      case '>': append(html, "&gt;"); break;
      case '"': append(html, "&quot;"); break;
      case '\'': append(html, "&#39;"); break;
      case '\n': append(html, "<br>"); break;
      case '\r': break;
      default: if (*p >= 32 || *p == '\t') append(html, letter); break;
    }
  }
}
static void rich_message(mm_html *html, mm_store *store, long long chat, long long id)
{
  sqlite3_stmt *q = NULL;
  cJSON *root = NULL, *items, *item;
  char key[80];
  snprintf(key, sizeof(key), "%lld:%lld", chat, id);
  if (sqlite3_prepare_v2(store->db, "SELECT data FROM replica_records WHERE kind='message' AND key=?", -1, &q, NULL) == SQLITE_OK) {
    sqlite3_bind_text(q, 1, key, -1, SQLITE_TRANSIENT);
    if (sqlite3_step(q) == SQLITE_ROW) root = cJSON_Parse((const char *)sqlite3_column_text(q, 0));
  }
  sqlite3_finalize(q);
  items = cJSON_GetObjectItemCaseSensitive(root, "reactions");
  cJSON_ArrayForEach(item, items) {
    const char *type = mm_json_string(item, "emoji");
    if (!type[0]) type = mm_json_string(item, "type");
    append(html, "<div class=\"meta\">Reaction: "); escape(html, type[0] ? type : "reaction");
    append(html, " — "); escape(html, mm_json_string(item, "sender")); append(html, "</div>");
  }
  items = cJSON_GetObjectItemCaseSensitive(root, "attachments");
  cJSON_ArrayForEach(item, items) {
    mm_error error;
    char *path = mm_media_export(store, mm_json_string(item, "id"), "preview", &error);
    append(html, "<div class=\"meta\">Attachment: "); escape(html, mm_json_string(item, "name"));
    if (path) {
      const char *name = strrchr(path, '/');
      append(html, "<br><img style=\"max-width:240px;max-height:240px\" src=\"");
      escape(html, name ? name + 1 : path); append(html, "\" alt=\"Downloaded JPEG preview\">");
    } else {
      append(html, " — "); escape(html, mm_json_string(item, "availability"));
      append(html, " (see Attachments)");
    }
    free(path); append(html, "</div>");
  }
  cJSON_Delete(root);
}
char *mm_render(mm_store *store, long long chat_id, size_t limit,
                const char *title, mm_error *error)
{
  return mm_render_page(store, chat_id, limit, 0, title, error);
}
char *mm_render_page(mm_store *store, long long chat_id, size_t limit,
                     size_t offset, const char *title, mm_error *error)
{
  mm_html html = { NULL, 0, 0, 0 };
  sqlite3_stmt *statement = NULL;
  long long total = mm_message_count(store, chat_id);
  int result = SQLITE_DONE;
  int captured = mm_browse_exists(store, chat_id, offset);
  char counts[192], identity[80];
  if (!limit || limit > 1000) { mm_error_set(error, 3, "Invalid display page size."); return NULL; }
  append(&html, "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><style>");
  append(&html,
    "html,body{margin:0;padding:0;background:#f7f8fa;color:#263346;font:14px 'Lucida Grande',Helvetica,Arial,sans-serif;}"
    "body{padding:18px 22px;}h1{font-size:18px;margin:2px 0 5px;}"
    ".coverage{font-size:11px;color:#748294;line-height:1.6;margin-bottom:22px;}"
    ".message{clear:both;overflow:hidden;margin:12px 0;}"
    ".bubble{max-width:76%;padding:11px 15px;background:#e6ebf1;float:left;"
    "border:1px solid #d9e0e8;-webkit-border-radius:15px;border-radius:15px;"
    "word-wrap:break-word;line-height:1.5;}"
    ".out .bubble{float:right;background:#d6edff;border-color:#b7d8f4;}"
    ".meta{font-size:10px;color:#63768d;margin-bottom:5px;line-height:1.4;}"
    ".out .meta{color:#416a8b;}.empty{margin:70px auto;max-width:350px;text-align:center;line-height:1.7;color:#708095;}"
    ".empty strong{display:block;color:#34465c;font-size:20px;margin-bottom:10px;}"
    ".bottom{clear:both;height:8px;}@media screen and (max-width:400px){body{padding:14px 12px}.bubble{max-width:82%;padding:9px 12px;}}"
    "</style></head><body>");
  if (chat_id <= 0) {
    append(&html, "<div class=\"empty\"><strong>Messages, anywhere.</strong>Select a conversation to read its downloaded messages.<br><br>Connect your Mac in Settings, or explore the offline demo.</div>");
  } else {
    append(&html, "<h1>"); escape(&html, title); append(&html, "</h1><div class=\"coverage\">");
    snprintf(counts, sizeof(counts), "%lld downloaded messages &middot; %s<br>Downloaded text; archive completeness not implied &middot; UTC", total, offset ? "browsing older downloaded history" : "most recent downloaded history");
    append(&html, counts); append(&html, "</div>");
    if (!total) append(&html, "<div class=\"empty\"><strong>No downloaded messages yet</strong>Choose Refresh while connected to your Mac.<br>Once downloaded, this conversation is available offline.</div>");
    if (sqlite3_prepare_v2(store->db, captured ?
      "SELECT sender,text,created,outgoing,id FROM messages m WHERE chat_id=? "
      "AND id IN (SELECT id FROM local_pages WHERE chat_id=m.chat_id AND page=?) "
      "ORDER BY created,id LIMIT ?" :
      "SELECT sender,text,created,outgoing,id FROM (SELECT id,sender,text,created,outgoing FROM messages "
      "WHERE chat_id=? ORDER BY created DESC,id DESC LIMIT ? OFFSET ?) ORDER BY created,id", -1, &statement, NULL) != SQLITE_OK) goto failed;
    sqlite3_bind_int64(statement, 1, chat_id); sqlite3_bind_int64(statement, 2, (sqlite3_int64)(captured ? offset : limit));
    sqlite3_bind_int64(statement, 3, (sqlite3_int64)(captured ? limit : offset));
    while ((result = sqlite3_step(statement)) == SQLITE_ROW) {
      const char *date = (const char *)sqlite3_column_text(statement, 2);
      int outgoing = sqlite3_column_int(statement, 3);
      char formatted[32];
      append(&html, outgoing ? "<div class=\"message out\"><div class=\"bubble\">" : "<div class=\"message\"><div class=\"bubble\">");
      append(&html, "<div class=\"meta\">");
      escape(&html, outgoing ? "You" : (const char *)sqlite3_column_text(statement, 0));
      append(&html, " &middot; ");
      snprintf(formatted, sizeof(formatted), "%.16s", date ? date : "");
      if (strlen(formatted) > 10 && formatted[10] == 'T') formatted[10] = ' ';
      escape(&html, formatted); append(&html, "</div>");
      escape(&html, (const char *)sqlite3_column_text(statement, 1));
      rich_message(&html, store, chat_id, sqlite3_column_int64(statement, 4));
      append(&html, "</div></div>");
    }
  }
  if (result != SQLITE_DONE) goto failed;
  sqlite3_finalize(statement); statement = NULL;
  append(&html, "<div class=\"bottom\"></div><script type=\"text/javascript\">");
  snprintf(identity, sizeof(identity), "var chat='mm-%lld-%lu';", chat_id, (unsigned long)offset);
  append(&html, identity);
  /* Only application-owned numeric values enter script. Message text is never
   * interpolated. Preserve position on same-chat refresh; follow the bottom
   * only when the reader was already near it. Works with Tiger WebKit. */
  append(&html,
    "var loaded=false;function y(){return window.pageYOffset||document.documentElement.scrollTop||document.body.scrollTop||0;}"
    "function h(){return document.documentElement.scrollHeight||document.body.scrollHeight;}"
    "window.onload=function(){var p=window.name.split('|');var top=h();"
    "if(p[0]==chat&&p[2]=='0')top=parseInt(p[1],10)||0;window.scrollTo(0,top);loaded=true;};"
    "window.onscroll=function(){if(loaded)window.name=chat+'|'+y()+'|'+((y()+(window.innerHeight||500))>=h()-60?'1':'0');};"
    "</script></body></html>");
  if (html.failed) goto failed;
  return html.text;
 failed:
  if (statement) sqlite3_finalize(statement);
  free(html.text); mm_error_set(error, 3, "Could not render this message page safely."); return NULL;
}
