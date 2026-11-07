#include "mm_core.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  mm_connection connection;
  mm_store *store;
  int updates, live, retry, auth, missing, phase;
} test;
static void get(test *t, const char *path)
{
  mm_error e;
  char *json = mm_http_get(&t->connection, path, &e);
  assert(json); mm_free(json);
}
static void event(mm_event_state state, void *context)
{
  test *t = context;
  mm_error e;
  char *generation;
  if (state == MM_EVENTS_LIVE) t->live++;
  if (state == MM_EVENTS_AUTH) t->auth++;
  if (state == MM_EVENTS_UNSUPPORTED) t->missing++;
  if (state == MM_EVENTS_RETRY) {
    t->retry++;
    if (t->phase) mm_cancel_set(t->connection.cancel, 1);
  }
  if (state != MM_EVENTS_UPDATE) return;
  assert(!t->phase);
  t->updates++;
  assert(mm_sync(t->store, &t->connection, 1, &e));
  generation = mm_replica_identity(t->store);
  if (t->updates == 1) {
    assert(mm_notifications_take(t->store, generation) == 0);
    get(t, "/fixture/change");
  } else if (t->updates == 2) {
    assert(mm_message_count(t->store, 1) == 1);
    assert(mm_notifications_take(t->store, generation) == 1);
    get(t, "/fixture/drop");
    get(t, "/fixture/change");
  } else {
    assert(t->updates == 3 && t->live == 2);
    assert(mm_message_count(t->store, 1) == 2);
    assert(mm_notifications_take(t->store, generation) == 1);
    mm_cancel_set(t->connection.cancel, 1);
  }
  mm_free(generation);
}
static void *watchdog(void *context)
{
  mm_cancel *cancel = context;
  if (!mm_cancel_wait(cancel, 20000)) mm_cancel_set(cancel, 1);
  return NULL;
}
int main(int argc, char **argv)
{
  test t;
  mm_error e;
  pthread_t thread;
  int before;
  assert(argc == 3 && mm_initialize());
  memset(&t, 0, sizeof(t));
  t.connection.url = argv[2];
  t.connection.token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  t.connection.cancel = mm_cancel_new(); assert(t.connection.cancel);
  t.store = mm_store_open(argv[1], &e); assert(t.store);
  assert(!pthread_create(&thread, NULL, watchdog, t.connection.cancel));
  mm_events_run(&t.connection, event, &t);
  assert(t.updates == 3 && t.retry >= 1);
  mm_cancel_set(t.connection.cancel, 1); pthread_join(thread, NULL);
  t.phase = 1;
  mm_cancel_set(t.connection.cancel, 0);
  get(&t, "/fixture/mode?value=auth");
  mm_events_run(&t.connection, event, &t); assert(t.auth == 1);
  get(&t, "/fixture/mode?value=missing");
  mm_events_run(&t.connection, event, &t); assert(t.missing == 1);
  before = t.live;
  get(&t, "/fixture/mode?value=redirect");
  mm_events_run(&t.connection, event, &t);
  assert(t.live == before && t.updates == 3);
  mm_cancel_set(t.connection.cancel, 0);
  get(&t, "/fixture/mode?value=wrongtype");
  mm_events_run(&t.connection, event, &t);
  assert(t.live == before && t.updates == 3);
  mm_store_close(t.store); mm_cancel_free(t.connection.cancel);
  puts("PASS: SSE -> durable sync -> private notices; reconnect catch-up, cancellation, auth, 404, redirect and content-type guards");
  return 0;
}
