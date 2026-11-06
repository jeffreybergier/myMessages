/* Synthetic native toolbar regression test. Compiled instead of main.m in a
 * separate build root. The fake model never starts a network worker. */
#import <AppKit/AppKit.h>
#import <AIFontAwesome.h>
#import "../source/macOS/MMWindow.h"
#import "MMStore.h"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(value) do { if (!(value)) { \
  fprintf(stderr, "FAIL toolbar line %d: %s\n", __LINE__, #value); \
  exit(1); \
} } while (0)

@interface MMStore (MMReplicaTestPrivate)
- (void)syncFinished:(NSDictionary *)result;
@end

@interface MMToolbarTestStore : MMStore {
  BOOL testBusy_;
  NSUInteger refreshes_, cancellations_, demos_;
}
- (NSUInteger)refreshes;
- (NSUInteger)cancellations;
- (NSUInteger)demos;
- (void)checkResetIsolation;
@end
@implementation MMToolbarTestStore
- (BOOL)isBusy;
{
  return testBusy_;
}
- (void)refresh;
{
  refreshes_++; testBusy_ = YES;
  [[NSNotificationCenter defaultCenter] postNotificationName:
    MMStoreDidChangeNotification object:self];
}
- (void)cancelSync;
{
  cancellations_++; testBusy_ = NO;
  [[NSNotificationCenter defaultCenter] postNotificationName:
    MMStoreDidChangeNotification object:self];
}
- (void)openDemo;
{
  demos_++;
  [super openDemo];
}
- (NSUInteger)refreshes;
{
  return refreshes_;
}
- (NSUInteger)cancellations;
{
  return cancellations_;
}
- (NSUInteger)demos;
{
  return demos_;
}
- (void)checkResetIsolation;
{
  NSDictionary *result;
  NSNumber *selected;
  CHECK([[self chatRows] count] > 0);
  [self selectChat:[[self chatRows] objectAtIndex:0]];
  selected = [[self selectedChatID] retain];
  generation_++;
  result = [NSDictionary dictionaryWithObjectsAndKeys:
    [NSNumber numberWithUnsignedLong:(unsigned long)(generation_ - 1)], @"generation",
    @"a different profile", @"path", [NSNumber numberWithBool:YES], @"identityChanged", nil];
  [self performSelector:@selector(syncFinished:) withObject:result];
  CHECK([[self selectedChatID] isEqual:selected]);
  result = [NSDictionary dictionaryWithObjectsAndKeys:
    [NSNumber numberWithUnsignedLong:(unsigned long)(generation_ - 1)], @"generation",
    path_, @"path", [NSNumber numberWithBool:YES], @"identityChanged", nil];
  [self performSelector:@selector(syncFinished:) withObject:result];
  CHECK([[self selectedChatID] longLongValue] == 0);
  CHECK([self chatRows] == nil);
  [selected release];
}
@end

#if MAC_OS_X_VERSION_MAX_ALLOWED >= 101200
#define XPTestMouseDown NSEventTypeLeftMouseDown
#define XPTestMouseUp NSEventTypeLeftMouseUp
#else
#define XPTestMouseDown NSLeftMouseDown
#define XPTestMouseUp NSLeftMouseUp
#endif

static void clickSegment(NSSegmentedControl *control, NSInteger index)
{
  NSPoint point = [control convertPoint:NSMakePoint(
    NSWidth([control bounds]) * ((CGFloat)index + 0.5) / [control segmentCount],
    NSHeight([control bounds]) / 2.0) toView:nil];
  NSEvent *down = [NSEvent mouseEventWithType:XPTestMouseDown location:point
    modifierFlags:0 timestamp:0 windowNumber:[[control window] windowNumber]
    context:nil eventNumber:1 clickCount:1 pressure:1];
  NSEvent *up = [NSEvent mouseEventWithType:XPTestMouseUp location:point
    modifierFlags:0 timestamp:0.1 windowNumber:[[control window] windowNumber]
    context:nil eventNumber:2 clickCount:1 pressure:0];
  /* A momentary cell deliberately does not preserve setSelectedSegment:.
   * Exercise actual tracking using events confined to this test application. */
  [NSApp postEvent:up atStart:YES];
  [control mouseDown:down];
  CHECK([control selectedSegment] == -1);
}

