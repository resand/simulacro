// Simulacro's per-session log. Every run of the connected app has its own file on the
// Mac (~/Library/Application Support/Simulacro/Sessions), one JSON line per event:
// requests (Network.m, Web.m), web view console (Web.m) and whatever the app writes
// to stdout/stderr (here). It is saved even when Simulacro is not open.
//
// os_log/Logger do not go through stdout or stderr: SystemLog.m collects them.
// ponytail: a session stops logging when it reaches 100 MB.
#import "Flutter/Flutter.h"
#import <Foundation/Foundation.h>
#import <pthread.h>
#import <sys/stat.h>

static int gFile = -1;
extern BOOL gSMCSystemLogActive; // SystemLog.m

void SMCLogAppend(NSDictionary *entry) {
    if (gFile < 0 || ![NSJSONSerialization isValidJSONObject:entry]) return;
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:entry options:0 error:nil] mutableCopy];
    if (!line) return;
    [line appendBytes:"\n" length:1];
    struct stat info;
    if (fstat(gFile, &info) == 0 && info.st_size > 100 * 1024 * 1024) return;
    write(gFile, line.bytes, line.length); // a single write with O_APPEND: lines do not interleave
}

/// Copies what the app writes to `fd` into the log, without taking it away from whoever was already reading it (Xcode's console).
static void SMCDuplicate(int fd, NSString *level) {
    int original = dup(fd), ends[2];
    if (original < 0 || pipe(ends) != 0) return;
    dup2(ends[1], fd);
    close(ends[1]);
    int input = ends[0];
    NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"";
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    dispatch_async(dispatch_queue_create("simulacro.session-log", attributes), ^{
        NSMutableData *pending = [NSMutableData data];
        char buffer[8192];
        ssize_t count;
        while ((count = read(input, buffer, sizeof buffer)) > 0) @autoreleasepool { // this block never returns: nothing else would free each line
            write(original, buffer, count);
            [pending appendBytes:buffer length:count];
            // Logged in whole lines; whatever is left unfinished waits for the next read.
            const char *bytes = pending.bytes;
            NSUInteger end = pending.length;
            while (end > 0 && bytes[end - 1] != '\n') end--;
            if (end == 0 && pending.length < 65536) continue;
            if (end == 0) end = pending.length; // huge line with no newline: flush it now
            NSString *text = [[NSString alloc] initWithBytes:bytes length:end encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithBytes:bytes length:end encoding:NSISOLatin1StringEncoding];
            [pending replaceBytesInRange:NSMakeRange(0, end) withBytes:NULL length:0];
            text = [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
            if (text.length == 0) continue;
            // NSLog writes to stderr and also to the system log, which is already collected separately (SystemLog.m).
            if (gSMCSystemLogActive && [text rangeOfString:@"^\\d{4}-\\d\\d-\\d\\d \\d\\d:\\d\\d:\\d\\d\\.\\d+ \\S+\\[\\d+:\\d+\\] " options:NSRegularExpressionSearch].location == 0) continue;
            SMCLogAppend(@{@"app": app, @"time": @(NSDate.date.timeIntervalSince1970),
                         @"console": @{@"level": level, @"message": text, @"page": @""}});
        }
    });
}

void SMCSessionLogInstall(void) {
    // Simulator processes see the Mac's disk and know which is the user's home folder.
    NSString *home = @(getenv("SIMULATOR_HOST_HOME") ?: "/tmp");
    NSString *folder = [home stringByAppendingPathComponent:@"Library/Application Support/Simulacro/Sessions"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES
                                             attributes:@{NSFilePosixPermissions: @0700} error:nil];
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *app = bundle.bundleIdentifier ?: @"app";
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"%@-%@-%d.jsonl", [formatter stringFromDate:NSDate.date], app, getpid()];
    // 0600: the log carries headers with credentials.
    gFile = open([folder stringByAppendingPathComponent:name].fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT, 0600);
    SMCLogAppend(@{@"session": @{
        @"app": app, @"pid": @(getpid()), @"start": @(NSDate.date.timeIntervalSince1970),
        @"name": [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [bundle objectForInfoDictionaryKey:@"CFBundleName"] ?: app,
        @"kind": SMCIsFlutter() ? @"flutter" : @"native",
    }});
    if (gFile < 0) return;
    setvbuf(stdout, NULL, _IOLBF, 0); // into a pipe stdout does not flush per line, and Xcode's console would stutter
    SMCDuplicate(STDOUT_FILENO, @"app");
    SMCDuplicate(STDERR_FILENO, @"stderr");
}
