#import "Archive.h"
#import <compression.h>
#import <bzlib.h>
#import <zlib.h>
#import <sys/stat.h>

/* Lion's installer is a disk image with a file system, that holds a package, that holds another disk image, whose packages
   hold compressed archives. All their numbers are big-endian and come from a file that could be damaged, so every one is
   checked before it is used: number() is 0 outside of the data, and read: refuses what lies outside of its bytes. */
enum { LARGEST = 64 << 20 };

static uint64_t number(NSData *data, uint64_t at, int bytes)
{
    if (at > data.length || (uint64_t)bytes > data.length - at) return 0;
    const uint8_t *p = (const uint8_t *)data.bytes + at;
    uint64_t n = 0;
    while (bytes--) n = n << 8 | *p++;
    return n;
}

@implementation DBData
- (instancetype)initWithSize:(uint64_t)size { self = [super init]; _size = size; return self; }
- (BOOL)read:(void *)to at:(uint64_t)at length:(uint64_t)length { return NO; }
- (BOOL)holds:(uint64_t)length at:(uint64_t)at { return at <= _size && length <= _size - at; }
- (NSData *)dataAt:(uint64_t)at length:(uint64_t)length
{
    if (length > LARGEST || ![self holds:length at:at]) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:length];
    return data && [self read:data.mutableBytes at:at length:length] ? data : nil;
}
@end

@interface DBFile : DBData
@end
@implementation DBFile { int file; }
- (instancetype)initWithPath:(NSString *)path
{
    int opened = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat about;
    if (opened < 0 || fstat(opened, &about) || !S_ISREG(about.st_mode)) { if (opened >= 0) close(opened); return nil; }
    self = [super initWithSize:about.st_size];
    file = opened;
    return self;
}
- (void)dealloc { close(file); }
- (BOOL)read:(void *)to at:(uint64_t)at length:(uint64_t)length
{
    if (![self holds:length at:at]) return NO;
    while (length) {
        ssize_t got = pread(file, to, MIN(length, 1 << 30), at);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return NO;
        to = (char *)to + got;
        at += got;
        length -= got;
    }
    return YES;
}
@end

/* A file in pieces */
typedef struct { uint64_t from, length; } DBRun;
@interface DBPieces : DBData
@end
@implementation DBPieces { DBData *whole; NSData *runs; }
- (instancetype)initIn:(DBData *)data runs:(NSData *)list size:(uint64_t)size
{
    uint64_t sum = 0;
    const DBRun *run = list.bytes;
    for (NSUInteger i = 0; i < list.length / sizeof(DBRun); i++) {
        if (![data holds:run[i].length at:run[i].from]) return nil;
        sum += run[i].length;
    }
    if (sum < size) return nil;
    self = [super initWithSize:size];
    whole = data;
    runs = list;
    return self;
}
- (BOOL)read:(void *)to at:(uint64_t)at length:(uint64_t)length
{
    if (![self holds:length at:at]) return NO;
    const DBRun *run = runs.bytes;
    for (NSUInteger i = 0; length && i < runs.length / sizeof(DBRun); i++) {
        if (at >= run[i].length) { at -= run[i].length; continue; }
        uint64_t part = MIN(length, run[i].length - at);
        if (![whole read:to at:run[i].from + at length:part]) return NO;
        to = (char *)to + part;
        length -= part;
        at = 0;
    }
    return !length;
}
@end

#pragma mark Disk images

enum { ZEROES = 0, STORED = 1, UNUSED = 2, ZLIB = 0x80000005, BZIP2 = 0x80000006, LZFSE = 0x80000007, LZMA = 0x80000008 };
typedef struct { uint64_t start, length, from, packed; uint32_t kind; } DBChunk;
static int by_start(const void *a, const void *b)
{
    uint64_t x = ((const DBChunk *)a)->start, y = ((const DBChunk *)b)->start;
    return x < y ? -1 : x > y;
}

