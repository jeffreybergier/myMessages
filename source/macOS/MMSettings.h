#import "XPAppKit.h"
@class MMStore;
@interface MMSettings : NSWindowController {
  MMStore *store_;
  NSTextField *url_, *error_;
  NSSecureTextField *token_;
  NSButton *live_, *alerts_;
}
- (id)initWithStore:(MMStore *)store;
@end
