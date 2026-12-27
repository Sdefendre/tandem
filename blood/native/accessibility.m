#import "bridge.h"
#import <unistd.h>

// Main-thread retained references. Window identity uses CFEqual, never a hash.
static id windowRef, focusRef;
static pid_t owner;
static uint64_t generation;
static NSArray *elements, *metadata, *retainedFrames;
static CGRect bounds(id e);
static bool keyboard;

static id attribute(id element, CFStringRef key) {
    if (!element) return nil;
    CFTypeRef out = NULL;
    AXError err = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, key, &out);
    return err == kAXErrorSuccess ? CFBridgingRelease(out) : nil;
}
static bool same(id left, id right) {
    return left && right && CFEqual((__bridge CFTypeRef)left, (__bridge CFTypeRef)right);
}
static id application(pid_t pid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, .25);
    return CFBridgingRelease(app);
}
static bool current(void) {
    if (TDStopped() || !AXIsProcessTrusted() || !windowRef ||
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != owner) return false;
    id app = application(owner);
    return same(windowRef, attribute(app, kAXFocusedWindowAttribute)) &&
           (!keyboard || same(focusRef, attribute(app, kAXFocusedUIElementAttribute)));
}
static bool secure(id element) {
    id role = attribute(element, kAXRoleAttribute);
    if (![role isKindOfClass:NSString.class] || ![role length] || [role isEqual:@"AXSecureTextField"]) return true;
    CFTypeRef value = NULL;
    AXError err = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, kAXSubroleAttribute, &value);
    id subrole = CFBridgingRelease(value);
    if (err == kAXErrorAttributeUnsupported || err == kAXErrorNoValue) return false;
    return err != kAXErrorSuccess || ![subrole isKindOfClass:NSString.class] || [subrole isEqual:@"AXSecureTextField"];
}

void tandem_unwatch(void);
uint64_t tandem_target(uint8_t keys) {
    @autoreleasepool {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!front || front.processIdentifier == getpid() || !AXIsProcessTrusted()) return TDReply(nil);
        id app = application(front.processIdentifier);
        id window = attribute(app, kAXFocusedWindowAttribute);
        id focused = attribute(app, kAXFocusedUIElementAttribute);
        if (!window || (keys && (!focused || secure(focused)))) return TDReply(nil);
        if (owner != front.processIdentifier || !same(window, windowRef) || (keys && !same(focused, focusRef))) {
            tandem_unwatch();
            ++generation;
            elements = metadata = retainedFrames = nil;
        }
        windowRef = window;
        focusRef = focused;
        keyboard = keys;
        owner = front.processIdentifier;
        return TDReply([NSString stringWithFormat:@"%@ (PID %d, window %llu)", front.localizedName ?: @"App", owner, generation]);
    }
}

