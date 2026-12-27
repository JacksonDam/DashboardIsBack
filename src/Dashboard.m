#import "Dashboard.h"
#import "Import.h"
#import "Setup.h"
#import "Scripting.h"
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurfaceObjC.h>

BOOL DBStill, DBTestSpace, DBOld;
enum { BAR = 118, ICON_STEP = 105, MARGIN = 40, TURN = 135 };
static const double OPENING = 0.5;

static NSImage *art(NSString *name)
{
    static NSMutableDictionary *known;
    if (!known) known = [NSMutableDictionary dictionary];
    if (known[name]) return known[name];
    NSString *path = [DBImporter.dock stringByAppendingPathComponent:name];
    NSImage *image = [[NSImage alloc] initWithContentsOfFile:[path stringByAppendingString:@".png"]];
    NSImageRep *small = image.representations.firstObject, *large = [NSImageRep imageRepWithContentsOfFile:[path stringByAppendingString:@"@2x.png"]];
    image.size = NSMakeSize(small.pixelsWide, small.pixelsHigh);
    if (large) { large.size = image.size; [image addRepresentation:large]; }
    return known[name] = image ?: [NSImage new];
}
static void draw(NSImage *image, NSRect rect) { [image drawInRect:rect fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil]; }

static CGImageRef snapshot(NSView *view, NSRect rect)
{
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:rect];
    [view cacheDisplayInRect:rect toBitmapImageRep:rep];
    return rep.CGImage;
}

/* Calls step for every picture of the display, however many it shows in a second, until step returns NO.
   now: the moment when the picture will be seen */
NSMutableArray *DBPace;
/* The checks for the SDK let older versions of Xcode build this */
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
static CAFrameRateRange full_rate(NSScreen *screen) API_AVAILABLE(macos(12.0));
static CAFrameRateRange full_rate(NSScreen *screen)
{
    float most = (screen ?: NSScreen.screens.firstObject).maximumFramesPerSecond ?: 60;
    return CAFrameRateRangeMake(MIN(60, most), most, most);
}
#endif
static void hurry(CAAnimation *animation, NSScreen *screen)
{
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
    if (DBOld) return;
    if (@available(macOS 12, *)) animation.preferredFrameRateRange = full_rate(screen);
#endif
}
@interface DBFrames : NSObject
@end
@implementation DBFrames {
    BOOL (^step)(CFTimeInterval now);
    CVDisplayLinkRef old;
    dispatch_source_t due;
    _Atomic(uint64_t) shown;
}
+ (void)of:(NSView *)view each:(BOOL (^)(CFTimeInterval now))step
{
    DBFrames *frames = [DBFrames new];
    frames->step = step;
    NSScreen *screen = view.window.screen ?: NSScreen.screens.firstObject;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 140000
    if (!DBOld) if (@available(macOS 14, *)) {
        CADisplayLink *link = [screen displayLinkWithTarget:frames selector:@selector(next:)];
        link.preferredFrameRateRange = full_rate(screen);
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        return;
    }
#endif
    [frames startOn:[screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]];
}
- (BOOL)stepAt:(CFTimeInterval)now
{
    CFTimeInterval start = CACurrentMediaTime();
    BOOL more = step(now);
    [DBPace addObject:@[@(start), @(CACurrentMediaTime() - start)]];
    return more;
}
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 140000
- (void)next:(CADisplayLink *)link API_AVAILABLE(macos(14.0)) { if (![self stepAt:link.targetTimestamp]) [link invalidate]; }
#endif
/* Before macOS 14 the display calls on a thread of its own */
static CVReturn tick(CVDisplayLinkRef link, const CVTimeStamp *now, const CVTimeStamp *output, CVOptionFlags in, CVOptionFlags *out, void *context)
{
    DBFrames *frames = (__bridge DBFrames *)context;
    frames->shown = output->hostTime;
    dispatch_source_merge_data(frames->due, 1);
    return kCVReturnSuccess;
}
- (void)startOn:(CGDirectDisplayID)display
{
    if (CVDisplayLinkCreateWithCGDisplay(display, &old) != kCVReturnSuccess && CVDisplayLinkCreateWithActiveCGDisplays(&old) != kCVReturnSuccess) return;
    due = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(due, ^{
        if (!self->old || [self stepAt:self->shown / CVGetHostClockFrequency()]) return;
        CVDisplayLinkStop(self->old);
        CVDisplayLinkRelease(self->old);
        self->old = NULL;
        dispatch_source_cancel(self->due);
    });
    dispatch_resume(due);
    CVDisplayLinkSetOutputCallback(old, tick, (__bridge void *)self);
    CVDisplayLinkStart(old);
}
@end

/* Shows moving pictures in a view and removes it at the end */
static CIContext *painter(void)
{
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ context = [CIContext contextWithOptions:nil]; });
    return context;
}
static NSArray<CIRenderDestination *> *canvases(int count, CGSize size, CGColorSpaceRef colors, NSMutableArray *surfaces)
{
    NSMutableArray *all = [NSMutableArray array];
    id name = CFBridgingRelease(CGColorSpaceCopyPropertyList(colors));
    for (int i = 0; i < count; i++) {
        IOSurface *surface = [[IOSurface alloc] initWithProperties:@{IOSurfacePropertyKeyWidth: @(size.width), IOSurfacePropertyKeyHeight: @(size.height), IOSurfacePropertyKeyBytesPerElement: @4, IOSurfacePropertyKeyPixelFormat: @(kCVPixelFormatType_32BGRA)}];
        if (!surface) return nil;
        if (name) IOSurfaceSetValue((__bridge IOSurfaceRef)surface, kIOSurfaceColorSpace, (__bridge CFTypeRef)name);
        CIRenderDestination *canvas = [[CIRenderDestination alloc] initWithIOSurface:surface];
        if (!canvas) return nil;
        canvas.colorSpace = colors;
        canvas.flipped = YES;
        [surfaces addObject:surface];
        [all addObject:canvas];
    }
    return all;
}
static void play(NSView *stage, double seconds, CGRect extent, CGColorSpaceRef colors, CIImage *(^picture)(double time))
{
    /* One is on the screen, one is on its way there, one is drawn */
    NSMutableArray<IOSurface *> *surfaces = [NSMutableArray array];
    NSArray<CIRenderDestination *> *canvas = canvases(3, extent.size, colors, surfaces);
    if (!canvas) { [stage removeFromSuperview]; return; }
    __block NSUInteger next = 0;
    stage.wantsLayer = YES;
    CALayer *layer = [CALayer layer];
    layer.frame = stage.bounds;
    [stage.layer addSublayer:layer];
    void (^show)(double) = ^(double time) {
        NSUInteger i = next++ % 3;
        if (![[painter() startTaskToRender:picture(time) fromRect:extent toDestination:canvas[i] atPoint:CGPointZero error:nil] waitUntilCompletedAndReturnError:nil]) return;
        [CATransaction begin];
        CATransaction.disableActions = YES;
        layer.contents = surfaces[i];
        [CATransaction commit];
    };
    if (NSEvent.modifierFlags & NSEventModifierFlagShift) seconds *= 10;
    show(0);
    CFTimeInterval start = CACurrentMediaTime();
    [DBFrames of:stage each:^BOOL(CFTimeInterval now) {
        double time = (now - start) / seconds;
        if (time < 1 && stage.window) { show(MAX(0, time)); return YES; }
        [stage removeFromSuperview];
        return NO;
    }];
}

/* A closed widget runs into its close box, as measured in real Lion: every point moves straight towards the box by the
   same distance, while the picture fades and the box shrinks. reach: from the box to the farthest corner of the widget */
