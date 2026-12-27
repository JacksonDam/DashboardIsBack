#import <Foundation/Foundation.h>

/* Bytes that lie somewhere inside a file: read in place, never unpacked to the disk */
@interface DBData : NSObject
@property (readonly) uint64_t size;
- (BOOL)read:(void *)to at:(uint64_t)at length:(uint64_t)length;
@end

@interface DBEntry : NSObject
@property (readonly) NSString *name;
@property (readonly) DBData *data;
@end

DBData *DBOpenFile(NSString *path);
/* The files in a disk image or in a package, or nil if it is neither */
NSArray<DBEntry *> *DBEntries(DBData *data);
/* Goes through the compressed archive in a package and calls file for everything that is wanted.
   NO: it is damaged, or stop said so */
typedef NS_ENUM(int, DBKind) { DBFolder, DBRegular, DBLink };
BOOL DBUnpack(DBData *payload, BOOL (^stop)(void), BOOL (^wanted)(const char *path), void (^file)(NSString *path, DBKind kind, int mode, double modified, NSData *contents));
