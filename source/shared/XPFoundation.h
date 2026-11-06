#import <Foundation/Foundation.h>
@interface NSFileManager (XPFoundation)
/* Creates private intermediate directories; Tiger-safe fallback. */
- (BOOL)XP_createPrivateDirectory:(NSString *)path;
- (BOOL)XP_removePrivateDirectory:(NSString *)path;
@end
