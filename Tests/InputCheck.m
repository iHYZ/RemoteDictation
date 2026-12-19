#import <Cocoa/Cocoa.h>
@interface Check : NSObject <NSApplicationDelegate, NSTextViewDelegate> {
    NSWindow *window;
    NSTextField *hint;
}
@end
@implementation Check
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 470, 206)
                                         styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    window.releasedWhenClosed = NO;
    window.title = @"遥控听写  ·  输入测试";
    NSTextField *label = [NSTextField labelWithString:@"按住 Siri，说「语音输入测试成功」，然后松开。"];
    label.frame = NSMakeRect(22, 156, 430, 25);
    label.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    [window.contentView addSubview:label];
    NSScrollView *scroller = [[NSScrollView alloc] initWithFrame:NSMakeRect(22, 54, 426, 94)];
    scroller.borderType = NSBezelBorder;
    NSTextView *field = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 420, 90)];
    field.richText = NO;
    field.font = [NSFont systemFontOfSize:20];
    field.textContainerInset = NSMakeSize(10, 9);
    field.delegate = self;
    scroller.documentView = field;
    [window.contentView addSubview:scroller];
    hint = [NSTextField labelWithString:@"先按音量键唤醒，等菜单栏麦克风变成实心。"];
    hint.textColor = NSColor.secondaryLabelColor;
    hint.frame = NSMakeRect(22, 14, 430, 24);
    [window.contentView addSubview:hint];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:field];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)textDidChange:(NSNotification *)n {
    NSString *s = [n.object string];
    if (!s.length)
        return;
    BOOL match = [s containsString:@"语音输入"] || [s containsString:@"输入测试"];
    printf("inserted=%lu test_phrase=%d\n", (unsigned long)s.length, match);
    fflush(stdout);
    hint.stringValue = @"已收到文字。可以关闭此窗口，去其他应用里听写。";
    hint.textColor = NSColor.systemGreenColor;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return YES;
}
@end
int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        Check *obj = [Check new];
        app.delegate = obj;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
        return 0;
    }
}
