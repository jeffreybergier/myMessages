#import "MMWindow.h"
#import "MMSettings.h"
#import "MMStore.h"
#import <AIViewController.h>
#import <AIWebViewController.h>
#import <AIFontAwesome.h>

@interface MMChatCell : NSCell
@end
@implementation MMChatCell
- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView *)view;
{
  NSDictionary *chat = [self objectValue];
  NSString *title = [chat objectForKey:@"title"];
  BOOL selected = [self isHighlighted] && [[view window] firstResponder] == view;
  NSColor *text = selected ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.16 alpha:1];
  NSColor *secondary = selected ? [NSColor whiteColor] : [NSColor colorWithCalibratedWhite:0.43 alpha:1];
  NSMutableParagraphStyle *paragraph = [[[NSMutableParagraphStyle alloc] init] autorelease];
  NSDictionary *attributes;
  NSRect avatar = NSMakeRect(NSMinX(frame) + 12, NSMinY(frame) + 15, 34, 34);
  (void)view;
  [paragraph setLineBreakMode:NSLineBreakByTruncatingTail];
  [[NSColor colorWithCalibratedRed:0.38 green:0.62 blue:0.78 alpha:1] set];
  [[NSBezierPath bezierPathWithOvalInRect:avatar] fill];
  attributes = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:16], NSFontAttributeName,
    [NSColor whiteColor], NSForegroundColorAttributeName, nil];
  if ([title length]) [[title substringWithRange:[title rangeOfComposedCharacterSequenceAtIndex:0]]
    drawInRect:NSInsetRect(avatar, 10, 6) withAttributes:attributes];
  attributes = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont boldSystemFontOfSize:12], NSFontAttributeName,
    text, NSForegroundColorAttributeName, paragraph, NSParagraphStyleAttributeName, nil];
  [title drawInRect:NSMakeRect(NSMinX(frame) + 56, NSMinY(frame) + 10, NSWidth(frame) - 80, 18) withAttributes:attributes];
  attributes = [NSDictionary dictionaryWithObjectsAndKeys:[NSFont systemFontOfSize:11], NSFontAttributeName,
    secondary, NSForegroundColorAttributeName, paragraph, NSParagraphStyleAttributeName, nil];
  [[chat objectForKey:@"preview"] drawInRect:NSMakeRect(NSMinX(frame) + 56, NSMinY(frame) + 29, NSWidth(frame) - 66, 17) withAttributes:attributes];
  if ([[chat objectForKey:@"unread"] intValue] > 0) {
    [(selected ? [NSColor whiteColor] : [NSColor colorWithCalibratedRed:0.1 green:0.5 blue:0.85 alpha:1]) set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(frame) - 17, NSMinY(frame) + 15, 7, 7)] fill];
  }
}
@end

