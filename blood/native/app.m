#import "bridge.h"
#import <Carbon/Carbon.h>
#import <unistd.h>

void TDDictate(NSTextField *, NSTextField *, NSButton *, BOOL);
NSDictionary *TDAudioNext(void);
uint64_t TDDraftSession(NSString *text);
void TDStopSpeech(void);
void TDQuiet(void);
void tandem_close_http(void);

@interface TDPanel : NSPanel
@end
@implementation TDPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface TDController : NSObject <NSWindowDelegate>
@property(nonatomic) TDPanel *panel;
@property(nonatomic) NSPanel *hud;
@property(nonatomic) NSTextField *activity;
@property(nonatomic) NSStatusItem *item;
@property(nonatomic) NSTimeInterval lastEscape;
@property(nonatomic) NSTextField *draft, *status, *base, *model;
@property(nonatomic) NSButton *preload, *launcher, *clips, *permissions, *arrows, *run, *stop, *revise, *mic, *vision, *guide, *speak, *key;
@property(nonatomic) NSTextView *trail;
@property(nonatomic) NSDictionary *pending;
@property(nonatomic) NSMutableArray<NSString *> *corrections;
@property(nonatomic) BOOL running, closing, reviseAfterStop, hidden;
@property(nonatomic) NSString *original;
@end

static TDController *controller;
bool TDIsApp(void) { return controller != nil; }

