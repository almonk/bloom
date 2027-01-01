// Film Lab host: decodes photos to linear light, runs film.metal on the GPU and writes the results.
// The film model itself (which constants go in) belongs to lab.blood.
#import <Accelerate/Accelerate.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#include <stdatomic.h>

// Moves a finished photo into place without ever replacing one: if the name is taken it becomes "name 2.jpg", "name 3.jpg"...
static BOOL publish_new(NSURL *from, NSString *dest) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = dest.stringByDeletingLastPathComponent, *stem = dest.stringByDeletingPathExtension, *ext = dest.pathExtension;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSString *part = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.part", NSUUID.UUID.UUIDString]];
    if (![fm moveItemAtPath:from.path toPath:part error:nil]) return NO; // same volume from here on
    for (int n = 1; n < 10000; n++) {
        NSString *to = n == 1 ? dest : [NSString stringWithFormat:@"%@ %d.%@", stem, n, ext];
        if (renamex_np(part.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
        if (errno != EEXIST) break;
    }
    [fm removeItemAtPath:part error:nil];
    return NO;
}
#define SLOTS 8192
#define PARAMS 1822
// Spread of a diffusion filter as a share of the longer side: estimates, no maker publishes it.
#define VEIL_NEAR 0.004
#define VEIL_FAR 0.016
#include <sys/stdio.h>
static NSString *str(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

static void measure(NSData *d);
void loupe_keep(uint32_t job, NSData *d, uint32_t w, uint32_t h); // loupe.m
// A request is known by a handle, never just its slot, so a late worker can't answer someone else's question.
typedef struct { uint32_t id, w, h; int state; BOOL running; NSData *pixels; } Job; // 0 pending, 1 done, -1 failed, -2 superseded
static Job jobs[SLOTS];
static uint32_t next_job;
static NSLock *lock;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static NSDictionary<NSString *, id<MTLComputePipelineState>> *pipes;
static CIContext *ci;
static CGColorSpaceRef linear_srgb, p3, srgb;
static dispatch_queue_t preview_q, thumb_q, export_q, loupe_q;
static _Atomic uint32_t preview_gen, loupe_gen;
static NSCache<NSString *, id<MTLTexture>> *cache;

typedef struct { simd_float2 origin; float pitch, seed; simd_float2 photo, corner, frame, turn; } Region;
typedef struct { simd_float4 r0, r1, r2, paper; simd_int2 at, size; } Finish;
typedef struct { simd_float2 centre, first, turn; float outside; int quarters; } Place;
static const Finish TO_SRGB = { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 } };
static const Finish TO_P3 = { { .8224621f, .1775380f, 0, 0 }, { .0331941f, .9668058f, 0, 0 }, { .0170827f, .0723974f, .9105199f, 0 } };

static NSString *resource(NSString *name) {
    NSString *p = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:name];
    if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    return [@"resources" stringByAppendingPathComponent:name]; // running from the source tree
}

