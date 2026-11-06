#import "XPAppKit.h"
#import <AICookieCutterWindowController.h>
@class MMStore, MMSettings;
@interface MMWindow : AICookieCutterWindowController <XPToolbarDelegate> {
  MMStore *store_;
  MMSettings *settings_;
  /* Owned controls; their borrowed action targets are cleared before teardown. */
  NSSegmentedControl *syncControl_, *toolsControl_;
}
- (id)initWithStore:(MMStore *)store;
- (void)showSettings:(id)sender;
- (void)refresh:(id)sender;
- (void)showDemo:(id)sender;
@end
