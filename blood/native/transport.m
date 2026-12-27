#import "bridge.h"

// NSURLSession owns TLS, byte transport and redirect rejection. Blood owns the
// request schema, retry decision, event validation and dispatch boundary.
@interface TDResponse : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) int status;
@property(nonatomic) BOOL stream;
@property(nonatomic) BOOL finished;
@property(nonatomic) BOOL failed;
@property(nonatomic) NSMutableData *buffer;
@property(nonatomic) NSURLSession *session;
@property(nonatomic) NSURLSessionDataTask *task;
@property(nonatomic) double deadline;
@end
@implementation TDResponse
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task
        willPerformHTTPRedirection:(NSHTTPURLResponse *)r newRequest:(NSURLRequest *)req
        completionHandler:(void (^)(NSURLRequest *))answer { answer(nil); }
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task
        didReceiveResponse:(NSURLResponse *)response
        completionHandler:(void (^)(NSURLSessionResponseDisposition))answer {
    self.status = [(NSHTTPURLResponse *)response statusCode];
    self.stream = [response.MIMEType.lowercaseString isEqual:@"text/event-stream"] &&
                  self.status >= 200 && self.status < 300;
    answer(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    // Rejection diagnostics are never surfaced. Retain at most the probe prefix.
    if (self.status >= 400) {
        [self.buffer appendBytes:data.bytes length:MIN(data.length, 8192 - self.buffer.length)];
        return;
    }
    if (data.length + self.buffer.length > 8 * 1024 * 1024) {
        self.failed = YES;
        [task cancel];
    } else [self.buffer appendData:data];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.failed |= error != nil;
    self.finished = YES;
}
@end

static TDResponse *active;
static NSData *pendingKey;
void tandem_close_http(void) {
    pendingKey = nil;
    [active.session invalidateAndCancel];
    active.session = nil;
    active.task = nil;
    active = nil;
}
static bool usable(void) {
    return active && !active.failed && !TDStopped() &&
           NSProcessInfo.processInfo.systemUptime < active.deadline;
}
static int32_t sendRequest(bool early, bool decision, const uint8_t *url, size_t ulen, const uint8_t *body, size_t blen,
                    const uint8_t *key, size_t klen, uint64_t timeout) {
    @autoreleasepool {
        tandem_close_http();
        NSURL *endpoint = [NSURL URLWithString:TDString(url, ulen)];
        NSString *secret = TDString(key, klen);
        if (!endpoint.host.length || endpoint.user || endpoint.password || endpoint.query || endpoint.fragment ||
            !secret || [secret rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return -1;
        if (early && (klen || ![@[@"localhost",@"127.0.0.1",@"::1",@"[::1]"] containsObject:endpoint.host.lowercaseString])) return -1;
        if (![endpoint.scheme isEqual:@"https"] &&
            !([endpoint.scheme isEqual:@"http"] && [@[@"localhost", @"127.0.0.1", @"::1", @"[::1]"] containsObject:endpoint.host.lowercaseString])) return -1;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:endpoint];
        req.HTTPMethod = @"POST";
        req.HTTPBody = [NSData dataWithBytes:body length:blen];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        if (decision) [req setValue:secret forHTTPHeaderField:@"x-goog-api-key"];
        else if (klen) [req setValue:[@"Bearer " stringByAppendingString:secret] forHTTPHeaderField:@"Authorization"];
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForResource = timeout / 1000.0;
        config.HTTPShouldSetCookies = NO;
        config.URLCredentialStorage = nil;
        config.URLCache = nil;
        active = [TDResponse new];
        active.buffer = [NSMutableData data];
        active.deadline = NSProcessInfo.processInfo.systemUptime + config.timeoutIntervalForResource;
        active.session = [NSURLSession sessionWithConfiguration:config delegate:active delegateQueue:NSOperationQueue.mainQueue];
        active.task = [active.session dataTaskWithRequest:req];
        [active.task resume];
        if (early) return 1;
        while (usable() && !active.status && !active.finished) TDPump(0.005);
        return usable() ? active.status : -1;
    }
}
uint8_t tandem_is_stream(void) { return active.stream; }

// Return one UTF-8 line (including its terminator), or a full non-SSE response.
uint64_t tandem_receive(void) {
    @autoreleasepool {
        size_t scanned = 0;
        while (usable()) {
            size_t n = active.buffer.length;
            if (active.status >= 400 && (active.finished || n >= 8192)) {
                // The byte cap can land in the middle of a UTF-8 scalar.
                for (size_t i = 0; i <= MIN(3, n); i++) {
                    NSString *text = TDString(active.buffer.bytes, n - i);
                    if (text) return TDReply(text);
                }
                return TDReply(@"unreadable");
            }
            if (!active.stream && active.finished) return TDReply([active.buffer copy]);
            if (active.stream) {
                const uint8_t *p = active.buffer.bytes;
                while (scanned < n) {
                    if (p[scanned] == '\r' && scanned+1 == n && !active.finished) break;
                    uint8_t c = p[scanned++];
                    if (c == '\r' || c == '\n') {
                        if (c == '\r' && scanned < n && p[scanned] == '\n') scanned++;
                        NSData *line = [active.buffer subdataWithRange:NSMakeRange(0, scanned)];
                        [active.buffer replaceBytesInRange:NSMakeRange(0, scanned) withBytes:NULL length:0];
                        return TDReply(line);
                    }
                }
            }
            if (active.finished) break;
            TDPump(0.005);
        }
        return TDReply(nil);
    }
}

int32_t tandem_http(const uint8_t *url, size_t ulen, const uint8_t *body, size_t blen,
                    const uint8_t *key, size_t klen, uint64_t timeout) {
    return sendRequest(false, false, url, ulen, body, blen, key, klen, timeout);
}
int32_t tandem_decision(const uint8_t *body, size_t blen, const uint8_t *key, size_t klen, uint64_t timeout) {
    static const uint8_t endpoint[] = "https://generativelanguage.googleapis.com/v1beta/decisions";
    if (!klen || !timeout || timeout > 1000) return -1;
    return sendRequest(false, true, endpoint, sizeof(endpoint)-1, body, blen, key, klen, timeout);
}

// Dictation has no executor. It starts one ephemeral, nonstreaming request
// and can only pass bytes back to the submitted planner with the same key.
void tandem_prefetch(const uint8_t *url, size_t ulen, const uint8_t *body, size_t blen,
                     const uint8_t *match, size_t mlen) {
    @autoreleasepool {
        tandem_close_http();
        if (!mlen || TDStopped()) return;
        if (sendRequest(true,false,url,ulen,body,blen,(const uint8_t *)"",0,15000) == 1)
            pendingKey = [NSData dataWithBytes:match length:mlen];
    }
}
uint64_t tandem_take_plan(const uint8_t *match, size_t n, uint64_t ms) {
    @autoreleasepool {
        if (!pendingKey) return 0;
        NSData *answer = nil;
        if (pendingKey.length == n && !memcmp(match,pendingKey.bytes,n)) {
            double until = NSProcessInfo.processInfo.systemUptime + MIN(1.0, ms/1000.0);
            while (usable() && !active.finished && NSProcessInfo.processInfo.systemUptime < until) TDPump(.005);
            if (usable() && active.finished && !active.stream && active.status >= 200 && active.status < 300)
                answer = active.buffer.copy;
        }
        tandem_close_http();
        return TDReply(answer);
    }
}