static NSString *stringAttr(id e, CFStringRef key) {
    id value = attribute(e, key);
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return @"";
}
static NSDictionary *describe(id e, int depth, NSUInteger handle) {
    NSString *role = stringAttr(e, kAXRoleAttribute);
    BOOL hidden = !role.length || secure(e);
    if (hidden) return @{@"role":@"AXSecureTextField", @"secure":@YES, @"depth":@(depth), @"handle":@(handle)};
    NSString *title = stringAttr(e, kAXTitleAttribute);
    if (!title.length) title = stringAttr(e, kAXDescriptionAttribute);
    return @{@"role": role, @"depth": @(depth), @"handle": @(handle),
             @"identifier": stringAttr(e, kAXIdentifierAttribute), @"title": title,
             @"value": stringAttr(e, kAXValueAttribute),
             @"enabled": attribute(e, kAXEnabledAttribute) ?: @YES,
             @"selected": attribute(e, kAXSelectedAttribute) ?: @NO,
             @"focused": attribute(e, kAXFocusedAttribute) ?: @NO};
}
static void visit(id e, int depth, NSMutableArray *refs, NSMutableArray *rows, bool *cut) {
    if (refs.count >= 160 || TDStopped() || depth > 10) { *cut = true; return; }
    NSDictionary *row = describe(e, depth, refs.count);
    [refs addObject:e];
    [rows addObject:row];
    if ([row[@"secure"] boolValue]) return;
    CFTypeRef data = NULL;
    AXError status = AXUIElementCopyAttributeValue((__bridge AXUIElementRef)e, kAXChildrenAttribute, &data);
    if (status != kAXErrorSuccess && status != kAXErrorNoValue && status != kAXErrorAttributeUnsupported) *cut = true;
    NSArray *children = CFBridgingRelease(data);
    if (!children) return;
    if (![children isKindOfClass:NSArray.class]) { *cut = true; return; }
    if (children.count > 80 || (children.count && depth >= 10)) *cut = true;
    for (NSUInteger i = 0; i < MIN(children.count, 80) && depth < 10; ++i) {
        if (refs.count >= 160 || TDStopped()) { *cut = true; return; }
        visit(children[i], depth + 1, refs, rows, cut);
    }
}
// Only local resolution reuses the front window. Inspections, action evidence
// and hit validation always read through. Notifications never touch TDReply.
static AXObserverRef observer;
static id activationToken;
static uint64_t epoch = 1, cachedEpoch;
static double cachedAt;
static void invalidateCache(void) { ++epoch; cachedEpoch = 0; }
static void axChanged(AXObserverRef source, AXUIElementRef element, CFStringRef name, void *context) {
    if (source == observer) invalidateCache();
}
void tandem_unwatch(void) {
    invalidateCache();
    if (observer) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
        CFRelease(observer);
        observer = NULL;
    }
    if (activationToken) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:activationToken];
    activationToken = nil;
}
static void watchWindow(void) {
    if (observer || !current()) return;
    if (AXObserverCreate(owner, axChanged, &observer) != kAXErrorSuccess) return;
    id app = application(owner);
    for (NSString *event in @[@"AXFocusedUIElementChanged", @"AXFocusedWindowChanged",
                              @"AXMainWindowChanged", @"AXWindowCreated", @"AXUIElementDestroyed",
                              @"AXTitleChanged", @"AXLayoutChanged", @"AXValueChanged", @"AXSelectedTextChanged"]) {
        AXError err = AXObserverAddNotification(observer, (__bridge AXUIElementRef)app,
                                                (__bridge CFStringRef)event, NULL);
        if (err != kAXErrorSuccess && [event hasPrefix:@"AXFocused"]) { tandem_unwatch(); return; }
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), kCFRunLoopDefaultMode);
    activationToken = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note){ invalidateCache(); }];
}
uint64_t tandem_cache_epoch(void) {
    return observer && current() && cachedEpoch == epoch ? epoch : 0;
}
uint64_t tandem_cache_age(void) {
    if (!tandem_cache_epoch() || !metadata.count) return UINT64_MAX;
    return (uint64_t)((NSProcessInfo.processInfo.systemUptime - cachedAt) * 1000);
}
uint64_t tandem_snapshot(uint8_t keep) {
    @autoreleasepool {
        if (keep == 3 && tandem_cache_epoch() && tandem_cache_age() < 1500)
            return TDReply(@{@"nodes":metadata, @"truncated":@NO});
        invalidateCache();
        if (keep >= 2) watchWindow();
        uint64_t started = epoch;
        double stamp = NSProcessInfo.processInfo.systemUptime;
        if (keep) elements = metadata = retainedFrames = nil;
        if (!current()) return TDReply(nil);
        NSMutableArray *refs = [NSMutableArray array], *rows = [NSMutableArray array];
        bool cut = false;
        visit(windowRef, 0, refs, rows, &cut);
        if (!current()) return TDReply(nil);
        if (keep) {
            NSMutableArray *frames = [NSMutableArray array];
            for (id e in refs) [frames addObject:[NSValue valueWithRect:bounds(e)]];
            if (!current()) return TDReply(nil);
            retainedFrames = frames;
            elements = refs;
            metadata = rows;
            if (keep >= 2 && observer && !cut && started == epoch) {
                cachedAt = stamp;
                cachedEpoch = started;
            }
        }
        return TDReply(@{@"nodes": rows, @"truncated": @(cut)});
    }
}
static id verified(uint64_t index) {
    if (index >= elements.count || !current()) return nil;
    id e = elements[index];
    NSDictionary *row = metadata[index];
    if (!same(attribute(e, kAXWindowAttribute), windowRef) || [row[@"secure"] boolValue] ||
        ![row isEqual:describe(e, [row[@"depth"] intValue], index)]) return nil;
    return e;
}
uint8_t tandem_ax(uint64_t index, uint8_t replace, const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        id e = verified(index);
        if (!e || !current()) return 0;
        AXUIElementRef node = (__bridge AXUIElementRef)e;
        if (!replace) return AXUIElementPerformAction(node, kAXPressAction) == kAXErrorSuccess;
        NSString *value = TDString(bytes, length);
        return value && AXUIElementSetAttributeValue(node, kAXValueAttribute, (__bridge CFStringRef)value) == kAXErrorSuccess;
    }
}
static bool post(CGKeyCode code, CGEventFlags flags, const UniChar *chars, size_t count) {
    if (!current() || !keyboard || NSApp.keyWindow || secure(focusRef)) return false;
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, code, false);
    bool ok = down && up;
    if (ok) {
        CGEventSetFlags(down, flags);
        CGEventSetFlags(up, flags);
        if (count) {
            CGEventKeyboardSetUnicodeString(down, count, chars);
            CGEventKeyboardSetUnicodeString(up, count, chars);
        }
        CGEventPostToPid(owner, down);
        CGEventPostToPid(owner, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return ok;
}
uint8_t tandem_key(uint16_t code, uint64_t flags) {
    @autoreleasepool { return post(code, flags, NULL, 0); }
}
uint8_t tandem_type(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        NSString *text = TDString(bytes, length);
        if (!text.length) return 0;
        for (NSUInteger i = 0; i < text.length;) {
            UniChar chars[2] = {[text characterAtIndex:i++], 0};
            size_t count = 1;
            if (CFStringIsSurrogateHighCharacter(chars[0]) && i < text.length) {
                chars[1] = [text characterAtIndex:i++];
                count = 2;
            }
            TDPump(0);
            if (!post(0, 0, chars, count)) return 0;
        }
        return 1;
    }
}