@implementation TDController
- (void)toggle:(id)sender {
    if (NSApp.modalWindow) return;
    if (self.running) {
        [self.panel orderFrontRegardless];
        if (sender == nil && self.mic.enabled) [self dictate:nil];
    } else if (self.panel.visible) {
        TDQuiet();
        tandem_close_http();
        TDStopSpeech();
        self.mic.title = @"Dictate";
        [self.panel orderOut:nil];
    } else {
        [self.panel makeKeyAndOrderFront:nil];
        [self.panel makeFirstResponder:self.draft];
    }
}
- (void)escape:(NSEvent *)event {
    if (event.keyCode != kVK_Escape || event.isARepeat || !event.CGEvent ||
        CGEventGetIntegerValueField(event.CGEvent,kCGEventSourceUnixProcessID) == getpid()) return;
    if (!self.running) tandem_close_http();
    TDStopSpeech();
    self.mic.title = @"Dictate";
    if (self.lastEscape && event.timestamp - self.lastEscape <= 1) {
        self.lastEscape = 0;
        if (self.running) [self stop:nil];
        else TDQuiet();
    } else self.lastEscape = event.timestamp;
}
- (void)buildHUD {
    self.hud = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,302,46)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.hud.floatingPanel = YES;
    self.hud.level = NSFloatingWindowLevel;
    self.hud.hidesOnDeactivate = NO;
    self.hud.opaque = NO;
    self.hud.backgroundColor = NSColor.clearColor;
    self.hud.movableByWindowBackground = YES;
    self.hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSVisualEffectView *body = [[NSVisualEffectView alloc] initWithFrame:self.hud.contentView.bounds];
    body.material = NSVisualEffectMaterialHUDWindow;
    body.state = NSVisualEffectStateActive;
    body.wantsLayer = YES;
    body.layer.cornerRadius = 23;
    body.layer.masksToBounds = YES;
    self.hud.contentView = body;
    self.activity = [NSTextField labelWithString:@"Working…"];
    self.activity.frame = NSMakeRect(18,13,193,20);
    self.activity.lineBreakMode = NSLineBreakByTruncatingTail;
    [body addSubview:self.activity];
    NSButton *stop = [NSButton buttonWithTitle:@"Stop" target:self action:@selector(stop:)];
    stop.frame = NSMakeRect(213,7,78,32);
    [body addSubview:stop];
}
- (NSButton *)button:(NSString *)title action:(SEL)action x:(int)x y:(int)y width:(int)width {
    NSButton *button = [NSButton buttonWithTitle:title target:self action:action];
    button.frame = NSMakeRect(x,y,width,32);
    [self.panel.contentView addSubview:button];
    return button;
}
- (NSTextField *)field:(NSString *)value x:(int)x y:(int)y width:(int)width {
    NSTextField *field = [NSTextField textFieldWithString:value];
    field.frame = NSMakeRect(x,y,width,26);
    [self.panel.contentView addSubview:field];
    return field;
}
- (void)build {
    self.panel = [[TDPanel alloc] initWithContentRect:NSMakeRect(0,0,584,432)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.panel.title = @"Tandem · Blood";
    self.panel.releasedWhenClosed = NO;
    self.panel.floatingPanel = YES;
    self.panel.hidesOnDeactivate = NO;
    self.panel.delegate = self;
    self.panel.level = NSFloatingWindowLevel;
    self.panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    [self.panel center];
    [self buildHUD];
    self.corrections = [NSMutableArray array];
    self.status = [NSTextField labelWithString:@"Ready"];
    self.status.frame = NSMakeRect(20,389,140,23);
    self.status.lineBreakMode = NSLineBreakByTruncatingTail;
    self.preload = [NSButton checkboxWithTitle:@"Preload" target:self action:@selector(preloadChanged:)];
    self.preload.frame = NSMakeRect(164,391,96,22);
    self.preload.toolTip = @"Use nearby labels and pointer context during dictation. A keyless local model may receive a stable draft before Run. No actions run until submission.";
    [self.panel.contentView addSubview:self.preload];
    self.status.font = [NSFont boldSystemFontOfSize:15];
    self.status.textColor = NSColor.systemTealColor;
    [self.panel.contentView addSubview:self.status];
    self.vision = [NSButton checkboxWithTitle:@"Vision" target:nil action:nil];
    self.vision.frame = NSMakeRect(265,391,90,22);
    self.vision.toolTip = @"Offer one reviewed window screenshot at a time to the model.";
    [self.panel.contentView addSubview:self.vision];
    self.guide = [NSButton checkboxWithTitle:@"Guide" target:nil action:nil];
    self.guide.frame = NSMakeRect(360,391,80,22);
    [self.panel.contentView addSubview:self.guide];
    self.speak = [NSButton checkboxWithTitle:@"Speak reply" target:nil action:nil];
    self.speak.frame = NSMakeRect(448,391,116,22);
    [self.panel.contentView addSubview:self.speak];
    self.draft = [self field:@"" x:20 y:342 width:544];
    self.draft.placeholderString = @"Ask Tandem to do something on this Mac";
    self.draft.target = self;
    self.draft.action = @selector(submit:);
    self.run = [self button:@"Run" action:@selector(submit:) x:16 y:296 width:123];
    self.mic = [self button:@"Dictate" action:@selector(dictate:) x:144 y:296 width:115];
    self.stop = [self button:@"Stop" action:@selector(stop:) x:264 y:296 width:98];
    self.revise = [self button:@"Stop and revise" action:@selector(revise:) x:365 y:296 width:200];
    self.stop.enabled = self.revise.enabled = NO;
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(20,108,544,176);
    self.launcher = [self button:@"Launcher…" action:@selector(launcherSettings:) x:402 y:68 width:162];
    self.clips = [self button:@"Clips…" action:@selector(clips:) x:289 y:68 width:110];
    self.permissions = [self button:@"Permissions…" action:@selector(setup:) x:150 y:68 width:138];
    self.arrows = [self button:@"Voice Arrows" action:@selector(arrowMode:) x:16 y:68 width:132];
    self.trail = scroll.documentView;
    self.trail.editable = NO;
    self.trail.richText = NO;
    self.trail.textContainerInset = NSMakeSize(10,10);
    [self.panel.contentView addSubview:scroll];
    self.base = [self field:@"http://127.0.0.1:18642/v1" x:20 y:22 width:246];
    self.base.placeholderString = @"Provider URL";
    self.model = [self field:@"Qwen3-1.7B-Q4_K_M" x:274 y:22 width:196];
    self.model.placeholderString = @"Model";
    self.key = [self button:@"Key…" action:@selector(edit:) x:475 y:19 width:92];
}
- (void)append:(NSString *)line {
    if (self.running) self.activity.stringValue = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *display = [line stringByAppendingString:@"\n"];
    [self.trail.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:display
        attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13], NSForegroundColorAttributeName:NSColor.labelColor}]];
    [self.trail scrollRangeToVisible:NSMakeRange(self.trail.string.length,0)];
}
- (void)dictate:(id)sender { if (!self.running) tandem_close_http(); TDDictate(self.draft, self.status, self.mic, !self.running); }
- (void)preloadChanged:(id)sender {
    if (self.preload.state == NSControlStateValueOff) { tandem_close_http(); return; }
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Preload while dictating?";
    alert.informativeText = self.preload.toolTip;
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Allow this session"];
    if ([alert runModal] != NSAlertSecondButtonReturn) self.preload.state = NSControlStateValueOff;
}
- (void)launcherSettings:(id)sender {
    if (self.running || self.pending) return;
    TDStopSpeech();
    self.mic.title = @"Dictate";
    self.pending = @{@"kind":@"launcher"};
}
- (void)clips:(id)sender {
    if (self.running || self.pending) return;
    TDStopSpeech();
    self.mic.title = @"Dictate";
    self.pending = @{@"kind":@"clips", @"guide":@(self.guide.state == NSControlStateValueOn)};
    [self.panel makeFirstResponder:nil];
    [self.panel resignKeyWindow];
}
- (void)setup:(id)sender {
    if (!self.running && !self.pending) {
        TDStopSpeech();
        self.mic.title = @"Dictate";
        self.pending = @{@"kind":@"permissions"};
    }
}
- (void)arrowMode:(id)sender {
    if (self.running || self.pending || self.guide.state == NSControlStateValueOn) return;
    TDStopSpeech();
    TDQuiet();
    self.mic.title = @"Dictate";
    self.pending = @{@"kind":@"arrows"};
    [self setBusy:YES];
    self.mic.enabled = self.run.enabled = self.draft.enabled = self.revise.enabled = NO;
    [self.panel makeFirstResponder:nil];
    [self.panel resignKeyWindow];
}
- (void)edit:(id)sender {
    if (!self.running) self.pending = @{@"kind":@"key", @"base":self.base.stringValue};
}
- (void)submit:(id)sender {
    if (!self.draft.stringValue.length || self.pending) return;
    TDStopSpeech();
    TDQuiet();
    self.mic.title = @"Dictate";
    if (self.running) {
        [self.corrections addObject:self.draft.stringValue];
        self.draft.stringValue = @"";
        self.status.stringValue = @"Correction queued";
    } else {
        self.original = self.draft.stringValue;
        self.pending = @{@"session":@(TDDraftSession(self.original)), @"preload":@(self.preload.state == NSControlStateValueOn),
                         @"kind":@"run", @"goal":self.original, @"base":self.base.stringValue,
                         @"model":self.model.stringValue, @"guide":@(self.guide.state == NSControlStateValueOn),
                         @"vision":@(self.vision.state == NSControlStateValueOn), @"speak":@(self.speak.state == NSControlStateValueOn)};
        self.draft.stringValue = @"";
        self.trail.string = @"";
        self.reviseAfterStop = NO;
        [self setBusy:YES];
    }
    [self.panel makeFirstResponder:nil];
    [self.panel resignKeyWindow];
}
- (void)setBusy:(BOOL)busy {
    self.running = busy;
    self.lastEscape = 0;
    if (busy) {
        NSRect screen = (self.panel.screen ?: NSScreen.mainScreen).visibleFrame;
        [self.hud setFrameOrigin:NSMakePoint(NSMidX(screen)-151, NSMinY(screen)+20)];
        self.activity.stringValue = @"Thinking…";
        if (!self.hidden) [self.hud orderFrontRegardless];
    } else [self.hud orderOut:nil];
    self.stop.enabled = self.revise.enabled = busy;
    self.preload.enabled = self.launcher.enabled = self.clips.enabled = self.permissions.enabled = self.arrows.enabled = !busy;
    self.mic.enabled = self.run.enabled = self.draft.enabled = YES;
    self.base.enabled = self.model.enabled = self.vision.enabled = self.guide.enabled = self.key.enabled = !busy;
    self.run.title = busy ? @"Correct" : @"Run";
    self.draft.placeholderString = busy ? @"Type or dictate a correction" : @"Ask Tandem to do something on this Mac";
    self.status.stringValue = busy ? @"Working…" : @"Ready";
}
- (void)stop:(id)sender {
    self.activity.stringValue = @"Stopping…";
    TDStopSpeech();
    TDQuiet();
    self.mic.title = @"Dictate";
    [self.corrections removeAllObjects];
    TDStop();
}
- (void)revise:(id)sender { self.reviseAfterStop = YES; [self stop:sender]; }
- (void)windowWillClose:(NSNotification *)note { self.closing = YES; [self stop:nil]; }
@end

