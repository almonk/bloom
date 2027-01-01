// OS transports for Bloom: CoreBluetooth, CoreWLAN, NSURLSession, ImageIO.
// Everything here is asynchronous and polled; the app logic lives in Blood.
#import <AppKit/AppKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <CoreLocation/CoreLocation.h>
#import <CoreWLAN/CoreWLAN.h>
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <ImageIO/ImageIO.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <sys/stdio.h>
#include <stdatomic.h>

#define MAX_REQ 4096
static NSString *str(const uint8_t *p, size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}

// ---------------------------------------------------------------- Bluetooth
enum { BLE_IDLE, BLE_SCAN, BLE_CONNECT, BLE_PAIR, BLE_READY, BLE_FAILED = -1 };

@interface GRBle : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

static NSString *const kModel = @"2A24", *const kFirmware = @"2A26";
static NSString *const kPower = @"B58CE84C-0666-4DE9-BEC8-2D27B27B3211";
static NSString *const kBattery = @"875FC41D-4980-434C-A653-FD4A4D4410C4";
static NSString *const kNetwork = @"9111CDD0-9F01-45C4-A2D4-E09E8FB0424D";
static NSString *const kSsid = @"90638E5A-E77D-409D-B550-78F7E1CA5AB4";
static NSString *const kPass = @"0F38279C-FE9E-461B-8596-81287E8C9A81";

