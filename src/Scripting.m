#import "Scripting.h"
#import <objc/runtime.h>
#import <EventKit/EventKit.h>
#import <Contacts/Contacts.h>
#import <CoreServices/CoreServices.h>

static NSString *json(id object) { return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] encoding:NSUTF8StringEncoding]; }
static NSString *text(id value) { return [value isKindOfClass:NSString.class] ? value : [value respondsToSelector:@selector(stringValue)] ? [value stringValue] : @""; }
static NSString *escaped(NSString *s)
{
    for (NSArray *pair in @[@[@"&", @"&amp;"], @[@"<", @"&lt;"], @[@">", @"&gt;"], @[@"\"", @"&quot;"]])
        s = [s stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]];
    return s ?: @"";
}

@implementation DBScriptObject
+ (BOOL)isSelectorExcludedFromWebScript:(SEL)selector
{
    Method own = class_getInstanceMethod(self, selector), base = class_getInstanceMethod(DBScriptObject.class, selector);
    return own == base || [NSStringFromSelector(selector) hasPrefix:@"."];
}
+ (NSString *)webScriptNameForSelector:(SEL)selector { return [NSStringFromSelector(selector) componentsSeparatedByString:@":"][0]; }
+ (BOOL)isKeyExcludedFromWebScript:(const char *)name { return YES; }
- (void)changed {}
- (void)stop {}
+ (NSDictionary *)pluginsFor:(DBBundle *)bundle
{
    return @{@"WorldClock.widgetplugin": @{@"TimeZoneInfo": @"DBTimeZones"},
             @"Calendar.widgetplugin": @{@"Calendar": @"DBCalendar"},
             @"ConverterPlugin.widgetplugin": @{@"ConverterPlugin": @"DBConverter"},
             @"Dictionary.widgetplugin": @{@"DictionaryPlugin": @"DBDictionary"},
             @"AddressBook.widgetplugin": @{@"AddressBookPlugin": @"DBAddressBook"},
             @"Translation.widgetplugin": @{@"TranslationEncoder": @"DBTranslation"}}[bundle.info[@"Plugin"] ?: @""];
}
@end

