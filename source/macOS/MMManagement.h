#import "XPAppKit.h"
@class MMStore;
/* Main-thread, local-only management UI; owns store and unregisters on teardown. */
@interface MMManagement : NSWindowController <XPTableDataSource, XPTableDelegate> {
  MMStore *store_;
  NSPopUpButton *section_, *action_;
  NSTableView *table_;
  NSTextView *detail_;
  NSTextField *status_, *budget_;
  NSArray *items_;
  NSUInteger offset_;
}
- (id)initWithStore:(MMStore *)store;
@end
