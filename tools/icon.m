// Draws the app's own icon: clang -fobjc-arc -framework Cocoa icon.m -o icon && ./icon FOLDER.iconset
#import <Cocoa/Cocoa.h>
static NSColor *grey(CGFloat w) { return [NSColor colorWithWhite:w alpha:1]; }
static void shape(NSBezierPath *path, NSColor *top, NSColor *bottom) { [[[NSGradient alloc] initWithStartingColor:bottom endingColor:top] drawInBezierPath:path angle:90]; }
static NSBezierPath *disc(CGFloat r) { return [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(512 - r, 512 - r, 2 * r, 2 * r)]; }
static void icon(void)
{
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [NSShadow new];
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.35]; shadow.shadowBlurRadius = 22; shadow.shadowOffset = NSMakeSize(0, -10);
    [shadow set];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(100, 100, 824, 824) xRadius:186 yRadius:186];
    [grey(0.2) setFill]; [plate fill];
    [NSGraphicsContext restoreGraphicsState];
    shape(plate, [NSColor colorWithRed:0.22 green:0.50 blue:0.78 alpha:1], [NSColor colorWithRed:0.05 green:0.16 blue:0.36 alpha:1]);
    shape(disc(330), grey(0.98), grey(0.62));
    shape(disc(300), grey(0.10), grey(0.24));
    for (int i = 0; i <= 20; i++) {
        BOOL big = i % 5 == 0;
        double a = (225 - i * 13.5) * M_PI / 180, from = big ? 205 : 232, to = 268;
        NSBezierPath *tick = [NSBezierPath bezierPath];
        [tick moveToPoint:NSMakePoint(512 + cos(a) * from, 512 + sin(a) * from)];
        [tick lineToPoint:NSMakePoint(512 + cos(a) * to, 512 + sin(a) * to)];
        tick.lineWidth = big ? 20 : 9; tick.lineCapStyle = NSLineCapStyleRound;
        [(i > 15 ? [NSColor colorWithRed:1 green:0.42 blue:0.25 alpha:1] : grey(0.95)) setStroke]; [tick stroke];
    }
    double a = 52 * M_PI / 180;
    NSBezierPath *needle = [NSBezierPath bezierPath];
    [needle moveToPoint:NSMakePoint(512 + cos(a) * 235, 512 + sin(a) * 235)];
    [needle lineToPoint:NSMakePoint(512 + cos(a + 1.57) * 21, 512 + sin(a + 1.57) * 21)];
    [needle lineToPoint:NSMakePoint(512 - cos(a) * 80, 512 - sin(a) * 80)];
    [needle lineToPoint:NSMakePoint(512 + cos(a - 1.57) * 21, 512 + sin(a - 1.57) * 21)];
    [needle closePath];
    [[NSColor colorWithRed:1 green:0.42 blue:0.25 alpha:1] setFill]; [needle fill];
    shape(disc(44), grey(0.95), grey(0.55));
}
int main(int argc, char **argv)
{
    @autoreleasepool {
        NSString *folder = @(argv[1]);
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSNumber *size in @[@16, @32, @128, @256, @512]) for (int scale = 1; scale <= 2; scale++) {
            int px = size.intValue * scale;
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            NSAffineTransform *t = [NSAffineTransform transform]; [t scaleBy:px / 1024.0]; [t concat];
            icon();
            [NSGraphicsContext restoreGraphicsState];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[folder stringByAppendingFormat:@"/icon_%@x%@%@.png", size, size, scale == 2 ? @"@2x" : @""] atomically:YES];
        }
    }
    return 0;
}