int32_t lab_init(void) {
    lock = [NSLock new];
    dev = MTLCreateSystemDefaultDevice();
    queue = [dev newCommandQueue];
    NSError *e = nil;
    NSString *src = [NSString stringWithContentsOfFile:resource(@"film.metal") encoding:NSUTF8StringEncoding error:&e];
    id<MTLLibrary> lib = src ? [dev newLibraryWithSource:src options:nil error:&e] : nil;
    NSMutableDictionary *all = [NSMutableDictionary new];
    for (NSString *n in @[ @"place", @"expose", @"veil", @"halate", @"inhibit", @"noise", @"develop", @"finish" ]) {
        id<MTLFunction> f = [lib newFunctionWithName:n];
        id<MTLComputePipelineState> s = f ? [dev newComputePipelineStateWithFunction:f error:&e] : nil;
        if (!s) { NSLog(@"lab: %@: %@", n, e); return 0; }
        all[n] = s;
    }
    pipes = all;
    linear_srgb = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    ci = [CIContext contextWithMTLDevice:dev options:@{ kCIContextWorkingColorSpace : (__bridge id)linear_srgb,
        kCIContextWorkingFormat : @(kCIFormatRGBAh), kCIContextCacheIntermediates : @NO }];
    cache = [NSCache new];
    cache.totalCostLimit = 2ull << 30;
    dispatch_queue_attr_t hi = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    dispatch_queue_attr_t lo = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
    preview_q = dispatch_queue_create("gr.lab.preview", hi);
    thumb_q = dispatch_queue_create("gr.lab.thumb", lo);
    export_q = dispatch_queue_create("gr.lab.export", lo);
    loupe_q = dispatch_queue_create("gr.lab.loupe", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return 1;
}
// One of resources/icons drawn px by px, as straight RGBA from the top row down. With an edge, the icon sits that far in, and
// throws a tight shadow into it: a dark line close round the shape and a short, hard one below, sized for a point of `pt` pixels.
int32_t lab_icon(const uint8_t *n, size_t nn, uint32_t px, uint32_t edge, float pt, uint8_t *out, size_t cap) {
    NSURL *u = [NSBundle.mainBundle URLForResource:str(n, nn) withExtension:@"png" subdirectory:@"icons"];
    CGImageSourceRef src = u ? CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL) : NULL;
    CGImageRef im = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (src) CFRelease(src);
    if ([str(n, nn) isEqual:@"app-photos"]) { // the Photos app's own, which everyone knows
        NSRect r = NSMakeRect(0, 0, 128, 128);
        im = CGImageRetain([[NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Photos.app"] CGImageForProposedRect:&r context:nil hints:nil]);
    }
    if (!im) return 0;
    size_t row = (size_t)px * 4;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = row * px <= cap ? CGBitmapContextCreate(out, px, px, 8, row, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
    if (c) {
        memset(out, 0, row * px);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGRect at = CGRectInset(CGRectMake(0, 0, px, px), edge, edge);
        // Only the shadow: the icon that throws it is out of the picture, so its own soft edges aren't drawn twice.
        if (edge) for (int k = 0; k < 2; k++) {
            CGFloat away = px * 4.0, black[4] = { 0, 0, 0, k ? 0.75 : 0.85 };
            CGColorRef ink = CGColorCreate(rgb, black);
            CGContextSaveGState(c);
            CGContextSetShadowWithColor(c, CGSizeMake(away, k ? 0 : -pt), (k ? 0.75 : 1.5) * pt, ink);
            CGContextDrawImage(c, CGRectOffset(at, -away, 0), im);
            CGContextRestoreGState(c); CGColorRelease(ink);
        }
        CGContextDrawImage(c, at, im);
        for (size_t i = 0; i < row * px; i += 4) for (int k = 0, a = out[i + 3]; a && k < 3; k++) out[i + k] = (uint8_t)MIN(255, (out[i + k] * 255 + a / 2) / a);
        CGContextRelease(c);
    }
    CGColorSpaceRelease(rgb); CGImageRelease(im);
    return c != NULL;
}

uint64_t lab_resource(const uint8_t *n, size_t nn, uint8_t *out, size_t cap) {
    const char *u = resource(str(n, nn)).UTF8String; size_t len = strlen(u);
    if (len > cap) return 0;
    memcpy(out, u, len); return len;
}

static id<MTLTexture> texture(NSUInteger w, NSUInteger h, MTLPixelFormat f, MTLStorageMode m) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    d.storageMode = m;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    if (!t) [NSException raise:@"memory" format:@"no room for a %lu x %lu picture", (unsigned long)w, (unsigned long)h]; // caught where the job runs
    return t;
}
static BOOL is_raw(NSString *path) { return [@[ @"dng", @"raf" ] containsObject:path.pathExtension.lowercaseString]; }

// How many stops a Fujifilm RAF was held back. For Dynamic Range 200% and 400%, and at the top of Auto ISO, the camera exposes the sensor
// for less and brightens only its own JPEG. It writes by how much in the RAF, where -0.72 is an ordinary photo; Apple's decoder leaves it be.
static float raf_lift(NSString *path) {
    if (![path.pathExtension.lowercaseString isEqual:@"raf"]) return 0;
    NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
    const uint8_t *b = d.bytes;
    if (d.length < 100 || memcmp(b, "FUJIFILMCCD-RAW ", 16)) return 0;
    char model[33] = { 0 };
    memcpy(model, b + 28, 32);
    if (strcmp(model, "X-T5") && strcmp(model, "X-T50")) return 0; // others may count from another number
    uint64_t at = OSReadBigInt32(b, 92), end = MIN(at + OSReadBigInt32(b, 96), d.length);
    if (at + 4 > end) return 0;
    uint32_t n = OSReadBigInt32(b, at);
    at += 4;
    for (uint32_t i = 0; i < n && at + 4 <= end; i++) {
        uint16_t tag = OSReadBigInt16(b, at), len = OSReadBigInt16(b, at + 2);
        at += 4;
        if (at + len > end) return 0;
        if (tag == 0x9650 && len == 4) { // RawExposureBias, a signed fraction
            int16_t over = (int16_t)OSReadBigInt16(b, at), under = (int16_t)OSReadBigInt16(b, at + 2);
            return under ? MIN(MAX(-0.72f - (float)over / under, 0), 3) : 0;
        }
        at += len;
    }
    return 0;
}
float lab_raf_lift(const uint8_t *path, size_t pn) { @autoreleasepool { return raf_lift(str(path, pn)); } }

static NSString *cache_key(NSString *path, uint32_t edge, NSDate *when) { return [NSString stringWithFormat:@"%@|%u|%f", path, edge, when.timeIntervalSince1970]; }

// The Loupe visits many photos at full size, 200 MB each, so only its last three stay decoded.
static void loupe_visit(NSString *path) {
    static NSMutableArray<NSString *> *seen; // touched only on loupe_q
    if (!seen) seen = [NSMutableArray new];
    NSString *key = cache_key(path, 0, [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate]);
    [seen removeObject:key]; [seen addObject:key];
    if (seen.count > 3) { [cache removeObjectForKey:seen[0]]; [seen removeObjectAtIndex:0]; }
}

// The photo upright in linear sRGB (values outside 0...1 allowed), longest edge at most `edge` (0 = full size).
static id<MTLTexture> load_now(NSString *path, uint32_t edge) {
    NSDate *when = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    NSString *key = cache_key(path, edge, when);
    id<MTLTexture> hit = [cache objectForKey:key];
    if (hit) return hit;
    NSURL *url = [NSURL fileURLWithPath:path];
    CIImage *im = nil;
    if (is_raw(path)) {
        CIRAWFilter *f = [CIRAWFilter filterWithImageURL:url];
        f.boostAmount = 0; f.boostShadowAmount = 0; f.gamutMappingEnabled = NO; // scene light, no camera look
        f.extendedDynamicRangeAmount = 1;
        im = f.outputImage;
        float lift = raf_lift(path);
        if (im && lift > 0) im = [im imageByApplyingFilter:@"CIExposureAdjust" withInputParameters:@{ kCIInputEVKey : @(lift) }];
    } else im = [CIImage imageWithContentsOfURL:url options:@{ kCIImageApplyOrientationProperty : @YES }];
    if (!im || CGRectIsInfinite(im.extent) || CGRectIsEmpty(im.extent)) return nil;
    double w = im.extent.size.width, h = im.extent.size.height, k = MIN(1.0, (edge ? edge : 15000) / MAX(w, h)); // the GPU's limit is 16384 with room around the edge
    if (k < 1) {
        CIFilter *s = [CIFilter filterWithName:@"CILanczosScaleTransform"];
        [s setValue:[im imageByClampingToExtent] forKey:kCIInputImageKey];
        [s setValue:@(k) forKey:kCIInputScaleKey]; [s setValue:@1 forKey:kCIInputAspectRatioKey];
        CGRect box = im.extent;
        im = s.outputImage;
        im = [im imageByApplyingTransform:CGAffineTransformMakeTranslation(-box.origin.x * k, -box.origin.y * k)];
    } else im = [im imageByApplyingTransform:CGAffineTransformMakeTranslation(-im.extent.origin.x, -im.extent.origin.y)];
    NSUInteger tw = MAX(1, (NSUInteger)floor(w * k + 1e-6)), th = MAX(1, (NSUInteger)floor(h * k + 1e-6));
    id<MTLTexture> t = texture(tw, th, MTLPixelFormatRGBA16Float, MTLStorageModePrivate);
    CIRenderDestination *d = [[CIRenderDestination alloc] initWithMTLTexture:t commandBuffer:nil];
    d.colorSpace = linear_srgb; d.flipped = YES;
    NSError *e = nil;
    CIRenderTask *task = [ci startTaskToRender:im fromRect:CGRectMake(0, 0, tw, th) toDestination:d atPoint:CGPointZero error:&e];
    if (!task || ![task waitUntilCompletedAndReturnError:&e]) { NSLog(@"lab: decode %@", e); return nil; }
    [cache setObject:t forKey:key cost:tw * th * 8];
    return t;
}

static id<MTLTexture> load(NSString *path, uint32_t edge) {
    @try { return load_now(path, edge); } @catch (NSException *e) { NSLog(@"lab: %@", e); return nil; }
}

// The full-size photo at a half or a quarter, for pictures that will be shrunk at least that much anyway.
static id<MTLTexture> load_part(NSString *path, uint32_t part) {
    if (part < 2) return load(path, 0);
    NSString *key = cache_key(path, UINT32_MAX - part, [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate]);
    id<MTLTexture> t = [cache objectForKey:key];
    if (t) return t;
    id<MTLTexture> all = load(path, 0);
    if (!all) return nil;
    @try {
        t = texture(MAX(1, all.width / part), MAX(1, all.height / part), all.pixelFormat, MTLStorageModePrivate);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        MPSImageLanczosScale *z = [[MPSImageLanczosScale alloc] initWithDevice:dev];
        z.edgeMode = MPSImageEdgeModeClamp;
        [z encodeToCommandBuffer:cb sourceTexture:all destinationTexture:t];
        [cb commit]; [cb waitUntilCompleted];
        if (cb.error) { NSLog(@"lab: gpu %@", cb.error); return nil; }
    } @catch (NSException *e) { NSLog(@"lab: %@", e); return nil; }
    [cache setObject:t forKey:key cost:t.width * t.height * 8];
    return t;
}

// Decodes a photo at full size once it has been on show for a moment, so zooming into it needn't wait.
static _Atomic uint32_t ready_gen;
void lab_ready(const uint8_t *path, size_t pn) {
    NSString *file = str(path, pn);
    uint32_t gen = ++ready_gen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), loupe_q, ^{
        if (gen != ready_gen) return;
        @autoreleasepool { loupe_visit(file); load(file, 0); }
    });
}

static void run(id<MTLCommandBuffer> cb, NSString *pipe, NSArray<id<MTLTexture>> *tex, const void *p, size_t pn, const void *r, size_t rn) {
    id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder];
    id<MTLComputePipelineState> s = pipes[pipe];
    [c setComputePipelineState:s];
    for (NSUInteger i = 0; i < tex.count; i++) [c setTexture:tex[i] atIndex:i];
    if (pn > 4096) { id<MTLBuffer> b = [dev newBufferWithBytes:p length:pn options:0]; if (b) [c setBuffer:b offset:0 atIndex:0]; else [c setBytes:p length:4096 atIndex:0]; }
    else if (pn) [c setBytes:p length:pn atIndex:0];
    if (rn) [c setBytes:r length:rn atIndex:1];
    id<MTLTexture> out = tex.lastObject;
    NSUInteger tw = s.threadExecutionWidth;
    [c dispatchThreads:MTLSizeMake(out.width, out.height, 1) threadsPerThreadgroup:MTLSizeMake(tw, s.maxTotalThreadsPerThreadgroup / tw, 1)];
    [c endEncoding];
}
static id<MTLTexture> blur(id<MTLCommandBuffer> cb, id<MTLTexture> t, float sigma) {
    if (sigma < 0.25f) return t;
    int passes = MAX(1, (int)ceilf(sigma * sigma / (160.0f * 160.0f))); // repeated blurs add up in squares
    MPSImageGaussianBlur *g = [[MPSImageGaussianBlur alloc] initWithDevice:dev sigma:sigma / sqrtf(passes)];
    g.edgeMode = MPSImageEdgeModeClamp;
    for (int i = 0; i < passes; i++) {
        id<MTLTexture> o = texture(t.width, t.height, t.pixelFormat, MTLStorageModePrivate);
        [g encodeToCommandBuffer:cb sourceTexture:t destinationTexture:o];
        t = o;
    }
    return t;
}

