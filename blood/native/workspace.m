#import "bridge.h"
#import <fcntl.h>
#import <unistd.h>
#import <poll.h>
#import <termios.h>

static bool front(NSRunningApplication *app) {
    for (int i = 0; i < 60 && !TDStopped(); ++i) {
        if (app.isTerminated) return false;
        if (app.isActive) return true;
        TDPump(.05);
    }
    return false;
}

bool TDIsApp(void);
static bool consoleReview(NSString *prompt) {
    if (!isatty(STDIN_FILENO) || !isatty(STDERR_FILENO) || tcflush(STDIN_FILENO, TCIFLUSH)) return false;
    fprintf(stderr, "%s\nApprove? [y/N] ", prompt.UTF8String);
    fflush(stderr);
    struct pollfd input = { STDIN_FILENO, POLLIN, 0 };
    while (!TDStopped()) {
        int ready = poll(&input, 1, 100);
        if (!ready) continue;
        if (ready < 0 || !(input.revents & POLLIN)) return false;
        char reply[16];
        return read(STDIN_FILENO, reply, sizeof(reply)) == 2 && reply[1] == '\n' &&
               (reply[0] == 'y' || reply[0] == 'Y');
    }
    return false;
}

static bool dialogReview(NSString *prompt, bool client) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    if (![session[(__bridge NSString *)kCGSessionOnConsoleKey] boolValue] ||
        ![session[(__bridge NSString *)kCGSessionLoginDoneKey] boolValue] ||
        [session[@"CGSSessionScreenIsLocked"] boolValue]) return false;
    [NSApplication sharedApplication];
    if (NSApp.activationPolicy == NSApplicationActivationPolicyProhibited &&
        ![NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]) return false;
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = client ? @"Allow an MCP client to perform this action?" : @"Allow Tandem to perform this action?";
    alert.informativeText = client ? @"The client will receive the result, which may include window content. Review the target and arguments, then click to allow once." :
                                    @"Results may include window content shared with the provider. Review the target and arguments, then click to allow once.";
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(0, 0, 460, 220);
    NSTextView *view = scroll.documentView;
    view.editable = NO;
    view.richText = NO;
    view.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    view.string = prompt;
    alert.accessoryView = scroll;
    [alert addButtonWithTitle:@"Deny"].keyEquivalent = @"\r";
    NSButton *allow = [alert addButtonWithTitle:@"Allow once"];
    allow.keyEquivalent = @"";
    allow.enabled = NO;
    alert.window.level = NSModalPanelWindowLevel;
    [NSApp activate];
    NSTimeInterval unlock = NSProcessInfo.processInfo.systemUptime + .6;
    __block BOOL clicked = NO;
    id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskKeyDown
        handler:^NSEvent *(NSEvent *event) {
            clicked = event.type == NSEventTypeLeftMouseDown && event.timestamp >= unlock &&
                event.window == alert.window && allow.enabled && event.CGEvent &&
                CGEventGetIntegerValueField(event.CGEvent,kCGEventSourceUnixProcessID) != getpid() &&
                NSPointInRect([allow convertPoint:event.locationInWindow fromView:nil], allow.bounds);
            return event;
        }];
    NSTimer *watch = [NSTimer timerWithTimeInterval:.05 repeats:YES block:^(NSTimer *t) {
        if (TDStopped() && NSApp.modalWindow == alert.window) [NSApp abortModal];
        else allow.enabled = NSProcessInfo.processInfo.systemUptime >= unlock;
    }];
    [NSRunLoop.mainRunLoop addTimer:watch forMode:NSModalPanelRunLoopMode];
    NSModalResponse result = [alert runModal];
    [watch invalidate];
    if (monitor) [NSEvent removeMonitor:monitor];
    return clicked && result == NSAlertSecondButtonReturn && !TDStopped();
}

uint8_t tandem_review(const uint8_t *bytes, size_t size, uint8_t mode) {
    @autoreleasepool {
        NSString *prompt = TDString(bytes, size);
        if (!prompt || TDStopped()) return 0;
        NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
        bool approved = (mode || TDIsApp()) ? dialogReview(prompt, mode == 1) : consoleReview(prompt);
        if (app && !app.isActive && !app.isTerminated && !TDStopped()) {
            [app activateWithOptions:0];
            if (!front(app)) return 0;
        }
        return approved && !TDStopped();
    }
}