@implementation GRBle {
@public
    dispatch_queue_t q;
    CBCentralManager *central;
    CBPeripheral *cam;
    NSMutableDictionary<NSString *, CBCharacteristic *> *chars;
    NSMutableDictionary<NSString *, NSString *> *text; // guarded by @synchronized(text)
    NSString *pass;
    _Atomic int state, ap, battery;
    BOOL want, wantAP;
    int pendingServices, gen, stalled;
}
- (instancetype)init {
    self = [super init];
    q = dispatch_queue_create("gr.ble", DISPATCH_QUEUE_SERIAL);
    chars = [NSMutableDictionary new];
    text = [NSMutableDictionary new];
    battery = -1;
    return self;
}
- (void)set:(NSString *)k to:(NSString *)v { @synchronized(text) { text[k] = v; } }
- (NSString *)get:(NSString *)k { @synchronized(text) { return text[k] ?: @""; } }
- (void)fail:(NSString *)why {
    [self set:@"error" to:why];
    want = NO; gen++;
    state = BLE_FAILED;
    [central stopScan];
    if (cam) [central cancelPeripheralConnection:cam];
}
- (void)start {
    dispatch_async(q, ^{
        self->want = YES; self->wantAP = NO; self->ap = 0;
        self->state = BLE_SCAN;
        int g = ++self->gen; self->stalled = 0;
        [self set:@"error" to:@""];
        if (!self->central) self->central = [[CBCentralManager alloc] initWithDelegate:self queue:self->q];
        else [self scan];
        [self watch:g until:90];
    });
}
// Gives up after `secs`, not counting time spent waiting on the macOS permission prompt.
- (void)watch:(int)g until:(int)secs {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{
        if (self->gen != g || self->state == BLE_READY || self->state == BLE_FAILED) return;
        BOOL asking = CBCentralManager.authorization == CBManagerAuthorizationNotDetermined;
        // macOS retries a refused link silently and forever, so notice it here.
        self->stalled = self->state == BLE_CONNECT ? self->stalled + 1 : 0;
        if (self->stalled >= 15) {
            [self fail:@"The camera won't reconnect to a Mac it already knows. Delete this Mac in the camera's Paired Devices, forget the camera in System Settings > Bluetooth, restart the camera, then pair again."];
            return;
        }
        if (secs > 0) { [self watch:g until:asking ? secs : secs - 1]; return; }
        [self fail:self->state == BLE_SCAN ? @"Camera not found. Turn it on, and check Bluetooth is enabled in its menu."
                                          : @"Pairing timed out. Start pairing on the camera and try again."];
    });
}
- (void)scan {
    if (!want) return;
    switch (central.state) {
        case CBManagerStatePoweredOn: break;
        case CBManagerStateUnauthorized: [self fail:@"Bluetooth access is off. Allow Bloom in System Settings > Privacy & Security > Bluetooth."]; return;
        case CBManagerStatePoweredOff: [self fail:@"Bluetooth is off on this Mac."]; return;
        case CBManagerStateUnsupported: [self fail:@"This Mac has no Bluetooth LE."]; return;
        default: return;
    }
    state = BLE_SCAN;
    [central scanForPeripheralsWithServices:nil options:nil];
}
- (void)centralManagerDidUpdateState:(CBCentralManager *)c {
    NSLog(@"gr: bluetooth state=%ld auth=%ld", (long)c.state, (long)CBCentralManager.authorization);
    [self scan];
}
- (void)centralManager:(CBCentralManager *)c didDiscoverPeripheral:(CBPeripheral *)p
     advertisementData:(NSDictionary *)ad RSSI:(NSNumber *)rssi {
    NSString *name = [(ad[CBAdvertisementDataLocalNameKey] ?: p.name ?: @"") uppercaseString];
    if (!want || !([name hasPrefix:@"GR_"] || [name hasPrefix:@"RICOH GR"])) return;
    NSLog(@"gr: found %@", name);
    [c stopScan];
    cam = p; cam.delegate = self;
    state = BLE_CONNECT;
    [c connectPeripheral:p options:nil];
}
- (void)centralManager:(CBCentralManager *)c didConnectPeripheral:(CBPeripheral *)p {
    NSLog(@"gr: link up");
    [chars removeAllObjects];
    [p discoverServices:nil];
}
- (void)retryScan {
    if (!want) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{ [self scan]; });
}
- (void)centralManager:(CBCentralManager *)c didFailToConnectPeripheral:(CBPeripheral *)p error:(NSError *)e {
    NSLog(@"gr: connect failed: %@", e);
    [self retryScan];
}
- (void)centralManager:(CBCentralManager *)c didDisconnectPeripheral:(CBPeripheral *)p error:(NSError *)e {
    NSLog(@"gr: link down: %@", e);
    [chars removeAllObjects];
    // Pairing drops the link a few times before it sticks, so keep going until the deadline.
    if (want && state != BLE_READY) [self retryScan];
    else if (want) state = BLE_IDLE;
}
- (void)peripheral:(CBPeripheral *)p didDiscoverServices:(NSError *)e {
    NSLog(@"gr: %lu services %@", (unsigned long)p.services.count, e ?: @"");
    pendingServices = (int)p.services.count;
    for (CBService *s in p.services) [p discoverCharacteristics:nil forService:s];
}
- (void)peripheral:(CBPeripheral *)p didDiscoverCharacteristicsForService:(CBService *)s error:(NSError *)e {
    for (CBCharacteristic *c in s.characteristics) chars[c.UUID.UUIDString] = c;
    if (--pendingServices > 0) return;
    if (!chars[kNetwork] || !chars[kPower]) { [self fail:@"This camera doesn't support wireless transfer."]; return; }
    state = BLE_PAIR;
    NSLog(@"gr: connected");
    if (chars[kModel]) [p readValueForCharacteristic:chars[kModel]];
    if (chars[kFirmware]) [p readValueForCharacteristic:chars[kFirmware]];
    [p readValueForCharacteristic:chars[kPower]]; // first protected read: triggers pairing
}
- (void)peripheral:(CBPeripheral *)p didUpdateValueForCharacteristic:(CBCharacteristic *)c error:(NSError *)e {
    NSString *id = c.UUID.UUIDString;
    if (e) {
        NSLog(@"gr: read %@: %@", [id substringToIndex:4], e.localizedDescription);
        if ([id isEqual:kPower] && state == BLE_PAIR) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), q, ^{
                if (self->want && self->state == BLE_PAIR && p.state == CBPeripheralStateConnected && self->chars[kPower])
                    [p readValueForCharacteristic:self->chars[kPower]];
            });
        }
        return;
    }
    const uint8_t *b = c.value.bytes; NSUInteger n = c.value.length;
    NSString *s = [[NSString alloc] initWithBytes:b length:strnlen((const char *)b, n) encoding:NSUTF8StringEncoding] ?: @"";
    if ([id isEqual:kModel]) [self set:@"model" to:s];
    else if ([id isEqual:kFirmware]) [self set:@"firmware" to:s];
    else if ([id isEqual:kBattery] && n) battery = b[0];
    else if ([id isEqual:kPower] && n && state == BLE_PAIR) {
        if (b[0] != 1) { // asleep or off: wake it, then look again
            uint8_t on = 1;
            [p writeValue:[NSData dataWithBytes:&on length:1] forCharacteristic:c type:CBCharacteristicWriteWithResponse];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), q, ^{
                if (self->want && self->chars[kPower]) [p readValueForCharacteristic:self->chars[kPower]];
            });
            return;
        }
        if (chars[kBattery]) [p readValueForCharacteristic:chars[kBattery]];
        state = BLE_READY;
    } else if ([id isEqual:kNetwork] && n) {
        if (wantAP && b[0] == 1) {
            [p readValueForCharacteristic:chars[kSsid]];
            [p readValueForCharacteristic:chars[kPass]];
        } else if (wantAP) [self pollNetwork];
        else if (b[0] == 0) ap = 0;
    } else if ([id isEqual:kSsid]) [self set:@"ssid" to:s];
    else if ([id isEqual:kPass]) { pass = s; if (wantAP) ap = 1; }
}
- (void)pollNetwork {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), q, ^{
        if (self->chars[kNetwork]) [self->cam readValueForCharacteristic:self->chars[kNetwork]];
    });
}
- (void)setAP:(BOOL)on {
    dispatch_async(q, ^{
        self->wantAP = on;
        if (!self->chars[kNetwork]) { if (!on) self->ap = 0; return; }
        uint8_t v = on;
        [self->cam writeValue:[NSData dataWithBytes:&v length:1] forCharacteristic:self->chars[kNetwork] type:CBCharacteristicWriteWithResponse];
        [self pollNetwork];
    });
}
- (void)stop {
    dispatch_async(q, ^{
        self->want = NO; self->gen++;
        [self->central stopScan];
        if (self->cam) [self->central cancelPeripheralConnection:self->cam];
        self->pass = nil;
        self->state = BLE_IDLE;
    });
}
@end

// ---------------------------------------------------------------- State
typedef struct { _Atomic int state; _Atomic int64_t got; BOOL usb; int64_t expect; } Req; // 0 pending, 1 done, -1 failed
static GRBle *ble;
static CLLocationManager *loc;
static dispatch_queue_t wifiq;
static BOOL ours; // this session moved the Mac to the camera's network, so it may move it back
static _Atomic int wifi_state; // 0 idle, 1 joining, 2 joined, 3 leaving, -1 failed
static NSURLSession *session;
static NSString *base = @"http://192.168.0.1";
static Req reqs[MAX_REQ];
static uint32_t next_req;