static BOOL expand(uint32_t kind, NSData *packed, void *to, uint64_t length)
{
    if (!packed) return NO;
    uLongf made = length;
    unsigned small = (unsigned)length;
    switch (kind) {
    case ZLIB: return uncompress(to, &made, packed.bytes, packed.length) == Z_OK && made == length;
    case BZIP2: return BZ2_bzBuffToBuffDecompress(to, &small, (char *)packed.bytes, (unsigned)packed.length, 0, 0) == BZ_OK && small == length;
    case LZFSE: case LZMA: return compression_decode_buffer(to, length, packed.bytes, packed.length, NULL, kind == LZFSE ? COMPRESSION_LZFSE : COMPRESSION_LZMA) == length;
    }
    return NO;
}

@interface DBImage : DBData
@property (readonly) NSArray<NSNumber *> *parts;
@end
@implementation DBImage {
    DBData *file;
    NSData *chunks;
    NSCache *expanded;
}
+ (DBImage *)in:(DBData *)file
{
    NSData *end = file.size < 512 ? nil : [file dataAt:file.size - 512 length:512];
    if (number(end, 0, 4) != 'koly') return nil;
    uint64_t base = number(end, 24, 8);
    NSData *text = [file dataAt:number(end, 216, 8) length:number(end, 224, 8)];
    NSDictionary *list = text ? [NSPropertyListSerialization propertyListWithData:text options:0 format:NULL error:nil] : nil;
    list = [list isKindOfClass:NSDictionary.class] ? list[@"resource-fork"] : nil;
    NSArray *tables = [list isKindOfClass:NSDictionary.class] ? list[@"blkx"] : nil;
    if (![tables isKindOfClass:NSArray.class]) return nil;
    NSMutableData *found = [NSMutableData data];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSDictionary *entry in tables) {
        NSData *table = [entry isKindOfClass:NSDictionary.class] ? entry[@"Data"] : nil;
        if (![table isKindOfClass:NSData.class] || number(table, 0, 4) != 'mish') continue;
        uint64_t first = number(table, 8, 8), offset = number(table, 24, 8), count = number(table, 200, 4);
        if (first >> 50 || count > table.length / 40) return nil;
        [parts addObject:@(first * 512)];
        for (uint64_t i = 0, at = 204; i < count; i++, at += 40) {
            uint64_t start = number(table, at + 8, 8), sectors = number(table, at + 16, 8);
            DBChunk chunk = {0, sectors * 512, base + offset + number(table, at + 24, 8), number(table, at + 32, 8), (uint32_t)number(table, at, 4)};
            if (chunk.kind == 0xffffffff || chunk.kind == 0x7ffffffe || !sectors) continue;
            if (start >> 50 || sectors >> 50) return nil;
            chunk.start = (first + start) * 512;
            BOOL empty = chunk.kind == ZEROES || chunk.kind == UNUSED;
            if (!empty && (![file holds:chunk.packed at:chunk.from] || (chunk.kind == STORED ? chunk.packed < chunk.length : chunk.packed > LARGEST || chunk.length > LARGEST))) return nil;
            [found appendBytes:&chunk length:sizeof chunk];
        }
    }
    /* In order and without holes */
    qsort(found.mutableBytes, found.length / sizeof(DBChunk), sizeof(DBChunk), by_start);
    NSMutableData *all = [NSMutableData data];
    uint64_t size = 0;
    for (NSUInteger i = 0; i < found.length / sizeof(DBChunk); i++) {
        DBChunk chunk = ((const DBChunk *)found.bytes)[i];
        if (chunk.start < size) return nil;
        if (chunk.start > size) [all appendBytes:&(DBChunk){size, chunk.start - size, 0, 0, ZEROES} length:sizeof chunk];
        [all appendBytes:&chunk length:sizeof chunk];
        size = chunk.start + chunk.length;
    }
    if (!size) return nil;
    DBImage *image = [[DBImage alloc] initWithSize:size];
    image->file = file;
    image->chunks = all;
    image->expanded = [NSCache new];
    image->expanded.totalCostLimit = 48 << 20;
    image->_parts = parts;
    return image;
}
- (BOOL)read:(void *)to at:(uint64_t)at length:(uint64_t)length
{
    if (![self holds:length at:at]) return NO;
    if (!length) return YES;
    const DBChunk *all = chunks.bytes;
    NSUInteger low = 0, high = chunks.length / sizeof(DBChunk);
    while (high - low > 1) { NSUInteger middle = (low + high) / 2; if (all[middle].start <= at) low = middle; else high = middle; }
    NSUInteger last = low;
    while (all[last].start + all[last].length < at + length) last++;
    __block BOOL good = YES;
    void (^one)(size_t) = ^(size_t i) {
        DBChunk chunk = all[low + i];
        uint64_t from = MAX(at, chunk.start), end = MIN(at + length, chunk.start + chunk.length);
        char *place = (char *)to + (from - at);
        if (chunk.kind == ZEROES || chunk.kind == UNUSED) { memset(place, 0, end - from); return; }
        if (chunk.kind == STORED) { if (![self->file read:place at:chunk.from + from - chunk.start length:end - from]) good = NO; return; }
        @autoreleasepool {
            NSData *plain = [self->expanded objectForKey:@(low + i)];
            if (!plain) {
                NSData *packed = [self->file dataAt:chunk.from length:chunk.packed];
                if (end - from == chunk.length) { if (!expand(chunk.kind, packed, place, chunk.length)) good = NO; return; }
                NSMutableData *made = [NSMutableData dataWithLength:chunk.length];
                if (!expand(chunk.kind, packed, made.mutableBytes, chunk.length)) { good = NO; return; }
                [self->expanded setObject:plain = made forKey:@(low + i) cost:chunk.length];
            }
            memcpy(place, (const char *)plain.bytes + (from - chunk.start), end - from);
        }
    };
    if (last == low) one(0);
    else dispatch_apply(last - low + 1, DISPATCH_APPLY_AUTO, one);
    return good;
}
@end

