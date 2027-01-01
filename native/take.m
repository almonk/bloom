// Where photos can be imported from besides a camera on a cable: folders, memory cards and the Photos app.
// Everything is asked for, done in the background and collected by polling. Lines are split by 0x1e and their fields by 0x1f.
#import <AppKit/AppKit.h>
#import <DiskArbitration/DiskArbitration.h>
#import <ImageIO/ImageIO.h>
#import <Photos/Photos.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdatomic.h>

uint32_t gr_slot(void); // shim.m's requests, so a preview is waited for in the same way wherever it comes from
void gr_slot_end(uint32_t slot, int32_t ok);

static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
static NSString *line(NSArray *fields) { return [fields componentsJoinedByString:@"\x1f"]; }
static uint64_t give(NSString *s, uint8_t *out, size_t cap) {
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    if (!d || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length); return d.length;
}
static uint64_t length(NSString *s) { return [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; }
static NSString *clean(NSString *s) { return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "]; }

static NSObject *lock;
static NSString *found, *fetched;
static NSMutableDictionary<NSNumber *, NSString *> *names; // what a photo from the Photos app turned out to be called, by request
static dispatch_queue_t looking, fetching;
static NSOperationQueue *drawing;
static _Atomic uint32_t newest, drawn; static _Atomic uint64_t count; static _Atomic int halt;
__attribute__((constructor)) static void ready(void) {
    lock = [NSObject new]; names = [NSMutableDictionary new];
    looking = dispatch_queue_create("gr.look", DISPATCH_QUEUE_SERIAL); fetching = dispatch_queue_create("gr.fetch", DISPATCH_QUEUE_SERIAL);
    drawing = [NSOperationQueue new]; drawing.maxConcurrentOperationCount = 4; drawing.qualityOfService = NSQualityOfServiceUserInitiated;
}

// ---------------------------------------------------------------- Folders
static NSSet *opens(void) { static NSSet *s; if (!s) s = [NSSet setWithArray:@[ @"jpg", @"jpeg", @"dng", @"raf", @"cr2", @"heic", @"png", @"tif", @"tiff" ]]; return s; }

// The first column: disks, a line, then the usual places.
static NSArray *places(void) {
    NSMutableArray *out = [NSMutableArray new];
    NSArray *keys = @[ NSURLVolumeLocalizedNameKey, NSURLVolumeIsBrowsableKey ];
    for (NSURL *u in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:keys options:NSVolumeEnumerationSkipHiddenVolumes]) {
        NSDictionary *v = [u resourceValuesForKeys:keys error:nil];
        if ([v[NSURLVolumeIsBrowsableKey] boolValue]) [out addObject:line(@[ @"D", u.path, clean(v[NSURLVolumeLocalizedNameKey] ?: u.lastPathComponent), @"disk" ])];
    }
    [out addObject:line(@[ @"-", @"", @"", @"" ])];
    NSString *home = NSProcessInfo.processInfo.environment[@"HOME"] ?: NSHomeDirectory();
    for (NSString *n in @[ @"Desktop", @"", @"Documents", @"Downloads", @"Pictures" ])
        [out addObject:line(@[ @"D", n.length ? [home stringByAppendingPathComponent:n] : home, n.length ? n : clean(home.lastPathComponent), n.length ? @"folder" : @"home" ])];
    return out;
}
static NSArray *keys_wanted(void) { return @[ NSURLIsDirectoryKey, NSURLIsPackageKey, NSURLFileSizeKey, NSURLContentModificationDateKey, NSURLCreationDateKey ]; }
static NSString *photo_line(NSURL *u, NSDictionary *v) {
    NSDate *a = v[NSURLCreationDateKey], *b = v[NSURLContentModificationDateKey];
    NSDate *d = a && b ? [a earlierDate:b] : a ?: b; // copying a file makes it new, not its contents
    long long local = d ? (long long)d.timeIntervalSince1970 + [NSTimeZone.localTimeZone secondsFromGMTForDate:d] : 0;
    return line(@[ @"F", u.path, u.lastPathComponent, [v[NSURLFileSizeKey] ?: @0 stringValue], @(local).stringValue, @"0", @"0" ]);
}
static BOOL photo(NSURL *u) { return [opens() containsObject:u.pathExtension.lowercaseString] && ![u.lastPathComponent containsString:@"\x1f"]; }
static NSString *folder(NSString *path, BOOL deep, NSMutableArray *out) {
    NSURL *at = [NSURL fileURLWithPath:path isDirectory:YES]; NSError *e = nil;
    NSMutableArray<NSURL *> *dirs = [NSMutableArray new], *files = [NSMutableArray new];
    if (deep) { // a memory card: every photo on it
        __block NSError *bad = nil;
        NSDirectoryEnumerator *all = [NSFileManager.defaultManager enumeratorAtURL:at includingPropertiesForKeys:keys_wanted() options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants errorHandler:^BOOL(NSURL *u, NSError *x) { bad = bad ?: x; return YES; }];
        for (NSURL *u in all) if (photo(u)) [files addObject:u];
        if (!files.count) e = bad;
    } else {
        NSArray *all = [NSFileManager.defaultManager contentsOfDirectoryAtURL:at includingPropertiesForKeys:keys_wanted() options:NSDirectoryEnumerationSkipsHiddenFiles error:&e];
        for (NSURL *u in all) {
            NSDictionary *v = [u resourceValuesForKeys:@[ NSURLIsDirectoryKey, NSURLIsPackageKey ] error:nil];
            if ([v[NSURLIsDirectoryKey] boolValue]) { if (![v[NSURLIsPackageKey] boolValue]) [dirs addObject:u]; } else if (photo(u)) [files addObject:u];
        }
    }
    if (e) { NSLog(@"gr: a folder couldn't be read: %@", e.localizedDescription); return e.code == NSFileReadNoPermissionError ? @"denied" : @"gone"; }
    NSComparator by = ^(NSURL *a, NSURL *b) { return [a.path localizedStandardCompare:b.path]; };
    for (NSURL *u in [dirs sortedArrayUsingComparator:by]) [out addObject:line(@[ @"D", u.path, clean(u.lastPathComponent), @"folder" ])];
    for (NSURL *u in [files sortedArrayUsingComparator:by]) [out addObject:photo_line(u, [u resourceValuesForKeys:keys_wanted() error:nil])];
    return @"ok";
}

// Memory cards, as "path, name" lines. Asks only what the disk is, never what is on it, so macOS has no reason to ask for permission.
uint64_t gr_src_cards(uint8_t *out, size_t cap) {
    NSMutableArray *cards = [NSMutableArray new];
    static DASessionRef s; if (!s) s = DASessionCreate(NULL);
    BOOL pretend = getenv("GR_CARD") != NULL; // a disk image will do for the walk
    for (NSURL *u in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) {
        DADiskRef d = s ? DADiskCreateFromVolumePath(NULL, s, (__bridge CFURLRef)u) : NULL;
        NSDictionary *v = d ? CFBridgingRelease(DADiskCopyDescription(d)) : nil;
        if (d) CFRelease(d);
        NSString *how = v[(id)kDADiskDescriptionDeviceProtocolKey], *model = v[(id)kDADiskDescriptionDeviceModelKey];
        BOOL card = [how isEqual:@"Secure Digital"] || ([how isEqual:@"USB"] && [v[(id)kDADiskDescriptionMediaRemovableKey] boolValue]);
        if ([model isEqual:@"Disk Image"]) card = pretend;
        if (card) [cards addObject:line(@[ u.path, clean(v[(id)kDADiskDescriptionVolumeNameKey] ?: u.lastPathComponent) ])];
    }
    return give([cards componentsJoinedByString:@"\x1e"], out, cap);
}

// ---------------------------------------------------------------- The Photos app
// 0 never asked, 1 allowed, 2 being asked, -1 refused.
static _Atomic int asking;
int32_t gr_src_allowed(void) {
    PHAuthorizationStatus s = [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
    if (s == PHAuthorizationStatusAuthorized || s == PHAuthorizationStatusLimited) return 1;
    if (s == PHAuthorizationStatusNotDetermined) return asking ? 2 : 0;
    return -1;
}
void gr_src_ask(void) {
    if (gr_src_allowed() == -1) { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"]]; return; }
    asking = 1;
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) { asking = 0; }];
}
static PHFetchOptions *pictures(void) {
    PHFetchOptions *o = [PHFetchOptions new];
    o.predicate = [NSPredicate predicateWithFormat:@"mediaType == %d", PHAssetMediaTypeImage];
    o.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"creationDate" ascending:NO] ];
    return o;
}
static void albums(PHFetchResult<PHCollection *> *all, NSMutableArray *out) {
    for (PHCollection *c in all) {
        BOOL holds = [c isKindOfClass:PHCollectionList.class];
        [out addObject:line(@[ @"D", [holds ? @"f:" : @"a:" stringByAppendingString:c.localIdentifier], clean(c.localizedTitle ?: @"Untitled"), holds ? @"folder" : @"album" ])];
    }
}
static NSString *collection(NSString *which, NSMutableArray *out) {
    if (gr_src_allowed() != 1) return @"denied";
    PHFetchResult<PHAsset *> *assets = nil;
    if (!which.length) {
        [out addObject:line(@[ @"D", @"all", @"All photos", @"photos" ])];
        [out addObject:line(@[ @"D", @"fav", @"Favourites", @"favourites" ])];
        PHFetchResult *own = [PHCollectionList fetchTopLevelUserCollectionsWithOptions:nil];
        if (own.count) [out addObject:line(@[ @"-", @"", @"", @"" ])];
        albums(own, out);
        return @"ok";
    }
    if ([which isEqual:@"all"]) assets = [PHAsset fetchAssetsWithOptions:pictures()];
    else if ([which isEqual:@"fav"]) { PHAssetCollection *c = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeSmartAlbum subtype:PHAssetCollectionSubtypeSmartAlbumFavorites options:nil].firstObject; if (c) assets = [PHAsset fetchAssetsInAssetCollection:c options:pictures()]; }
    else if ([which hasPrefix:@"a:"]) { PHAssetCollection *c = [PHAssetCollection fetchAssetCollectionsWithLocalIdentifiers:@[ [which substringFromIndex:2] ] options:nil].firstObject; if (!c) return @"gone"; assets = [PHAsset fetchAssetsInAssetCollection:c options:pictures()]; }
    else if ([which hasPrefix:@"f:"]) { PHCollectionList *c = [PHCollectionList fetchCollectionListsWithLocalIdentifiers:@[ [which substringFromIndex:2] ] options:nil].firstObject; if (!c) return @"gone"; albums([PHCollection fetchCollectionsInCollectionList:c options:nil], out); }
    for (PHAsset *a in assets) {
        long long t = a.creationDate ? (long long)a.creationDate.timeIntervalSince1970 + [NSTimeZone.localTimeZone secondsFromGMTForDate:a.creationDate] : 0;
        [out addObject:line(@[ @"F", a.localIdentifier, @"", @"0", @(t).stringValue, @(a.pixelWidth).stringValue, @(a.pixelHeight).stringValue ])];
    }
    return @"ok";
}

