/* Offline UIKit lifecycle policy harness: no real assertions, permissions,
 * networking, account, or Messages access. Cross-built now; run on a phone later. */
#import <UIKit/UIKit.h>
#import "XPBackgroundUpdates.h"
#import "MMStore.h"
#include <stdio.h>
#include <stdlib.h>
NSString * const MMStoreLivePreferencesDidChangeNotification = @"MMStoreLivePreferencesDidChange";
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"FAIL line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
@interface XPFixtureStore : NSObject {
@public BOOL wanted_; int starts_, pauses_, resumes_;
}
@end
@implementation XPFixtureStore
- (BOOL)wantsBackgroundUpdates; { return wanted_; }
- (void)start; { starts_++; }
- (void)pause; { pauses_++; }
- (void)resumeLiveUpdates; { resumes_++; }
@end
@interface XPFixtureApplication : NSObject {
@public NSMutableArray *expirations_; void (^keepAlive_)(void);
  int begins_, ends_, registrations_, clears_;
}
@end
@implementation XPFixtureApplication
- (id)init; { self = [super init]; if (self) expirations_ = [[NSMutableArray alloc] init]; return self; }
- (UIApplicationState)applicationState; { return UIApplicationStateActive; }
- (BOOL)setKeepAliveTimeout:(NSTimeInterval)timeout handler:(void (^)(void))handler;
{
  CHECK(timeout >= 600); registrations_++; keepAlive_ = [handler copy]; return YES;
}
- (void)clearKeepAliveTimeout; { clears_++; keepAlive_ = nil; }
- (UIBackgroundTaskIdentifier)beginBackgroundTaskWithExpirationHandler:(void (^)(void))handler;
{
  begins_++; [expirations_ addObject:[handler copy]]; return (UIBackgroundTaskIdentifier)begins_;
}
- (void)endBackgroundTask:(UIBackgroundTaskIdentifier)task; { CHECK(task != UIBackgroundTaskInvalid); ends_++; }
@end
static void pump(void)
{
  [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
}
static void changed(XPFixtureStore *store)
{
  [[NSNotificationCenter defaultCenter] postNotificationName:MMStoreLivePreferencesDidChangeNotification object:store];
}
int main(void)
{
  @autoreleasepool {
    XPFixtureStore *store = [[XPFixtureStore alloc] init]; store->wanted_ = YES;
    XPFixtureApplication *app = [[XPFixtureApplication alloc] init];
    XPBackgroundUpdates *policy = [[XPBackgroundUpdates alloc] initWithStore:(MMStore *)store application:(UIApplication *)app];
    BOOL legacy = [[[UIDevice currentDevice] systemVersion] doubleValue] < 10.0;
    CHECK(app->registrations_ == (legacy ? 1 : 0));
    [policy enterBackground]; changed(store);
    CHECK(app->begins_ == 1 && app->ends_ == 0);
    void (^oldExpiration)(void) = [app->expirations_ objectAtIndex:0];
    [policy enterForeground]; CHECK(app->ends_ == 1);
    oldExpiration(); pump(); CHECK(store->pauses_ == 0);
    [policy enterBackground]; CHECK(app->begins_ == 2);
    oldExpiration(); pump(); CHECK(app->ends_ == 1); /* stale task */
    void (^expire)(void) = [app->expirations_ objectAtIndex:1];
    expire(); pump(); CHECK(app->ends_ == 2 && store->pauses_ == 1);
    changed(store); changed(store); CHECK(app->begins_ == 2); /* no renewal loop */
    if (legacy) {
      app->keepAlive_(); pump(); CHECK(app->begins_ == 3 && store->resumes_ == 2);
    }
    store->wanted_ = NO; changed(store);
    CHECK(!app->keepAlive_ && app->ends_ == app->begins_);
    [policy invalidate];
    int starts = store->starts_, resumes = store->resumes_;
    expire(); oldExpiration(); pump();
    CHECK(store->starts_ == starts && store->resumes_ == resumes);
    puts("PASS: legacy keep-alive, one assertion, expiration, no renewal loop, stale callbacks, foreground recovery, preference teardown");
  }
  return 0;
}
