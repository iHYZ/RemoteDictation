// Draw the app icon in AppKit at build time. No external image assets.
#import <Cocoa/Cocoa.h>

static NSColor *rgb(int hex) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0
                               green:((hex >> 8) & 255) / 255.0
                                blue:(hex & 255) / 255.0
                               alpha:1];
}
static NSBezierPath *roundRect(CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r) {
    return [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, h) xRadius:r yRadius:r];
}
static void drawIcon(void) {
    NSGradient *back = [[NSGradient alloc] initWithStartingColor:rgb(0x052449)
                                                     endingColor:rgb(0x16778b)];
    [back drawInBezierPath:roundRect(92, 92, 840, 840, 190) angle:67];
    NSGradient *body = [[NSGradient alloc] initWithStartingColor:rgb(0xb8eae6)
                                                     endingColor:rgb(0xffffff)];
    [body drawInBezierPath:roundRect(330, 177, 364, 670, 160) angle:90];
    [rgb(0x072f46) setFill];
    [roundRect(372, 375, 280, 430, 126) fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(458, 221, 108, 108)] fill];
    [rgb(0x64f6c9) setFill];
    const int heights[] = {80, 166, 270, 128, 76};
    for (int i = 0; i < 5; ++i)
        [roundRect(415 + 41 * i, 590 - heights[i] / 2, 30, heights[i], 15) fill];
    for (int i = 0; i < 2; ++i) {
        [roundRect(244 - 55 * i, 500 + 44 * i, 34, 180 - 88 * i, 17) fill];
        [roundRect(746 + 55 * i, 500 + 44 * i, 34, 180 - 88 * i, 17) fill];
    }
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2)
            return 1;
        for (int n = 16; n <= 512; n *= 2) {
            if (n == 64)
                continue;
            for (int scale = 1; scale <= 2; scale++) {
                int dim = n * scale;
                NSBitmapImageRep *rep =
                    [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                            pixelsWide:dim
                                                            pixelsHigh:dim
                                                         bitsPerSample:8
                                                       samplesPerPixel:4
                                                              hasAlpha:YES
                                                              isPlanar:NO
                                                        colorSpaceName:NSDeviceRGBColorSpace
                                                           bytesPerRow:0
                                                          bitsPerPixel:0];
                [NSGraphicsContext saveGraphicsState];
                NSGraphicsContext.currentContext =
                    [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
                CGContextScaleCTM(NSGraphicsContext.currentContext.CGContext, dim / 1024., dim / 1024.);
                drawIcon();
                [NSGraphicsContext restoreGraphicsState];
                NSString *path = [NSString
                    stringWithFormat:@"%s/icon_%dx%d%@.png", argv[1], n, n, scale == 2 ? @"@2x" : @""];
                if (![[rep representationUsingType:NSBitmapImageFileTypePNG
                                        properties:@{}] writeToFile:path atomically:YES])
                    return 2;
            }
        }
        return 0;
    }
}
