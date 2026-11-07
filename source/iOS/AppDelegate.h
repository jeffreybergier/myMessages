#import <UIKit/UIKit.h>
@class MMStore, XPBackgroundUpdates;
@interface AppDelegate : UIResponder <UIApplicationDelegate> {
  UIWindow *window_;
  MMStore *store_;
  XPBackgroundUpdates *background_;
}
- (UIWindow *)window;
- (void)setWindow:(UIWindow *)window;
@end
