#import "AppDelegate.h"
#import "UI/MainViewController.h"
#import "MMStore.h"
@implementation AppDelegate
- (UIWindow *)window;
{
  return window_;
}
- (void)setWindow:(UIWindow *)window;
{
  window_ = window;
}
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options;
{
  UINavigationController *navigation;
  (void)application; (void)options;
  store_ = [[MMStore alloc] init];
  window_ = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
  navigation = [[UINavigationController alloc] initWithRootViewController:
    [[MainViewController alloc] initWithStore:store_]];
  [window_ setRootViewController:navigation]; [window_ makeKeyAndVisible];
  [store_ start]; return YES;
}
- (void)applicationDidEnterBackground:(UIApplication *)application;
{
  (void)application; [store_ pause];
}
- (void)applicationWillEnterForeground:(UIApplication *)application;
{
  (void)application; [store_ start];
}
- (void)applicationWillTerminate:(UIApplication *)application;
{
  (void)application; [store_ invalidate];
}
- (void)dealloc;
{
  [store_ invalidate];
}
@end
