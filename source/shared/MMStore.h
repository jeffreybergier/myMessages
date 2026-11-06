#import <Foundation/Foundation.h>
#import "MMRows.h"

extern NSString * const MMStoreDidChangeNotification;

/* Main-thread facade. Owns credentials, a local profile, and cancellation.
 * Workers retain the facade until completion; invalidate before UI teardown.
 * Object getters return borrowed/autoreleased values, never transferred ownership.
 * Reacquire rows after change notifications; old snapshot pages are invalidated.
 * The UI never handles C stores, HTTP, JSON, SQLite, or cancellation pointers. */
@interface MMStore : NSObject {
  NSString *root_, *profile_, *path_, *url_, *token_, *status_, *filter_;
  NSString *title_, *html_, *lastSync_;
  NSNumber *chatID_;
  MMRows *rows_;
  NSTimer *timer_;
  void *local_, *cancel_;
  NSUInteger generation_, displayLimit_, renderRevision_, messageOffset_;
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
- (void)refresh;
- (void)cancelSync;
- (void)selectChat:(NSDictionary *)chat;
- (void)setFilter:(NSString *)filter;
/* 100-message pages. Older browsing pauses automatic sync; unavailable while
 * a worker is active. Refresh returns to the latest page. */
- (void)showMore;
- (void)showNewer;
- (BOOL)canShowMore;
- (BOOL)canShowNewer;
- (BOOL)saveDraft:(NSString *)text;
/* Persist first, then schedule network work. Never sends from the UI thread.
 * Demo and legacy source-only caches cannot enqueue. */
- (BOOL)queueDraft:(NSString **)error;
- (NSString *)outboxSummary;
/* UI must first warn that an unknown outcome may already have delivered. */
- (BOOL)retryLastSend:(NSString **)error;
/* Settings writes are explicit. Never logs/stores the token in preferences.
 * A different origin has a different cache and Keychain item. */
- (BOOL)configureURL:(NSString *)url token:(NSString *)token error:(NSString **)error;
- (void)openDemo;
@end