#pragma mark HFS+

@implementation DBEntry
- (instancetype)initWithName:(NSString *)name data:(DBData *)data { self = [super init]; _name = name; _data = data; return self; }
@end

/* The records of a B-tree in their order */
static void leaves(DBData *tree, void (^record)(NSData *node, uint64_t key, uint64_t body))
{
    NSData *head = [tree dataAt:0 length:512];
    uint64_t node = number(head, 24, 4), size = number(head, 32, 2), left = number(head, 36, 4);
    for (; size >= 512 && node && left; left--) @autoreleasepool {
        NSData *data = [tree dataAt:node * size length:size];
        if (!data || number(data, 8, 1) != 0xff) return;
        uint64_t count = number(data, 10, 2);
        for (uint64_t i = 0; i < count && 2 * (i + 1) < size; i++) {
            uint64_t key = number(data, size - 2 * (i + 1), 2);
            record(data, key, (key + 2 + number(data, key, 2) + 1) & ~1ULL);
        }
        node = number(data, 0, 4);
    }
}
static void add_runs(NSMutableData *runs, NSData *data, uint64_t at, uint64_t start, uint64_t block)
{
    for (int i = 0; i < 8; i++) {
        DBRun run = {start + number(data, at + i * 8, 4) * block, number(data, at + i * 8 + 4, 4) * block};
        if (run.length) [runs appendBytes:&run length:sizeof run];
    }
}
static NSArray<DBEntry *> *volume(DBData *disk, uint64_t start)
{
    NSData *head = [disk dataAt:start + 1024 length:512];
    uint64_t block = number(head, 40, 4);
    if ((number(head, 0, 2) != 0x482b && number(head, 0, 2) != 0x4858) || !block || block > 1 << 20) return nil;
    /* Later pieces of files in more than 8 pieces, by the number of the file */
    NSMutableDictionary<NSNumber *, NSMutableData *> *more = [NSMutableDictionary dictionary];
    DBData *(^file)(NSData *, uint64_t, NSNumber *) = ^DBData *(NSData *data, uint64_t at, NSNumber *id) {
        NSMutableData *runs = [NSMutableData data];
        add_runs(runs, data, at + 16, start, block);
        if (more[id]) [runs appendData:more[id]];
        return [[DBPieces alloc] initIn:disk runs:runs size:number(data, at, 8)];
    };
    leaves(file(head, 192, @3), ^(NSData *node, uint64_t key, uint64_t body) {
        if (number(node, key + 2, 1)) return;
        NSNumber *id = @(number(node, key + 4, 4));
        add_runs(more[id] = more[id] ?: [NSMutableData data], node, body, start, block);
    });
    NSMutableArray *found = [NSMutableArray array];
    leaves(file(head, 272, @4), ^(NSData *node, uint64_t key, uint64_t body) {
        uint64_t length = number(node, key + 6, 2) * 2;
        if (number(node, body, 2) != 2 || length > 510 || key + 8 + length > node.length) return;
        NSString *name = [[NSString alloc] initWithBytes:(const char *)node.bytes + key + 8 length:length encoding:NSUTF16BigEndianStringEncoding];
        DBData *data = name && number(node, body + 88, 8) ? file(node, body + 88, @(number(node, body + 8, 4))) : nil;
        if (data) [found addObject:[[DBEntry alloc] initWithName:name data:data]];
    });
    return found;
}