int main(void)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSAutoreleasePool *events;
  NSDictionary *environment = [[NSProcessInfo processInfo] environment];
  NSString *directory = [environment objectForKey:@"MYMESSAGES_DATA_DIR"];
  MMToolbarTestStore *store;
  MMWindow *controller;
  NSToolbar *toolbar;
  NSSegmentedControl *sync = nil, *tools = nil;
  NSMenu *syncMenu = nil, *toolsMenu = nil;
  NSImage *retina;
  NSWindow *settings = nil;
  NSDictionary *report;
  NSUInteger i;
  CHECK([[environment objectForKey:@"MYMESSAGES_DEMO"] isEqualToString:@"1"]);
  CHECK([directory hasPrefix:[NSHomeDirectory() stringByAppendingString:
    @"/Desktop/myMessages-toolbar-test-"]]);
  [NSApplication sharedApplication];
  events = [[NSAutoreleasePool alloc] init];
  store = [[MMToolbarTestStore alloc] init];
  controller = [[MMWindow alloc] initWithStore:store];
  [controller showWindow:nil]; [NSApp activateIgnoringOtherApps:YES];
  toolbar = [[controller window] toolbar];
  CHECK([toolbar displayMode] == NSToolbarDisplayModeIconOnly);
  for (i = 0; i < [[toolbar items] count]; i++) {
    NSToolbarItem *item = [[toolbar items] objectAtIndex:i];
    NSSegmentedControl *control = (NSSegmentedControl *)[item view];
    NSMenu *menu = [[item menuFormRepresentation] submenu];
    NSInteger segment;
    if (![[item itemIdentifier] isEqualToString:@"sync"] &&
        ![[item itemIdentifier] isEqualToString:@"tools"]) continue;
    CHECK([control isKindOfClass:[NSSegmentedControl class]]);
    CHECK([control segmentCount] == 2);
    CHECK([[control cell] trackingMode] == NSSegmentSwitchTrackingMomentary);
    CHECK(NSHeight([control frame]) <= 32);
    CHECK(NSEqualSizes([item minSize], [item maxSize]));
    CHECK([control toolTip] && [menu numberOfItems] == 2);
    for (segment = 0; segment < 2; segment++) {
      CHECK([[control imageForSegment:segment] isValid]);
      CHECK(NSEqualSizes([[control imageForSegment:segment] size], NSMakeSize(20, 20)));
      CHECK([[menu itemAtIndex:segment] target] == controller);
    }
    if ([[item itemIdentifier] isEqualToString:@"sync"]) {
      sync = control; syncMenu = menu;
    } else {
      tools = control; toolsMenu = menu;
    }
  }
  CHECK(sync && tools);
  CHECK([sync isEnabledForSegment:0] && ![sync isEnabledForSegment:1]);
  CHECK([tools isEnabledForSegment:0] && [tools isEnabledForSegment:1]);
  [syncMenu update];
  CHECK([[syncMenu itemAtIndex:0] isEnabled] && ![[syncMenu itemAtIndex:1] isEnabled]);
  clickSegment(sync, 1); CHECK([store cancellations] == 0);
  clickSegment(sync, 0);
  CHECK([store refreshes] == 1 && [store isBusy]);
  CHECK(![sync isEnabledForSegment:0] && [sync isEnabledForSegment:1]);
  CHECK(![tools isEnabledForSegment:0] && ![tools isEnabledForSegment:1]);
  [syncMenu update]; [toolsMenu update];
  CHECK(![[syncMenu itemAtIndex:0] isEnabled] && [[syncMenu itemAtIndex:1] isEnabled]);
  CHECK(![[toolsMenu itemAtIndex:0] isEnabled] && ![[toolsMenu itemAtIndex:1] isEnabled]);
  clickSegment(sync, 0); clickSegment(tools, 0);
  CHECK([store refreshes] == 1 && [store demos] == 0);
  clickSegment(sync, 1);
  CHECK([store cancellations] == 1 && ![store isBusy]);
  CHECK([sync isEnabledForSegment:0] && ![sync isEnabledForSegment:1]);
  clickSegment(tools, 0); CHECK([store demos] == 1 && [store isDemo]);
  clickSegment(tools, 1);
  [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
  for (i = 0; i < [[NSApp windows] count]; i++) {
    NSWindow *candidate = [[NSApp windows] objectAtIndex:i];
    if ([[candidate title] isEqualToString:@"Connect your Mac"] && [candidate isVisible])
      settings = candidate;
  }
  CHECK(settings);
  [settings performClose:nil];
  /* Menu/overflow sends NSMenuItem, not NSSegmentedControl. */
  CHECK([NSApp sendAction:[[syncMenu itemAtIndex:0] action]
    to:controller from:[syncMenu itemAtIndex:0]]);
  CHECK([store refreshes] == 2);
  CHECK([NSApp sendAction:[[syncMenu itemAtIndex:1] action]
    to:controller from:[syncMenu itemAtIndex:1]]);
  CHECK([store cancellations] == 2);
  retina = [AIFontAwesome imageForIcon:AIFAComments style:AIFontAwesomeStyleRegular
    iconSize:14 canvasSize:20 scale:2];
  CHECK([retina isValid] && NSEqualSizes([retina size], NSMakeSize(20, 20)));
  /* This checks logical sizing only: lockFocus backing resolution follows the
   * native display. Actual Retina sharpness needs a Retina device test. */
  [controller close]; [controller showWindow:nil];
  CHECK([[controller window] isVisible]);
  CHECK([sync target] == controller && [tools target] == controller);
  clickSegment(sync, 0); clickSegment(sync, 1);
  CHECK([store refreshes] == 3 && [store cancellations] == 3);
  [store checkResetIsolation];
  [store invalidate]; [controller close]; [controller release]; [store release];
  [events drain];
  report = [NSDictionary dictionaryWithObjectsAndKeys:
    [NSNumber numberWithBool:YES], @"toolbar_controls",
    [NSNumber numberWithBool:YES], @"busy_validation",
    [NSNumber numberWithBool:YES], @"actions_and_menu_fallback",
    [NSNumber numberWithBool:YES], @"scaled_canvas",
    [NSNumber numberWithBool:YES], @"window_reopen",
    [NSNumber numberWithBool:YES], @"reset_selection_isolation", nil];
  CHECK([report writeToFile:[directory stringByAppendingPathComponent:@"toolbar-smoke.plist"]
      atomically:YES]);
  puts("PASS: compact toolbar, actions, busy states, menu fallback, scaled canvas and window reopening");
  [pool drain]; return 0;
}
