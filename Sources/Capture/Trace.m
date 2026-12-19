// Only listen to one code-pinned local client. No paths or commands from it.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/poll.h>
#include <util.h>
#include <spawn.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <ctype.h>
#include <time.h>

#define BASE "/Library/PrivilegedHelperTools/local.a1513.dictation"
#define RUNDIR "/var/run/local.a1513.dictation"
#define SOCK RUNDIR "/mic"
#define PL BASE "/PacketLogger.app/Contents/Resources/packetlogger"
#define BACKUP BASE "/restore.plist"
#define BT_DOMAIN @"/Library/Preferences/com.apple.MobileBluetooth.debug"
static volatile sig_atomic_t closing;
static void stop(int s) { closing = 1; }
static double now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9; }

static NSData *command(NSString *exe, NSArray *args) {
    NSTask *p = [NSTask new];
    p.executableURL = [NSURL fileURLWithPath:exe];
    p.arguments = args;
    NSPipe *pipe = [NSPipe pipe];
    p.standardOutput = pipe;
    p.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![p launchAndReturnError:nil])
        return nil;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [p waitUntilExit];
    return p.terminationStatus == 0 ? data : nil;
}
static NSData *defaults(NSArray *args) { return command(@"/usr/bin/defaults", args); }
static NSDictionary *prefs(void) {
    NSData *d = defaults(@[ @"export", BT_DOMAIN, @"-" ]);
    if (!d)
        return [[NSFileManager defaultManager]
                   fileExistsAtPath:[BT_DOMAIN stringByAppendingString:@".plist"]]
                   ? nil
                   : @{};
    id value = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL];
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}
static BOOL reload(void) { return command(@"/usr/bin/killall", @[ @"-30", @"bluetoothd" ]) != nil; }
static BOOL restore(void) {
    if (access(BACKUP, F_OK))
        return errno == ENOENT;
    NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:@BACKUP], *cur = prefs();
    if (!saved || !cur)
        return NO;
    if (cur[@"HCITraces"] && !defaults(@[ @"delete", BT_DOMAIN, @"HCITraces" ]))
        return NO;
    if (saved[@"HCITraces"] && !defaults(@[ @"import", BT_DOMAIN, @BACKUP ]))
        return NO;
    if (!reload())
        return NO;
    cur = prefs();
    if (!cur || ![(cur[@"HCITraces"] ?: NSNull.null) isEqual:(saved[@"HCITraces"] ?: NSNull.null)])
        return NO;
    return unlink(BACKUP) == 0;
}
static BOOL enable(void) {
    if (!restore() || !access("/private/tmp/a1513-trace-running", F_OK))
        return NO;
    NSDictionary *d = prefs();
    if (!d)
        return NO;
    id old = d[@"HCITraces"];
    if (old && ![old isKindOfClass:NSDictionary.class])
        return NO;
    NSDictionary *snapshot = old ? @{@"HCITraces" : old} : @{};
    if (![snapshot writeToFile:@BACKUP atomically:YES])
        return NO;
    if (!defaults(@[
            @"write", BT_DOMAIN,        @"HCITraces", @"-dict-add", @"StackDebugEnabled", @"-bool",
            @"true",  @"HCILiveTraces", @"-bool",     @"true",      @"HCIFileTraces",     @"-bool",
            @"false", @"RawAudioTrace", @"-bool",     @"true",      @"HIDTrace",          @"-bool",
            @"true",  @"HCISkipAuth",   @"-bool",     @"true"
        ]))
        return NO;
    return reload();
}
static BOOL clientOK(int fd, uid_t uid, NSString *hash) {
    uid_t peer;
    gid_t gid;
    pid_t pid = 0;
    socklen_t len = sizeof(pid);
    struct stat st;
    if (getpeereid(fd, &peer, &gid) || peer != uid || stat("/dev/console", &st) || st.st_uid != uid ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) || pid <= 0)
        return NO;
    SecCodeRef code = NULL;
    SecRequirementRef req = NULL;
    NSString *rule =
        [NSString stringWithFormat:@"identifier \"local.a1513.dictation\" and cdhash H\"%@\"", hash];
    BOOL ok = SecRequirementCreateWithString((__bridge CFStringRef)rule, 0, &req) == 0 &&
              SecCodeCopyGuestWithAttributes(
                  NULL,
                  (__bridge CFDictionaryRef)
                      @{(__bridge NSString *)kSecGuestAttributePid : @(pid)},
                  0, &code) == 0 &&
              SecCodeCheckValidity(code, 0, req) == 0;
    if (req)
        CFRelease(req);
    if (code)
        CFRelease(code);
    return ok;
}
static int le(const unsigned char *p) { return p[0] + 256 * p[1]; }
typedef struct {
    unsigned char data[89];
    int n;
} Part;
typedef struct {
    int link;
    Part partial;
    double last;
    int sent;
} Stream;
static int digit(unsigned char c) {
    if (c >= '0' && c <= '9')
        return c - '0';
    c = tolower(c);
    return c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}
