#import <AppKit/AppKit.h>
#import <assert.h>
#import "../native/capture.m"

// Drive the stream handler with generated frames. No capture or TCC access.
static void sample(TDLive *receiver, int tick, SCFrameStatus status, uint8_t luma) {
    CVPixelBufferRef pixels = NULL;
    assert(CVPixelBufferCreate(NULL,128,96,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,NULL,&pixels) == 0);
    assert(CVPixelBufferLockBaseAddress(pixels,0) == 0);
    memset(CVPixelBufferGetBaseAddressOfPlane(pixels,0),luma,
           CVPixelBufferGetBytesPerRowOfPlane(pixels,0)*CVPixelBufferGetHeightOfPlane(pixels,0));
    CVPixelBufferUnlockBaseAddress(pixels,0);
    CMVideoFormatDescriptionRef format = NULL;
    assert(CMVideoFormatDescriptionCreateForImageBuffer(NULL,pixels,&format) == 0);
    CMSampleTimingInfo timing = {CMTimeMake(1,2), CMTimeMake(tick,2), kCMTimeInvalid};
    CMSampleBufferRef buffer = NULL;
    assert(CMSampleBufferCreateReadyWithImageBuffer(NULL,pixels,format,&timing,&buffer) == 0);
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(buffer,true);
    NSMutableDictionary *entry = attachments.firstObject;
    entry[SCStreamFrameInfoStatus] = @(status);
    [receiver consume:buffer];
    CFRelease(buffer);
    CFRelease(format);
    CVPixelBufferRelease(pixels);
}

static void streamFrames(void) {
    TDLive *receiver = [TDLive new];
    sample(receiver,1,SCFrameStatusIdle,16);
    assert(!receiver.luma);
    sample(receiver,3,SCFrameStatusComplete,128);
    assert(receiver.luma.length == 4096 && !receiver.failed);
    NSData *before = receiver.luma;
    sample(receiver,2,SCFrameStatusComplete,32);
    sample(receiver,3,SCFrameStatusComplete,32);
    sample(receiver,4,SCFrameStatusBlank,32);
    assert(receiver.luma == before);
    sample(receiver,5,SCFrameStatusComplete,32);
    assert(![receiver.luma isEqual:before] && ((const uint8_t *)receiver.luma.bytes)[4095] == 32);
    puts("PASS synthetic SCStream complete, stale, duplicate, blank and idle frames");
}
int main(void) {
    @autoreleasepool {
        streamFrames();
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