static OSStatus shortcut(EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID key = {0};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(key), NULL, &key) ||
        key.signature != 0x544e444d || key.id != 1) return eventNotHandledErr;
    [controller toggle:nil];
    return noErr;
}
uint8_t tandem_shortcuts(void) {
    @autoreleasepool {
        controller.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        controller.item.button.title = @"Tandem";
        controller.item.button.target = controller;
        controller.item.button.action = @selector(toggle:);
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
            [controller escape:event];
            return event;
        }];
        if (AXIsProcessTrusted()) {
            [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^(NSEvent *event) {
                [controller escape:event];
            }];
        }
        EventTypeSpec kind = {kEventClassKeyboard, kEventHotKeyPressed};
        if (InstallEventHandler(GetApplicationEventTarget(), shortcut, 1, &kind, NULL, NULL)) return 0;
        static EventHotKeyRef ref;
        EventHotKeyID identifier = {0x544e444d,1};
        if (RegisterEventHotKey(kVK_Space,controlKey | optionKey,identifier,GetApplicationEventTarget(),0,&ref) || !ref) return 2;
        return 1;
    }
}

uint8_t tandem_panel(uint8_t hidden) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (NSApp.activationPolicy != NSApplicationActivationPolicyAccessory &&
            ![NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]) {
            fputs("Could not activate as a menu-bar application.\n", stderr);
            return 0;
        }
        [NSApp finishLaunching];
        controller = [TDController new];
        controller.hidden = hidden != 0;
        [controller build];
        if (!controller.panel || !controller.draft || !controller.trail || !controller.hud || !controller.activity) {
            fputs("Could not initialize the panel and HUD.\n", stderr);
            return 0;
        }
        if (!hidden) [controller.panel makeKeyAndOrderFront:nil];
        return 1;
    }
}
static BOOL remember;
static NSInteger lastChange;
static double nextPoll;
uint64_t tandem_next_request(void) {
    @autoreleasepool {
        while (!controller.pending && !controller.closing && !TDStopped()) {
            NSMutableDictionary *audio = [TDAudioNext() mutableCopy];
            if (audio) {
                if (controller.preload.state == NSControlStateValueOn) {
                    [audio addEntriesFromDictionary:@{@"preload":@YES, @"base":controller.base.stringValue,
                        @"model":controller.model.stringValue, @"goal":controller.draft.stringValue,
                        @"guide":@(controller.guide.state == NSControlStateValueOn),
                        @"vision":@(controller.vision.state == NSControlStateValueOn)}];
                }
                return TDReply(audio);
            }
            if (remember && NSProcessInfo.processInfo.systemUptime >= nextPoll) {
                nextPoll = NSProcessInfo.processInfo.systemUptime + .4;
                return TDReply(@{@"kind":@"poll"});
            }
            TDPump(.02);
        }
        if (controller.closing || TDStopped()) return 0;
        NSDictionary *packet = controller.pending;
        controller.pending = nil;
        return TDReply(packet);
    }
}
uint64_t tandem_correction(void) {
    @autoreleasepool {
        if (!controller.corrections.count) return 0;
        NSString *value = controller.corrections.firstObject;
        [controller.corrections removeObjectAtIndex:0];
        return TDReply(value);
    }
}
void tandem_event(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        NSString *line = TDString(bytes,length);
        if (line) [controller append:line];
        TDPump(0);
    }
}
void tandem_end_run(const uint8_t *bytes, size_t length, const uint8_t *draft, size_t n, uint8_t failed) {
    @autoreleasepool {
        TDStopSpeech();
        controller.mic.title = @"Dictate";
        [controller setBusy:NO];
        controller.status.stringValue = failed ? @"Stopped" : @"Finished";
        [controller append:TDString(bytes,length) ?: @"No report."];
        NSMutableArray *parts = [NSMutableArray array];
        if (controller.reviseAfterStop && controller.original) [parts addObject:controller.original];
        if (n) [parts addObject:TDString(draft,n)];
        [parts addObjectsFromArray:controller.corrections];
        [controller.corrections removeAllObjects];
        if (controller.draft.stringValue.length) [parts addObject:controller.draft.stringValue];
        controller.draft.stringValue = [parts componentsJoinedByString:@" "];
        if (controller.reviseAfterStop) {
            [controller append:@"Some actions may already have run. Check the desktop before resubmitting."];
            if (!controller.hidden) [controller.panel makeKeyAndOrderFront:nil];
        }
        controller.original = nil;
    }
}

