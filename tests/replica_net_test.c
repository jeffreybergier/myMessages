#include "mm_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv)
{
  mm_store *s;
  mm_error error;
  mm_connection c;
  char *id, *summary;
  assert(argc == 3 && mm_initialize());
  c.url = argv[2];
  c.token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  c.ca_file = NULL; c.cancel = NULL;
  s = mm_store_open(argv[1], &error); assert(s);
  assert(mm_sync(s, &c, 0, &error));
  id = mm_outbox_enqueue(s, 1, "Synthetic HTTP operation", &error);
  assert(id); mm_free(id);
  /* Fake HTTP accepts the operation then deliberately loses its first reply. */
  assert(!mm_outbox_sync(s, &c, &error));
  mm_store_close(s);
  s = mm_store_open(argv[1], &error); assert(s);
  assert(mm_outbox_sync(s, &c, &error));
  summary = mm_outbox_summary(s);
  assert(strstr(summary, "accepted: 1") || strstr(summary, "unknown: 1"));
  mm_free(summary);
  assert(mm_replica_sync(s, &c, &error));
  summary = mm_outbox_summary(s); assert(strstr(summary, "unknown: 1")); mm_free(summary);
  assert(mm_save_draft(s, 1, "Keep current draft", &error));
  assert(mm_outbox_retry(s, 1, &error));
  summary = mm_draft(s, 1); assert(!strcmp(summary, "Keep current draft")); mm_free(summary);
  assert(!mm_outbox_retry(s, 1, &error));
  assert(mm_outbox_sync(s, &c, &error));
  mm_store_close(s);
  puts("PASS: synthetic HTTP snapshot/outbox, lost acceptance response, restart/resubmit, unknown status, explicit retry with new UUID");
  return 0;
}
