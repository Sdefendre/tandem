#import "bridge.h"
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import <EventKit/EventKit.h>
#import <signal.h>
#import <poll.h>
#import <errno.h>
#import <unistd.h>

static volatile sig_atomic_t interrupted;
static volatile sig_atomic_t serving;
static NSData *reply;

static void stopSignal(int n) {
    interrupted = 1;
    // A server blocked on stdin has no active side effect to unwind.
    if (serving) close(STDIN_FILENO);
}

void tandem_setup(uint8_t mcp) {
    serving = mcp;
    interrupted = 0;
    struct sigaction action = {0};
    action.sa_handler = stopSignal;
    sigemptyset(&action.sa_mask);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGTERM, &action, NULL);
    signal(SIGPIPE, SIG_IGN);
}

void TDStop(void) { interrupted = 1; }
#include "requests.inc"
bool TDStopped(void) {
    if (serving && current && !interrupted) drainRequests(0);
    return interrupted || current.cancelled;
}
uint8_t tandem_cancelled(void) { TDPump(0); return TDStopped(); }

void TDPump(double seconds) {
    @autoreleasepool {
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
        do {
            if (NSApp) {
                NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until
                                                      inMode:NSDefaultRunLoopMode dequeue:YES];
                if (event) [NSApp sendEvent:event];
                [NSApp updateWindows];
            } else {
                [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:until];
            }
        } while (until.timeIntervalSinceNow > 0 && !TDStopped());
    }
}

NSString *TDString(const uint8_t *bytes, size_t length) {
    return [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
}

// Single-thread, single-consumer mailbox. No pointers into the Blood heap survive a call.
uint64_t TDReply(id value) {
    reply = nil;
    if ([value isKindOfClass:NSData.class]) reply = value;
    else if ([value isKindOfClass:NSString.class]) reply = [value dataUsingEncoding:NSUTF8StringEncoding];
    else if (value) reply = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return reply.length;
}
uint64_t tandem_copy(uint8_t *out, size_t capacity) {
    size_t n = reply.length;
    if (n > capacity) return 0;
    if (n) memcpy(out, reply.bytes, n);
    reply = nil;
    return n;
}
uint64_t tandem_permissions(void) {
    @autoreleasepool {
        return TDReply(@{@"bundle": NSBundle.mainBundle.bundleIdentifier ?: @"CLI",
                         @"AXIsProcessTrusted": @(AXIsProcessTrusted()),
                         @"CGPreflightScreenCaptureAccess": @(CGPreflightScreenCaptureAccess()),
                         @"microphone": @([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]),
                         @"speech": @([SFSpeechRecognizer authorizationStatus]),
                         @"calendar": @([EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent])});
    }
}
uint8_t tandem_pause(uint64_t millis) {
    double end = NSProcessInfo.processInfo.systemUptime + millis / 1000.0;
    while (!TDStopped() && NSProcessInfo.processInfo.systemUptime < end) {
        TDPump(MIN(0.02, MAX(0.0, end - NSProcessInfo.processInfo.systemUptime)));
    }
    return !TDStopped();
}

void tandem_permission(uint64_t index, uint8_t prompt) {
    @autoreleasepool {
        NSArray *panes = @[@"Accessibility",@"ScreenCapture",@"Microphone",@"SpeechRecognition"];
        if (index >= panes.count || TDStopped()) return;
        if (!prompt) {
            NSString *url = [@"x-apple.systempreferences:com.apple.preference.security?Privacy_" stringByAppendingString:panes[index]];
            [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]];
        } else if (index == 0) {
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES});
        } else if (index == 1) {
            CGRequestScreenCaptureAccess();
        } else {
            NSString *key = index == 2 ? @"NSMicrophoneUsageDescription" : @"NSSpeechRecognitionUsageDescription";
            if (![[NSBundle.mainBundle objectForInfoDictionaryKey:key] length]) return;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            if (index == 2) [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted){
                dispatch_semaphore_signal(done);
            }];
            else [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus status){
                dispatch_semaphore_signal(done);
            }];
            while (!TDStopped() && dispatch_semaphore_wait(done, DISPATCH_TIME_NOW)) TDPump(.05);
        }
    }
}
