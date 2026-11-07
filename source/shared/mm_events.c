#include "mm_core.h"
#include <curl/curl.h>
#include <openssl/rand.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>
#include <time.h>

struct mm_event_parser {
  char line[1024];
  size_t used, frame;
  int cr, update, data, failed;
  mm_event_callback callback;
  void *context;
};
mm_event_parser *mm_event_parser_new(mm_event_callback callback, void *context)
{
  mm_event_parser *p = calloc(1, sizeof(*p));
  if (p) { p->callback = callback; p->context = context; }
  return p;
}
void mm_event_parser_free(mm_event_parser *p) { free(p); }
static void line(mm_event_parser *p)
{
  char *value;
  p->line[p->used] = 0;
  if (!p->used) {
    if (p->update && p->data && p->callback)
      p->callback(MM_EVENTS_UPDATE, p->context);
    p->update = p->data = 0; p->frame = 0;
  } else if (p->line[0] != ':') {
    value = strchr(p->line, ':');
    if (value) { *value++ = 0; if (*value == ' ') value++; }
    else value = p->line + p->used;
    if (!strcmp(p->line, "event")) p->update = !strcmp(value, "updates");
    else if (!strcmp(p->line, "data")) p->data = 1;
    /* id/retry/unknown fields deliberately carry no authority. */
  }
  p->used = 0;
}
int mm_event_parser_feed(mm_event_parser *p, const char *bytes, size_t size)
{
  size_t i;
  if (!p || p->failed) return 0;
  for (i = 0; i < size; i++) {
    unsigned char c = (unsigned char)bytes[i];
    if (p->cr && c == '\n') { p->cr = 0; continue; }
    p->cr = 0;
    if (!c || ++p->frame > 8192) { p->failed = 1; return 0; }
    if (c == '\r' || c == '\n') { line(p); p->cr = c == '\r'; }
    else {
      if (p->used >= sizeof(p->line) - 1) { p->failed = 1; return 0; }
      p->line[p->used++] = (char)c;
    }
  }
  return 1;
}

typedef struct {
  CURL *curl;
  mm_event_parser *parser;
  const mm_connection *connection;
  mm_event_callback callback;
  void *context;
  time_t last_byte;
  int live;
} stream;
static size_t receive(char *data, size_t size, size_t count, void *context)
{
  stream *s = context;
  long status = 0;
  char *type = NULL;
  if (size && count > 65536 / size) return 0;
  if (mm_cancelled(s->connection->cancel)) return 0;
  if (!s->live) {
    curl_easy_getinfo(s->curl, CURLINFO_RESPONSE_CODE, &status);
    curl_easy_getinfo(s->curl, CURLINFO_CONTENT_TYPE, &type);
    if (status != 200 || !type || strncasecmp(type, "text/event-stream", 17) ||
        (type[17] && type[17] != ';' && type[17] != ' ')) return 0;
    s->live = 1;
    s->callback(MM_EVENTS_LIVE, s->context);
  }
  s->last_byte = time(NULL);
  return mm_event_parser_feed(s->parser, data, size * count) ? size * count : 0;
}
static int progress(void *context, curl_off_t a, curl_off_t b,
                    curl_off_t c, curl_off_t d)
{
  stream *s = context;
  time_t now = time(NULL);
  (void)a; (void)b; (void)c; (void)d;
  if (now < s->last_byte) s->last_byte = now;
  return mm_cancelled(s->connection->cancel) || now - s->last_byte > 90;
}
void mm_events_run(const mm_connection *c, mm_event_callback callback, void *context)
{
  unsigned backoff = 1;
  mm_error error;
  if (!callback || !c || !c->cancel || !mm_validate_connection(c, &error)) return;
  while (!mm_cancelled(c->cancel)) {
    stream s;
    struct curl_slist *headers = NULL, *next;
    char url[2304], auth[96];
    long status = 0;
    time_t started = time(NULL);
    unsigned char jitter = 0;
    size_t length = strlen(c->url);
    memset(&s, 0, sizeof(s));
    s.connection = c; s.callback = callback; s.context = context;
    s.last_byte = started;
    s.parser = mm_event_parser_new(callback, context);
    s.curl = curl_easy_init();
    if (length && c->url[length - 1] == '/') length--;
    snprintf(url, sizeof(url), "%.*s/v2/events", (int)length, c->url);
    snprintf(auth, sizeof(auth), "Authorization: Bearer %s", c->token);
    headers = curl_slist_append(NULL, auth);
    next = headers ? curl_slist_append(headers, "Accept: text/event-stream") : NULL;
    if (next) headers = next;
    if (s.curl && s.parser && next) {
      callback(MM_EVENTS_CONNECTING, context);
      curl_easy_setopt(s.curl, CURLOPT_URL, url);
      curl_easy_setopt(s.curl, CURLOPT_HTTPHEADER, headers);
      curl_easy_setopt(s.curl, CURLOPT_HTTP_VERSION, CURL_HTTP_VERSION_1_1);
      curl_easy_setopt(s.curl, CURLOPT_WRITEFUNCTION, receive);
      curl_easy_setopt(s.curl, CURLOPT_WRITEDATA, &s);
      curl_easy_setopt(s.curl, CURLOPT_CONNECTTIMEOUT, 5L);
      curl_easy_setopt(s.curl, CURLOPT_NOSIGNAL, 1L);
      curl_easy_setopt(s.curl, CURLOPT_FOLLOWLOCATION, 0L);
      curl_easy_setopt(s.curl, CURLOPT_PROTOCOLS_STR, "http,https");
      curl_easy_setopt(s.curl, CURLOPT_NOPROXY, "*");
      curl_easy_setopt(s.curl, CURLOPT_SSL_VERIFYPEER, 1L);
      curl_easy_setopt(s.curl, CURLOPT_SSL_VERIFYHOST, 2L);
      if (c->ca_file && c->ca_file[0])
        curl_easy_setopt(s.curl, CURLOPT_CAINFO, c->ca_file);
      curl_easy_setopt(s.curl, CURLOPT_TCP_KEEPALIVE, 1L);
      curl_easy_setopt(s.curl, CURLOPT_XFERINFOFUNCTION, progress);
      curl_easy_setopt(s.curl, CURLOPT_XFERINFODATA, &s);
      curl_easy_setopt(s.curl, CURLOPT_NOPROGRESS, 0L);
      (void)curl_easy_perform(s.curl);
      curl_easy_getinfo(s.curl, CURLINFO_RESPONSE_CODE, &status);
    }
    curl_slist_free_all(headers);
    if (s.curl) curl_easy_cleanup(s.curl);
    mm_event_parser_free(s.parser);
    if (mm_cancelled(c->cancel)) break;
    if (status == 401 || status == 403 || status == 404) {
      callback(status == 404 ? MM_EVENTS_UNSUPPORTED : MM_EVENTS_AUTH, context);
      return;
    }
    callback(MM_EVENTS_RETRY, context);
    /* Brief 200 responses must not reset the backoff and cause a hot loop. */
    if (s.live && time(NULL) - started >= 60) backoff = 1;
    /* The server's capacity response asks clients to wait at least a minute. */
    if (status == 429 || status == 503) backoff = 60;
    (void)RAND_bytes(&jitter, 1);
    if (mm_cancel_wait(c->cancel, backoff * 1000 + jitter * 4)) break;
    if (backoff < 60) backoff = backoff > 30 ? 60 : backoff * 2;
  }
  callback(MM_EVENTS_STOPPED, context);
}
