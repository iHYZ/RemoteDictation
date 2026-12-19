#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import "Remote.h"
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>
#include <time.h>
#define SERVICE "/Library/PrivilegedHelperTools/local.a1513.dictation"
#define SOCKET_PATH "/var/run/local.a1513.dictation/mic"
// launchd does not inherit the user's interactive shell PATH.
static NSString *whisperCLI(void) {
    NSString *embedded = [NSBundle.mainBundle pathForAuxiliaryExecutable:@"whisper-cli"];
    if (embedded)
        return embedded;
    if ([NSBundle.mainBundle objectForInfoDictionaryKey:@"BundledWhisper"])
        return nil;
    NSString *prefix =
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"HomebrewPrefix"] ?: @"/opt/homebrew";
    for (NSString *suffix in @[ @"bin/whisper-cli", @"opt/whisper.cpp/bin/whisper-cli" ]) {
        NSString *path = [prefix stringByAppendingPathComponent:suffix];
        if ([NSFileManager.defaultManager isExecutableFileAtPath:path])
            return path;
    }
    return nil;
}
static NSString *whisperModel(void) {
    if ([NSBundle.mainBundle objectForInfoDictionaryKey:@"BundledWhisper"])
        return [NSBundle.mainBundle pathForResource:@"ggml-small" ofType:@"bin"];
    return [NSHomeDirectory() stringByAppendingPathComponent:@".cache/whisper/ggml-small.bin"];
}
static double stamp(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9; }
static NSUserDefaults *prefs;
static void logEvent(NSString *event) {
    NSString *path =
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/RemoteDictation.log"];
    FILE *f = fopen(path.fileSystemRepresentation, "a");
    if (!f)
        return;
    if (ftell(f) > 256000) {
        fclose(f);
        f = fopen(path.fileSystemRepresentation, "w");
        if (!f)
            return;
    }
    fprintf(f, "%s %s\n", [NSDate.date.description UTF8String], event.UTF8String);
    fclose(f);
}
static NSData *wav(NSData *raw) {
    uint8_t h[44] = {'R', 'I', 'F', 'F', 0, 0, 0,  0, 'W', 'A', 'V', 'E', 'f', 'm',
                     't', ' ', 16,  0,   0, 0, 1,  0, 1,   0,   128, 62,  0,   0,
                     0,   125, 0,   0,   2, 0, 16, 0, 'd', 'a', 't', 'a'};
    uint32_t n = (uint32_t)raw.length, m = n + 36;
    memcpy(h + 4, &m, 4);
    memcpy(h + 40, &n, 4);
    NSMutableData *d = [NSMutableData dataWithBytes:h length:44];
    [d appendData:raw];
    return d;
}
static NSString *transcribe(NSData *data, NSString *lang) {
    NSTask *task = [NSTask new];
    NSString *cli = whisperCLI();
    NSString *model = whisperModel();
    if (!cli || !model || !data.length)
        return nil;
    task.executableURL = [NSURL fileURLWithPath:cli];
    task.arguments = @[
        @"-m", model, @"-l", lang, @"-nt", @"-np", @"-bs", @"1", @"-bo", @"1", @"-otxt", @"-of", @"-",
        @"-f", @"-"
    ];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    task.standardInput = input;
    task.standardOutput = output;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil])
        return nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0),
                   ^{
                       if (task.running)
                           [task terminate];
                   });
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [input.fileHandleForWriting writeData:data error:nil];
        [input.fileHandleForWriting closeAndReturnError:nil];
    });
    NSData *result = [output.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus)
        return nil;
    NSString *text = [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    text = [text stringByReplacingOccurrencesOfString:@"[\\r\\n]+"
                                           withString:@" "
                                              options:NSRegularExpressionSearch
                                                range:NSMakeRange(0, text.length)];
    if ([lang isEqual:@"zh"])
        text = [text stringByApplyingTransform:@"Traditional-Simplified" reverse:NO] ?: text;
    return text;
}

