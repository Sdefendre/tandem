#import "bridge.h"
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <unistd.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

bool TDWindow(pid_t *pid, CGRect *frame, id *element);
CGRect TDFrame(id element);

static id readAX(id element, CFStringRef key, bool *ok) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, key, &value);
    if (error != kAXErrorSuccess && error != kAXErrorNoValue && error != kAXErrorAttributeUnsupported) *ok = false;
    return CFBridgingRelease(value);
}

// This build masks ALL AX text-bearing descendants, not just recognizable
// tokens. Refuse the image if geometry or any required read is uncertain.
static bool masks(id element, int depth, int *budget, NSMutableArray<NSValue *> *rects) {
    if (TDStopped() || depth > 32 || --*budget < 0) return false;
    bool ok = true;
    id role = readAX(element, kAXRoleAttribute, &ok);
    id subrole = readAX(element, kAXSubroleAttribute, &ok);
    if (!role || !ok) return false;
    bool secure = [role isEqual:@"AXSecureTextField"] || [subrole isEqual:@"AXSecureTextField"];
    bool mask = secure;
    if (!secure) {
        for (NSString *key in @[@"AXTitle", @"AXDescription", @"AXValue", @"AXHelp", @"AXPlaceholderValue"]) {
            id value = readAX(element, (__bridge CFStringRef)key, &ok);
            if (!ok) return false;
            if (value && (![value isKindOfClass:NSString.class] || [value length])) mask = true;
        }
    }
    if (mask) {
        CGRect r = TDFrame(element);
        if (CGRectIsEmpty(r) || CGRectIsInfinite(r)) return false;
        // Only the window title bar is known for AXWindow. Non-title content
        // on the root cannot be safely located and prevents capture.
        if (depth == 0) {
            if (![role isEqual:@"AXWindow"] || readAX(element, kAXValueAttribute, &ok) || !ok) return false;
            r.size.height = MIN(96.0, r.size.height);
        }
        [rects addObject:[NSValue valueWithRect:r]];
    }
    if (secure) return true;
    NSArray *children = readAX(element, kAXChildrenAttribute, &ok);
    if (!ok || (children && ![children isKindOfClass:NSArray.class]) || (!depth && !children.count)) return false;
    for (id child in children) if (!masks(child, depth+1, budget, rects)) return false;
    return true;
}
static bool waitFor(dispatch_semaphore_t done) {
    for (int i = 0; i < 500 && !TDStopped(); ++i) {
        if (dispatch_semaphore_wait(done, DISPATCH_TIME_NOW) == 0) return true;
        TDPump(.01);
    }
    return false;
}
static bool unchanged(pid_t pid, CGRect rect, id window) {
    pid_t current;
    CGRect now;
    id element;
    return TDWindow(&current, &now, &element) && pid == current && CGRectEqualToRect(rect, now) &&
           CFEqual((__bridge CFTypeRef)window, (__bridge CFTypeRef)element);
}

static NSData *encodeJPEG(CGImageRef image, CGRect rect, NSArray<NSValue *> *rects, double quality) {
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (!w || !h || w > 8192 || h > 8192 || CGRectIsEmpty(rect)) return nil;
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL,w,h,8,0,rgb,kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    if (!ctx) return nil;
    CGContextDrawImage(ctx, CGRectMake(0,0,w,h), image);
    CGContextSetRGBFillColor(ctx,0,0,0,1);
    CGFloat sx = w / rect.size.width, sy = h / rect.size.height;
    for (NSValue *box in rects) {
        NSRect r = NSInsetRect(box.rectValue,-2,-2);
        CGRect pixels = CGRectMake((NSMinX(r)-NSMinX(rect))*sx, (NSMaxY(rect)-NSMaxY(r))*sy,
                                   r.size.width*sx, r.size.height*sy);
        CGContextFillRect(ctx, CGRectIntegral(pixels));
    }
    CGImageRef covered = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!covered) return nil;
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithCGImage:covered];
    CGImageRelease(covered);
    return [bitmap representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@(quality)}];
}

NSData *TDMaskedJPEG(CGImageRef image, CGRect rect, NSArray<NSValue *> *rects) {
    return encodeJPEG(image, rect, rects, .75);
}

