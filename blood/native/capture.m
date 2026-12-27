#import "bridge.h"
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

NSData *TDMaskedJPEG(CGImageRef image, CGRect rect, NSArray<NSValue *> *rects) {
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
    return [bitmap representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.75}];
}

uint64_t tandem_capture(void) {
    @autoreleasepool {
        pid_t pid;
        CGRect rect;
        id window;
        if (!CGPreflightScreenCaptureAccess() || !TDWindow(&pid,&rect,&window) ||
            !CGRectContainsRect(CGDisplayBounds(CGMainDisplayID()), rect) ||
            rect.size.width > 8192 || rect.size.height > 8192) return TDReply(nil);
        dispatch_semaphore_t listed = dispatch_semaphore_create(0);
        __block SCShareableContent *available;
        [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
            completionHandler:^(SCShareableContent *content, NSError *error) {
                available = error ? nil : content;
                dispatch_semaphore_signal(listed);
            }];
        if (!waitFor(listed)) return TDReply(nil);
        SCWindow *selected = nil;
        for (SCWindow *candidate in available.windows) {
            if (candidate.owningApplication.processID != pid || candidate.windowLayer != 0 ||
                !CGRectEqualToRect(candidate.frame, rect)) continue;
            if (selected) return TDReply(nil);
            selected = candidate;
        }
        if (!selected || !unchanged(pid,rect,window)) return TDReply(nil);
        NSMutableArray *covered = [NSMutableArray array];
        int budget = 1200;
        if (!masks(window, 0, &budget, covered) || !unchanged(pid,rect,window)) return TDReply(nil);
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:selected];
        SCStreamConfiguration *config = [SCStreamConfiguration new];
        config.width = (size_t)rect.size.width;
        config.height = (size_t)rect.size.height;
        config.showsCursor = NO;
        config.ignoreShadowsSingleWindow = YES;
        dispatch_semaphore_t captured = dispatch_semaphore_create(0);
        __block id image;
        [SCScreenshotManager captureImageWithFilter:filter configuration:config completionHandler:^(CGImageRef cg, NSError *err) {
            if (!err && cg) image = (__bridge id)cg;
            dispatch_semaphore_signal(captured);
        }];
        if (!waitFor(captured) || !image || !unchanged(pid,rect,window)) return TDReply(nil);
        budget = 1200;
        if (!masks(window, 0, &budget, covered) || !unchanged(pid,rect,window)) return TDReply(nil);
        NSData *jpeg = TDMaskedJPEG((__bridge CGImageRef)image, rect, covered);
        if (!jpeg.length || !unchanged(pid,rect,window)) return TDReply(nil);
        return TDReply([jpeg base64EncodedStringWithOptions:0]);
    }
}
