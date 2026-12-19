// A1513, macOS. Public protocol references are listed in README.md.
#include "Remote.h"
#include <IOKit/hid/IOHIDManager.h>
#include <portaudio.h>
#include <speex/speex.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static IOHIDManagerRef manager;
static IOHIDDeviceRef control, buttons;
static UInt8 input[256];
static int held, streaming, enabled;

int connected(void) { return control && buttons; }
int has_remote(void) { return control != NULL; }
void listen_keys(int state) { enabled = state; }

static int prefer_f0;
static int property(IOHIDDeviceRef d, CFStringRef key) {
    int v = -1;
    CFTypeRef obj = IOHIDDeviceGetProperty(d, key);
    if (obj && CFGetTypeID(obj) == CFNumberGetTypeID())
        CFNumberGetValue(obj, kCFNumberIntType, &v);
    return v;
}

int set_mic(int on) {
    if (!control || (on == streaming))
        return streaming;
    // 0x98 is the feature ID used by VoiceRemote. The F0 route also passed
    // the exact buffer to 0x001d in the A1513 AF trace.
    UInt8 cmd[] = {0x98, on ? 1 : 0};
    const int ids[] = {prefer_f0 ? 0xf0 : 0x98, prefer_f0 ? 0x98 : 0xf0};
    for (int i = 0; i < 2; i++) {
        IOReturn rc = IOHIDDeviceSetReport(control, kIOHIDReportTypeFeature, ids[i], cmd, 2);
        fprintf(stderr, "HID feature id=%02x data=98 %02x status=%08x\n", ids[i], cmd[1], rc);
        if (rc == kIOReturnSuccess) {
            prefer_f0 = (ids[i] == 0xf0);
            streaming = !!on;
            break;
        }
    }
    return streaming;
}
void retry_f0(void) {
    if (prefer_f0)
        return;
    prefer_f0 = 1;
    streaming = 0;
    set_mic(1);
}
static void report(void *ctx, IOReturn rc, void *sender, IOHIDReportType type, uint32_t rid,
                   uint8_t *bytes, CFIndex n) {
    if (!enabled || rc || rid != 0xfa || n < 2 || sender != buttons)
        return;
    int down = !!(bytes[1] & 0x10);
    if (down != held) {
        held = down;
        edge(down);
    }
}
static void attach(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef dev) {
    int p = property(dev, CFSTR(kIOHIDPrimaryUsagePageKey)),
        u = property(dev, CFSTR(kIOHIDPrimaryUsageKey));
    int mg = (p == 0xff00 && u == 11);
    if (!mg && !(p == 12 && u == 1))
        return;
    IOReturn rc = IOHIDDeviceOpen(dev, kIOHIDOptionsTypeNone);
    fprintf(stderr, "A1513 %s open=%08x\n", mg ? "control" : "buttons", rc);
    if (rc)
        return;
    if (mg) {
        control = dev;
    } else {
        buttons = dev;
        IOHIDDeviceRegisterInputReportCallback(dev, input, sizeof input, report, NULL);
        IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    }
}
static void detach(void *ctx, IOReturn result, void *sender, IOHIDDeviceRef dev) {
    if (dev == buttons) {
        buttons = NULL;
        held = 0;
        set_mic(0);
    }
    if (dev == control) {
        control = NULL;
        streaming = 0;
        held = 0;
    }
}
void watch(void) {
    int v = 76, p = 0x266;
    CFNumberRef vendor = CFNumberCreate(NULL, kCFNumberIntType, &v),
                product = CFNumberCreate(NULL, kCFNumberIntType, &p);
    const void *keys[] = {CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey)};
    const void *vals[] = {vendor, product};
    CFDictionaryRef match = CFDictionaryCreate(NULL, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks,
                                               &kCFTypeDictionaryValueCallBacks);
    manager = IOHIDManagerCreate(NULL, 0);
    IOHIDManagerSetDeviceMatching(manager, match);
    IOHIDManagerRegisterDeviceMatchingCallback(manager, attach, NULL);
    IOHIDManagerRegisterDeviceRemovalCallback(manager, detach, NULL);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    CFRelease(match);
    CFRelease(vendor);
    CFRelease(product);
}
void released(void) {
    held = 0;
    set_mic(0);
}
static void *decoder;
static SpeexBits bits;
static PaStream *output;

static int paReady;
int init_codec(void) {
    if (decoder)
        speex_decoder_destroy(decoder);
    else
        speex_bits_init(&bits);
    decoder = speex_decoder_init(&speex_wb_mode);
    int n = 0;
    if (decoder)
        speex_decoder_ctl(decoder, SPEEX_GET_FRAME_SIZE, &n);
    return n;
}
int decode(char *data, int n, short *pcm) {
    if (!decoder || n != 70)
        return -1;
    speex_bits_read_from(&bits, data, n);
    return speex_decode_int(decoder, &bits, pcm);
}
int open_output(void) {
    PaError e = Pa_Initialize();
    if (e)
        return e;
    paReady = 1;
    for (int i = 0; i < Pa_GetDeviceCount(); i++) {
        const PaDeviceInfo *dev = Pa_GetDeviceInfo(i);
        if (!dev || strcmp(dev->name, "BlackHole 2ch") || dev->maxOutputChannels != 2)
            continue;

        PaStreamParameters dst = {i, 2, paInt16, 0.06, NULL};
        e = Pa_OpenStream(&output, NULL, &dst, 48000, 0, paNoFlag, NULL, NULL);
        if (e)
            return e;
        return Pa_StartStream(output);
    }
    return paInvalidDevice;
}
int play_pcm(const short *pcm) {
    static int prev;
    short stereo[1920];
    if (!output)
        return -1;
    for (int i = 0; i < 320; i++) {
        for (int j = 1; j <= 3; j++) {
            int k = i * 6 + (j - 1) * 2;
            stereo[k] = stereo[k + 1] = prev + (pcm[i] - prev) * j / 3;
        }
        prev = pcm[i];
    }
    PaError e = Pa_WriteStream(output, stereo, 960);
    return e == paOutputUnderflowed ? 0 : e;
}
void close_output(void) {
    if (output) {
        Pa_StopStream(output);
        Pa_CloseStream(output);
        output = NULL;
    }
    if (paReady) {
        Pa_Terminate();
        paReady = 0;
    }
}
void finish(void) {
    set_mic(0);
    if (manager) {
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        if (buttons)
            IOHIDDeviceClose(buttons, 0);
        if (control)
            IOHIDDeviceClose(control, 0);
        CFRelease(manager);
    }
    close_output();
    if (decoder) {
        speex_decoder_destroy(decoder);
        speex_bits_destroy(&bits);
    }
}
