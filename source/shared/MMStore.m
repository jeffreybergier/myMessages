#import "MMStore.h"
#import "XPFoundation.h"
#import <AIKeychainStore.h>
#import <AltivecCore.h>
#include "mm_core.h"
#include <cJSON.h>
#include <string.h>

NSString * const MMStoreDidChangeNotification = @"MMStoreDidChange";

@interface MMStore (Private)
- (BOOL)openProfile;
- (void)publish;
- (void)renderLocal;
- (void)syncWorker:(NSDictionary *)request;
- (void)syncFinished:(NSDictionary *)result;
- (void)timerFired:(NSTimer *)timer;
- (void)refreshKeepingPage;
@end

@implementation MMStore
+ (void)initialize;
{
  if (self == [MMStore class]) mm_initialize();
}
- (id)init;
{
  self = [super init];
  if (self) {
    NSDictionary *environment = [[NSProcessInfo processInfo] environment];
    NSString *testPath = [environment objectForKey:@"MYMESSAGES_TEST_CONFIG"];
    NSDictionary *test = [testPath length] ? [NSDictionary dictionaryWithContentsOfFile:testPath] : nil;
    NSString *root = [environment objectForKey:@"MYMESSAGES_DATA_DIR"];
    if (![root length]) {
      NSArray *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
      root = [[paths objectAtIndex:0] stringByAppendingPathComponent:@"myMessages"];
    }
    root_ = [root copy];
    demo_ = [[environment objectForKey:@"MYMESSAGES_DEMO"] isEqualToString:@"1"];
    url_ = [(test ? [test objectForKey:@"url"] : [[NSUserDefaults standardUserDefaults] stringForKey:@"serverURL"]) copy];
    if (test) token_ = [[test objectForKey:@"token"] copy];
    else if ([url_ length] && !demo_) {
      AIKeychainStore *keychain = [[AIKeychainStore alloc] initWithService:@"com.jeffburg.myMessages.server"];
      token_ = [[keychain stringForKey:url_ error:NULL] copy];
      [keychain release];
    }
    filter_ = [@"" copy];
    title_ = [@"myMessages" copy];
    chatID_ = [[NSNumber alloc] initWithInt:0];
    cancel_ = mm_cancel_new();
    displayLimit_ = 100;
    [self openProfile];
  }
  return self;
}
- (void)dealloc;
{
  [self invalidate];
  [rows_ invalidatePages]; [rows_ release];
  mm_store_close(local_); mm_cancel_free(cancel_);
  [root_ release]; [profile_ release]; [path_ release]; [url_ release];
  [token_ release]; [status_ release]; [filter_ release]; [title_ release];
  [html_ release]; [lastSync_ release]; [replicaIdentity_ release]; [chatID_ release];
  [super dealloc];
}
- (void)invalidate;
{
  invalidated_ = YES;
  mm_cancel_set(cancel_, 1);
  [timer_ invalidate]; [timer_ release]; timer_ = nil;
}
- (BOOL)openProfile;
{
  char key[65];
  draftRevision_++;
  mm_error error;
  NSString *name;
  mm_endpoint_key([url_ length] ? [url_ UTF8String] : "unconfigured", key);
  name = demo_ ? @"demo" : [NSString stringWithUTF8String:key];
  [profile_ release]; profile_ = [[root_ stringByAppendingPathComponent:name] copy];
  [path_ release]; path_ = [[profile_ stringByAppendingPathComponent:@"messages.sqlite"] copy];
  if (![[NSFileManager defaultManager] fileExistsAtPath:profile_]) {
    if (![[NSFileManager defaultManager] XP_createPrivateDirectory:profile_]) {
      [status_ release]; status_ = [@"Cannot create the private cache directory." copy]; return NO;
    }
  }
  mm_store_close(local_); local_ = mm_store_open([path_ fileSystemRepresentation], &error);
  if (!local_) { [status_ release]; status_ = [[NSString stringWithUTF8String:error.message] copy]; return NO; }
  {
    char *identity = mm_replica_identity(local_);
    [replicaIdentity_ release]; replicaIdentity_ = [[NSString stringWithUTF8String:identity ? identity : ""] copy];
    mm_free(identity); mm_browse_clear(local_, &error);
  }
  if (demo_) {
    NSString *fixture = [NSString stringWithContentsOfFile:[[NSBundle mainBundle] pathForResource:@"demo" ofType:@"json"]
      encoding:NSUTF8StringEncoding error:NULL];
    if (![fixture length] || !mm_seed(local_, [fixture UTF8String], &error)) {
      [status_ release]; status_ = [@"The bundled demo could not be loaded." copy]; return NO;
    }
  }
  [rows_ invalidatePages]; [rows_ release];
  rows_ = [[MMRows alloc] initWithPath:path_ filter:filter_];
  [chatID_ release]; chatID_ = [[NSNumber alloc] initWithInt:0];
  messageOffset_ = 0;
  [title_ release]; title_ = [@"myMessages" copy];
  [lastSync_ release]; lastSync_ = nil;
  [html_ release]; html_ = nil;
  [status_ release];
  if (demo_) status_ = [@"Offline demo • synthetic messages only" copy];
  else { char *text = mm_sync_status(local_); status_ = [[NSString stringWithUTF8String:text ? text : "Cache available offline"] copy]; mm_free(text); }
  [self renderLocal];
  return YES;
}
- (void)publish;
{
  if (!invalidated_) [[NSNotificationCenter defaultCenter]
    postNotificationName:MMStoreDidChangeNotification object:self];
}
- (MMRows *)chatRows;
{
  return rows_;
}
- (NSNumber *)selectedChatID;
{
  return chatID_;
}
- (NSString *)selectedTitle;
{
  return title_;
}
- (NSString *)status;
{
  return status_ ? status_ : @"";
}
- (NSString *)serverURL;
{
  return url_ ? url_ : @"";
}
- (NSString *)token;
{
  return token_ ? token_ : @"";
}
- (BOOL)isBusy;
{
  return busy_;
}
- (BOOL)isDemo;
{
  return demo_;
}
- (BOOL)isConfigured;
{
  return [url_ length] && [token_ length] && !demo_;
}
- (NSURL *)profileURL;
{
  return [NSURL fileURLWithPath:root_];
}
- (NSUInteger)transcriptRevision;
{
  return renderRevision_;
}
- (NSURL *)transcriptURL;
{
  return [NSURL fileURLWithPath:[profile_ stringByAppendingPathComponent:@"transcript.html"]];
}
- (void)start;
{
  if (invalidated_ || timer_) return;
  paused_ = NO;
  timer_ = [[NSTimer scheduledTimerWithTimeInterval:20 target:self
    selector:@selector(timerFired:) userInfo:nil repeats:YES] retain];
  if ([self isConfigured]) [self refresh];
}
- (void)pause;
{
  paused_ = YES; pending_ = NO; mm_cancel_set(cancel_, 1);
  [timer_ invalidate]; [timer_ release]; timer_ = nil;
}
- (void)timerFired:(NSTimer *)timer;
{
  (void)timer;
  if (!busy_ && [self isConfigured]) [self refreshKeepingPage];
}
- (void)renderLocal;
{
  mm_error error;
  char *rendered;
  NSString *html;
  if (!local_) return;
  { char *identity = mm_replica_identity(local_);
    BOOL same = identity && replicaIdentity_ && !strcmp(identity, [replicaIdentity_ UTF8String]);
    mm_free(identity); if (!same) return; }
  rendered = mm_render_page(local_, [chatID_ longLongValue], (size_t)displayLimit_,
    (size_t)messageOffset_, [title_ UTF8String], &error);
  if (!rendered) return;
  html = [NSString stringWithUTF8String:rendered]; mm_free(rendered);
  if (html && (!html_ || ![html isEqualToString:html_])) {
    if ([html writeToFile:[[self transcriptURL] path] atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
      [html_ release]; html_ = [html copy]; renderRevision_++;
    }
  }
}
- (void)selectChat:(NSDictionary *)chat;
{
  NSNumber *identifier = [chat objectForKey:@"id"];
  if (!identifier || [identifier isEqual:chatID_]) return;
  generation_++; displayLimit_ = 100; messageOffset_ = 0;
  if (local_) { mm_error error; mm_browse_clear(local_, &error); mm_mark_read_expected(local_, [identifier longLongValue], [replicaIdentity_ UTF8String], &error); }
  [chatID_ release]; chatID_ = [identifier retain];
  [title_ release]; title_ = [[chat objectForKey:@"title"] copy];
  { MMRows *rows = [[MMRows alloc] initWithPath:path_ filter:filter_];
    if (rows) { [rows_ invalidatePages]; [rows_ release]; rows_ = rows; } }
  [self renderLocal]; [self publish];
  if ([self isConfigured]) [self refresh];
}
- (void)setFilter:(NSString *)filter;
{
  MMRows *rows;
  if ([filter isEqualToString:filter_] || !local_) return;
  rows = [[MMRows alloc] initWithPath:path_ filter:filter];
  if (!rows) return;
  generation_++;
  [filter_ release]; filter_ = [filter copy];
  [rows_ invalidatePages]; [rows_ release]; rows_ = rows;
  [self publish];
}
- (BOOL)canShowMore;
{
  return local_ && mm_browse_has_more(local_, [chatID_ longLongValue], (size_t)messageOffset_);
}
- (BOOL)canShowNewer;
{
  return messageOffset_ > 0;
}
- (void)showMore;
{
  mm_error error;
  if (![self canShowMore]) return;
  if ((!messageOffset_ && !mm_browse_capture(local_, [chatID_ longLongValue], 0, &error)) ||
      !mm_browse_capture(local_, [chatID_ longLongValue], (size_t)(messageOffset_ + displayLimit_), &error)) return;
  messageOffset_ += displayLimit_;
  [self renderLocal]; [self publish];
}
- (void)showNewer;
{
  if (![self canShowNewer]) return;
  messageOffset_ -= MIN(messageOffset_, displayLimit_);
  if (!messageOffset_) { mm_error error; mm_browse_clear(local_, &error); }
  [self renderLocal]; [self publish];
}
- (NSString *)draft;
{
  char *text;
  NSString *value;
  if (!local_) return @"";
  text = mm_draft(local_, [chatID_ longLongValue]);
  value = text ? [NSString stringWithUTF8String:text] : @"";
  mm_free(text); return value ? value : @"";
}
- (BOOL)saveDraft:(NSString *)text;
{
  mm_error error;
  if (!local_ || !mm_save_draft_expected(local_, [chatID_ longLongValue], [text UTF8String], [replicaIdentity_ UTF8String], &error)) return NO;
  return YES;
}
- (NSString *)outboxSummary;
{
  char *text = local_ ? mm_outbox_summary(local_) : NULL;
  NSString *value = text ? [NSString stringWithUTF8String:text] : @"Outbox unavailable";
  mm_free(text); return value;
}
- (BOOL)retryLastSend:(NSString **)outError;
{
  mm_error error;
  if (!local_ || demo_ || busy_ || invalidated_) {
    if (outError) *outError = @"Wait for sync to finish before retrying.";
    return NO;
  }
  if (!mm_outbox_retry(local_, [chatID_ longLongValue], &error)) {
    if (outError) *outError = [NSString stringWithUTF8String:error.message];
    return NO;
  }
  [self publish]; [self refresh]; return YES;
}
- (BOOL)queueDraft:(NSString **)outError;
{
  mm_error error;
  char *identifier;
  if (!local_ || demo_ || invalidated_) {
    if (outError) *outError = @"Open a synchronized iMessage conversation before queueing.";
    return NO;
  }
  identifier = mm_outbox_enqueue_expected(local_, [chatID_ longLongValue],
    [[self draft] UTF8String], [replicaIdentity_ UTF8String], &error);
  if (!identifier) {
    if (outError) *outError = [NSString stringWithUTF8String:error.message];
    return NO;
  }
  mm_free(identifier); draftRevision_++; [self publish]; [self refreshKeepingPage]; return YES;
}
- (void)cancelSync;
{
  pending_ = NO; mm_cancel_set(cancel_, 1);
}
- (void)refresh;
{
  if (messageOffset_ && local_) {
    mm_error error; messageOffset_ = 0; mm_browse_clear(local_, &error);
    [self renderLocal]; [self publish];
  }
  [self refreshKeepingPage];
}
- (void)refreshKeepingPage;
{
  NSDictionary *request;
  if (invalidated_ || paused_ || !local_ || !cancel_) return;
  if (demo_) { [self renderLocal]; [self publish]; return; }
  if (![self isConfigured]) {
    [status_ release]; status_ = [@"Connect your Mac in Settings to download messages." copy];
    [self publish]; return;
  }
  if (busy_) { pending_ = YES; return; }
  busy_ = YES; pending_ = NO; mm_cancel_set(cancel_, 0);
  [status_ release]; status_ = [@"Syncing through imsg… your cached messages are available" copy];
  request = [NSDictionary dictionaryWithObjectsAndKeys:path_, @"path", url_, @"url", token_, @"token",
    chatID_, @"chat", title_, @"title", filter_, @"filter",
    [NSNumber numberWithUnsignedLong:(unsigned long)generation_], @"generation",
    [NSNumber numberWithUnsignedLong:(unsigned long)displayLimit_], @"limit", nil];
  [NSThread detachNewThreadSelector:@selector(syncWorker:) toTarget:self withObject:request];
  [self publish];
}
- (void)syncWorker:(NSDictionary *)request;
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  mm_error error;
  mm_store *store = mm_store_open([[request objectForKey:@"path"] fileSystemRepresentation], &error);
  mm_connection connection;
  NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObjectsAndKeys:
    [request objectForKey:@"generation"], @"generation",
    [request objectForKey:@"path"], @"path", nil];
  BOOL ok = NO, reset = NO;
  char *identity = store ? mm_replica_identity(store) : NULL;
  connection.url = [[request objectForKey:@"url"] UTF8String];
  connection.token = [[request objectForKey:@"token"] UTF8String];
  connection.ca_file = AltivecCoreCertPath(); connection.cancel = cancel_;
  if (store) ok = mm_sync(store, &connection, [[request objectForKey:@"chat"] longLongValue], &error) ? YES : NO;
  if (!ok) [result setObject:[NSString stringWithUTF8String:error.message] forKey:@"error"];
  if (store) {
    char *current = mm_replica_identity(store);
    reset = identity && current && strcmp(identity, current);
    if (reset) [result setObject:[NSNumber numberWithBool:YES] forKey:@"identityChanged"];
    mm_free(current);
  }
  mm_free(identity);
  if (store) {
    char *freshness = mm_sync_status(store);
    if (freshness) { [result setObject:[NSString stringWithUTF8String:freshness] forKey:@"status"]; mm_free(freshness); }
    MMRows *rows = [[MMRows alloc] initWithPath:[request objectForKey:@"path"] filter:[request objectForKey:@"filter"]];
    if (rows) { [result setObject:rows forKey:@"rows"]; [rows release]; }
    mm_store_close(store);
  }
  [self performSelectorOnMainThread:@selector(syncFinished:) withObject:result waitUntilDone:NO];
  [pool drain];
}
- (void)syncFinished:(NSDictionary *)result;
{
  BOOL again;
  if (invalidated_) return;
  busy_ = NO;
  /* A selection/filter change must not hide a committed server reset. Drop
   * old rows before publishing so observers cannot reselect a reused ID from
   * the old snapshot. Results for another profile must never reset this one. */
  if ([[result objectForKey:@"identityChanged"] boolValue] &&
      [[result objectForKey:@"path"] isEqualToString:path_]) {
    generation_++; messageOffset_ = 0;
    { char *identity = mm_replica_identity(local_);
      [replicaIdentity_ release]; replicaIdentity_ = [[NSString stringWithUTF8String:identity ? identity : ""] copy]; mm_free(identity); }
    [rows_ invalidatePages]; [rows_ release]; rows_ = nil;
    [chatID_ release]; chatID_ = [[NSNumber numberWithInt:0] retain];
    [title_ release]; title_ = [@"Choose a conversation" copy];
    [self renderLocal]; [self publish]; [self refresh]; return;
  }
  if ([[result objectForKey:@"generation"] unsignedLongValue] != (unsigned long)generation_) {
    [self renderLocal]; [self refreshKeepingPage]; return;
  }
  if ([result objectForKey:@"rows"]) {
    [rows_ invalidatePages]; [rows_ release]; rows_ = [[result objectForKey:@"rows"] retain];
  }
  [self renderLocal];
  [status_ release];
  if ([result objectForKey:@"error"]) status_ = [[NSString stringWithFormat:@"%@ • %@", [result objectForKey:@"error"], [result objectForKey:@"status"] ? [result objectForKey:@"status"] : @"No previous contact recorded"] copy];
  else status_ = [([result objectForKey:@"status"] ? [result objectForKey:@"status"] : @"Replica synchronized; upstream freshness not reported") copy];
  again = pending_; pending_ = NO;
  [self publish];
  if (again) [self refreshKeepingPage];
}
- (BOOL)configureURL:(NSString *)url token:(NSString *)token error:(NSString **)outError;
{
  mm_connection connection;
  mm_error error;
  AIKeychainStore *keychain;
  BOOL saved, previousDemo;
  NSString *previousURL, *previousToken;
  if (busy_) { if (outError) *outError = @"Cancel the current sync and wait before changing servers."; return NO; }
  url = [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  token = [token stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if ([url hasSuffix:@"/"]) url = [url substringToIndex:[url length] - 1];
  connection.url = [url UTF8String]; connection.token = [token UTF8String];
  connection.ca_file = NULL; connection.cancel = NULL;
  if (!mm_validate_connection(&connection, &error)) {
    if (outError) *outError = [NSString stringWithUTF8String:error.message]; return NO;
  }
  keychain = [[AIKeychainStore alloc] initWithService:@"com.jeffburg.myMessages.server"];
  saved = [keychain setString:token forKey:url error:NULL]; [keychain release];
  if (!saved) { if (outError) *outError = @"The token could not be saved in Keychain. Nothing was connected."; return NO; }
  previousURL = [url_ retain]; previousToken = [token_ retain]; previousDemo = demo_;
  generation_++; demo_ = NO;
  [url_ release]; url_ = [url copy]; [token_ release]; token_ = [token copy];
  if (![self openProfile]) {
    NSString *failure = [status_ copy];
    [url_ release]; url_ = previousURL; [token_ release]; token_ = previousToken;
    demo_ = previousDemo; [self openProfile];
    [status_ release]; status_ = failure;
    if (outError) *outError = status_;
    [self publish]; return NO;
  }
  [previousURL release]; [previousToken release];
  [[NSUserDefaults standardUserDefaults] setObject:url_ forKey:@"serverURL"];
  [self publish]; [self refresh]; return YES;
}
- (NSUInteger)draftRevision;
{
  return draftRevision_;
}
- (NSArray *)managementItems:(NSString *)section offset:(NSUInteger)offset;
{
  NSMutableArray *items = [NSMutableArray array];
  mm_error error;
  char *json = local_ ? mm_manage_list(local_, [section UTF8String], (size_t)offset, &error) : NULL;
  cJSON *root = json ? cJSON_Parse(json) : NULL, *item;
  if (local_ && !json) { [status_ release]; status_ = [[NSString stringWithUTF8String:error.message] copy]; }
  cJSON_ArrayForEach(item, root) {
    const char *keys[] = {"id", "title", "state", "detail"};
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    int k;
    for (k = 0; k < 4; k++) {
      cJSON *value = cJSON_GetObjectItemCaseSensitive(item, keys[k]);
      NSString *text = cJSON_IsString(value) ? [NSString stringWithUTF8String:value->valuestring] : @"";
      [entry setObject:text ? text : @"Unsupported encoding" forKey:[NSString stringWithUTF8String:keys[k]]];
    }
    [items addObject:entry];
  }
  cJSON_Delete(root); mm_free(json); return items;
}
- (NSString *)managementStatus;
{
  char *text = local_ ? mm_storage_status(local_) : NULL;
  NSString *value = [NSString stringWithFormat:@"%@\n%@", [self status], text ? [NSString stringWithUTF8String:text] : @""];
  mm_free(text); return value;
}
- (BOOL)managementAction:(NSString *)action identifier:(NSString *)identifier error:(NSString **)outError;
{
  mm_error error;
  if (!local_ || invalidated_ || demo_) {
    if (outError) *outError = @"Connect a server profile to manage operations and downloads.";
    return NO;
  }
  if (!mm_manage_action(local_, [action UTF8String], [identifier UTF8String],
      [chatID_ longLongValue], [replicaIdentity_ UTF8String], &error)) {
    if (outError) *outError = [NSString stringWithUTF8String:error.message]; return NO;
  }
  if ([action isEqualToString:@"recover"] || [action isEqualToString:@"copy"]) draftRevision_++;
  [self renderLocal]; [self publish]; [self refreshKeepingPage]; return YES;
}
- (NSURL *)exportAttachment:(NSString *)identifier error:(NSString **)outError;
{
  mm_error error;
  char *path = local_ ? mm_media_export(local_, [identifier UTF8String], "original", &error) : NULL;
  NSURL *url = path ? [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]] : nil;
  if (!url && outError) *outError = @"Download the original before exporting it.";
  mm_free(path); return url;
}
- (BOOL)forgetCurrentProfile:(NSString **)outError;
{
  AIKeychainStore *keychain;
  NSError *error = nil;
  BOOL removed;
  char key[65];
  if (busy_ || demo_ || ![url_ length]) {
    if (outError) *outError = @"Cancel sync and wait before removing a connected profile.";
    return NO;
  }
  mm_endpoint_key([url_ UTF8String], key);
  if (![[profile_ lastPathComponent] isEqualToString:[NSString stringWithUTF8String:key]] ||
      ![[profile_ stringByDeletingLastPathComponent] isEqualToString:root_]) return NO;
  keychain = [[AIKeychainStore alloc] initWithService:@"com.jeffburg.myMessages.server"];
  removed = [keychain removeItemForKey:url_ error:&error]; [keychain release];
  if (!removed && [error code] != errSecItemNotFound) {
    if (outError) *outError = @"Keychain removal failed; no cached data was removed."; return NO;
  }
  generation_++; draftRevision_++;
  [token_ release]; token_ = nil;
  [rows_ invalidatePages]; [rows_ release]; rows_ = nil;
  mm_store_close(local_); local_ = NULL;
  if (![[NSFileManager defaultManager] XP_removePrivateDirectory:profile_]) {
    [self openProfile];
    if (outError) *outError = @"Credential removed, but cache removal failed. Local files may remain; retry removal.";
    [self publish]; return NO;
  }
  [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"serverURL"];
  [url_ release]; url_ = nil;
  [self openProfile]; [self publish]; return YES;
}
- (void)openDemo;
{
  if (busy_) return;
  generation_++; demo_ = YES;
  [self openProfile]; [self publish];
}
@end
