#import "MMSettings.h"
#import "MMStore.h"
@implementation MMSettings
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithWindowNibName:@"unused"];
  if (self) store_ = [store retain];
  return self;
}
- (void)loadWindow;
{
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 420)
    styleMask:XPWindowStyle backing:NSBackingStoreBuffered defer:NO];
  NSView *view = [window contentView];
  [window setReleasedWhenClosed:NO]; [window setTitle:@"Connect your Mac"];
  [window setMinSize:NSMakeSize(520, 442)];
  [view addSubview:[NSTextField XP_label:@"SERVER ORIGIN" frame:NSMakeRect(24, 366, 460, 20)]];
  url_ = [[NSTextField alloc] initWithFrame:NSMakeRect(24, 334, 472, 26)];
  [url_ setStringValue:[[store_ serverURL] length] ? [store_ serverURL] : @"http://127.0.0.1:8098"];
  [view addSubview:url_];
  [view addSubview:[NSTextField XP_label:@"DEVICE TOKEN" frame:NSMakeRect(24, 293, 460, 20)]];
  token_ = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(24, 261, 472, 26)];
  [token_ setStringValue:[store_ token]]; [view addSubview:token_];
  [view addSubview:[NSTextField XP_label:
    @"Use HTTPS or a loopback SSH tunnel. Tokens use Keychain; downloaded messages stay in private local files.\n\nSending requires server opt-in. Local read positions never change Apple read receipts. Manage drafts and media from View → Outbox, Recovery & Storage."
    frame:NSMakeRect(24, 155, 472, 92)]];
  live_ = [[NSButton alloc] initWithFrame:NSMakeRect(24, 122, 472, 24)];
  [live_ setButtonType:XPSwitchButton]; [live_ setTitle:@"Live updates (automatic reconnect; switches save immediately)"];
  [live_ setState:[store_ liveUpdatesEnabled] ? XPStateOn : XPStateOff];
  [live_ setTarget:self]; [live_ setAction:@selector(preferenceChanged:)];
  [view addSubview:live_];
  alerts_ = [[NSButton alloc] initWithFrame:NSMakeRect(24, 94, 472, 24)];
  [alerts_ setButtonType:XPSwitchButton];
  [alerts_ setTitle:@"Local alerts when inactive (no message previews; Mac OS X 10.8+)"];
  [alerts_ setState:[store_ localAlertsEnabled] ? XPStateOn : XPStateOff];
  [alerts_ setTarget:self]; [alerts_ setAction:@selector(preferenceChanged:)];
  [view addSubview:alerts_];
  error_ = [[NSTextField XP_label:@"" frame:NSMakeRect(24, 48, 472, 32)] retain];
  [error_ setTextColor:[NSColor redColor]]; [error_ setFont:[NSFont systemFontOfSize:11]];
  [view addSubview:error_];
  [view addSubview:[NSButton XP_button:@"Cancel" frame:NSMakeRect(288, 10, 96, 32) target:self action:@selector(cancel:)]];
  [view addSubview:[NSButton XP_button:@"Save & Connect" frame:NSMakeRect(380, 10, 124, 32) target:self action:@selector(save:)]];
  [window center]; [self setWindow:window]; [window release];
}
- (void)save:(id)sender;
{
  NSString *error = nil;
  (void)sender;
  if (![store_ configureURL:[url_ stringValue] token:[token_ stringValue] error:&error]) {
    [error_ setStringValue:error ? error : @"Could not save settings."]; return;
  }
  [self close];
}
- (void)preferenceChanged:(id)sender;
{
  if (sender == live_) [store_ setLiveUpdatesEnabled:[live_ state] == XPStateOn];
  else [store_ setLocalAlertsEnabled:[alerts_ state] == XPStateOn];
}
- (void)cancel:(id)sender;
{
  (void)sender; [self close];
}
- (void)dealloc;
{
  [store_ release]; [url_ release]; [token_ release]; [error_ release];
  [live_ release]; [alerts_ release];
  [super dealloc];
}
@end
