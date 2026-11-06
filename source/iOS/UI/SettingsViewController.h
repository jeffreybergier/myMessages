#import <UIKit/UIKit.h>
@class MMStore;
@interface SettingsViewController : UITableViewController <UITextFieldDelegate> {
  MMStore *store_;
  UITextField *url_, *token_;
  UILabel *help_;
}
- (id)initWithStore:(MMStore *)store;
@end
