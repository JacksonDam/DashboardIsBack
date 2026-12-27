#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

extern BOOL DBTesting;

@interface DBBundle : NSObject
@property (readonly) NSBundle *bundle;
@property (readonly) NSString *path, *identifier, *name;
@property (readonly) NSDictionary *info;
@property (readonly) NSSize size;
@property (readonly) NSPoint closeInset;
@property (readonly) NSImage *icon, *defaultImage;
+ (NSArray<DBBundle *> *)all;
+ (DBBundle *)manager;
+ (void)rescan;
/* Ahead of the first time the widget bar opens */
+ (void)readIcons;
+ (DBBundle *)withIdentifier:(NSString *)identifier;
- (instancetype)initWithPath:(NSString *)path;
- (BOOL)allows:(NSString *)key;
@end

@class DBWidget;
@protocol DBWidgetHost
- (void)widget:(DBWidget *)widget moveToScreenRect:(NSRect)rect;
- (void)widgetPrepareTransition:(DBWidget *)widget toBack:(BOOL)back;
- (void)widgetPerformTransition:(DBWidget *)widget;
- (void)widgetWantsFrames:(DBWidget *)widget;
- (void)widgetCloseBoxMoved:(DBWidget *)widget;
- (void)dashboardShouldHide;
- (void)stepAsideFor:(void (^)(void (^comeBack)(void)))question;
- (void)closeWidget:(DBWidget *)widget;
- (void)openWidget:(NSString *)identifier;
- (void)enable:(BOOL)on widget:(NSString *)identifier;
@end

@interface DBWidget : NSObject
@property (readonly) DBBundle *bundle;
@property (readonly) NSString *instance;
@property (readonly) WebView *web;
/* Only in tests */
@property (readonly) NSMutableArray<NSString *> *log;
@property (readonly) NSMutableSet *pending;
@property (weak) id<DBWidgetHost> host;
@property (copy) void (^whenLoaded)(void);
@property NSPoint closeInset, positionOffset;
@property (readonly) BOOL loaded, shown;
- (instancetype)initWithBundle:(DBBundle *)bundle instance:(NSString *)instance;
- (void)load;
- (void)pageLoaded;
- (void)setShown:(BOOL)shown;
- (void)remove;
- (void)call:(NSString *)handler;
- (BOOL)isControlAt:(NSPoint)point;
- (NSBitmapImageRep *)picture;
@end

@interface DBStore : NSObject
+ (NSUserDefaults *)defaults;
+ (NSMutableDictionary *)preferencesFor:(NSString *)widget;
+ (void)setPreferences:(NSDictionary *)preferences for:(NSString *)widget;
@end
