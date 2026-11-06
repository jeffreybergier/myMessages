#import "MMManagement.h"
#import "MMStore.h"

@interface MMManagement (Private)
- (void)sectionChanged:(id)sender;
- (void)changed:(NSNotification *)note;
@end
@implementation MMManagement
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithWindowNibName:@"unused"];
  if (self) {
    store_ = [store retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (void)loadWindow;
{
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,760,600)
    styleMask:XPWindowStyle backing:NSBackingStoreBuffered defer:NO];
  NSView *view = [window contentView];
  NSScrollView *list = [[NSScrollView alloc] initWithFrame:NSMakeRect(16,305,728,230)];
  NSScrollView *details = [[NSScrollView alloc] initWithFrame:NSMakeRect(16,100,728,150)];
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"item"];
  [window setReleasedWhenClosed:NO]; [window setTitle:@"Outbox, Recovery & Storage"];
  [window setMinSize:NSMakeSize(760,622)];
  section_ = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(16,550,250,28) pullsDown:NO];
  [section_ addItemsWithTitles:[NSArray arrayWithObjects:@"Outbox",@"Recovered Drafts",@"History Coverage",@"Attachments",nil]];
  [section_ setTarget:self]; [section_ setAction:@selector(sectionChanged:)]; [view addSubview:section_];
  table_ = [[NSTableView alloc] initWithFrame:[list bounds]];
  [column setWidth:708]; [[column headerCell] setStringValue:@"Item — state"];
  [table_ addTableColumn:column]; [column release]; [table_ setDataSource:self]; [table_ setDelegate:self];
  [list setDocumentView:table_]; [list setHasVerticalScroller:YES]; [view addSubview:list]; [list release];
  detail_ = [[NSTextView alloc] initWithFrame:[details bounds]];
  [detail_ setEditable:NO]; [detail_ setRichText:NO]; [detail_ setFont:[NSFont systemFontOfSize:12]];
  [detail_ setHorizontallyResizable:NO]; [[detail_ textContainer] setWidthTracksTextView:YES];
  [detail_ setAutoresizingMask:NSViewWidthSizable];
  [details setDocumentView:detail_]; [details setHasVerticalScroller:YES]; [view addSubview:details]; [details release];
  action_ = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(16,265,300,28) pullsDown:NO];
  [view addSubview:action_];
  [view addSubview:[NSButton XP_button:@"Apply to Selected" frame:NSMakeRect(320,265,150,28) target:self action:@selector(apply:)]];
  [view addSubview:[NSButton XP_button:@"Previous" frame:NSMakeRect(535,550,100,28) target:self action:@selector(previous:)]];
  [view addSubview:[NSButton XP_button:@"Next" frame:NSMakeRect(640,550,100,28) target:self action:@selector(next:)]];
  [view addSubview:[NSTextField XP_label:@"Media budget (MB):" frame:NSMakeRect(16,64,140,22)]];
  budget_ = [[NSTextField alloc] initWithFrame:NSMakeRect(160,63,65,24)]; [budget_ setStringValue:@"64"]; [view addSubview:budget_];
  [view addSubview:[NSButton XP_button:@"Set Budget" frame:NSMakeRect(230,62,110,28) target:self action:@selector(budget:)]];
  [view addSubview:[NSButton XP_button:@"Remove Local Profile…" frame:NSMakeRect(535,62,205,28) target:self action:@selector(forget:)]];
  status_ = [[NSTextField XP_label:@"" frame:NSMakeRect(16,8,728,48)] retain];
  [status_ setFont:[NSFont systemFontOfSize:10]]; [view addSubview:status_];
  [window center]; [self setWindow:window]; [window release]; [self sectionChanged:nil];
}
- (NSString *)section;
{
  return [[NSArray arrayWithObjects:@"outbox",@"drafts",@"coverage",@"media",nil] objectAtIndex:(NSUInteger)[section_ indexOfSelectedItem]];
}
- (NSDictionary *)selected;
{
  NSInteger row = [table_ selectedRow];
  return row >= 0 && (NSUInteger)row < [items_ count] ? [items_ objectAtIndex:(NSUInteger)row] : nil;
}
- (void)sectionChanged:(id)sender;
{
  (void)sender; offset_ = 0;
  [action_ removeAllItems];
  if ([[self section] isEqualToString:@"outbox"]) [action_ addItemsWithTitles:[NSArray arrayWithObjects:@"Retry (may duplicate)",@"Discard never-submitted operation",@"Copy text to selected conversation draft",nil]];
  else if ([[self section] isEqualToString:@"drafts"]) [action_ addItemWithTitle:@"Copy into selected conversation draft"];
  else if ([[self section] isEqualToString:@"media"]) [action_ addItemsWithTitles:[NSArray arrayWithObjects:@"Download JPEG preview",@"Download original",@"Keep original offline",@"Unpin",@"Export original (reveal file)",nil]];
  else [action_ addItemWithTitle:@"Select a conversation in the main window"];
  [self changed:nil];
}
- (void)changed:(NSNotification *)note;
{
  NSString *selected = [[[self selected] objectForKey:@"id"] copy];
  NSUInteger i;
  (void)note;
  if (!table_) { [selected release]; return; }
  [items_ release]; items_ = [[store_ managementItems:[self section] offset:offset_] retain];
  [table_ reloadData]; [table_ deselectAll:self];
  for (i=0;i<[items_ count];i++) if ([[[items_ objectAtIndex:i] objectForKey:@"id"] isEqualToString:selected])
    [table_ selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
  [selected release]; [self tableViewSelectionDidChange:[NSNotification notificationWithName:NSTableViewSelectionDidChangeNotification object:table_]];
  [status_ setStringValue:[store_ managementStatus]]; [status_ setToolTip:[store_ managementStatus]];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table;
{
  (void)table; return (NSInteger)[items_ count];
}
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row;
{
  NSDictionary *item = [items_ objectAtIndex:(NSUInteger)row]; (void)table; (void)column;
  return [NSString stringWithFormat:@"%@ — %@",[item objectForKey:@"title"],[item objectForKey:@"state"]];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note;
{
  NSDictionary *item = [self selected]; (void)note;
  [detail_ setString:item ? [item objectForKey:@"detail"] : @"Select an item. Recovery copies into the conversation selected in the main window; the quarantined original is retained. Pinned media is never automatically evicted."];
}
- (void)previous:(id)sender;
{
  (void)sender; if (offset_>=50) offset_-=50; [self changed:nil];
}
- (void)next:(id)sender;
{
  (void)sender; if ([items_ count]==50) offset_+=50; [self changed:nil];
}
- (BOOL)confirm:(NSString *)title message:(NSString *)message;
{
  NSAlert *alert = [[[NSAlert alloc] init] autorelease];
  [alert setMessageText:title]; [alert setInformativeText:message];
  [alert addButtonWithTitle:@"Continue"]; [alert addButtonWithTitle:@"Cancel"];
  return [alert runModal]==NSAlertFirstButtonReturn;
}
- (void)apply:(id)sender;
{
  NSDictionary *item = [[self selected] retain];
  NSString *action = nil, *error = nil;
  NSInteger index = [action_ indexOfSelectedItem];
  (void)sender;
  if (!item) return;
  if ([[self section] isEqualToString:@"outbox"]) action = index==0 ? @"retry" : (index==1 ? @"discard" : @"copy");
  else if ([[self section] isEqualToString:@"drafts"]) action = @"recover";
  else if ([[self section] isEqualToString:@"media"]) action = [[NSArray arrayWithObjects:@"preview",@"download",@"pin",@"unpin",@"export",nil] objectAtIndex:(NSUInteger)index];
  if (!action) { [item release]; return; }
  if (([action isEqualToString:@"retry"] || [action isEqualToString:@"discard"] || [action isEqualToString:@"recover"] || [action isEqualToString:@"copy"]) &&
      ![self confirm:@"Apply to this selected item?" message:[NSString stringWithFormat:@"%@\n\nRetry can duplicate an already delivered message. Discard only works before any submission. Recovery appends to the draft for “%@” without sending.",[item objectForKey:@"detail"],[store_ selectedTitle]]]) { [item release]; return; }
  if ([action isEqualToString:@"export"]) {
    NSURL *url = [store_ exportAttachment:[item objectForKey:@"id"] error:&error];
    if (url) {
      /* Typed runtime dispatch avoids deprecated-header warnings on new SDKs. */
      NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
      SEL selector = NSSelectorFromString(@"selectFile:inFileViewerRootedAtPath:");
      if ([workspace respondsToSelector:selector]) {
        BOOL (*XPReveal)(id,SEL,NSString *,NSString *) = (BOOL (*)(id,SEL,NSString *,NSString *))[workspace methodForSelector:selector];
        XPReveal(workspace,selector,[url path],@"");
      }
    }
  } else [store_ managementAction:action identifier:[item objectForKey:@"id"] error:&error];
  [item release]; [self changed:nil]; if (error) [detail_ setString:error];
}
- (void)budget:(id)sender;
{
  NSString *error = nil; (void)sender;
  [store_ managementAction:@"budget" identifier:[budget_ stringValue] error:&error];
  [self changed:nil]; if (error) [detail_ setString:error];
}
- (void)forget:(id)sender;
{
  NSString *error = nil; (void)sender;
  if (![self confirm:@"Remove this local profile and credential?" message:@"This permanently removes this origin’s downloaded text, attachments, drafts, recovery copies and local outbox. Back up anything you need first. It cannot cancel server-accepted sends, erase backups, or revoke the server token. Other profiles are untouched."]) return;
  [store_ forgetCurrentProfile:&error]; [self changed:nil]; if (error) [detail_ setString:error];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [table_ setDelegate:nil]; [table_ setDataSource:nil];
  [section_ setTarget:nil]; [action_ setTarget:nil];
  [store_ release]; [section_ release]; [action_ release]; [table_ release];
  [detail_ release]; [status_ release]; [budget_ release]; [items_ release];
  [super dealloc];
}
@end