// ---------------------------------------------------------------- Downloads
static BOOL put(NSURL *from, NSString *dest, BOOL replace);
static BOOL looks_right(NSURL *file, NSString *name);
static void note_error(NSError *e, int err);
enum { WANT_ORIGINAL, WANT_JSON, WANT_PREVIEW };
@interface GRNet : NSObject <NSURLSessionDownloadDelegate>
@end
static NSMutableDictionary<NSNumber *, NSArray *> *dests; // task id -> [slot, dest, wantsJSON]
@implementation GRNet
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)w
 totalBytesWritten:(int64_t)got totalBytesExpectedToWrite:(int64_t)total {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; }
    if (d) reqs[[d[0] unsignedIntValue]].got = got;
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)tmp {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; }
    if (!d) return;
    Req *r = &reqs[[d[0] unsignedIntValue]];
    NSHTTPURLResponse *resp = (NSHTTPURLResponse *)t.response;
    int64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:tmp.path error:nil][NSFileSize] longLongValue];
    // The camera can answer 200 with a JSON error, and a dropped link can cut a file short.
    BOOL json = [resp.MIMEType containsString:@"json"];
    int want = [d[2] intValue];
    BOOL ok = resp.statusCode == 200 && size > 0 && json == (want == WANT_JSON) &&
              (resp.expectedContentLength <= 0 || resp.expectedContentLength == size) &&
              (want != WANT_ORIGINAL || (size == r->expect && looks_right(tmp, d[1])));
    if (ok) {
        ok = put(tmp, d[1], want != WANT_ORIGINAL);
    }
    r->got = size;
    r->state = ok ? 1 : -1;
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    NSArray *d; @synchronized(dests) { d = dests[@(t.taskIdentifier)]; [dests removeObjectForKey:@(t.taskIdentifier)]; }
    if (d && e) {
        if ([d[2] intValue] == WANT_ORIGINAL && ([e.domain isEqual:NSPOSIXErrorDomain] || [e.domain isEqual:NSCocoaErrorDomain] || e.code == NSURLErrorCannotWriteToFile || e.code == NSURLErrorCannotCreateFile)) note_error(e, 0);
        reqs[[d[0] unsignedIntValue]].state = -1;
    }
}
@end

// ---------------------------------------------------------------- USB
// Over USB the camera is a PTP device, which ImageCaptureCore drives. Requests use the same
// "/v1/photos/..." paths and slots as Wi-Fi, so the app logic doesn't care which one is in use.
enum { USB_NONE, USB_OPENING, USB_READY, USB_FAILED = -1 };
static NSString *copy_error; // why the last original couldn't be saved, in plain words; guarded by copy_lock
static NSLock *copy_lock;
static void note_error(NSError *e, int err) {
    if (e.userInfo[NSUnderlyingErrorKey]) { note_error(e.userInfo[NSUnderlyingErrorKey], err); return; }
    if (!err && [e.domain isEqual:NSPOSIXErrorDomain]) err = (int)e.code;
    NSString *why = err == ENOSPC || err == EDQUOT || e.code == NSFileWriteOutOfSpaceError ? @"the disk is full."
        : err == EACCES || err == EPERM || e.code == NSFileWriteNoPermissionError ? @"Bloom isn't allowed to write to the Pictures folder."
        : err == EROFS ? @"the disk is read-only." : e ? [e.localizedDescription stringByAppendingString:@""] : nil;
    if (!why) return;
    NSLog(@"gr: save: %@ (%d)", e, err);
    [copy_lock lock]; copy_error = why; [copy_lock unlock];
}

// Moves a finished file into place in one step. Previews and lists may replace older ones; an original never does.
static BOOL put(NSURL *from, NSString *dest, BOOL replace) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = dest.stringByDeletingLastPathComponent, *part = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.part", NSUUID.UUID.UUIDString]];
    NSError *e = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&e] ||
        ![fm moveItemAtURL:from toURL:[NSURL fileURLWithPath:part] error:&e]) { if (!replace) note_error(e, 0); [fm removeItemAtPath:part error:nil]; return NO; }
    [fm setAttributes:@{ NSFilePosixPermissions : @0644 } ofItemAtPath:part error:nil];
    if (renamex_np(part.fileSystemRepresentation, dest.fileSystemRepresentation, replace ? 0 : RENAME_EXCL) == 0) return YES;
    int err = errno;
    if (!replace && err != EEXIST) note_error(nil, err);
    [fm removeItemAtPath:part error:nil];
    return NO;
}

// The camera can answer with an error page, and a link can drop early: check the bytes are what the name says.
static BOOL looks_right(NSURL *file, NSString *name) {
    NSFileHandle *h = [NSFileHandle fileHandleForReadingFromURL:file error:nil];
    NSData *d = [h readDataUpToLength:16 error:nil]; [h closeFile];
    if (d.length < 12) return NO;
    const uint8_t *b = d.bytes; NSString *x = name.pathExtension.lowercaseString;
    if ([x isEqual:@"jpg"] || [x isEqual:@"jpeg"]) return b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF;
    if ([x isEqual:@"dng"]) return !memcmp(b, "II*\0", 4) || !memcmp(b, "MM\0*", 4) || !memcmp(b, "II+\0", 4) || !memcmp(b, "MM\0+", 4);
    if ([x isEqual:@"raf"]) return d.length >= 16 && !memcmp(b, "FUJIFILMCCD-RAW ", 16);
    if ([x isEqual:@"mov"] || [x isEqual:@"mp4"]) return !memcmp(b + 4, "ftyp", 4) || !memcmp(b + 4, "moov", 4) || !memcmp(b + 4, "mdat", 4) || !memcmp(b + 4, "wide", 4) || !memcmp(b + 4, "free", 4) || !memcmp(b + 4, "skip", 4);
    return YES;
}

