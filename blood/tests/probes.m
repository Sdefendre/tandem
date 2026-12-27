// Synthetic fixtures only by default. --marker briefly displays a ring.
// --visual-probe sends only generated cards to the local Swift fixture endpoint.
#import "../native/bridge.h"
#import <assert.h>

void tandem_setup(uint8_t);
uint64_t tandem_copy(uint8_t *,size_t);
uint8_t tandem_overlay(const uint8_t *, size_t, uint8_t);
void tandem_prefetch(const uint8_t *,size_t,const uint8_t *,size_t,const uint8_t *,size_t);
uint64_t tandem_take_plan(const uint8_t *,size_t,uint64_t);
int32_t tandem_http(const uint8_t *,size_t,const uint8_t *,size_t,const uint8_t *,size_t,uint64_t);
uint64_t tandem_receive(void);
void tandem_close_http(void);

static NSData *readReply(uint64_t length) {
    assert(length && length <= 8388608);
    NSMutableData *data = [NSMutableData dataWithLength:length];
    assert(tandem_copy(data.mutableBytes,length) == length);
    return data;
}
static void earlyPlan(const char *url) {
    const uint8_t *identity = (const uint8_t *)"request";
    void (^begin)(void) = ^{
        tandem_prefetch((const uint8_t *)url,strlen(url),(const uint8_t *)"{}",2,identity,7);
    };
    begin();
    NSData *reply = readReply(tandem_take_plan(identity,7,2000));
    assert([TDString(reply.bytes,reply.length) isEqual:@"fixture"]);
    assert(!tandem_take_plan(identity,7,100));
    begin();
    assert(!tandem_take_plan((const uint8_t *)"changed",7,100));
    assert(!tandem_take_plan(identity,7,100));
    begin();
    tandem_close_http();
    assert(!tandem_take_plan(identity,7,100));
    puts("PASS speculative transport single use, mismatch and cancellation");
}
static void marker(void) {
    [NSApplication sharedApplication];
    NSWindow *original = NSApp.keyWindow;
    NSScreen *screen = NSScreen.screens.firstObject;
    assert(screen);
    CGFloat x = NSMidX(screen.frame), y = NSHeight(screen.frame)/3;
    NSArray *marks = @[@{@"kind":@"circle",@"x":@(x-20),@"y":@(y-20),@"width":@40,@"height":@40}];
    NSData *data = [NSJSONSerialization dataWithJSONObject:marks options:0 error:nil];
    __block NSPanel *seen = nil;
    [NSTimer scheduledTimerWithTimeInterval:.1 repeats:NO block:^(NSTimer *timer){
        for (NSPanel *p in NSApp.windows) {
            if (!p.visible || ![p.contentView isKindOfClass:NSClassFromString(@"TDCanvas")]) continue;
            if (!NSEqualRects(p.frame,screen.frame)) continue;
            assert(p.ignoresMouseEvents && (p.styleMask & NSWindowStyleMaskNonactivatingPanel));
            assert([[p.contentView valueForKey:@"marks"] isEqual:marks]);
            assert(NSApp.keyWindow == original);
            seen = p;
        }
    }];
    assert(tandem_overlay(data.bytes,data.length,1));
    assert(seen && !seen.visible && NSApp.keyWindow == original);
    puts("PASS nonactivating marker and dismissal");
}
static NSData *card(int edge, NSString *digits, NSInteger green, int row) {
    NSBitmapImageRep *image = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:edge
        pixelsHigh:edge bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
    [NSColor.whiteColor setFill];
    NSRectFill(NSMakeRect(0,0,edge,edge));
    if (digits) {
        NSDictionary *attrs = @{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:edge/3.0 weight:NSFontWeightBold],
                                NSForegroundColorAttributeName:NSColor.blackColor};
        NSSize size = [digits sizeWithAttributes:attrs];
        [digits drawAtPoint:NSMakePoint((edge-size.width)/2,(edge-size.height)/2) withAttributes:attrs];
    } else for (int i=0; i<3; i++) {
        [(i == green ? NSColor.greenColor : NSColor.redColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect((i+.5)*edge/3-edge/8,edge*(2+row)/16,edge/4,edge/4)] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
    return [image representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.75}];
}
static void cards(BOOL send) {
    const uint8_t url[] = "http://127.0.0.1:18652/v1/chat/completions";
    NSArray *numbers = @[@"613",@"287",@"904",@"356",@"520",@"839",@"472",@"195"];
    NSArray *locations = @[@"right",@"none",@"left",@"center",@"left",@"none",@"center",@"right"];
    for (int edge=224; edge<=448; edge*=2) for (NSArray *group in @[numbers,locations]) {
        int correct = 0;
        NSMutableArray *times = [NSMutableArray array];
        for (int i=0; i<8; i++) @autoreleasepool {
            NSString *answer = group[i];
            NSData *jpeg = card(edge,group == numbers ? answer : nil,[@[@"left",@"center",@"right"] indexOfObject:answer],i);
            assert([NSBitmapImageRep imageRepWithData:jpeg].pixelsWide == edge);
            if (!send) continue;
            NSString *prompt = group == numbers ? @"Read the three digits. Reply only with those digits." :
                @"Which circle is green? Reply with exactly one word: left, center, right, or none.";
            NSString *image = [@"data:image/jpeg;base64," stringByAppendingString:[jpeg base64EncodedStringWithOptions:0]];
            NSArray *parts = @[@{@"type":@"text",@"text":prompt},@{@"type":@"image_url",@"image_url":@{@"url":image}}];
            NSDictionary *request = @{@"model":@"local-vlm",@"max_tokens":@12,@"temperature":@0,
                                      @"messages":@[@{@"role":@"user",@"content":parts}]};
            NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
            double start = NSProcessInfo.processInfo.systemUptime;
            int code = tandem_http(url,sizeof(url)-1,body.bytes,body.length,(const uint8_t *)"",0,120000);
            assert(code >= 200 && code < 300);
            NSDictionary *result = [NSJSONSerialization JSONObjectWithData:readReply(tandem_receive()) options:0 error:nil];
            tandem_close_http();
            [times addObject:@((NSProcessInfo.processInfo.systemUptime-start)*1000)];
            NSString *text = result[@"choices"][0][@"message"][@"content"];
            if ([[text.lowercaseString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqual:answer]) correct++;
        }
        if (send) {
            [times sortUsingSelector:@selector(compare:)];
            printf("edge=%d digits=%d correct=%d/8 median_ms=%.1f\n",edge,group == numbers,correct,
                   ([times[3] doubleValue]+[times[4] doubleValue])/2);
            assert(correct);
        }
    }
    puts("PASS 32 synthetic digit and color fixtures");
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        tandem_setup(0);
        if (argc == 2 && !strcmp(argv[1],"--marker")) marker();
        else if (argc == 2 && !strcmp(argv[1],"--visual-probe")) cards(YES);
        else if (argc == 2 && !strncmp(argv[1],"http://127.0.0.1:",17)) earlyPlan(argv[1]);
        else if (argc == 1) cards(NO);
        else return 2;
    }
}