static CIImage *sucked(CIImage *image, CIImage *box, CGPoint end, double reach, double time)
{
    static CIWarpKernel *kernel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kernel = (CIWarpKernel *)[CIWarpKernel kernelWithString:
        @"kernel vec2 suck(vec2 end, float gone) {"
         "  vec2 d = destCoord() - end;"
         "  float far = max(length(d), 0.001);"
         "  return end + d * ((far + gone) / far);"
         "}"];
    });
    double faded = (1 - cos(M_PI * time)) / 2, gone = (1 - cos(M_PI * faded)) / 2;
    CIImage *picture = [kernel applyWithExtent:image.extent roiCallback:^(int index, CGRect rect) { return image.extent; } inputImage:image arguments:@[[CIVector vectorWithCGPoint:end], @(gone * reach)]];
    if (box) {
        CGAffineTransform t = CGAffineTransformMakeTranslation(end.x, end.y);
        t = CGAffineTransformScale(t, 1 - gone, 1 - gone);
        t = CGAffineTransformTranslate(t, -CGRectGetMidX(box.extent), -CGRectGetMidY(box.extent));
        picture = [[box imageByApplyingTransform:t] imageByCompositingOverImage:picture];
    }
    return [picture imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{@"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:1 - faded]}];
}

/* What takes long only the first time: the font of the widget bar, and the first picture of the effect */
static void rehearse(void)
{
    [NSFont fontWithName:@"Helvetica-Bold" size:12];
    CGRect small = CGRectMake(0, 0, 16, 16);
    CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CIImage *image = [[CIImage imageWithColor:CIColor.redColor] imageByCroppingToRect:small];
    CIRenderDestination *canvas = canvases(1, small.size, colors, [NSMutableArray array]).firstObject;
    if (canvas) [[painter() startTaskToRender:sucked(image, image, CGPointZero, 20, 0.5) fromRect:small toDestination:canvas atPoint:CGPointZero error:nil] waitUntilCompletedAndReturnError:nil];
    CGColorSpaceRelease(colors);
}

/* A ring of water runs from the middle of a new widget outward and uncovers it. The live board is bent, not a picture
   of it, so widgets go on working and rings can cross. A ring gets flat towards the edge of its area. */
typedef struct { CGPoint from; struct { CGFloat x, y, z; } to; } DBMeshPoint;
typedef struct { unsigned corners[4]; float weights[4]; } DBMeshFace;
@interface NSObject (DBMesh)
+ (id)meshTransformWithVertexCount:(NSUInteger)points vertices:(DBMeshPoint *)vertices faceCount:(NSUInteger)count faces:(DBMeshFace *)faces depthNormalization:(NSString *)depth;
- (void)setSubdivisionSteps:(int)steps;
@end

enum { RING = 150, FLAT = 110 };
static double smooth(double low, double high, double x) { x = MAX(0, MIN(1, (x - low) / (high - low))); return x * x * (3 - 2 * x); }

@interface DBRing : NSObject
@property NSRect area;
@property CFTimeInterval start, seconds, now;
@property (weak) DBItem *item;
@end
@implementation DBRing
- (double)time { return MAX(0, _now - _start) / _seconds; }
- (double)front { return self.time * (hypot(NSWidth(_area), NSHeight(_area)) / 2 + RING); }
/* Adds to moved how far the ring moves every point of the grid */
- (void)shift:(CGPoint *)moved across:(const double *)xs count:(int)w down:(const double *)ys count:(int)h
{
    double front = self.front, strength = 20 * (1 - 0.6 * self.time), inner = MAX(0, front - RING);
    double left = NSMinX(_area), right = NSMaxX(_area), top = NSMinY(_area), bottom = NSMaxY(_area), cx = NSMidX(_area), cy = NSMidY(_area);
    for (int j = 0; j < h; j++) {
        double y = ys[j] - cy, down = MIN(ys[j] - top, bottom - ys[j]);
        if (down <= 0 || fabs(y) >= front) continue;
        for (int i = 0; i < w; i++) {
            double x = xs[i] - cx, square = x * x + y * y, room = MIN(MIN(xs[i] - left, right - xs[i]), down);
            if (room <= 0 || square >= front * front || square <= inner * inner) continue;
            double far = MAX(sqrt(square), 0.001), u = (front - far) / RING;
            double shift = sin(u * 3 * M_PI) * sin(u * M_PI) * strength * smooth(0, FLAT, room) / far;
            moved[j * w + i].x += x * shift;
            moved[j * w + i].y += y * shift;
        }
    }
}
- (void)uncover:(double)front
{
    CALayer *layer = _item.layer;
    CAGradientLayer *mask = (CAGradientLayer *)layer.mask;
    if (!mask) {
        mask = [CAGradientLayer layer];
        mask.type = kCAGradientLayerRadial;
        mask.startPoint = CGPointMake(0.5, 0.5);
        mask.endPoint = CGPointMake(1, 1);
        layer.mask = mask;
    }
    double reach = hypot(NSWidth(layer.bounds), NSHeight(layer.bounds)) / 2 + RING;
    mask.frame = CGRectMake(CGRectGetMidX(layer.bounds) - reach, CGRectGetMidY(layer.bounds) - reach, 2 * reach, 2 * reach);
    NSMutableArray *colors = [NSMutableArray array], *places = [NSMutableArray array];
    for (int i = 0; i <= 8; i++) {
        double far = MAX(0, MIN(reach, front - RING * (0.7 - 0.05 * i)));
        [places addObject:@(far / reach)];
        [colors addObject:(id)[NSColor colorWithWhite:0 alpha:smooth(0.3, 0.7, (front - far) / RING)].CGColor];
    }
    mask.colors = colors;
    mask.locations = places;
}
@end

/* A grid of about 8 points around the rings, and the edges of the board */
static double *lines(double from, double to, double all, int *count)
{
    int steps = MAX(1, ceil((to - from) / 8)), n = 0;
    double *list = malloc((steps + 3) * sizeof *list);
    list[n++] = 0;
    for (int i = 0; i <= steps; i++) {
        double x = from + (to - from) * i / steps;
        if (x > 0.01 && x < all - 0.01) list[n++] = x;
    }
    list[n++] = all;
    *count = n;
    return list;
}
static id bent(NSSize size, NSArray<DBRing *> *rings)
{
    NSRect area = NSZeroRect;
    for (DBRing *ring in rings) area = NSUnionRect(area, ring.area);
    int w, h;
    double *xs = lines(NSMinX(area), NSMaxX(area), size.width, &w), *ys = lines(NSMinY(area), NSMaxY(area), size.height, &h);
    unsigned faces = 0;
    DBMeshPoint *points = calloc(w * h, sizeof *points), *point = points;
    DBMeshFace *squares = calloc((w - 1) * (h - 1), sizeof *squares);
    CGPoint *moved = calloc(w * h, sizeof *moved), *shift = moved;
    for (DBRing *ring in rings) [ring shift:moved across:xs count:w down:ys count:h];
    for (int j = 0; j < h; j++) for (int i = 0; i < w; i++, point++, shift++) {
        point->to.x = xs[i] / size.width;
        point->to.y = ys[j] / size.height;
        point->from = CGPointMake(MAX(0, MIN(1, (xs[i] + shift->x) / size.width)), MAX(0, MIN(1, (ys[j] + shift->y) / size.height)));
        unsigned at = j * w + i;
        if (i < w - 1 && j < h - 1) squares[faces++] = (DBMeshFace){{at, at + 1, at + w + 1, at + w}, {0, 0, 0, 0}};
    }
    id made = [NSClassFromString(@"CAMutableMeshTransform") meshTransformWithVertexCount:w * h vertices:points faceCount:faces faces:squares depthNormalization:@"none"];
    free(xs); free(ys); free(moved); free(points); free(squares);
    if ([made respondsToSelector:@selector(setSubdivisionSteps:)]) [made setSubdivisionSteps:0];
    return made;
}

#pragma mark Buttons

@interface DBButton : NSControl
@property (copy) void (^draw)(NSRect bounds, BOOL pressed);
@property (copy) void (^pressed)(void);
@end
@implementation DBButton { BOOL down; }
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { _draw(self.bounds, down); }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event
{
    down = YES;
    self.needsDisplay = YES;
    while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged])) {
        BOOL inside = NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds);
        if (event.type == NSEventTypeLeftMouseUp) {
            down = NO;
            self.needsDisplay = YES;
            if (inside) _pressed();
            return;
        }
        if (inside != down) { down = inside; self.needsDisplay = YES; }
    }
}
@end

static void ring(NSRect bounds, BOOL pressed)
{
    NSRect r = NSInsetRect(bounds, 2, 2);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:NSHeight(r) / 2 yRadius:NSHeight(r) / 2];
    [[NSColor colorWithWhite:0 alpha:pressed ? 0.8 : 0.5] set];
    [path fill];
    path.lineWidth = 2.4;
    [[NSColor colorWithWhite:pressed ? 0.6 : 0.88 alpha:1] set];
    [path stroke];
}

#pragma mark A widget on the board