static BOOL known_maker(unsigned vendor);
enum { FUJIFILM = 0x04cb };
// The Fujifilm models Bloom knows by USB number, for when the camera gives itself a name that doesn't say which it is.
static NSString *fuji_model(unsigned product) { return product == 0x02fc ? @"X-T5" : product == 0x0306 ? @"X-T50" : nil; }
@interface GRUsb : NSObject <ICDeviceBrowserDelegate, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate>
@end
@implementation GRUsb {
@public
    ICDeviceBrowser *browser;
    ICCameraDevice *cam;
    NSMutableDictionary<NSString *, ICCameraFile *> *files; // "in/100RICOH/R0000001.JPG"
    NSCountedSet<NSString *> *internal;                     // "R0000001.JPG/size" held in internal memory
    _Atomic int state;
    uint32_t transaction;
}
- (void)start {
    browser = [ICDeviceBrowser new];
    browser.delegate = self;
    browser.browsedDeviceTypeMask = (ICDeviceTypeMask)((NSUInteger)ICDeviceTypeMaskCamera | (NSUInteger)ICDeviceLocationTypeMaskLocal);
    [browser start];
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didAddDevice:(ICDevice *)d moreComing:(BOOL)more {
    if (cam || !known_maker(d.usbVendorID) || ![d isKindOfClass:ICCameraDevice.class]) return;
    NSLog(@"gr: usb camera %@", d.name);
    cam = (ICCameraDevice *)d;
    cam.delegate = self;
    NSString *name = d.name ?: (d.usbVendorID == FUJIFILM ? @"FUJIFILM" : @"RICOH GR");
    NSString *fuji = d.usbVendorID == FUJIFILM ? fuji_model(d.usbProductID) : nil;
    if (fuji && ![name hasSuffix:fuji]) name = [@"FUJIFILM " stringByAppendingString:fuji];
    [ble set:@"model" to:name];
    state = USB_OPENING;
    [cam requestOpenSession];
}
- (void)gone {
    cam = nil; files = nil; internal = nil;
    state = USB_NONE;
    for (int i = 0; i < MAX_REQ; i++) if (reqs[i].usb && reqs[i].state == 0) reqs[i].state = -1;
}
- (void)deviceBrowser:(ICDeviceBrowser *)b didRemoveDevice:(ICDevice *)d moreGoing:(BOOL)more { if (d == cam) [self gone]; }
- (void)didRemoveDevice:(ICDevice *)d { if (d == cam) [self gone]; }
- (void)device:(ICDevice *)d didOpenSessionWithError:(NSError *)e {
    if (!e) return;
    NSLog(@"gr: usb session: %@", e);
    [ble set:@"error" to:[NSString stringWithFormat:@"Couldn't open the camera over USB. Close other photo apps and plug it in again. (%@)", e.localizedDescription]];
    state = USB_FAILED;
}
- (void)device:(ICDevice *)d didCloseSessionWithError:(NSError *)e {}

- (void)ptp:(uint16_t)code params:(NSArray<NSNumber *> *)params then:(void (^)(NSData *))then {
    NSMutableData *c = [NSMutableData new];
    uint32_t len = 12 + 4 * (uint32_t)params.count, tid = ++transaction;
    uint16_t kind = 1;
    [c appendBytes:&len length:4]; [c appendBytes:&kind length:2]; [c appendBytes:&code length:2]; [c appendBytes:&tid length:4];
    for (NSNumber *n in params) { uint32_t v = n.unsignedIntValue; [c appendBytes:&v length:4]; }
    [cam requestSendPTPCommand:c outData:nil completion:^(NSData *data, NSData *resp, NSError *e) {
        dispatch_async(dispatch_get_main_queue(), ^{ then(data ?: NSData.data); });
    }];
}
static uint32_t u32(NSData *d, NSUInteger at) { uint32_t v = 0; if (at + 4 <= d.length) [d getBytes:&v range:NSMakeRange(at, 4)]; return v; }
static uint16_t u16(NSData *d, NSUInteger at) { uint16_t v = 0; if (at + 2 <= d.length) [d getBytes:&v range:NSMakeRange(at, 2)]; return v; }

// ImageCaptureCore hides which storage a file is on, so ask the camera what its fixed (internal) storage holds.
- (void)deviceDidBecomeReadyWithCompleteContentCatalog:(ICCameraDevice *)d {
    if (d != cam) return;
    internal = [NSCountedSet new];
    // These Fujifilms only have SD cards. Their ImageCaptureCore catalog is enough;
    // the Ricoh storage probe below is only needed to distinguish internal memory.
    if (d.usbVendorID == FUJIFILM && fuji_model(d.usbProductID)) { [self index]; return; }
    __block BOOL told = NO; // the camera must name its storages, or files could end up mislabelled
    [self ptp:0x1004 params:@[] then:^(NSData *ids) { // GetStorageIDs
        dispatch_group_t g = dispatch_group_create();
        told = u32(ids, 0) > 0;
        for (uint32_t i = 0; i < u32(ids, 0) && i < 8; i++) {
            NSNumber *sid = @(u32(ids, 4 + 4 * i));
            dispatch_group_enter(g);
            [self ptp:0x1005 params:@[ sid ] then:^(NSData *info) { // GetStorageInfo
                uint16_t type = u16(info, 0);
                if (info.length < 2) told = NO;
                if (type != 1 && type != 3) { dispatch_group_leave(g); return; } // removable: the card
                [self ptp:0x1007 params:@[ sid, @0, @0 ] then:^(NSData *handles) { // GetObjectHandles
                    if (handles.length < 4) told = NO;
                    for (uint32_t k = 0; k < u32(handles, 0) && 8 + 4 * k <= handles.length; k++) {
                        dispatch_group_enter(g);
                        [self ptp:0x1008 params:@[ @(u32(handles, 4 + 4 * k)) ] then:^(NSData *o) { // GetObjectInfo
                            const uint8_t *b = o.bytes;
                            if (o.length > 53 && 53 + 2 * (NSUInteger)b[52] <= o.length && b[52] > 1) {
                                NSString *name = [[NSString alloc] initWithBytes:b + 53 length:2 * (b[52] - 1) encoding:NSUTF16LittleEndianStringEncoding];
                                [self->internal addObject:[NSString stringWithFormat:@"%@/%u", name, u32(o, 8)]];
                            }
                            dispatch_group_leave(g);
                        }];
                    }
                    dispatch_group_leave(g);
                }];
            }];
        }
        dispatch_group_notify(g, dispatch_get_main_queue(), ^{
            if (self->cam != d) return;
            if (told) { [self index]; return; }
            [ble set:@"error" to:@"The camera didn't say what it has stored. Unplug it and plug it in again."];
            self->state = USB_FAILED;
        });
    }];
}
- (void)index {
    files = [NSMutableDictionary new];
    for (ICCameraItem *it in cam.mediaFiles) {
        if (![it isKindOfClass:ICCameraFile.class] || !it.name) continue;
        ICCameraFile *f = (ICCameraFile *)it;
        // Two files can share a name and a size, one in each storage: hand out each internal entry once.
        NSString *mark = [NSString stringWithFormat:@"%@/%u", f.name, (uint32_t)f.fileSize];
        BOOL in = [internal containsObject:mark];
        if (in) [internal removeObject:mark];
        files[[NSString stringWithFormat:@"%@/%@/%@", in ? @"in" : @"sd1", f.parentFolder.name ?: @"DCIM", f.name]] = f;
    }
    NSLog(@"gr: usb ready, %lu files, %lu internal", (unsigned long)files.count, (unsigned long)internal.count);
    state = USB_READY;
}

// Main thread only, like everything above.
- (void)get:(NSString *)path to:(NSString *)dest slot:(uint32_t)slot {
    Req *r = &reqs[slot];
    NSURLComponents *u = [NSURLComponents componentsWithString:path];
    NSString *storage = @"sd1"; BOOL thumb = NO;
    for (NSURLQueryItem *q in u.queryItems) {
        if ([q.name isEqual:@"storage"]) storage = q.value;
        if ([q.name isEqual:@"size"]) thumb = YES;
    }
    if (state != USB_READY) { r->state = -1; return; }
    NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"gr-usb-%d-%u", getpid(), slot]]];
    if ([u.path isEqual:@"/v1/photos"]) {
        NSMutableDictionary<NSString *, NSMutableArray *> *dirs = [NSMutableDictionary new], *sizes = [NSMutableDictionary new];
        for (NSString *k in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSArray *p = [k componentsSeparatedByString:@"/"];
            if (![p[0] isEqual:storage]) continue;
            if (!dirs[p[1]]) { dirs[p[1]] = [NSMutableArray new]; sizes[p[1]] = [NSMutableArray new]; }
            [dirs[p[1]] addObject:p[2]];
            [sizes[p[1]] addObject:@(files[k].fileSize)];
        }
        NSMutableArray *list = [NSMutableArray new];
        for (NSString *d in [dirs.allKeys sortedArrayUsingSelector:@selector(compare:)]) [list addObject:@{ @"name" : d, @"files" : dirs[d], @"sizes" : sizes[d] }];
        [[NSJSONSerialization dataWithJSONObject:@{ @"dirs" : list } options:0 error:nil] writeToURL:tmp atomically:NO];
        r->state = put(tmp, dest, YES) ? 1 : -1;
        return;
    }
    ICCameraFile *f = files[[NSString stringWithFormat:@"%@/%@", storage, [u.path substringFromIndex:11]]]; // after "/v1/photos/"
    if (!f) { r->state = -1; return; }
    if (thumb) {
        [f requestThumbnailDataWithOptions:nil completion:^(NSData *data, NSError *e) { // already upright
            r->state = data.length && [data writeToURL:tmp atomically:NO] && put(tmp, dest, YES) ? 1 : -1;
        }];
        return;
    }
    [NSFileManager.defaultManager createDirectoryAtURL:tmp withIntermediateDirectories:YES attributes:nil error:nil];
    [cam requestDownloadFile:f options:@{ ICDownloadsDirectoryURL : tmp, ICOverwrite : @YES }
            downloadDelegate:self didDownloadSelector:@selector(didDownloadFile:error:options:contextInfo:)
                 contextInfo:(void *)CFBridgingRetain(@[ @(slot), dest, tmp ])];
}
- (void)didDownloadFile:(ICCameraFile *)f error:(NSError *)e options:(NSDictionary *)o contextInfo:(void *)ctx {
    NSArray *c = CFBridgingRelease(ctx);
    Req *r = &reqs[[c[0] unsignedIntValue]];
    NSURL *got = [c[2] URLByAppendingPathComponent:o[ICSavedFilename] ?: f.name];
    int64_t size = [[NSFileManager.defaultManager attributesOfItemAtPath:got.path error:nil][NSFileSize] longLongValue];
    if (e) NSLog(@"gr: usb copy: %@", e);
    if (e) note_error(e, 0);
    BOOL ok = !e && size > 0 && size == f.fileSize && looks_right(got, c[1]) && put(got, c[1], NO);
    [NSFileManager.defaultManager removeItemAtURL:c[2] error:nil];
    r->got = size;
    r->state = ok ? 1 : -1;
}
- (void)cameraDevice:(ICCameraDevice *)c didAddItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didRemoveItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didRenameItems:(NSArray *)i {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveThumbnail:(CGImageRef)t forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceiveMetadata:(NSDictionary *)m forItem:(ICCameraItem *)i error:(NSError *)e {}
- (void)cameraDevice:(ICCameraDevice *)c didReceivePTPEvent:(NSData *)d {}
- (void)cameraDeviceDidChangeCapability:(ICCameraDevice *)c {}
- (void)cameraDeviceDidRemoveAccessRestriction:(ICDevice *)d {}
- (void)cameraDeviceDidEnableAccessRestriction:(ICDevice *)d {}
@end
static GRUsb *usb;
static BOOL use_usb;

// Whether a maker is one of those in resources/cameras.json, where each camera has its name and icon.
static BOOL known_maker(unsigned vendor) {
    static NSMutableSet *all;
    if (!all) {
        all = [NSMutableSet new];
        NSData *d = [NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"cameras" withExtension:@"json"]];
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        for (NSDictionary *c in j[@"cameras"]) if ([c[@"vendor"] length]) [all addObject:@(strtoul([c[@"vendor"] UTF8String], NULL, 16))];
    }
    return [all containsObject:@(vendor)];
}

