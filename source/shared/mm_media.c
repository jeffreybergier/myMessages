#define _POSIX_C_SOURCE 200809L
#include "mm_private.h"
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static int media_id(const char *id)
{
  size_t i;
  if (!id || strlen(id) != 64) return 0;
  for (i=0;i<64;i++) if (!((id[i]>='0'&&id[i]<='9')||(id[i]>='a'&&id[i]<='f'))) return 0;
  return 1;
}
int mm_media_schema(mm_store *s, mm_error *e)
{
  return mm_sql(s,
    "CREATE TABLE IF NOT EXISTS local_media(id TEXT PRIMARY KEY,chat_id INTEGER,message_id INTEGER,"
    "name TEXT,mime TEXT,size INTEGER,availability TEXT,preview INTEGER);"
    "CREATE TABLE IF NOT EXISTS media_cache(id TEXT,variant TEXT,data BLOB,accessed INTEGER,PRIMARY KEY(id,variant));"
    "CREATE TABLE IF NOT EXISTS media_jobs(id TEXT,variant TEXT,state TEXT,error TEXT,PRIMARY KEY(id,variant));"
    "CREATE TABLE IF NOT EXISTS media_pins(id TEXT PRIMARY KEY);"
    "INSERT OR IGNORE INTO replica_meta VALUES('media_budget','67108864');", e);
}
int mm_media_project(mm_store *s, const cJSON *data, mm_error *e)
{
  long long chat,id,size;
  cJSON *items=cJSON_GetObjectItemCaseSensitive(data,"attachments"),*item;
  sqlite3_stmt *q=NULL;
  int ok=0;
  if (!mm_json_id(data,"id",&id)||!mm_json_id(data,"chat_id",&chat)) return 0;
  if (items && (!cJSON_IsArray(items)||cJSON_GetArraySize(items)>64)) return 0;
  if (sqlite3_prepare_v2(s->db,"DELETE FROM local_media WHERE chat_id=? AND message_id=?",-1,&q,NULL)!=SQLITE_OK) goto done;
  sqlite3_bind_int64(q,1,chat);sqlite3_bind_int64(q,2,id);
  if (sqlite3_step(q)!=SQLITE_DONE) goto done;
  sqlite3_finalize(q);q=NULL;
  if (sqlite3_prepare_v2(s->db,"INSERT INTO local_media VALUES(?,?,?,?,?,?,?,?)",-1,&q,NULL)!=SQLITE_OK) goto done;
  cJSON_ArrayForEach(item,items) {
    const char *key=mm_json_string(item,"id");
    /* Older v2 servers may have opaque upstream metadata rather than the
     * canonical attachment contract. Keep text usable; do not fetch paths. */
    if (!key[0] && cJSON_IsObject(item)) continue;
    if (!media_id(key)||!mm_json_id(item,"size",&size)) goto done;
    sqlite3_bind_text(q,1,key,-1,SQLITE_TRANSIENT);sqlite3_bind_int64(q,2,chat);sqlite3_bind_int64(q,3,id);
    sqlite3_bind_text(q,4,mm_json_string(item,"name"),-1,SQLITE_TRANSIENT);
    sqlite3_bind_text(q,5,mm_json_string(item,"mime"),-1,SQLITE_TRANSIENT);sqlite3_bind_int64(q,6,size);
    sqlite3_bind_text(q,7,mm_json_string(item,"availability"),-1,SQLITE_TRANSIENT);
    sqlite3_bind_int(q,8,cJSON_IsTrue(cJSON_GetObjectItemCaseSensitive(item,"preview_available")));
    if (sqlite3_step(q)!=SQLITE_DONE) goto done;
    sqlite3_reset(q);sqlite3_clear_bindings(q);
  }
  ok=1;
 done:
  sqlite3_finalize(q);
  if (!ok) mm_error_set(e,3,"Invalid attachment metadata; previous batch retained.");
  return ok;
}
int mm_media_rebuild(mm_store *s, mm_error *e)
{
  sqlite3_stmt *q=NULL;
  int rc,ok=0;
  if (!mm_sql(s,"DELETE FROM local_media",e)) return 0;
  if (sqlite3_prepare_v2(s->db,"SELECT data FROM replica_records WHERE kind='message'",-1,&q,NULL)!=SQLITE_OK) return 0;
  while ((rc=sqlite3_step(q))==SQLITE_ROW) {
    cJSON *data=cJSON_Parse((const char *)sqlite3_column_text(q,0));
    ok=mm_media_project(s,data,e);cJSON_Delete(data);
    if (!ok) break;
  }
  ok=rc==SQLITE_DONE;sqlite3_finalize(q);return ok;
}
char *mm_media_list(mm_store *s,size_t offset,mm_error *e)
{
  sqlite3_stmt *q=NULL;
  cJSON *array=cJSON_CreateArray();
  char *json=NULL;
  int rc;
  if (!array||sqlite3_prepare_v2(s->db,
    "SELECT m.id,m.name,m.availability,m.size,m.mime,m.chat_id,"
    "COALESCE((SELECT state FROM media_jobs WHERE id=m.id AND variant='original'),'not downloaded'),"
    "EXISTS(SELECT 1 FROM media_cache WHERE id=m.id AND variant='original'),"
    "EXISTS(SELECT 1 FROM media_cache WHERE id=m.id AND variant='preview'),"
    "EXISTS(SELECT 1 FROM media_pins WHERE id=m.id),"
    "COALESCE((SELECT state FROM media_jobs WHERE id=m.id AND variant='preview'),'not downloaded') "
    "FROM (SELECT * FROM local_media UNION ALL "
    "SELECT c.id,0,0,'Retained media (no current message)','application/octet-stream',SUM(length(c.data)),"
    "'no_current_upstream_record',0 FROM media_cache c WHERE c.id NOT IN (SELECT id FROM local_media) GROUP BY c.id) m "
    "ORDER BY chat_id,message_id,id LIMIT 50 OFFSET ?",
    -1,&q,NULL)!=SQLITE_OK) goto done;
  sqlite3_bind_int64(q,1,(sqlite3_int64)offset);
  while ((rc=sqlite3_step(q))==SQLITE_ROW) {
    cJSON *item=cJSON_CreateObject();char detail[2048];
    const char *state=sqlite3_column_int(q,7)?"downloaded":(const char *)sqlite3_column_text(q,6);
    if (!item) goto done;
    snprintf(detail,sizeof(detail),"Chat %lld • %s • %lld bytes\nOriginal: %s\nJPEG preview: %s\nUpstream: %s\nKeep offline: %s\nOnly JPEG previews are displayed inline. Originals are exported explicitly.",
      (long long)sqlite3_column_int64(q,5),sqlite3_column_text(q,4),(long long)sqlite3_column_int64(q,3),state,
      sqlite3_column_int(q,8)?"downloaded":(const char *)sqlite3_column_text(q,10),sqlite3_column_text(q,2),sqlite3_column_int(q,9)?"pinned":"no");
    cJSON_AddStringToObject(item,"id",(const char *)sqlite3_column_text(q,0));
    cJSON_AddStringToObject(item,"title",(const char *)sqlite3_column_text(q,1));
    cJSON_AddStringToObject(item,"state",state);cJSON_AddStringToObject(item,"detail",detail);
    cJSON_AddItemToArray(array,item);
  }
  if (rc==SQLITE_DONE) json=cJSON_PrintUnformatted(array);
 done:
  sqlite3_finalize(q);cJSON_Delete(array);
  if (!json) mm_error_set(e,3,"Cannot load attachment metadata.");
  return json;
}
static int job(mm_store *s,const char *id,const char *variant,const char *state,const char *error)
{
  sqlite3_stmt *q=NULL;int ok=0;
  if (sqlite3_prepare_v2(s->db,"INSERT OR REPLACE INTO media_jobs VALUES(?,?,?,?)",-1,&q,NULL)==SQLITE_OK) {
    sqlite3_bind_text(q,1,id,-1,SQLITE_TRANSIENT);sqlite3_bind_text(q,2,variant,-1,SQLITE_TRANSIENT);
    sqlite3_bind_text(q,3,state,-1,SQLITE_TRANSIENT);sqlite3_bind_text(q,4,error,-1,SQLITE_TRANSIENT);
    ok=sqlite3_step(q)==SQLITE_DONE;
  }
  sqlite3_finalize(q);return ok;
}
/* Export names are application-owned, never source filenames/paths. A private
 * derived file is disposable; the database is the authoritative cache. */