@interface MMChatsController : AIViewController <XPTableDataSource, XPTableDelegate, XPSearchDelegate> {
  MMStore *store_;
  NSTableView *table_;
  NSSearchField *search_;
  NSTextField *count_;
  BOOL reloading_;
}
- (id)initWithStore:(MMStore *)store;
- (void)changed:(NSNotification *)note;
@end
@implementation MMChatsController
- (id)initWithStore:(MMStore *)store;
{
  self = [super init];
  if (self) {
    store_ = [store retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (void)loadView;
{
  NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 260, 550)];
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 27, 260, 468)];
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"chat"];
  MMChatCell *cell = [[MMChatCell alloc] init];
  search_ = [[NSSearchField alloc] initWithFrame:NSMakeRect(12, 510, 236, 26)];
  [search_ setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [search_ setDelegate:self]; [[search_ cell] setPlaceholderString:@"Find a conversation"];
  [view addSubview:search_];
  count_ = [[NSTextField XP_label:@"CONVERSATIONS" frame:NSMakeRect(12, 3, 236, 19)] retain];
  [count_ setFont:[NSFont systemFontOfSize:10]]; [count_ setTextColor:[NSColor grayColor]];
  [count_ setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin]; [view addSubview:count_];
  table_ = [[NSTableView alloc] initWithFrame:[scroll bounds]];
  [column setWidth:260]; [column setDataCell:cell]; [cell release];
  [table_ addTableColumn:column]; [column release];
  [table_ setHeaderView:nil]; [table_ setRowHeight:64];
  [table_ setIntercellSpacing:NSMakeSize(0, 0)];
  [table_ setColumnAutoresizingStyle:NSTableViewLastColumnOnlyAutoresizingStyle];
  [table_ setBackgroundColor:[NSColor colorWithCalibratedRed:0.95 green:0.96 blue:0.98 alpha:1]];
  [table_ setDataSource:self]; [table_ setDelegate:self];
  [scroll setHasVerticalScroller:YES]; [scroll setAutohidesScrollers:YES];
  [scroll setBorderType:NSNoBorder]; [scroll setDocumentView:table_];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [view addSubview:scroll]; [scroll release]; [self setView:view]; [view release];
}
- (void)viewDidLoad;
{
  [super viewDidLoad]; [self changed:nil];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table;
{
  (void)table; return (NSInteger)[[store_ chatRows] count];
}
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row;
{
  (void)table; (void)column;
  return [[store_ chatRows] objectAtIndex:(NSUInteger)row];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note;
{
  NSInteger selected = [table_ selectedRow];
  (void)note;
  if (!reloading_ && selected >= 0 && (NSUInteger)selected < [[store_ chatRows] count])
    [store_ selectChat:[[store_ chatRows] objectAtIndex:(NSUInteger)selected]];
}
- (void)controlTextDidChange:(NSNotification *)note;
{
  if ([note object] == search_) [store_ setFilter:[search_ stringValue]];
}
- (void)changed:(NSNotification *)note;
{
  NSUInteger selected;
  (void)note;
  if (!table_ || reloading_) return;
  reloading_ = YES;
  [table_ reloadData];
  [count_ setStringValue:[NSString stringWithFormat:@"%lu CONVERSATIONS • %@",
    (unsigned long)[[store_ chatRows] count], [store_ isDemo] ? @"DEMO" : @"CACHED"]];
  selected = [[store_ chatRows] count] ? [[store_ chatRows] indexForChatID:[store_ selectedChatID]] : NSNotFound;
  if (selected != NSNotFound) [table_ selectRowIndexes:[NSIndexSet indexSetWithIndex:selected] byExtendingSelection:NO];
  else [table_ deselectAll:self];
  reloading_ = NO;
  if ([[store_ selectedChatID] longLongValue] == 0 && [[store_ chatRows] count])
    [table_ selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [table_ setDelegate:nil]; [table_ setDataSource:nil]; [search_ setDelegate:nil];
  [table_ release]; [search_ release]; [count_ release]; [store_ release]; [super dealloc];
}
@end

@interface MMTranscriptController : AIWebViewController <XPTextDelegate> {
  MMStore *store_;
  NSTextField *status_;
  NSTextView *draft_;
  NSScrollView *draftScroll_;
  NSButton *more_, *newer_;
  NSNumber *shownChat_;
  NSUInteger revision_;
  BOOL settingDraft_;
}
- (id)initWithStore:(MMStore *)store;
- (void)changed:(NSNotification *)note;
@end
@implementation MMTranscriptController
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithBaseURL:[store profileURL]];
  if (self) {
    store_ = [store retain];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (NSURL *)contentURL;
{
  return [store_ transcriptURL];
}
- (void)viewDidLoad;
{
  [super viewDidLoad];
  status_ = [[NSTextField XP_label:@"" frame:NSMakeRect(12, 8, 530, 18)] retain];
  [status_ setFont:[NSFont systemFontOfSize:11]]; [status_ setTextColor:[NSColor grayColor]];
  [status_ setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  [[self view] addSubview:status_];
  draftScroll_ = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 48, 470, 44)];
  [draftScroll_ setBorderType:NSBezelBorder]; [draftScroll_ setHasVerticalScroller:YES];
  [draftScroll_ setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  draft_ = [[NSTextView alloc] initWithFrame:[[draftScroll_ contentView] bounds]];
  [draft_ setFont:[NSFont systemFontOfSize:13]]; [draft_ setRichText:NO];
  [draft_ setHorizontallyResizable:NO]; [draft_ setVerticallyResizable:YES];
  [draft_ setAutoresizingMask:NSViewWidthSizable];
  [[draft_ textContainer] setWidthTracksTextView:YES];
  [draft_ setDelegate:self]; [draftScroll_ setDocumentView:draft_]; [[self view] addSubview:draftScroll_];
  {
    NSTextField *label = [NSTextField XP_label:@"LOCAL DRAFT — sending is not available in v0.1" frame:NSMakeRect(12, 29, 480, 16)];
    [label setFont:[NSFont systemFontOfSize:10]]; [label setTextColor:[NSColor grayColor]];
    [label setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin]; [[self view] addSubview:label];
  }
  more_ = [[NSButton XP_button:@"Older" frame:NSMakeRect(480, 50, 104, 30) target:self action:@selector(more:)] retain];
  [more_ setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin]; [[self view] addSubview:more_];
  newer_ = [[NSButton XP_button:@"Newer" frame:NSZeroRect target:self action:@selector(newer:)] retain];
  [newer_ setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin]; [[self view] addSubview:newer_];
  [self viewDidLayout]; [self changed:nil];
}
- (void)viewDidLayout;
{
  NSRect bounds = [[self view] bounds];
  [super viewDidLayout];
  [[self webView] setFrame:NSMakeRect(0, 104, NSWidth(bounds), MAX(0, NSHeight(bounds) - 104))];
  [draftScroll_ setFrame:NSMakeRect(12, 48, MAX(80, NSWidth(bounds) - 130), 44)];
  [more_ setFrame:NSMakeRect(NSWidth(bounds) - 112, 70, 104, 28)];
  [newer_ setFrame:NSMakeRect(NSWidth(bounds) - 112, 43, 104, 28)];
  [status_ setFrame:NSMakeRect(12, 7, MAX(0, NSWidth(bounds) - 24), 18)];
}
- (void)changed:(NSNotification *)note;
{
  (void)note;
  if (!status_) return;
  [status_ setStringValue:[store_ status]]; [status_ setToolTip:[store_ status]];
  [draft_ setEditable:[[store_ selectedChatID] longLongValue] > 0];
  [more_ setEnabled:[store_ canShowMore]]; [newer_ setEnabled:[store_ canShowNewer]];
  if (![shownChat_ isEqual:[store_ selectedChatID]]) {
    [shownChat_ release]; shownChat_ = [[store_ selectedChatID] retain];
    settingDraft_ = YES; [draft_ setString:[store_ draft]]; settingDraft_ = NO;
  }
  if (revision_ != [store_ transcriptRevision]) {
    revision_ = [store_ transcriptRevision]; [self reloadContent];
  }
}
- (void)textDidChange:(NSNotification *)note;
{
  (void)note;
  if (!settingDraft_ && ![store_ saveDraft:[draft_ string]])
    [status_ setStringValue:@"Draft could not be saved. Check disk space or shorten it."];
}
- (void)more:(id)sender;
{
  (void)sender; [store_ showMore];
}
- (void)newer:(id)sender;
{
  (void)sender; [store_ showNewer];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [draft_ setDelegate:nil]; [draft_ release]; [draftScroll_ release];
  [status_ release]; [more_ release]; [newer_ release]; [shownChat_ release]; [store_ release]; [super dealloc];
}
@end

@interface MMWindow (Private)
- (void)changed:(NSNotification *)note;
@end

@implementation MMWindow
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithTitle:@"myMessages" autosaveName:@"myMessages-main"];
  if (self) {
    MMChatsController *chats = [[MMChatsController alloc] initWithStore:store];
    MMTranscriptController *transcript = [[MMTranscriptController alloc] initWithStore:store];
    store_ = [store retain];
    [self setSidebarViewController:chats]; [self setDetailViewController:transcript];
    [self setSidebarWidthLimits:AIMinMidMaxMake(200, 260, 360)];
    [self setSplitViewAutosaveName:@"myMessages-split"];
    [chats release]; [transcript release];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (void)windowDidLoad;
{
  NSToolbar *toolbar;
  [super windowDidLoad];
  [[self window] setContentSize:NSMakeSize(920, 600)];
  [[self window] setMinSize:NSMakeSize(740, 480)]; [[self window] center];
  toolbar = [[NSToolbar alloc] initWithIdentifier:@"myMessages-main-toolbar"];
  [toolbar setDelegate:self]; [toolbar setDisplayMode:NSToolbarDisplayModeIconAndLabel];
  [toolbar setAllowsUserCustomization:NO]; [[self window] setToolbar:toolbar];
  [toolbar release]; [self aiSetUnifiedToolbarStyle];
  [self changed:nil];
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar;
{
  (void)toolbar;
  return [NSArray arrayWithObjects:@"refresh", @"cancel", NSToolbarFlexibleSpaceItemIdentifier, @"demo", @"settings", nil];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar;
{
  return [self toolbarDefaultItemIdentifiers:toolbar];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)insert;
{
  NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
  AIFontAwesomeIcon icon = AIFAArrowsRotate;
  NSString *label = @"Refresh";
  SEL action = @selector(refresh:);
  (void)toolbar; (void)insert;
  if ([identifier isEqualToString:@"settings"]) { icon = AIFAGear; label = @"Settings"; action = @selector(showSettings:); }
  if ([identifier isEqualToString:@"demo"]) { icon = AIFAComments; label = @"Offline Demo"; action = @selector(showDemo:); }
  if ([identifier isEqualToString:@"cancel"]) { icon = AIFACircleXmark; label = @"Cancel Sync"; action = @selector(cancel:); }
  [item setLabel:label]; [item setPaletteLabel:label]; [item setToolTip:label];
  [item setTarget:self]; [item setAction:action];
  [item setImage:[AIFontAwesome imageForIcon:icon pointSize:24 scale:1]];
  return item;
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item;
{
  if ([[item itemIdentifier] isEqualToString:@"cancel"]) return [store_ isBusy];
  if ([[item itemIdentifier] isEqualToString:@"refresh"]) return ![store_ isBusy];
  return ![store_ isBusy];
}
- (void)changed:(NSNotification *)note;
{
  (void)note;
  if (![self isWindowLoaded]) return;
  [[self window] setTitle:[NSString stringWithFormat:@"%@ — myMessages%@", [store_ selectedTitle], [store_ isDemo] ? @" (Demo)" : @""]];
  [[[self window] toolbar] validateVisibleItems];
}
- (void)showSettings:(id)sender;
{
  (void)sender;
  [settings_ close]; [settings_ release]; settings_ = [[MMSettings alloc] initWithStore:store_];
  [settings_ showWindow:self];
}
- (void)refresh:(id)sender;
{
  (void)sender; [store_ refresh];
}
- (void)cancel:(id)sender;
{
  (void)sender; [store_ cancelSync];
}
- (void)showDemo:(id)sender;
{
  (void)sender; [store_ openDemo];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  if ([self isWindowLoaded]) [[[self window] toolbar] setDelegate:nil];
  [settings_ close]; [settings_ release]; [store_ release]; [super dealloc];
}
@end