// ---------------------------------------------------------------- C API
int32_t gr_usb_state(void) { return usb->state; }
void gr_use_usb(int32_t on) { use_usb = on != 0; }
static void leave(void);
void gr_init(void) {
    ble = [GRBle new];
    copy_lock = [NSLock new];
    wifiq = dispatch_queue_create("gr.wifi", DISPATCH_QUEUE_SERIAL);
    dests = [NSMutableDictionary new];
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.connectionProxyDictionary = @{};
    c.timeoutIntervalForRequest = 20;
    c.HTTPMaximumConnectionsPerHost = 3;
    session = [NSURLSession sessionWithConfiguration:c delegate:[GRNet new] delegateQueue:nil];
    const char *fake = getenv("GR_FAKE");
    usb = [GRUsb new];
    if (!fake) [usb start];
    NSString *left = [NSUserDefaults.standardUserDefaults stringForKey:@"cameraNetwork"];
    if (left && !fake) { // the last run ended abruptly on the camera's Wi-Fi
        NSLog(@"gr: cleaning up after an interrupted session");
        ours = YES; wifi_state = 3;
        dispatch_async(wifiq, ^{ leave(); });
    }
    if (fake) base = [NSString stringWithFormat:@"http://%s", fake];
}
int32_t gr_is_fake(void) { return getenv("GR_FAKE") != NULL; }
int32_t gr_is_autotest(void) { return getenv("GR_AUTOTEST") != NULL; }
// The shell's menu has no About item; add the standard panel, which shows Credits.rtf from the bundle.
static int settings_asked;
@interface GRSettings : NSObject @end
@implementation GRSettings
- (void)open:(id)sender { settings_asked = 1; }
@end
int32_t gr_asked_settings(void) { int a = settings_asked; settings_asked = 0; return a; }
void gr_menu(void) {
    NSMenu *app = [NSApp.mainMenu itemAtIndex:0].submenu;
    if (!app || [app indexOfItemWithTarget:nil andAction:@selector(orderFrontStandardAboutPanel:)] >= 0) return;
    [app insertItem:[NSMenuItem separatorItem] atIndex:0];
    [app insertItemWithTitle:@"About Bloom" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@"" atIndex:0];
    static GRSettings *target;
    target = [GRSettings new];
    [app insertItem:[NSMenuItem separatorItem] atIndex:1];
    [app insertItemWithTitle:@"Settings\u2026" action:@selector(open:) keyEquivalent:@"," atIndex:2].target = target;
}
// For the lab test: a real key press sent to our own window, through the menu bar like any other.
void gr_test_key(const uint8_t *p, size_t n) {
    NSString *k = str(p, n);
    for (NSNumber *t in @[ @(NSEventTypeKeyDown), @(NSEventTypeKeyUp) ])
        [NSApp postEvent:[NSEvent keyEventWithType:t.unsignedIntegerValue location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:NSApp.windows.firstObject.windowNumber context:nil characters:k charactersIgnoringModifiers:k isARepeat:NO keyCode:6] atStart:NO];
}
int32_t gr_is_small(void) { return getenv("GR_SMALL") != NULL; }
void gr_test_resize(uint32_t w, uint32_t h) { // the same path as dragging the window's corner
    NSWindow *win = nil;
    for (NSWindow *x in NSApp.windows) if (x.isVisible && x.styleMask & NSWindowStyleMaskResizable) win = x;
    NSRect f = [win frameRectForContentRect:NSMakeRect(0, 0, w, h)]; f.origin = NSMakePoint(20, 110); // clear of the Dock
    [win setFrame:f display:YES];
}
int32_t gr_is_sizetest(void) { return getenv("GR_SIZETEST") != NULL; }
int32_t gr_is_labtest(void) { const char *t = getenv("GR_LABTEST"); return !t ? 0 : !strcmp(t, "library") ? 2 : !strcmp(t, "film") ? 3 : !strcmp(t, "sheets") ? 4 : !strcmp(t, "loupe") ? 5 : !strcmp(t, "shortcuts") ? 6 : !strcmp(t, "shelf") ? 7 : !strcmp(t, "table") ? 8 : !strcmp(t, "nav") ? 9 : !strcmp(t, "window") ? 10 : !strcmp(t, "tone") ? 11 : !strcmp(t, "files") ? 12 : !strcmp(t, "flight") ? 13 : !strcmp(t, "glass") ? 14 : !strcmp(t, "promo") ? 15 : !strcmp(t, "fold") ? 16 : !strcmp(t, "places") ? 17 : !strcmp(t, "import") ? 18 : !strcmp(t, "promo-import") ? 19 : 1; }
void gr_log(const uint8_t *p, size_t n) { NSLog(@"gr: %@", str(p, n)); }

