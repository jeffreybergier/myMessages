#import "ManagementViewController.h"
#import "MMStore.h"
@implementation ManagementViewController
- (id)initWithStore:(MMStore *)store section:(NSString *)section;
{
  self = [super initWithStyle:UITableViewStylePlain];
  if (self) {
    store_ = store; section_ = [section copy];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (void)viewDidLoad;
{
  [super viewDidLoad]; [self setTitle:section_ ? [section_ capitalizedString] : @"Outbox & Storage"];
  status_ = [[UILabel alloc] initWithFrame:CGRectMake(10,0,300,150)];
  [status_ setNumberOfLines:0]; [status_ setFont:[UIFont systemFontOfSize:11]];
  [[self tableView] setTableFooterView:status_]; [[self tableView] setRowHeight:65];
  if (section_) {
    [self setToolbarItems:[NSArray arrayWithObjects:
      [[UIBarButtonItem alloc] initWithTitle:@"Previous" style:UIBarButtonItemStylePlain target:self action:@selector(previous:)],
      [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL],
      [[UIBarButtonItem alloc] initWithTitle:@"Next" style:UIBarButtonItemStylePlain target:self action:@selector(next:)],nil]];
  } else {
    [self setToolbarItems:[NSArray arrayWithObjects:
      [[UIBarButtonItem alloc] initWithTitle:@"Media Budget" style:UIBarButtonItemStylePlain target:self action:@selector(budget:)],
      [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL],
      [[UIBarButtonItem alloc] initWithTitle:@"Remove Profile" style:UIBarButtonItemStylePlain target:self action:@selector(forget:)],nil]];
  }
  [self changed:nil];
}
- (void)viewWillAppear:(BOOL)animated;
{
  [super viewWillAppear:animated]; [[self navigationController] setToolbarHidden:NO animated:animated];
  [self changed:nil];
}
- (void)changed:(NSNotification *)note;
{
  (void)note;
  if (![self isViewLoaded]) return;
  items_ = section_ ? [store_ managementItems:section_ offset:offset_] : [NSArray array];
  [status_ setText:[NSString stringWithFormat:@"%@\nPinned media is not automatically evicted. History bounds do not imply a complete archive.",[store_ managementStatus]]];
  [[self tableView] reloadData];
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{
  (void)table; (void)section; return section_ ? (NSInteger)[items_ count] : 4;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path;
{
  UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"management"];
  if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"management"];
  if (section_) {
    NSDictionary *item = [items_ objectAtIndex:(NSUInteger)[path row]];
    [[cell textLabel] setText:[item objectForKey:@"title"]]; [[cell detailTextLabel] setText:[item objectForKey:@"state"]];
  } else {
    [[cell textLabel] setText:[[NSArray arrayWithObjects:@"Outbox",@"Recovered Drafts",@"History Coverage",@"Attachments",nil] objectAtIndex:(NSUInteger)[path row]]];
    [[cell detailTextLabel] setText:@"Inspect local data and available actions"];
  }
  [cell setAccessoryType:UITableViewCellAccessoryDisclosureIndicator]; return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path;
{
  (void)table;
  if (!section_) {
    NSString *section = [[NSArray arrayWithObjects:@"outbox",@"drafts",@"coverage",@"media",nil] objectAtIndex:(NSUInteger)[path row]];
    [[self navigationController] pushViewController:[[ManagementViewController alloc] initWithStore:store_ section:section] animated:YES]; return;
  }
  selected_ = [items_ objectAtIndex:(NSUInteger)[path row]];
  actions_ = [NSArray array];
  if ([section_ isEqualToString:@"outbox"]) actions_ = [NSArray arrayWithObjects:@"retry",@"discard",@"copy",nil];
  if ([section_ isEqualToString:@"drafts"]) actions_ = [NSArray arrayWithObject:@"recover"];
  if ([section_ isEqualToString:@"media"]) actions_ = [NSArray arrayWithObjects:@"preview",@"download",@"pin",@"unpin",@"export",nil];
  alert_ = [[UIAlertView alloc] initWithTitle:[selected_ objectForKey:@"title"] message:[selected_ objectForKey:@"detail"] delegate:self cancelButtonTitle:@"Close" otherButtonTitles:nil];
  for (NSString *action in actions_) {
    NSString *title = action;
    if ([action isEqualToString:@"retry"]) title = @"Retry (may duplicate)";
    if ([action isEqualToString:@"discard"]) title = @"Discard never-submitted operation";
    if ([action isEqualToString:@"copy"]) title = @"Copy text to selected conversation draft";
    if ([action isEqualToString:@"recover"]) title = @"Copy to selected conversation draft";
    if ([action isEqualToString:@"preview"]) title = @"Download JPEG preview";
    if ([action isEqualToString:@"download"]) title = @"Download original";
    if ([action isEqualToString:@"pin"]) title = @"Keep original offline";
    if ([action isEqualToString:@"export"]) title = @"Export original";
    [alert_ addButtonWithTitle:title];
  }
  [alert_ show];
}
- (void)performAction:(NSString *)action;
{
  NSString *error = nil;
  if ([action isEqualToString:@"export"]) {
    NSURL *url = [store_ exportAttachment:[selected_ objectForKey:@"id"] error:&error];
    if (url) {
      document_ = [UIDocumentInteractionController interactionControllerWithURL:url];
      [document_ setDelegate:self];
      if (![document_ presentOptionsMenuFromRect:CGRectMake(0,0,100,50) inView:[self view] animated:YES]) error = @"No application is available to open this original. The downloaded copy is retained.";
    }
  } else [store_ managementAction:action identifier:[selected_ objectForKey:@"id"] error:&error];
  [self changed:nil]; if (error) [status_ setText:error];
}
- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index;
{
  /* A follow-up confirmation replaces alert_; detach the dismissed alert's
   * borrowed delegate before it outlives this controller during animation. */
  [alert setDelegate:nil];
  if (index == 0) return;
  if ([alert tag] == 1) { [self performAction:[actions_ objectAtIndex:0]]; return; }
  if ([alert tag] == 2) {
    NSString *error = nil;
    [store_ managementAction:@"budget" identifier:[[alert textFieldAtIndex:0] text] error:&error];
    [self changed:nil]; if (error) [status_ setText:error]; return;
  }
  if ([alert tag] == 3) {
    NSString *error = nil; [store_ forgetCurrentProfile:&error];
    [self changed:nil]; if (error) [status_ setText:error]; return;
  }
  if ((NSUInteger)index > [actions_ count]) return;
  NSString *action = [actions_ objectAtIndex:(NSUInteger)index-1];
  if ([action isEqualToString:@"retry"] || [action isEqualToString:@"discard"] || [action isEqualToString:@"recover"] || [action isEqualToString:@"copy"]) {
    actions_ = [NSArray arrayWithObject:action];
    alert_ = [[UIAlertView alloc] initWithTitle:@"Confirm selected operation"
      message:[NSString stringWithFormat:@"Retry may duplicate a delivered message. Discard only works before any submission. Recovery appends to “%@” without sending; the original is retained.",[store_ selectedTitle]]
      delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Continue",nil];
    [alert_ setTag:1]; [alert_ show];
  } else [self performAction:action];
}
- (void)previous:(id)sender;
{
  (void)sender; if (offset_>=50) offset_-=50; [self changed:nil];
}
- (void)next:(id)sender;
{
  (void)sender; if ([items_ count]==50) offset_+=50; [self changed:nil];
}
- (void)budget:(id)sender;
{
  (void)sender;
  alert_ = [[UIAlertView alloc] initWithTitle:@"Media budget (MB)" message:@"8–2048 MB; default 64. Pinned content may exceed the budget and will not be silently evicted." delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Set",nil];
  [alert_ setAlertViewStyle:UIAlertViewStylePlainTextInput]; [[alert_ textFieldAtIndex:0] setKeyboardType:UIKeyboardTypeNumberPad];
  [alert_ setTag:2]; [alert_ show];
}
- (void)forget:(id)sender;
{
  (void)sender;
  alert_ = [[UIAlertView alloc] initWithTitle:@"Remove local profile?" message:@"Permanently removes this origin’s cache, pinned media, drafts, recovery copies, local outbox and Keychain token. Back up anything needed first. This cannot cancel server-accepted sends, erase backups, or revoke the server token. Other profiles are untouched." delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Remove",nil];
  [alert_ setTag:3]; [alert_ show];
}
- (UIViewController *)documentInteractionControllerViewControllerForPreview:(UIDocumentInteractionController *)controller;
{
  (void)controller; return self;
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [alert_ setDelegate:nil]; [alert_ dismissWithClickedButtonIndex:0 animated:NO]; [document_ setDelegate:nil];
}
@end
