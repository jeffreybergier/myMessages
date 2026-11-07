#import "AppDelegate.h"
#import "UI/MainViewController.h"
#import "MMStore.h"
#import "XPBackgroundUpdates.h"
#import <AILocalNotificationCenter.h>
@interface AppDelegate () <AILocalNotificationCenterDelegate>
@end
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
  AILocalNotificationCenter *center = [AILocalNotificationCenter defaultCenter];
  store_ = [[MMStore alloc] init];
  [center setDelegate:self]; [store_ setNotificationCenter:center];
  window_ = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
  navigation = [[UINavigationController alloc] initWithRootViewController:
    [[MainViewController alloc] initWithStore:store_]];
  [window_ setRootViewController:navigation]; [window_ makeKeyAndVisible];
  [store_ start];
  background_ = [[XPBackgroundUpdates alloc] initWithStore:store_ application:application];
  [center activateWithUserInfo:[[options objectForKey:UIApplicationLaunchOptionsLocalNotificationKey] userInfo]];
  return YES;
}
- (void)applicationDidEnterBackground:(UIApplication *)application;
{
  (void)application; [background_ enterBackground];
}
- (void)applicationWillEnterForeground:(UIApplication *)application;
{
  (void)application; [background_ enterForeground];
}
- (void)applicationWillTerminate:(UIApplication *)application;
{
  (void)application; [background_ invalidate]; [store_ invalidate];
  [[AILocalNotificationCenter defaultCenter] setDelegate:nil];
}
- (void)application:(UIApplication *)application didReceiveLocalNotification:(UILocalNotification *)notification;
{
  if ([application applicationState] == UIApplicationStateInactive)
    [[AILocalNotificationCenter defaultCenter] activateWithUserInfo:[notification userInfo]];
}
- (void)localNotificationCenter:(AILocalNotificationCenter *)center activatedWithUserInfo:(NSDictionary *)info;
{
  (void)center;
  if ([store_ acceptNotificationPayload:info]) {
    UINavigationController *navigation = (UINavigationController *)[window_ rootViewController];
    [navigation dismissViewControllerAnimated:NO completion:nil];
    [navigation popToRootViewControllerAnimated:NO];
  }
}
- (void)dealloc;
{
  [[AILocalNotificationCenter defaultCenter] setDelegate:nil];
  [background_ invalidate]; [store_ invalidate];
}
@end