void gr_ble_start(void) {
    if (!loc) loc = [CLLocationManager new];
    if (loc.authorizationStatus == kCLAuthorizationStatusNotDetermined) [loc requestWhenInUseAuthorization];
    [ble start];
}
int32_t gr_ble_state(void) { return ble->state; }
int32_t gr_ble_battery(void) { return ble->battery; }
void gr_ble_set_ap(int32_t on) { [ble setAP:on != 0]; }
int32_t gr_ble_ap(void) { return ble->ap; }
void gr_ble_stop(void) { [ble stop]; }

uint64_t gr_text(int32_t which, uint8_t *out, size_t cap) {
    NSString *s;
    if (which == 4) { [copy_lock lock]; s = copy_error ?: @""; [copy_lock unlock]; }
    else s = [ble get:@[ @"model", @"firmware", @"ssid", @"error" ][which & 3]];
    const char *u = s.UTF8String; size_t n = strlen(u);
    if (n > cap) n = cap;
    memcpy(out, u, n);
    return n;
}

static uint32_t wifi_ip(void) { // IPv4 of the Wi-Fi interface, host order, 0 if none
    const char *name = CWWiFiClient.sharedWiFiClient.interface.interfaceName.UTF8String;
    struct ifaddrs *all, *i; uint32_t ip = 0;
    if (!name || getifaddrs(&all)) return 0;
    for (i = all; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && !strcmp(i->ifa_name, name))
            ip = ntohl(((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr);
    freeifaddrs(all);
    return ip;
}
static BOOL on_camera_net(uint32_t ip) { return (ip >> 8) == 0xC0A800; }

static BOOL wait_camera_ip(void) {
    for (int k = 0; k < 40 && !on_camera_net(wifi_ip()); k++) usleep(250000);
    return on_camera_net(wifi_ip());
}
static NSString *wifi_tool(NSArray<NSString *> *args) { // macOS's networksetup; nil if it couldn't run
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/networksetup"];
    t.arguments = args;
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out; t.standardError = out;
    if (![t launchAndReturnError:nil]) return nil;
    NSData *d = [out.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}
static BOOL networksetup(NSArray<NSString *> *args) { // it exits 0 even on failure, but then prints why
    NSString *said = wifi_tool(args);
    NSLog(@"gr: networksetup %@: %@", args[0], said);
    return said && said.length == 0;
}

static void join(NSString *ssid, NSString *pass, int tries) {
    CWInterface *w = CWWiFiClient.sharedWiFiClient.interface;
    NSError *e = nil;
    if (!w.powerOn) { [ble set:@"error" to:@"Wi-Fi is off on this Mac."]; wifi_state = -1; return; }
    // Written down first: if the app dies while on the camera's network, the next launch cleans up.
    BOOL known = [wifi_tool(@[ @"-listpreferredwirelessnetworks", w.interfaceName ]) containsString:[@"\t" stringByAppendingString:ssid]];
    if (!known) { [NSUserDefaults.standardUserDefaults setObject:ssid forKey:@"cameraNetwork"]; [NSUserDefaults.standardUserDefaults synchronize]; }
    ours = YES;
    // A scan takes seconds, and asking again too soon answers "Resource busy".
    for (int i = 0; i < tries && wifi_state == 1; i++) {
        if (i) sleep(3);
        e = nil;
        CWNetwork *n = [w scanForNetworksWithName:ssid error:&e].anyObject;
        NSLog(@"gr: wifi try %d found=%d %@", i, n != nil, e.localizedDescription ?: @"");
        if (n) {
            if ([w associateToNetwork:n password:pass error:&e] && wait_camera_ip()) { wifi_state = 2; return; }
            NSLog(@"gr: wifi join: %@", e);
        }
        if (i >= 1) { // CoreWLAN can't see it (often no Location permission): let macOS's own tool join
            if (networksetup(@[ @"-setairportnetwork", w.interfaceName, ssid, pass ]) && wait_camera_ip()) { wifi_state = 2; return; }
        }
    }
    if (wifi_state != 1) return;
    [ble set:@"error" to:[NSString stringWithFormat:@"Couldn't join %@. %@", ssid, e.localizedDescription ?: @"Its Wi-Fi didn't appear."]];
    wifi_state = -1;
}
void gr_wifi_join(void) {
    wifi_state = 1;
    __block NSString *ssid, *pass;
    dispatch_sync(ble->q, ^{ ssid = [ble get:@"ssid"]; pass = ble->pass; });
    dispatch_async(wifiq, ^{ join(ssid, pass, 6); });
}
int32_t gr_wifi_state(void) { return wifi_state; }

// If Bluetooth just turned the camera's Wi-Fi off, macOS normally rejoins the usual network itself.
static void leave(void) {
    int patience = ble->state == BLE_READY ? 10 : 0; // without Bluetooth the camera's Wi-Fi stays on
    if (!ours) { wifi_state = 0; return; } // never touch a network the app didn't join
    NSString *cam = [NSUserDefaults.standardUserDefaults stringForKey:@"cameraNetwork"];
    if (cam) networksetup(@[ @"-removepreferredwirelessnetwork", CWWiFiClient.sharedWiFiClient.interface.interfaceName, cam ]);
    ours = NO;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"cameraNetwork"];
    for (int i = 0; i < 24; i++) {
        uint32_t ip = wifi_ip();
        if (ip && !on_camera_net(ip)) { wifi_state = 0; return; }
        if (i == patience) { // it didn't: cycle Wi-Fi so it auto-joins
            CWInterface *w = CWWiFiClient.sharedWiFiClient.interface;
            [w disassociate];
            [w setPower:NO error:nil]; sleep(1); [w setPower:YES error:nil];
        }
        usleep(500000);
    }
    wifi_state = 0;
}
void gr_wifi_leave(void) { wifi_state = 3; dispatch_async(wifiq, ^{ leave(); }); }

// On quit: never leave the Mac stranded on the camera's network.
void gr_shutdown(void) {
    if (usb->cam) [usb->cam requestCloseSession];
    if (wifi_state == 0 && ble->ap == 0) { [ble stop]; return; }
    [ble setAP:NO];
    for (int i = 0; i < 20 && ble->ap; i++) usleep(200000);
    wifi_state = 3;
    dispatch_sync(wifiq, ^{ leave(); });
    [ble stop];
    dispatch_sync(ble->q, ^{});
}

static int64_t next_size;
void gr_expect(uint64_t size) { next_size = (int64_t)size; } // size of the original asked for next
void gr_clear_error(void) { [copy_lock lock]; copy_error = nil; [copy_lock unlock]; }
uint32_t gr_http_get(const uint8_t *p, size_t pn, const uint8_t *d, size_t dn, int32_t wants) {
    uint32_t slot = next_req++ % MAX_REQ;
    reqs[slot].state = 0; reqs[slot].got = 0; reqs[slot].usb = use_usb; reqs[slot].expect = next_size;
    if (use_usb) { [usb get:str(p, pn) to:str(d, dn) slot:slot]; return slot; }
    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:str(p, pn)]];
    if (!url) { reqs[slot].state = -1; return slot; }
    NSURLSessionDownloadTask *t = [session downloadTaskWithURL:url];
    @synchronized(dests) { dests[@(t.taskIdentifier)] = @[ @(slot), str(d, dn), @(wants) ]; }
    [t resume];
    return slot;
}
uint32_t gr_slot(void) { // a request someone else answers
    uint32_t slot = next_req++ % MAX_REQ;
    reqs[slot].state = 0; reqs[slot].got = 0; reqs[slot].usb = NO;
    return slot;
}
void gr_slot_end(uint32_t slot, int32_t ok) { reqs[slot % MAX_REQ].state = ok ? 1 : -1; }
int32_t gr_http_state(uint32_t h) { return reqs[h % MAX_REQ].state; }
uint64_t gr_http_got(uint32_t h) { return (uint64_t)reqs[h % MAX_REQ].got; }

