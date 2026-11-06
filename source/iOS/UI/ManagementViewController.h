#import <UIKit/UIKit.h>
@class MMStore;
@interface ManagementViewController : UITableViewController <UIAlertViewDelegate, UIDocumentInteractionControllerDelegate> {
  MMStore *store_;
  NSString *section_;
  NSArray *items_, *actions_;
  NSDictionary *selected_;
  NSUInteger offset_;
  UILabel *status_;
  UIAlertView *alert_;
  UIDocumentInteractionController *document_;
}
- (id)initWithStore:(MMStore *)store section:(NSString *)section;
@end