static SCWindow *findWindow(pid_t pid, CGRect rect, id window) {
    if (pid == getpid()) return nil;
    dispatch_semaphore_t listed = dispatch_semaphore_create(0);
    __block SCShareableContent *available;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
            available = error ? nil : content;
            dispatch_semaphore_signal(listed);
        }];
    if (!waitFor(listed)) return nil;
    SCWindow *selected = nil;
    for (SCWindow *candidate in available.windows) {
        if (candidate.owningApplication.processID != pid || candidate.windowLayer != 0 ||
            !CGRectEqualToRect(candidate.frame, rect)) continue;
        if (selected) return nil;
        selected = candidate;
    }
    if (!selected || !unchanged(pid,rect,window)) return nil;
    return selected;
}
static NSData *freshImage(pid_t pid, CGRect rect, id window, SCContentFilter *filter,
                          SCStreamConfiguration *config, double quality, double *captureMS, double *encodeMS) {
    double start = NSProcessInfo.processInfo.systemUptime;
    NSMutableArray *covered = [NSMutableArray array];
    int budget = 1200;
    if (!masks(window, 0, &budget, covered) || !unchanged(pid,rect,window)) return nil;
    dispatch_semaphore_t captured = dispatch_semaphore_create(0);
    __block id image;
    [SCScreenshotManager captureImageWithFilter:filter configuration:config completionHandler:^(CGImageRef cg, NSError *err) {
        if (!err && cg) image = (__bridge id)cg;
        dispatch_semaphore_signal(captured);
    }];
    if (!waitFor(captured) || !image || !unchanged(pid,rect,window)) return nil;
    budget = 1200;
    if (!masks(window, 0, &budget, covered) || !unchanged(pid,rect,window)) return nil;
    double encoded = NSProcessInfo.processInfo.systemUptime;
    NSData *jpeg = encodeJPEG((__bridge CGImageRef)image, rect, covered, quality);
    if (captureMS) *captureMS = (encoded-start)*1000;
    if (encodeMS) *encodeMS = (NSProcessInfo.processInfo.systemUptime-encoded)*1000;
    return jpeg;
}

uint64_t tandem_capture(void) {
    @autoreleasepool {
        pid_t pid;
        CGRect rect;
        id window;
        if (!CGPreflightScreenCaptureAccess() || !TDWindow(&pid,&rect,&window) ||
            !CGRectContainsRect(CGDisplayBounds(CGMainDisplayID()), rect) ||
            rect.size.width > 8192 || rect.size.height > 8192) return TDReply(nil);
        SCWindow *selected = findWindow(pid,rect,window);
        if (!selected) return TDReply(nil);
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:selected];
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = (size_t)rect.size.width;
        config.height = (size_t)rect.size.height;
        config.showsCursor = NO;
        config.ignoreShadowsSingleWindow = YES;
        NSData *jpeg = freshImage(pid,rect,window,filter,config,.75,NULL,NULL);
        if (!jpeg.length || !unchanged(pid,rect,window)) return TDReply(nil);
        return TDReply([jpeg base64EncodedStringWithOptions:0]);
    }
}