int64_t tandem_checklist(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSArray *rows = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n] options:0 error:nil];
        if (rows.count != 4) return -1;
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Tandem permissions";
        alert.informativeText = @"Accessibility controls apps. Screen Recording captures reviewed windows. Microphone and Speech Recognition enable voice input. Choose a permission to request access or open Settings.";
        [alert addButtonWithTitle:@"Continue"];
        for (NSString *row in rows) {
            NSButton *button = [alert addButtonWithTitle:row];
            button.enabled = [row hasSuffix:@"Request"] || [row hasSuffix:@"Open Settings"];
        }
        [alert addButtonWithTitle:@"Refresh"];
        return [alert runModal] - NSAlertSecondButtonReturn;
    }
}

uint64_t tandem_ask(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        NSArray *rows = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n] options:0 error:nil];
        if (!rows.count || TDStopped()) return 0;
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Which control?";
        alert.informativeText = @"Choose a row, type its number, or say a number. You’ll review the press separately.";
        NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0,0,450,64)];
        NSPopUpButton *list = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,32,450,30)];
        [list addItemsWithTitles:rows];
        [box addSubview:list];
        NSTextField *number = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,450,24)];
        number.placeholderString = @"Number (optional)";
        [box addSubview:number];
        alert.accessoryView = box;
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Choose"];
        [alert addButtonWithTitle:@"Say number"];
        NSModalResponse result = [alert runModal];
        if (TDStopped()) return 0;
        if (result == NSAlertThirdButtonReturn) return TDReply(@"listen");
        if (result != NSAlertSecondButtonReturn) return 0;
        return TDReply(number.stringValue.length ? number.stringValue : @(list.indexOfSelectedItem+1).stringValue);
    }
}