@implementation DBNative
- (NSString *)identifier { return self.widget.instance; }
- (void)note:(NSString *)message { [self.widget.log addObject:text(message)]; }
- (NSString *)preference:(NSString *)key { return [DBStore preferencesFor:self.widget.bundle.identifier][text(key)] ?: @""; }
- (void)setPreference:(NSString *)key value:(NSString *)value
{
    NSMutableDictionary *all = [DBStore preferencesFor:self.widget.bundle.identifier];
    all[text(key)] = text(value).length ? text(value) : nil;
    [DBStore setPreferences:all for:self.widget.bundle.identifier];
}
- (void)openURL:(NSString *)address
{
    NSURL *url = [NSURL URLWithString:text(address)];
    if (![@[@"http", @"https", @"mailto"] containsObject:url.scheme.lowercaseString ?: @""]) return;
    if (DBTesting) { [self note:[@"open " stringByAppendingString:address]]; return; }
    [self.widget.host dashboardShouldHide];
    [NSWorkspace.sharedWorkspace openURL:url];
}
- (void)openApplication:(NSString *)identifier
{
    NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:text(identifier)];
    if (!app) return;
    if (DBTesting) { [self note:[@"open " stringByAppendingString:identifier]]; return; }
    [self.widget.host dashboardShouldHide];
    [NSWorkspace.sharedWorkspace openApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
}
- (void)prepareTransition:(NSString *)to { [self.widget.host widgetPrepareTransition:self.widget toBack:[text(to) isEqual:@"ToBack"]]; }
- (void)performTransition { [self.widget.host widgetPerformTransition:self.widget]; }
- (void)frames { [self.widget.host widgetWantsFrames:self.widget]; }
- (void)closeBox:(double)x y:(double)y { self.widget.closeInset = NSMakePoint(x, y); [self.widget.host widgetCloseBoxMoved:self.widget]; }
- (void)resize:(double)x y:(double)y width:(double)width height:(double)height
{
    if (isnan(x) || isnan(y) || !(width > 0 && width < 4000) || !(height > 0 && height < 4000)) return;
    CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
    [self.widget.host widget:self.widget moveToScreenRect:NSMakeRect(x, top - y - height, width, height)];
}
- (void)positionOffset:(double)x y:(double)y { if (!isnan(x) && !isnan(y)) self.widget.positionOffset = NSMakePoint(x, y); }
- (void)pageLoaded { [self.widget pageLoaded]; }
- (BOOL)manages { return self.widget.bundle == DBBundle.manager; }
- (NSString *)widgetList
{
    if (!self.manages) return @"[]";
    NSArray *disabled = [DBStore.defaults arrayForKey:@"disabled"] ?: @[];
    NSMutableArray *list = [NSMutableArray array];
    for (DBBundle *b in DBBundle.all) {
        NSDate *made = [NSFileManager.defaultManager attributesOfItemAtPath:b.path error:nil].fileCreationDate;
        NSString *icon = [NSFileManager.defaultManager fileExistsAtPath:[b.path stringByAppendingPathComponent:@"Icon.png"]] ? @"Icon.png" : @"Default.png";
        [list addObject:@{@"bundleId": b.identifier, @"label": b.name, @"enabled": @(![disabled containsObject:b.identifier]), @"canDelete": @([b.path hasPrefix:NSHomeDirectory()] && ![b.path hasPrefix:NSBundle.mainBundle.bundlePath]),
                          @"iconPath": [NSURL fileURLWithPath:[b.path stringByAppendingPathComponent:icon]].absoluteString, @"installedDate": @(made.timeIntervalSince1970)}];
    }
    return json(list);
}
- (void)enableWidget:(NSString *)identifier on:(BOOL)on { if (self.manages) [self.widget.host enable:on widget:text(identifier)]; }
- (void)openWidget:(NSString *)identifier { if (self.manages) [self.widget.host openWidget:text(identifier)]; }
- (void)closeManager { if (self.manages) { DBWidget *widget = self.widget; dispatch_async(dispatch_get_main_queue(), ^{ [widget.host closeWidget:widget]; }); } }
- (void)deleteWidget:(NSString *)identifier
{
    DBBundle *b = self.manages ? [DBBundle withIdentifier:text(identifier)] : nil;
    if (!b || DBTesting || ![b.path hasPrefix:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Widgets/"]]) return;
    [self.widget.host enable:NO widget:b.identifier];
    [NSWorkspace.sharedWorkspace recycleURLs:@[[NSURL fileURLWithPath:b.path]] completionHandler:^(NSDictionary *urls, NSError *error) {
        [DBBundle rescan];
        [self.widget.host enable:YES widget:b.identifier];
        [self.widget.web.windowScriptObject callWebScriptMethod:@"__dashboardDeleted" withArguments:@[b.identifier, @(!error)]];
    }];
}
- (NSNumber *)metric { return @([[NSLocale.currentLocale objectForKey:NSLocaleUsesMetricSystem] boolValue]); }
- (NSString *)closestCity
{
    if (DBTesting) return @"Cupertino";
    return [[NSTimeZone.localTimeZone.name.lastPathComponent stringByReplacingOccurrencesOfString:@"_" withString:@" "] copy];
}
- (NSString *)separator:(NSString *)kind
{
    return [NSLocale.currentLocale objectForKey:[text(kind) isEqual:@"decimal"] ? NSLocaleDecimalSeparator : NSLocaleGroupingSeparator] ?: @"";
}
- (NSNumber *)popup:(NSString *)items x:(double)x y:(double)y
{
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    __block NSInteger chosen = -1;
    NSInteger index = 0;
    for (NSDictionary *item in [NSJSONSerialization JSONObjectWithData:[text(items) dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil]) {
        NSMenuItem *entry = item[@"separator"] ? NSMenuItem.separatorItem : [[NSMenuItem alloc] initWithTitle:item[@"title"] action:@selector(chose:) keyEquivalent:@""];
        entry.tag = index++;
        entry.enabled = [item[@"enabled"] boolValue];
        entry.target = self;
        entry.representedObject = [^(NSInteger tag) { chosen = tag; } copy];
        [menu addItem:entry];
    }
    if (DBTesting) { [self note:[@"menu " stringByAppendingString:text(items)]]; return NSProcessInfo.processInfo.environment[@"DB_PICK"] ? @0 : @(-1); }
    NSView *view = self.widget.web;
    BOOL picked = [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(x, view.isFlipped ? y : NSHeight(view.bounds) - y) inView:view];
    if (chosen < 0 && picked) chosen = menu.highlightedItem ? menu.highlightedItem.tag : -1;
    return @(chosen);
}
- (void)chose:(NSMenuItem *)item { ((void (^)(NSInteger))item.representedObject)(item.tag); }
- (NSDictionary *)run:(NSString *)command
{
    NSTask *task = [NSTask new];
    NSPipe *output = [NSPipe pipe], *errors = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[@"-c", command];
    task.currentDirectoryURL = [NSURL fileURLWithPath:self.widget.bundle.path];
    task.standardOutput = output;
    task.standardError = errors;
    if (![task launchAndReturnError:nil]) return @{@"output": @"", @"error": @"", @"status": @127};
    __block NSData *wrong;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(0, 0), ^{ wrong = [errors.fileHandleForReading readDataToEndOfFile]; });
    NSData *right = [output.fileHandleForReading readDataToEndOfFile];
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    [task waitUntilExit];
    NSString *(^string)(NSData *) = ^(NSData *data) { return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @""; };
    return @{@"output": string(right), @"error": string(wrong), @"status": @(task.terminationStatus)};
}
- (BOOL)maySystem:(NSString *)command
{
    if (DBTesting) { [self note:[@"system " stringByAppendingString:command]]; return NO; }
    return [self.widget.bundle allows:@"AllowSystem"];
}
- (NSString *)system:(NSString *)command
{
    return json([self maySystem:text(command)] ? [self run:text(command)] : @{@"output": @"", @"error": @"", @"status": @1});
}
- (void)systemLater:(NSString *)command ticket:(int)ticket
{
    if (![self maySystem:text(command)]) return;
    command = [text(command) copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSString *answer = json([self run:command]);
        dispatch_async(dispatch_get_main_queue(), ^{ [self.widget.web.windowScriptObject callWebScriptMethod:@"__dashboardFinished" withArguments:@[@(ticket), answer]]; });
    });
}
@end

@interface DBTimeZones : DBScriptObject
@end
@implementation DBTimeZones {
    NSString *shown, *shownZone;
    long shownMinute;
}
static NSTimeZone *time_zone(NSString *name) { return [NSTimeZone timeZoneWithName:text(name)] ?: NSTimeZone.localTimeZone; }
/* The clock asks for both every second, and for every picture while its hands turn */
- (NSString *)currentTimeForTimeZone:(NSString *)zone
{
    NSDate *now = NSDate.date;
    long s = ((long)floor(now.timeIntervalSince1970) + [time_zone(zone) secondsFromGMTForDate:now]) % 86400;
    return [NSString stringWithFormat:@"%02ld%02ld%02ld", s / 3600, s / 60 % 60, s % 60];
}
- (NSString *)getLocalizedTime:(NSString *)zone
{
    long minute = time(NULL) / 60;
    zone = text(zone);
    if (shown && minute == shownMinute && [zone isEqual:shownZone]) return shown;
    NSDateFormatter *f = [NSDateFormatter new];
    f.timeStyle = NSDateFormatterShortStyle;
    f.timeZone = time_zone(zone);
    shownMinute = minute;
    shownZone = [zone copy];
    return shown = [f stringFromDate:NSDate.date];
}
- (NSNumber *)getTimezoneOffsetForTimezoneName:(NSString *)zone { return @(time_zone(zone).secondsFromGMT / 60); }
/* The widget's list of cities has their offsets in summer */
- (NSNumber *)getDefaultTimeZoneOffset
{
    NSTimeZone *here = NSTimeZone.localTimeZone;
    return @((here.secondsFromGMT - here.daylightSavingTimeOffset) / 60 + (here.nextDaylightSavingTimeTransition ? 60 : 0));
}
/* The number of the city that the time zone is named after, or else of the first one in it */
- (NSString *)getDefaultGeoID
{
    NSString *zone = NSTimeZone.localTimeZone.name, *city = [zone.lastPathComponent stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    NSString *script = [NSString stringWithContentsOfFile:[self.widget.bundle.path stringByAppendingPathComponent:@"WorldClock.js"] encoding:NSUTF8StringEncoding error:nil];
    NSRegularExpression *cities = [NSRegularExpression regularExpressionWithPattern:@"city:'([^']*)'[^}]*timezone:'([^']*)'[^}]*id:\"(\\d+)\"" options:0 error:nil];
    NSString *found = @"";
    for (NSTextCheckingResult *line in script ? [cities matchesInString:script options:0 range:NSMakeRange(0, script.length)] : @[]) {
        NSString *(^part)(int) = ^(int i) { return [script substringWithRange:[line rangeAtIndex:i]]; };
        if ([part(1) isEqual:city]) return part(3);
        if (!found.length && [part(2) isEqual:zone]) found = part(3);
    }
    return found;
}
- (NSString *)getDefaultContinentName
{
    NSString *area = [NSTimeZone.localTimeZone.name componentsSeparatedByString:@"/"][0];
    NSSet *south = [NSSet setWithArray:@[@"Argentina", @"Sao_Paulo", @"Buenos_Aires", @"Bogota", @"Lima", @"Santiago", @"Caracas", @"La_Paz", @"Montevideo", @"Asuncion", @"Guayaquil", @"Cayenne", @"Paramaribo", @"Guyana"]];
    if ([area isEqual:@"America"]) return [south containsObject:NSTimeZone.localTimeZone.name.pathComponents[1]] ? @"South America" : @"North America";
    return @{@"Indian": @"Asia", @"Arctic": @"Europe", @"US": @"North America", @"Canada": @"North America"}[area] ?: area;
}
@end

@interface DBCalendar : DBScriptObject
@end
@implementation DBCalendar {
    EKEventStore *store;
    NSArray<EKEvent *> *events;
    id observer;
}
static NSCalendar *calendar(void) { return NSCalendar.currentCalendar; }
static NSDate *date(double ms) { return [NSDate dateWithTimeIntervalSince1970:ms / 1000]; }
/* Lion's plugin numbers the units from 1 to 9 */
static NSCalendarUnit calendar_unit(int n)
{
    static const NSCalendarUnit units[] = {NSCalendarUnitEra, NSCalendarUnitYear, NSCalendarUnitMonth, NSCalendarUnitDay, NSCalendarUnitHour, NSCalendarUnitMinute,
                                           NSCalendarUnitSecond, NSCalendarUnitWeekOfYear, NSCalendarUnitWeekday};
    return n >= 1 && n <= 9 ? units[n - 1] : NSCalendarUnitDay;
}
/* The widget counts days from the first day of the user's week */
static NSInteger weekday(int day) { return (((day + (int)calendar().firstWeekday - 1) % 7) + 7) % 7; }
static NSNumber *milliseconds(NSDate *d) { return @(round(d.timeIntervalSince1970 * 1000)); }
- (NSNumber *)getUnitForDate:(int)unit date:(double)ms { return @([calendar() component:calendar_unit(unit) fromDate:date(ms)]); }
- (NSString *)getUnitForDateAsString:(int)unit date:(double)ms { return [NSNumberFormatter localizedStringFromNumber:[self getUnitForDate:unit date:ms] numberStyle:NSNumberFormatterNoStyle]; }
- (NSNumber *)addDeltaForUnitToDate:(int)delta unit:(int)unit date:(double)ms { return milliseconds([calendar() dateByAddingUnit:calendar_unit(unit) value:delta toDate:date(ms) options:0]); }
- (NSNumber *)getLimitOfUnitForBiggerUnitForDate:(int)unit in:(int)bigger date:(double)ms { return @([calendar() rangeOfUnit:calendar_unit(unit) inUnit:calendar_unit(bigger) forDate:date(ms)].length); }
- (NSNumber *)firstDayOfMonthForDate:(double)ms
{
    NSDate *start = date(ms);
    [calendar() rangeOfUnit:NSCalendarUnitMonth startDate:&start interval:NULL forDate:date(ms)];
    return milliseconds([start dateByAddingTimeInterval:12 * 3600]);
}
- (NSNumber *)firstWeekday { return @(calendar().firstWeekday - 1); }
- (NSString *)localizedNarrowDayOfWeekNameForIndex:(int)day { return calendar().veryShortStandaloneWeekdaySymbols[weekday(day)]; }
- (NSString *)localizedWideDayOfWeekNameForIndex:(int)day { return calendar().standaloneWeekdaySymbols[weekday(day)]; }
- (NSString *)localizedWideMonthNameAndYearNumberForDate:(double)ms
{
    NSDateFormatter *f = [NSDateFormatter new];
    [f setLocalizedDateFormatFromTemplate:@"MMMMy"];
    return [f stringFromDate:date(ms)];
}
- (BOOL)allowed
{
    /* Full access has the value that was simply called authorized before macOS 14 */
    return !DBTesting && [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] == EKAuthorizationStatusAuthorized;
}
- (void)loadUpcomingCalEvents
{
    events = nil;
    if (DBTesting) return;
    if (!store) store = [EKEventStore new];
    if (!self.allowed) {
        static BOOL asked;
        if (asked || [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] != EKAuthorizationStatusNotDetermined) return;
        asked = YES;
        EKEventStore *asking = store;
        [self.widget.host stepAsideFor:^(void (^comeBack)(void)) {
            void (^answer)(BOOL, NSError *) = ^(BOOL granted, NSError *error) { comeBack(); };
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 140000
            if (@available(macOS 14, *)) { [asking requestFullAccessToEventsWithCompletion:answer]; return; }
#endif
            [asking requestAccessToEntityType:EKEntityTypeEvent completion:answer];
        }];
        return;
    }
    NSDate *now = NSDate.date, *end = [calendar() dateByAddingUnit:NSCalendarUnitDay value:1 toDate:[calendar() startOfDayForDate:now] options:0];
    events = [[store eventsMatchingPredicate:[store predicateForEventsWithStartDate:now endDate:end calendars:nil]] sortedArrayUsingSelector:@selector(compareStartDateWithEvent:)];
}
- (void)refresh { [self.widget.web.windowScriptObject evaluateWebScript:@"if (window.onPluginNotify) onPluginNotify();"]; }
- (NSNumber *)numUpcomingCalEvents { return @(events.count); }
- (NSString *)htmlForUpcomingCalEventAtIndex:(int)index
{
    if (index < 0 || index >= (int)events.count) return @"";
    EKEvent *event = events[index];
    NSString *head = event.isAllDay ? @"All Day" : [NSDateFormatter localizedStringFromDate:event.startDate dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
    return [NSString stringWithFormat:@"<div class=\"eventHeader\">%@</div><div class=\"eventBody\"><a href=\"javascript:openICal();\">%@</a></div>", escaped(head), escaped(event.title)];
}
- (void)startListeningForChanges
{
    if (observer || !self.allowed) return;
    observer = [NSNotificationCenter.defaultCenter addObserverForName:EKEventStoreChangedNotification object:store queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { [self refresh]; }];
}
- (void)stopListeningForChanges { [self stop]; }
- (void)stop { if (observer) [NSNotificationCenter.defaultCenter removeObserver:observer]; observer = nil; }
@end

@interface DBConverter : DBScriptObject
@end
@implementation DBConverter
- (NSString *)globalDecimalSeparator { return [NSLocale.currentLocale objectForKey:NSLocaleDecimalSeparator]; }
- (NSString *)currencySymbolForCode:(NSString *)code
{
    static NSMutableDictionary *known;
    if (!known) {
        known = [NSMutableDictionary dictionary];
        for (NSString *id in NSLocale.availableLocaleIdentifiers) {
            NSLocale *l = [NSLocale localeWithLocaleIdentifier:id];
            NSString *c = [l objectForKey:NSLocaleCurrencyCode], *s = [l objectForKey:NSLocaleCurrencySymbol];
            if (c && s && ![s isEqual:c] && (!known[c] || s.length < [known[c] length])) known[c] = s;
        }
    }
    return known[text(code)] ?: text(code);
}
- (NSString *)currencyNameForCode:(NSString *)code { return [NSLocale.currentLocale localizedStringForCurrencyCode:text(code)] ?: text(code); }
- (NSNumber *)valueForFormattedString:(NSString *)amount iso:(id)iso
{
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.lenient = YES;
    NSNumber *value = [f numberFromString:text(amount)];
    if (!value) { f.numberStyle = NSNumberFormatterScientificStyle; value = [f numberFromString:text(amount).uppercaseString]; }
    return value ?: @(NAN);
}
- (NSString *)formattedStringForValue:(double)value precision:(int)precision
{
    NSNumberFormatter *f = [NSNumberFormatter new];
    double size = fabs(value);
    if (size && (size >= 1e12 || size < 1e-6)) { f.numberStyle = NSNumberFormatterScientificStyle; f.maximumFractionDigits = 6; }
    else { f.numberStyle = NSNumberFormatterDecimalStyle; f.maximumFractionDigits = MAX(0, precision); }
    return [f stringFromNumber:@(value)];
}
- (NSString *)formattedStringForCurrencyValue:(double)value precision:(int)precision iso:(id)iso rest:(id)rest
{
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.minimumFractionDigits = 2;
    f.maximumFractionDigits = fabs(value) < 1 ? 5 : 3;
    return [f stringFromNumber:@(value)];
}
- (NSNumber *)isUserTimeFormatTwelveHours
{
    return @([[NSDateFormatter dateFormatFromTemplate:@"j" options:0 locale:NSLocale.currentLocale] containsString:@"a"]);
}
- (NSString *)currentTimeString
{
    NSString *time = [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
    return [time stringByReplacingOccurrencesOfString:@"\u202f" withString:@" "];
}
@end

/* DictionaryServices has kept these calls since 10.5 without a header */
extern CFArrayRef DCSGetActiveDictionaries(void);
extern CFStringRef DCSDictionaryGetName(DCSDictionaryRef dictionary);
extern CFStringRef DCSDictionaryGetIdentifier(DCSDictionaryRef dictionary);
extern CFArrayRef DCSCopyRecordsForSearchString(DCSDictionaryRef dictionary, CFStringRef string, CFIndex method, CFIndex limit);
extern CFStringRef DCSRecordGetHeadword(CFTypeRef record);
extern CFStringRef DCSRecordCopyData(CFTypeRef record, CFIndex style);

@interface DBDictionary : DBScriptObject
@end
@implementation DBDictionary {
    NSArray *dictionaries, *records, *words;
    NSInteger active;
}
- (NSArray *)list
{
    if (!dictionaries) {
        NSArray *all = (__bridge id)DCSGetActiveDictionaries();
        dictionaries = [all isKindOfClass:NSSet.class] ? [(NSSet *)all allObjects] : all ?: @[];
    }
    return dictionaries;
}
- (NSArray *)getActiveDictionaries
{
    NSMutableArray *names = [NSMutableArray array];
    for (id d in self.list) [names addObject:(__bridge NSString *)DCSDictionaryGetName((__bridge DCSDictionaryRef)d) ?: @"Dictionary"];
    return names;
}
- (void)setActiveDictionary:(int)index { active = index; }
- (NSString *)getSelectedDictionaryIdentifier
{
    return active >= 0 && active < (int)self.list.count ? (__bridge NSString *)DCSDictionaryGetIdentifier((__bridge DCSDictionaryRef)self.list[active]) ?: @"" : @"";
}
- (NSString *)page:(id)record
{
    NSString *page = CFBridgingRelease(DCSRecordCopyData((__bridge CFTypeRef)record, 1));
    /* The entry's page-wide style is for its own page, not for the widget it is put into */
    page = [page stringByReplacingOccurrencesOfString:@"(^|[\\s}/])body\\s*\\{" withString:@"$1#definitionViewDiv {" options:NSRegularExpressionSearch range:NSMakeRange(0, page.length)];
    page = [page stringByReplacingOccurrencesOfString:@"</style>" withString:@"</style><style type=\"text/css\">#definitionViewDiv { margin: 0 !important; padding: 0 !important; font-size: 13px !important; }</style>"];
    return page ?: @"";
}
- (NSArray *)doSearchForString:(NSString *)string
{
    records = words = @[];
    if (active < 0 || active >= (int)self.list.count || !text(string).length) return @[];
    DCSDictionaryRef d = (__bridge DCSDictionaryRef)self.list[active];
    records = CFBridgingRelease(DCSCopyRecordsForSearchString(d, (__bridge CFStringRef)text(string), 0, 20)) ?: @[];
    if (!records.count) records = CFBridgingRelease(DCSCopyRecordsForSearchString(d, (__bridge CFStringRef)text(string), 1, 20)) ?: @[];
    NSMutableArray *found = [NSMutableArray array];
    for (id r in records) [found addObject:(__bridge NSString *)DCSRecordGetHeadword((__bridge CFTypeRef)r) ?: @""];
    words = found;
    return records.count == 1 ? @[[self page:records[0]]] : @[];
}
- (NSArray *)doSearchForHeadwordAtIndex:(int)index { return index >= 0 && index < (int)records.count ? @[[self page:records[index]]] : @[]; }
- (NSArray *)currentHeadwords { return words ?: @[]; }
- (NSString *)searchStringForHeadwordAtIndex:(int)index { return index >= 0 && index < (int)words.count ? words[index] : @""; }
- (NSArray *)simpleDefsForCurrentHeadwords
{
    NSMutableArray *found = [NSMutableArray array];
    for (id r in records) {
        NSString *plain = CFBridgingRelease(DCSRecordCopyData((__bridge CFTypeRef)r, 3)) ?: @"";
        plain = [plain stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        [found addObject:escaped(plain.length > 160 ? [[plain substringToIndex:160] stringByAppendingString:@"…"] : plain)];
    }
    return found;
}
@end

@interface DBAddressBook : DBScriptObject
@end
@implementation DBAddressBook {
    CNContactStore *store;
    NSArray<CNContact *> *everyone, *found;
    NSArray<NSArray<NSString *> *> *items;
    NSInteger current;
    CNContact *card;
    NSPanel *large;
}
- (NSString *)nameOf:(CNContact *)c { return [CNContactFormatter stringFromContact:c style:CNContactFormatterStyleFullName] ?: (c.organizationName.length ? c.organizationName : @""); }
- (void)fetch
{
    if (everyone || DBTesting) { everyone = everyone ?: @[]; return; }
    if (!store) store = [CNContactStore new];
    CNAuthorizationStatus status = [CNContactStore authorizationStatusForEntityType:CNEntityTypeContacts];
    if (status == CNAuthorizationStatusNotDetermined) {
        static BOOL asked;
        CNContactStore *asking = store;
        if (!asked) [self.widget.host stepAsideFor:^(void (^comeBack)(void)) {
            [asking requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted, NSError *error) { comeBack(); }];
        }];
        asked = YES;
    }
    if (status != CNAuthorizationStatusAuthorized) return;
    CNContactFetchRequest *request = [[CNContactFetchRequest alloc] initWithKeysToFetch:@[[CNContactFormatter descriptorForRequiredKeysForStyle:CNContactFormatterStyleFullName],
        CNContactOrganizationNameKey, CNContactJobTitleKey, CNContactNicknameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactPostalAddressesKey, CNContactUrlAddressesKey, CNContactThumbnailImageDataKey, CNContactImageDataAvailableKey]];
    request.sortOrder = CNContactSortOrderUserDefault;
    NSMutableArray *all = [NSMutableArray array];
    [store enumerateContactsWithFetchRequest:request error:nil usingBlock:^(CNContact *c, BOOL *stop) { if ([self nameOf:c].length) [all addObject:c]; }];
    everyone = all;
}
- (NSInteger)search:(NSString *)string best:(BOOL)best
{
    [self fetch];
    string = text(string);
    if (!string.length) { found = everyone ?: @[]; return found.count ? 0 : -1; }
    found = [everyone ?: @[] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(CNContact *c, NSDictionary *b) {
        for (NSString *part in @[[self nameOf:c], c.nickname, c.organizationName])
            for (NSString *word in [part componentsSeparatedByString:@" "])
                if ([word rangeOfString:string options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSAnchoredSearch].length) return YES;
        return [[self nameOf:c] rangeOfString:string options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].length > 0;
    }]];
    if (!found.count) return -1;
    if (best) for (CNContact *c in found) if ([[self nameOf:c] rangeOfString:string options:NSCaseInsensitiveSearch | NSAnchoredSearch].length) return [found indexOfObject:c];
    return 0;
}
- (NSNumber *)searchForStringWithBestMatch:(NSString *)string { return @([self search:string best:YES]); }
- (NSNumber *)searchForStringWithoutBestMatch:(NSString *)string { return @([self search:string best:NO]); }
- (NSNumber *)count { return @(found.count); }
- (NSNumber *)totalCount { [self fetch]; return @(everyone.count); }
- (NSArray *)nameList { NSMutableArray *names = [NSMutableArray array]; for (CNContact *c in found) [names addObject:escaped([self nameOf:c])]; return names; }
- (NSNumber *)displayedItemIndex { return @(current); }
- (NSNumber *)indexOfItem { return @(card ? (NSInteger)[everyone indexOfObject:card] : -1); }
- (NSString *)completionStringForSearchString:(NSString *)string
{
    NSString *name = card ? [self nameOf:card] : @"";
    string = text(string);
    return string.length && [name rangeOfString:string options:NSCaseInsensitiveSearch | NSAnchoredSearch].length ? [name substringFromIndex:string.length] : @"";
}
- (void)displayCardAtIndex:(int)index
{
    NSArray *from = found.count ? found : everyone;
    current = index;
    card = index >= 0 && index < (int)from.count ? from[index] : nil;
    NSMutableArray *rows = [NSMutableArray array];
    NSString *(^label)(NSString *) = ^(NSString *l) { return l ? [CNLabeledValue localizedStringForLabel:l] : @"other"; };
    for (CNLabeledValue<CNPhoneNumber *> *v in card.phoneNumbers) [rows addObject:@[@"Phone", label(v.label), v.value.stringValue, @"large"]];
    for (CNLabeledValue<NSString *> *v in card.emailAddresses) [rows addObject:@[@"Email", label(v.label), v.value, @"mail"]];
    for (CNLabeledValue<NSString *> *v in card.urlAddresses) [rows addObject:@[@"HomePage", label(v.label), v.value, @"web"]];
    for (CNLabeledValue<CNPostalAddress *> *v in card.postalAddresses) [rows addObject:@[@"Address", label(v.label), [CNPostalAddressFormatter stringFromPostalAddress:v.value style:CNPostalAddressFormatterStyleMailingAddress], @"map"]];
    items = rows;
}
- (NSString *)displayedName { return card ? [self nameOf:card] : @""; }
- (NSString *)displayedAltName { return card.organizationName.length && ![card.organizationName isEqual:self.displayedName] ? card.organizationName : card.jobTitle ?: @""; }
- (NSString *)displayedPhoto { return card.thumbnailImageData ? [@"data:image/png;base64," stringByAppendingString:[card.thumbnailImageData base64EncodedStringWithOptions:0]] : @""; }
- (NSNumber *)displayedItemCount { return @(items.count); }
- (NSArray *)item:(int)i { return i >= 0 && i < (int)items.count ? items[i] : @[@"", @"", @"", @""]; }
- (NSString *)displayedPropertyAtIndex:(int)i { return [self item:i][0]; }
- (NSString *)displayedLabelAtIndex:(int)i { return escaped([self item:i][1]); }
- (NSString *)displayedFullLabelAtIndex:(int)i { return escaped([self item:i][1]); }
- (NSString *)displayedValueAtIndex:(int)i { return [escaped([self item:i][2]) stringByReplacingOccurrencesOfString:@"\n" withString:@"<br>"]; }
- (NSString *)displayedScriptAtIndex:(int)i { return [NSString stringWithFormat:@"AddressBookPlugin.act(%d);", i]; }
- (void)act:(int)i
{
    NSArray *item = [self item:i];
    NSString *value = item[2], *plain = [[value stringByReplacingOccurrencesOfString:@"\n" withString:@", "] stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    NSString *url = [item[3] isEqual:@"mail"] ? [@"mailto:" stringByAppendingString:plain] : [item[3] isEqual:@"map"] ? [@"https://maps.apple.com/?q=" stringByAppendingString:plain] : [value containsString:@"://"] ? value : [@"https://" stringByAppendingString:value];
    if ([item[3] isEqual:@"large"]) [self showLarge:value];
    else if (!DBTesting) { [self.widget.host dashboardShouldHide]; [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]]; }
}
- (void)showLarge:(NSString *)number
{
    [self hideLargeType];
    NSTextField *label = [NSTextField labelWithString:number];
    label.font = [NSFont boldSystemFontOfSize:120];
    label.textColor = NSColor.whiteColor;
    [label sizeToFit];
    NSScreen *screen = self.widget.web.window.screen ?: NSScreen.mainScreen;
    CGFloat scale = MIN(1, (NSWidth(screen.frame) - 160) / NSWidth(label.frame));
    label.font = [NSFont boldSystemFontOfSize:120 * scale];
    [label sizeToFit];
    NSRect frame = NSInsetRect(label.frame, -40, -20);
    large = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    large.releasedWhenClosed = NO;
    large.opaque = NO;
    large.backgroundColor = NSColor.clearColor;
    large.level = self.widget.web.window.level + 1;
    NSView *back = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];
    back.wantsLayer = YES;
    back.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.6].CGColor;
    back.layer.cornerRadius = 24;
    label.frameOrigin = NSMakePoint(40, 20);
    [back addSubview:label];
    large.contentView = back;
    [large setFrameOrigin:NSMakePoint(NSMidX(screen.frame) - NSWidth(frame) / 2, NSMidY(screen.frame) - NSHeight(frame) / 2)];
    [large orderFront:nil];
    [self performSelector:@selector(hideLargeType) withObject:nil afterDelay:8];
}
- (void)hideLargeType { [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideLargeType) object:nil]; [large close]; large = nil; }
- (void)stop { [self hideLargeType]; }
@end

