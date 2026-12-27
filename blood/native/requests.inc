// Main-thread mailbox. While a tool owns the desktop, TDStopped drains incoming
// frames including notifications, without re-entering Blood or sharing TDReply.
@interface TDRequest : NSObject
@property NSData *line;
@property id identifier;
@property BOOL cancelled;
@end
@implementation TDRequest
@end

static TDRequest *current;
static NSMutableArray<TDRequest *> *pending;
static NSMutableData *fragment;
static NSUInteger queuedBytes;
static bool oversized;

static bool requestID(id value) {
    return [value isKindOfClass:NSString.class] ||
        ([value isKindOfClass:NSNumber.class] &&
         CFGetTypeID((__bridge CFTypeRef)value) == CFNumberGetTypeID() &&
         !CFNumberIsFloatType((__bridge CFNumberRef)value));
}
static void enqueueFrame(NSData *line) {
    NSDictionary *packet = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if (![packet isKindOfClass:NSDictionary.class] || ![packet[@"jsonrpc"] isEqual:@"2.0"]) packet = nil;
    if (!packet[@"id"] && [packet[@"method"] isEqual:@"notifications/cancelled"]) {
        NSDictionary *params = packet[@"params"];
        if (![params isKindOfClass:NSDictionary.class] || !requestID(params[@"requestId"])) return;
        id ident = params[@"requestId"];
        if ([current.identifier isEqual:ident]) current.cancelled = YES;
        else for (TDRequest *req in pending) {
            if ([req.identifier isEqual:ident]) { req.cancelled = YES; break; }
        }
        return;
    }
    if (pending.count >= 256 || queuedBytes + line.length > 8388608) { interrupted = 1; return; }
    TDRequest *req = [TDRequest new];
    req.line = line;
    if ([packet[@"method"] isEqual:@"tools/call"] && requestID(packet[@"id"])) req.identifier = packet[@"id"];
    [pending addObject:req];
    queuedBytes += line.length;
}
static void drainRequests(int timeout) {
    @autoreleasepool {
        struct pollfd input = { STDIN_FILENO, POLLIN, 0 };
        int ready = poll(&input, 1, timeout);
        if (ready < 0 && errno != EINTR) interrupted = 1;
        if (ready <= 0) return;
        uint8_t bytes[16384];
        ssize_t n = read(STDIN_FILENO, bytes, sizeof(bytes));
        if (n <= 0) {
            if (!n || (errno != EINTR && errno != EAGAIN)) interrupted = 1;
            return;
        }
        for (ssize_t i = 0; i < n && !interrupted; i++) {
            if (bytes[i] == '\n') {
                enqueueFrame(oversized || !fragment.length ? [NSData dataWithBytes:" " length:1] : fragment.copy);
                fragment.length = 0;
                oversized = false;
            } else if (fragment.length < 1048576) [fragment appendBytes:&bytes[i] length:1];
            else oversized = true;
        }
    }
}
uint64_t tandem_request(void) {
    if (!pending) { pending = [NSMutableArray array]; fragment = [NSMutableData data]; }
    current = nil;
    while (!pending.count && !interrupted) drainRequests(100);
    if (interrupted) return TDReply(nil);
    current = pending.firstObject;
    [pending removeObjectAtIndex:0];
    queuedBytes -= current.line.length;
    return TDReply(current.line);
}
uint8_t tandem_request_status(void) {
    if (interrupted) return 2;
    return current.cancelled ? 1 : 0;
}
