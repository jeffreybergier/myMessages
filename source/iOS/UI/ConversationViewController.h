#import <UIKit/UIKit.h>
@class MMStore;
@interface ConversationViewController : UIViewController <UIWebViewDelegate, UITextViewDelegate> {
  MMStore *store_;
  UIWebView *web_;
  UITextView *draft_;
  UILabel *status_, *draftLabel_;
  NSUInteger revision_;
  CGFloat keyboardTop_;
}
- (id)initWithStore:(MMStore *)store;
@end
