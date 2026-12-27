#import <Cocoa/Cocoa.h>

/* Apple's widgets and artwork are not part of this app. They are copied from the user's own Mac OS X installer. */
@interface DBImporter : NSObject
@property (copy) void (^progress)(NSString *step);
+ (NSString *)folder;
+ (NSString *)dock;
+ (BOOL)ready;
- (BOOL)importFrom:(NSString *)source to:(NSString *)folder error:(NSString **)error;
- (void)cancel;
@end
