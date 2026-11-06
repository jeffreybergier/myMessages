#import "XPAppKit.h"
@implementation NSApplication (XPAppKit)
- (void)XP_setApplicationMenu:(NSMenu *)menu;
{
  SEL selector = @selector(setAppleMenu:);
  if ([self respondsToSelector:selector]) {
    void (*install)(id, SEL, NSMenu *) =
      (void (*)(id, SEL, NSMenu *))[self methodForSelector:selector];
    install(self, selector, menu);
  }
}
@end
@implementation NSTextField (XPAppKit)
+ (NSTextField *)XP_label:(NSString *)text frame:(NSRect)frame;
{
  NSTextField *label = [[[NSTextField alloc] initWithFrame:frame] autorelease];
  [label setStringValue:text]; [label setEditable:NO]; [label setSelectable:NO];
  [label setBordered:NO]; [label setDrawsBackground:NO];
  [label setFont:[NSFont systemFontOfSize:12]];
  return label;
}
@end
@implementation NSButton (XPAppKit)
+ (NSButton *)XP_button:(NSString *)title frame:(NSRect)frame target:(id)target action:(SEL)action;
{
  NSButton *button = [[[NSButton alloc] initWithFrame:frame] autorelease];
  [button setTitle:title]; [button setBezelStyle:XPBezelRounded];
  [button setTarget:target]; [button setAction:action];
  return button;
}
@end
