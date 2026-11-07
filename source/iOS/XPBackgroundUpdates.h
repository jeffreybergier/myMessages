#import <UIKit/UIKit.h>
@class MMStore;

/* Main-thread lifecycle owner. Keeps one background assertion, never renews
 * it from expiration. Retains store/application; invalidate before teardown.
 * Legacy VoIP wakes/private entitlements are best-effort, not modern push. */
@interface XPBackgroundUpdates : NSObject {
  MMStore *store_;
  UIApplication *application_;
  UIBackgroundTaskIdentifier task_;
  NSUInteger taskGeneration_;
  BOOL background_, expired_, registered_, invalidated_;
}
- (id)initWithStore:(MMStore *)store application:(UIApplication *)application;
- (void)enterBackground;
- (void)enterForeground;
- (void)invalidate;
@end