static CGRect bounds(id e) {
    id p = attribute(e, kAXPositionAttribute), s = attribute(e, kAXSizeAttribute);
    CGRect frame = CGRectZero;
    if (!p || !s || CFGetTypeID((__bridge CFTypeRef)p) != AXValueGetTypeID() ||
        CFGetTypeID((__bridge CFTypeRef)s) != AXValueGetTypeID() ||
        !AXValueGetValue((__bridge AXValueRef)p, kAXValueCGPointType, &frame.origin) ||
        !AXValueGetValue((__bridge AXValueRef)s, kAXValueCGSizeType, &frame.size)) return CGRectZero;
    return frame;
}
uint64_t tandem_bounds(uint64_t index) {
    @autoreleasepool {
        id e = verified(index);
        if (!e) return TDReply(nil);
        CGRect rect = bounds(e);
        if (CGRectIsEmpty(rect) || CGRectIsInfinite(rect)) return TDReply(nil);
        return TDReply(@{@"x": @(rect.origin.x), @"y": @(rect.origin.y),
                         @"width": @(rect.size.width), @"height": @(rect.size.height)});
    }
}

// Scroll at the existing pointer only. A nested scroll area consumes the wheel
// before its container, so verify the closest one and the focused window.
static bool hit(CGPoint pt, id pane) {
    AXUIElementRef sys = AXUIElementCreateSystemWide(), element = NULL;
    AXError result = AXUIElementCopyElementAtPosition(sys, pt.x, pt.y, &element);
    CFRelease(sys);
    if (result != kAXErrorSuccess || !element) return false;
    id node = CFBridgingRelease(element);
    if (!same(node, windowRef) && !same(attribute(node, kAXWindowAttribute), windowRef)) return false;
    if (!pane) return true;
    for (int i = 0; i < 32 && node && !same(node, windowRef); ++i) {
        NSString *role = attribute(node, kAXRoleAttribute);
        if (!role) return false;
        if ([role isEqual:@"AXScrollArea"]) return same(node, pane);
        node = attribute(node, kAXParentAttribute);
    }
    return false;
}
uint8_t tandem_scroll(int64_t index, int32_t y, int32_t x) {
    @autoreleasepool {
        if (!current()) return 0;
        id pane = index >= 0 ? verified(index) : nil;
        if (index >= 0 && ![attribute(pane, kAXRoleAttribute) isEqual:@"AXScrollArea"]) return 0;
        CGEventRef position = CGEventCreate(NULL);
        if (!position) return 0;
        CGPoint pt = CGEventGetLocation(position);
        CFRelease(position);
        if (!CGRectContainsPoint(bounds(windowRef), pt) || (pane && !CGRectContainsPoint(bounds(pane), pt)) ||
            !hit(pt, pane) || !current()) return 0;
        CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 2, y, x);
        if (!event) return 0;
        CGEventSetLocation(event, pt);
        CGEventRef last = CGEventCreate(NULL);
        bool ok = last && CGPointEqualToPoint(CGEventGetLocation(last), pt) && !TDStopped();
        if (last) CFRelease(last);
        if (ok) CGEventPostToPid(owner, event);
        CFRelease(event);
        return ok;
    }
}

bool TDWindow(pid_t *pid, CGRect *frame, id *element) {
    if (!current()) return false;
    *pid = owner;
    *frame = bounds(windowRef);
    *element = windowRef;
    return !CGRectIsEmpty(*frame) && !CGRectIsInfinite(*frame);
}
CGRect TDFrame(id e) { return bounds(e); }

