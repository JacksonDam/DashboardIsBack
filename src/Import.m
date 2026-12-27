#import "Import.h"
#import "Archive.h"
#import <sys/stat.h>
#import <sys/time.h>

@implementation DBImporter {
    NSString *root;
    NSMutableArray<NSArray *> *later;
    BOOL cancelled, others, damaged, full;
}

static NSString *const DOCK = @"System/Library/CoreServices/Dock.app/Contents/Resources";
static NSFileManager *files(void) { return NSFileManager.defaultManager; }
static BOOL is_folder(NSString *path) { BOOL folder = NO; return [files() fileExistsAtPath:path isDirectory:&folder] && folder; }

+ (NSString *)folder
{
    NSString *test = NSProcessInfo.processInfo.environment[@"DB_FILES"];
    NSString *imported = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Dashboard/Mac OS X"];
    NSString *inside = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Mac OS X"];
    return test ?: !is_folder(imported) && is_folder(inside) ? inside : imported;
}
+ (NSString *)dock { return [self.folder stringByAppendingPathComponent:DOCK]; }
+ (BOOL)ready
{
    NSString *folder = self.folder;
    return is_folder([folder stringByAppendingPathComponent:@"Library/Widgets"]) && is_folder([folder stringByAppendingPathComponent:@"System/Library/WidgetResources"]);
}

/* What the Dashboard needs from the system */
static BOOL wanted(const char *path)
{
    static const char *const folders[] = {"Library/Widgets/", "System/Library/WidgetResources/", "System/Library/CoreServices/Dock.app/Contents/Resources/Widgets.wdgt/"};
    static const char dock[] = "System/Library/CoreServices/Dock.app/Contents/Resources/";
    for (int i = 0; i < 3; i++) if (!strncmp(path, folders[i], strlen(folders[i]))) return YES;
    if (strncmp(path, dock, sizeof dock - 1)) return NO;
    const char *end = strrchr(path, '.');
    return end && (!strcmp(end, ".png") || !strcmp(end, ".tif") || !strcmp(end, ".tiff") || !strcmp(end, ".pdf"));
}
- (void)cancel { cancelled = YES; }

