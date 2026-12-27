#import "Dashboard.h"
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/resource.h>
#import <sys/sysctl.h>
#import <mach/mach.h>
#import <libproc.h>

static double memory(void)
{
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return info.phys_footprint / 1048576.0;
}
static double since_start(void)
{
    struct kinfo_proc me;
    size_t size = sizeof me;
    sysctl((int[]){CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()}, 4, &me, &size, NULL, 0);
    struct timeval now, start = me.kp_proc.p_starttime;
    gettimeofday(&now, NULL);
    return (now.tv_sec - start.tv_sec) * 1000 + (now.tv_usec - start.tv_usec) / 1000.0;
}

/* --render FOLDER SECONDS [WIDGET…]: loads widgets in windows that are never shown and saves their pictures and messages */
int DBRender(NSArray<NSString *> *arguments)
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSString *folder = arguments[0];
    double seconds = [arguments[1] doubleValue];
    NSArray *only = [arguments subarrayWithRange:NSMakeRange(2, arguments.count - 2)];
    NSMutableArray<DBWidget *> *widgets = [NSMutableArray array];
    NSMutableArray *windows = [NSMutableArray array];
    for (DBBundle *b in DBBundle.all) {
        NSString *file = b.path.lastPathComponent.stringByDeletingPathExtension;
        if (only.count && ![only containsObject:file]) continue;
        DBWidget *w = [[DBWidget alloc] initWithBundle:b instance:@"00000001"];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:w.web.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        [window.contentView addSubview:w.web];
        [widgets addObject:w];
        [windows addObject:window];
        [w load];
        [w setShown:YES];
    }
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
    NSString *script = NSProcessInfo.processInfo.environment[@"DB_EVAL"];
    if (script) {
        for (DBWidget *w in widgets) printf("%s\n", [[w.web.windowScriptObject evaluateWebScript:script] description].UTF8String);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:[NSProcessInfo.processInfo.environment[@"DB_AFTER"] doubleValue]]];
    }
    for (DBWidget *w in widgets) {
        NSString *file = w.bundle.path.lastPathComponent.stringByDeletingPathExtension;
        [[w.picture representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/%@.png", file] atomically:NO];
        printf("%s: loaded %d size %.0fx%.0f\n", file.UTF8String, w.loaded, NSWidth(w.web.bounds), NSHeight(w.web.bounds));
        if (!w.loaded) printf("    waits for %s\n", w.pending.description.UTF8String);
        for (NSString *line in [w.log subarrayWithRange:NSMakeRange(0, MIN(8, w.log.count))]) printf("    %s\n", [line substringToIndex:MIN(260, line.length)].UTF8String);
    }
    return 0;
}

/* --board FOLDER WIDTH HEIGHT STEP…: works the whole Dashboard in a window that is never shown. Steps:
   wait,SECONDS  shot,NAME  click,X,Y  drag,X,Y,X2,Y2  type,TEXT  bar,0|1  page,N  add,NAME  close,NAME  eval,NAME,SCRIPT  list */
int DBRenderBoard(NSArray<NSString *> *arguments)
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSString *folder = arguments[0];
    CGFloat height = [arguments[2] doubleValue];
    BOOL live = [arguments containsObject:@"live"];
    DBStill = !live;
    DBWindow *window = [[DBWindow alloc] initWithRect:NSMakeRect(0, 0, [arguments[1] doubleValue], height)];
    DBBoard *board = window.board;
    board.leave = ^(BOOL back) { printf("leave\n"); };
    void (^wait)(double) = ^(double s) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; };
    void (^mouse)(NSEventType, double, double) = ^(NSEventType type, double x, double y) {
        NSEvent *e = [NSEvent mouseEventWithType:type location:NSMakePoint(x, height - y) modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        if (type == NSEventTypeLeftMouseDown) {
            NSView *hit = [window.contentView hitTest:e.locationInWindow];
            if ([hit isKindOfClass:NSClassFromString(@"DBButton")] || [hit isKindOfClass:NSClassFromString(@"DBBar")])
                [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:e.locationInWindow modifierFlags:0 timestamp:e.timestamp windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:0] atStart:NO];
        }
        [window sendEvent:e];
        wait(0.05);
    };
    DBItem *(^named)(NSString *) = ^DBItem *(NSString *name) {
        for (DBItem *item in board.items.reverseObjectEnumerator) if ([item.widget.bundle.name isEqual:name]) return item;
        return nil;
    };
    DBBundle *(^bundle)(NSString *) = ^DBBundle *(NSString *name) {
        for (DBBundle *b in DBBundle.all) if ([b.name isEqual:name]) return b;
        return nil;
    };
    CGImageRef (*capture)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    if (live) {
        /* On the window server, but outside of every screen */
        [window setFrameOrigin:NSMakePoint(-30000, -30000)];
        [window orderFrontRegardless];
        printf("window at %s\n", NSStringFromRect(window.frame).UTF8String);
    }
    BOOL costs = getenv("DB_COSTS") != NULL;
    double began = since_start();
    [board restore];
    [board setShown:YES];
    if (costs) {
        double restored = since_start();
        [window displayIfNeeded];
        [CATransaction flush];
        double drawn = since_start();
        for (BOOL all = NO; !all && since_start() < 9000;) { wait(0.002); all = YES; for (DBItem *item in board.items) all = all && item.widget.loaded; }
        printf("start: window %.0f ms, widgets made %.0f, drawn %.0f, all loaded %.0f; %.0f MB\n", began, restored, drawn, since_start(), memory());
    }
    __block double before = 0;
    __block NSString *last = nil;
    void (^cost)(void) = ^{
        double worked = CACurrentMediaTime();
        [window displayIfNeeded];
        [CATransaction flush];
        if (last && ![last hasPrefix:@"wait"]) printf("%s: %.1f ms, then %.1f ms to draw; %.0f MB\n", [last substringToIndex:MIN(60, last.length)].UTF8String, (worked - before) * 1000, (CACurrentMediaTime() - worked) * 1000, memory());
    };
    for (NSString *step in [arguments subarrayWithRange:NSMakeRange(3, arguments.count - 3)]) {
        NSArray<NSString *> *a = [step componentsSeparatedByString:@","];
        NSString *rest = a.count > 1 ? [step substringFromIndex:a[0].length + 1] : @"";
        double (^n)(int) = ^(int i) { return i < (int)a.count ? a[i].doubleValue : 0; };
        if (costs) { if (last) cost(); last = step; before = CACurrentMediaTime(); }
        if ([a[0] isEqual:@"wait"]) wait(n(1));
        else if ([a[0] isEqual:@"bar"]) board.barOpen = n(1) != 0;
        else if ([a[0] isEqual:@"click"]) { mouse(NSEventTypeMouseMoved, n(1), n(2)); mouse(NSEventTypeLeftMouseDown, n(1), n(2)); mouse(NSEventTypeLeftMouseUp, n(1), n(2)); }
        else if ([a[0] isEqual:@"drag"]) {
            mouse(NSEventTypeLeftMouseDown, n(1), n(2));
            for (int i = 1; i <= 5; i++) mouse(NSEventTypeLeftMouseDragged, n(1) + (n(3) - n(1)) * i / 5, n(2) + (n(4) - n(2)) * i / 5);
            mouse(NSEventTypeLeftMouseUp, n(3), n(4));
        } else if ([a[0] isEqual:@"type"]) {
            for (NSUInteger i = 0; i < rest.length; i++) {
                NSString *c = [rest substringWithRange:NSMakeRange(i, 1)];
                if ([c isEqual:@"^"]) c = @"\r";
                for (NSNumber *type in @[@(NSEventTypeKeyDown), @(NSEventTypeKeyUp)])
                    [window sendEvent:[NSEvent keyEventWithType:type.integerValue location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:[c isEqual:@"\r"] ? 36 : 0]];
                wait(0.03);
            }
        } else if ([a[0] isEqual:@"add"]) {
            if (bundle(a[1])) [board add:bundle(a[1]) center:a.count > 3 ? NSMakePoint(n(2), n(3)) : NSMakePoint(NAN, NAN) instance:nil];
        } else if ([a[0] isEqual:@"close"]) [(id<DBWidgetHost>)board closeWidget:named(a[1]).widget];
        else if ([a[0] isEqual:@"barfilm"] && live) {
            /* barfilm,FOLDER,SECONDS,0|1[,LATER]: films the widget bar closing or opening, all of it or only from LATER on */
            NSString *to = [folder stringByAppendingFormat:@"/%@", a[1]];
            [NSFileManager.defaultManager createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
            NSMutableArray *frames = [NSMutableArray array];
            NSMutableString *times = [NSMutableString string];
            CFTimeInterval start = CACurrentMediaTime();
            for (int i = 0; !i || CACurrentMediaTime() - start < n(2); i++) {
                [times appendFormat:@"%d %.4f\n", i, i ? CACurrentMediaTime() - start : 0];
                [frames addObject:CFBridgingRelease(capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)window.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution))];
                if (!i) { board.barOpen = n(3) != 0; start = CACurrentMediaTime(); if (a.count > 4) wait(n(4)); }
                wait(0.004);
            }
            [times writeToFile:[to stringByAppendingPathComponent:@"times.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
            for (NSUInteger i = 0; i < frames.count; i++) @autoreleasepool { [[[[NSBitmapImageRep alloc] initWithCGImage:(__bridge CGImageRef)frames[i]] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[to stringByAppendingFormat:@"/%03lu.png", i] atomically:NO]; }
        }
        else if ([a[0] isEqual:@"burst"] && live) {
            /* burst,FOLDER,SECONDS,GAP,NAME…: adds widgets one after another and films the whole board */
            NSString *to = [folder stringByAppendingFormat:@"/%@", a[1]];
            [NSFileManager.defaultManager removeItemAtPath:to error:nil];
            [NSFileManager.defaultManager createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
            NSMutableArray *frames = [NSMutableArray array];
            NSMutableString *times = [NSMutableString string];
            __block double last = 0, longest = 0;
            __block NSUInteger beats = 0;
            CFTimeInterval start = CACurrentMediaTime();
            NSTimer *beat = [NSTimer scheduledTimerWithTimeInterval:1 / 120.0 repeats:YES block:^(NSTimer *t) { double now = CACurrentMediaTime(); if (last) longest = MAX(longest, now - last); last = now; beats++; }];
            for (NSUInteger next = 4; CACurrentMediaTime() - start < n(2);) {
                double now = CACurrentMediaTime() - start;
                if (next < a.count && now >= (next - 4) * n(3)) {
                    [board add:bundle(a[next++]) center:NSMakePoint(NAN, NAN) instance:nil];
                    [times appendFormat:@"add %.4f took %.4f\n", now, CACurrentMediaTime() - start - now];
                }
                wait(NSProcessInfo.processInfo.environment[@"DB_FAST"] ? 0.002 : 0.025);
                now = CACurrentMediaTime() - start;
                CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)window.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
                [times appendFormat:@"%lu %.4f\n", frames.count, now];
                [frames addObject:CFBridgingRelease(image)];
            }
            [beat invalidate];
            printf("%lu frames, %lu beats, longest gap %.0f ms\n", frames.count, beats, longest * 1000);
            [times writeToFile:[to stringByAppendingPathComponent:@"times.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
            for (NSUInteger i = 0; i < frames.count; i++) @autoreleasepool { [[[[NSBitmapImageRep alloc] initWithCGImage:(__bridge CGImageRef)frames[i]] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[to stringByAppendingFormat:@"/%03lu.png", i] atomically:NO]; }
        }
        else if ([a[0] isEqual:@"pace"] && live) {
            /* pace,close|add,NAME: how evenly an effect runs, and how long each of its pictures takes */
            DBPace = [NSMutableArray array];
            [a[1] isEqual:@"close"] ? [(id<DBWidgetHost>)board closeWidget:named(a[2]).widget] : (void)[board add:bundle(a[2]) center:NSMakePoint(NAN, NAN) instance:nil];
            wait(1.3);
            double most = 0, sum = 0, gap = 0;
            for (NSUInteger i = 0; i < DBPace.count; i++) {
                sum += [DBPace[i][1] doubleValue];
                most = MAX(most, [DBPace[i][1] doubleValue]);
                if (i) gap = MAX(gap, [DBPace[i][0] doubleValue] - [DBPace[i - 1][0] doubleValue]);
            }
            double time = [DBPace.lastObject[0] doubleValue] - [DBPace.firstObject[0] doubleValue];
            printf("%s %s: %lu pictures in %.2f s = %.0f a second, longest gap %.1f ms, work %.2f ms each, %.2f at most\n", a[1].UTF8String, a[2].UTF8String, DBPace.count, time, (DBPace.count - 1) / time, gap * 1000, sum / DBPace.count * 1000, most * 1000);
            DBPace = nil;
        }
        else if ([a[0] isEqual:@"paint"] && live) {
            /* paint,NAME,SECONDS,SCRIPT: runs a script in a widget and counts how often the widget is drawn */
            static NSMutableArray *painted;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                Method m = class_getInstanceMethod(NSClassFromString(@"WebHTMLView"), @selector(drawRect:));
                void (*old)(id, SEL, NSRect) = (void *)method_getImplementation(m);
                method_setImplementation(m, imp_implementationWithBlock(^(id view, NSRect r) { [painted addObject:@(CACurrentMediaTime())]; old(view, @selector(drawRect:), r); }));
            });
            wait(0.5);
            painted = [NSMutableArray array];
            DBPace = [NSMutableArray array];
            [named(a[1]).widget.web.windowScriptObject evaluateWebScript:[[a subarrayWithRange:NSMakeRange(3, a.count - 3)] componentsJoinedByString:@","]];
            wait(n(2));
            if (painted.count < 2) { printf("%s: drawn %lu times\n", a[1].UTF8String, painted.count); continue; }
            double from = [DBPace.firstObject[0] ?: painted.firstObject doubleValue], to = [DBPace.lastObject[0] ?: painted.lastObject doubleValue], work = 0, gap = 0, before = 0;
            int count = 0;
            for (NSNumber *t in painted) if (t.doubleValue >= from && t.doubleValue <= to + 0.02 && t.doubleValue - before > 0.001) { if (before) gap = MAX(gap, t.doubleValue - before); before = t.doubleValue; count++; }
            for (NSArray *p in DBPace) work = MAX(work, [p[1] doubleValue]);
            printf("%s: %lu steps in %.0f ms = %.0f a second, drawn %d times = %.0f a second, longest gap %.1f ms, longest step %.1f ms\n", a[1].UTF8String, DBPace.count, (to - from) * 1000, MAX(0, (int)DBPace.count - 1) / (to - from), count, (count - 1) / (to - from), gap * 1000, work * 1000);
            if (getenv("DB_TIMES")) { for (NSNumber *t in painted) printf(" %.0f", (t.doubleValue - from) * 1000); printf("\n"); }
            DBPace = nil;
        }
        else if ([a[0] isEqual:@"film"] && live) {
            /* film,FOLDER,X,Y,WIDTH,HEIGHT,SECONDS,NAME: closes a widget and films a part of the window */
            NSString *to = [folder stringByAppendingFormat:@"/%@", a[1]];
            [NSFileManager.defaultManager createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
            NSMutableArray *frames = [NSMutableArray array];
            NSMutableString *times = [NSMutableString string];
            CGRect part = CGRectMake(n(2), n(3), n(4), n(5));
            void (^grab)(double) = ^(double t) {
                CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)window.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
                [times appendFormat:@"%lu %.4f\n", frames.count, t];
                [frames addObject:CFBridgingRelease(CGImageCreateWithImageInRect(image, part))];
                CGImageRelease(image);
            };
            grab(0);
            CFTimeInterval start = CACurrentMediaTime();
            [(id<DBWidgetHost>)board closeWidget:named(a[7]).widget];
            while (CACurrentMediaTime() - start < n(6)) { wait(0.012); grab(CACurrentMediaTime() - start); }
            [times writeToFile:[to stringByAppendingPathComponent:@"times.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
            for (NSUInteger i = 0; i < frames.count; i++) [[[[NSBitmapImageRep alloc] initWithCGImage:(__bridge CGImageRef)frames[i]] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[to stringByAppendingFormat:@"/%03lu.png", i] atomically:NO];
        }
        else if ([a[0] isEqual:@"eval"]) printf("%s\n", [[named(a[1]).widget.web.windowScriptObject evaluateWebScript:[rest substringFromIndex:a[1].length + 1]] description].UTF8String);
        else if ([a[0] isEqual:@"list"]) {
            for (DBItem *item in board.items) printf("%s: %s %s\n", item.widget.bundle.name.UTF8String, NSStringFromPoint(item.place).UTF8String, [item.widget.log componentsJoinedByString:@"\n    "].UTF8String);
            printf("saved: %s\n", [[(id)[[DBStore.defaults arrayForKey:@"layout"] valueForKeyPath:@"y"] description] UTF8String]);
        } else if ([a[0] isEqual:@"slide"]) [window fade:n(1) != 0 then:^{ printf("slid\n"); }];
        else if ([a[0] isEqual:@"space"]) board.asSpace = n(1) != 0;
        else if ([a[0] isEqual:@"shot"] && live) {
            CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)window.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
            if (!image) { printf("no picture\n"); continue; }
            [[[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/%@.png", rest] atomically:NO];
            CGImageRelease(image);
        } else if ([a[0] isEqual:@"shot"]) {
            NSBitmapImageRep *rep = [board bitmapImageRepForCachingDisplayInRect:board.bounds];
            [board cacheDisplayInRect:board.bounds toBitmapImageRep:rep];
            rep = [rep bitmapImageRepByConvertingToColorSpace:NSColorSpace.sRGBColorSpace renderingIntent:NSColorRenderingIntentDefault];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/%@.png", rest] atomically:NO];
        }
    }
    if (costs) cost();
    return 0;
}

/* --app N: opens and closes the Dashboard N times outside of every screen */
int DBRunApp(int times)
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    [DBStore.defaults setBool:YES forKey:@"space"];
    DBController *controller = [DBController new];
    for (int i = 0; i < times * 2; i++) {
        [controller toggle:nil];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:i ? 0.8 : 3]];
        int seen = 0;
        for (NSWindow *w in NSApp.windows) seen += w.visible;
        printf("%s: shown %d busy %d visible windows %d\n", i & 1 ? "closed" : "opened", controller.shown, controller.busy, seen);
        if (i % 4 == 3) [DBStore.defaults setBool:NO forKey:@"space"];
    }
    uint64_t (^wakes)(void) = ^{
        struct rusage_info_v4 usage[1];
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)usage);
        return (uint64_t)(usage->ri_pkg_idle_wkups + usage->ri_interrupt_wkups);
    };
    for (int i = 0; i < 2; i++) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        uint64_t woken = wakes();
        struct rusage a, b;
        getrusage(RUSAGE_SELF, &a);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:8]];
        getrusage(RUSAGE_SELF, &b);
        double used = b.ru_utime.tv_sec - a.ru_utime.tv_sec + b.ru_stime.tv_sec - a.ru_stime.tv_sec + (b.ru_utime.tv_usec - a.ru_utime.tv_usec + b.ru_stime.tv_usec - a.ru_stime.tv_usec) / 1e6;
        printf("%s: %.2f%% of one core, %.0f MB, %llu wake-ups in 8 s\n", controller.shown ? "open" : "closed", used / 8 * 100, memory(), wakes() - woken);
        [controller toggle:nil];
    }
    return 0;
}