// How a photo sits in its output. Matches GEOMETRY in lab.blood.
enum { G_X, G_Y, G_W, G_H, G_ANGLE, G_ASPECT, G_BORDER, G_AX, G_AY, G_OUTW, G_OUTH, G_SRGB, G_WHOLE, G_QUARTERS, GEOMETRY };
// The photo's size once turned the way it is wanted.
static CGSize upright(double w, double h, const float *g) { return (int)g[G_QUARTERS] % 2 ? CGSizeMake(h, w) : CGSizeMake(w, h); }

// Runs the whole process. `view`, in pixels of the finished crop, limits the work to one window of it.
static NSData *render(id<MTLTexture> src, const float *p, const float *g, CGRect view, const Finish *space, uint32_t *rw, uint32_t *rh) {
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        CGSize stood = upright(src.width, src.height, g);
        double W = stood.width, H = stood.height, full = MAX(W, H);
        CGRect crop = CGRectMake(g[G_X] * W, g[G_Y] * H, g[G_W] * W, g[G_H] * H);
        double aspect = g[G_ASPECT];
        if (aspect > 0 && g[G_BORDER] < 0.5) { // trim to the output shape around the chosen point
            double w = MIN(crop.size.width, crop.size.height * aspect), h = w / aspect;
            crop = CGRectMake(crop.origin.x + (crop.size.width - w) * g[G_AX], crop.origin.y + (crop.size.height - h) * g[G_AY], w, h);
        }
        double cw = MAX(1, round(crop.size.width)), ch = MAX(1, round(crop.size.height)), x0 = round(crop.origin.x), y0 = round(crop.origin.y);
        CGRect all = CGRectMake(0, 0, cw, ch), want = CGRectIsEmpty(view) ? all : CGRectIntegral(CGRectIntersection(view, all));
        // Light from outside the crop still scattered on the film, so expose three sigmas of the widest blurs around it.
        double margin = p ? ceil(3 * (2.2 * p[41] + p[49]) * full / p[46]) + 4 : 0;
        if (p && p[51] > 0) margin += ceil(3 * VEIL_FAR * full); // the later blurs reach beyond it
        CGRect area = CGRectInset(want, -margin, -margin);
        NSUInteger w = area.size.width, h = area.size.height;
        id<MTLTexture> (^tmp)(void) = ^{ return texture(w, h, MTLPixelFormatRGBA16Float, MTLStorageModePrivate); };
        id<MTLTexture> in = tmp(), out = in;
        Place at = { { W / 2, H / 2 }, { x0 + area.origin.x, y0 + area.origin.y }, { cosf(g[G_ANGLE]), sinf(g[G_ANGLE]) }, g[G_WHOLE], (int)g[G_QUARTERS] };
        if (fabsf(g[G_ANGLE]) < 1e-5f) at.turn = (simd_float2){ 1, 0 };
        run(cb, @"place", @[ src, in ], &at, sizeof at, NULL, 0);
        if (p) {
            size_t pn = PARAMS * sizeof(float);
            Region r = { { (float)(x0 + area.origin.x), (float)(y0 + area.origin.y) }, p[46] / full, p[50], { W, H }, { x0, y0 }, { cw, ch }, at.turn };
            id<MTLTexture> e = tmp();
            run(cb, @"expose", @[ in, e ], p, pn, NULL, 0);
            if (p[51] > 0) {
                id<MTLTexture> o = tmp();
                run(cb, @"veil", @[ e, blur(cb, e, VEIL_NEAR * full), blur(cb, e, VEIL_FAR * full), o ], p, pn, NULL, 0);
                e = o;
            }
            e = blur(cb, e, p[48] / r.pitch);
            if (p[38] > 0.0005f) {
                id<MTLTexture> o = tmp();
                run(cb, @"halate", @[ e, blur(cb, e, p[41] / r.pitch), blur(cb, e, 2.2f * p[41] / r.pitch), o ], p, pn, NULL, 0);
                e = o;
            }
            id<MTLTexture> inh = tmp(), n = tmp(), c = tmp();
            run(cb, @"inhibit", @[ e, inh ], p, pn, NULL, 0);
            inh = blur(cb, inh, p[49] / r.pitch);
            // Gaussian equivalent of a dye cloud of diameter d is 0.32 d; the rest is the pixel's own averaging.
            Region r2 = r; r2.seed += 101;
            run(cb, @"noise", @[ n ], NULL, 0, &r, sizeof r);
            run(cb, @"noise", @[ c ], NULL, 0, &r2, sizeof r2);
            n = blur(cb, n, hypotf(0.32f * p[45] / r.pitch, 0.29f));
            c = blur(cb, c, hypotf(0.32f * 2.3f * p[45] / r.pitch, 0.29f));
            out = tmp();
            run(cb, @"develop", @[ e, inh, n, c, out ], p, pn, &r, sizeof r);
        }
        // The picture's own size in the output, then the canvas around it.
        double pw = want.size.width, ph = want.size.height, ow = pw, oh = ph;
        if (g[G_OUTW] > 0) { ow = g[G_OUTW]; oh = g[G_OUTH]; pw = ow; ph = oh; }
        if (aspect > 0 && g[G_BORDER] > 0.5) {
            if (g[G_OUTW] <= 0) { ow = MAX(want.size.width, want.size.height * aspect); oh = ow / aspect; }
            double inset = 0.045 * MIN(ow, oh), k = MIN((ow - 2 * inset) / want.size.width, (oh - 2 * inset) / want.size.height);
            pw = want.size.width * k; ph = want.size.height * k;
        }
        ow = MAX(1, round(ow)); oh = MAX(1, round(oh)); pw = MAX(1, round(pw)); ph = MAX(1, round(ph));
        Finish m = *space;
        m.paper = g[G_BORDER] > 1.5 ? (simd_float4){ 0, 0, 0, 1 } : (simd_float4){ 1, 1, 1, 1 };
        m.at = (simd_int2){ (int)round((ow - pw) / 2), (int)round((oh - ph) / 2) };
        m.size = (simd_int2){ (int)pw, (int)ph };
        NSUInteger mx = want.origin.x - area.origin.x, my = want.origin.y - area.origin.y;
        id<MTLTexture> pic = texture(want.size.width, want.size.height, MTLPixelFormatRGBA16Float, MTLStorageModePrivate);
        id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
        [b copyFromTexture:out sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(mx, my, 0) sourceSize:MTLSizeMake(pic.width, pic.height, 1)
                 toTexture:pic destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [b endEncoding];
        if (pic.width != (NSUInteger)pw || pic.height != (NSUInteger)ph) { // scale the finished print in linear light, as a scanner would see it
            id<MTLTexture> small = texture(pw, ph, MTLPixelFormatRGBA16Float, MTLStorageModePrivate);
            MPSImageLanczosScale *z = [[MPSImageLanczosScale alloc] initWithDevice:dev];
            z.edgeMode = MPSImageEdgeModeClamp;
            [z encodeToCommandBuffer:cb sourceTexture:pic destinationTexture:small];
            pic = small;
        }
        id<MTLTexture> fin = texture(ow, oh, MTLPixelFormatRGBA8Unorm, MTLStorageModeShared);
        run(cb, @"finish", @[ pic, fin ], &m, sizeof m, NULL, 0);
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error) { NSLog(@"lab: gpu %@", cb.error); return nil; }
        NSMutableData *d = [NSMutableData dataWithLength:fin.width * fin.height * 4];
        [fin getBytes:d.mutableBytes bytesPerRow:fin.width * 4 fromRegion:MTLRegionMake2D(0, 0, fin.width, fin.height) mipmapLevel:0];
        *rw = (uint32_t)fin.width; *rh = (uint32_t)fin.height;
        return d;
    }
}