/* Links and the dates of folders come last: nothing can be written through a link, and nothing changes a folder any more */
- (void)save:(NSString *)path kind:(DBKind)kind mode:(int)mode modified:(double)modified contents:(NSData *)contents
{
    if ([path.pathComponents containsObject:@".."]) return;
    NSString *to = [root stringByAppendingPathComponent:path];
    if (kind != DBRegular) @synchronized (later) { [later addObject:@[to, kind == DBLink ? contents : @(modified)]]; }
    if (kind == DBFolder) { [files() createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil]; return; }
    NSString *folder = to.stringByDeletingLastPathComponent;
    if (!is_folder(folder)) [files() createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    if (kind == DBLink) return;
    if (![contents writeToFile:to atomically:NO]) { full = YES; return; }
    chmod(to.fileSystemRepresentation, (mode & 0755) | 0600);
    [self date:to to:modified];
}
- (void)date:(NSString *)path to:(double)modified { utimes(path.fileSystemRepresentation, (struct timeval[]){{modified, 0}, {modified, 0}}); }
- (void)finish
{
    for (NSArray *entry in later) {
        if ([entry[1] isKindOfClass:NSNumber.class]) continue;
        NSString *target = [[NSString alloc] initWithData:entry[1] encoding:NSUTF8StringEncoding];
        if (target) [files() createSymbolicLinkAtPath:entry[0] withDestinationPath:target error:nil];
    }
    for (NSArray *entry in later) if ([entry[1] isKindOfClass:NSNumber.class]) [self date:entry[0] to:[entry[1] doubleValue]];
    [later removeAllObjects];
}

/* The first pass reads the packages that should hold the Dashboard, the second one all of them */
- (BOOL)useful:(NSString *)name
{
    name = name.lowercaseString;
    return [name hasSuffix:@".pkg"] && (others || [name hasPrefix:@"installmacosx"] || [name hasPrefix:@"essentials"] || [name hasPrefix:@"additionalessentials"]);
}
- (void)read:(DBData *)data called:(NSString *)name depth:(int)depth
{
    if (!data || depth > 4 || cancelled) return;
    NSArray *entries = DBEntries(data);
    if (!entries) { damaged = YES; return; }
    NSMutableArray<DBEntry *> *inside = [NSMutableArray array];
    for (DBEntry *entry in entries) if ([entry.name isEqual:@"Payload"] || [entry.name isEqual:@"InstallESD.dmg"] || [self useful:entry.name]) [inside addObject:entry];
    dispatch_apply(inside.count, DISPATCH_APPLY_AUTO, ^(size_t i) {
        DBEntry *entry = inside[i];
        if (![entry.name isEqual:@"Payload"]) { [self read:entry.data called:entry.name depth:depth + 1]; return; }
        self->_progress([NSString stringWithFormat:@"Reading %@…", name]);
        BOOL whole = DBUnpack(entry.data, ^{ return (BOOL)(self->cancelled || self->full); }, ^(const char *path) { return wanted(path); },
                              ^(NSString *path, DBKind kind, int mode, double modified, NSData *contents) { [self save:path kind:kind mode:mode modified:modified contents:contents]; });
        if (!whole) self->damaged = YES;
    });
}
- (void)readFile:(NSString *)path { [self read:DBOpenFile(path) called:path.lastPathComponent depth:0]; }

- (void)readFolder:(NSString *)source
{
    if (is_folder([source stringByAppendingPathComponent:@"Library/Widgets"]) && is_folder([source stringByAppendingPathComponent:@"System/Library/WidgetResources"])) {
        _progress(@"Copying the widgets…");
        for (NSString *path in @[@"Library/Widgets", @"System/Library/WidgetResources", DOCK]) {
            NSString *to = [root stringByAppendingPathComponent:path];
            [files() createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            [files() copyItemAtPath:[source stringByAppendingPathComponent:path] toPath:to error:nil];
        }
        return;
    }
    NSString *image = [source stringByAppendingPathComponent:@"Contents/SharedSupport/InstallESD.dmg"];
    if ([files() fileExistsAtPath:image]) { [self readFile:image]; return; }
    for (NSString *place in @[@"Packages", @""]) {
        NSString *packages = [source stringByAppendingPathComponent:place];
        for (NSString *name in [files() contentsOfDirectoryAtPath:packages error:nil])
            if ([self useful:name]) [self readFile:[packages stringByAppendingPathComponent:name]];
    }
}

- (BOOL)importFrom:(NSString *)source to:(NSString *)folder error:(NSString **)error
{
    if (!_progress) _progress = ^(NSString *step) {};
    NSString *work = [folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Import in progress"];
    [files() removeItemAtPath:work error:nil];
    root = [work stringByAppendingPathComponent:@"root"];
    later = [NSMutableArray array];
    if (![files() createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil]) { *error = @"The files could not be saved on this Mac."; return NO; }
    NSInteger widgets = 0;
    BOOL good = NO;
    for (int pass = 0; pass < 2 && !good && !cancelled && !full; pass++) {
        others = pass;
        damaged = NO;
        is_folder(source) ? [self readFolder:source] : [self readFile:source];
        [self finish];
        widgets = 0;
        for (NSString *name in [files() contentsOfDirectoryAtPath:[root stringByAppendingPathComponent:@"Library/Widgets"] error:nil])
            widgets += [files() fileExistsAtPath:[root stringByAppendingFormat:@"/Library/Widgets/%@/Info.plist", name]];
        good = !cancelled && !full && !damaged && widgets > 3 && is_folder([root stringByAppendingPathComponent:@"System/Library/WidgetResources"]) && [files() fileExistsAtPath:[root stringByAppendingPathComponent:[DOCK stringByAppendingPathComponent:@"pirelli.png"]]];
        if (damaged) break;
    }
    if (good) {
        [files() removeItemAtPath:folder error:nil];
        good = [files() moveItemAtPath:root toPath:folder error:nil];
        if (!good) *error = @"The files could not be saved on this Mac.";
    } else *error = cancelled ? @"" : full ? @"The files could not be saved. Is there enough free space?" : damaged ? @"This is not Lion’s installer, or it did not download completely." : widgets ? @"Only some of the Dashboard’s files were found there." : @"No Dashboard was found there.";
    [files() removeItemAtPath:work error:nil];
    return good;
}
@end