// A stream only supplies a small change signal. Pixels sent to a model always
// come from freshImage, between two independent mask reads of the pinned AX window.
@interface TDLive : NSObject <SCStreamOutput, SCStreamDelegate>
@property pid_t pid;
@property CGRect rect;
@property id window;
@property SCContentFilter *filter;
@property SCStreamConfiguration *config;
@property SCStream *stream;
@property NSData *luma;
@property CMTime latest;
@property BOOL failed;
@property double quality, selectedMS;
- (void)consume:(CMSampleBufferRef)buffer;
@end
@implementation TDLive
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{ if (self.stream == stream) self.failed = YES; });
}
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)buffer ofType:(SCStreamOutputType)type {
    if (self.stream == stream && type == SCStreamOutputTypeScreen) [self consume:buffer];
}
- (void)consume:(CMSampleBufferRef)buffer {
    @autoreleasepool {
        if (!CMSampleBufferIsValid(buffer)) return;
        NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(buffer, false);
        NSNumber *status = attachments.firstObject[SCStreamFrameInfoStatus];
        if (!status || status.integerValue != SCFrameStatusComplete) return;
        CMTime time = CMSampleBufferGetPresentationTimeStamp(buffer);
        if (!CMTIME_IS_NUMERIC(time) || (CMTIME_IS_VALID(self.latest) && CMTimeCompare(time,self.latest) <= 0)) return;
        CVPixelBufferRef pixels = CMSampleBufferGetImageBuffer(buffer);
        if (!pixels || !CVPixelBufferGetPlaneCount(pixels) ||
            CVPixelBufferLockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
            self.failed = YES;
            return;
        }
        const uint8_t *base = CVPixelBufferGetBaseAddressOfPlane(pixels,0);
        size_t w = CVPixelBufferGetWidthOfPlane(pixels,0), h = CVPixelBufferGetHeightOfPlane(pixels,0);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(pixels,0);
        if (base && w && h && stride >= w) {
            uint8_t sample[4096];
            for (size_t y=0; y<64; y++) for (size_t x=0; x<64; x++)
                sample[64*y+x] = base[(y*h/64)*stride+x*w/64];
            self.luma = [NSData dataWithBytes:sample length:sizeof(sample)];
            self.latest = time;
            double pts = CMTimeGetSeconds(time);
            self.selectedMS = isfinite(pts) ? MAX(0, (NSProcessInfo.processInfo.systemUptime-pts)*1000) : 0;
        } else self.failed = YES;
        CVPixelBufferUnlockBaseAddress(pixels, kCVPixelBufferLock_ReadOnly);
    }
}
@end
static TDLive *live;
uint8_t tandem_live_valid(void) {
    @autoreleasepool {
        return live && !live.failed && !TDStopped() && CGPreflightScreenCaptureAccess() &&
               unchanged(live.pid, live.rect, live.window);
    }
}
void tandem_live_stop(void) {
    @autoreleasepool {
        TDLive *old = live;
        live = nil;
        SCStream *stream = old.stream;
        old.stream = nil;
        if (!stream) return;
        [stream removeStreamOutput:old type:SCStreamOutputTypeScreen error:nil];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [stream stopCaptureWithCompletionHandler:^(NSError *error){ dispatch_semaphore_signal(done); }];
        waitFor(done);
    }
}
uint64_t tandem_live_prepare(void) {
    @autoreleasepool {
        tandem_live_stop();
        [NSApplication sharedApplication];
        pid_t pid;
        CGRect rect;
        id window;
        if (!CGPreflightScreenCaptureAccess() || !TDWindow(&pid,&rect,&window) ||
            !CGRectContainsRect(CGDisplayBounds(CGMainDisplayID()),rect)) return TDReply(nil);
        SCWindow *selected = findWindow(pid,rect,window);
        if (!selected) return TDReply(nil);
        live = [TDLive new];
        live.pid = pid;
        live.rect = rect;
        live.window = window;
        live.filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:selected];
        double scale = live.filter.pointPixelScale;
        return TDReply(@{@"width":@(llround(rect.size.width*scale)), @"height":@(llround(rect.size.height*scale))});
    }
}
uint8_t tandem_live_start(uint64_t width, uint64_t height, uint64_t fps, double quality) {
    @autoreleasepool {
        if (!tandem_live_valid() || !width || !height || width > 4096 || height > 4096 ||
            fps < 1 || fps > 10 || !(quality >= 0 && quality <= 1)) return 0;
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = width;
        config.height = height;
        config.showsCursor = NO;
        config.scalesToFit = YES;
        config.preservesAspectRatio = YES;
        config.ignoreShadowsSingleWindow = YES;
        config.minimumFrameInterval = CMTimeMake(1,(int32_t)fps);
        config.queueDepth = 3;
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        live.quality = quality;
        live.config = config;
        live.stream = [[SCStream alloc] initWithFilter:live.filter configuration:config delegate:live];
        if (![live.stream addStreamOutput:live type:SCStreamOutputTypeScreen
                       sampleHandlerQueue:dispatch_get_main_queue() error:nil]) return 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block BOOL started = NO;
        [live.stream startCaptureWithCompletionHandler:^(NSError *error){
            started = !error;
            dispatch_semaphore_signal(done);
        }];
        return waitFor(done) && started && tandem_live_valid();
    }
}
uint64_t tandem_live_sample(uint8_t first) {
    @autoreleasepool {
        for (int i=0; first && i<300 && !live.luma && !live.failed && !TDStopped(); i++) TDPump(.01);
        if (!tandem_live_valid()) return TDReply(nil);
        NSData *sample = live.luma;
        live.luma = nil;
        return TDReply(sample);
    }
}
uint64_t tandem_live_image(void) {
    @autoreleasepool {
        if (!tandem_live_valid()) return TDReply(nil);
        double capture, encode, selected = live.selectedMS;
        NSData *jpeg = freshImage(live.pid, live.rect, live.window, live.filter, live.config,
                                  live.quality, &capture, &encode);
        if (!jpeg.length || !tandem_live_valid()) return TDReply(nil);
        return TDReply(@{@"jpeg":[jpeg base64EncodedStringWithOptions:0], @"jpeg_bytes":@(jpeg.length),
                         @"width":@(live.config.width), @"height":@(live.config.height),
                         @"capture_to_selected_ms":@(selected), @"encode_ms":@(encode), @"fresh_capture_ms":@(capture)});
    }
}
