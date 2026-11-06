#import "MMRows.h"
#include "mm_core.h"

@implementation MMRows
- (id)initWithPath:(NSString *)path filter:(NSString *)filter;
{
  self = [super init];
  if (self) {
    mm_error error;
    snapshot_ = mm_rows_open([path fileSystemRepresentation],
      [filter length] ? [filter UTF8String] : "", &error);
    if (!snapshot_) { [self release]; return nil; }
    count_ = (NSUInteger)mm_rows_count(snapshot_);
  }
  return self;
}
- (void)dealloc;
{
  [self invalidatePages];
  mm_rows_close(snapshot_);
  [super dealloc];
}
- (NSUInteger)count;
{
  return count_;
}
- (id)copyWithZone:(NSZone *)zone;
{
  (void)zone;
  return [self retain];
}
- (NSArray *)pageAtOffset:(NSUInteger)offset error:(NSError **)outError;
{
  mm_error error;
  size_t count = 0, index;
  mm_chat *chats = mm_rows_page(snapshot_, (size_t)offset, 32, &count, &error);
  NSMutableArray *result;
  if (!chats) {
    if (outError) *outError = [NSError errorWithDomain:@"myMessages" code:error.code
      userInfo:[NSDictionary dictionaryWithObject:
        [NSString stringWithUTF8String:error.message] forKey:NSLocalizedDescriptionKey]];
    return nil;
  }
  result = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
  for (index = 0; index < count; index++) {
    NSString *title = [NSString stringWithUTF8String:chats[index].title];
    NSString *preview = [NSString stringWithUTF8String:chats[index].preview];
    NSString *date = [NSString stringWithUTF8String:chats[index].updated];
    if (!title) title = @"Conversation";
    if (!preview) preview = @"Unsupported text encoding";
    if (!date) date = @"";
    preview = [[preview componentsSeparatedByString:@"\n"] componentsJoinedByString:@" "];
    [result addObject:[NSDictionary dictionaryWithObjectsAndKeys:
      [NSNumber numberWithLongLong:chats[index].id], @"id", title, @"title",
      preview, @"preview", date, @"updated",
      [NSNumber numberWithInt:chats[index].unread], @"unread", nil]];
  }
  mm_chats_free(chats, count);
  return result;
}
- (NSUInteger)indexForChatID:(NSNumber *)identifier;
{
  long long index;
  [pageReadLock_ lock];
  index = mm_rows_index(snapshot_, [identifier longLongValue]);
  [pageReadLock_ unlock];
  return index < 0 ? NSNotFound : (NSUInteger)index;
}
@end