@implementation DBItem {
    DBButton *close;
    NSImageView *waiting;
}
- (instancetype)initWithWidget:(DBWidget *)widget remove:(void (^)(void))remove
{
    self = [super initWithFrame:NSInsetRect(widget.web.frame, -MARGIN, -MARGIN)];
    if (!DBStill) self.wantsLayer = YES;
    _widget = widget;
    [widget.web setFrameOrigin:NSMakePoint(MARGIN, MARGIN)];
    [self addSubview:widget.web];
    NSImage *image = widget.bundle.defaultImage;
    if (image) {
        waiting = [[NSImageView alloc] initWithFrame:NSMakeRect(MARGIN, MARGIN, image.size.width, image.size.height)];
        waiting.image = image;
        waiting.imageScaling = NSImageScaleNone;
        [self addSubview:waiting];
        widget.web.hidden = YES;
        __weak DBItem *me = self;
        widget.whenLoaded = ^{ [me performSelector:@selector(ready) withObject:nil afterDelay:0.03]; };
    }
    close = [[DBButton alloc] initWithFrame:NSMakeRect(0, 0, 30, 30)];
    close.draw = ^(NSRect r, BOOL pressed) { draw(art(pressed ? @"closebox_pressed" : @"closebox"), r); };
    close.pressed = remove;
    close.hidden = YES;
    [self addSubview:close];
    [self placeClose];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point
{
    NSView *hit = [super hitTest:point];
    return hit == self || hit == waiting ? nil : hit;
}
- (void)ready { _widget.web.hidden = NO; [waiting removeFromSuperview]; waiting = nil; }
- (void)setPlace:(NSPoint)place { [self setFrameOrigin:NSMakePoint(round(place.x) - MARGIN, round(place.y) - MARGIN)]; }
- (NSPoint)place { return NSMakePoint(NSMinX(self.frame) + MARGIN, NSMinY(self.frame) + MARGIN); }
- (NSRect)webRect { return NSOffsetRect(_widget.web.bounds, self.place.x, self.place.y); }
- (void)setWebRect:(NSRect)rect
{
    self.frame = NSInsetRect(rect, -MARGIN, -MARGIN);
    _widget.web.frame = NSMakeRect(MARGIN, MARGIN, NSWidth(rect), NSHeight(rect));
}
- (void)placeClose { [close setFrameOrigin:NSMakePoint(MARGIN + _widget.closeInset.x - 15, MARGIN + _widget.closeInset.y - 15)]; }
- (void)setCloseVisible:(BOOL)visible
{
    _closeVisible = visible;
    close.hidden = !visible || [_widget.bundle.identifier isEqual:@"com.apple.widget.manager"];
}
@end

#pragma mark The widget bar

@interface DBBar : NSView
@property (nonatomic) NSArray<DBBundle *> *bundles;
@property (nonatomic) NSInteger page;
@property (weak) DBBoard *board;
@property (readonly) NSView *icons;
@end
/* Draws, and lets every click through */
@interface DBPicture : NSView
@property (copy) void (^draw)(NSRect bounds);
@end
@implementation DBPicture
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { _draw(self.bounds); }
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

@implementation DBBar {
    DBPicture *icons, *pagers;
    NSInteger hovered;
    NSTrackingArea *tracking;
}
- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    self.autoresizingMask = NSViewWidthSizable;
    icons = [[DBPicture alloc] initWithFrame:self.bounds];
    pagers = [[DBPicture alloc] initWithFrame:self.bounds];
    icons.autoresizingMask = pagers.autoresizingMask = NSViewWidthSizable;
    __weak DBBar *me = self;
    icons.draw = ^(NSRect r) { [me drawIcons]; };
    pagers.draw = ^(NSRect r) { [me drawPagers]; };
    [self addSubview:icons];
    [self addSubview:pagers];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)icons { return icons; }
- (NSInteger)perPage { return MAX(1, (NSInteger)((NSWidth(self.bounds) - 29) / ICON_STEP)); }
- (NSInteger)pages { return MAX(1, (NSInteger)(_bundles.count + self.perPage - 1) / self.perPage); }
- (void)setBundles:(NSArray *)bundles { _bundles = bundles; self.page = _page; }
- (void)setPage:(NSInteger)page
{
    _page = MAX(0, MIN(page, self.pages - 1));
    icons.needsDisplay = pagers.needsDisplay = YES;
}
- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (tracking) [self removeTrackingArea:tracking];
    [self addTrackingArea:tracking = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (NSRect)pager:(BOOL)right { return NSMakeRect(right ? NSWidth(self.bounds) - 20 : 5, 48, 15, 15); }
- (void)mouseMoved:(NSEvent *)event
{
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger now = NSPointInRect(p, NSInsetRect([self pager:NO], -8, -12)) ? -1 : NSPointInRect(p, NSInsetRect([self pager:YES], -8, -12)) ? 1 : 0;
    if (now != hovered) { hovered = now; pagers.needsDisplay = YES; }
}
- (void)mouseExited:(NSEvent *)event { if (hovered) { hovered = 0; pagers.needsDisplay = YES; } }
- (NSRect)iconRect:(NSInteger)i { return NSMakeRect(67 - 37.5 + (i % self.perPage) * ICON_STEP, 16, 75, 76); }
- (void)drawRect:(NSRect)dirty
{
    CGFloat width = NSWidth(self.bounds);
    NSImage *perf = art(@"perf");
    for (CGFloat x = 0; x < width; x += perf.size.width) draw(perf, NSMakeRect(x, 0, perf.size.width, BAR));
    if (!_board.asSpace) [[[NSGradient alloc] initWithColors:@[[NSColor colorWithWhite:0 alpha:0.35], NSColor.clearColor]] drawInRect:NSMakeRect(0, 0, width, 7) angle:90];
}
- (void)drawIcons
{
    NSShadow *light = [NSShadow new];
    light.shadowColor = [NSColor colorWithWhite:1 alpha:0.6];
    light.shadowOffset = NSMakeSize(0, -1);
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *text = @{NSFontAttributeName: [NSFont fontWithName:@"Helvetica-Bold" size:12], NSForegroundColorAttributeName: [NSColor colorWithWhite:0.2 alpha:1], NSShadowAttributeName: light, NSParagraphStyleAttributeName: style};
    for (NSInteger i = _page * self.perPage; i < MIN((NSInteger)_bundles.count, (_page + 1) * self.perPage); i++) {
        NSRect r = [self iconRect:i];
        NSImage *icon = _bundles[i].icon;
        CGFloat scale = MIN(1, MIN(75 / icon.size.width, 76 / icon.size.height));
        NSSize s = NSMakeSize(icon.size.width * scale, icon.size.height * scale);
        draw(icon, NSMakeRect(NSMidX(r) - s.width / 2, NSMidY(r) - s.height / 2, s.width, s.height));
        [_bundles[i].name drawInRect:NSMakeRect(NSMidX(r) - ICON_STEP / 2 + 1, 103, ICON_STEP - 2, 16) withAttributes:text];
    }
}
- (void)drawPagers
{
    CGFloat width = NSWidth(self.bounds);
    if (self.pages < 2) return;
    draw(art(@"lpager"), [self pager:NO]);
    draw(art(@"rpager"), [self pager:YES]);
    if (!hovered) return;
    NSString *count = [NSString stringWithFormat:@"%ld of %ld", (long)_page + 1, (long)self.pages];
    NSDictionary *small = @{NSFontAttributeName: [NSFont fontWithName:@"Helvetica-Bold" size:11], NSForegroundColorAttributeName: [NSColor colorWithWhite:0.33 alpha:1]};
    CGFloat middle = [count sizeWithAttributes:small].width + 10, y = 44;
    BOOL right = hovered > 0;
    CGFloat x = right ? width - 2 - 17 - middle - 11 : 2;
    draw(art(right ? @"pagerstartcapright" : @"pagerendcapleft"), NSMakeRect(x, y, right ? 11 : 17, 23));
    x += right ? 11 : 17;
    draw(art(@"pagermiddle"), NSMakeRect(x, y, middle, 23));
    [count drawAtPoint:NSMakePoint(x + 5, y + 4) withAttributes:small];
    x += middle;
    draw(art(right ? @"pagerendcapright" : @"pagerstartcapleft"), NSMakeRect(x, y, right ? 17 : 11, 23));
}
- (void)turn:(NSInteger)by
{
    NSInteger before = _page;
    self.page = _page + by;
    if (_page == before || DBStill) return;
    CATransition *slide = [CATransition animation];
    slide.type = kCATransitionPush;
    slide.subtype = by > 0 ? kCATransitionFromRight : kCATransitionFromLeft;
    slide.duration = 0.35;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [icons.layer addAnimation:slide forKey:@"page"];
}
- (void)scrollWheel:(NSEvent *)event
{
    static NSTimeInterval last;
    CGFloat amount = fabs(event.scrollingDeltaX) > fabs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY;
    if (event.momentumPhase != NSEventPhaseNone || fabs(amount) < 2 || event.timestamp - last < 0.5) return;
    last = event.timestamp;
    [self turn:amount < 0 ? 1 : -1];
}
- (void)mouseDown:(NSEvent *)event
{
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil], start = event.locationInWindow;
    if (self.pages > 1 && NSPointInRect(p, NSInsetRect([self pager:NO], -8, -12))) { [self turn:-1]; return; }
    if (self.pages > 1 && NSPointInRect(p, NSInsetRect([self pager:YES], -8, -12))) { [self turn:1]; return; }
    for (NSInteger i = _page * self.perPage; i < MIN((NSInteger)_bundles.count, (_page + 1) * self.perPage); i++) {
        if (!NSPointInRect(p, [self iconRect:i])) continue;
        while ((event = [self.window nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged])) {
            if (event.type == NSEventTypeLeftMouseUp) { [_board add:_bundles[i] center:NSMakePoint(NAN, NAN) instance:nil]; return; }
            if (hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) < 8) continue;
            NSPoint at = [_board convertPoint:event.locationInWindow fromView:nil];
            [(DBWindow *)self.window drag:[_board add:_bundles[i] center:at instance:nil] from:event.locationInWindow];
            return;
        }
    }
}
@end

#pragma mark The board

