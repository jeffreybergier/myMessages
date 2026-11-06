#import <Foundation/Foundation.h>
#import <AIPagedRows.h>

/* Immutable count-first view. Owned snapshots are replaced after commits.
 * Invalidate pages before dropping a UI reference. Never performs networking. */
@interface MMRows : AIPagedRows {
  void *snapshot_;
  NSUInteger count_;
}
- (id)initWithPath:(NSString *)path filter:(NSString *)filter;
- (NSUInteger)indexForChatID:(NSNumber *)identifier;
@end