// Each result is 82 bytes. The status records begin with zero, audio with 0x10.
static int line(Stream *s, const char *str, unsigned char *out) {
    const char *p = strstr(str, " RECV ");
    BOOL rx = p != NULL;
    if (!p)
        p = strstr(str, " SEND ");
    if (!p)
        return 0;
    p += 6;
    unsigned char raw[93];
    int n = 0;
    while (*p) {
        if (isspace((unsigned char)*p)) {
            p++;
            continue;
        }
        int a = digit(p[0]), b = digit(p[1]);
        if (a < 0 || b < 0 || n == sizeof raw)
            return 0;
        raw[n++] = a * 16 + b;
        p += 2;
    }
    if (n < 5)
        return 0;
    int h = le(raw) & 4095, flag = (raw[1] >> 4) & 3, declared = le(raw + 2);
    // PacketLogger can coalesce an entire L2CAP SDU but keep the first ACL
    // fragment's declared length. Accept only an exact L2CAP length match.
    if (n != declared + 4 && (flag == 1 || n < 8 || n < declared + 4 || n != le(raw + 4) + 8))
        return 0;
    if (!rx) {
        if (n == 13 && flag != 1 && le(raw + 4) == 5 && le(raw + 6) == 4 &&
            (raw[8] == 0x12 || raw[8] == 0x52) && le(raw + 9) == 0x1d && raw[11] == 0x98 &&
            raw[12] == 1) {
            s->link = h;
            s->partial.n = 0;
            s->last = now();
            s->sent++;
        }
        return 0;
    }
    if (h != s->link || now() - s->last > 3)
        return 0;
    Part *q = &s->partial;
    if (flag != 1)
        q->n = 0;
    else if (!q->n)
        return 0;
    if (q->n + n - 4 > 89) {
        q->n = 0;
        return 0;
    }
    memcpy(q->data + q->n, raw + 4, n - 4);
    q->n += n - 4;
    unsigned char *d = q->data;
    if (q->n < 4 || le(d) != 85 || le(d + 2) != 4) {
        q->n = 0;
        return 0;
    }
    if (q->n < 89)
        return 0;
    q->n = 0;
    if (d[4] != 0x1b || le(d + 5) != 0x23 || d[7] != 16 || le(d + 79) != 70 || (d[9] & 248) != 48)
        return 0;
    memcpy(out, d + 7, 82);
    s->last = now();
    return 1;
}
static int transmit(int fd, const unsigned char *msg) { return send(fd, msg, 82, MSG_DONTWAIT) == 82; }
static void capture(int fd, uid_t uid) {
    unsigned char status[82] = {0};
    if (!enable()) {
        status[1] = 2;
        transmit(fd, status);
        return;
    }
    struct pollfd check = {fd, POLLIN, 0};
    if (poll(&check, 1, 500) != 0 || closing)
        return;
    int master = -1, slave = -1;
    if (openpty(&master, &slave, NULL, NULL, NULL))
        return;
    posix_spawn_file_actions_t acts;
    posix_spawn_file_actions_init(&acts);
    for (int i = 0; i < 3; i++)
        posix_spawn_file_actions_adddup2(&acts, slave, i);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
    char *argv[] = {PL, "convert", "-s", "-f", "nhdr", NULL};
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/root", "LC_ALL=C", NULL};
    pid_t child = 0;
    int result = posix_spawn(&child, PL, &acts, &attr, argv, env);
    posix_spawn_file_actions_destroy(&acts);
    posix_spawnattr_destroy(&attr);
    close(slave);
    if (result) {
        close(master);
        return;
    }
    Stream s = {.link = -1};
    char chunk[8192], buf[4096];
    int used = 0;
    unsigned char frame[82];
    BOOL valid = YES;
    struct pollfd pf[2] = {{fd, POLLIN, 0}, {master, POLLIN, 0}};
    double next = now() + 0.45, guard = now();
    while (!closing) {
        int r = poll(pf, 2, 150);
        if (r < 0 || pf[0].revents || (pf[1].revents & (POLLHUP | POLLERR | POLLNVAL)))
            break;
        if (now() >= guard) {
            struct stat st;
            if (stat("/dev/console", &st) || st.st_uid != uid)
                break;
            guard = now() + 1;
        }
        if (now() >= next) {
            status[1] = 1;
            if (!transmit(fd, status))
                break;
            next = now() + 5;
        }
        if (!(pf[1].revents & POLLIN))
            continue;
        ssize_t n = read(master, chunk, sizeof chunk);
        if (n <= 0)
            break;
        for (ssize_t i = 0; i < n; i++) {
            if (chunk[i] == '\n') {
                buf[used] = 0;
                if (strstr(buf, "Disconnected from OS X Device") ||
                    strstr(buf, "Bluetooth Profile Required"))
                    goto done;
                if (valid && line(&s, buf, frame) && !transmit(fd, frame))
                    goto done;
                used = 0;
                valid = YES;
            } else if (used < sizeof(buf) - 1)
                buf[used++] = chunk[i];
            else
                valid = NO;
        }
    }
done:
    kill(child, SIGINT);
    for (int i = 0; i < 30; i++) {
        if (waitpid(child, NULL, WNOHANG) == child) {
            child = 0;
            break;
        }
        usleep(50000);
    }
    if (child) {
        kill(child, SIGKILL);
        while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {
        }
    }
    close(master);
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "--check-parser") && getuid() != 0) {
            Stream s = {.link = -1};
            char b[4096];
            unsigned char frame[82];
            int n = 0;
            while (fgets(b, sizeof b, stdin))
                if (line(&s, b, frame)) {
                    n++;
                    fwrite(frame, 1, 82, stdout);
                }
            return n == 1 && s.sent == 1 ? 0 : 1;
        }
        if (geteuid() != 0 || argc != 3)
            return 2;
        uid_t uid = (uid_t)atoi(argv[1]);
        NSString *hash = @(argv[2]);
        if (uid < 501 || hash.length != 40)
            return 3;
        umask(077);
        signal(SIGPIPE, SIG_IGN);
        signal(SIGTERM, stop);
        signal(SIGINT, stop);
        signal(SIGHUP, stop);
        if (!restore())
            return 4;
        if (mkdir(RUNDIR, 0711) && errno != EEXIST)
            return 5;
        struct stat dir;
        if (lstat(RUNDIR, &dir) || !S_ISDIR(dir.st_mode) || dir.st_uid != 0 || (dir.st_mode & 022))
            return 6;
        chmod(RUNDIR, 0711);
        int srv = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un path = {.sun_family = AF_UNIX};
        strlcpy(path.sun_path, SOCK, sizeof path.sun_path);
        unlink(SOCK);
        if (srv < 0 || bind(srv, (struct sockaddr *)&path, sizeof path) || chmod(SOCK, 0600) ||
            chown(SOCK, uid, 0) || listen(srv, 3))
            return 7;
        struct pollfd idle = {srv, POLLIN, 0};
        while (!closing) {
            @autoreleasepool {
                if (poll(&idle, 1, 600) <= 0)
                    continue;
                int fd = accept(srv, NULL, NULL);
                if (fd < 0)
                    continue;
                if (clientOK(fd, uid, hash))
                    capture(fd, uid);
                close(fd);
                if (!restore())
                    return 8;
            }
        }
        close(srv);
        unlink(SOCK);
        rmdir(RUNDIR);
        return 0;
    }
}
