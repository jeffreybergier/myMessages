#include "mm_core.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void event(mm_event_state state, void *context)
{
  assert(state == MM_EVENTS_UPDATE); (*(int *)context)++;
}
static void parser_tests(void)
{
  const char *text = ": heartbeat\r\n\r\nevent: updates\rdata: {}\r\r"
    "event: other\ndata: ignore\n\nevent: updates\ndata: {}\n\n";
  size_t split;
  for (split = 0; split <= strlen(text); split++) {
    int count = 0;
    mm_event_parser *p = mm_event_parser_new(event, &count);
    assert(p && mm_event_parser_feed(p, text, split));
    assert(mm_event_parser_feed(p, text + split, strlen(text) - split));
    assert(count == 2); mm_event_parser_free(p);
  }
  {
    int count = 0, i;
    mm_event_parser *p = mm_event_parser_new(event, &count);
    const char *partial = "event: updates\ndata: {}\n";
    for (split = 0; split < strlen(partial); split++)
      assert(mm_event_parser_feed(p, partial + split, 1));
    assert(count == 0);
    assert(mm_event_parser_feed(p, "\n", 1) && count == 1);
    assert(!mm_event_parser_feed(p, "\0", 1));
    assert(!mm_event_parser_feed(p, "\n", 1));
    mm_event_parser_free(p);
    p = mm_event_parser_new(event, &count);
    for (i = 0; i < 1023; i++) assert(mm_event_parser_feed(p, "a", 1));
    assert(!mm_event_parser_feed(p, "b", 1)); mm_event_parser_free(p);
    p = mm_event_parser_new(event, &count);
    for (i = 0; i < 2048; i++) assert(mm_event_parser_feed(p, ": x\n", 4));
    assert(!mm_event_parser_feed(p, "x", 1)); mm_event_parser_free(p);
  }
}
static const char *generation = "11111111111111111111111111111111";
static void snapshot(mm_store *s, const char *gen, mm_error *e)
{
  char json[1024];
  snprintf(json, sizeof(json), "{\"generation\":\"%s\",\"token\":\"22222222222222222222222222222222\","
    "\"server_time\":\"2020-01-01T00:00:00Z\",\"cursor\":0,\"offset\":1,\"has_more\":false,\"records\":[{\"kind\":\"chat\",\"key\":\"1\","
    "\"data\":{\"id\":1,\"name\":\"Synthetic\",\"guid\":\"iMessage;+;fixture\"}}]}", gen);
  assert(mm_replica_apply(s, json, 1, e));
}
static void delta(mm_store *s, int cursor, int id, int outgoing, const char *date, mm_error *e)
{
  char json[1024];
  snprintf(json, sizeof(json), "{\"generation\":\"%s\",\"cursor\":%d,\"has_more\":false,"
    "\"changes\":[{\"seq\":%d,\"kind\":\"message\",\"key\":\"1:%d\","
    "\"data\":{\"id\":%d,\"chat_id\":1,\"guid\":\"synthetic-%d\",\"text\":\"PRIVATE BODY\","
    "\"is_from_me\":%s,\"created_at\":\"%s\"}}]}", generation, cursor, cursor, id, id, id,
    outgoing ? "true" : "false", date);
  assert(mm_replica_apply(s, json, 0, e));
}
int main(int argc, char **argv)
{
  mm_store *s;
  mm_error e;
  assert(argc == 2 && mm_initialize());
  parser_tests();
  s = mm_store_open(argv[1], &e); assert(s);
  snapshot(s, generation, &e);
  assert(mm_notifications_take(s, generation) == 0);
  delta(s, 1, 1, 0, "2000-01-01T00:00:00Z", &e); /* backfill */
  delta(s, 2, 2, 1, "2099-01-01T00:00:00Z", &e); /* outgoing */
  assert(mm_notifications_take(s, generation) == 0);
  /* After SERVER baseline but before the device's real date: clock-independent. */
  delta(s, 3, 3, 0, "2021-01-01T00:00:00Z", &e);
  delta(s, 3, 3, 0, "2021-01-01T00:00:00Z", &e); /* replay */
  delta(s, 4, 3, 0, "2021-01-01T00:00:00Z", &e); /* metadata edit */
  delta(s, 5, 4, 0, "2099-01-01T00:00:00Z", &e);
  mm_store_close(s); s = mm_store_open(argv[1], &e); assert(s);
  assert(mm_notifications_take(s, "stale-generation") == 0);
  assert(mm_notifications_take(s, generation) == 2);
  assert(mm_notifications_take(s, generation) == 0);
  assert(!mm_replica_apply(s,
    "{\"generation\":\"11111111111111111111111111111111\",\"cursor\":7,\"has_more\":false,"
    "\"changes\":[{\"seq\":6,\"kind\":\"message\",\"key\":\"1:9\",\"data\":{\"id\":9,"
    "\"chat_id\":1,\"is_from_me\":false,\"created_at\":\"2099-01-01T00:00:00Z\"}},"
    "{\"seq\":7,\"kind\":\"invalid\",\"key\":\"x\",\"data\":{}}]}", 0, &e));
  assert(mm_notifications_take(s, generation) == 0); /* rollback */
  delta(s, 6, 5, 0, "2099-01-01T00:00:00Z", &e);
  delta(s, 7, 6, 0, "2099-01-01T00:00:00Z", &e);
  assert(mm_replica_apply(s,
    "{\"generation\":\"11111111111111111111111111111111\",\"cursor\":8,\"has_more\":false,"
    "\"changes\":[{\"seq\":8,\"kind\":\"message\",\"key\":\"1:6\",\"deleted\":true,\"data\":null}]}", 0, &e));
  assert(mm_notifications_take(s, generation) == 1); /* deleted candidate gone */
  delta(s, 9, 7, 0, "2099-01-01T00:00:00Z", &e);
  assert(mm_mark_read(s, 1, &e));
  assert(mm_notifications_take(s, generation) == 0); /* locally read */
  delta(s, 10, 8, 0, "2099-01-01T00:00:00Z", &e);
  snapshot(s, "33333333333333333333333333333333", &e);
  assert(mm_notifications_take(s, "33333333333333333333333333333333") == 0);
  mm_store_close(s);
  puts("PASS: bounded fragmented SSE parser; transactional, private, replay-safe notification summaries");
  return 0;
}