// Running out of graphics memory fails one photo, not the app.
static NSData *safely(id<MTLTexture> t, const float *p, const float *g, CGRect view, const Finish *f, uint32_t *w, uint32_t *h) {
    @try { return render(t, p, g, view, f, w, h); }
    @catch (NSException *e) { NSLog(@"lab: %@", e); [cache removeAllObjects]; return nil; }
}

static uint32_t new_job(void) {
    [lock lock];
    do next_job++; while (jobs[next_job % SLOTS].running || next_job < SLOTS); // handles below SLOTS are never used
    uint32_t id = next_job;
    jobs[id % SLOTS] = (Job){ .id = id, .running = YES };
    [lock unlock];
    return id;
}
static BOOL wanted(uint32_t id) { [lock lock]; BOOL y = jobs[id % SLOTS].id == id; [lock unlock]; return y; }
static void finish_job(uint32_t id, int state, NSData *pixels, uint32_t w, uint32_t h) {
    [lock lock];
    Job *j = &jobs[id % SLOTS];
    j->running = NO;
    if (j->id == id) { j->state = state; j->pixels = pixels; j->w = w; j->h = h; }
    [lock unlock];
}
void lab_cancel(uint32_t id) {
    [lock lock];
    Job *j = &jobs[id % SLOTS];
    if (j->id == id) { j->id = 0; j->pixels = nil; }
    [lock unlock];
}
static NSData *copy_params(const float *p, size_t n) { return n >= PARAMS ? [NSData dataWithBytes:p length:n * sizeof(float)] : nil; }

