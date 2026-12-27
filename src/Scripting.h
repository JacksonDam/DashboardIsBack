#import "Widget.h"

/* Methods that a subclass adds are visible to the page under the first part of their name */
@interface DBScriptObject : NSObject
@property (weak) DBWidget *widget;
+ (NSDictionary<NSString *, NSString *> *)pluginsFor:(DBBundle *)bundle;
- (void)changed;
- (void)stop;
@end

@interface DBNative : DBScriptObject
- (void)openURL:(NSString *)address;
@end