/* The background is a layer of its own: it slides up off the widget bar and throws a shadow on it */
@interface DBFloor : NSView
@end
@implementation DBFloor { CALayer *tiles, *shadow; }
- (BOOL)isFlipped { return YES; }
/* The shadow lets clicks through to the bar */
- (NSView *)hitTest:(NSPoint)point { return [self convertPoint:point fromView:self.superview].y < NSHeight(self.bounds) - art(@"shadow").size.height ? [super hitTest:point] : nil; }
/* On the screen the graphics chip repeats one tile, so there is no picture as large as the screen */
- (BOOL)wantsUpdateLayer { return !DBStill; }
static void draw_tile(void *image, CGContextRef context) { CGContextDrawImage(context, CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image)), image); }
static void release_tile(void *image) { CGImageRelease(image); }
- (void)viewDidChangeBackingProperties { self.needsDisplay = YES; }
- (void)updateLayer
{
    CGFloat deep = art(@"shadow").size.height, scale = self.window.backingScaleFactor ?: 1;
    CGImageRef (^picture)(NSString *) = ^(NSString *name) {
        NSRect all = {NSZeroPoint, {art(name).size.width * scale, art(name).size.height * scale}};
        return [art(name) CGImageForProposedRect:&all context:nil hints:nil];
    };
    if (!tiles) {
        tiles = [CALayer layer];
        shadow = [CALayer layer];
        tiles.anchorPoint = CGPointZero;
        [self.layer addSublayer:tiles];
        [self.layer addSublayer:shadow];
    }
    [CATransaction begin];
    CATransaction.disableActions = YES;
    /* A tile is always drawn at one pixel per point, so the layer is as large as its pixels and made smaller again */
    CGImageRef tile = picture(@"pirelli");
    if (!tile) { [CATransaction commit]; return; }
    double fine = CGImageGetWidth(tile) / MAX(1, art(@"pirelli").size.width);
    tiles.bounds = CGRectMake(0, 0, NSWidth(self.bounds) * fine, (NSHeight(self.bounds) - deep) * fine);
    tiles.transform = CATransform3DMakeScale(1 / fine, 1 / fine, 1);
    shadow.frame = CGRectMake(0, NSHeight(self.bounds) - deep, NSWidth(self.bounds), deep);
    shadow.contents = (__bridge id)picture(@"shadow");
    CGPatternCallbacks calls = {0, draw_tile, release_tile};
    CGPatternRef pattern = CGPatternCreate(CGImageRetain(tile), CGRectMake(0, 0, CGImageGetWidth(tile), CGImageGetHeight(tile)), CGAffineTransformIdentity, CGImageGetWidth(tile), CGImageGetHeight(tile), kCGPatternTilingConstantSpacing, true, &calls);
    CGColorSpaceRef space = CGColorSpaceCreatePattern(NULL);
    CGColorRef color = CGColorCreateWithPattern(space, pattern, (CGFloat[]){1});
    tiles.backgroundColor = color;
    CGColorRelease(color);
    CGColorSpaceRelease(space);
    CGPatternRelease(pattern);
    [CATransaction commit];
}
- (void)drawRect:(NSRect)dirty
{
    /* Not a pattern color: its origin differs between the screen and a snapshot */
    NSGraphicsContext *now = NSGraphicsContext.currentContext;
    CGFloat deep = art(@"shadow").size.height, edge = NSHeight(self.bounds) - deep;
    NSRect tile = {NSZeroPoint, art(@"pirelli").size};
    CGImageRef image = [art(@"pirelli") CGImageForProposedRect:&tile context:now hints:nil];
    [now saveGraphicsState];
    NSRectClip(NSIntersectionRect(dirty, NSMakeRect(0, 0, NSWidth(self.bounds), edge)));
    CGContextScaleCTM(now.CGContext, 1, -1);
    if (image) CGContextDrawTiledImage(now.CGContext, NSRectToCGRect(tile), image);
    [now restoreGraphicsState];
    if (deep) draw(art(@"shadow"), NSMakeRect(0, edge, NSWidth(self.bounds), deep));
}
@end

static NSComparisonResult by_order(__kindof NSView *a, __kindof NSView *b, void *order)
{
    NSArray *list = (__bridge NSArray *)order;
    NSUInteger i = [list indexOfObjectIdenticalTo:a], j = [list indexOfObjectIdenticalTo:b];
    return i < j ? NSOrderedAscending : i > j ? NSOrderedDescending : NSOrderedSame;
}
/* Holds the widgets. They lie on the background, so the edge of the background cuts them off */
@interface DBStage : NSView
@property CGFloat edge;
@end
@implementation DBStage
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point
{
    NSView *hit = [super hitTest:point];
    return hit == self || [self convertPoint:point fromView:self.superview].y > _edge ? nil : hit;
}
@end

@interface DBBoard () <DBWidgetHost>
@end
@implementation DBBoard {
    NSMutableArray<DBItem *> *items;
    DBButton *plus, *manage, *arrow;
    DBBar *bar;
    DBFloor *floor;
    DBStage *field;
    CALayer *cut;
    BOOL shown, option, loose;
    double begun, lasting;
    CFTimeInterval turned;
    NSMapTable<DBWidget *, NSView *> *stages;
    NSMutableArray<DBRing *> *rings;
    BOOL rippling;
}
- (BOOL)isFlipped { return YES; }
- (NSArray *)items { return items; }

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    items = [NSMutableArray array];
    stages = [NSMapTable strongToStrongObjectsMapTable];
    rings = [NSMutableArray array];
    _asSpace = YES;
    __weak DBBoard *board = self;
    plus = [[DBButton alloc] initWithFrame:NSMakeRect(0, 0, 36, 36)];
    plus.draw = ^(NSRect r, BOOL pressed) {
        ring(r, pressed);
        NSAffineTransform *t = [NSAffineTransform transform];
        [t translateXBy:18 yBy:18];
        [t rotateByDegrees:board.barOpen ? 45 : 0];
        [t concat];
        [[NSColor colorWithWhite:pressed ? 0.6 : 0.88 alpha:1] set];
        NSRectFill(NSMakeRect(-11, -1.5, 22, 3));
        NSRectFill(NSMakeRect(-1.5, -11, 3, 22));
    };
    plus.pressed = ^{ board.barOpen = !board.barOpen; };
    manage = [[DBButton alloc] initWithFrame:NSMakeRect(0, 0, 137, 36)];
    manage.draw = ^(NSRect r, BOOL pressed) {
        ring(r, pressed);
        NSDictionary *a = @{NSFontAttributeName: [NSFont fontWithName:@"Helvetica-Bold" size:12.5], NSForegroundColorAttributeName: [NSColor colorWithWhite:pressed ? 0.7 : 1 alpha:1]};
        NSString *title = @"Manage Widgets…";
        NSSize s = [title sizeWithAttributes:a];
        [title drawAtPoint:NSMakePoint(NSMidX(r) - s.width / 2, NSMidY(r) - s.height / 2) withAttributes:a];
    };
    manage.pressed = ^{ [board manage]; };
    arrow = [[DBButton alloc] initWithFrame:NSMakeRect(0, 0, 36, 36)];
    arrow.draw = ^(NSRect r, BOOL pressed) { [art(@"exitarrow") drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:pressed ? 0.6 : 1 respectFlipped:YES hints:nil]; };
    arrow.pressed = ^{ board.leave(YES); };
    bar = [[DBBar alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), BAR)];
    bar.board = self;
    floor = [[DBFloor alloc] initWithFrame:self.bounds];
    field = [[DBStage alloc] initWithFrame:self.bounds];
    cut = [CALayer layer];
    cut.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    cut.anchorPoint = CGPointZero;
    for (NSView *v in @[bar, floor, field, plus, manage, arrow]) [self addSubview:v];
    [self reloadBar];
    [self layoutControls:NO];
    return self;
}

- (void)reloadBar
{
    NSArray *disabled = [DBStore.defaults arrayForKey:@"disabled"] ?: @[];
    NSMutableArray *list = [NSMutableArray arrayWithObject:DBBundle.manager];
    for (DBBundle *b in DBBundle.all) if (![disabled containsObject:b.identifier]) [list addObject:b];
    bar.bundles = list;
}

- (NSColor *)shade { return _asSpace ? NSColor.clearColor : [NSColor colorWithWhite:0 alpha:0.45]; }
/* On the screen the layer has a color instead of a picture as large as the board */
- (BOOL)wantsUpdateLayer { return !DBStill; }
- (void)updateLayer { self.layer.backgroundColor = self.shade.CGColor; }
- (void)drawRect:(NSRect)dirty
{
    if (_asSpace) return;
    [self.shade set];
    NSRectFill(dirty);
}
- (void)setAsSpace:(BOOL)asSpace
{
    _asSpace = asSpace;
    arrow.hidden = floor.hidden = !asSpace;
    self.needsDisplay = bar.needsDisplay = YES;
    [self order];
    [self layoutControls:NO];
}
/* In its own Space the bar lies under the background; over the desktop it comes in from below */
- (void)order
{
    [self sortSubviewsUsingFunction:by_order context:(__bridge void *)(_asSpace ? @[bar, floor, field, plus, manage, arrow] : @[floor, field, bar, plus, manage, arrow])];
}

static double ease(double t) { return (1 - cos(M_PI * MAX(0, MIN(1, t)))) / 2; }
/* How far the bar is open right now, from 0 to 1 */
- (double)opened { return _barOpen + (begun - _barOpen) * (1 - ease(lasting ? (CACurrentMediaTime() - turned) / lasting : 1)); }

/* Everything below is measured in real Lion. All parts follow one curve: the background and its buttons go up by the height
   of the bar, the icons roll in from the left, the cross turns against them, and low widgets are pushed along by the edge. */