/* Opens the menu in the menu bar and picks its first item with the keyboard */
static void pick_first(DBController *controller)
{
    NSStatusItem *item = [controller valueForKey:@"status"];
    __block BOOL picked = NO;
    id watch = [NSNotificationCenter.defaultCenter addObserverForName:NSMenuWillSendActionNotification object:item.menu queue:nil usingBlock:^(NSNotification *n) { picked = YES; }];
    __block int step = 0;
    NSTimer *keys = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
        if (step == 2) { [t invalidate]; [item.menu cancelTracking]; return; }
        NSString *c = step ? @"\r" : [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
        [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:0 context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:step ? 36 : 125] atStart:NO];
        step++;
    }];
    [NSRunLoop.currentRunLoop addTimer:keys forMode:NSRunLoopCommonModes];
    [item.button performClick:nil];
    [keys invalidate];
    [NSNotificationCenter.defaultCenter removeObserver:watch];
    printf("        menu: %s\n", picked ? "picked with the keyboard" : "sent the action itself");
    if (!picked) [item.menu performActionForItemAtIndex:0];
}

/* --space FOLDER: opens and closes the Dashboard three times in its real Space, at launch, directly and from the menu.
   THIS TAKES OVER THE SCREEN for about 14 seconds */
int DBRunSpace(NSString *folder)
{
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [DBStore.defaults setBool:YES forKey:@"space"];
    CGImageRef (*capture)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    uint64_t (*active)(int) = dlsym(RTLD_DEFAULT, "CGSGetActiveSpace");
    CFArrayRef (*spaces)(int) = dlsym(RTLD_DEFAULT, "CGSCopyManagedDisplaySpaces");
    CFTimeInterval start = CACurrentMediaTime();
    DBController *controller = [DBController new];
    NSApp.delegate = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ printf("stopped by the watchdog\n"); fflush(stdout); _exit(1); });
    void (^tell)(NSString *) = ^(NSString *what) {
        NSMutableArray *order = [NSMutableArray array];
        for (NSDictionary *display in (NSArray *)CFBridgingRelease(spaces(connection()))) for (NSDictionary *space in display[@"Spaces"]) [order addObject:[NSString stringWithFormat:@"%@%@", space[@"ManagedSpaceID"], [space[@"type"] intValue] == 4 ? @"(full screen)" : @""]];
        printf("%5.2f s %s: shown %d busy %d, active Space %llu of [%s], app active %d, menu bar visible %d\n", CACurrentMediaTime() - start, what.UTF8String, controller.shown, controller.busy, active(connection()), [order componentsJoinedByString:@", "].UTF8String, NSApp.active, NSMenu.menuBarVisible);
        for (NSWindow *w in NSApp.windows) if (w.visible) printf("        %s %s on this Space %d key %d full screen %d\n", w.className.UTF8String, NSStringFromRect(w.frame).UTF8String, w.onActiveSpace, w.keyWindow, (w.styleMask & NSWindowStyleMaskFullScreen) != 0);
        fflush(stdout);
    };
    void (^wait)(double) = ^(double s) {
        CFTimeInterval end = CACurrentMediaTime() + s;
        while (CACurrentMediaTime() < end) {
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.02] inMode:NSDefaultRunLoopMode dequeue:YES];
            if (e) [NSApp sendEvent:e];
        }
    };
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidEnterFullScreenNotification object:nil queue:nil usingBlock:^(NSNotification *n) { printf("%5.2f s entered full screen\n", CACurrentMediaTime() - start); }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) { printf("%5.2f s Space changed\n", CACurrentMediaTime() - start); }];
    [NSApp finishLaunching];
    tell(@"before");
    if (!controller.shown) [controller toggle:nil];
    for (int i = 0; i < 6; i++) {
        if (i == 0) for (int k = 0; k < 14; k++) {
            wait(0.05);
            for (NSWindow *w in NSApp.windows) {
                if (![w isKindOfClass:DBWindow.class]) continue;
                CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)w.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
                NSBitmapImageRep *rep = image ? [[NSBitmapImageRep alloc] initWithCGImage:image] : nil;
                double light = 0;
                for (int y = 0; y < 20; y++) for (int x = 0; x < 20; x++) light += [rep colorAtX:x * rep.pixelsWide / 20 y:y * rep.pixelsHigh / 20].brightnessComponent / 400;
                printf("%5.2f s first opening: window at x %.0f, picture %ldx%ld, brightness %.2f\n", CACurrentMediaTime() - start, NSMinX(w.frame), rep.pixelsWide, rep.pixelsHigh, light);
            }
        }
        wait(i ? 2 : 1.5);
        tell(i & 1 ? @"closed" : @"open");
        for (NSWindow *w in NSApp.windows) {
            if (![w isKindOfClass:DBWindow.class] || i & 1) continue;
            CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)w.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
            if (image) [[[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/space%d.png", i] atomically:NO];
        }
        for (NSWindow *w in NSApp.windows) if (!i && [w.className containsString:@"Toolbar"]) {
            CGImageRef image = capture(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)w.windowNumber, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
            printf("        title strip: alpha %.2f level %ld takes clicks %d picture %zux%zu\n", w.alphaValue, w.level, !w.ignoresMouseEvents, CGImageGetWidth(image), CGImageGetHeight(image));
            if (image) [[[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingString:@"/strip.png"] atomically:NO];
        }
        if (!(i & 1)) {
            /* once with the arrow, once with Escape */
            for (NSWindow *w in NSApp.windows) {
                if (![w isKindOfClass:DBWindow.class]) continue;
                NSPoint p = NSMakePoint(NSWidth(w.frame) - 28, 28);
                NSEvent *(^click)(NSEventType) = ^(NSEventType type) { return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]; };
                if (i == 0) { [NSApp postEvent:click(NSEventTypeLeftMouseUp) atStart:NO]; [w sendEvent:click(NSEventTypeLeftMouseDown)]; }
                else [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53] atStart:NO];
            }
        } else if (i == 1) [controller toggle:nil];
        else if (i == 3) pick_first(controller);
    }
    return 0;
}