// Lists a place. `kind` is 0 for a folder, 1 for a whole card and 2 for something in the Photos app. Only the last one asked for is answered,
// with a first line of "kind, id, how it went", then D for what can be opened, - for a line between, and F for photos.
void gr_src_look(int32_t kind, const uint8_t *p, size_t n) {
    NSString *id = str(p, n); uint32_t turn = ++newest;
    @synchronized(lock) { found = nil; }
    dispatch_async(looking, ^{ @autoreleasepool {
        if (turn != newest) return;
        NSMutableArray *out = [NSMutableArray new]; NSString *how = @"ok";
        if (kind == 2) how = collection(id, out); else if (!id.length) [out addObjectsFromArray:places()]; else how = folder(id, kind == 1, out);
        [out insertObject:line(@[ @(kind).stringValue, id, how ]) atIndex:0];
        @synchronized(lock) { if (turn == newest) found = [out componentsJoinedByString:@"\x1e"]; }
    } });
}
uint64_t gr_src_size(void) { @synchronized(lock) { return length(found); } }
uint64_t gr_src_take(uint8_t *out, size_t cap) { @synchronized(lock) { uint64_t n = give(found, out, cap); found = nil; return n; } }

// ---------------------------------------------------------------- Previews
static BOOL save(CGImageRef im, NSString *to) {
    CGImageDestinationRef d = im ? CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:to], (__bridge CFStringRef)UTTypeJPEG.identifier, 1, NULL) : NULL;
    if (!d) return NO;
    CGImageDestinationAddImage(d, im, (__bridge CFDictionaryRef)@{ (id)kCGImageDestinationLossyCompressionQuality : @0.88 });
    BOOL ok = CGImageDestinationFinalize(d); CFRelease(d); return ok;
}
static CGImageRef shrink(CGImageSourceRef s, uint32_t px, BOOL again) CF_RETURNS_RETAINED {
    return CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)@{ (id)(again ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent) : @YES, (id)kCGImageSourceCreateThumbnailWithTransform : @YES, (id)kCGImageSourceThumbnailMaxPixelSize : @(px) });
}
static BOOL small(NSString *path, NSString *to, uint32_t px) {
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!s) return NO;
    // A camera's own preview saves developing the whole file, unless it is a tiny one.
    CGImageRef im = shrink(s, px, NO);
    if (!im || MAX(CGImageGetWidth(im), CGImageGetHeight(im)) < px * 0.75) { if (im) CGImageRelease(im); im = shrink(s, px, YES); }
    CFRelease(s);
    BOOL ok = save(im, to); if (im) CGImageRelease(im);
    return ok;
}
static BOOL raw(PHAssetResource *r) { UTType *t = [UTType typeWithIdentifier:r.uniformTypeIdentifier]; return [t conformsToType:UTTypeRAWImage]; }
// The files a photo was taken as, not what was made of it since. A RAW that Bloom can't develop is left out if there is a JPEG of it.
static NSArray<PHAssetResource *> *originals(PHAsset *a, int32_t format) {
    NSMutableArray<PHAssetResource *> *all = [NSMutableArray new];
    for (PHAssetResource *r in [PHAssetResource assetResourcesForAsset:a]) if (r.type == PHAssetResourceTypePhoto || r.type == PHAssetResourceTypeAlternatePhoto) if ([opens() containsObject:r.originalFilename.pathExtension.lowercaseString]) [all addObject:r];
    NSUInteger raws = 0; for (PHAssetResource *r in all) raws += raw(r);
    if (format && raws && raws < all.count) { NSMutableArray *some = [NSMutableArray new]; for (PHAssetResource *r in all) if (raw(r) == (format == 2)) [some addObject:r]; return some; }
    return all;
}
static PHAsset *asset(NSString *id) { return [PHAsset fetchAssetsWithLocalIdentifiers:@[ id ] options:nil].firstObject; }