static id attr(AXUIElementRef obj, CFStringRef key) {
    CFTypeRef v = NULL;
    if (!obj || AXUIElementCopyAttributeValue(obj, key, &v) != kAXErrorSuccess)
        return nil;
    return CFBridgingRelease(v);
}
static id focus(pid_t pid) {
    if (!pid || !AXIsProcessTrusted())
        return nil;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, 0.25);
    id item = attr(app, kAXFocusedUIElementAttribute);
    CFRelease(app);
    return item;
}
static BOOL secure(id item) {
    if (!item)
        return NO;
    AXUIElementRef e = (__bridge AXUIElementRef)item;
    return [attr(e, kAXSubroleAttribute) isEqual:@"AXSecureTextField"] ||
           [attr(e, CFSTR("AXProtectedContent")) boolValue];
}
static void clipboard(NSString *text) {
    NSPasteboard *p = NSPasteboard.generalPasteboard;
    [p clearContents];
    [p setString:text forType:NSPasteboardTypeString];
}
static BOOL paste(NSString *text, pid_t pid, id initial) {
    if (!AXIsProcessTrusted() || pid < 1 ||
        NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid)
        return NO;
    id item = focus(pid);
    if (secure(item) ||
        (initial && (!item || !CFEqual((__bridge CFTypeRef)initial, (__bridge CFTypeRef)item))))
        return NO;
    if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid)
        return NO;
    if (item) {
        Boolean canSet = false;
        AXUIElementRef obj = (__bridge AXUIElementRef)item;
        if (AXUIElementIsAttributeSettable(obj, kAXSelectedTextAttribute, &canSet) == 0 && canSet &&
            AXUIElementSetAttributeValue(obj, kAXSelectedTextAttribute, (__bridge CFStringRef)text) == 0)
            return YES;
    }
    // Electron and browsers often expose no writable selected-text value.
    // Only paste, never send Return. Restore the previous clipboard unless changed.
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    NSMutableArray *saved = [NSMutableArray array];
    NSUInteger size = 0;
    for (NSPasteboardItem *old in pb.pasteboardItems) {
        NSPasteboardItem *copy = [NSPasteboardItem new];
        for (NSString *type in old.types) {
            NSData *d = [old dataForType:type];
            size += d.length;
            if (!d || size > 16 * 1024 * 1024)
                return NO;
            [copy setData:d forType:type];
        }
        if (copy.types.count)
            [saved addObject:copy];
    }
    if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid)
        return NO;
    clipboard(text);
    NSInteger token = pb.changeCount;
    for (int i = 0; i < 2; i++) {
        CGEventRef ev = CGEventCreateKeyboardEvent(NULL, 9, i == 0);
        CGEventSetFlags(ev, kCGEventFlagMaskCommand);
        CGEventPostToPid(pid, ev);
        CFRelease(ev);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 650 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (pb.changeCount == token) {
            [pb clearContents];
            if (saved.count)
                [pb writeObjects:saved];
        }
    });
    return YES;
}

