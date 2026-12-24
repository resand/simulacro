// os_log/Logger messages of the connected app (the ones Xcode's console shows besides
// print). They do not go through stdout or stderr, so they are read from the process's
// own log store every second and appended to the session.
// ponytail: 1 s polling; debug/info levels only show up if the system keeps them.
#import <Foundation/Foundation.h>
#import <OSLog/OSLog.h>

void SMCLogAppend(NSDictionary *entry); // SessionLog.m
BOOL gSMCSystemLogActive;             // SessionLog.m checks it so the NSLogs it sees on stderr are not duplicated

void SMCSystemLogInstall(void) {
    NSError *error = nil;
    OSLogStore *store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&error];
    if (!store) { NSLog(@"Simulacro: no access to the system log (%@)", error.localizedDescription); return; }
    gSMCSystemLogActive = YES;
    // Simulacro setting: "all" (or no file), "errors" or "none", for the messages of Apple's frameworks.
    NSString *home = @(getenv("SIMULATOR_HOST_HOME") ?: "/tmp");
    NSString *mode = [[NSString stringWithContentsOfFile:[home stringByAppendingPathComponent:@"Library/Application Support/Simulacro/system-log-mode"]
                                                encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL noSystem = [mode isEqualToString:@"none"], onlyErrors = [mode isEqualToString:@"errors"];
    NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"";
    __block NSDate *last = NSDate.date;
    dispatch_queue_t queue = dispatch_queue_create("simulacro.system-log", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC, NSEC_PER_SEC / 5);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool {
        OSLogEnumerator *entries = [store entriesEnumeratorWithOptions:0 position:[store positionWithDate:last] predicate:nil error:nil];
        for (OSLogEntryLog *entry in entries) {
            if (![entry isKindOfClass:OSLogEntryLog.class] || [entry.date compare:last] != NSOrderedDescending) continue;
            last = entry.date;
            if ([entry.subsystem hasPrefix:@"com.apple."] && (noSystem || (onlyErrors && entry.level < OSLogEntryLogLevelError))) continue;
            NSString *level = entry.level >= OSLogEntryLogLevelError ? @"error"
                : entry.level == OSLogEntryLogLevelDebug ? @"debug" : entry.level == OSLogEntryLogLevelInfo ? @"info" : @"log";
            NSString *origin = entry.subsystem.length ? [NSString stringWithFormat:@"%@ · %@", entry.subsystem, entry.category] : (entry.sender ?: @"");
            SMCLogAppend(@{@"app": app, @"time": @(entry.date.timeIntervalSince1970),
                         @"console": @{@"level": level, @"message": entry.composedMessage ?: @"", @"page": @"", @"origin": origin}});
        }
    }});
    dispatch_resume(timer);
    static dispatch_source_t keep;
    keep = timer;
}