- (void)layoutControls:(BOOL)animated
{
    CGFloat w = NSWidth(self.bounds), h = NSHeight(self.bounds), up = _barOpen ? BAR : 0;
    animated = animated && !DBStill && self.window;
    NSMutableArray<NSNumber *> *homes = [NSMutableArray array];
    CGFloat (^lift)(CGFloat, double) = ^(CGFloat low, double open) { return MAX(0, MIN(BAR * open, low - (h - BAR * open))); };
    floor.frame = NSMakeRect(0, -up, w, h + art(@"shadow").size.height);
    field.frame = self.bounds;
    [bar setFrame:NSMakeRect(0, h - (_asSpace ? BAR : up), w, BAR)];
    [plus setFrameOrigin:NSMakePoint(10, h - 45 - up)];
    [manage setFrameOrigin:NSMakePoint(77, h - 45 - up)];
    [arrow setFrameOrigin:NSMakePoint(w - 46, h - 46 - up)];
    for (DBItem *item in items) {
        CGFloat home = item.place.y + item.lifted, low = home + NSHeight(item.widget.web.frame);
        [homes addObject:@(low)];
        item.lifted = lift(low, _barOpen);
        item.place = NSMakePoint(item.place.x, home - item.lifted);
    }
    bar.hidden = manage.hidden = NO;
    manage.alphaValue = _barOpen;
    [self cutStage];
    if (!animated) { [self barSettled]; return; }

    CATransform3D (^along)(double) = ^(double open) { return CATransform3DMakeTranslation(0, up - BAR * open, 0); };
    NSValue *(^moved)(double) = ^(double open) { return [NSValue valueWithCATransform3D:along(open)]; };
    for (CALayer *layer in @[floor.layer, manage.layer, arrow.layer, cut]) [self glide:layer path:@"transform" value:moved];
    if (!_asSpace) [self glide:bar.layer path:@"transform" value:moved];
    else [self glide:bar.icons.layer path:@"transform" value:^(double open) { return [NSValue valueWithCATransform3D:CATransform3DMakeTranslation(-w * (1 - open), 0, 0)]; }];
    [self glide:manage.layer path:@"opacity" value:^(double open) { return @(open); }];
    CGFloat middle = NSWidth(plus.bounds) / 2;
    BOOL cross = _barOpen;
    [self glide:plus.layer path:@"transform" value:^(double open) {
        CATransform3D t = CATransform3DTranslate(along(open), middle, middle, 0);
        t = CATransform3DRotate(t, -TURN * M_PI / 180 * (open - cross), 0, 0, 1);
        return [NSValue valueWithCATransform3D:CATransform3DTranslate(t, -middle, -middle, 0)];
    }];
    [items enumerateObjectsUsingBlock:^(DBItem *item, NSUInteger i, BOOL *stop) {
        CGFloat low = homes[i].doubleValue, now = item.lifted;
        if (lift(low, 1) > 0) [self glide:item.layer path:@"transform" value:^(double open) { return [NSValue valueWithCATransform3D:CATransform3DMakeTranslation(0, now - lift(low, open), 0)]; }];
    }];
    CFTimeInterval mine = turned;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (lasting + 0.05) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (mine == self->turned) [self barSettled]; });
}
- (void)glide:(CALayer *)layer path:(NSString *)path value:(id (^)(double open))value
{
    enum { STEPS = 40 };
    NSMutableArray *values = [NSMutableArray array];
    for (int i = 0; i <= STEPS; i++) [values addObject:value(begun + (_barOpen - begun) * ease(i / (double)STEPS))];
    CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:path];
    hurry(a, self.window.screen);
    a.values = values;
    a.duration = lasting;
    [layer addAnimation:a forKey:[@"bar " stringByAppendingString:path]];
}
- (void)barSettled
{
    manage.hidden = !_barOpen;
    bar.hidden = !_barOpen;
    for (DBItem *item in items) item.closeVisible = _barOpen;
    if (!_barOpen) field.layer.mask = nil;
}
- (void)cutStage
{
    BOOL edge = _asSpace && !loose;
    field.edge = edge && _barOpen ? NSHeight(self.bounds) - BAR : CGFLOAT_MAX;
    [CATransaction begin];
    CATransaction.disableActions = YES;
    cut.bounds = CGRectMake(0, 0, NSWidth(self.bounds) + 2000, 2 * NSHeight(self.bounds) - (_barOpen ? BAR : 0));
    cut.position = CGPointMake(-1000, -NSHeight(self.bounds));
    field.layer.mask = edge ? cut : nil;
    [CATransaction commit];
}
- (void)setLoose:(BOOL)now { if (loose != now) { loose = now; [self cutStage]; if (!_barOpen) field.layer.mask = nil; } }
- (void)setFrameSize:(NSSize)size
{
    CGFloat x = (size.width - NSWidth(self.bounds)) / 2, y = (size.height - NSHeight(self.bounds)) / 2;
    [super setFrameSize:size];
    for (DBItem *item in items) item.place = NSMakePoint(item.place.x + x, item.place.y + y);
    [self layoutControls:NO];
}

- (void)setBarOpen:(BOOL)open
{
    if (open == _barOpen) return;
    begun = self.opened;
    _barOpen = open;
    lasting = NSEvent.modifierFlags & NSEventModifierFlagShift ? 10 * OPENING : OPENING;
    turned = CACurrentMediaTime();
    plus.needsDisplay = YES;
    for (DBItem *item in items) item.closeVisible = NO;
    [self layoutControls:YES];
}

- (DBItem *)itemAt:(NSPoint)point
{
    NSView *hit = [self hitTest:[self.superview convertPoint:point fromView:nil]];
    for (; hit && hit != self; hit = hit.superview) if ([hit isKindOfClass:DBItem.class]) return (DBItem *)hit;
    return nil;
}
- (void)optionAt:(NSPoint)point down:(BOOL)down
{
    if (_barOpen || (!down && !option)) return;
    option = down;
    DBItem *under = down ? [self itemAt:point] : nil;
    for (DBItem *item in items) if (item.closeVisible != (item == under)) item.closeVisible = item == under;
}

- (void)raise:(DBItem *)item
{
    if (items.lastObject == item) return;
    [items removeObjectIdenticalTo:item];
    [items addObject:item];
    [field sortSubviewsUsingFunction:by_order context:(__bridge void *)items];
    [self save];
}

- (void)save
{
    NSMutableArray *list = [NSMutableArray array];
    for (DBItem *item in items)
        [list addObject:@{@"widget": item.widget.bundle.identifier, @"instance": item.widget.instance, @"x": @(item.place.x + item.widget.positionOffset.x - NSMidX(self.bounds)), @"y": @(item.place.y + item.lifted + item.widget.positionOffset.y - NSMidY(self.bounds))}];
    [DBStore.defaults setObject:list forKey:@"layout"];
}
- (void)restore
{
    NSArray *list = [DBStore.defaults arrayForKey:@"layout"] ?: @[
        @{@"widget": @"com.apple.widget.calculator", @"x": @-375, @"y": @-152}, @{@"widget": @"com.apple.widget.weather", @"x": @-140, @"y": @-203},
        @{@"widget": @"com.apple.widget.calendar", @"x": @-165, @"y": @11}, @{@"widget": @"com.apple.widget.worldclock", @"x": @204, @"y": @-124}];
    for (NSDictionary *entry in list) {
        DBBundle *b = [DBBundle withIdentifier:entry[@"widget"]];
        if (!b) continue;
        DBItem *item = [self place:b instance:entry[@"instance"]];
        CGFloat x = NSMidX(self.bounds) + [entry[@"x"] doubleValue], y = NSMidY(self.bounds) + [entry[@"y"] doubleValue];
        item.place = NSMakePoint(MAX(-20, MIN(x, NSWidth(self.bounds) - 60)), MAX(0, MIN(y, NSHeight(self.bounds) - 60)));
    }
}

- (DBItem *)place:(DBBundle *)bundle instance:(NSString *)instance
{
    DBWidget *widget = [[DBWidget alloc] initWithBundle:bundle instance:instance ?: [NSString stringWithFormat:@"%08x", arc4random()]];
    __weak DBBoard *board = self;
    __block __weak DBItem *weak;
    DBItem *item = [[DBItem alloc] initWithWidget:widget remove:^{ [board remove:weak]; }];
    weak = item;
    widget.host = self;
    item.closeVisible = _barOpen;
    [items addObject:item];
    [field addSubview:item];
    [widget setShown:shown];
    [widget load];
    return item;
}
- (DBItem *)add:(DBBundle *)bundle center:(NSPoint)center instance:(NSString *)instance
{
    NSSize size = bundle.size;
    BOOL dragged = !isnan(center.x);
    if (!dragged) {
        center = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));
        for (BOOL taken = YES; taken;) {
            taken = NO;
            for (DBItem *other in items)
                if (hypot(other.place.x - (center.x - size.width / 2), other.place.y - (center.y - size.height / 2)) < 12) { taken = YES; center.x += 24; center.y += 24; break; }
        }
    }
    NSRect area = NSIntersectionRect(NSInsetRect(NSMakeRect(center.x - size.width / 2, center.y - size.height / 2, size.width, size.height), -220, -220), NSMakeRect(0, 0, NSWidth(self.bounds), NSHeight(self.bounds) - (_barOpen ? BAR : 0)));
    BOOL ripple = !dragged && _asSpace && !DBStill;
    DBItem *item = [self place:bundle instance:instance];
    item.place = NSMakePoint(center.x - size.width / 2, center.y - size.height / 2);
    [self save];
    if (ripple) [self ripple:item in:area];
    return item;
}
- (void)manage
{
    for (DBItem *item in items) if ([item.widget.bundle.identifier isEqual:@"com.apple.widget.manager"]) { [self remove:item]; return; }
    [self add:DBBundle.manager center:NSMakePoint(NAN, NAN) instance:nil];
}

