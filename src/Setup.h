#import <Cocoa/Cocoa.h>

/* Asks for a Mac OS X installer and imports the Dashboard's files from it */
@interface DBSetup : NSObject
@property (readonly) NSWindow *window;
@property (copy) void (^finished)(void);
- (void)open;
- (void)importFrom:(NSString *)path;
@end