uint64_t tandem_apps(void) {
    @autoreleasepool {
        NSMutableArray *names = [NSMutableArray array];
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.localizedName.length)
                [names addObject:app.localizedName];
        }
        [names sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
        return TDReply([names componentsJoinedByString:@"\n"]);
    }
}

static NSURL *installed(NSString *name) {
    if (!name.length || [name containsString:@"/"] || [name containsString:@":"]) return nil;
    for (NSString *folder in @[@"/Applications", @"/System/Applications", @"/System/Applications/Utilities",
                                @"/Applications/Utilities", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]]) {
        for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
            if ([file.pathExtension isEqual:@"app"] && [file.stringByDeletingPathExtension caseInsensitiveCompare:name] == NSOrderedSame)
                return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:file]];
        }
    }
    return nil;
}

uint8_t tandem_open(const uint8_t *bytes, size_t length, uint8_t kind) {
    @autoreleasepool {
        NSString *value = TDString(bytes, length);
        NSWorkspace *ws = NSWorkspace.sharedWorkspace;
        if (!value || TDStopped()) return 0;
        if (kind == 1) {
            NSDictionary *paths = @{@"home": @"", @"desktop": @"Desktop", @"downloads": @"Downloads", @"documents": @"Documents"};
            NSString *folder = paths[value];
            if (!folder) return 0;
            NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:folder];
            if (![ws selectFile:nil inFileViewerRootedAtPath:path]) return 0;
            NSRunningApplication *finder = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"].firstObject;
            return finder && front(finder);
        }
        if (kind == 2) {
            NSURL *note = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:
                           [NSString stringWithFormat:@"Tandem-%@.txt", NSUUID.UUID.UUIDString]];
            NSData *data = [NSData dataWithBytes:bytes length:length];
            if (![data writeToURL:note options:NSDataWritingWithoutOverwriting error:nil] ||
                ![data isEqual:[NSData dataWithContentsOfURL:note]]) return 0;
            if (!TDStopped()) [ws activateFileViewerSelectingURLs:@[note]];
            return 1;
        }
        NSURL *target = nil, *address = nil;
        if (kind == 3) {
            address = [NSURL URLWithString:value];
            if (![address.scheme isEqual:@"https"] || !address.host.length || address.user || address.password) return 0;
            target = [ws URLForApplicationWithBundleIdentifier:@"com.apple.Safari"];
        } else if (kind == 0) {
            for (NSRunningApplication *app in ws.runningApplications) {
                if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.localizedName &&
                    [app.localizedName caseInsensitiveCompare:value] == NSOrderedSame && app.processIdentifier != getpid()) {
                    [app activateWithOptions:0];
                    return front(app);
                }
            }
            target = installed(value);
        }
        if (!target || TDStopped()) return 0;
        __block NSRunningApplication *opened = nil;
        __block bool finished = false;
        void (^done)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *app, NSError *error) {
            opened = error ? nil : app;
            finished = true;
        };
        NSWorkspaceOpenConfiguration *config = NSWorkspaceOpenConfiguration.configuration;
        if (address) [ws openURLs:@[address] withApplicationAtURL:target configuration:config completionHandler:done];
        else [ws openApplicationAtURL:target configuration:config completionHandler:done];
        for (int i = 0; i < 100 && !finished && !TDStopped(); ++i) TDPump(.05);
        return opened && front(opened);
    }
}

uint64_t tandem_catalog(void) {
    @autoreleasepool {
        NSMutableSet *names = [NSMutableSet set];
        for (NSString *folder in @[@"/Applications", @"/System/Applications", @"/System/Applications/Utilities",
                                   @"/Applications/Utilities", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]]) {
            for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
                if ([file.pathExtension isEqual:@"app"]) [names addObject:file.stringByDeletingPathExtension];
            }
        }
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
            if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.localizedName.length &&
                app.processIdentifier != getpid()) [names addObject:app.localizedName];
        }
        return TDReply([names.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]);
    }
}

int64_t tandem_choose(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        NSArray *list = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:length] options:0 error:nil];
        if (!list.count || TDStopped()) return -1;
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Which app do you want to open?";
        NSPopUpButton *menu = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,330,28)];
        [menu addItemsWithTitles:list];
        alert.accessoryView = menu;
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Open"];
        if ([alert runModal] != NSAlertSecondButtonReturn || TDStopped()) return -1;
        return menu.indexOfSelectedItem;
    }
}
