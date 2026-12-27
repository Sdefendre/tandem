#import "bridge.h"

@interface TDCanvas : NSView
@property(nonatomic) NSArray *marks;
@property(nonatomic) NSPoint origin;
@end
static NSColor *color(NSString *hex, NSColor *fallback) {
    if (!hex.length) return fallback;
    unsigned n = 0;
    if (![[NSScanner scannerWithString:[hex substringFromIndex:1]] scanHexInt:&n]) return fallback;
    if (hex.length == 4) n = ((n & 0xf00) << 8 | (n & 0xf0) << 4 | (n & 15)) * 17;
    return [NSColor colorWithSRGBRed:(n >> 16) / 255.0 green:((n >> 8) & 255) / 255.0 blue:(n & 255) / 255.0 alpha:1];
}
@implementation TDCanvas
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    for (NSDictionary *m in self.marks) {
        NSPoint point = NSMakePoint([m[@"x"] doubleValue] - self.origin.x, [m[@"y"] doubleValue] - self.origin.y);
        NSBezierPath *path = [NSBezierPath bezierPath];
        if ([m[@"kind"] isEqual:@"circle"]) {
            NSRect rect = NSMakeRect(point.x, point.y, [m[@"width"] doubleValue], [m[@"height"] doubleValue]);
            [path appendBezierPathWithOvalInRect:rect];
            point = NSMakePoint(NSMidX(rect), NSMaxY(rect)+18);
        } else if ([m[@"kind"] isEqual:@"arrow"]) {
            NSPoint start = NSMakePoint([m[@"from_x"] doubleValue] - self.origin.x, [m[@"from_y"] doubleValue] - self.origin.y);
            [path moveToPoint:start];
            [path lineToPoint:point];
            double angle = atan2(point.y-start.y, point.x-start.x);
            for (int sign = -1; sign <= 1; sign += 2) {
                [path moveToPoint:point];
                [path lineToPoint:NSMakePoint(point.x-16*cos(angle+sign*.5), point.y-16*sin(angle+sign*.5))];
            }
            point.y += 22;
        }
        [NSColor.systemOrangeColor setStroke];
        path.lineWidth = 4;
        path.lineCapStyle = NSLineCapStyleRound;
        [path stroke];
        NSString *text = m[@"text"];
        if (text.length) {
            NSDictionary *attrs = @{NSFontAttributeName: [NSFont boldSystemFontOfSize:15],
                                     NSForegroundColorAttributeName: color(m[@"text_color"], NSColor.whiteColor)};
            NSSize size = [text sizeWithAttributes:attrs];
            NSRect rect = NSMakeRect(point.x-size.width/2, point.y-size.height/2, size.width, size.height);
            [color(m[@"background_color"], NSColor.blackColor) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect,-8,-4) xRadius:6 yRadius:6] fill];
            [text drawInRect:rect withAttributes:attrs];
        }
    }
}
@end

static NSArray<NSPanel *> *panels, *marker;
void tandem_clear(void) {
    for (NSPanel *p in panels) [p orderOut:nil];
    for (NSPanel *p in marker) [p orderOut:nil];
    panels = marker = nil;
}
uint8_t tandem_overlay(const uint8_t *bytes, size_t length, uint8_t flash) {
    @autoreleasepool {
        NSArray *marks = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:length] options:0 error:nil];
        if (![marks isKindOfClass:NSArray.class] || !marks.count || marks.count > 12 || TDStopped()) return 0;
        [NSApplication sharedApplication];
        NSArray<NSScreen *> *screens = NSScreen.screens;
        if (!screens.count) return 0;
        CGFloat top = NSMaxY(screens.firstObject.frame);
        for (NSDictionary *m in marks) {
            BOOL visible = NO;
            for (NSScreen *screen in screens) {
                NSRect frame = screen.frame;
                frame.origin.y = top - NSMaxY(frame);
                NSRect rect = NSMakeRect([m[@"x"] doubleValue], [m[@"y"] doubleValue],
                                         MAX(1, [m[@"width"] doubleValue]), MAX(1, [m[@"height"] doubleValue]));
                if (NSIntersectsRect(rect, frame)) visible = YES;
            }
            if (!visible) return 0;
        }
        NSMutableArray *next = [NSMutableArray array];
        for (NSScreen *screen in screens) {
            NSPanel *panel = [[NSPanel alloc] initWithContentRect:screen.frame
                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                backing:NSBackingStoreBuffered defer:NO];
            panel.opaque = NO;
            panel.backgroundColor = NSColor.clearColor;
            panel.ignoresMouseEvents = YES;
            panel.hasShadow = NO;
            panel.hidesOnDeactivate = NO;
            panel.level = NSFloatingWindowLevel;
            panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
            TDCanvas *canvas = [[TDCanvas alloc] initWithFrame:panel.contentView.bounds];
            canvas.marks = marks;
            canvas.origin = NSMakePoint(NSMinX(screen.frame), top - NSMaxY(screen.frame));
            panel.contentView = canvas;
            [next addObject:panel];
        }
        for (NSPanel *p in (flash ? marker : panels)) [p orderOut:nil];
        if (flash) marker = next; else panels = next;
        for (NSPanel *p in next) { [p orderFrontRegardless]; [p display]; }
        if (flash) {
            TDPump(.65);
            for (NSPanel *p in marker) [p orderOut:nil];
            marker = nil;
        }
        return !TDStopped();
    }
}