// Only the opt-in bit persists. Starting, clearing or disabling history sets
// a new baseline so old pasteboard contents cannot be ingested.
uint8_t tandem_clips(uint8_t mode) {
    @autoreleasepool {
        NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
        if (mode == 1 || mode == 2) [prefs setBool:mode == 1 forKey:@"launcher.rememberClips"];
        remember = [prefs boolForKey:@"launcher.rememberClips"];
        if (remember) lastChange = NSPasteboard.generalPasteboard.changeCount;
        return remember;
    }
}
uint64_t tandem_clip_poll(void) {
    @autoreleasepool {
        if (!remember) return 0;
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        if (board.changeCount == lastChange) return 0;
        lastChange = board.changeCount;
        NSArray *items = board.pasteboardItems;
        if (items.count != 1) return 0;
        NSPasteboardItem *item = items.firstObject;
        NSArray *skip = @[@"org.nspasteboard.ConcealedType", @"org.nspasteboard.TransientType",
                          @"org.nspasteboard.AutoGeneratedType", @"com.agilebits.onepassword",
                          @"com.apple.is-remote-clipboard", NSPasteboardTypeFileURL];
        for (NSString *type in item.types) if ([skip containsObject:type]) return 0;
        NSString *text = [item stringForType:NSPasteboardTypeString];
        if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 8192 || board.changeCount != lastChange) return 0;
        return TDReply(text);
    }
}
int64_t tandem_clip_menu(const uint8_t *bytes, size_t n, uint8_t enabled) {
    @autoreleasepool {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Clipboard history";
        alert.informativeText = @"Keep up to 20 distinct text clips in memory until you quit or disable history. Private text can be captured. Each insertion requires review.";
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:enabled ? @"Turn off and clear" : @"Enable history"];
        NSPopUpButton *list = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,430,30)];
        if (enabled) {
            [alert addButtonWithTitle:@"Clear"];
            NSArray *rows = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n] options:0 error:nil];
            if (rows.count) {
                [list addItemsWithTitles:rows];
                alert.accessoryView = list;
                [alert addButtonWithTitle:@"Review insertion…"];
            } else alert.informativeText = @"No clips yet. Copy text after enabling history.";
        }
        NSInteger action = [alert runModal] - NSAlertFirstButtonReturn;
        if (action == 1 || action == 2) return -action;
        return action == 3 ? list.indexOfSelectedItem+1 : 0;
    }
}