- (void)remove:(DBItem *)item
{
    if (!item) return;
    [items removeObjectIdenticalTo:item];
    if (!DBStill && shown) {
        NSView *ghost = [[NSView alloc] initWithFrame:item.frame];
        [field addSubview:ghost positioned:NSWindowAbove relativeTo:item];
        BOOL boxed = item.closeVisible;
        item.closeVisible = NO;
        CGImageRef picture = snapshot(item, item.bounds);
        CIImage *image = [CIImage imageWithCGImage:picture];
        double scale = CGImageGetWidth(picture) / NSWidth(item.bounds), high = CGImageGetHeight(picture);
        CGPoint end = CGPointMake((MARGIN + item.widget.closeInset.x) * scale, high - (MARGIN + item.widget.closeInset.y) * scale);
        NSSize size = item.widget.web.bounds.size;
        double reach = 0;
        for (int i = 0; i < 4; i++) reach = MAX(reach, hypot((i & 1 ? size.width : 0) - item.widget.closeInset.x, (i & 2 ? size.height : 0) - item.widget.closeInset.y) * scale);
        CIImage *box = nil;
        if (boxed) {
            NSRect r = NSMakeRect(0, 0, art(@"closebox").size.width * scale, art(@"closebox").size.height * scale);
            box = [CIImage imageWithCGImage:[art(@"closebox") CGImageForProposedRect:&r context:nil hints:nil]];
            box = [box imageByApplyingTransform:CGAffineTransformMakeScale(30 * scale / CGRectGetWidth(box.extent), 30 * scale / CGRectGetHeight(box.extent))];
        }
        play(ghost, 0.5, image.extent, CGImageGetColorSpace(picture), ^(double time) { return sucked(image, box, end, reach, time); });
    }
    [item removeFromSuperview];
    [item.widget remove];
    [self save];
}

- (void)setShown:(BOOL)now
{
    shown = now;
    for (DBItem *item in items) { item.closeVisible = _barOpen; [item.widget setShown:now]; }
}

- (void)ripple:(DBItem *)item in:(NSRect)area
{
    DBRing *ring = [DBRing new];
    ring.area = area;
    ring.item = item;
    ring.seconds = NSEvent.modifierFlags & NSEventModifierFlagShift ? 9 : 0.9;
    ring.start = CACurrentMediaTime();
    [rings addObject:ring];
    BOOL running = rippling;
    [self moveRings:ring.start];
    if (running) return;
    __weak DBBoard *board = self;
    [DBFrames of:self each:^BOOL(CFTimeInterval now) { return [board moveRings:now]; }];
}
- (BOOL)moveRings:(CFTimeInterval)now
{
    [CATransaction begin];
    CATransaction.disableActions = YES;
    for (DBRing *ring in rings.copy) {
        ring.now = now;
        if (ring.time < 1 && self.window) { [ring uncover:ring.front]; continue; }
        ring.item.layer.mask = nil;
        [rings removeObjectIdenticalTo:ring];
    }
    static BOOL bends;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bends = [CALayer instancesRespondToSelector:NSSelectorFromString(@"setMeshTransform:")]
             && [NSClassFromString(@"CAMutableMeshTransform") respondsToSelector:@selector(meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:)];
    });
    if (bends) [self.layer setValue:rings.count ? bent(self.bounds.size, rings) : nil forKey:@"meshTransform"];
    [CATransaction commit];
    return rippling = rings.count > 0;
}

#pragma mark What widgets ask for

- (DBItem *)itemFor:(DBWidget *)widget { for (DBItem *item in items) if (item.widget == widget) return item; return nil; }

- (void)widget:(DBWidget *)widget moveToScreenRect:(NSRect)rect
{
    DBItem *item = [self itemFor:widget];
    NSRect window = self.window.frame;
    [item setWebRect:NSMakeRect(NSMinX(rect) - NSMinX(window), NSMaxY(window) - NSMaxY(rect), NSWidth(rect), NSHeight(rect))];
}
- (void)widgetCloseBoxMoved:(DBWidget *)widget { [[self itemFor:widget] placeClose]; }
- (void)dashboardShouldHide { if (_leave) _leave(NO); }
- (void)stepAsideFor:(void (^)(void (^)(void)))question { if (_ask) _ask(question); }
- (void)closeWidget:(DBWidget *)widget { [self remove:[self itemFor:widget]]; }
- (void)openWidget:(NSString *)identifier { DBBundle *b = [DBBundle withIdentifier:identifier]; if (b) [self add:b center:NSMakePoint(NAN, NAN) instance:nil]; }
- (void)enable:(BOOL)on widget:(NSString *)identifier
{
    NSMutableArray *disabled = [[DBStore.defaults arrayForKey:@"disabled"] mutableCopy] ?: [NSMutableArray array];
    [disabled removeObject:identifier];
    if (!on) {
        [disabled addObject:identifier];
        for (DBItem *item in items.copy) if ([item.widget.bundle.identifier isEqual:identifier]) [self remove:item];
    }
    [DBStore.defaults setObject:disabled forKey:@"disabled"];
    [self reloadBar];
}

- (void)widgetWantsFrames:(DBWidget *)widget
{
    __weak DBWidget *weak = widget;
    [DBFrames of:self each:^BOOL(CFTimeInterval now) {
        id more = [weak.web.windowScriptObject callWebScriptMethod:@"__dashboardFrame" withArguments:@[]];
        return [more isKindOfClass:NSNumber.class] && [more boolValue];
    }];
}
- (void)widgetPrepareTransition:(DBWidget *)widget toBack:(BOOL)back
{
    if (DBStill) return;
    DBItem *item = [self itemFor:widget];
    [[stages objectForKey:widget] removeFromSuperview];
    NSView *stage = [[NSView alloc] initWithFrame:item.bounds];
    stage.wantsLayer = YES;
    [item addSubview:stage];
    CALayer *face = [CALayer layer];
    face.contents = (__bridge id)snapshot(widget.web, widget.web.bounds);
    face.frame = [stage convertRect:widget.web.frame fromView:item];
    face.name = back ? @"back" : @"front";
    [stage.layer addSublayer:face];
    [stages setObject:stage forKey:widget];
    widget.web.alphaValue = 0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if ([self->stages objectForKey:widget] == stage) [self endTransition:widget];
    });
}
- (void)endTransition:(DBWidget *)widget
{
    [[stages objectForKey:widget] removeFromSuperview];
    [stages removeObjectForKey:widget];
    widget.web.alphaValue = 1;
    [widget call:@"ontransitioncomplete"];
}
- (void)widgetPerformTransition:(DBWidget *)widget
{
    NSView *stage = [stages objectForKey:widget];
    if (!stage) { [widget call:@"ontransitioncomplete"]; return; }
    CALayer *old = stage.layer.sublayers.firstObject, *new = [CALayer layer];
    widget.web.alphaValue = 1;
    new.contents = (__bridge id)snapshot(widget.web, widget.web.bounds);
    widget.web.alphaValue = 0;
    new.frame = [stage convertRect:widget.web.frame fromView:stage.superview];
    [stage.layer addSublayer:new];
    CATransform3D view = CATransform3DIdentity;
    view.m34 = -1.0 / 900;
    stage.layer.sublayerTransform = view;
    double turn = [old.name isEqual:@"back"] ? M_PI : -M_PI;
    [CATransaction begin];
    CATransaction.completionBlock = ^{ [self endTransition:widget]; };
    for (CALayer *face in @[old, new]) {
        face.doubleSided = NO;
        CABasicAnimation *flip = [CABasicAnimation animationWithKeyPath:@"transform.rotation.y"];
        flip.fromValue = @(face == old ? 0 : -turn);
        flip.toValue = @(face == old ? turn : 0);
        flip.duration = 0.75;
        hurry(flip, self.window.screen);
        flip.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        flip.fillMode = kCAFillModeBoth;
        flip.removedOnCompletion = NO;
        [face addAnimation:flip forKey:@"flip"];
    }
    [CATransaction commit];
}
@end

#pragma mark The window

