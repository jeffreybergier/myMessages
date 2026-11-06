#include "mm_private.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv)
{
  mm_error e;
  mm_store *s;
  mm_connection c;
  char *id, *summary;
  assert(argc == 3 && mm_initialize());
  s = mm_store_open(argv[1], &e); assert(s);
  assert(mm_replica_apply(s,"{\"generation\":\"0123456789abcdef0123456789abcdef\",\"token\":\"11111111111111111111111111111111\",\"cursor\":0,\"offset\":1,\"has_more\":false,\"records\":[{\"kind\":\"chat\",\"key\":\"1\",\"data\":{\"id\":1,\"guid\":\"iMessage;+;fixture\"}}]}",1,&e));
  assert(!mm_outbox_enqueue(s,1," \t\n",&e));
  assert(!mm_outbox_enqueue(s,1,"\xc2\xa0\xe3\x80\x80",&e));
  assert(!mm_outbox_enqueue(s,1,"\xf0\x80\x80\x80",&e));
  /* Simulate an invalid operation persisted by the old client. */
  assert(mm_sql(s,"INSERT INTO outbox(id,generation,chat,text,state) VALUES('ffffffffffffffffffffffffffffffff','0123456789abcdef0123456789abcdef','iMessage;+;fixture','   ','queued')",&e));
  id = mm_outbox_enqueue(s,1,"Synthetic valid text",&e); assert(id); mm_free(id);
  c.url=argv[2]; c.token="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"; c.ca_file=NULL; c.cancel=NULL;
  assert(mm_outbox_sync(s,&c,&e));
  summary=mm_outbox_summary(s);
  assert(strstr(summary,"failed: 1") && strstr(summary,"accepted: 1") && !strstr(summary,"queued"));
  mm_free(summary); mm_store_close(s);
  puts("PASS: whitespace/UTF-8 validation, permanent rejection persisted, later queued operation submitted");
  return 0;
}