// kind 0: main preview, only the newest matters. kind 1: thumbnails. kind 2: the Loupe's close-up, newest only.
// For a preview, w x h > 0 shows that window of the full-size crop centred on (cx, cy), in 0...1. `edge` is then the
// percentage to shrink it to, or 0.
uint32_t lab_render(int32_t kind, const uint8_t *path, size_t pn, const float *p, size_t n, const float *geo, size_t gn, uint32_t edge, uint32_t w, uint32_t h, float cx, float cy) {
    uint32_t s = new_job();
    NSString *file = str(path, pn);
    NSData *params = copy_params(p, n), *shape = gn >= GEOMETRY ? [NSData dataWithBytes:geo length:gn * sizeof(float)] : nil;
    uint32_t gen = kind == 0 ? ++preview_gen : kind == 2 ? ++loupe_gen : 0;
    dispatch_async(kind == 0 ? preview_q : kind == 2 ? loupe_q : thumb_q, ^{
        @autoreleasepool {
            if (!wanted(s) || (kind == 0 && gen != preview_gen) || (kind == 2 && gen != loupe_gen)) { finish_job(s, -2, nil, 0, 0); return; }
            if (kind == 2) loupe_visit(file);
            BOOL zoom = w > 0;
            const float *g = shape.bytes;
            // A tight crop needs a bigger decode to stay sharp; the second decode size is cached like the first.
            uint32_t need = g && !zoom && MAX(g[G_W], g[G_H]) < 0.55f ? edge * 2 : edge;
            uint32_t part = !zoom || edge == 0 || edge > 50 ? 1 : edge > 25 ? 2 : 4;
            id<MTLTexture> t = !g ? nil : zoom ? load_part(file, part) : load(file, need);
            CGRect view = CGRectZero;
            float shot[GEOMETRY];
            if (t && zoom) { // the window is reckoned at full size, in steps of `part`: Lab.window_at in navigator.blood does the same
                id<MTLTexture> all = part > 1 ? load(file, 0) : t;
                CGSize big = upright(all ? all.width : t.width * part, all ? all.height : t.height * part, g), small = upright(t.width, t.height, g);
                double fw = big.width, fh = big.height, kx = small.width / fw, ky = small.height / fh;
                double W = round(g[G_W] * fw), H = round(g[G_H] * fh), vw = MIN(w, W), vh = MIN(h, H);
                double x = floor(MIN(MAX(cx * W - vw / 2, 0), W - vw)), y = floor(MIN(MAX(cy * H - vh / 2, 0), H - vh));
                x = floor(x / part) * part; y = floor(y / part) * part;
                view = CGRectMake(round(x * kx), round(y * ky), MAX(1, round(vw * kx)), MAX(1, round(vh * ky)));
                if (edge > 0 && edge < 100) {
                    memcpy(shot, g, sizeof shot);
                    shot[G_OUTW] = MAX(1, round(vw * edge / 100)); shot[G_OUTH] = MAX(1, round(vh * edge / 100));
                    g = shot;
                }
            }
            uint32_t rw = 0, rh = 0;
            NSData *d = t ? safely(t, params.bytes, g, view, &TO_SRGB, &rw, &rh) : nil;
            if (d && kind == 0) measure(d);
            finish_job(s, d ? 1 : -1, d, rw, rh);
        }
    });
    return s;
}
int32_t lab_state(uint32_t id) {
    [lock lock]; Job *j = &jobs[id % SLOTS]; int s = j->id == id ? j->state : -2; [lock unlock];
    return s;
}
int32_t lab_wait(uint32_t id) { int s; while ((s = lab_state(id)) == 0) usleep(20000); return s; }
uint64_t lab_take(uint32_t s, uint8_t *out, size_t cap) { // width << 32 | height
    [lock lock];
    Job *j = &jobs[s % SLOTS];
    NSData *d = j->id == s && j->state == 1 ? j->pixels : nil;
    uint64_t r = (uint64_t)j->w << 32 | j->h;
    if (d) j->pixels = nil;
    [lock unlock];
    if (!d || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length);
    loupe_keep(s, d, (uint32_t)(r >> 32), (uint32_t)r);
    return r;
}
NSData *lab_pixels(uint32_t s, uint32_t *w, uint32_t *h) { // the same hand-over, without the copy
    [lock lock];
    Job *j = &jobs[s % SLOTS];
    NSData *d = j->id == s && j->state == 1 ? j->pixels : nil;
    if (d) { *w = j->w; *h = j->h; j->pixels = nil; }
    [lock unlock];
    return d;
}

