#import "MMStore.h"
#import "XPFoundation.h"
#import <AIKeychainStore.h>
#import <AILocalNotificationCenter.h>
#import <AltivecCore.h>
#include "mm_core.h"
#include <cJSON.h>
#include <string.h>

NSString * const MMStoreDidChangeNotification = @"MMStoreDidChange";
NSString * const MMStoreLivePreferencesDidChangeNotification = @"MMStoreLivePreferencesDidChange";

/* Each detached worker owns immutable credentials and its own cancellation.
 * Replacing a profile never reuses a cancellation pointer. No main-thread join;
 * the thread retains both itself and the facade through its final callback. */
@interface MMEventWorker : NSObject {
  MMStore *owner_;
  NSString *url_, *token_;
  mm_cancel *cancel_;
}
- (id)initWithOwner:(MMStore *)owner url:(NSString *)url token:(NSString *)token;
- (void)run:(id)unused;
- (void)stop;
- (void)deliver:(NSNumber *)state;
- (void)finished;
@end

@interface MMStore (Private)
- (BOOL)openProfile;
- (void)publish;
- (void)renderLocal;
- (void)syncWorker:(NSDictionary *)request;
- (void)syncFinished:(NSDictionary *)result;
- (void)timerFired:(NSTimer *)timer;
- (void)refreshKeepingPage;
- (void)startEvents;
- (void)stopEvents;
- (void)eventWorker:(MMEventWorker *)worker state:(NSNumber *)state;
- (void)eventRefresh;
- (void)deliverNotifications;
- (void)preferencesChanged;
@end

static void eventCallback(mm_event_state state, void *context)
{
  MMEventWorker *worker = (MMEventWorker *)context;
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  [worker performSelectorOnMainThread:@selector(deliver:)
    withObject:[NSNumber numberWithInt:state] waitUntilDone:YES];
  [pool drain];
}
@implementation MMEventWorker
- (id)initWithOwner:(MMStore *)owner url:(NSString *)url token:(NSString *)token;
{
  self = [super init];
  if (self) {
    owner_ = [owner retain]; url_ = [url copy]; token_ = [token copy];
    cancel_ = mm_cancel_new();
    if (!cancel_) { [self release]; return nil; }
  }
  return self;
}
- (void)run:(id)unused;
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  mm_connection connection;
  (void)unused;
  connection.url = [url_ UTF8String]; connection.token = [token_ UTF8String];
  connection.ca_file = AltivecCoreCertPath(); connection.cancel = cancel_;
  mm_events_run(&connection, eventCallback, self);
  /* Break owner -> worker -> owner even after a terminal authentication error. */
  [self performSelectorOnMainThread:@selector(finished) withObject:nil waitUntilDone:YES];
  [pool drain];
}
- (void)finished;
{
  [owner_ release]; owner_ = nil;
}
- (void)stop;
{
  mm_cancel_set(cancel_, 1);
}
- (void)deliver:(NSNumber *)state;
{
  [owner_ eventWorker:self state:state];
}
- (void)dealloc;
{
  mm_cancel_free(cancel_); [owner_ release]; [url_ release]; [token_ release];
  [super dealloc];
}
@end