/* --space question: opens the Dashboard in its real Space while macOS asks something, and lets another app take the focus as
   soon as that is answered, twice. THIS TAKES OVER THE SCREEN for about 9 seconds.
   --app question: the same outside of every screen, with widgets over the desktop, a made-up question and no other app */
int DBRunQuestion(BOOL real)
{
    [NSApp setActivationPolicy:real ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyProhibited];
    [DBStore.defaults setBool:real forKey:@"space"];
    int (*connection)(void) = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    uint64_t (*active)(int) = dlsym(RTLD_DEFAULT, "CGSGetActiveSpace");
    CFTimeInterval start = CACurrentMediaTime();
    DBController *controller = [DBController new];
    NSApp.delegate = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 14 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ printf("stopped by the watchdog\n"); fflush(stdout); _exit(1); });
    __block NSString *before = nil;
    __block int answers = 0;
    void (^wait)(double) = ^(double s) {
        CFTimeInterval end = CACurrentMediaTime() + s;
        while (CACurrentMediaTime() < end) {
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01] inMode:NSDefaultRunLoopMode dequeue:YES];
            if (e) [NSApp sendEvent:e];
            DBWindow *window = [controller valueForKey:@"window"];
            NSString *now = [NSString stringWithFormat:@"Space %llu, the Dashboard's %d, shown %d busy %d, active %d, key %d, answers %d", active(connection()), window.onActiveSpace, controller.shown, controller.busy, NSApp.active, window.keyWindow, answers];
            if (![now isEqual:before]) printf("%5.2f s %s\n", CACurrentMediaTime() - start, now.UTF8String);
            before = now;
        }
    };
    [NSApp finishLaunching];
    if (!controller.shown) [controller toggle:nil];
    NSRunningApplication *finder = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"].firstObject;
    for (int i = 0; i < 2; i++) {
        [(id<DBWidgetHost>)[[controller valueForKey:@"window"] board] stepAsideFor:^(void (^comeBack)(void)) {
            printf("%5.2f s asked\n", CACurrentMediaTime() - start);
            dispatch_async(dispatch_get_global_queue(0, 0), ^{
                CFOptionFlags said;
                if (!real) usleep(500000);
                else if (!i) CFUserNotificationDisplayAlert(1.2, kCFUserNotificationNoteAlertLevel, NULL, NULL, NULL, CFSTR("Dashboard test"), CFSTR("This closes by itself."), CFSTR("OK"), NULL, NULL, &said);
                dispatch_async(dispatch_get_main_queue(), ^{ answers++; if (i && real) [finder activateWithOptions:0]; });
                comeBack();
            });
        }];
        wait(i ? 2.2 : 4.2);
    }
    DBWindow *window = [controller valueForKey:@"window"];
    if (!real) return 0;
    printf("%s\n", window.onActiveSpace && NSApp.active && controller.shown ? "stayed" : "LEFT");
    [controller toggle:nil];
    wait(1.5);
    printf("%s\n", window.onActiveSpace || controller.shown ? "STILL THERE" : "went back");
    return 0;
}
