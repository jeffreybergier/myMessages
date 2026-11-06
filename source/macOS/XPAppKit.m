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
@implementation NSWindow (XPAppKit)
- (CGFloat)XP_backingScaleFactor;
{
  SEL selector = @selector(backingScaleFactor);
  if ([self respondsToSelector:selector]) {
    CGFloat (*scale)(id, SEL) =
      (CGFloat (*)(id, SEL))[self methodForSelector:selector];
    CGFloat value = scale(self, selector);
    if (value >= 1.0) return value;
  }
  return 1.0;
}
@end
@implementation NSSegmentedControl (XPAppKit)
- (void)XP_setToolTip:(NSString *)tip forSegment:(NSInteger)segment;
{
  SEL selector = @selector(setToolTip:forSegment:);
  if ([self respondsToSelector:selector]) {
    void (*setTip)(id, SEL, NSString *, NSInteger) =
      (void (*)(id, SEL, NSString *, NSInteger))[self methodForSelector:selector];
    setTip(self, selector, tip, segment);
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
