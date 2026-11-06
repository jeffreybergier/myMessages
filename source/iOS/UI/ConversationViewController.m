#import "ConversationViewController.h"
#import "MMStore.h"
#import "ManagementViewController.h"
@implementation ConversationViewController
- (id)initWithStore:(MMStore *)store;
{
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    store_ = store;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:)
      name:MMStoreDidChangeNotification object:store_];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboard:)
      name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboard:)
      name:UIKeyboardWillHideNotification object:nil];
  }
  return self;
}
- (void)viewDidLoad;
{
  [super viewDidLoad];
  if ([self respondsToSelector:@selector(setEdgesForExtendedLayout:)]) [self setEdgesForExtendedLayout:UIRectEdgeNone];
  [[self view] setBackgroundColor:[UIColor colorWithWhite:0.95 alpha:1]];
  web_ = [[UIWebView alloc] initWithFrame:[[self view] bounds]];
  [web_ setDelegate:self]; [web_ setDataDetectorTypes:UIDataDetectorTypeNone];
  [web_ setScalesPageToFit:NO]; [[self view] addSubview:web_];
  draft_ = [[UITextView alloc] initWithFrame:CGRectZero];
  [draft_ setFont:[UIFont systemFontOfSize:14]]; [draft_ setDelegate:self];
  [draft_ setText:[store_ draft]]; [[self view] addSubview:draft_];
  draftLabel_ = [[UILabel alloc] initWithFrame:CGRectZero];
  [draftLabel_ setFont:[UIFont systemFontOfSize:10]]; [draftLabel_ setTextColor:[UIColor grayColor]];
  [draftLabel_ setText:@"DRAFT — Queue stores locally until server sending is enabled"];
  [draftLabel_ setBackgroundColor:[UIColor clearColor]]; [[self view] addSubview:draftLabel_];
  status_ = [[UILabel alloc] initWithFrame:CGRectZero];
  [status_ setFont:[UIFont systemFontOfSize:10]]; [status_ setTextColor:[UIColor grayColor]];
  [status_ setBackgroundColor:[UIColor clearColor]]; [status_ setNumberOfLines:2];
  [[self view] addSubview:status_];
  [[self navigationItem] setRightBarButtonItem:[[UIBarButtonItem alloc] initWithTitle:@"Queue" style:UIBarButtonItemStylePlain target:self action:@selector(queue:)]];
  historyButtons_ = [NSArray arrayWithObjects:
    [[UIBarButtonItem alloc] initWithTitle:@"Older" style:UIBarButtonItemStylePlain target:self action:@selector(more:)],
    [[UIBarButtonItem alloc] initWithTitle:@"Newer" style:UIBarButtonItemStylePlain target:self action:@selector(newer:)],
    [[UIBarButtonItem alloc] initWithTitle:@"Retry" style:UIBarButtonItemStylePlain target:self action:@selector(retry:)],
    [[UIBarButtonItem alloc] initWithTitle:@"Storage" style:UIBarButtonItemStylePlain target:self action:@selector(manage:)], nil];
  [self setToolbarItems:historyButtons_];
  [self changed:nil];
}
- (void)viewWillAppear:(BOOL)animated;
{
  [super viewWillAppear:animated]; [[self navigationController] setToolbarHidden:NO animated:animated];
}
- (void)viewWillDisappear:(BOOL)animated;
{
  [super viewWillDisappear:animated]; [[self view] endEditing:YES];
}
- (void)viewDidLayoutSubviews;
{
  CGRect bounds = [[self view] bounds];
  CGFloat height = keyboardTop_ > 0 ? MIN(keyboardTop_, CGRectGetHeight(bounds)) : CGRectGetHeight(bounds);
  CGFloat width = CGRectGetWidth(bounds);
  [super viewDidLayoutSubviews];
  [web_ setFrame:CGRectMake(0, 0, width, MAX(0, height - 102))];
  [draftLabel_ setFrame:CGRectMake(10, height - 100, width - 20, 16)];
  [draft_ setFrame:CGRectMake(8, height - 81, width - 16, 46)];
  [status_ setFrame:CGRectMake(10, height - 32, width - 20, 28)];
}
- (void)keyboard:(NSNotification *)note;
{
  if (![self isViewLoaded] || ![[self view] window]) return;
  if ([[note name] isEqualToString:UIKeyboardWillHideNotification]) keyboardTop_ = 0;
  else {
    CGRect rect = [[[note userInfo] objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    keyboardTop_ = CGRectGetMinY([[self view] convertRect:rect fromView:nil]);
  }
  [self viewDidLayoutSubviews];
}
- (void)changed:(NSNotification *)note;
{
  (void)note;
  if (![self isViewLoaded]) return;
  [self setTitle:[store_ selectedTitle]];
  [status_ setText:[NSString stringWithFormat:@"%@ • %@", [store_ status], [store_ outboxSummary]]];
  [[[self navigationItem] rightBarButtonItem] setEnabled:![store_ isDemo] && [[store_ selectedChatID] longLongValue] > 0];
  [[historyButtons_ objectAtIndex:2] setEnabled:![store_ isDemo] && ![store_ isBusy]];
  [[historyButtons_ objectAtIndex:0] setEnabled:[store_ canShowMore]];
  [[historyButtons_ objectAtIndex:1] setEnabled:[store_ canShowNewer]];
  [draft_ setEditable:[[store_ selectedChatID] longLongValue] > 0];
  if (![shownChat_ isEqual:[store_ selectedChatID]] || draftRevision_ != [store_ draftRevision]) {
    shownChat_ = [store_ selectedChatID]; draftRevision_ = [store_ draftRevision];
    [draft_ setText:[store_ draft]];
  }
  if (revision_ != [store_ transcriptRevision]) {
    revision_ = [store_ transcriptRevision];
    [web_ loadRequest:[NSURLRequest requestWithURL:[store_ transcriptURL]]];
  }
}
- (BOOL)webView:(UIWebView *)web shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(UIWebViewNavigationType)type;
{
  (void)web; (void)type;
  return [[request URL] isFileURL];
}
- (void)textViewDidChange:(UITextView *)view;
{
  if (![store_ saveDraft:[view text]]) [status_ setText:@"Could not save the draft. Check disk space or shorten it."];
}
- (void)queue:(id)sender;
{
  (void)sender;
  confirmation_ = [[UIAlertView alloc] initWithTitle:@"Queue iMessage?"
    message:@"It will be sent when server sending is enabled. Queued messages survive restarts."
    delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Queue", nil];
  [confirmation_ show];
}
- (void)retry:(id)sender;
{
  UIAlertView *alert = [[UIAlertView alloc] initWithTitle:@"Retry latest failed/unknown send?"
    message:@"It may already have delivered. Retrying can send a duplicate. Sync first to get its latest status."
    delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Retry", nil];
  (void)sender; confirmation_ = alert; [alert setTag:1]; [alert show];
}
- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index;
{
  if (index == 1) {
    NSString *error = nil;
    BOOL ok = [alert tag] == 1 ? [store_ retryLastSend:&error] : [store_ queueDraft:&error];
    if (ok) [draft_ setText:[store_ draft]];
    else [status_ setText:error];
  }
}
- (void)manage:(id)sender;
{
  (void)sender; [[self view] endEditing:YES];
  [[self navigationController] pushViewController:[[ManagementViewController alloc] initWithStore:store_ section:nil] animated:YES];
}
- (void)more:(id)sender;
{
  (void)sender; [[self view] endEditing:YES]; [store_ showMore];
}
- (void)newer:(id)sender;
{
  (void)sender; [[self view] endEditing:YES]; [store_ showNewer];
}
- (void)dealloc;
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [confirmation_ setDelegate:nil];
  [confirmation_ dismissWithClickedButtonIndex:0 animated:NO];
  [web_ stopLoading]; [web_ setDelegate:nil]; [draft_ setDelegate:nil];
}
@end
