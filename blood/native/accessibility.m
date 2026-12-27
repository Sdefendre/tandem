#import "bridge.h"
#import <unistd.h>

// Main-thread retained references. Window identity uses CFEqual, never a hash.
static id windowRef, focusRef;
static pid_t owner;
static uint64_t generation;
static NSArray *elements, *metadata;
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
    return [attribute(element, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
           [attribute(element, kAXRoleAttribute) isEqual:@"AXSecureTextField"];
}

uint64_t tandem_target(uint8_t keys) {
    @autoreleasepool {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!front || front.processIdentifier == getpid() || !AXIsProcessTrusted()) return TDReply(nil);
        id app = application(front.processIdentifier);
        id window = attribute(app, kAXFocusedWindowAttribute);
        id focused = attribute(app, kAXFocusedUIElementAttribute);
        if (!window || (keys && (!focused || secure(focused)))) return TDReply(nil);
        if (owner != front.processIdentifier || !same(window, windowRef) || (keys && !same(focused, focusRef))) {
            ++generation;
            elements = metadata = nil;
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
    NSArray *children = attribute(e, kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) { *cut = true; return; }
    if (children.count > 80 || (children.count && depth >= 10)) *cut = true;
    for (NSUInteger i = 0; i < MIN(children.count, 80) && depth < 10; ++i) {
        if (refs.count >= 160 || TDStopped()) { *cut = true; return; }
        visit(children[i], depth + 1, refs, rows, cut);
    }
}
uint64_t tandem_snapshot(uint8_t keep) {
    @autoreleasepool {
        if (keep) elements = metadata = nil;
        if (!current()) return TDReply(nil);
        NSMutableArray *refs = [NSMutableArray array], *rows = [NSMutableArray array];
        bool cut = false;
        visit(windowRef, 0, refs, rows, &cut);
        if (!current()) return TDReply(nil);
        if (keep) { elements = refs; metadata = rows; }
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
