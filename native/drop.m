// Photos dragged in from Finder, or from an app that only promises its files, such as Photos.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <stdatomic.h>

#define SEP @"\x1f"
static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
static NSArray<NSString *> *split(NSString *s) { return s.length ? [s componentsSeparatedByString:SEP] : @[]; }

static BOOL welcome, over;
static uint64_t at, fell;               // x << 32 | y from the top left
static NSString *waiting, *borrowed;    // what was dropped, and the folder promised files were written to
static NSObject *lock;
__attribute__((constructor)) static void ready(void) { lock = [NSObject new]; }

static uint64_t place(NSView *v, id<NSDraggingInfo> d) {
    NSPoint p = [v convertPoint:d.draggingLocation fromView:nil];
    double y = v.isFlipped ? p.y : v.bounds.size.height - p.y;
    return (uint64_t)fmax(p.x, 0) << 32 | (uint64_t)fmax(y, 0);
}
static NSDictionary *only_files(void) { return @{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }; }
static NSDragOperation hover(NSView *v, id<NSDraggingInfo> d) {
    BOOL ok = welcome && ([d.draggingPasteboard canReadObjectForClasses:@[ NSURL.class ] options:only_files()] || [d.draggingPasteboard canReadObjectForClasses:@[ NSFilePromiseReceiver.class ] options:nil]);
    over = ok; at = place(v, d);
    return ok ? NSDragOperationCopy : NSDragOperationNone;
}
static BOOL drop(NSView *v, id<NSDraggingInfo> d) {
    if (hover(v, d) == NSDragOperationNone) return NO;
    over = NO;
    uint64_t where = at;
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *u in [d.draggingPasteboard readObjectsForClasses:@[ NSURL.class ] options:only_files()]) if (u.path) [paths addObject:u.path];
    if (paths.count) { @synchronized(lock) { fell = where; waiting = [paths componentsJoinedByString:SEP]; } return YES; }
    NSArray<NSFilePromiseReceiver *> *promises = [d.draggingPasteboard readObjectsForClasses:@[ NSFilePromiseReceiver.class ] options:nil];
    if (!promises.count) return NO;
    NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"gr-drop-" stringByAppendingString:NSUUID.UUID.UUIDString]] isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSOperationQueue *q = [NSOperationQueue new]; q.maxConcurrentOperationCount = 1;
    __block NSUInteger left = 0;
    for (NSFilePromiseReceiver *r in promises) left += MAX(r.fileTypes.count, 1);
    for (NSFilePromiseReceiver *r in promises)
        [r receivePromisedFilesAtDestination:dir options:@{} operationQueue:q reader:^(NSURL *u, NSError *e) { // one at a time
            if (e) NSLog(@"gr: a promised file did not come: %@", e.localizedDescription); else if (u.path) [paths addObject:u.path];
            if (--left == 0) @synchronized(lock) { fell = where; borrowed = dir.path; waiting = paths.count ? [paths componentsJoinedByString:SEP] : @"/nothing arrived"; }
        }];
    return YES;
}

// The toolkit's own view has no idea of files, so it is taught.
static void teach(NSView *v) {
    Class c = object_getClass(v);
    IMP move = imp_implementationWithBlock(^NSDragOperation(NSView *me, id<NSDraggingInfo> d) { return hover(me, d); });
    class_replaceMethod(c, @selector(draggingEntered:), move, "Q@:@");
    class_replaceMethod(c, @selector(draggingUpdated:), move, "Q@:@");
    IMP gone = imp_implementationWithBlock(^(NSView *me, id<NSDraggingInfo> d) { over = NO; });
    class_replaceMethod(c, @selector(draggingExited:), gone, "v@:@");
    class_replaceMethod(c, @selector(draggingEnded:), gone, "v@:@");
    class_replaceMethod(c, @selector(prepareForDragOperation:), imp_implementationWithBlock(^BOOL(NSView *me, id<NSDraggingInfo> d) { return YES; }), "B@:@");
    class_replaceMethod(c, @selector(performDragOperation:), imp_implementationWithBlock(^BOOL(NSView *me, id<NSDraggingInfo> d) { return drop(me, d); }), "B@:@");
    [v registerForDraggedTypes:[@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSFilePromiseReceiver.readableDraggedTypes]];
}
static NSWindow *stage(void) { for (NSWindow *w in NSApp.windows) if (w.isVisible && !w.sheetParent && ![w isKindOfClass:NSPanel.class] && w.styleMask & NSWindowStyleMaskResizable) return w; return nil; }

