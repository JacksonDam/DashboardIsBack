#import "Widget.h"
#import "Import.h"
#import "Scripting.h"
#import <CoreText/CoreText.h>

BOOL DBTesting;

@interface WebPreferences (Private)
- (void)setWebSecurityEnabled:(BOOL)on;
- (void)setAllowUniversalAccessFromFileURLs:(BOOL)on;
- (void)setAllowFileAccessFromFileURLs:(BOOL)on;
- (void)setLocalStorageEnabled:(BOOL)on;
- (void)setDeveloperExtrasEnabled:(BOOL)on;
@end

/* Settings that are gone when a test ends */
@interface DBMemory : NSUserDefaults
@end
@implementation DBMemory { NSMutableDictionary *all; }
- (id)objectForKey:(NSString *)key { return all[key]; }
- (void)setObject:(id)value forKey:(NSString *)key { if (!all) all = [NSMutableDictionary dictionary]; all[key] = value; }
- (void)removeObjectForKey:(NSString *)key { [all removeObjectForKey:key]; }
- (NSArray *)arrayForKey:(NSString *)key { return all[key]; }
- (NSDictionary *)dictionaryForKey:(NSString *)key { return all[key]; }
- (BOOL)boolForKey:(NSString *)key { return [all[key] boolValue]; }
- (void)setBool:(BOOL)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
@end

@implementation DBStore
+ (NSUserDefaults *)defaults
{
    static NSUserDefaults *defaults;
    if (!defaults) defaults = DBTesting ? [DBMemory new] : NSUserDefaults.standardUserDefaults;
    return defaults;
}
+ (NSMutableDictionary *)testing
{
    static NSMutableDictionary *all;
    if (!all) all = [NSMutableDictionary dictionary];
    return all;
}
+ (NSMutableDictionary *)preferencesFor:(NSString *)widget
{
    NSDictionary *found = DBTesting ? self.testing[widget] : [self.defaults dictionaryForKey:[@"widget-" stringByAppendingString:widget]];
    return [NSMutableDictionary dictionaryWithDictionary:found ?: @{}];
}
+ (void)setPreferences:(NSDictionary *)preferences for:(NSString *)widget
{
    if (DBTesting) self.testing[widget] = [preferences copy];
    else [self.defaults setObject:preferences forKey:[@"widget-" stringByAppendingString:widget]];
}
@end

static NSString *resources(void) { return NSBundle.mainBundle.resourcePath; }
static NSString *apple(NSString *path) { return [DBImporter.folder stringByAppendingPathComponent:path]; }

@implementation DBBundle { NSImage *icon; }
- (instancetype)initWithPath:(NSString *)path
{
    if (!(self = [super init])) return nil;
    _bundle = [NSBundle bundleWithPath:path];
    _path = path;
    _info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
    _identifier = _info[@"CFBundleIdentifier"];
    if (!_identifier || !_info[@"MainHTML"]) return nil;
    NSString *file = path.lastPathComponent.stringByDeletingPathExtension;
    NSDictionary *local = _bundle.localizedInfoDictionary;
    _name = local[@"CFBundleDisplayName"] ?: local[@"CFBundleName"] ?: file;
    _closeInset = NSMakePoint([_info[@"CloseBoxInsetX"] doubleValue], [_info[@"CloseBoxInsetY"] doubleValue]);
    return self;
}
/* Unpacked right away and not when it is drawn */
static NSBitmapImageRep *unpacked(NSString *path)
{
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) return nil;
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately: @YES});
    NSBitmapImageRep *rep = image ? [[NSBitmapImageRep alloc] initWithCGImage:image] : nil;
    CGImageRelease(image);
    CFRelease(source);
    return rep;
}
- (NSImage *)picture:(NSString *)name
{
    NSString *path = [_path stringByAppendingPathComponent:name];
    NSBitmapImageRep *small = unpacked([path stringByAppendingString:@".png"]), *large = unpacked([path stringByAppendingString:@"@2x.png"]);
    if (!small) return nil;
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(small.pixelsWide, small.pixelsHigh)];
    for (NSBitmapImageRep *rep in large ? @[small, large] : @[small]) { rep.size = image.size; [image addRepresentation:rep]; }
    return image;
}
- (NSImage *)icon { return icon = icon ?: [self picture:@"Icon"] ?: [self defaultImage]; }
+ (void)readIcons
{
    NSArray<DBBundle *> *widgets = [self.all arrayByAddingObject:self.manager];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (DBBundle *widget in widgets) {
            NSImage *image = [widget picture:@"Icon"] ?: widget.defaultImage;
            dispatch_async(dispatch_get_main_queue(), ^{ if (!widget->icon) widget->icon = image; });
        }
    });
}
- (NSImage *)defaultImage { return [self picture:_info[@"DefaultImage"] ?: @"Default"]; }
- (NSSize)size
{
    NSSize size = NSMakeSize([_info[@"Width"] doubleValue], [_info[@"Height"] doubleValue]);
    return size.width > 0 && size.height > 0 ? size : self.defaultImage.size;
}
- (BOOL)allows:(NSString *)key { return [_info[key] boolValue] || [_info[@"AllowFullAccess"] boolValue]; }

