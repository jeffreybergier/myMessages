#include "mm_private.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
int main(int argc,char **argv)
{
  mm_store *s;mm_error e;mm_connection c;char *json,*id,*path;struct stat info;cJSON *items;
  assert(argc==3&&mm_initialize());s=mm_store_open(argv[1],&e);assert(s);
  c.url=argv[2];c.token="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";c.ca_file=NULL;c.cancel=NULL;
  assert(mm_sync(s,&c,0,&e));
  json=mm_manage_list(s,"media",0,&e);assert(json);items=cJSON_Parse(json);mm_free(json);
  assert(cJSON_GetArraySize(items)==1);
  id=mm_copy(mm_json_string(cJSON_GetArrayItem(items,0),"id"));cJSON_Delete(items);assert(id);
  path=mm_media_export(s,id,"preview",&e);assert(path&&stat(path,&info)==0&&(info.st_mode&0777)==0600);mm_free(path);
  assert(mm_media_action(s,"pin",id,&e));assert(mm_media_sync(s,&c,&e));
  path=mm_media_export(s,id,"original",&e);assert(path&&stat(path,&info)==0&&info.st_size>0);mm_free(path);
  json=mm_manage_list(s,"media",0,&e);assert(json&&strstr(json,"downloaded")&&strstr(json,"pinned"));mm_free(json);
  /* Network unavailable, but the pinned original and preview remain local. */
  mm_store_close(s);s=mm_store_open(argv[1],&e);assert(s);
  path=mm_media_export(s,id,"original",&e);assert(path);mm_free(path);mm_free(id);mm_store_close(s);
  puts("PASS: C client to actual fake-only Go media server, automatic JPEG preview, on-demand original, pinning, private export, offline reopening");
  return 0;
}
