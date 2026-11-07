#import <UIKit/UIKit.h>
@class MMStore;
@interface SettingsViewController : UITableViewController <UITextFieldDelegate> {
  MMStore *store_;
  UITextField *url_, *token_;
  UILabel *help_;
  UISwitch *live_, *alerts_, *background_;
}
- (id)initWithStore:(MMStore *)store;
@end
