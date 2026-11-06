#import <UIKit/UIKit.h>
@class MMStore;
@interface MainViewController : UITableViewController <UISearchBarDelegate> {
  MMStore *store_;
  UISearchBar *search_;
  UILabel *status_;
}
- (id)initWithStore:(MMStore *)store;
@end
