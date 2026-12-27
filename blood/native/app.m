#import "bridge.h"

void TDDictate(NSTextField *, NSTextField *, NSButton *);
void TDStopSpeech(void);
void TDQuiet(void);

@interface TDPanel : NSPanel
@end
@implementation TDPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface TDController : NSObject <NSWindowDelegate>
@property(nonatomic) TDPanel *panel;
@property(nonatomic) NSTextField *draft, *status, *base, *model;
@property(nonatomic) NSButton *run, *stop, *revise, *mic, *vision, *guide, *speak, *key;
@property(nonatomic) NSTextView *trail;
@property(nonatomic) NSDictionary *pending;
@property(nonatomic) NSMutableArray<NSString *> *corrections;
@property(nonatomic) BOOL running, closing, reviseAfterStop;
@property(nonatomic) NSString *original;
@end

static TDController *controller;
bool TDIsApp(void) { return controller != nil; }

@implementation TDController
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
    [self.panel center];
    self.corrections = [NSMutableArray array];
    self.status = [NSTextField labelWithString:@"Ready"];
    self.status.frame = NSMakeRect(20,389,232,23);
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
    scroll.frame = NSMakeRect(20,72,544,212);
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
    NSString *display = [line stringByAppendingString:@"\n"];
    [self.trail.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:display
        attributes:@{NSFontAttributeName:[NSFont systemFontOfSize:13], NSForegroundColorAttributeName:NSColor.labelColor}]];
    [self.trail scrollRangeToVisible:NSMakeRange(self.trail.string.length,0)];
}
- (void)dictate:(id)sender { TDDictate(self.draft, self.status, self.mic); }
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
        self.pending = @{@"kind":@"run", @"goal":self.original, @"base":self.base.stringValue,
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
    self.stop.enabled = self.revise.enabled = busy;
    self.base.enabled = self.model.enabled = self.vision.enabled = self.guide.enabled = self.key.enabled = !busy;
    self.run.title = busy ? @"Correct" : @"Run";
    self.draft.placeholderString = busy ? @"Type or dictate a correction" : @"Ask Tandem to do something on this Mac";
    self.status.stringValue = busy ? @"Working…" : @"Ready";
}
- (void)stop:(id)sender {
    TDStopSpeech();
    TDQuiet();
    self.mic.title = @"Dictate";
    [self.corrections removeAllObjects];
    TDStop();
}
- (void)revise:(id)sender { self.reviseAfterStop = YES; [self stop:sender]; }
- (void)windowWillClose:(NSNotification *)note { self.closing = YES; [self stop:nil]; }
@end

uint8_t tandem_panel(uint8_t hidden) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        if (![NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]) return 0;
        [NSApp finishLaunching];
        controller = [TDController new];
        [controller build];
        if (!controller.panel || !controller.draft || !controller.trail) return 0;
        if (!hidden) [controller.panel makeKeyAndOrderFront:nil];
        return 1;
    }
}
uint64_t tandem_next_request(void) {
    @autoreleasepool {
        while (!controller.pending && !controller.closing && !TDStopped()) TDPump(.03);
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
        if (controller.reviseAfterStop) [controller.panel makeKeyAndOrderFront:nil];
        controller.original = nil;
    }
}