static NSArray *all;
+ (void)rescan { all = nil; }
+ (DBBundle *)manager
{
    static DBBundle *manager;
    return manager = manager ?: [[DBBundle alloc] initWithPath:[DBImporter.dock stringByAppendingPathComponent:@"Widgets.wdgt"]];
}
+ (NSArray<DBBundle *> *)all
{
    if (all) return all;
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    for (NSString *folder in @[apple(@"Library/Widgets"), [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Widgets"]])
        for (NSString *item in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
            if ([item.pathExtension isEqual:@"wdgt"]) {
                DBBundle *b = [[DBBundle alloc] initWithPath:[folder stringByAppendingPathComponent:item]];
                if (b) found[b.identifier] = b;
            }
    return all = [found.allValues sortedArrayUsingComparator:^(DBBundle *a, DBBundle *b) { return [a.name localizedStandardCompare:b.name]; }];
}
+ (DBBundle *)withIdentifier:(NSString *)identifier
{
    for (DBBundle *b in self.all) if ([b.identifier isEqual:identifier]) return b;
    return [self.manager.identifier isEqual:identifier] ? self.manager : nil;
}
@end

/* Lion's files that are elsewhere now: shared widget resources are among the imported files, and a widget's translated files in its language folder */
static NSString *stand_in(NSURL *url)
{
    static NSString *const system = @"/System/Library/WidgetResources/";
    NSString *path = url.path;
    NSFileManager *files = NSFileManager.defaultManager;
    if ([path hasPrefix:system]) {
        NSString *rest = [path substringFromIndex:system.length];
        NSString *ours = [resources() stringByAppendingPathComponent:[@"Parsers" stringByAppendingPathComponent:rest.lastPathComponent]];
        if ([rest hasPrefix:@".parsers/"] && [files fileExistsAtPath:ours]) return ours;
        return [apple(@"System/Library/WidgetResources") stringByAppendingPathComponent:rest];
    }
    NSRange widget = [path rangeOfString:@".wdgt/"];
    if (!widget.length) return nil;
    NSString *root = [path substringToIndex:NSMaxRange(widget) - 1], *rest = [path substringFromIndex:NSMaxRange(widget)];
    NSString *parser = [rest isEqual:@"parser.js"] ? [NSBundle bundleWithPath:root].infoDictionary[@"Parser"] : nil;
    if (parser) {
        NSString *ours = [resources() stringByAppendingPathComponent:[@"Parsers" stringByAppendingPathComponent:parser.lastPathComponent]];
        if ([files fileExistsAtPath:ours]) return ours;
    }
    if ([files fileExistsAtPath:path]) return nil;
    if ([path containsString:@"@2x."]) {
        NSString *small = [path stringByReplacingOccurrencesOfString:@"@2x." withString:@"."];
        return [files fileExistsAtPath:small] ? small : nil;
    }
    NSBundle *bundle = [NSBundle bundleWithPath:root];
    for (NSString *language in [[NSBundle preferredLocalizationsFromArray:bundle.localizations] arrayByAddingObjectsFromArray:@[@"English", @"en"]]) {
        NSString *file = [root stringByAppendingFormat:@"/%@.lproj/%@", language, rest];
        if ([files fileExistsAtPath:file]) return file;
    }
    return nil;
}

/* A const could be declared twice, and changed without an error */
static NSData *as_in_2011(NSData *script)
{
    static NSRegularExpression *constants;
    if (!constants) constants = [NSRegularExpression regularExpressionWithPattern:@"(^|[;{}\\s])const(\\s+[A-Za-z_$])" options:0 error:nil];
    NSString *text = [[NSString alloc] initWithData:script encoding:NSUTF8StringEncoding];
    if (!text) return script;
    return [[constants stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1var$2"] dataUsingEncoding:NSUTF8StringEncoding];
}

@interface DBFiles : NSURLProtocol
@end
@implementation DBFiles
+ (BOOL)canInitWithRequest:(NSURLRequest *)request
{
    NSURL *url = request.URL;
    return url.isFileURL && (stand_in(url) || ([url.pathExtension isEqual:@"js"] && [url.path containsString:@".wdgt/"] && [NSFileManager.defaultManager fileExistsAtPath:url.path]));
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading
{
    NSString *file = stand_in(self.request.URL) ?: self.request.URL.path;
    NSData *data = [NSData dataWithContentsOfFile:file];
    if ([file.pathExtension isEqual:@"js"] && data) data = as_in_2011(data);
    if (!data) { [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]]; return; }
    NSString *type = @{@"js": @"text/javascript", @"css": @"text/css", @"png": @"image/png", @"html": @"text/html", @"gif": @"image/gif", @"jpg": @"image/jpeg"}[file.pathExtension] ?: @"application/octet-stream";
    [self.client URLProtocol:self didReceiveResponse:[[NSURLResponse alloc] initWithURL:self.request.URL MIMEType:type expectedContentLength:data.length textEncodingName:nil] cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

@interface DBWidget () <WebUIDelegate, WebFrameLoadDelegate, WebResourceLoadDelegate, WebPolicyDelegate>
@end

@implementation DBWidget {
    DBNative *native;
    NSMutableDictionary<NSString *, DBScriptObject *> *plugins;
}

- (instancetype)initWithBundle:(DBBundle *)bundle instance:(NSString *)instance
{
    self = [super init];
    _bundle = bundle;
    _instance = instance;
    _closeInset = bundle.closeInset;
    if (DBTesting) _log = [NSMutableArray array];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ [NSURLProtocol registerClass:DBFiles.class]; });
    native = [DBNative new];
    native.widget = self;
    plugins = [NSMutableDictionary dictionary];
    [[DBScriptObject pluginsFor:bundle] enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *class, BOOL *stop) {
        DBScriptObject *plugin = [NSClassFromString(class) new];
        plugin.widget = self;
        self->plugins[name] = plugin;
    }];
    for (NSString *font in bundle.info[@"Fonts"])
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:[bundle.path stringByAppendingPathComponent:font]], kCTFontManagerScopeProcess, NULL);

    NSSize size = bundle.size;
    _web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) frameName:nil groupName:nil];
    WebPreferences *p = [[WebPreferences alloc] initWithIdentifier:@"dashboard"];
    p.autosaves = NO;
    p.javaScriptEnabled = YES;
    p.javaScriptCanOpenWindowsAutomatically = NO;
    p.plugInsEnabled = NO;
    p.cacheModel = WebCacheModelDocumentViewer;
    p.defaultTextEncodingName = @"utf-8";
    if ([p respondsToSelector:@selector(setAllowUniversalAccessFromFileURLs:)]) [p setAllowUniversalAccessFromFileURLs:YES];
    if ([p respondsToSelector:@selector(setWebSecurityEnabled:)]) [p setWebSecurityEnabled:NO]; /* willSendRequest decides what a widget may load */
    if ([p respondsToSelector:@selector(setAllowFileAccessFromFileURLs:)]) [p setAllowFileAccessFromFileURLs:YES];
    if ([p respondsToSelector:@selector(setLocalStorageEnabled:)]) [p setLocalStorageEnabled:NO];
    _web.preferences = p;
    _web.drawsBackground = NO;
    _web.UIDelegate = self;
    _web.frameLoadDelegate = self;
    _web.resourceLoadDelegate = self;
    _web.policyDelegate = self;
    _web.shouldUpdateWhileOffscreen = YES;
    _web.mainFrame.frameView.allowsScrolling = NO;
    return self;
}

- (void)load
{
    NSURL *page = [NSURL fileURLWithPath:[_bundle.path stringByAppendingPathComponent:_bundle.info[@"MainHTML"]]];
    [_web.mainFrame loadRequest:[NSURLRequest requestWithURL:page]];
}

- (NSURLRequest *)webView:(WebView *)view resource:(id)identifier willSendRequest:(NSURLRequest *)request redirectResponse:(NSURLResponse *)response fromDataSource:(WebDataSource *)source
{
    NSURL *url = request.URL;
    if (url.isFileURL) {
        if (stand_in(url)) return request;
        NSString *path = url.path;
        BOOL own = [path hasPrefix:_bundle.path] || [path hasPrefix:resources()] || [path hasPrefix:DBImporter.folder];
        return own || [_bundle allows:@"AllowFileAccessOutsideOfWidget"] || [self mayRead:path] ? request : nil;
    }
    if ([url.scheme hasPrefix:@"http"] && ![_bundle allows:@"AllowNetworkAccess"]) { [_log addObject:[@"no network access: " stringByAppendingString:url.absoluteString]]; return nil; }
    return request;
}

- (void)webView:(WebView *)view didClearWindowObject:(WebScriptObject *)window forFrame:(WebFrame *)frame
{
    if (frame != view.mainFrame) return;
    [window setValue:native forKey:@"__dashboard"];
    static NSString *script;
    if (!script) script = [NSString stringWithContentsOfFile:[resources() stringByAppendingPathComponent:@"dashboard.js"] encoding:NSUTF8StringEncoding error:nil];
    [window evaluateWebScript:script];
    [plugins enumerateKeysAndObjectsUsingBlock:^(NSString *name, DBScriptObject *plugin, BOOL *stop) { [window setValue:plugin forKey:name]; }];
}

- (void)webView:(WebView *)view didFinishLoadForFrame:(WebFrame *)frame
{
    if (frame == view.mainFrame) [self pageLoaded];
}
- (void)pageLoaded
{
    if (_loaded) return;
    _loaded = YES;
    [_web.windowScriptObject evaluateWebScript:@"__dashboardLoaded()"];
    if (_shown) [self call:@"onshow"];
    if (_whenLoaded) _whenLoaded();
    _whenLoaded = nil;
}

- (BOOL)mayRead:(NSString *)path
{
    if ([_bundle.identifier isEqual:@"com.apple.widget.addressbook"]) return YES;
    [_log addObject:[@"no file access: " stringByAppendingString:path]];
    return NO;
}
- (void)webView:(WebView *)view resource:(id)identifier didFailLoadingWithError:(NSError *)error fromDataSource:(WebDataSource *)source { [_log addObject:[NSString stringWithFormat:@"failed %@ %ld", error.userInfo[NSURLErrorFailingURLStringErrorKey], (long)error.code]]; }
- (id)webView:(WebView *)view identifierForInitialRequest:(NSURLRequest *)request fromDataSource:(WebDataSource *)source { if (DBTesting && !_pending) _pending = [NSMutableSet set]; [_pending addObject:request.URL.absoluteString ?: @""]; return request.URL.absoluteString; }
- (void)webView:(WebView *)view resource:(id)identifier didFinishLoadingFromDataSource:(WebDataSource *)source { if (identifier) [_pending removeObject:identifier]; }
- (void)webView:(WebView *)view didFailProvisionalLoadWithError:(NSError *)error forFrame:(WebFrame *)frame { [_log addObject:error.description]; }

- (void)webView:(WebView *)view decidePolicyForNavigationAction:(NSDictionary *)action request:(NSURLRequest *)request frame:(WebFrame *)frame decisionListener:(id<WebPolicyDecisionListener>)listener
{
    if (frame == view.mainFrame && _loaded) {
        [listener ignore];
        if ([request.URL.scheme hasPrefix:@"http"]) [native openURL:request.URL.absoluteString];
    } else [listener use];
}

- (void)webView:(WebView *)view runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(WebFrame *)frame { [_log addObject:[@"alert: " stringByAppendingString:message ?: @""]]; }
- (void)webView:(WebView *)view addMessageToConsole:(NSDictionary *)message
{
    [_log addObject:[NSString stringWithFormat:@"%@ (%@:%@)", message[@"message"], [message[@"sourceURL"] lastPathComponent], message[@"lineNumber"]]];
}
- (void)webView:(WebView *)view addMessageToConsole:(NSDictionary *)message withSource:(NSString *)source { [self webView:view addMessageToConsole:message]; }

- (NSArray *)webView:(WebView *)view contextMenuItemsForElement:(NSDictionary *)element defaultMenuItems:(NSArray *)items
{
    DOMNode *node = element[WebElementDOMNodeKey];
    BOOL text = [element[WebElementIsSelectedKey] boolValue] || [node isKindOfClass:DOMHTMLInputElement.class] || [node isKindOfClass:DOMHTMLTextAreaElement.class];
    if (!text) return @[];
    return [items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSMenuItem *item, NSDictionary *b) {
        return item.tag == WebMenuItemTagCopy || item.tag == WebMenuItemTagCut || item.tag == WebMenuItemTagPaste;
    }]];
}
- (NSUInteger)webView:(WebView *)view dragSourceActionMaskForPoint:(NSPoint)point { return WebDragSourceActionSelection; }
- (void)webView:(WebView *)view setFrame:(NSRect)frame { [_host widget:self moveToScreenRect:frame]; }
- (NSRect)webViewFrame:(WebView *)view
{
    return view.window ? [view.window convertRectToScreen:[view convertRect:view.bounds toView:nil]] : view.frame;
}
- (BOOL)webViewIsResizable:(WebView *)view { return YES; }

- (void)setShown:(BOOL)shown
{
    if (shown == _shown) return;
    _shown = shown;
    if (_loaded) [self call:shown ? @"onshow" : @"onhide"];
}

- (void)call:(NSString *)handler
{
    [_web.windowScriptObject callWebScriptMethod:@"__dashboardCall" withArguments:@[handler]];
}

- (void)remove
{
    if (_loaded) { [self setShown:NO]; [self call:@"onremove"]; }
    [_web stopLoading:nil];
    for (DBScriptObject *plugin in plugins.allValues) [plugin stop];
    [_web close];
    [_web removeFromSuperview];
}

- (BOOL)isControlAt:(NSPoint)point
{
    id answer = [_web.windowScriptObject callWebScriptMethod:@"__dashboardIsControl" withArguments:@[@(point.x), @(NSHeight(_web.bounds) - point.y)]];
    return [answer respondsToSelector:@selector(boolValue)] && [answer boolValue];
}

- (NSBitmapImageRep *)picture
{
    NSBitmapImageRep *rep = [_web bitmapImageRepForCachingDisplayInRect:_web.bounds];
    if (rep) [_web cacheDisplayInRect:_web.bounds toBitmapImageRep:rep];
    return rep;
}
@end