@interface DBTranslation : DBScriptObject
@end
@implementation DBTranslation
- (NSInteger)lines:(NSString *)string font:(NSString *)font size:(double)size width:(double)width
{
    NSFont *f = [NSFont fontWithName:text(font) size:size] ?: [NSFont systemFontOfSize:MAX(size, 1)];
    CGFloat one = NSHeight([@"X" boundingRectWithSize:NSMakeSize(1e4, 1e4) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: f}]);
    CGFloat all = NSHeight([text(string) boundingRectWithSize:NSMakeSize(width, 1e6) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{NSFontAttributeName: f}]);
    return MAX(1, lround(all / one));
}
- (void)beep { if (!DBTesting) NSBeep(); }
- (NSArray *)userLanguagesByPreference
{
    NSMutableArray *codes = [NSMutableArray array];
    for (NSString *language in [NSLocale.preferredLanguages arrayByAddingObjectsFromArray:@[@"en", @"fr", @"de", @"es", @"it", @"ja"]]) {
        NSString *name = [self localizedNameForLanguage:[language componentsSeparatedByString:@"-"][0]];
        if (![codes containsObject:name]) [codes addObject:name];
    }
    return codes;
}
- (NSString *)localizedNameForLanguage:(NSString *)code { return [NSLocale.currentLocale localizedStringForLanguageCode:text(code)] ?: text(code); }
- (NSString *)encodedStringForString:(NSString *)string encoding:(NSString *)encoding
{
    return [text(string) stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet] ?: @"";
}
- (NSNumber *)linesNeededToFitText:(NSString *)string font:(NSString *)font size:(double)size width:(double)width { return @([self lines:string font:font size:size width:width]); }
- (NSString *)textTrimmedToFitLineCount:(NSString *)string font:(NSString *)font size:(double)size width:(double)width lines:(int)lines
{
    NSUInteger low = 0, high = text(string).length;
    while (low < high) {
        NSUInteger middle = (low + high + 1) / 2;
        if ([self lines:[text(string) substringToIndex:middle] font:font size:size width:width] <= lines) low = middle; else high = middle - 1;
    }
    return [text(string) substringToIndex:low];
}
@end