@implementation DBWindow {
    DBItem *dragged;
    NSPoint grabbed, placed;
    BOOL moved;
}
- (instancetype)initWithRect:(NSRect)rect { return [self initWithRect:rect ownSpace:NO]; }
- (instancetype)initWithRect:(NSRect)rect ownSpace:(BOOL)ownSpace
{
    NSWindowStyleMask style = ownSpace ? NSWindowStyleMaskTitled | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView : NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel;
    self = [super initWithContentRect:rect styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _ownSpace = ownSpace;
    self.releasedWhenClosed = NO;
    self.hidesOnDeactivate = NO;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    self.hasShadow = NO;
    self.animationBehavior = NSWindowAnimationBehaviorNone;
    if (ownSpace) {
        self.title = @"Dashboard";
        self.titleVisibility = NSWindowTitleHidden;
        self.titlebarAppearsTransparent = YES;
        self.floatingPanel = NO;
        self.level = NSNormalWindowLevel;
        self.backgroundColor = NSColor.blackColor;
        self.restorable = NO;
        self.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary | NSWindowCollectionBehaviorFullScreenDisallowsTiling;
        for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) [self standardWindowButton:b].hidden = YES;
        [self setFrame:rect display:NO];
    } else {
        self.opaque = NO;
        self.backgroundColor = NSColor.clearColor;
        self.level = NSStatusWindowLevel;
        self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    }
    self.acceptsMouseMovedEvents = YES;
    _board = [[DBBoard alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(rect), NSHeight(rect))];
    _board.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (!DBStill) self.contentView.wantsLayer = YES;
    [self.contentView addSubview:_board];
    return self;
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return _ownSpace; }
- (NSRect)constrainFrameRect:(NSRect)rect toScreen:(NSScreen *)screen { return rect; }

- (void)fade:(BOOL)in then:(void (^)(void))done
{
    [self displayIfNeeded];
    DBBoard *board = _board;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
    hurry(a, nil);
    a.fromValue = in ? @0 : @1;
    a.toValue = in ? @1 : @0;
    a.duration = 0.22;
    a.fillMode = kCAFillModeBoth;
    a.removedOnCompletion = NO;
    [CATransaction begin];
    CATransaction.completionBlock = ^{
        done();
        [board.layer removeAnimationForKey:@"fade"];
    };
    [board.layer addAnimation:a forKey:@"fade"];
    [CATransaction commit];
}
- (void)drag:(DBItem *)item from:(NSPoint)point
{
    dragged = item;
    grabbed = point;
    placed = item.place;
    moved = YES;
    [_board setLoose:YES];
}
- (void)sendEvent:(NSEvent *)event
{
    NSPoint p = event.locationInWindow;
    switch (event.type) {
    case NSEventTypeLeftMouseDown: {
        DBItem *item = [_board itemAt:p];
        dragged = nil;
        if (!item) break;
        [_board raise:item];
        WebView *web = item.widget.web;
        NSView *hit = [self.contentView hitTest:p];
        if (![hit isDescendantOf:web] || [item.widget isControlAt:[web convertPoint:p fromView:nil]]) break;
        [self drag:item from:p];
        [_board setLoose:NO];
        moved = NO;
        break;
    }
    case NSEventTypeLeftMouseDragged:
        if (!dragged) break;
        if (!moved && hypot(p.x - grabbed.x, p.y - grabbed.y) < 3) return;
        moved = YES;
        dragged.lifted = 0;
        dragged.place = NSMakePoint(placed.x + p.x - grabbed.x, placed.y - (p.y - grabbed.y));
        return;
    case NSEventTypeLeftMouseUp:
        [_board setLoose:NO];
        if (dragged && moved) {
            [_board save];
            dragged = nil;
            event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(-5000, -5000) modifierFlags:0 timestamp:event.timestamp windowNumber:self.windowNumber context:nil eventNumber:event.eventNumber clickCount:1 pressure:0];
        }
        dragged = nil;
        break;
    case NSEventTypeKeyDown:
        if (event.keyCode == 53) { _board.barOpen ? (void)(_board.barOpen = NO) : _board.leave(YES); return; }
        break;
    case NSEventTypeFlagsChanged:
    case NSEventTypeMouseMoved:
        [_board optionAt:self.mouseLocationOutsideOfEventStream down:(event.modifierFlags & NSEventModifierFlagOption) != 0];
        break;
    default: break;
    }
    DBTesting ? [self deliver:event] : [super sendEvent:event];
}
/* AppKit drops events for a window that is not visible */
- (void)deliver:(NSEvent *)event
{
    static NSView *target;
    NSView *hit = [self.contentView hitTest:event.locationInWindow];
    switch (event.type) {
    case NSEventTypeLeftMouseDown:
        target = hit;
        if (hit.acceptsFirstResponder) [self makeFirstResponder:hit];
        [hit mouseDown:event];
        break;
    case NSEventTypeLeftMouseDragged: [target mouseDragged:event]; break;
    case NSEventTypeLeftMouseUp: [target mouseUp:event]; target = nil; break;
    case NSEventTypeMouseMoved: [hit mouseMoved:event]; break;
    case NSEventTypeKeyDown: [self.firstResponder keyDown:event]; break;
    case NSEventTypeKeyUp: [self.firstResponder keyUp:event]; break;
    default: break;
    }
}
@end

#pragma mark The app

/* An invisible window that stays behind on the Space the user comes from: making it key leads back there */
@interface DBPlace : NSWindow
/* Only on the way back: when the app becomes active, macOS would otherwise pick this window and stay where it is */
@property BOOL leads;
@end
@implementation DBPlace
- (BOOL)canBecomeKeyWindow { return _leads; }
@end

@implementation DBController {
    DBWindow *window;
    DBPlace *place;
    NSRunningApplication *from;
    BOOL giveBack, placed, entering;
    int tries;
    CFTimeInterval staying;
    NSStatusItem *status;
    DBSetup *setup;
}

static OSStatus hot_key(EventHandlerCallRef next, EventRef event, void *controller)
{
    [(__bridge DBController *)controller toggle:nil];
    return noErr;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    [DBStore.defaults registerDefaults:@{@"space": @YES, @"hotkey": @YES, @"disabled": @[@"com.apple.widget.web-clip"]}];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(otherApplication:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(spaceChanged:) name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [self makeMenus];
    [self setHotKey];
    [self show];
}
- (void)import:(id)sender
{
    if (_shown) [self hide:NO];
    if (!setup) {
        setup = [DBSetup new];
        __weak DBController *me = self;
        setup.finished = ^{ [me imported]; };
    }
    [setup open];
}
- (void)imported
{
    [setup.window close];
    NSWorkspaceOpenConfiguration *again = [NSWorkspaceOpenConfiguration configuration];
    again.createsNewApplicationInstance = YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:NSBundle.mainBundle.bundleURL configuration:again completionHandler:^(NSRunningApplication *app, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    }];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible { window.ownSpace ? [self show] : [self toggle:nil]; return NO; }
- (void)otherApplication:(NSNotification *)note
{
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if ([app isEqual:NSRunningApplication.currentApplication]) return;
    from = app;
    if (_shown && !window.ownSpace) [self hide:NO];
}

static NSImage *gauge(void)
{
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 110000
    if (!DBOld) if (@available(macOS 13, *)) return [NSImage imageWithSystemSymbolName:@"gauge.with.dots.needle.33percent" accessibilityDescription:@"Dashboard"];
#endif
    NSImage *image = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(2, 2, 14, 14)];
        [path moveToPoint:NSMakePoint(9, 9)];
        [path lineToPoint:NSMakePoint(6, 13)];
        path.lineWidth = 1.5;
        path.lineCapStyle = NSLineCapStyleRound;
        [path stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.5, 7.5, 3, 3)] fill];
        return YES;
    }];
    image.template = YES;
    image.accessibilityDescription = @"Dashboard";
    return image;
}
- (void)makeMenus
{
    status = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    status.button.image = gauge();
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:@"Show Dashboard" action:@selector(toggle:) keyEquivalent:@""].target = self;
    [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *option in @[@[@"Show Dashboard as a Space", @"space"], @[@"F12 Shows Dashboard", @"hotkey"]]) {
        NSMenuItem *item = [menu addItemWithTitle:option[0] action:@selector(option:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = option[1];
        item.state = [DBStore.defaults boolForKey:option[1]];
    }
    [menu addItemWithTitle:@"Import from Mac OS X Lion…" action:@selector(import:) keyEquivalent:@""].target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Quit Dashboard" action:@selector(terminate:) keyEquivalent:@""];
    status.menu = menu;

    NSMenu *bar = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [bar addItem:[NSMenuItem new]];
    bar.itemArray[0].submenu = [NSMenu new];
    [bar addItem:[NSMenuItem new]];
    bar.itemArray[1].submenu = edit;
    [edit addItemWithTitle:@"Undo" action:NSSelectorFromString(@"undo:") keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:NSSelectorFromString(@"redo:") keyEquivalent:@"Z"];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSApp.mainMenu = bar;
}
- (void)option:(NSMenuItem *)item
{
    NSString *key = item.representedObject;
    item.state = !item.state;
    [DBStore.defaults setBool:item.state forKey:key];
    if ([key isEqual:@"hotkey"]) [self setHotKey];
    if ([key isEqual:@"space"] && window) [self dropWindow];
}
- (void)dropWindow
{
    [window.board setShown:NO];
    for (DBItem *item in window.board.items) [item.widget.web close];
    window.delegate = nil;
    [window close];
    window = nil;
    _shown = _busy = NO;
}
- (void)setHotKey
{
    static EventHotKeyRef key;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        EventTypeSpec type = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallApplicationEventHandler(hot_key, 1, &type, (__bridge void *)self, NULL);
    });
    if (key) { UnregisterEventHotKey(key); key = NULL; }
    if ([DBStore.defaults boolForKey:@"hotkey"]) RegisterEventHotKey(kVK_F12, 0, (EventHotKeyID){'dash', 1}, GetApplicationEventTarget(), 0, &key);
}

