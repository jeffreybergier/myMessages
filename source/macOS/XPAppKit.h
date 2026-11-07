#import <AppKit/AppKit.h>
#define XPWindowStyle ((NSUInteger)(1 | 2 | 4 | 8))
#if MAC_OS_X_VERSION_MAX_ALLOWED >= 1060
#define XPApplicationDelegate NSApplicationDelegate
#define XPTableDataSource NSTableViewDataSource
#define XPTableDelegate NSTableViewDelegate
#define XPToolbarDelegate NSToolbarDelegate
#define XPTextDelegate NSTextViewDelegate
#define XPControlDelegate NSControlTextEditingDelegate
#else
@protocol XPApplicationDelegate @end
@protocol XPTableDataSource @end
@protocol XPTableDelegate @end
@protocol XPToolbarDelegate @end
@protocol XPTextDelegate @end
@protocol XPControlDelegate @end
#endif
#if MAC_OS_X_VERSION_MAX_ALLOWED >= 101100
#define XPSearchDelegate NSSearchFieldDelegate
#else
#define XPSearchDelegate XPControlDelegate
#endif
#if MAC_OS_X_VERSION_MAX_ALLOWED >= 101200
#define XPBezelRounded NSBezelStyleRounded
#define XPTextLeft NSTextAlignmentLeft
#define XPSwitchButton NSButtonTypeSwitch
#define XPStateOn NSControlStateValueOn
#define XPStateOff NSControlStateValueOff
#else
#define XPBezelRounded NSRoundedBezelStyle
#define XPTextLeft NSLeftTextAlignment
#define XPSwitchButton NSSwitchButton
#define XPStateOn NSOnState
#define XPStateOff NSOffState
#endif
@interface NSApplication (XPAppKit)
- (void)XP_setApplicationMenu:(NSMenu *)menu;
@end
@interface NSWindow (XPAppKit)
/* Main-thread only; pre-HiDPI systems return 1.0. */
- (CGFloat)XP_backingScaleFactor;
@end
@interface NSSegmentedControl (XPAppKit)
/* Per-segment help on supported systems; retain a whole-control tooltip too. */
- (void)XP_setToolTip:(NSString *)tip forSegment:(NSInteger)segment;
@end
@interface NSTextField (XPAppKit)
+ (NSTextField *)XP_label:(NSString *)text frame:(NSRect)frame;
@end
@interface NSButton (XPAppKit)
+ (NSButton *)XP_button:(NSString *)title frame:(NSRect)frame target:(id)target action:(SEL)action;
@end
