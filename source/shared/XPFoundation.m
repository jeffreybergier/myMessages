#import "XPFoundation.h"
#import <TargetConditionals.h>

@implementation NSFileManager (XPFoundation)
- (BOOL)XP_createPrivateDirectory:(NSString *)path;
{
  NSDictionary *attributes = [NSDictionary dictionaryWithObject:
    [NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
#if TARGET_OS_IPHONE || MAC_OS_X_VERSION_MIN_REQUIRED >= 1050
  return [self createDirectoryAtPath:path withIntermediateDirectories:YES
    attributes:attributes error:NULL];
#else
  SEL modern = @selector(createDirectoryAtPath:withIntermediateDirectories:attributes:error:);
  if ([self respondsToSelector:modern]) {
    BOOL (*create)(id, SEL, NSString *, BOOL, NSDictionary *, NSError **) =
      (BOOL (*)(id, SEL, NSString *, BOOL, NSDictionary *, NSError **))
      [self methodForSelector:modern];
    return create(self, modern, path, YES, attributes, NULL);
  }
  {
    NSEnumerator *parts = [[path pathComponents] objectEnumerator];
    NSString *component, *current = nil;
    while ((component = [parts nextObject])) {
      BOOL directory = NO;
      current = current ? [current stringByAppendingPathComponent:component] : component;
      if ([self fileExistsAtPath:current isDirectory:&directory]) {
        if (!directory) return NO;
      } else if (![self createDirectoryAtPath:current attributes:attributes]) return NO;
    }
  }
  return YES;
#endif
}
@end