- (void)toggle:(id)sender { _shown ? [self hide:YES] : [self show]; }

- (void)show
{
    if (_shown || _busy) return;
    if (!DBImporter.ready) { [self import:nil]; return; }
    _shown = _busy = YES;
    NSRect screen = NSScreen.screens.firstObject.frame;
    if (DBTesting && !DBTestSpace) screen.origin = NSMakePoint(-30000, -30000);
    BOOL first = !window, space = [DBStore.defaults boolForKey:@"space"];
    if (first) {
        window = [[DBWindow alloc] initWithRect:screen ownSpace:space && (!DBTesting || DBTestSpace)];
        window.delegate = self;
        __weak DBController *me = self;
        window.board.leave = ^(BOOL back) { [me hide:back]; };
        window.board.ask = ^(void (^question)(void (^)(void))) { [me ask:question]; };
    } else if (!window.ownSpace && !NSEqualRects(window.frame, screen)) [window setFrame:screen display:NO];
    DBBoard *board = window.board;
    board.asSpace = space;
    if (first) {
        [board restore];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ rehearse(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [DBBundle readIcons]; });
    }
    if (window.ownSpace) { [self enterSpace]; return; }
    DBTesting ? [window orderFrontRegardless] : [window makeKeyAndOrderFront:nil];
    [window fade:YES then:^{ self->_busy = NO; [board setShown:YES]; }];
}
- (void)hide:(BOOL)back
{
    if (!_shown || _busy) return;
    if (window.ownSpace) { [self leaveSpace:back]; return; }
    _shown = NO;
    _busy = YES;
    DBBoard *board = window.board;
    [board setShown:NO];
    [window fade:NO then:^{
        self->_busy = NO;
        board.barOpen = NO;
        [self->window orderOut:nil];
        if (back && NSApp.active) [NSApp hide:nil];
    }];
}

/* A question from macOS, asked when the Dashboard has come up. Over the desktop it would be behind the widgets, so those
   go away for it. When it closes, macOS activates the app from before, and with it that app's Space. */
- (void)ask:(void (^)(void (^)(void)))question
{
    if (_busy) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 0.2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self ask:question]; }); return; }
    BOOL aside = _shown && !window.ownSpace;
    if (aside) [self hide:NO];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (aside ? 0.6 : 0.1) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        question(^{ dispatch_async(dispatch_get_main_queue(), ^{ [self answered]; }); });
    });
}
- (void)answered
{
    if (!window.ownSpace) { [self show]; return; }
    /* The widgets look again at what they may read now */
    if (_shown) for (NSNumber *on in @[@NO, @YES]) [window.board setShown:on.boolValue];
    if (!window.onActiveSpace) return;
    staying = CACurrentMediaTime() + 1.2;
    [self stay];
}
/* The last window that asks for its Space gets it, so this only has to come right after the other app */
- (void)stay
{
    if (CACurrentMediaTime() > staying) return;
    if (!NSApp.active) {
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
    }
    [self performSelector:@selector(stay) withObject:nil afterDelay:0.02 inModes:@[NSRunLoopCommonModes]];
}

#pragma mark Its own Space

- (void)rememberPlace
{
    [place close];
    NSRect screen = NSScreen.screens.firstObject.frame;
    place = [[DBPlace alloc] initWithContentRect:NSMakeRect(NSMinX(screen), NSMinY(screen), 1, 1) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    place.releasedWhenClosed = NO;
    place.opaque = NO;
    place.backgroundColor = NSColor.clearColor;
    place.ignoresMouseEvents = YES;
    place.excludedFromWindowsMenu = YES;
    place.animationBehavior = NSWindowAnimationBehaviorNone;
    place.collectionBehavior = NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorFullScreenAuxiliary;
    [place orderBack:nil];
    placed = place.onActiveSpace;
}
- (void)enterSpace
{
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (![front isEqual:NSRunningApplication.currentApplication]) from = front;
    [self rememberPlace];
    if (!(window.styleMask & NSWindowStyleMaskFullScreen)) {
        [NSApp activateIgnoringOtherApps:YES];
        window.alphaValue = 0;
        [window makeKeyAndOrderFront:nil];
        [window toggleFullScreen:nil];
        [self settle:2];
        return;
    }
    /* macOS only goes to the window's Space if the app is active already */
    entering = YES;
    tries = 0;
    if (NSApp.active) [window makeKeyAndOrderFront:nil];
    else [NSApp activateIgnoringOtherApps:YES];
    [self settle:0.7];
}
- (void)applicationDidBecomeActive:(NSNotification *)note
{
    dispatch_async(dispatch_get_main_queue(), ^{ if (self->entering && !self->window.onActiveSpace) [self->window makeKeyAndOrderFront:nil]; });
}
- (void)leaveSpace:(BOOL)back
{
    _busy = YES;
    entering = NO;
    staying = 0;
    giveBack = back;
    place.leads = YES;
    if (!NSApp.active) [NSApp activateIgnoringOtherApps:YES];
    /* The full-screen Space of another app does not take the place in; that app leads back itself */
    if (placed || !from || from.terminated) [place makeKeyAndOrderFront:nil];
    else [from activateWithOptions:0];
    [self settle:2];
}
/* In case macOS does not change the Space */
- (void)settle:(double)seconds
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settled) object:nil];
    [self performSelector:@selector(settled) withObject:nil afterDelay:seconds inModes:@[NSRunLoopCommonModes]];
}
- (void)settled
{
    if (entering && !window.onActiveSpace) {
        if (tries++ < 2) {
            [NSApp activateIgnoringOtherApps:YES];
            [window makeKeyAndOrderFront:nil];
            [self settle:0.7];
            return;
        }
        giveBack = YES;
    }
    [self spaceChanged:nil];
}
- (void)spaceChanged:(NSNotification *)note
{
    if (!window.ownSpace) return;
    BOOL here = window.visible && window.onActiveSpace, was = _shown;
    if (note && here && !(window.styleMask & NSWindowStyleMaskFullScreen)) return;
    if (!here && CACurrentMediaTime() < staying) { [self enterSpace]; return; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settled) object:nil];
    _busy = entering = NO;
    _shown = here;
    [window.board setShown:here];
    if (here) {
        if (!NSApp.active) [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
        return;
    }
    if (was) window.board.barOpen = NO;
    if (giveBack && from && !from.terminated) [from activateWithOptions:0];
    giveBack = NO;
    [self rememberPlace];
}
- (NSApplicationPresentationOptions)window:(NSWindow *)w willUseFullScreenPresentationOptions:(NSApplicationPresentationOptions)options
{
    return NSApplicationPresentationFullScreen | NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar;
}
/* The first time, the window comes along with the new Space instead of growing out of the desktop */
- (NSArray<NSWindow *> *)customWindowsToEnterFullScreenForWindow:(NSWindow *)w { return @[w]; }
- (void)window:(NSWindow *)w startCustomAnimationToEnterFullScreenWithDuration:(NSTimeInterval)duration
{
    NSRect screen = w.screen.frame;
    [w setFrame:NSOffsetRect(screen, NSWidth(screen), 0) display:YES];
    w.alphaValue = 1;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = duration;
        c.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [w.animator setFrame:screen display:YES];
    }];
}
- (void)windowDidEnterFullScreen:(NSNotification *)note { window.alphaValue = 1; [self spaceChanged:nil]; }
- (void)windowDidFailToEnterFullScreen:(NSWindow *)w { w.alphaValue = 1; [self spaceChanged:nil]; }

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls
{
    for (NSURL *url in urls) {
        DBBundle *b = [url.pathExtension isEqual:@"wdgt"] ? [[DBBundle alloc] initWithPath:url.path] : nil;
        if (!b) continue;
        NSAlert *alert = [NSAlert new];
        alert.messageText = [NSString stringWithFormat:@"Do you want to install the widget “%@” and open it in Dashboard?", b.name];
        alert.informativeText = [b allows:@"AllowSystem"] ? @"This widget can run commands on your Mac. Only install it if you trust where it came from." : @"Only install widgets that you trust.";
        [alert addButtonWithTitle:@"Install"];
        [alert addButtonWithTitle:@"Cancel"];
        if (_shown) [self hide:NO];
        [NSApp activateIgnoringOtherApps:YES];
        if ([alert runModal] != NSAlertFirstButtonReturn) continue;
        NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Widgets"], *to = [folder stringByAppendingPathComponent:url.lastPathComponent];
        NSFileManager *files = NSFileManager.defaultManager;
        [files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        if ([files fileExistsAtPath:to]) [files trashItemAtURL:[NSURL fileURLWithPath:to] resultingItemURL:nil error:nil];
        NSError *error;
        if (![files copyItemAtPath:url.path toPath:to error:&error]) { [[NSAlert alertWithError:error] runModal]; continue; }
        [DBBundle rescan];
        [self show];
        [window.board reloadBar];
        [window.board openWidget:b.identifier];
    }
}
@end
