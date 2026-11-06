#import "MainViewController.h"
#import "ConversationViewController.h"
#import "SettingsViewController.h"
#import "ManagementViewController.h"
#import "MMStore.h"
@implementation MainViewController
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithStyle:UITableViewStylePlain];
  if (self) {
    store_ = store;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
  }
  return self;
}
- (void)viewDidLoad;
{
  [super viewDidLoad];
  [self setTitle:@"myMessages"];
  [[self tableView] setRowHeight:66];
  search_ = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
  [search_ setPlaceholder:@"Find a conversation"]; [search_ setDelegate:self];
  [[self tableView] setTableHeaderView:search_];
  status_ = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 320, 82)];
  [status_ setFont:[UIFont systemFontOfSize:12]]; [status_ setTextColor:[UIColor grayColor]];
  [status_ setTextAlignment:((NSTextAlignment)1)]; [status_ setNumberOfLines:0];
  [status_ setBackgroundColor:[UIColor clearColor]];
  [[self tableView] setTableFooterView:status_];
  [[self navigationItem] setLeftBarButtonItem:[[UIBarButtonItem alloc]
    initWithTitle:@"Settings" style:UIBarButtonItemStylePlain target:self action:@selector(settings:)]];
  [[self navigationItem] setRightBarButtonItem:[[UIBarButtonItem alloc]
    initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refresh:)]];
  [self setToolbarItems:[NSArray arrayWithObjects:
    [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL],
    [[UIBarButtonItem alloc] initWithTitle:@"Offline Demo" style:UIBarButtonItemStylePlain target:self action:@selector(demo:)],
    [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:NULL],
    [[UIBarButtonItem alloc] initWithTitle:@"Outbox & Storage" style:UIBarButtonItemStylePlain target:self action:@selector(manage:)], nil]];
  [self changed:nil];
}
- (void)viewWillAppear:(BOOL)animated;
{
  [super viewWillAppear:animated];
  [[self navigationController] setToolbarHidden:NO animated:animated];
  [self changed:nil];
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{
  (void)table; (void)section; return (NSInteger)[[store_ chatRows] count];
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)indexPath;
{
  UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"chat"];
  NSDictionary *chat = [[store_ chatRows] objectAtIndex:(NSUInteger)[indexPath row]];
  if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chat"];
  [[cell textLabel] setText:[NSString stringWithFormat:@"%@%@",
    [[chat objectForKey:@"unread"] intValue] > 0 ? @"● " : @"", [chat objectForKey:@"title"]]];
  [[cell textLabel] setFont:[UIFont boldSystemFontOfSize:16]];
  [[cell detailTextLabel] setText:[chat objectForKey:@"preview"]];
  [[cell detailTextLabel] setFont:[UIFont systemFontOfSize:12]];
  [[cell detailTextLabel] setNumberOfLines:2];
  [cell setAccessoryType:UITableViewCellAccessoryDisclosureIndicator];
  return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)indexPath;
{
  (void)table;
  [search_ resignFirstResponder];
  [store_ selectChat:[[store_ chatRows] objectAtIndex:(NSUInteger)[indexPath row]]];
  [[self navigationController] pushViewController:[[ConversationViewController alloc] initWithStore:store_] animated:YES];
}
- (void)searchBar:(UISearchBar *)bar textDidChange:(NSString *)text;
{
  (void)bar; [store_ setFilter:text];
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)bar;
{
  [bar resignFirstResponder];
}
- (void)changed:(NSNotification *)note;
{
  (void)note;
  if (![self isViewLoaded]) return;
  [self setTitle:[store_ isDemo] ? @"myMessages · Demo" : @"myMessages"];
  [[self tableView] reloadData];
  [status_ setText:[NSString stringWithFormat:@"%@\n\nLocal read positions never change Apple read receipts.", [store_ status]]];
  [[[self navigationItem] rightBarButtonItem] setEnabled:![store_ isBusy]];
}
- (void)refresh:(id)sender;
{
  (void)sender; [store_ refresh];
}
- (void)demo:(id)sender;
{
  (void)sender; [store_ openDemo];
}
- (void)manage:(id)sender;
{
  (void)sender;
  [[self navigationController] pushViewController:[[ManagementViewController alloc] initWithStore:store_ section:nil] animated:YES];
}
- (void)settings:(id)sender;
{
  (void)sender;
  [self presentViewController:[[UINavigationController alloc] initWithRootViewController:
    [[SettingsViewController alloc] initWithStore:store_]] animated:YES completion:nil];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self]; [search_ setDelegate:nil];
}
@end
