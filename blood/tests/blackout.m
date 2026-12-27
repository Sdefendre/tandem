#import <AppKit/AppKit.h>
#import <assert.h>
NSData *TDMaskedJPEG(CGImageRef, CGRect, NSArray<NSValue *> *);
int main(void) {
    @autoreleasepool {
        CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL,200,160,8,0,rgb,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(rgb);
        CGContextSetRGBFillColor(ctx,1,1,1,1);
        CGContextFillRect(ctx,CGRectMake(0,0,200,160));
        CGImageRef image = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        assert(!TDMaskedJPEG(image,CGRectZero,@[]));
        NSData *data = TDMaskedJPEG(image,CGRectMake(100,100,100,80),
            @[[NSValue valueWithRect:NSMakeRect(110,110,20,20)]]);
        CGImageRelease(image);
        NSBitmapImageRep *out = [NSBitmapImageRep imageRepWithData:data];
        assert(out.pixelsWide == 200 && out.pixelsHigh == 160);
        assert([out colorAtX:40 y:40].redComponent < .05);
        assert([out colorAtX:40 y:120].redComponent > .95);
        assert([out colorAtX:140 y:40].redComponent > .95);
        puts("PASS native JPEG blackout on synthetic 2x image");
    }
}
