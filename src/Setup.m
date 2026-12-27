#import "Setup.h"
#import "Import.h"

@interface DBSetup () <NSWindowDelegate>
- (void)importFrom:(NSString *)path;
@end

@interface DBDropView : NSView
@property (weak) DBSetup *setup;
@end

@implementation DBDropView
- (NSString *)fileIn:(id<NSDraggingInfo>)drag
{
    return [[drag.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}].firstObject path];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag { return [self fileIn:drag] ? NSDragOperationCopy : NSDragOperationNone; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag
{
    NSString *path = [self fileIn:drag];
    if (path) [_setup importFrom:path];
    return path != nil;
}
@end

@implementation DBSetup {
    NSTextField *title, *text, *step;
    NSProgressIndicator *bar;
    NSButton *choose, *stop, *get;
    DBImporter *importer;
}

static NSString *const ask = @"Dashboard needs the widgets and artwork from Mac OS X Lion.\n\nApple offers Lion as a free download (4.7 GB). Get it, then choose the downloaded file here or drag it to this window.\n\nOnly the Dashboard’s files are copied, and they stay on this Mac.";

- (NSTextField *)label:(NSFont *)font
{
    NSTextField *label = [NSTextField wrappingLabelWithString:@""];
    label.font = font;
    label.selectable = NO;
    return label;
}

- (instancetype)init
{
    if (!(self = [super init])) return nil;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 480, 250) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:YES];
    _window.title = @"Set Up Dashboard";
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    DBDropView *view = [DBDropView new];
    view.setup = self;
    [view registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    _window.contentView = view;

    title = [self label:[NSFont systemFontOfSize:20 weight:NSFontWeightSemibold]];
    title.stringValue = @"Welcome to Dashboard";
    text = [self label:[NSFont systemFontOfSize:13]];
    step = [self label:[NSFont systemFontOfSize:11]];
    step.textColor = NSColor.secondaryLabelColor;
    step.maximumNumberOfLines = 1;
    bar = [NSProgressIndicator new];
    bar.style = NSProgressIndicatorStyleBar;
    bar.indeterminate = YES;
    choose = [NSButton buttonWithTitle:@"Choose Installer…" target:self action:@selector(choose:)];
    choose.keyEquivalent = @"\r";
    stop = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(stop:)];

    get = [NSButton buttonWithTitle:@"Download Lion from Apple" target:self action:@selector(get:)];

    NSStackView *buttons = [NSStackView stackViewWithViews:@[get, stop, choose]];
    NSStackView *stack = [NSStackView stackViewWithViews:@[title, text, bar, step]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    for (NSView *part in @[stack, buttons]) { part.translatesAutoresizingMaskIntoConstraints = NO; [view addSubview:part]; }
    [NSLayoutConstraint activateConstraints:@[
        [view.widthAnchor constraintEqualToConstant:480],
        [stack.topAnchor constraintEqualToAnchor:view.topAnchor constant:24],
        [stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:28],
        [stack.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-28],
        [bar.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [buttons.topAnchor constraintGreaterThanOrEqualToAnchor:stack.bottomAnchor constant:18],
        [buttons.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor],
        [buttons.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-20]]];
    [self say:ask busy:NO];
    return self;
}

- (void)say:(NSString *)message busy:(BOOL)busy
{
    text.stringValue = message;
    bar.hidden = step.hidden = stop.hidden = !busy;
    choose.hidden = get.hidden = busy;
    busy ? [bar startAnimation:nil] : [bar stopAnimation:nil];
}

- (void)open
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)windowWillClose:(NSNotification *)note
{
    [importer cancel];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}
- (void)stop:(id)sender { [importer cancel]; }
- (void)get:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://updates.cdn-apple.com/2021/macos/041-7683-20210614-E610947E-C7CE-46EB-8860-D26D71F0D3EA/InstallMacOSX.dmg"]]; }

- (void)choose:(id)sender
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = panel.canChooseFiles = YES;
    panel.message = @"Choose the downloaded InstallMacOSX.dmg or “Install Mac OS X Lion”.";
    panel.prompt = @"Import";
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self importFrom:panel.URL.path];
    }];
}

- (void)importFrom:(NSString *)path
{
    if (importer) return;
    importer = [DBImporter new];
    [self say:[NSString stringWithFormat:@"Importing from “%@”. This can take a minute.", [NSFileManager.defaultManager displayNameAtPath:path]] busy:YES];
    step.stringValue = @"Looking for the Dashboard…";
    NSTextField *line = step;
    importer.progress = ^(NSString *now) { dispatch_async(dispatch_get_main_queue(), ^{ line.stringValue = now; }); };
    DBImporter *mine = importer;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error;
        BOOL good = [mine importFrom:path to:DBImporter.folder error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->importer = nil;
            if (good) { if (self.finished) self.finished(); return; }
            [self say:error.length ? [NSString stringWithFormat:@"%@\n\n%@", error, ask] : ask busy:NO];
        });
    });
}
@end
