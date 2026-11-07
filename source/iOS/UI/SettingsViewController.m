#import "SettingsViewController.h"
#import "MMStore.h"
@implementation SettingsViewController
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithStyle:UITableViewStyleGrouped];
  if (self) store_ = store;
  return self;
}
- (void)viewDidLoad;
{
  [super viewDidLoad]; [self setTitle:@"Connect your Mac"];
  url_ = [[UITextField alloc] initWithFrame:CGRectMake(12, 7, 270, 30)];
  [url_ setText:[[store_ serverURL] length] ? [store_ serverURL] : @"http://127.0.0.1:8098"];
  [url_ setKeyboardType:UIKeyboardTypeURL]; [url_ setAutocorrectionType:UITextAutocorrectionTypeNo];
  [url_ setAutocapitalizationType:UITextAutocapitalizationTypeNone]; [url_ setDelegate:self];
  [url_ setFont:[UIFont systemFontOfSize:14]];
  [url_ setAutoresizingMask:UIViewAutoresizingFlexibleWidth];
  token_ = [[UITextField alloc] initWithFrame:CGRectMake(12, 7, 270, 30)];
  [token_ setText:[store_ token]]; [token_ setSecureTextEntry:YES];
  [token_ setPlaceholder:@"64-character device token"];
  [token_ setAutocorrectionType:UITextAutocorrectionTypeNo];
  [token_ setAutocapitalizationType:UITextAutocapitalizationTypeNone]; [token_ setDelegate:self];
  [token_ setFont:[UIFont systemFontOfSize:14]];
  [token_ setAutoresizingMask:UIViewAutoresizingFlexibleWidth];
  live_ = [[UISwitch alloc] init]; [live_ setOn:[store_ liveUpdatesEnabled]];
  alerts_ = [[UISwitch alloc] init]; [alerts_ setOn:[store_ localAlertsEnabled]];
  background_ = [[UISwitch alloc] init]; [background_ setOn:[store_ legacyBackgroundEnabled]];
  for (UISwitch *control in [NSArray arrayWithObjects:live_, alerts_, background_, nil])
    [control addTarget:self action:@selector(preferenceChanged:) forControlEvents:UIControlEventValueChanged];
  help_ = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, 296, 230)];
  [help_ setFont:[UIFont systemFontOfSize:13]]; [help_ setNumberOfLines:0];
  [help_ setTextColor:[UIColor grayColor]]; [help_ setBackgroundColor:[UIColor clearColor]];
  [help_ setText:@"Use HTTPS, or a loopback address forwarded over SSH. Your token is stored in Keychain.\n\nDownloaded messages stay on this device. Queue stores locally; sending requires server opt-in. Opening a chat only updates its local read position. Manage recovery, outbox and media from Outbox & Storage.\n\nSwitches save immediately. Alerts contain no message previews. Legacy background mode uses VoIP keep-alives and a background assertion; the OS can still suspend it. Modern iOS cannot guarantee background delivery. Reopening always resyncs."];
  [[self tableView] setTableFooterView:help_];
  [[self navigationItem] setLeftBarButtonItem:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel:)]];
  [[self navigationItem] setRightBarButtonItem:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save:)]];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table;
{
  (void)table; return 3;
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{
  (void)table; return section == 2 ? 3 : 1;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section;
{
  (void)table; return section == 0 ? @"Server origin" : section == 1 ? @"Device token" : @"Live updates & alerts";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path;
{
  UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
  (void)table;
  [cell setSelectionStyle:UITableViewCellSelectionStyleNone];
  if ([path section] < 2) [[cell contentView] addSubview:[path section] == 0 ? url_ : token_];
  else {
    NSInteger row = [path row];
    [[cell textLabel] setFont:[UIFont systemFontOfSize:14]];
    [[cell textLabel] setText:row == 0 ? @"Live updates" : row == 1 ? @"Local alerts" : @"Legacy background mode"];
    [cell setAccessoryView:row == 0 ? live_ : row == 1 ? alerts_ : background_];
  }
  return cell;
}
- (void)preferenceChanged:(UISwitch *)sender;
{
  if (sender == live_) [store_ setLiveUpdatesEnabled:[sender isOn]];
  else if (sender == alerts_) [store_ setLocalAlertsEnabled:[sender isOn]];
  else [store_ setLegacyBackgroundEnabled:[sender isOn]];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field;
{
  [field resignFirstResponder]; return YES;
}
- (void)save:(id)sender;
{
  NSString *error = nil;
  (void)sender; [[self view] endEditing:YES];
  if ([store_ configureURL:[url_ text] token:[token_ text] error:&error])
    [self dismissViewControllerAnimated:YES completion:nil];
  else { [help_ setTextColor:[UIColor redColor]]; [help_ setText:error]; }
}
- (void)cancel:(id)sender;
{
  (void)sender; [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)dealloc;
{
  [url_ setDelegate:nil]; [token_ setDelegate:nil];
}
@end