@interface Dictation : NSObject <NSApplicationDelegate, NSMenuDelegate> {
    NSStatusItem *bar;
    NSMenu *menu;
    NSMenuItem *heading, *sub, *pauseItem, *copyItem, *accessItem, *loginItem, *repairItem;
    NSPanel *panel;
    NSTextField *caption;
    NSImageView *symbol;
    NSString *lastText, *previousState;
    NSMutableData *recording;
    NSInteger hudID, generation, inFlight, mode, jobEpoch;
    BOOL paused, suspended, online, starting, blackhole, triedRetry;
    int sock, peak;
    pid_t target;
    id originalFocus;
    double _refreshTime, started, lastAudio, endAt, retryAt, levelSum;
    NSInteger lastCount;
    dispatch_queue_t worker;
}
- (void)key:(BOOL)down;
@end
static Dictation *shared;
void edge(int down) { [shared key:down]; }
@implementation Dictation
- (NSMenuItem *)item:(NSString *)title action:(SEL)sel icon:(NSString *)icon {
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:title action:sel keyEquivalent:@""];
    it.target = self;
    if (icon)
        it.image = [NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil];
    it.enabled = (sel != NULL);
    [menu addItem:it];
    return it;
}
- (void)buildUI {
    bar = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    menu = [NSMenu new];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    heading = [self item:@"遥控听写" action:NULL icon:@"appletvremote.gen1"];
    sub = [self item:@"等待遥控器" action:NULL icon:nil];
    [menu addItem:NSMenuItem.separatorItem];
    pauseItem = [self item:@"暂停听写" action:@selector(toggle:) icon:@"pause.circle"];
    copyItem = [self item:@"复制上次听写" action:@selector(copyLast:) icon:@"doc.on.doc"];
    [menu addItem:NSMenuItem.separatorItem];
    NSInteger modeIndex = 100;
    for (NSString *title in
         @[ @"听写并输入文字", @"仅用作 BlackHole 麦克风", @"同时听写和输出麦克风" ]) {
        NSMenuItem *it = [self item:title action:@selector(changeMode:) icon:nil];
        it.tag = modeIndex++;
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSInteger i = 0;
    for (NSString *title in @[ @"简体中文", @"英语", @"自动识别语言" ]) {
        NSMenuItem *it = [self item:title action:@selector(changeLanguage:) icon:nil];
        it.tag = 200 + i++;
    }
    [menu addItem:NSMenuItem.separatorItem];
    loginItem = [self item:@"登录时启动" action:@selector(login:) icon:nil];
    accessItem = [self item:@"允许自动输入文字…" action:@selector(access:) icon:@"hand.raised"];
    repairItem = [self item:@"重新连接" action:@selector(reconnect:) icon:@"arrow.clockwise"];
    [self item:@"打开使用说明" action:@selector(help:) icon:@"questionmark.circle"];
    [menu addItem:NSMenuItem.separatorItem];
    [self item:@"退出遥控听写" action:@selector(quit:) icon:@"power"];
    bar.menu = menu;
    panel = [[NSPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 264, 50)
                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                    backing:NSBackingStoreBuffered
                      defer:NO];
    panel.level = NSStatusWindowLevel;
    panel.backgroundColor = NSColor.clearColor;
    panel.opaque = NO;
    panel.hasShadow = YES;
    panel.ignoresMouseEvents = YES;
    panel.hidesOnDeactivate = NO;
    panel.collectionBehavior =
        NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    NSVisualEffectView *v = [[NSVisualEffectView alloc] initWithFrame:panel.contentView.bounds];
    v.state = NSVisualEffectStateActive;
    v.material = NSVisualEffectMaterialHUDWindow;
    v.wantsLayer = YES;
    v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameVibrantDark];
    v.layer.cornerRadius = 22;
    v.layer.masksToBounds = YES;
    panel.contentView = v;
    symbol = [[NSImageView alloc] initWithFrame:NSMakeRect(15, 12, 26, 26)];
    symbol.imageScaling = NSImageScaleProportionallyUpOrDown;
    symbol.contentTintColor = NSColor.systemMintColor;
    [v addSubview:symbol];
    caption = [NSTextField labelWithString:@""];
    caption.frame = NSMakeRect(51, 14, 203, 21);
    caption.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    caption.textColor = NSColor.whiteColor;
    caption.lineBreakMode = NSLineBreakByTruncatingTail;
    [v addSubview:caption];
}
- (void)hud:(NSString *)message icon:(NSString *)icon seconds:(double)seconds {
    NSInteger token = ++hudID;
    if (!message) {
        [panel orderOut:nil];
        return;
    }
    symbol.image = [NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil];
    caption.stringValue = message;
    NSRect area = NSScreen.mainScreen.visibleFrame;
    [panel setFrameOrigin:NSMakePoint(round(NSMidX(area) - 132), NSMinY(area) + 56)];
    [panel orderFrontRegardless];
    if (seconds > 0)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
                           if (self->hudID == token)
                               [self->panel orderOut:nil];
                       });
}
- (NSString *)loginPath {
    return [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/LaunchAgents/local.a1513.dictation.login.plist"];
}
- (void)login:(id)sender {
    NSString *path = self.loginPath;
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    } else {
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:nil];
        [@{
            @"Label" : @"local.a1513.dictation.login",
            @"ProgramArguments" : @[ @"/usr/bin/open", @"-g", NSBundle.mainBundle.bundlePath ],
            @"RunAtLoad" : @YES,
            @"LimitLoadToSessionType" : @"Aqua"
        } writeToFile:path
            atomically:YES];
    }
}
- (void)menuWillOpen:(NSMenu *)unused {
    for (NSMenuItem *it in menu.itemArray) {
        if (it.tag >= 100 && it.tag < 103)
            it.state = mode == it.tag - 100;
        if (it.tag >= 200 && it.tag < 203)
            it.state = [prefs integerForKey:@"language"] == it.tag - 200;
    }
    loginItem.state = [NSFileManager.defaultManager fileExistsAtPath:self.loginPath];
    copyItem.enabled = lastText.length > 0;
    accessItem.hidden = AXIsProcessTrusted();
    pauseItem.title = paused ? @"恢复使用" : @"暂停使用";
    pauseItem.image = [NSImage imageWithSystemSymbolName:paused ? @"play.circle" : @"pause.circle"
                                accessibilityDescription:nil];
    [self refresh];
}
- (void)help:(id)s {
    [NSWorkspace.sharedWorkspace openURL:[NSBundle.mainBundle URLForResource:@"使用说明"
                                                               withExtension:@"txt"]];
}
- (void)copyLast:(id)s {
    if (lastText)
        clipboard(lastText);
}
- (void)access:(id)s {
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)
                                      @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES});
    [NSWorkspace.sharedWorkspace
        openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_"
                                     @"Accessibility"]];
}
- (void)toggle:(id)s {
    paused = !paused;
    [prefs setBool:paused forKey:@"paused"];
    [self reset];
}
- (void)changeLanguage:(NSMenuItem *)s {
    [prefs setInteger:s.tag - 200 forKey:@"language"];
}
- (void)changeMode:(NSMenuItem *)s {
    mode = s.tag - 100;
    [prefs setInteger:mode forKey:@"mode"];
    [self reset];
}
- (void)reconnect:(id)s {
    [self reset];
    retryAt = stamp() + 1;
}
- (void)quit:(id)s {
    [NSApp terminate:nil];
}
- (void)refresh {
    BOOL perm = AXIsProcessTrusted(), installed = !access(SERVICE "/Trace", F_OK);
    NSString *state = paused               ? @"已暂停"
                      : suspended          ? @"已休眠"
                      : !installed         ? @"等待安装采集服务"
                      : !has_remote()      ? @"按音量键唤醒遥控器"
                      : !connected()       ? @"等待按键接口"
                      : !online            ? @"正在连接采集服务…"
                      : recording          ? @"正在聆听"
                      : inFlight           ? @"正在转写…"
                      : mode != 1 && !perm ? @"需要辅助功能权限"
                                           : @"按住 Siri 开始说话";
    if (![state isEqual:previousState]) {
        logEvent([@"状态 " stringByAppendingString:state]);
        previousState = state;
        bar.button.image = [NSImage imageWithSystemSymbolName:paused      ? @"pause.circle"
                                                              : recording ? @"waveform.circle.fill"
                                                              : inFlight  ? @"ellipsis.circle"
                                                              : online    ? @"mic.fill"
                                                                          : @"mic.slash"
                                     accessibilityDescription:@"遥控听写"];
        bar.button.contentTintColor = recording ? NSColor.systemGreenColor : nil;
        bar.button.toolTip = [@"遥控听写 · " stringByAppendingString:state];
        heading.title = [@"遥控听写   ·   " stringByAppendingString:state];
    }
    sub.title = [NSString
        stringWithFormat:@"A1513 %@  ·  %@", has_remote() ? @"已连接" : @"未连接",
                         lastCount ? [NSString stringWithFormat:@"上次 %.1f 秒", lastCount * 0.02]
                                   : @"本机处理"];
}
- (void)reset {
    generation++;
    jobEpoch++;
    listen_keys(0);
    released();
    recording = nil;
    originalFocus = nil;
    if (sock >= 0)
        shutdown(sock, SHUT_RDWR);
    sock = -1;
    online = starting = NO;
    if (blackhole) {
        close_output();
        blackhole = NO;
    }
    [self hud:nil icon:nil seconds:0];
    [self refresh];
}
- (void)connect {
    starting = YES;
    NSInteger token = ++generation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un addr = {.sun_family = AF_UNIX};
        strlcpy(addr.sun_path, SOCKET_PATH, sizeof addr.sun_path);
        struct timeval tv = {10, 0};
        uid_t owner = 1;
        gid_t group = 1;
        if (fd >= 0 && connect(fd, (struct sockaddr *)&addr, sizeof addr) == 0 &&
            !getpeereid(fd, &owner, &group) && !owner) {
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
            dispatch_sync(dispatch_get_main_queue(), ^{
                if (token != self->generation)
                    shutdown(fd, SHUT_RDWR);
                else
                    self->sock = fd;
            });
            unsigned char data[82];
            ssize_t len;
            while ((len = recv(fd, data, 82, MSG_WAITALL)) == 82) {
                NSData *packet = [NSData dataWithBytes:data length:82];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->generation == token)
                        [self packet:packet];
                });
            }
        }
        dispatch_sync(dispatch_get_main_queue(), ^{
            if (token == self->generation) {
                self->sock = -1;
                self->online = self->starting = NO;
                self->retryAt = stamp() + 2;
                if (self->blackhole) {
                    close_output();
                    self->blackhole = NO;
                }
                listen_keys(0);
                released();
                if (self->recording)
                    [self end];
                [self refresh];
            }
        });
        if (fd >= 0)
            close(fd);
    });
}
- (void)packet:(NSData *)p {
    const unsigned char *b = p.bytes;
    if (!b[0]) {
        if (b[1] == 1 && !online) {
            online = YES;
            listen_keys(1);
            if (mode != 0 && !blackhole) {
                blackhole = open_output() == 0;
                if (!blackhole) {
                    close_output();
                    [self hud:@"BlackHole 无法打开" icon:@"exclamationmark.triangle" seconds:3];
                }
            }
            [self refresh];
        }
        if (b[1] == 2)
            logEvent(@"调试配置冲突或加载失败");
        return;
    }
    if (!recording || b[0] != 16 || b[72] != 70 || b[73])
        return;
    short values[320];
    if (decode((char *)b + 2, 70, values))
        return;
    lastAudio = stamp();
    if (!(b[1] & 16) && !endAt)
        endAt = lastAudio + 0.24;
    if (blackhole && play_pcm(values) != 0) {
        logEvent(@"BlackHole 写入失败");
        close_output();
        blackhole = NO;
    }
    for (int i = 0; i < 320; i++) {
        peak = MAX(peak, abs(values[i]));
        levelSum += (double)values[i] * values[i];
    }
    [recording appendBytes:values length:sizeof values];
}
- (void)key:(BOOL)down {
    if (!online || paused || suspended)
        return;
    if (!down) {
        if (recording && !endAt)
            endAt = stamp() + 0.24;
        return;
    }
    if (recording) {
        [self end];
    }
    target = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    if (init_codec() != 320 || !set_mic(1)) {
        [self hud:@"启动麦克风失败" icon:@"exclamationmark.triangle" seconds:3];
        return;
    }
    recording = [NSMutableData data];
    peak = 0;
    levelSum = 0;
    triedRetry = NO;
    started = stamp();
    lastAudio = endAt = 0;
    originalFocus = mode == 1 ? nil : focus(target);
    if (secure(originalFocus)) {
        released();
        recording = nil;
        [self hud:@"密码框已停用听写" icon:@"lock" seconds:2];
        return;
    }
    [self hud:@"正在聆听" icon:@"waveform" seconds:0];
    [self refresh];
}
- (void)end {
    if (!recording)
        return;
    released();
    NSData *audio = recording;
    recording = nil;
    lastCount = audio.length / 640;
    double rms = sqrt(levelSum / MAX(1, audio.length / 2));
    logEvent(
        [NSString stringWithFormat:@"结束 %ld 帧，峰值 %d，均方根 %.1f", (long)lastCount, peak, rms]);
    [self refresh];
    if (!lastCount) {
        [self hud:@"没收到声音，请再按一次" icon:@"mic.slash" seconds:2];
        return;
    }
    if (mode == 1) {
        [self hud:nil icon:nil seconds:0];
        return;
    }
    if (lastCount < 12 || rms < 35 || peak < 200) {
        [self hud:@"没有听清" icon:@"mic.slash" seconds:1.5];
        return;
    }
    NSUInteger choice = [prefs integerForKey:@"language"];
    NSString *lang = @[ @"zh", @"en", @"auto" ][choice < 3 ? choice : 0];
    pid_t dest = target;
    id field = originalFocus;
    originalFocus = nil;
    NSInteger epoch = jobEpoch;
    inFlight++;
    [self hud:@"正在转写…" icon:@"ellipsis" seconds:0];
    [self refresh];
    dispatch_async(self->worker, ^{
        NSString *text = transcribe(wav(audio), lang);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->inFlight--;
            if (epoch != self->jobEpoch)
                return;
            if (text.length)
                self->lastText = text;
            BOOL ok = text.length && paste(text, dest, field);
            logEvent([NSString stringWithFormat:@"转写 %lu 字，输入请求 %@", (unsigned long)text.length,
                                                ok ? @"已送出" : @"未送出"]);
            if (!self->recording && !self->inFlight) {
                NSString *note = ok             ? @"已发送到输入框"
                                 : !text        ? @"转写失败，请检查模型"
                                 : !text.length ? @"没有听清"
                                                : @"请从菜单复制上次听写";
                [self hud:note icon:ok ? @"checkmark" : @"doc.on.doc" seconds:ok ? 0.9 : 3.2];
            }
            [self refresh];
        });
    });
}
- (void)tick {
    double t = stamp();
    if (paused || suspended)
        return;
    if (!connected()) {
        if (online || starting)
            [self reset];
    } else if (!starting && !online && t >= retryAt && !access(SERVICE "/Trace", F_OK)) {
        [self connect];
    }
    if (recording) {
        if (!lastAudio && !triedRetry && t - started > 0.6 && !endAt) {
            triedRetry = YES;
            retry_f0();
        }
        if ((endAt && t >= endAt) || t - (lastAudio ?: started) > 1.6 || t - started > 120) {
            [self end];
        } else
            caption.stringValue =
                [NSString stringWithFormat:@"正在聆听    %02d:%02d", (int)(t - started) / 60,
                                           (int)(t - started) % 60];
    }
    if (!previousState || t >= _refreshTime) {
        [self refresh];
        _refreshTime = t + 1;
    }
}
- (void)sleep:(id)sender {
    suspended = YES;
    [self reset];
}
- (void)wake:(id)sender {
    suspended = NO;
    retryAt = stamp() + 1;
    [self refresh];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    umask(077);
    signal(SIGPIPE, SIG_IGN);
    sock = -1;
    prefs = NSUserDefaults.standardUserDefaults;
    worker = dispatch_queue_create("local.a1513.whisper", DISPATCH_QUEUE_SERIAL);
    paused = [prefs boolForKey:@"paused"];
    mode = [prefs integerForKey:@"mode"];
    [self buildUI];
    watch();
    [self refresh];
    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSString *event in @[
             NSWorkspaceWillSleepNotification, NSWorkspaceScreensDidSleepNotification,
             NSWorkspaceSessionDidResignActiveNotification
         ])
        [nc addObserver:self selector:@selector(sleep:) name:event object:nil];
    for (NSString *event in @[
             NSWorkspaceDidWakeNotification, NSWorkspaceScreensDidWakeNotification,
             NSWorkspaceSessionDidBecomeActiveNotification
         ])
        [nc addObserver:self selector:@selector(wake:) name:event object:nil];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.10
                                            repeats:YES
                                              block:^(NSTimer *unused) {
                                                  [self tick];
                                              }];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    if (![prefs boolForKey:@"firstSetup"]) {
        [prefs setBool:YES forKey:@"firstSetup"];
        if (!AXIsProcessTrusted())
            [self access:nil];
    }
}
- (void)applicationWillTerminate:(NSNotification *)n {
    [self reset];
    finish();
    logEvent(@"已退出");
}
@end
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--quit-installed")) {
            NSString *installed =
                [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/遥控听写.app"];
            for (NSRunningApplication *running in [NSRunningApplication
                     runningApplicationsWithBundleIdentifier:@"local.a1513.dictation"]) {
                if ([running.bundleURL.path isEqualToString:installed] && ![running terminate])
                    return 1;
            }
            return 0;
        }
        if (argc == 3 && !strcmp(argv[1], "--transcribe")) {
            NSString *s = transcribe([NSData dataWithContentsOfFile:@(argv[2])], @"zh");
            if (s.length)
                puts(s.UTF8String);
            return s.length ? 0 : 1;
        }
        if (argc == 2 && !strcmp(argv[1], "--decode")) {
            unsigned char b[82];
            short pcm[320];
            if (fread(b, 1, 82, stdin) != 82 || init_codec() != 320 ||
                decode((char *)b + 2, 70, pcm) != 0)
                return 1;
            fwrite(pcm, 1, sizeof pcm, stdout);
            finish();
            return 0;
        }
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        shared = [Dictation new];
        app.delegate = shared;
        [app run];
        return 0;
    }
}
