#include "mm_private.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define GEN "0123456789abcdef0123456789abcdef"
static long long scalar(mm_store *s,const char *sql)
{
  sqlite3_stmt *q=NULL;long long value;
  assert(sqlite3_prepare_v2(s->db,sql,-1,&q,NULL)==SQLITE_OK);
  assert(sqlite3_step(q)==SQLITE_ROW);value=sqlite3_column_int64(q,0);sqlite3_finalize(q);return value;
}
int main(int argc,char **argv)
{
  mm_store *s;mm_error e;char sql[1024],*text,*id;int n;
  assert(argc==2&&mm_initialize());s=mm_store_open(argv[1],&e);assert(s);
  assert(mm_save_draft(s,1,"quarantined original",&e));
  assert(mm_replica_apply(s,"{\"generation\":\"" GEN "\",\"token\":\"11111111111111111111111111111111\",\"cursor\":0,\"offset\":1,\"has_more\":false,\"records\":[{\"kind\":\"chat\",\"key\":\"1\",\"data\":{\"id\":1,\"guid\":\"iMessage;+;fixture\",\"name\":\"Synthetic\"}}]}",1,&e));
  assert(mm_save_draft_expected(s,1,"current",GEN,&e));
  assert(!mm_save_draft_expected(s,1,"wrong generation","old",&e));
  assert(mm_manage_action(s,"recover","legacy:1",1,GEN,&e));
  text=mm_draft(s,1);assert(!strcmp(text,"current\n\nquarantined original"));mm_free(text);
  assert(scalar(s,"SELECT count(*) FROM orphan_drafts")==1);
  assert(!mm_outbox_enqueue_expected(s,1,"wrong destination generation","old",&e));
  id=mm_outbox_enqueue_expected(s,1,"local only",GEN,&e);assert(id);
  assert(mm_manage_action(s,"discard",id,1,GEN,&e));mm_free(id);
  id=mm_outbox_enqueue_expected(s,1,"may have been accepted",GEN,&e);assert(id);
  assert(mm_note_submission(s,id));assert(!mm_manage_action(s,"discard",id,1,GEN,&e));
  assert(mm_outbox_failure(s,id,400,1,&e));
  assert(scalar(s,"SELECT count(*) FROM outbox WHERE state='unknown'")==1);
  mm_free(id);
  for(n=1;n<=250;n++) {
    snprintf(sql,sizeof(sql),"INSERT INTO messages VALUES(1,%d,'guid-%d','Synthetic','Message-%03d','2020-%09d',0)",n,n,n,n);
    assert(mm_sql(s,sql,&e));
  }
  assert(mm_mark_read(s,1,&e));assert(mm_browse_capture(s,1,0,&e));assert(mm_browse_capture(s,1,100,&e));
  assert(scalar(s,"SELECT MIN(id) FROM local_pages WHERE page=100")==51);
  assert(scalar(s,"SELECT MAX(id) FROM local_pages WHERE page=100")==150);
  assert(mm_sql(s,"INSERT INTO messages VALUES(1,251,'new','Synthetic','NEW MESSAGE','2020-000000251',0);INSERT INTO messages VALUES(1,999,'backfill','Synthetic','BACKFILL','2020-000000149a',0)",&e));
  assert(mm_browse_capture(s,1,100,&e));
  assert(scalar(s,"SELECT count(*) FROM local_pages WHERE page=100")==100);
  text=mm_render_page(s,1,100,100,"Synthetic",&e);assert(text);
  assert(strstr(text,"Message-051")&&strstr(text,"Message-150")&&!strstr(text,"NEW MESSAGE")&&!strstr(text,"BACKFILL"));mm_free(text);
  {
    mm_rows *rows=mm_rows_open(argv[1],"",&e);size_t count=0;mm_chat *chats=mm_rows_page(rows,0,32,&count,&e);
    assert(chats&&count==1&&chats[0].unread==1);mm_chats_free(chats,count);mm_rows_close(rows);
  }
  text=mm_manage_list(s,"coverage",0,&e);assert(text&&strstr(text,"252")&&strstr(text,"not prove"));mm_free(text);
  assert(mm_sync_record(s,"{\"upstream\":{\"state\":\"unavailable\",\"scan\":\"catching_up\",\"last_success\":123}}",&e));
  text=mm_sync_status(s);assert(text&&strstr(text,"unavailable")&&strstr(text,"catching_up"));mm_free(text);
  assert(mm_sql(s,"INSERT INTO media_cache VALUES('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa','original',zeroblob(9000000),1);INSERT INTO media_pins VALUES('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');INSERT INTO media_cache VALUES('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb','original',zeroblob(1000),0)",&e));
  assert(mm_media_action(s,"budget","8",&e));
  assert(scalar(s,"SELECT count(*) FROM media_cache")==1);
  assert(scalar(s,"SELECT length(data) FROM media_cache")==9000000);
  mm_store_close(s);s=mm_store_open(argv[1],&e);assert(s);
  assert(scalar(s,"SELECT id FROM read_positions WHERE chat_id=1")==250);
  text=mm_sync_status(s);assert(text&&strstr(text,"catching_up"));mm_free(text);
  mm_store_close(s);
  puts("PASS: generation-guarded writes, draft recovery, safe discard, stable pages during arrivals/backfill, local reads, coverage, freshness persistence, pinned budget protection");
  return 0;
}
