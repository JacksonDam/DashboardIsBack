#import "Widget.h"

/* No animations, for windows that are never shown */
extern BOOL DBStill;
/* Tests: without what is newer than macOS 10.15 */
extern BOOL DBOld;
/* Tests normally stay off the screen; this one opens the real Space */
extern BOOL DBTestSpace;
/* When tests set it: start and length of the work for every picture of an effect */
extern NSMutableArray *DBPace;

@class DBBoard;

@interface DBItem : NSView
@property (readonly) DBWidget *widget;
@property (nonatomic) BOOL closeVisible;
@property (nonatomic) NSPoint place;
/* How far the open widget bar pushes it up */
@property (nonatomic) CGFloat lifted;
@end

@interface DBBoard : NSView
@property (nonatomic) BOOL barOpen, asSpace;
@property (nonatomic) NSInteger page;
@property (readonly) NSArray<DBItem *> *items;
@property (copy) void (^leave)(BOOL giveFocusBack);
/* Asks the user something with a window of macOS */
@property (copy) void (^ask)(void (^question)(void (^answered)(void)));
- (void)restore;
- (void)save;
- (void)setShown:(BOOL)shown;
- (DBItem *)add:(DBBundle *)bundle center:(NSPoint)center instance:(NSString *)instance;
- (DBItem *)itemAt:(NSPoint)point;
- (void)raise:(DBItem *)item;
/* A widget on its way out of the bar is in front of it */
- (void)setLoose:(BOOL)loose;
- (void)optionAt:(NSPoint)point down:(BOOL)down;
- (void)reloadBar;
- (void)openWidget:(NSString *)identifier;
@end

@interface DBWindow : NSPanel
@property (readonly) DBBoard *board;
/* A full-screen window, which macOS gives a Space of its own */
@property (readonly) BOOL ownSpace;
- (instancetype)initWithRect:(NSRect)rect;
- (instancetype)initWithRect:(NSRect)rect ownSpace:(BOOL)ownSpace;
- (void)fade:(BOOL)in then:(void (^)(void))done;
- (void)drag:(DBItem *)item from:(NSPoint)point;
@end

@interface DBController : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (readonly) BOOL shown, busy;
- (void)toggle:(id)sender;
@end