// Decodes an image upright and centre-crops it to w x h straight RGBA.
// The whole photo upright, as large as fits in w x h. Answers its size there, width << 16 | height, or 0.
int32_t gr_thumb(const uint8_t *p, size_t pn, uint8_t *out, size_t cap, uint32_t w, uint32_t h) {
    @autoreleasepool {
        if (cap < (size_t)w * h * 4) return 0;
        NSURL *u = [NSURL fileURLWithPath:str(p, pn)];
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
        if (!src) return 0;
        NSDictionary *o = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
                             (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
                             (id)kCGImageSourceThumbnailMaxPixelSize : @(MAX(w, h) * 2) };
        CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)o);
        CFRelease(src);
        if (!img) return 0;
        double iw = CGImageGetWidth(img), ih = CGImageGetHeight(img), k = MIN(w / iw, h / ih);
        w = MAX(1, (uint32_t)lround(iw * k)); h = MAX(1, (uint32_t)lround(ih * k));
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        memset(out, 0, (size_t)w * h * 4);
        CGContextRef c = CGBitmapContextCreate(out, w, h, 8, w * 4, cs, (uint32_t)kCGImageAlphaPremultipliedLast);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        CGContextRelease(c); CGColorSpaceRelease(cs); CGImageRelease(img);
        return (int32_t)(w << 16 | h);
    }
}
void gr_reveal(const uint8_t *p, size_t n) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:str(p, n) isDirectory:YES]];
}
