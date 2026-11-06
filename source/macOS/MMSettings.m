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
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 340)
    styleMask:XPWindowStyle backing:NSBackingStoreBuffered defer:NO];
  NSView *view = [window contentView];
  [window setReleasedWhenClosed:NO]; [window setTitle:@"Connect your Mac"];
  [window setMinSize:NSMakeSize(520, 362)];
  [view addSubview:[NSTextField XP_label:@"SERVER ORIGIN" frame:NSMakeRect(24, 286, 460, 20)]];
  url_ = [[NSTextField alloc] initWithFrame:NSMakeRect(24, 254, 472, 26)];
  [url_ setStringValue:[[store_ serverURL] length] ? [store_ serverURL] : @"http://127.0.0.1:8098"];
  [view addSubview:url_];
  [view addSubview:[NSTextField XP_label:@"DEVICE TOKEN" frame:NSMakeRect(24, 213, 460, 20)]];
  token_ = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(24, 181, 472, 26)];
  [token_ setStringValue:[store_ token]]; [view addSubview:token_];
  [view addSubview:[NSTextField XP_label:
    @"Use HTTPS, or a loopback address forwarded over SSH. The token is stored in Keychain. Downloaded text is stored privately on this device.\n\nQueue stores messages locally; dispatch requires server opt-in. Local read positions never change Apple read receipts. Manage drafts, outbox and cached media from View → Outbox, Recovery & Storage."
    frame:NSMakeRect(24, 75, 472, 92)]];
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
- (void)cancel:(id)sender;
{
  (void)sender; [self close];
}
- (void)dealloc;
{
  [store_ release]; [url_ release]; [token_ release]; [error_ release];
  [super dealloc];
}
@end