@implementation MMStore
+ (void)initialize;
{
  if (self == [MMStore class]) {
    mm_initialize();
    [[NSUserDefaults standardUserDefaults] registerDefaults:
      [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"liveUpdatesEnabled",
        [NSNumber numberWithBool:YES], @"localAlertsEnabled",
        [NSNumber numberWithBool:YES], @"legacyBackgroundEnabled", nil]];
  }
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
  [notificationCenter_ release]; [liveStatus_ release];
  [super dealloc];
}
- (void)invalidate;
{
  invalidated_ = YES;
  [self stopEvents];
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  mm_cancel_set(cancel_, 1);
  [timer_ invalidate]; [timer_ release]; timer_ = nil;
}
- (BOOL)openProfile;
{
  char key[65];
  draftRevision_++;
  [self stopEvents];
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(deliverNotifications) object:nil];
  noticeScheduled_ = NO;
  [notificationCenter_ clearNotifications];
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
  return [NSString stringWithFormat:@"%@%@%@", status_ ? status_ : @"",
    [liveStatus_ length] ? @" • " : @"", liveStatus_ ? liveStatus_ : @""];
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
  if (invalidated_) return;
  paused_ = NO;
  if (timer_) { [self startEvents]; return; }
  timer_ = [[NSTimer scheduledTimerWithTimeInterval:20 target:self
    selector:@selector(timerFired:) userInfo:nil repeats:YES] retain];
  [self startEvents];
  if ([self isConfigured]) [self refreshKeepingPage];
}
- (void)pause;
{
  paused_ = YES; pending_ = NO; mm_cancel_set(cancel_, 1);
  [self stopEvents];
  [timer_ invalidate]; [timer_ release]; timer_ = nil;
}
- (void)timerFired:(NSTimer *)timer;
{
  (void)timer;
  if (liveConnected_ && ++fallbackTicks_ < 6) return;
  fallbackTicks_ = 0;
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
    if (ok && mm_replica_pending(store))
      [result setObject:[NSNumber numberWithBool:YES] forKey:@"more"];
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
  if ([[result objectForKey:@"path"] isEqualToString:path_] && !noticeScheduled_) {
    noticeScheduled_ = YES;
    [self performSelector:@selector(deliverNotifications) withObject:nil afterDelay:2];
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
  again = pending_ || [[result objectForKey:@"more"] boolValue]; pending_ = NO;
  [self publish];
  if (again && !paused_ && !eventScheduled_) {
    eventScheduled_ = YES;
    [self performSelector:@selector(eventRefresh) withObject:nil afterDelay:0.25];
  }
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
    [self startEvents]; [self preferencesChanged]; [self publish]; return NO;
  }
  [previousURL release]; [previousToken release];
  [[NSUserDefaults standardUserDefaults] setObject:url_ forKey:@"serverURL"];
  [self startEvents]; [self preferencesChanged];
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
  [self stopEvents]; [notificationCenter_ clearNotifications];
  [token_ release]; token_ = nil;
  [rows_ invalidatePages]; [rows_ release]; rows_ = nil;
  mm_store_close(local_); local_ = NULL;
  if (![[NSFileManager defaultManager] XP_removePrivateDirectory:profile_]) {
    [self openProfile];
    if (outError) *outError = @"Credential removed, but cache removal failed. Local files may remain; retry removal.";
    [self preferencesChanged]; [self publish]; return NO;
  }
  [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"serverURL"];
  [url_ release]; url_ = nil;
  [self openProfile]; [self preferencesChanged]; [self publish]; return YES;
}
- (BOOL)liveUpdatesEnabled;
{
  return [[NSUserDefaults standardUserDefaults] boolForKey:@"liveUpdatesEnabled"];
}
- (BOOL)localAlertsEnabled;
{
  return [[NSUserDefaults standardUserDefaults] boolForKey:@"localAlertsEnabled"];
}
- (BOOL)legacyBackgroundEnabled;
{
  return [[NSUserDefaults standardUserDefaults] boolForKey:@"legacyBackgroundEnabled"];
}
- (BOOL)wantsBackgroundUpdates;
{
  return !invalidated_ && [self isConfigured] && [self liveUpdatesEnabled] &&
    [self legacyBackgroundEnabled];
}
- (NSString *)liveStatus;
{
  return liveStatus_ ? liveStatus_ : @"Live updates stopped";
}
- (void)preferencesChanged;
{
  if (!invalidated_) [[NSNotificationCenter defaultCenter]
    postNotificationName:MMStoreLivePreferencesDidChangeNotification object:self];
}
- (void)setLiveUpdatesEnabled:(BOOL)enabled;
{
  [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"liveUpdatesEnabled"];
  [self stopEvents]; [self startEvents]; [self preferencesChanged]; [self publish];
}
- (void)setLocalAlertsEnabled:(BOOL)enabled;
{
  [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"localAlertsEnabled"];
  if (local_) (void)mm_notifications_take(local_, [replicaIdentity_ UTF8String]);
  if (enabled) [notificationCenter_ requestAuthorization];
  else [notificationCenter_ clearNotifications];
  [self preferencesChanged]; [self publish];
}
- (void)setLegacyBackgroundEnabled:(BOOL)enabled;
{
  [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"legacyBackgroundEnabled"];
  [self preferencesChanged]; [self publish];
}
- (void)setNotificationCenter:(AILocalNotificationCenter *)center;
{
  [center retain]; [notificationCenter_ release]; notificationCenter_ = center;
  if ([self localAlertsEnabled]) [notificationCenter_ requestAuthorization];
}
- (void)deliverNotifications;
{
  int count;
  noticeScheduled_ = NO;
  if (invalidated_ || !local_) return;
  count = mm_notifications_take(local_, [replicaIdentity_ UTF8String]);
  if (!count || demo_ || ![self localAlertsEnabled]) return;
  [notificationCenter_ postNotificationWithTitle:@"myMessages"
    body:count == 1 ? @"A new message is available." : @"New messages are available."
    userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
      [profile_ lastPathComponent], @"profile", replicaIdentity_, @"generation", nil]];
}
- (BOOL)acceptNotificationPayload:(NSDictionary *)payload;
{
  /* Never switch accounts or navigate reused IDs from stale delivered alerts. */
  if (![payload isKindOfClass:[NSDictionary class]] || ![self isConfigured] ||
      ![[payload objectForKey:@"profile"] isEqual:[profile_ lastPathComponent]] ||
      ![[payload objectForKey:@"generation"] isEqual:replicaIdentity_]) return NO;
  [self resumeLiveUpdates]; return YES;
}
- (void)startEvents;
{
  if (invalidated_ || paused_ || eventWorker_ || ![self isConfigured]) return;
  if (![self liveUpdatesEnabled]) {
    [liveStatus_ release]; liveStatus_ = [@"Live updates off; periodic refresh" copy];
    return;
  }
  eventWorker_ = [[MMEventWorker alloc] initWithOwner:self url:url_ token:token_];
  if (eventWorker_) [NSThread detachNewThreadSelector:@selector(run:)
    toTarget:eventWorker_ withObject:nil];
}
- (void)stopEvents;
{
  [eventWorker_ stop]; [eventWorker_ release]; eventWorker_ = nil;
  liveConnected_ = NO; fallbackTicks_ = 0;
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(eventRefresh) object:nil];
  eventScheduled_ = NO;
  [liveStatus_ release]; liveStatus_ = nil;
}
- (void)resumeLiveUpdates;
{
  BOOL running = timer_ != nil;
  if (invalidated_) return;
  [self stopEvents]; [self start];
  if (running) [self refreshKeepingPage];
}
- (void)eventWorker:(MMEventWorker *)worker state:(NSNumber *)state;
{
  int value = [state intValue];
  NSString *text = nil;
  if (invalidated_ || paused_ || worker != eventWorker_) return;
  if (value == MM_EVENTS_LIVE || value == MM_EVENTS_UPDATE) {
    liveConnected_ = YES;
    if (!eventScheduled_) {
      eventScheduled_ = YES;
      [self performSelector:@selector(eventRefresh) withObject:nil afterDelay:0.25];
    }
  }
  if (value == MM_EVENTS_UPDATE) return;
  if (value == MM_EVENTS_LIVE) text = @"Live updates connected";
  else {
    liveConnected_ = NO;
    if (value == MM_EVENTS_AUTH) text = @"Live updates: check token in Settings";
    else if (value == MM_EVENTS_UNSUPPORTED) text = @"Server has no live stream; periodic refresh";
    else if (value == MM_EVENTS_CONNECTING) text = @"Connecting live updates…";
    else if (value == MM_EVENTS_RETRY) text = @"Reconnecting live updates; periodic refresh";
    else text = @"Live updates stopped";
  }
  [liveStatus_ release]; liveStatus_ = [text copy]; [self publish];
}
- (void)eventRefresh;
{
  eventScheduled_ = NO;
  [self refreshKeepingPage];
}
- (void)openDemo;
{
  if (busy_) return;
  generation_++; demo_ = YES;
  [self openProfile]; [self preferencesChanged]; [self publish];
}
@end