void library_describe(NSString *path, NSMutableDictionary *meta); // library.m
// Writes finished pixels as a JPEG under a free name. `file` is the photo whose shooting data it keeps, or nil.
BOOL lab_write(NSData *d, uint32_t rw, uint32_t rh, BOOL web, NSString *file, NSString *name, NSString *to, double dpi) {
    BOOL ok = NO;
    static _Atomic uint32_t serial;
    uint32_t s = ++serial;
    if (d) {
        size_t w = rw, h = rh;
        CGDataProviderRef pr = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
        CGImageRef im = CGImageCreate(w, h, 8, 32, w * 4, web ? srgb : p3, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, pr, NULL, false, kCGRenderingIntentDefault);
        CGImageSourceRef src = file ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], NULL) : NULL;
        NSDictionary *old = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : @{};
        NSMutableDictionary *meta = [NSMutableDictionary new]; // keep when, where and how it was shot
        for (NSString *k in @[ (id)kCGImagePropertyExifDictionary, (id)kCGImagePropertyGPSDictionary, (id)kCGImagePropertyTIFFDictionary, (id)kCGImagePropertyExifAuxDictionary ])
            if (old[k]) meta[k] = [old[k] mutableCopy];
        NSMutableDictionary *tiff = meta[(id)kCGImagePropertyTIFFDictionary] ?: [NSMutableDictionary new];
        tiff[(id)kCGImagePropertyTIFFOrientation] = @1;
        tiff[(id)kCGImagePropertyTIFFSoftware] = name.length ? [@"Bloom Film Lab: " stringByAppendingString:name] : @"Bloom";
        meta[(id)kCGImagePropertyTIFFDictionary] = tiff;
        NSMutableDictionary *exif = meta[(id)kCGImagePropertyExifDictionary];
        exif[(id)kCGImagePropertyExifPixelXDimension] = @(w); exif[(id)kCGImagePropertyExifPixelYDimension] = @(h);
        [exif removeObjectForKey:(id)kCGImagePropertyExifMakerNote];
        meta[(id)kCGImagePropertyOrientation] = @1;
        if (dpi > 0) meta[(id)kCGImagePropertyDPIWidth] = meta[(id)kCGImagePropertyDPIHeight] = @(dpi);
        library_describe(file, meta);
        meta[(id)kCGImageDestinationLossyCompressionQuality] = @0.95;
        NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"gr-lab-%d-%u.jpg", getpid(), s]]];
        CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)tmp, CFSTR("public.jpeg"), 1, NULL);
        if (out && im) { CGImageDestinationAddImage(out, im, (__bridge CFDictionaryRef)meta); ok = CGImageDestinationFinalize(out) && publish_new(tmp, to); }
        if (out) CFRelease(out);
        if (src) CFRelease(src);
        CGImageRelease(im); CGDataProviderRelease(pr);
        if (!ok) [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
    }
    return ok;
}

