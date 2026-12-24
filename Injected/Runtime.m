// How the app is running right now, for the Info tab: memory, threads, when it started and became active, the
// libraries it loaded, how it was launched, the region it sees and the permissions it holds. Read-only.
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <objc/message.h>

static double gActive = 0; // when the app first became active (0: the library came in after that)

__attribute__((constructor)) static void SMCRuntimeLoad(void) {
    __block id token = [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!gActive) gActive = NSDate.date.timeIntervalSince1970;
        [NSNotificationCenter.defaultCenter removeObserver:token];
    }];
}

static NSString *SMCStatus(NSInteger status, NSArray<NSString *> *names) {
    return status >= 0 && status < (NSInteger)names.count ? names[status] : [NSString stringWithFormat:@"%ld", (long)status];
}

// Only for the frameworks the app already loaded: asking must not pull one in, and never shows a prompt.
static NSDictionary *SMCPermissions(void) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    NSArray *usual = @[@"Not asked yet", @"Restricted", @"Denied", @"Allowed", @"Limited"];
    Class location = NSClassFromString(@"CLLocationManager");
    if (location) {
        NSInteger status = ((int (*)(id, SEL))objc_msgSend)([location new], NSSelectorFromString(@"authorizationStatus"));
        found[@"Location"] = SMCStatus(status, @[@"Not asked yet", @"Restricted", @"Denied", @"Always", @"While in use"]);
    }
    Class photos = NSClassFromString(@"PHPhotoLibrary");
    if (photos) found[@"Photos"] = SMCStatus(((NSInteger (*)(id, SEL))objc_msgSend)(photos, NSSelectorFromString(@"authorizationStatus")), usual);
    Class contacts = NSClassFromString(@"CNContactStore");
    if (contacts) {
        NSInteger status = ((NSInteger (*)(id, SEL, NSInteger))objc_msgSend)(contacts, NSSelectorFromString(@"authorizationStatusForEntityType:"), 0);
        found[@"Contacts"] = SMCStatus(status, usual);
    }
    // The camera is not listed: Simulacro answers for it itself (Camera.m), so it would say nothing true.
    AVAudioSessionRecordPermission microphone = AVAudioSession.sharedInstance.recordPermission;
    found[@"Microphone"] = microphone == AVAudioSessionRecordPermissionGranted ? @"Allowed" : microphone == AVAudioSessionRecordPermissionDenied ? @"Denied" : @"Not asked yet";
    Class center = NSClassFromString(@"UNUserNotificationCenter");
    if (center) {
        // The answer comes on another queue: wait a moment for it, never the whole run loop.
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSInteger status = -1;
        id current = ((id (*)(id, SEL))objc_msgSend)(center, NSSelectorFromString(@"currentNotificationCenter"));
        ((void (*)(id, SEL, id))objc_msgSend)(current, NSSelectorFromString(@"getNotificationSettingsWithCompletionHandler:"), ^(id settings) {
            status = ((NSInteger (*)(id, SEL))objc_msgSend)(settings, NSSelectorFromString(@"authorizationStatus"));
            dispatch_semaphore_signal(done);
        });
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC)) == 0)
            found[@"Notifications"] = SMCStatus(status, @[@"Not asked yet", @"Denied", @"Allowed", @"Provisional", @"Ephemeral"]);
    }
    return found;
}

NSDictionary *SMCRuntime(void) {
    NSMutableDictionary *answer = [@{@"ok": @YES, @"app": NSBundle.mainBundle.bundleIdentifier ?: @""} mutableCopy];

    task_vm_info_data_t memory;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&memory, &count) == KERN_SUCCESS) answer[@"memory"] = @(memory.phys_footprint);

    thread_act_array_t threads;
    mach_msg_type_number_t threadCount = 0;
    if (task_threads(mach_task_self(), &threads, &threadCount) == KERN_SUCCESS) {
        answer[@"threads"] = @(threadCount);
        for (mach_msg_type_number_t i = 0; i < threadCount; i++) mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)threads, threadCount * sizeof(thread_act_t));
    }

    struct kinfo_proc process;
    size_t size = sizeof(process);
    int name[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    if (sysctl(name, 4, &process, &size, NULL, 0) == 0 && size > 0) {
        struct timeval start = process.kp_proc.p_starttime;
        answer[@"started"] = @(start.tv_sec + start.tv_usec / 1e6);
    }
    if (gActive) answer[@"active"] = @(gActive);

    // The libraries that came with the app (or were put into it), by name; the system's, only counted.
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    NSMutableArray *own = [NSMutableArray array];
    uint32_t images = _dyld_image_count();
    for (uint32_t i = 0; i < images; i++) {
        NSString *path = @(_dyld_get_image_name(i) ?: "");
        if (([path hasPrefix:bundle] || [path containsString:@"Simulacro"]) && own.count < 60) [own addObject:path.lastPathComponent];
    }
    answer[@"libraries"] = @(images);
    answer[@"own"] = own;

    NSArray *arguments = NSProcessInfo.processInfo.arguments;
    answer[@"arguments"] = arguments.count > 1 ? [arguments subarrayWithRange:NSMakeRange(1, MIN(arguments.count - 1, 40))] : @[];
    // What the simulator sets for every app says nothing about this one.
    NSArray *noise = @[@"SIMULATOR_", @"IOS_SIMULATOR_", @"_DYLD_", @"LS_ENABLE_", @"TERM", @"SIMULACRO_", @"DYLD_", @"XPC_", @"__", @"IPHONE_", @"CFFIXED_", @"TMPDIR", @"HOME", @"PATH", @"RWI_", @"TESTMANAGERD_", @"CLASSIC", @"MallocNanoZone", @"NSUnbufferedIO", @"OS_ACTIVITY", @"SQLITE_", @"CA_", @"LOGNAME", @"USER", @"SHELL"];
    NSMutableDictionary *environment = [NSMutableDictionary dictionary];
    [NSProcessInfo.processInfo.environment enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        for (NSString *prefix in noise) if ([key hasPrefix:prefix]) return;
        if (environment.count < 60) environment[key] = value.length > 300 ? [[value substringToIndex:300] stringByAppendingString:@"…"] : value;
    }];
    answer[@"environment"] = environment;

    answer[@"locale"] = NSLocale.currentLocale.localeIdentifier ?: @"";
    answer[@"language"] = NSLocale.preferredLanguages.firstObject ?: @"";
    answer[@"timezone"] = NSTimeZone.localTimeZone.name ?: @"";
    CGRect screen = UIScreen.mainScreen.bounds;
    answer[@"screen"] = [NSString stringWithFormat:@"%.0f × %.0f pt @%.0fx", screen.size.width, screen.size.height, UIScreen.mainScreen.scale];
    answer[@"system"] = [NSString stringWithFormat:@"%@ %@", UIDevice.currentDevice.systemName, UIDevice.currentDevice.systemVersion];
    @try { answer[@"permissions"] = SMCPermissions(); } @catch (NSException *exception) {}
    return answer;
}