#pragma mark Packages

static NSArray<DBEntry *> *package(DBData *file)
{
    NSData *head = [file dataAt:0 length:MIN(file.size, 28)];
    if (number(head, 0, 4) != 'xar!') return nil;
    uint64_t start = number(head, 4, 2), packed = number(head, 8, 8);
    uLongf size = number(head, 16, 8);
    NSData *list = size > LARGEST ? nil : [file dataAt:start length:packed];
    NSMutableData *text = list ? [NSMutableData dataWithLength:size] : nil;
    if (!text || uncompress(text.mutableBytes, &size, list.bytes, list.length) != Z_OK) return nil;
    NSXMLDocument *names = [[NSXMLDocument alloc] initWithData:text options:NSXMLNodeLoadExternalEntitiesNever error:nil];
    NSMutableArray *found = [NSMutableArray array];
    for (NSXMLElement *entry in [names nodesForXPath:@"//file[data]" error:nil]) {
        NSXMLElement *data = [entry elementsForName:@"data"].firstObject;
        unsigned long long (^value)(NSString *) = ^(NSString *name) { return strtoull([data elementsForName:name].firstObject.stringValue.UTF8String ?: "0", NULL, 10); };
        NSString *style = [[data elementsForName:@"encoding"].firstObject attributeForName:@"style"].stringValue;
        if (style && ![style isEqual:@"application/octet-stream"]) continue;
        DBRun run = {start + packed + value(@"offset"), value(@"length")};
        DBData *bytes = [[DBPieces alloc] initIn:file runs:[NSData dataWithBytes:&run length:sizeof run] size:run.length];
        NSString *name = [entry elementsForName:@"name"].firstObject.stringValue;
        if (bytes && name) [found addObject:[[DBEntry alloc] initWithName:name data:bytes]];
    }
    return found;
}

DBData *DBOpenFile(NSString *path) { return [[DBFile alloc] initWithPath:path]; }
NSArray<DBEntry *> *DBEntries(DBData *data)
{
    NSArray *inside = package(data);
    if (inside) return inside;
    DBImage *image = [DBImage in:data];
    for (NSNumber *start in image.parts) if ((inside = volume(image, start.unsignedLongLongValue))) return inside;
    return nil;
}

#pragma mark The archive in a package