uint32_t lab_export(const uint8_t *path, size_t pn, const uint8_t *dest, size_t dn, const uint8_t *film, size_t fn, const float *p, size_t n, const float *geo, size_t gn) {
    uint32_t s = new_job();
    NSString *file = str(path, pn), *to = str(dest, dn), *name = str(film, fn);
    NSData *params = copy_params(p, n), *shape = gn >= GEOMETRY ? [NSData dataWithBytes:geo length:gn * sizeof(float)] : nil;
    dispatch_async(export_q, ^{
        @autoreleasepool {
            const float *g = shape.bytes;
            id<MTLTexture> t = g ? load(file, 0) : nil;
            uint32_t rw = 0, rh = 0;
            BOOL web = g && g[G_SRGB] > 0.5f; // Instagram converts everything to sRGB, so do it properly here
            NSData *d = t ? safely(t, params.bytes, g, CGRectZero, web ? &TO_SRGB : &TO_P3, &rw, &rh) : nil;
            BOOL ok = lab_write(d, rw, rh, web, file, name, to, 0);
            finish_job(s, ok ? 1 : -1, nil, 0, 0);
        }
    });
    return s;
}

// Levels of the last preview, 128 steps per channel, drawn as overlapping red, green and blue areas.
static float levels[3][128];
static BOOL have_levels;
static void measure(NSData *d) {
    const uint8_t *p = d.bytes; NSUInteger n = d.length / 4;
    static uint32_t c[3][128]; memset(c, 0, sizeof c);
    for (NSUInteger i = 0; i < n; i += 3) for (int k = 0; k < 3; k++) c[k][p[i * 4 + k] >> 1]++;
    float top = 1; // ignore the end bins when scaling, or a blown window would flatten everything else
    for (int k = 0; k < 3; k++) for (int i = 2; i < 126; i++) top = MAX(top, c[k][i]);
    [lock lock];
    for (int k = 0; k < 3; k++) for (int i = 0; i < 128; i++) levels[k][i] = MIN(1, sqrtf(c[k][i] / top));
    have_levels = YES;
    [lock unlock];
}
int32_t lab_histogram(uint8_t *out, size_t cap, uint32_t w, uint32_t h) {
    if (!have_levels || cap < (size_t)w * h * 4) return 0;
    float l[3][128];
    [lock lock]; memcpy(l, levels, sizeof l); [lock unlock];
    CGContextRef c = CGBitmapContextCreate(out, w, h, 8, w * 4, srgb, (uint32_t)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(c, .086, .086, .086, 1); CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGContextSetRGBFillColor(c, 1, 1, 1, .06);
    for (int i = 1; i < 4; i++) CGContextFillRect(c, CGRectMake(w * i / 4, 0, 1, h)); // quarter tones
    CGContextSetBlendMode(c, kCGBlendModeScreen);
    const double ink[3][3] = { { .70, .18, .18 }, { .18, .70, .18 }, { .18, .18, .70 } } /* the overlap is neutral */;
    for (int k = 0; k < 3; k++) {
        CGContextSetRGBFillColor(c, ink[k][0], ink[k][1], ink[k][2], 1);
        CGContextMoveToPoint(c, 0, 0);
        for (int i = 0; i < 128; i++) {
            float v = i ? (i < 127 ? (l[k][i - 1] + 2 * l[k][i] + l[k][i + 1]) / 4 : l[k][i]) : l[k][i];
            CGContextAddLineToPoint(c, w * i / 127.0, v * (h - 8));
        }
        CGContextAddLineToPoint(c, w, 0); CGContextClosePath(c); CGContextFillPath(c);
    }
    CGContextRelease(c);
    return 1;
}

// "width|height|ISO 500   f/2.8   1/30 s   18 mm"
uint64_t lab_info(const uint8_t *p, size_t pn, uint8_t *out, size_t cap) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:str(p, pn)], NULL);
    if (!src) return 0;
    NSDictionary *d = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    NSDictionary *e = d[(id)kCGImagePropertyExifDictionary];
    NSMutableArray *a = [NSMutableArray new];
    NSNumber *iso = [e[(id)kCGImagePropertyExifISOSpeedRatings] firstObject], *f = e[(id)kCGImagePropertyExifFNumber], *t = e[(id)kCGImagePropertyExifExposureTime], *mm = e[(id)kCGImagePropertyExifFocalLength];
    if (iso) [a addObject:[NSString stringWithFormat:@"ISO %@", iso]];
    if (f) [a addObject:[NSString stringWithFormat:@"f/%.1f", f.doubleValue]];
    if (t.doubleValue > 0) [a addObject:t.doubleValue < 0.4 ? [NSString stringWithFormat:@"1/%.0f s", 1 / t.doubleValue] : [NSString stringWithFormat:@"%.1f s", t.doubleValue]];
    if (mm) [a addObject:[NSString stringWithFormat:@"%.0f mm", mm.doubleValue]];
    double w = [d[(id)kCGImagePropertyPixelWidth] doubleValue], h = [d[(id)kCGImagePropertyPixelHeight] doubleValue];
    if ([d[(id)kCGImagePropertyOrientation] intValue] >= 5) { double x = w; w = h; h = x; }
    NSString *taken = [e[(id)kCGImagePropertyExifDateTimeOriginal] description] ?: @"";
    const char *u = [NSString stringWithFormat:@"%.0f|%.0f|%@|%@", w, h, [a componentsJoinedByString:@"    "], taken].UTF8String; size_t n = strlen(u);
    if (n > cap) return 0;
    memcpy(out, u, n); return n;
}

