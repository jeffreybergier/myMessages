#import "MMWindow.h"
#import "MMStore.h"
#import "MMManagement.h"
#import <AILocalNotificationCenter.h>

@interface MMAppDelegate : NSObject <XPApplicationDelegate, AILocalNotificationCenterDelegate> {
  MMStore *store_;
  MMWindow *window_;
  MMManagement *management_;
}
@end
@implementation MMAppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)note;
{
  (void)note;
  store_ = [[MMStore alloc] init];
  [[AILocalNotificationCenter defaultCenter] setDelegate:self];
  [store_ setNotificationCenter:[AILocalNotificationCenter defaultCenter]];
  [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
    selector:@selector(willSleep:) name:NSWorkspaceWillSleepNotification object:nil];
  [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
    selector:@selector(didWake:) name:NSWorkspaceDidWakeNotification object:nil];
  window_ = [[MMWindow alloc] initWithStore:store_];
  [window_ showWindow:self]; [NSApp activateIgnoringOtherApps:YES]; [store_ start];
  if ([[[[NSProcessInfo processInfo] environment] objectForKey:@"MYMESSAGES_UI_SMOKE"] isEqualToString:@"1"])
    [self performSelector:@selector(checkWindowLifecycle) withObject:nil afterDelay:3];
}
- (void)checkWindowLifecycle;
{
  NSString *directory = [[[NSProcessInfo processInfo] environment] objectForKey:@"MYMESSAGES_DATA_DIR"];
  BOOL drafts = NO, filtering = NO;
  if ([store_ isDemo] && [[store_ chatRows] count] >= 2) {
    NSDictionary *first = [[[store_ chatRows] objectAtIndex:0] retain];
    NSDictionary *second = [[[store_ chatRows] objectAtIndex:1] retain];
    [store_ selectChat:first]; [store_ saveDraft:@"Synthetic draft one"];
    [store_ selectChat:second]; [store_ saveDraft:@"Synthetic draft two"];
    [store_ selectChat:first]; drafts = [[store_ draft] isEqualToString:@"Synthetic draft one"];
    [store_ saveDraft:@""]; [store_ selectChat:second]; [store_ saveDraft:@""];
    [store_ setFilter:@"Weekend"]; filtering = [[store_ chatRows] count] == 1;
    [store_ setFilter:@""]; [store_ selectChat:first];
    [first release]; [second release];
  }
  [window_ close]; [window_ showWindow:self];
  if ([[[[NSProcessInfo processInfo] environment] objectForKey:@"MYMESSAGES_UI_SETTINGS"] isEqualToString:@"1"])
    [window_ showSettings:self];
  [[NSDictionary dictionaryWithObjectsAndKeys:
    [NSNumber numberWithBool:drafts], @"drafts", [NSNumber numberWithBool:filtering], @"filtering",
    [NSNumber numberWithBool:[[window_ window] isVisible]], @"reopened",
    [NSNumber numberWithUnsignedLong:(unsigned long)[[store_ chatRows] count]], @"chats",
    [NSNumber numberWithBool:[store_ isDemo]], @"synthetic",
    NSStringFromRect([[NSApp keyWindow] frame]), @"frame", nil]
    writeToFile:[directory stringByAppendingPathComponent:@"ui-smoke.plist"] atomically:YES];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible;
{
  (void)app; (void)visible; [window_ showWindow:self]; return YES;
}
- (void)applicationWillTerminate:(NSNotification *)note;
{
  (void)note;
  [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
  [[AILocalNotificationCenter defaultCenter] setDelegate:nil];
  [store_ invalidate];
}
- (void)applicationDidBecomeActive:(NSNotification *)note;
{
  (void)note;
  if (store_) [store_ resumeLiveUpdates];
}
- (void)willSleep:(NSNotification *)note;
{
  (void)note; [store_ pause];
}
- (void)didWake:(NSNotification *)note;
{
  (void)note; [store_ resumeLiveUpdates];
}
- (void)localNotificationCenter:(AILocalNotificationCenter *)center activatedWithUserInfo:(NSDictionary *)info;
{
  (void)center;
  if ([store_ acceptNotificationPayload:info]) {
    [window_ showWindow:self]; [NSApp activateIgnoringOtherApps:YES];
  }
}
- (void)retryLastSend:(id)sender;
{
  NSString *error = nil;
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  (void)sender;
  [alert setMessageText:@"Retry the latest failed or unknown send in this conversation?"];
  [alert setInformativeText:@"An unknown send may already have been delivered. Retrying creates a new operation and may send a duplicate. Sync first to get its latest status."];
  [alert addButtonWithTitle:@"Retry (may duplicate)"];
  [alert addButtonWithTitle:@"Cancel"];
  if ([alert runModal] != NSAlertFirstButtonReturn) return;
  if (![store_ retryLastSend:&error]) {
    alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:@"Could not retry"]; [alert setInformativeText:error];
    [alert addButtonWithTitle:@"OK"]; [alert runModal];
  }
}
- (void)showManagement:(id)sender;
{
  (void)sender;
  if (!management_) management_ = [[MMManagement alloc] initWithStore:store_];
  [management_ showWindow:self];
}
- (void)showSettings:(id)sender;
{
  [window_ showSettings:sender];
}
- (void)refresh:(id)sender;
{
  [window_ refresh:sender];
}
- (void)showDemo:(id)sender;
{
  [window_ showDemo:sender];
}
- (void)dealloc;
{
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
  [[AILocalNotificationCenter defaultCenter] setDelegate:nil];
  [store_ invalidate]; [management_ close]; [management_ release]; [window_ release]; [store_ release]; [super dealloc];
}
@end

int main(void)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSApplication *app = [NSApplication sharedApplication];
  MMAppDelegate *delegate = [[MMAppDelegate alloc] init];
  NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Main"];
  NSMenu *application = [[NSMenu alloc] initWithTitle:@""];
  NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
  NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
  NSMenuItem *item;
  item = [menu addItemWithTitle:@"" action:NULL keyEquivalent:@""];
  [menu setSubmenu:application forItem:item];
  [app XP_setApplicationMenu:application];
  [application addItemWithTitle:@"About myMessages" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
  [application addItem:[NSMenuItem separatorItem]];
  [[application addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","] setTarget:delegate];
  [application addItem:[NSMenuItem separatorItem]];
  [application addItemWithTitle:@"Quit myMessages" action:@selector(terminate:) keyEquivalent:@"q"];
  item = [menu addItemWithTitle:@"Edit" action:NULL keyEquivalent:@""]; [menu setSubmenu:edit forItem:item];
  [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
  [edit addItem:[NSMenuItem separatorItem]];
  [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
  item = [menu addItemWithTitle:@"View" action:NULL keyEquivalent:@""]; [menu setSubmenu:view forItem:item];
  [[view addItemWithTitle:@"Refresh" action:@selector(refresh:) keyEquivalent:@"r"] setTarget:delegate];
  [[view addItemWithTitle:@"Offline Demo" action:@selector(showDemo:) keyEquivalent:@"d"] setTarget:delegate];
  [[view addItemWithTitle:@"Outbox, Recovery & Storage…" action:@selector(showManagement:) keyEquivalent:@"o"] setTarget:delegate];
  [[view addItemWithTitle:@"Retry Last Failed/Unknown Send…" action:@selector(retryLastSend:) keyEquivalent:@""] setTarget:delegate];
  [app setMainMenu:menu]; [application release]; [edit release]; [view release]; [menu release];
  [app setDelegate:delegate]; [app run]; [app setDelegate:nil]; [delegate release]; [pool drain];
  return 0;
}
