// Compile this harness with the real panel implementation in the same
// translation unit. It never registers shortcuts or presents a window.
#import "../native/app.m"
#import <assert.h>

void tandem_setup(uint8_t);
uint64_t tandem_copy(uint8_t *, size_t);

static NSString *take(uint64_t size) {
    assert(size && size < 4096);
    uint8_t bytes[4096];
    assert(tandem_copy(bytes, sizeof(bytes)) == size);
    return TDString(bytes, size);
}

static void submit(NSString *draft) {
    controller.draft.stringValue = draft;
    [controller submit:nil];
}

int main(void) {
    @autoreleasepool {
        tandem_setup(0);
        assert(tandem_panel(1));
        assert(!controller.running && !controller.hud.visible && !controller.panel.visible);
        submit(@"List apps");
        assert(controller.running && controller.stop.enabled && !controller.model.enabled);
        assert([take(tandem_next_request()) containsString:@"List apps"]);
        submit(@"First correction");
        submit(@"Second correction");
        assert([take(tandem_correction()) isEqualToString:@"First correction"]);
        assert([take(tandem_correction()) isEqualToString:@"Second correction"]);
        assert(tandem_correction() == 0);
        [controller revise:nil];
        assert(TDStopped());
        tandem_end_run((const uint8_t *)"Cancelled.",10,NULL,0,1);
        assert(!controller.running && !controller.pending && !controller.stop.enabled);
        assert([controller.draft.stringValue isEqualToString:@"List apps"]);
        assert([controller.trail.string containsString:@"Some actions may already have run"]);
        assert(!controller.panel.visible && !controller.hud.visible);
        tandem_setup(0);
        TDPump(.15);
        assert(!controller.pending && !controller.running);
        submit(@"Second request");
        assert([take(tandem_next_request()) containsString:@"Second request"]);
        submit(@"unread");
        controller.draft.stringValue = @"still typing";
        tandem_end_run((const uint8_t *)"Done",4,(const uint8_t *)"queued",6,0);
        assert([controller.draft.stringValue isEqualToString:@"queued unread still typing"]);
        assert(!controller.pending && !controller.running && controller.model.enabled);
        assert(!controller.hud.visible && !controller.panel.visible);
        puts("PASS hidden AppKit correction order, Stop and revise, no replay, follow-up draft");
    }
}
