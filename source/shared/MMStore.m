#import "MMStore.h"
#import "XPFoundation.h"
#import <AIKeychainStore.h>
#import <AltivecCore.h>
#include "mm_core.h"
#include <string.h>

NSString * const MMStoreDidChangeNotification = @"MMStoreDidChange";

@interface MMStore (Private)
- (BOOL)openProfile;
- (void)publish;
- (void)renderLocal;
- (void)syncWorker:(NSDictionary *)request;
- (void)syncFinished:(NSDictionary *)result;
- (void)timerFired:(NSTimer *)timer;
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
  [html_ release]; [lastSync_ release]; [chatID_ release];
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
  status_ = [(demo_ ? @"Offline demo • synthetic messages only" : @"Ready • downloaded messages stay available offline") copy];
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
  if (!busy_ && !messageOffset_ && [self isConfigured]) [self refresh];
}
- (void)renderLocal;
{
  mm_error error;
  char *rendered;
  NSString *html;
  if (!local_) return;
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
  [chatID_ release]; chatID_ = [identifier retain];
  [title_ release]; title_ = [[chat objectForKey:@"title"] copy];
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
  return !busy_ && local_ && mm_message_count(local_, [chatID_ longLongValue]) >
    (long long)(messageOffset_ + displayLimit_);
}
- (BOOL)canShowNewer;
{
  return !busy_ && messageOffset_ > 0;
}
- (void)showMore;
{
  if (![self canShowMore]) return;
  messageOffset_ += displayLimit_; generation_++;
  [status_ release]; status_ = [@"Older downloaded history • automatic sync paused while browsing" copy];
  [self renderLocal]; [self publish];
}
- (void)showNewer;
{
  if (![self canShowNewer]) return;
  messageOffset_ -= MIN(messageOffset_, displayLimit_); generation_++;
  [self renderLocal]; [self publish];
  if (!messageOffset_ && [self isConfigured]) [self refresh];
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
  if (!local_ || !mm_save_draft(local_, [chatID_ longLongValue], [text UTF8String], &error)) return NO;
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
  if (!local_ || demo_ || busy_ || invalidated_) {
    if (outError) *outError = @"Wait for sync to finish before queuing a message.";
    return NO;
  }
  identifier = mm_outbox_enqueue(local_, [chatID_ longLongValue],
    [[self draft] UTF8String], &error);
  if (!identifier) {
    if (outError) *outError = [NSString stringWithUTF8String:error.message];
    return NO;
  }
  mm_free(identifier); [self publish]; [self refresh]; return YES;
}
- (void)cancelSync;
{
  pending_ = NO; mm_cancel_set(cancel_, 1);
}
- (void)refresh;
{
  NSDictionary *request;
  if (invalidated_ || paused_ || !local_ || !cancel_) return;
  if (demo_) { [self renderLocal]; [self publish]; return; }
  if (![self isConfigured]) {
    [status_ release]; status_ = [@"Connect your Mac in Settings to download messages." copy];
    [self publish]; return;
  }
  if (busy_) { pending_ = YES; return; }
  if (messageOffset_) { messageOffset_ = 0; generation_++; [self renderLocal]; }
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
    mm_error renderError;
    char *rendered = mm_render(store, [[request objectForKey:@"chat"] longLongValue],
      (size_t)[[request objectForKey:@"limit"] unsignedLongValue], [[request objectForKey:@"title"] UTF8String], &renderError);
    MMRows *rows = [[MMRows alloc] initWithPath:[request objectForKey:@"path"] filter:[request objectForKey:@"filter"]];
    if (rows) { [result setObject:rows forKey:@"rows"]; [rows release]; }
    if (rendered) {
      NSString *html = [NSString stringWithUTF8String:rendered];
      if (html && !reset) [result setObject:html forKey:@"html"];
      mm_free(rendered);
    } else if (![result objectForKey:@"error"]) {
      [result setObject:[NSString stringWithUTF8String:renderError.message] forKey:@"error"];
    }
    mm_store_close(store);
  }
  [self performSelectorOnMainThread:@selector(syncFinished:) withObject:result waitUntilDone:NO];
  [pool drain];
}
- (void)syncFinished:(NSDictionary *)result;
{
  BOOL again;
  NSString *html;
  if (invalidated_) return;
  busy_ = NO;
  /* A selection/filter change must not hide a committed server reset. Drop
   * old rows before publishing so observers cannot reselect a reused ID from
   * the old snapshot. Results for another profile must never reset this one. */
  if ([[result objectForKey:@"identityChanged"] boolValue] &&
      [[result objectForKey:@"path"] isEqualToString:path_]) {
    generation_++; messageOffset_ = 0;
    [rows_ invalidatePages]; [rows_ release]; rows_ = nil;
    [chatID_ release]; chatID_ = [[NSNumber numberWithInt:0] retain];
    [title_ release]; title_ = [@"Choose a conversation" copy];
    [self renderLocal]; [self publish]; [self refresh]; return;
  }
  if ([[result objectForKey:@"generation"] unsignedLongValue] != (unsigned long)generation_) {
    [self refresh]; return;
  }
  if ([result objectForKey:@"rows"]) {
    [rows_ invalidatePages]; [rows_ release]; rows_ = [[result objectForKey:@"rows"] retain];
  }
  html = [result objectForKey:@"html"];
  if (html && (!html_ || ![html isEqualToString:html_]) &&
      [html writeToFile:[[self transcriptURL] path] atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
    [html_ release]; html_ = [html copy]; renderRevision_++;
  }
  [status_ release];
  if ([result objectForKey:@"error"]) status_ = [[result objectForKey:@"error"] copy];
  else {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setTimeStyle:NSDateFormatterShortStyle];
    [lastSync_ release]; lastSync_ = [[formatter stringFromDate:[NSDate date]] copy];
    [formatter release];
    status_ = [[NSString stringWithFormat:@"Updated %@ • cached history is available offline", lastSync_] copy];
  }
  again = pending_; pending_ = NO;
  [self publish];
  if (again) [self refresh];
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
- (void)openDemo;
{
  if (busy_) return;
  generation_++; demo_ = YES;
  [self openProfile]; [self publish];
}
@end
