#import <UIKit/UIKit.h>
@class MMStore;
@interface ConversationViewController : UIViewController <UIWebViewDelegate, UITextViewDelegate, UIAlertViewDelegate> {
  MMStore *store_;
  UIWebView *web_;
  UITextView *draft_;
  UILabel *status_, *draftLabel_;
  UIAlertView *confirmation_;
  NSUInteger revision_, draftRevision_;
  NSNumber *shownChat_;
  NSArray *historyButtons_;
  CGFloat keyboardTop_;
}
- (id)initWithStore:(MMStore *)store;
@end
