#include "mm_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define GEN "0123456789abcdef0123456789abcdef"
#define TOKEN "11111111111111111111111111111111"
int main(int argc, char **argv)
{
  mm_error error;
  mm_store *s;
  char *text, *id;
  const char *first = "{\"generation\":\"" GEN "\",\"token\":\"" TOKEN "\","
    "\"cursor\":2,\"offset\":1,\"has_more\":true,\"records\":["
    "{\"kind\":\"chat\",\"key\":\"1\",\"data\":{\"id\":1,\"guid\":\"iMessage;+;fixture\",\"name\":\"Fixture\"}}]}";
  const char *last = "{\"generation\":\"" GEN "\",\"token\":\"" TOKEN "\","
    "\"cursor\":2,\"offset\":2,\"has_more\":false,\"records\":["
    "{\"kind\":\"message\",\"key\":\"1:1\",\"data\":{\"id\":1,\"chat_id\":1,\"guid\":\"fixture-message\",\"text\":\"Synthetic only\"}}]}";
  assert(argc == 2 && mm_initialize());
  s = mm_store_open(argv[1], &error); assert(s);
  assert(mm_save_draft(s, 1, "Draft survives bootstrap", &error));
  assert(mm_replica_apply(s, first, 1, &error));
  assert(mm_message_count(s, 1) == 0);
  mm_store_close(s);
  s = mm_store_open(argv[1], &error); assert(s);
  assert(mm_replica_apply(s, last, 1, &error));
  assert(mm_message_count(s, 1) == 1);
  assert(!mm_replica_apply(s,
    "{\"generation\":\"" GEN "\",\"cursor\":4,\"has_more\":false,\"changes\":["
    "{\"seq\":3,\"kind\":\"message\",\"key\":\"1:1\",\"deleted\":true},"
    "{\"seq\":4,\"kind\":\"invalid\",\"key\":\"1\",\"data\":{}}]}", 0, &error));
  assert(mm_message_count(s, 1) == 1);
  assert(mm_replica_apply(s,
    "{\"generation\":\"" GEN "\",\"cursor\":3,\"has_more\":false,\"changes\":["
    "{\"seq\":3,\"kind\":\"message\",\"key\":\"1:1\",\"deleted\":true}]}", 0, &error));
  assert(mm_message_count(s, 1) == 0);
  id = mm_outbox_enqueue(s, 1, "Synthetic queued text", &error); assert(id && strlen(id) == 32); mm_free(id);
  text = mm_draft(s, 1); assert(text && !text[0]); mm_free(text);
  text = mm_outbox_summary(s); assert(strstr(text, "queued: 1")); mm_free(text);
  mm_store_close(s);
  s = mm_store_open(argv[1], &error); assert(s);
  text = mm_outbox_summary(s); assert(strstr(text, "queued: 1")); mm_free(text);
  assert(!mm_outbox_enqueue(s, 999, "wrong target", &error));
  assert(!mm_replica_apply(s,
    "{\"generation\":\"ffffffffffffffffffffffffffffffff\",\"cursor\":4,\"has_more\":false,\"changes\":[]}", 0, &error));
  assert(mm_save_draft(s, 1, "Keep during resnapshot", &error));
  assert(mm_replica_apply(s,
    "{\"generation\":\"" GEN "\",\"token\":\"22222222222222222222222222222222\",\"cursor\":3,\"offset\":1,\"has_more\":false,\"records\":["
    "{\"kind\":\"chat\",\"key\":\"1\",\"data\":{\"id\":1,\"guid\":\"iMessage;+;fixture\"}}]}", 1, &error));
  text = mm_draft(s, 1); assert(!strcmp(text, "Keep during resnapshot")); mm_free(text);
  assert(mm_replica_apply(s,
    "{\"generation\":\"ffffffffffffffffffffffffffffffff\",\"token\":\"33333333333333333333333333333333\",\"cursor\":0,\"offset\":1,\"has_more\":false,\"records\":["
    "{\"kind\":\"chat\",\"key\":\"1\",\"data\":{\"id\":1,\"guid\":\"iMessage;+;different\"}}]}", 1, &error));
  text = mm_draft(s, 1); assert(!text[0]); mm_free(text);
  text = mm_outbox_summary(s); assert(strstr(text, "unknown: 1")); mm_free(text);
  assert(!mm_outbox_retry(s, 1, &error));
  mm_store_close(s);
  puts("PASS: durable snapshot restart, atomic batch rollback/deletion, generation isolation, persistent outbox (no network dispatch)");
  return 0;
}