// Writes a small JPEG of a photo. `kind` as for gr_src_look.
uint32_t gr_src_thumb(int32_t kind, const uint8_t *p, size_t pn, const uint8_t *d, size_t dn, uint32_t px) {
    NSString *id = str(p, pn), *to = str(d, dn); uint32_t slot = gr_slot(), turn = drawn;
    [drawing addOperationWithBlock:^{ @autoreleasepool {
        if (turn != drawn) { gr_slot_end(slot, 0); return; }
        if (kind != 2) { gr_slot_end(slot, small(id, to, px)); return; }
        PHAsset *a = asset(id);
        NSArray<PHAssetResource *> *files = a ? originals(a, 0) : nil;
        if (files.count) { NSMutableArray *n = [NSMutableArray new]; for (PHAssetResource *r in files) [n addObject:clean(r.originalFilename)]; @synchronized(lock) { names[@(slot)] = line(n); } }
        PHImageRequestOptions *o = [PHImageRequestOptions new];
        o.synchronous = YES; o.networkAccessAllowed = YES; o.deliveryMode = PHImageRequestOptionsDeliveryModeHighQualityFormat; o.resizeMode = PHImageRequestOptionsResizeModeFast;
        __block BOOL ok = NO;
        if (a) [PHImageManager.defaultManager requestImageForAsset:a targetSize:CGSizeMake(px, px) contentMode:PHImageContentModeAspectFit options:o resultHandler:^(NSImage *im, NSDictionary *info) { ok = save([im CGImageForProposedRect:NULL context:nil hints:nil], to); }];
        gr_slot_end(slot, ok);
    } }];
    return slot;
}
void gr_src_forget(void) { drawn++; } // the previews still waiting are no longer wanted
uint64_t gr_src_name(uint32_t slot, uint8_t *out, size_t cap) { @synchronized(lock) { uint64_t n = give(names[@(slot)] ?: @"", out, cap); [names removeObjectForKey:@(slot)]; return n; } }

