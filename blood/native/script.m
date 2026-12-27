#import "bridge.h"
#import <signal.h>

// Only the separate helper calls NSAppleScript. Never log an error dictionary,
// which can contain source text. Its process inherits no provider credentials.
uint64_t tandem_script_eval(const uint8_t *bytes, size_t size) {
    @autoreleasepool {
        NSString *source = TDString(bytes, size);
        if (!source || size > 16384) return TDReply(nil);
        NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
        NSDictionary *error = nil;
        NSAppleEventDescriptor *out = [script executeAndReturnError:&error];
        if (!script || error) return TDReply(nil);
        return TDReply(@{@"value": out.stringValue ?: @"Completed"});
    }
}

uint64_t tandem_script_run(const uint8_t *bytes, size_t size, uint64_t timeout) {
    @autoreleasepool {
        if (TDStopped() || !size || size > 16384 || !timeout) return TDReply(nil);
        NSURL *directory = NSBundle.mainBundle.executableURL.URLByDeletingLastPathComponent;
        if (!directory) return TDReply(nil);
        NSTask *task = [NSTask new];
        task.executableURL = [directory URLByAppendingPathComponent:@"TandemScriptBlood"];
        task.environment = @{};
        NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
        task.standardInput = input;
        task.standardOutput = output;
        task.standardError = NSFileHandle.fileHandleWithNullDevice;
        if (![task launchAndReturnError:nil]) return TDReply(nil);
        BOOL sent = [input.fileHandleForWriting writeData:[NSData dataWithBytes:bytes length:size] error:nil];
        [input.fileHandleForWriting closeAndReturnError:nil];
        double until = NSProcessInfo.processInfo.systemUptime + timeout / 1000.0;
        while (sent && task.running && !TDStopped() && NSProcessInfo.processInfo.systemUptime < until) TDPump(.02);
        if (task.running) {
            [task terminate];
            for (int i = 0; i < 25 && task.running; ++i) [NSThread sleepForTimeInterval:.02];
            if (task.running) kill(task.processIdentifier, SIGKILL);
            [task waitUntilExit];
            return TDReply(nil);
        }
        if (!sent || TDStopped() || task.terminationStatus != 0) return TDReply(nil);
        NSData *data = [output.fileHandleForReading readDataToEndOfFileAndReturnError:nil];
        return TDReply(data);
    }
}
