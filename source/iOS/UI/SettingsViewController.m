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
  help_ = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, 296, 150)];
  [help_ setFont:[UIFont systemFontOfSize:13]]; [help_ setNumberOfLines:0];
  [help_ setTextColor:[UIColor grayColor]]; [help_ setBackgroundColor:[UIColor clearColor]];
  [help_ setText:@"Use HTTPS, or a loopback address forwarded over SSH. Your token is stored in Keychain.\n\nDownloaded messages stay on this device. Queue stores locally; sending requires server opt-in. Opening a chat only updates its local read position. Manage recovery, outbox and media from Outbox & Storage."];
  [[self tableView] setTableFooterView:help_];
  [[self navigationItem] setLeftBarButtonItem:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel:)]];
  [[self navigationItem] setRightBarButtonItem:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save:)]];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table;
{
  (void)table; return 2;
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{
  (void)table; (void)section; return 1;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section;
{
  (void)table; return section == 0 ? @"Server origin" : @"Device token";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path;
{
  UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
  (void)table;
  [cell setSelectionStyle:UITableViewCellSelectionStyleNone];
  [[cell contentView] addSubview:[path section] == 0 ? url_ : token_];
  return cell;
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