// ---------------------------------------------------------------- Originals from the Photos app
static NSString *borrowed;
void gr_src_clean(void) { NSString *d = borrowed; borrowed = nil; if (d) [NSFileManager.defaultManager removeItemAtPath:d error:nil]; }
// Writes the files of each photo to a folder of its own, one photo after another, fetching from iCloud what isn't on this Mac.
// Answers a line for each: its id and then its files, or none if they couldn't be had.
void gr_src_fetch(const uint8_t *p, size_t n, int32_t format) {
    NSArray *ids = [str(p, n) componentsSeparatedByString:@"\x1e"];
    gr_src_clean();
    NSString *dir = borrowed = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"gr-photos-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    count = 0; halt = 0; @synchronized(lock) { fetched = nil; }
    dispatch_async(fetching, ^{ @autoreleasepool {
        NSMutableArray *out = [NSMutableArray new]; NSUInteger k = 0;
        for (NSString *id in ids) { @autoreleasepool {
            if (halt) break;
            NSString *own = [dir stringByAppendingPathComponent:@(k++).stringValue];
            [NSFileManager.defaultManager createDirectoryAtPath:own withIntermediateDirectories:YES attributes:nil error:nil];
            NSMutableArray *fields = [NSMutableArray arrayWithObject:id];
            PHAsset *a = asset(id);
            for (PHAssetResource *r in a ? originals(a, format) : nil) {
                NSString *to = [own stringByAppendingPathComponent:clean([r.originalFilename stringByReplacingOccurrencesOfString:@"/" withString:@"-"])];
                PHAssetResourceRequestOptions *o = [PHAssetResourceRequestOptions new]; o.networkAccessAllowed = YES;
                dispatch_semaphore_t done = dispatch_semaphore_create(0); __block NSError *bad = nil;
                [PHAssetResourceManager.defaultManager writeDataForAssetResource:r toFile:[NSURL fileURLWithPath:to] options:o completionHandler:^(NSError *e) { bad = e; dispatch_semaphore_signal(done); }];
                dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
                if (bad) { NSLog(@"gr: a photo didn't come from Photos: %@", bad.localizedDescription); fields = [NSMutableArray arrayWithObject:id]; break; } // half a pair is no photo
                [fields addObject:to];
            }
            [out addObject:line(fields)]; count++;
        } }
        @synchronized(lock) { fetched = out.count ? [out componentsJoinedByString:@"\x1e"] : @"\x1e"; }
    } });
}
uint64_t gr_src_fetched(void) { return count; }
void gr_src_halt(void) { halt = 1; }
uint64_t gr_src_fetch_size(void) { @synchronized(lock) { return length(fetched); } }
uint64_t gr_src_fetch_take(uint8_t *out, size_t cap) { @synchronized(lock) { uint64_t n = give(fetched, out, cap); fetched = nil; return n; } }

void gr_src_wipe(const uint8_t *p, size_t n) { // last time's previews
    NSString *d = str(p, n); NSFileManager *fm = NSFileManager.defaultManager;
    if (![d.lastPathComponent isEqual:@"Import"]) return;
    [fm removeItemAtPath:d error:nil]; [fm createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
}
