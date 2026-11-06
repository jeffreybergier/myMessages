#import <UIKit/UIKit.h>
@class MMStore;
@interface AppDelegate : UIResponder <UIApplicationDelegate> {
  UIWindow *window_;
  MMStore *store_;
}
- (UIWindow *)window;
- (void)setWindow:(UIWindow *)window;
@end
