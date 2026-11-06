#import "XPAppKit.h"
#import <AICookieCutterWindowController.h>
@class MMStore, MMSettings;
@interface MMWindow : AICookieCutterWindowController <XPToolbarDelegate> {
  MMStore *store_;
  MMSettings *settings_;
}
- (id)initWithStore:(MMStore *)store;
- (void)showSettings:(id)sender;
- (void)refresh:(id)sender;
- (void)showDemo:(id)sender;
@end
