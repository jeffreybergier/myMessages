/* Synthetic-only production-facade regression. The runner supplies a private
 * test configuration and a Go httptest server with no imsg Caller. */
#import <AppKit/AppKit.h>
#import <AILocalNotificationCenter.h>
#import "MMStore.h"
#include "mm_core.h"
#include <stdio.h>
#include <stdlib.h>
#include <pthread.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
static int destroyed;
@interface MMTestStore : MMStore
- (id)testEventWorker;
@end
@implementation MMTestStore
- (id)testEventWorker; { return eventWorker_; }
- (void)dealloc; { destroyed++; [super dealloc]; }
@end
@interface MMStore (TestEvents)
- (void)eventWorker:(id)worker state:(NSNumber *)state;
@end
@interface MMRecorder : NSObject <AILocalNotificationBackend> {
@public
  int submitted_, cleared_, requested_;
  NSDictionary *payload_;
}
@end
@implementation MMRecorder
- (AINotificationAuthorizationStatus)authorizationStatus; { return AINotificationAuthorizationAuthorized; }
- (void)requestAuthorization; { requested_++; }
- (BOOL)isApplicationInBackground; { return YES; }
- (BOOL)submitTitle:(NSString *)title body:(NSString *)body userInfo:(NSDictionary *)info;
{
  CHECK(pthread_main_np());
  CHECK([title isEqualToString:@"myMessages"]);
  CHECK([body isEqualToString:@"A new message is available."] || [body isEqualToString:@"New messages are available."]);
  CHECK([[info allKeys] count] == 2 && [info objectForKey:@"profile"] && [info objectForKey:@"generation"]);
  submitted_++; [payload_ release]; payload_ = [info copy]; return YES;
}
- (void)clearNotifications; { cleared_++; }
- (void)setBadgeCount:(int)count; { CHECK(count >= 0); }
- (void)dealloc; { [payload_ release]; [super dealloc]; }
@end
static void pump(double seconds)
{
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
  while ([until timeIntervalSinceNow] > 0)
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
}
static void change(mm_connection *connection, const char *path)
{
  mm_error e;
  char *json = mm_http_get(connection, path, &e);
  CHECK(json != NULL); mm_free(json);
}
static void await(MMStore *store, mm_store *cache, MMRecorder *recorder, int messages, int notices)
{
  NSDate *until = [NSDate dateWithTimeIntervalSinceNow:12];
  while ([until timeIntervalSinceNow] > 0) {
    pump(0.05);
    if (![store isBusy] && mm_message_count(cache, 1) == messages && recorder->submitted_ == notices) return;
  }
  fprintf(stderr,"status=%s count=%lld alerts=%d\n",[[store status] UTF8String],mm_message_count(cache,1),recorder->submitted_);
  CHECK(0);
}
int main(void)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSDictionary *env = [[NSProcessInfo processInfo] environment];
  NSString *directory = [env objectForKey:@"MYMESSAGES_DATA_DIR"];
  NSString *domain = [[NSBundle mainBundle] bundleIdentifier];
  NSDictionary *config = [NSDictionary dictionaryWithContentsOfFile:[env objectForKey:@"MYMESSAGES_TEST_CONFIG"]];
  MMTestStore *store;
  MMRecorder *recorder;
  AILocalNotificationCenter *center, *native;
  mm_connection connection;
  mm_store *cache;
  mm_error error;
  char key[65];
  NSString *path;
  id stale;
  CHECK([domain isEqualToString:@"com.jeffburg.myMessages.events-tests"]);
  CHECK([directory hasPrefix:[NSHomeDirectory() stringByAppendingPathComponent:@"Desktop/myMessages-"]]);
  [NSApplication sharedApplication];
  [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:domain];
  store = [[MMTestStore alloc] init];
  recorder = [[MMRecorder alloc] init];
  center = [[AILocalNotificationCenter alloc] initWithBackend:recorder];
  [store setNotificationCenter:center]; CHECK(recorder->requested_ == 1);
  [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidResignActiveNotification" object:NSApp];
  connection.url = [[config objectForKey:@"url"] UTF8String];
  connection.token = [[config objectForKey:@"token"] UTF8String];
  connection.ca_file = NULL; connection.cancel = NULL;
  mm_endpoint_key(connection.url, key);
  path = [[directory stringByAppendingPathComponent:[NSString stringWithUTF8String:key]] stringByAppendingPathComponent:@"messages.sqlite"];
  cache = mm_store_open([path fileSystemRepresentation], &error); CHECK(cache);
  [store start];
  {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:10];
    while ((![[store chatRows] count] || [store isBusy]) && [until timeIntervalSinceNow] > 0) pump(0.05);
  }
  CHECK([[store chatRows] count] == 1 && recorder->submitted_ == 0);
  change(&connection,"/fixture/change");
  await(store,cache,recorder,1,1);
  CHECK([[store liveStatus] isEqualToString:@"Live updates connected"]);
  CHECK(![store acceptNotificationPayload:[NSDictionary dictionaryWithObject:@"wrong" forKey:@"profile"]]);
  CHECK([store acceptNotificationPayload:recorder->payload_]);
  pump(0.5);
  change(&connection,"/fixture/drop"); change(&connection,"/fixture/change");
  await(store,cache,recorder,2,2);
  [store setLiveUpdatesEnabled:NO];
  change(&connection,"/fixture/change"); pump(3);
  CHECK(mm_message_count(cache,1) == 2 && recorder->submitted_ == 2);
  [store setLiveUpdatesEnabled:YES]; await(store,cache,recorder,3,3);
  [store pause];
  change(&connection,"/fixture/change"); pump(1);
  CHECK(mm_message_count(cache,1) == 3);
  [store resumeLiveUpdates]; await(store,cache,recorder,4,4);
  /* Foreground receipts and reconnects must not post/replay OS alerts. */
  [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidBecomeActiveNotification" object:NSApp];
  change(&connection,"/fixture/change"); await(store,cache,recorder,5,4); pump(3);
  CHECK(recorder->submitted_ == 4);
  [store resumeLiveUpdates]; pump(1); CHECK(recorder->submitted_ == 4);
  while ([store isBusy]) pump(0.05);
  stale = [[store testEventWorker] retain];
  [store openDemo]; CHECK([store isDemo]);
  [store eventWorker:stale state:[NSNumber numberWithInt:MM_EVENTS_UPDATE]];
  pump(1); CHECK([store isDemo] && ![store isBusy]); [stale release];
  CHECK(![store acceptNotificationPayload:recorder->payload_]);
  [store invalidate]; [store release]; pump(2); CHECK(destroyed == 1);
  [center invalidate]; [center release]; [recorder release]; mm_store_close(cache);
  native = [[AILocalNotificationCenter alloc] init];
  printf("Native notification capability: %d (0=unknown, 3=unsupported; not display proof)\n",(int)[native authorizationStatus]);
  [native invalidate]; [native release];
  [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:domain];
  puts("PASS: native MMStore SSE sync/reconnect, private notifications, foreground suppression, preferences, pause/resume, stale profile callbacks and teardown");
  [pool drain]; return 0;
}