// A position is only actionable if the exact inspected AX node still covers
// it. Revalidate geometry after review and never warp the user's pointer.
uint8_t tandem_click(int64_t x, int64_t y) {
    @autoreleasepool {
        CGPoint point = CGPointMake(x, y);
        if (!current() || !CGRectContainsPoint(CGDisplayBounds(CGMainDisplayID()), point) ||
            !CGRectContainsPoint(bounds(windowRef), point) || !hit(point, nil)) return 0;
        AXUIElementRef sys = AXUIElementCreateSystemWide(), under = NULL;
        AXError err = AXUIElementCopyElementAtPosition(sys, x, y, &under);
        CFRelease(sys);
        if (err || !under) return 0;
        id node = CFBridgingRelease(under);
        if (!elements) return 0;
        NSUInteger index = [elements indexOfObject:node];
        if (index == NSNotFound || index >= retainedFrames.count || !verified(index)) return 0;
        CGRect original = [retainedFrames[index] rectValue];
        if (!CGRectContainsPoint(original, point) || !CGRectEqualToRect(original, bounds(node))) return 0;
        CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDown, point, kCGMouseButtonLeft);
        CGEventRef up = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseUp, point, kCGMouseButtonLeft);
        bool ok = down && up && current() && hit(point, nil) && CGRectEqualToRect(original, bounds(node));
        if (ok) {
            CGEventSetIntegerValueField(down,kCGMouseEventClickState,1);
            CGEventSetIntegerValueField(up,kCGMouseEventClickState,1);
            CGEventPostToPid(owner,down);
            CGEventPostToPid(owner,up);
        }
        if (down) CFRelease(down);
        if (up) CFRelease(up);
        return ok;
    }
}

uint64_t tandem_selection(void) {
    @autoreleasepool {
        if (!current()) return 0;
        id focus = attribute(application(owner), kAXFocusedUIElementAttribute);
        if (!focus || secure(focus)) return 0;
        NSString *role = attribute(focus, kAXRoleAttribute);
        if (!role.length) return 0;
        if (![@[@"AXTextField", @"AXTextArea", @"AXComboBox", @"AXWebArea"] containsObject:role])
            return TDReply(@"non-text");
        id range = attribute(focus, kAXSelectedTextRangeAttribute);
        CFRange value;
        if (!range || CFGetTypeID((__bridge CFTypeRef)range) != AXValueGetTypeID() ||
            !AXValueGetValue((__bridge AXValueRef)range,kAXValueCFRangeType,&value) ||
            value.location < 0 || value.length < 0) return 0;
        return TDReply([NSString stringWithFormat:@"%ld:%ld",value.location,value.length]);
    }
}

uint8_t tandem_clip_insert(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        if (!n || n > 8192 || !keyboard || !current() || secure(focusRef)) return 0;
        if (![@[@"AXTextField",@"AXTextArea",@"AXComboBox"] containsObject:stringAttr(focusRef,kAXRoleAttribute)]) return 0;
        AXUIElementRef field = (__bridge AXUIElementRef)focusRef;
        Boolean writable = false;
        if (AXUIElementIsAttributeSettable(field,kAXSelectedTextAttribute,&writable) != kAXErrorSuccess || !writable) return 0;
        NSString *text = TDString(bytes,n);
        if (!text || !current() || secure(focusRef) || NSApp.keyWindow) return 0;
        invalidateCache();
        return AXUIElementSetAttributeValue(field,kAXSelectedTextAttribute,(__bridge CFStringRef)text) == kAXErrorSuccess;
    }
}

// Freeze the hit when the pointing phrase is first heard. At submission
// re-hit the original app at that point, including identity and geometry.
uint64_t tandem_pointer(uint8_t check) {
    @autoreleasepool {
        static id pinned;
        static CGPoint point;
        static CGRect frame;
        static uint64_t stamp;
        if (!check) {
            pinned = nil;
            CGEventRef event = CGEventCreate(NULL);
            if (!event) return 0;
            point = CGEventGetLocation(event);
            CFRelease(event);
            stamp = tandem_cache_epoch();
        }
        if (!stamp || !current() || (check != 2 && stamp != tandem_cache_epoch())) return 0;
        id root = check ? application(owner) : CFBridgingRelease(AXUIElementCreateSystemWide());
        AXUIElementRef raw = NULL;
        if (AXUIElementCopyElementAtPosition((__bridge AXUIElementRef)root,point.x,point.y,&raw) != kAXErrorSuccess) return 0;
        id hit = CFBridgingRelease(raw);
        if (!hit || secure(hit) || !same(attribute(hit,kAXWindowAttribute),windowRef)) return 0;
        CGRect rect = bounds(hit);
        if (!CGRectContainsPoint(rect,point)) return 0;
        if (!check) { pinned = hit; frame = rect; }
        if (!same(pinned,hit) || !CGRectEqualToRect(rect,frame)) return 0;
        NSString *title = stringAttr(hit,kAXTitleAttribute);
        if (!title.length) title = stringAttr(hit,kAXDescriptionAttribute);
        return TDReply(@{@"role":stringAttr(hit,kAXRoleAttribute),@"label":title,@"x":@(point.x),@"y":@(point.y)});
    }
}