// To the Trash, where Finder can still put it back. 1 when it worked.
int32_t lab_trash(const uint8_t *p, size_t n) {
    NSError *e = nil;
    BOOL ok = [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:str(p, n)] resultingItemURL:nil error:&e];
    if (!ok) NSLog(@"lab: trash: %@", e);
    return ok;
}

uint64_t lab_pick_folder(uint8_t *out, size_t cap) {
    NSOpenPanel *o = [NSOpenPanel openPanel];
    o.canChooseDirectories = YES; o.canChooseFiles = NO; o.prompt = @"Add"; o.message = @"Choose a folder of photos for the Film Lab";
    if ([o runModal] != NSModalResponseOK) return 0;
    const char *u = o.URL.path.UTF8String; size_t n = strlen(u);
    if (n > cap) return 0;
    memcpy(out, u, n); return n;
}

// ---------------------------------------------------------------- What sheet.m uses
uint32_t lab_job_new(void) { return new_job(); }
BOOL lab_job_wanted(uint32_t id) { return wanted(id); }
void lab_job_done(uint32_t id, int state, NSData *pixels, uint32_t w, uint32_t h) { finish_job(id, state, pixels, w, h); }
dispatch_queue_t lab_queue(BOOL exporting) { return exporting ? export_q : thumb_q; }
CGColorSpaceRef lab_space(BOOL web) { return web ? srgb : p3; }
NSData *lab_params(const float *p, size_t n) { return copy_params(p, n); }
NSData *lab_shape(const float *g, size_t n) { return n >= GEOMETRY ? [NSData dataWithBytes:g length:n * sizeof(float)] : nil; }
BOOL lab_shape_web(NSData *g) { return ((const float *)g.bytes)[G_SRGB] > 0.5f; }
CGSize lab_shape_canvas(NSData *g) { const float *f = g.bytes; return CGSizeMake(f[G_OUTW], f[G_OUTH]); }

// One developed picture, cropped and straightened but with nothing around it. `fit` turns its own size into the size wanted.
// The decoded photo leaves the cache again when `keep` is NO, so a long sheet holds one at a time.
NSData *lab_develop(NSString *file, uint32_t edge, NSData *params, NSData *shape, BOOL web, BOOL keep, CGSize (^fit)(CGSize), uint32_t *w, uint32_t *h) {
    if (!shape) return nil;
    float g[GEOMETRY];
    memcpy(g, shape.bytes, sizeof g);
    g[G_BORDER] = g[G_ASPECT] = g[G_OUTW] = g[G_OUTH] = 0;
    // A tight crop needs a bigger decode to stay sharp, in doublings so the cache is reused.
    uint32_t need = edge;
    for (float part = MAX(g[G_W], g[G_H]); need && part < 0.55f && need < 16000; part *= 2) need *= 2;
    id<MTLTexture> t = load(file, need);
    if (!t) return nil;
    CGSize stood = upright(t.width, t.height, g), own = CGSizeMake(MAX(1, round(g[G_W] * stood.width)), MAX(1, round(g[G_H] * stood.height))), size = fit(own);
    g[G_OUTW] = size.width; g[G_OUTH] = size.height;
    NSData *d = safely(t, params.bytes, g, CGRectZero, web ? &TO_SRGB : &TO_P3, w, h);
    if (!keep) [cache removeObjectForKey:cache_key(file, need, [NSFileManager.defaultManager attributesOfItemAtPath:file error:nil][NSFileModificationDate])];
    return d;
}
