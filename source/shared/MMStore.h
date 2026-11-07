#import <Foundation/Foundation.h>
#import "MMRows.h"

extern NSString * const MMStoreDidChangeNotification;
extern NSString * const MMStoreLivePreferencesDidChangeNotification;
@class MMEventWorker, AILocalNotificationCenter;

/* Main-thread facade. Owns credentials, a local profile, and cancellation.
 * Workers retain the facade until completion; invalidate before UI teardown.
 * Object getters return borrowed/autoreleased values, never transferred ownership.
 * Reacquire rows after change notifications; old snapshot pages are invalidated.
 * The UI never handles C stores, HTTP, JSON, SQLite, or cancellation pointers. */
@interface MMStore : NSObject {
  NSString *root_, *profile_, *path_, *url_, *token_, *status_, *filter_;
  NSString *title_, *html_, *lastSync_, *replicaIdentity_;
  NSNumber *chatID_;
  MMRows *rows_;
  NSTimer *timer_;
  MMEventWorker *eventWorker_;
  AILocalNotificationCenter *notificationCenter_;
  NSString *liveStatus_;
  NSUInteger fallbackTicks_;
  BOOL liveConnected_, eventScheduled_, noticeScheduled_;
  void *local_, *cancel_;
  NSUInteger generation_, displayLimit_, renderRevision_, messageOffset_, draftRevision_;
  BOOL demo_, busy_, invalidated_, pending_, paused_;
}
- (id)init;
- (void)invalidate;
- (MMRows *)chatRows;
- (NSNumber *)selectedChatID;
- (NSString *)selectedTitle;
- (NSString *)status;
- (NSString *)serverURL;
- (NSString *)token;
- (NSString *)draft;
- (NSURL *)profileURL;
- (NSURL *)transcriptURL;
- (NSUInteger)transcriptRevision;
- (BOOL)isBusy;
- (BOOL)isDemo;
- (BOOL)isConfigured;
- (void)start;
- (void)pause;
/* Preferences are device-wide. Disabling live updates stops the independent
 * stream but retains foreground fallback sync. Legacy background residency is
 * best-effort and controlled by the iOS lifecycle, not a suspension guarantee. */
- (BOOL)liveUpdatesEnabled;
- (BOOL)localAlertsEnabled;
- (BOOL)legacyBackgroundEnabled;
- (void)setLiveUpdatesEnabled:(BOOL)enabled;
- (void)setLocalAlertsEnabled:(BOOL)enabled;
- (void)setLegacyBackgroundEnabled:(BOOL)enabled;
- (BOOL)wantsBackgroundUpdates;
- (NSString *)liveStatus;
/* Main-thread activation/wake recovery; preserves the selected history page. */
- (void)resumeLiveUpdates;
/* Retains the center; initialize at launch. Test recorders may be injected.
 * The app delegate owns routing and must clear its borrowed center delegate. */
- (void)setNotificationCenter:(AILocalNotificationCenter *)center;
- (BOOL)acceptNotificationPayload:(NSDictionary *)payload;
- (void)refresh;
- (void)cancelSync;
- (void)selectChat:(NSDictionary *)chat;
- (void)setFilter:(NSString *)filter;
/* Identity-frozen 100-message pages allow independent background sync.
 * Explicit Refresh returns to latest; automatic refresh preserves the page. */
- (void)showMore;
- (void)showNewer;
- (BOOL)canShowMore;
- (BOOL)canShowNewer;
- (BOOL)saveDraft:(NSString *)text;
/* Persist first, then schedule network work. Never sends from the UI thread.
 * Demo and legacy source-only caches cannot enqueue. */
- (BOOL)queueDraft:(NSString **)error;
- (NSString *)outboxSummary;
- (NSUInteger)draftRevision;
/* Bounded local management pages; never performs networking from list cells. */
- (NSArray *)managementItems:(NSString *)section offset:(NSUInteger)offset;
- (NSString *)managementStatus;
- (BOOL)managementAction:(NSString *)action identifier:(NSString *)identifier error:(NSString **)error;
- (NSURL *)exportAttachment:(NSString *)identifier error:(NSString **)error;
/* Explicitly confirmed by UI. Requires no worker; affects only current origin,
 * not server-accepted operations or other profiles. Partial failures reported. */
- (BOOL)forgetCurrentProfile:(NSString **)error;
/* UI must first warn that an unknown outcome may already have delivered. */
- (BOOL)retryLastSend:(NSString **)error;
/* Settings writes are explicit. Never logs/stores the token in preferences.
 * A different origin has a different cache and Keychain item. */
- (BOOL)configureURL:(NSString *)url token:(NSString *)token error:(NSString **)error;
- (void)openDemo;
@end