/* The bytes of a gzip stream, or of an archive that is not compressed. Its next piece is read meanwhile */
enum { PIECE = 4 << 20, ROOM = 1 << 20 };
@interface DBStream : NSObject
@end
@implementation DBStream {
    DBData *data;
    compression_stream stream;
    NSMutableData *input, *next, *output;
    dispatch_group_t reading;
    uint64_t from, ahead;
    size_t ready, taken;
    uLong sum;
    BOOL failed, ended, stored;
    const uint8_t *now;
}
- (instancetype)initWithData:(DBData *)source
{
    self = [super init];
    data = source;
    NSData *head = [data dataAt:0 length:MIN(data.size, 4096)];
    stored = number(head, 0, 6) == 0x303730373037;
    if (!stored && number(head, 0, 3) != 0x1f8b08) return nil;
    /* Optional parts: more fields, a name, a comment and a checksum */
    uint64_t flags = number(head, 3, 1);
    if (stored) flags = 0;
    from = stored ? 0 : 10;
    if (flags & 4) from += 2 + number(head, 10, 1) + (number(head, 11, 1) << 8);
    if (flags & 8) while (number(head, from++, 1)) {}
    if (flags & 16) while (number(head, from++, 1)) {}
    if (flags & 2) from += 2;
    if (from + 8 > data.size || compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_OK) return nil;
    stream.src_size = 0;
    input = [NSMutableData dataWithLength:PIECE];
    next = [NSMutableData dataWithLength:PIECE];
    output = [NSMutableData dataWithLength:ROOM];
    reading = dispatch_group_create();
    sum = crc32(0, NULL, 0);
    [self readAhead];
    return self;
}
- (void)dealloc
{
    if (!reading) return;
    dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
    compression_stream_destroy(&stream);
}
- (void)readAhead
{
    ahead = MIN(PIECE, data.size - from);
    void *to = next.mutableBytes;
    uint64_t at = from, length = ahead;
    DBData *source = data;
    BOOL *wrong = &failed;
    from += ahead;
    if (length) dispatch_group_async(reading, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ if (![source read:to at:at length:length]) *wrong = YES; });
}
- (BOOL)fill
{
    ready = taken = 0;
    while (!ready && !ended) {
        BOOL last = !ahead;
        if (!stream.src_size && !last) {
            dispatch_group_wait(reading, DISPATCH_TIME_FOREVER);
            if (failed) return NO;
            NSMutableData *old = input;
            input = next;
            next = old;
            stream.src_ptr = input.bytes;
            stream.src_size = ahead;
            [self readAhead];
        }
        if (stored) {
            now = stream.src_ptr;
            ready = stream.src_size;
            stream.src_size = 0;
            return ready > 0;
        }
        now = stream.dst_ptr = output.mutableBytes;
        stream.dst_size = ROOM;
        compression_status status = compression_stream_process(&stream, ahead ? 0 : COMPRESSION_STREAM_FINALIZE);
        if (status == COMPRESSION_STATUS_ERROR) return NO;
        ended = status == COMPRESSION_STATUS_END;
        ready = ROOM - stream.dst_size;
        if (last && !ready && !ended) return NO;
    }
    sum = crc32(sum, output.bytes, (uInt)ready);
    return ready > 0;
}
- (BOOL)take:(void *)to length:(uint64_t)length
{
    while (length) {
        if (taken == ready && ![self fill]) return NO;
        size_t part = MIN(length, ready - taken);
        if (to) { memcpy(to, now + taken, part); to = (char *)to + part; }
        taken += part;
        length -= part;
    }
    return YES;
}
/* Whether everything was there and is what was once packed */
- (BOOL)finish
{
    if (stored) return YES;
    while ([self fill]) {}
    NSData *end = [data dataAt:data.size - 8 length:4];
    return ended && end && CFSwapInt32LittleToHost(*(const uint32_t *)end.bytes) == sum;
}
@end

static uint64_t octal(const char *digits, int count)
{
    uint64_t n = 0;
    while (count-- && *digits >= '0' && *digits <= '7') n = n * 8 + *digits++ - '0';
    return n;
}
BOOL DBUnpack(DBData *payload, BOOL (^stop)(void), BOOL (^wanted)(const char *path), void (^file)(NSString *path, DBKind kind, int mode, double modified, NSData *contents))
{
    DBStream *stream = [[DBStream alloc] initWithData:payload];
    char head[76], name[4096];
    while (stream && !stop() && [stream take:head length:sizeof head]) @autoreleasepool {
        uint64_t mode = octal(head + 18, 6), modified = octal(head + 48, 11), length = octal(head + 59, 6), size = octal(head + 65, 11);
        if (memcmp(head, "070707", 6) || !length || length > sizeof name || ![stream take:name length:length]) return NO;
        name[length - 1] = 0;
        if (!strcmp(name, "TRAILER!!!")) return [stream finish];
        const char *path = strncmp(name, "./", 2) ? name : name + 2;
        BOOL folder = S_ISDIR(mode), link = S_ISLNK(mode);
        if (!(folder || link || S_ISREG(mode)) || !wanted(path)) { if (![stream take:NULL length:size]) return NO; continue; }
        NSString *place = [NSString stringWithUTF8String:path];
        NSMutableData *contents = size > LARGEST ? nil : [NSMutableData dataWithLength:size];
        if (!place || !contents || ![stream take:contents.mutableBytes length:size]) return NO;
        file(place, folder ? DBFolder : link ? DBLink : DBRegular, mode & 0777, modified, contents);
    }
    return NO;
}