static char *media_path(mm_store *s,const char *id,const char *variant)
{
  const char *database=sqlite3_db_filename(s->db,"main"),*slash;
  char *path;size_t prefix;
  if (!media_id(id)||(!strcmp(variant,"original")?0:strcmp(variant,"preview"))||!database) return NULL;
  slash=strrchr(database,'/');prefix=slash?(size_t)(slash-database+1):0;
  path=malloc(prefix+100);
  if (path) snprintf(path,prefix+100,"%.*smedia-%s-%s.%s",(int)prefix,database,id,variant,!strcmp(variant,"preview")?"jpg":"bin");
  return path;
}
int mm_media_trim(mm_store *s,mm_error *e)
{
  sqlite3_stmt *q=NULL;long long used=0,budget=0;int ok=0;
  for (;;) {
    char *id=NULL,*variant=NULL,*path;
    if (sqlite3_prepare_v2(s->db,"SELECT COALESCE(SUM(length(data)),0),COALESCE((SELECT CAST(value AS INTEGER) FROM replica_meta WHERE key='media_budget'),67108864) FROM media_cache",-1,&q,NULL)!=SQLITE_OK) goto done;
    if (sqlite3_step(q)!=SQLITE_ROW) goto done;
    used=sqlite3_column_int64(q,0);budget=sqlite3_column_int64(q,1);sqlite3_finalize(q);q=NULL;
    if (used<=budget) {ok=1;break;}
    if (sqlite3_prepare_v2(s->db,"SELECT id,variant FROM media_cache WHERE id NOT IN (SELECT id FROM media_pins) ORDER BY accessed,id,variant LIMIT 1",-1,&q,NULL)!=SQLITE_OK) goto done;
    if (sqlite3_step(q)==SQLITE_ROW) {id=mm_copy((const char *)sqlite3_column_text(q,0));variant=mm_copy((const char *)sqlite3_column_text(q,1));}
    sqlite3_finalize(q);q=NULL;
    if (!id||!variant) {free(id);free(variant);ok=1;break;} /* pinned content wins */
    if (sqlite3_prepare_v2(s->db,"DELETE FROM media_cache WHERE id=? AND variant=?",-1,&q,NULL)==SQLITE_OK) {
      sqlite3_bind_text(q,1,id,-1,SQLITE_TRANSIENT);sqlite3_bind_text(q,2,variant,-1,SQLITE_TRANSIENT);
      ok=sqlite3_step(q)==SQLITE_DONE;
    }
    sqlite3_finalize(q);q=NULL;
    path=media_path(s,id,variant);if (ok&&path) unlink(path);
    if (ok) job(s,id,variant,"evicted","");
    free(path);free(id);free(variant);if (!ok) break;
  }
 done:
  sqlite3_finalize(q);if (!ok) mm_error_set(e,3,"Could not enforce the media cache budget.");return ok;
}
int mm_media_action(mm_store *s,const char *action,const char *id,mm_error *e)
{
  sqlite3_stmt *q=NULL;int ok=0;
  if (!strcmp(action,"budget")) {
    char *end=NULL;long mb=strtol(id,&end,10);
    if (!id[0]||!end||*end||mb<8||mb>2048) goto done;
    if (sqlite3_prepare_v2(s->db,"INSERT OR REPLACE INTO replica_meta VALUES('media_budget',?)",-1,&q,NULL)==SQLITE_OK) {
      sqlite3_bind_int64(q,1,(sqlite3_int64)mb*1024*1024);ok=sqlite3_step(q)==SQLITE_DONE;
    }
  } else if (media_id(id)) {
    if (!strcmp(action,"pin")||!strcmp(action,"unpin")) {
      if (sqlite3_prepare_v2(s->db,!strcmp(action,"pin")?
          "INSERT OR IGNORE INTO media_pins SELECT id FROM local_media WHERE id=?":"DELETE FROM media_pins WHERE id=?",-1,&q,NULL)==SQLITE_OK) {
        sqlite3_bind_text(q,1,id,-1,SQLITE_TRANSIENT);ok=sqlite3_step(q)==SQLITE_DONE;
      }
      if (ok&&!strcmp(action,"pin")) ok=job(s,id,"original","queued","");
    } else if (!strcmp(action,"download")||!strcmp(action,"preview")) ok=job(s,id,!strcmp(action,"preview")?"preview":"original","queued","");
  }
 done:
  sqlite3_finalize(q);
  if (ok) ok=mm_media_trim(s,e);
  if (!ok) mm_error_set(e,3,"Cannot update media preference. Budget must be 8–2048 MB.");
  return ok;
}
char *mm_media_export(mm_store *s,const char *id,const char *variant,mm_error *e)
{
  sqlite3_stmt *q=NULL;char *path=media_path(s,id,variant);FILE *file=NULL;int ok=0;
  if (!path) return NULL;
  if (sqlite3_prepare_v2(s->db,"SELECT data FROM media_cache WHERE id=? AND variant=?",-1,&q,NULL)!=SQLITE_OK) goto done;
  sqlite3_bind_text(q,1,id,-1,SQLITE_TRANSIENT);sqlite3_bind_text(q,2,variant,-1,SQLITE_TRANSIENT);
  if (sqlite3_step(q)!=SQLITE_ROW) goto done;
  /* Remove only our exact generated name, so a symlink is not followed. */
  unlink(path);file=fopen(path,"wb");if (!file) goto done;
  if (chmod(path,0600)!=0) goto done;
  ok=fwrite(sqlite3_column_blob(q,0),1,(size_t)sqlite3_column_bytes(q,0),file)==(size_t)sqlite3_column_bytes(q,0);
 done:
  if (file&&fclose(file)!=0) ok=0;
  sqlite3_finalize(q);
  if (!ok) {unlink(path);free(path);mm_error_set(e,3,"Download this attachment before exporting it.");return NULL;}
  if (sqlite3_prepare_v2(s->db,"UPDATE media_cache SET accessed=? WHERE id=? AND variant=?",-1,&q,NULL)==SQLITE_OK) {
    sqlite3_bind_int64(q,1,(sqlite3_int64)time(NULL));sqlite3_bind_text(q,2,id,-1,SQLITE_TRANSIENT);sqlite3_bind_text(q,3,variant,-1,SQLITE_TRANSIENT);
    sqlite3_step(q);
  }
  sqlite3_finalize(q);
  return path;
}
char *mm_storage_status(mm_store *s)
{
  sqlite3_stmt *q=NULL;char text[256]="Media storage unavailable";
  if (sqlite3_prepare_v2(s->db,"SELECT COALESCE(SUM(length(data)),0),COALESCE(SUM(CASE WHEN id IN (SELECT id FROM media_pins) THEN length(data) ELSE 0 END),0),COALESCE((SELECT CAST(value AS INTEGER) FROM replica_meta WHERE key='media_budget'),67108864) FROM media_cache",-1,&q,NULL)==SQLITE_OK && sqlite3_step(q)==SQLITE_ROW) {
    long long used=sqlite3_column_int64(q,0),pinned=sqlite3_column_int64(q,1),budget=sqlite3_column_int64(q,2);
    snprintf(text,sizeof(text),"Media: %.1f MB cached / %.0f MB budget; %.1f MB pinned%s. Exports and SQLite overhead are additional.",used/1048576.0,budget/1048576.0,pinned/1048576.0,used>budget?" (over budget; pins retained)":"");
  }
  sqlite3_finalize(q);return mm_copy(text);
}
int mm_media_sync(mm_store *s,const mm_connection *c,mm_error *e)
{
  int pass;
  /* Small thumbnails only, at most two transfers per foreground pass. Failed
   * automatic jobs are not spun forever; explicit user action retries them. */
  if (!mm_sql(s,"INSERT OR IGNORE INTO media_jobs SELECT id,'preview','queued','' FROM local_media WHERE preview=1 AND id NOT IN (SELECT id FROM media_cache WHERE variant='preview')",e)) return 0;
  for (pass=0;pass<2;pass++) {
    sqlite3_stmt *q=NULL;char *id=NULL,*variant=NULL,*availability=NULL,*bytes=NULL;size_t length=0;int preview=0,ok=0;char route[128];
    if (sqlite3_prepare_v2(s->db,"SELECT j.id,j.variant,m.availability,m.preview FROM media_jobs j LEFT JOIN local_media m ON m.id=j.id WHERE j.state IN ('queued','downloading') ORDER BY j.rowid LIMIT 1",-1,&q,NULL)!=SQLITE_OK) return 0;
    if (sqlite3_step(q)==SQLITE_ROW) {
      id=mm_copy((const char *)sqlite3_column_text(q,0));variant=mm_copy((const char *)sqlite3_column_text(q,1));availability=mm_copy((const char *)sqlite3_column_text(q,2));preview=sqlite3_column_int(q,3);
    }
    sqlite3_finalize(q);q=NULL;
    if (!id) {free(variant);free(availability);break;}
    if (!variant||!availability) goto done;
    if (strcmp(availability,"available")||(!strcmp(variant,"preview")&&!preview)) {ok=job(s,id,variant,"unavailable","Upstream bytes or compatible preview unavailable");goto done;}
    if (!job(s,id,variant,"downloading","")) goto done;
    snprintf(route,sizeof(route),"/v2/media/%s/%s",id,variant);
    bytes=mm_http_bytes(c,route,&length,e);
    if (!bytes) {job(s,id,variant,e&&e->code==404?"unavailable":"failed","Download failed; explicit retry available");goto done;}
    if (!strcmp(variant,"preview")&&(length>256*1024||length<3||(unsigned char)bytes[0]!=0xff||(unsigned char)bytes[1]!=0xd8||(unsigned char)bytes[2]!=0xff)) {job(s,id,variant,"failed","Invalid JPEG preview");goto done;}
    if (!mm_sql(s,"BEGIN IMMEDIATE",e)) goto done;
    if (sqlite3_prepare_v2(s->db,"INSERT OR REPLACE INTO media_cache SELECT id,?,?,? FROM local_media WHERE id=?",-1,&q,NULL)==SQLITE_OK) {
      sqlite3_bind_text(q,1,variant,-1,SQLITE_TRANSIENT);sqlite3_bind_blob(q,2,bytes,(int)length,SQLITE_TRANSIENT);
      sqlite3_bind_int64(q,3,(sqlite3_int64)time(NULL));sqlite3_bind_text(q,4,id,-1,SQLITE_TRANSIENT);
      ok=sqlite3_step(q)==SQLITE_DONE&&sqlite3_changes(s->db)==1;
    }
    sqlite3_finalize(q);q=NULL;
    if (ok) ok=job(s,id,variant,"downloaded","");
    if (ok) ok=mm_media_trim(s,e);
    if (ok) ok=mm_sql(s,"COMMIT",e);
    if (!ok) sqlite3_exec(s->db,"ROLLBACK",NULL,NULL,NULL);
 done:
    sqlite3_finalize(q);free(id);free(variant);free(availability);free(bytes);
    if (!ok) return 0;
  }
  return 1;
}
