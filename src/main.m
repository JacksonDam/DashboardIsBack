#import "Dashboard.h"
#import "Import.h"
#import "Setup.h"

int DBRender(NSArray<NSString *> *arguments);
int DBRenderBoard(NSArray<NSString *> *arguments);
int DBRunApp(int times);
int DBRunSpace(NSString *folder);
int DBRunQuestion(BOOL real);

int main(int argc, const char **argv)
{
    @autoreleasepool {
        NSArray *arguments = NSProcessInfo.processInfo.arguments;
        DBOld = arguments.count > 1 && getenv("DB_OLD");
        if (arguments.count == 4 && [arguments[1] isEqual:@"--import"]) {
            DBImporter *importer = [DBImporter new];
            importer.progress = ^(NSString *step) { fprintf(stderr, "%s\n", step.UTF8String); };
            NSString *error;
            BOOL good = [importer importFrom:arguments[2] to:arguments[3] error:&error];
            printf("%s\n", good ? "imported" : error.UTF8String);
            return !good;
        }
        [NSApplication sharedApplication];
        if (arguments.count == 3 && [arguments[1] isEqual:@"--setup-picture"]) {
            DBSetup *setup = [DBSetup new];
            NSView *view = setup.window.contentView;
            [view layoutSubtreeIfNeeded];
            setup.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
            NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            [[NSColor colorWithWhite:0.93 alpha:1] set];
            NSRectFill(view.bounds);
            [NSGraphicsContext restoreGraphicsState];
            [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
            return ![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:arguments[2] atomically:YES];
        }
        if (arguments.count > 3 && [arguments[1] isEqual:@"--render"]) {
            DBTesting = YES;
            return DBRender([arguments subarrayWithRange:NSMakeRange(2, arguments.count - 2)]);
        }
        if (arguments.count > 4 && [arguments[1] isEqual:@"--board"]) {
            DBTesting = YES;
            return DBRenderBoard([arguments subarrayWithRange:NSMakeRange(2, arguments.count - 2)]);
        }
        if (arguments.count > 2 && [arguments[1] isEqual:@"--app"]) {
            DBTesting = YES;
            return [arguments[2] isEqual:@"question"] ? DBRunQuestion(NO) : DBRunApp([arguments[2] intValue]);
        }
        if (arguments.count > 2 && [arguments[1] isEqual:@"--space"]) {
            DBTesting = DBTestSpace = YES;
            return [arguments[2] isEqual:@"question"] ? DBRunQuestion(YES) : DBRunSpace(arguments[2]);
        }
        static DBController *controller;
        controller = [DBController new];
        NSApp.delegate = controller;
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp run];
    }
    return 0;
}