// Every turn: whether files may be dropped now. Answers 1 << 63 | x << 32 | y while some are held over the window.
uint64_t lab_drag(int32_t ok) {
    static NSView *taught;
    if (!taught) { NSView *v = stage().contentView; if (v) { teach(v); taught = v; } }
    welcome = ok != 0;
    return over && welcome ? 1ull << 63 | at : 0;
}
static uint64_t give(NSString *s, uint8_t *out, size_t cap) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!d || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length); return d.length;
}
uint64_t lab_drop_size(void) { @synchronized(lock) { return [waiting lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; } }
uint64_t lab_drop_at(void) { return fell; }
uint64_t lab_drop_take(uint8_t *out, size_t cap) { @synchronized(lock) { uint64_t n = give(waiting, out, cap); waiting = nil; return n; } }

// ---------------------------------------------------------------- Copying
static _Atomic int working, enough; static _Atomic uint64_t copied; static NSString *result, *trouble;

static BOOL same(NSFileManager *fm, NSString *a, NSString *b) {
    NSDictionary *x = [fm attributesOfItemAtPath:a error:nil], *y = [fm attributesOfItemAtPath:b error:nil];
    return x && y && x.fileSize == y.fileSize && [fm contentsEqualAtPath:a andPath:b];
}
// Copies files into a folder, keeping a RAW and its JPEG under one name. A photo that is already in the library, by name and contents, is
// not copied again; another photo with a taken name gets a number. Answers through lab_bring_take: + copied, = already here, ! failed.
void lab_bring(const uint8_t *f, size_t fn, const uint8_t *k, size_t kn, const uint8_t *t, size_t tn) {
    NSArray *files = split(str(f, fn)), *known = split(str(k, kn)); NSString *dir = str(t, tn);
    NSString *lent; @synchronized(lock) { lent = borrowed; borrowed = nil; result = nil; trouble = nil; }
    working = 1; copied = 0; enough = 0;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool {
        NSFileManager *fm = [NSFileManager new];
        NSMutableArray *out = [NSMutableArray new];
        NSString *(^key)(NSString *) = ^(NSString *p) { return p.lastPathComponent.stringByDeletingPathExtension.lowercaseString; };
        NSMutableDictionary<NSString *, NSMutableArray *> *have = [NSMutableDictionary new];
        for (NSString *p in known) { if (!have[key(p)]) have[key(p)] = [NSMutableArray new]; [have[key(p)] addObject:p]; }
        NSError *e = nil;
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&e];
        NSMutableOrderedSet *shots = [NSMutableOrderedSet new]; NSMutableDictionary<NSString *, NSMutableArray *> *of = [NSMutableDictionary new];
        for (NSString *p in files) { NSString *s = p.stringByDeletingPathExtension.lowercaseString; [shots addObject:s]; if (!of[s]) of[s] = [NSMutableArray new]; [of[s] addObject:p]; }
        for (NSString *s in shots) {
            if (enough) break;
            NSMutableArray *todo = [NSMutableArray new];
            for (NSString *p in of[s]) {
                NSString *found = nil;
                for (NSString *h in have[key(p)]) { NSString *twin = [h.stringByDeletingPathExtension stringByAppendingPathExtension:p.pathExtension]; if (same(fm, p, h)) found = h; else if (same(fm, p, twin)) found = twin; if (found) break; }
                if (found) { [out addObject:[@"=" stringByAppendingString:found]]; copied++; } else [todo addObject:p];
            }
            if (!todo.count) continue;
            NSString *base = [todo[0] lastPathComponent].stringByDeletingPathExtension, *name = base;
            NSMutableSet *taken = [NSMutableSet new];
            for (NSString *x in [fm contentsOfDirectoryAtPath:dir error:nil]) if (![x hasPrefix:@"."]) [taken addObject:x.stringByDeletingPathExtension.lowercaseString];
            for (int n = 2; [taken containsObject:name.lowercaseString]; n++) name = [NSString stringWithFormat:@"%@ %d", base, n];
            for (NSString *p in todo) {
                NSString *to = [dir stringByAppendingPathComponent:[name stringByAppendingPathExtension:p.pathExtension]], *half = [dir stringByAppendingPathComponent:[@".adding-" stringByAppendingString:NSUUID.UUID.UUIDString]];
                NSError *bad = nil;
                // Under its name only once it is whole.
                BOOL ok = [fm copyItemAtPath:p toPath:half error:&bad] && [fm moveItemAtPath:half toPath:to error:&bad];
                if (!ok) {
                    [fm removeItemAtPath:half error:nil];
                    NSError *deep = bad.userInfo[NSUnderlyingErrorKey];
                    NSString *why = bad.code == NSFileWriteOutOfSpaceError || deep.code == ENOSPC ? @"the disk is full" : bad.code == NSFileReadNoPermissionError || deep.code == EPERM || deep.code == EACCES ? @"macOS didn't allow it" : @"it couldn't be read";
                    @synchronized(lock) { trouble = why; }
                }
                // As the disk spells it: accents may be stored differently.
                [out addObject:[(ok ? @"+" : @"!") stringByAppendingString:@(to.fileSystemRepresentation)]]; copied++;
            }
        }
        if (lent) [fm removeItemAtPath:lent error:nil];
        @synchronized(lock) { result = out.count ? [out componentsJoinedByString:SEP] : SEP; } // stopped before the first
        working = 0;
    } });
}
void lab_bring_stop(void) { enough = 1; } // what is being copied is finished first
uint64_t lab_bring_done(void) { return copied; }
uint64_t lab_bring_size(void) { if (working) return 0; @synchronized(lock) { return [result lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; } }
uint64_t lab_bring_take(uint8_t *out, size_t cap) { @synchronized(lock) { uint64_t n = give(result, out, cap); result = nil; return n; } }
uint64_t lab_bring_why(uint8_t *out, size_t cap) { @synchronized(lock) { return give(trouble ?: @"", out, cap); } }

// ---------------------------------------------------------------- For the walk
@interface GRPretendDrag : NSObject { @public NSPasteboard *board; NSPoint where; } @end
@implementation GRPretendDrag
- (NSPasteboard *)draggingPasteboard { return board; }
- (NSPoint)draggingLocation { return where; }
@end
// Files held over the window (0), dropped (1) or taken away again (2), through the same methods macOS calls.
void lab_test_drag(int32_t kind, const uint8_t *p, size_t n, float x, float y) {
    static GRPretendDrag *d;
    if (!d) { d = [GRPretendDrag new]; d->board = [NSPasteboard pasteboardWithUniqueName]; }
    NSMutableArray *urls = [NSMutableArray new];
    for (NSString *s in split(str(p, n))) [urls addObject:[NSURL fileURLWithPath:s]];
    if (urls.count) { [d->board clearContents]; [d->board writeObjects:urls]; }
    NSView *v = stage().contentView; id<NSDraggingInfo> info = (id)d;
    d->where = [v convertPoint:NSMakePoint(x, v.isFlipped ? y : v.bounds.size.height - y) toView:nil];
    if (kind == 2) [v draggingExited:info]; else if ([v draggingUpdated:info] != NSDragOperationNone && kind == 1) [v performDragOperation:info];
}
