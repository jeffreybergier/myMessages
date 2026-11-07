#import "XPBackgroundUpdates.h"
#import "MMStore.h"

@interface XPBackgroundUpdates ()
- (void)reconcile:(NSNotification *)note;
- (void)endTask;
- (void)expired:(NSNumber *)generation;
- (void)keepAlive;
@end

@implementation XPBackgroundUpdates
- (id)initWithStore:(MMStore *)store application:(UIApplication *)application;
{
  self = [super init];
  if (self) {
    store_ = store; application_ = application; task_ = UIBackgroundTaskInvalid;
    background_ = [application applicationState] == UIApplicationStateBackground;
    [[NSNotificationCenter defaultCenter] addObserver:self
      selector:@selector(reconcile:) name:MMStoreLivePreferencesDidChangeNotification object:store_];
    [self reconcile:nil];
  }
  return self;
}
- (void)reconcile:(NSNotification *)note;
{
  BOOL wanted = !invalidated_ && [store_ wantsBackgroundUpdates];
  BOOL legacy = [[[UIDevice currentDevice] systemVersion] doubleValue] < 10.0;
  __weak XPBackgroundUpdates *weakSelf = self;
  (void)note;
  if (wanted && legacy && !registered_ &&
      [application_ respondsToSelector:@selector(setKeepAliveTimeout:handler:)]) {
    registered_ = [application_ setKeepAliveTimeout:600 handler:^{
      [weakSelf performSelectorOnMainThread:@selector(keepAlive) withObject:nil waitUntilDone:NO];
    }];
  } else if ((!wanted || !legacy) && registered_) {
    [application_ clearKeepAliveTimeout]; registered_ = NO;
  }
  if (!background_) return;
  if (!wanted || expired_) { [store_ pause]; [self endTask]; return; }
  if (task_ == UIBackgroundTaskInvalid) {
    NSUInteger generation = ++taskGeneration_;
    task_ = [application_ beginBackgroundTaskWithExpirationHandler:^{
      [weakSelf performSelectorOnMainThread:@selector(expired:)
        withObject:[NSNumber numberWithUnsignedInteger:generation] waitUntilDone:NO];
    }];
    if (task_ == UIBackgroundTaskInvalid) { expired_ = YES; [store_ pause]; return; }
  }
  [store_ start];
}
- (void)keepAlive;
{
  if (invalidated_ || ![store_ wantsBackgroundUpdates]) return;
  /* Only an actual system wake, never our expiration handler, gets a new try. */
  expired_ = NO;
  [self reconcile:nil];
  if (!background_ || task_ != UIBackgroundTaskInvalid) [store_ resumeLiveUpdates];
}
- (void)expired:(NSNumber *)generation;
{
  if (invalidated_ || !background_ || [generation unsignedIntegerValue] != taskGeneration_) return;
  expired_ = YES;
  [store_ pause]; [self endTask];
}
- (void)endTask;
{
  UIBackgroundTaskIdentifier task = task_;
  taskGeneration_++;
  task_ = UIBackgroundTaskInvalid;
  if (task != UIBackgroundTaskInvalid) [application_ endBackgroundTask:task];
}
- (void)enterBackground;
{
  background_ = YES; expired_ = NO; [self reconcile:nil];
}
- (void)enterForeground;
{
  background_ = NO; expired_ = NO;
  [self endTask]; [store_ resumeLiveUpdates];
}
- (void)invalidate;
{
  if (invalidated_) return;
  invalidated_ = YES;
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  if (registered_) { [application_ clearKeepAliveTimeout]; registered_ = NO; }
  [store_ pause]; [self endTask];
}
- (void)dealloc;
{
  [self invalidate];
}
@end
