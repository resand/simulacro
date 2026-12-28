// When the app stops answering: a thread asks the main one to say it is there, and if it takes over half a second looks
// at what it is doing. One `event` line per freeze, for the Activity tab.
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <pthread.h>
#import <stdatomic.h>

void SMCNoteEventAt(NSString *kind, NSString *title, NSString *detail, NSDictionary *more, NSTimeInterval time); // Events.m
BOOL SMCIsOwn(const char *image); // Inspector.m

static const double kFreeze = 0.5; // what Apple calls a hang; from a quarter of a second it is a "microhang"
enum { kDepth = 64 };
static thread_t gMain;
static uintptr_t gStackTop;
static atomic_bool gFront, gAnswered;

static double SMCNow(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

/// The return addresses of the main thread, innermost first. While it is stopped nothing may allocate or take a lock:
/// it may be holding that very lock.
static unsigned SMCMainStack(uintptr_t *found) {
    if (thread_suspend(gMain) != KERN_SUCCESS) return 0;
    unsigned total = 0;
    uintptr_t pc = 0, link = 0, frame = 0, low = 0;
#if defined(__arm64__)
    arm_thread_state64_t state;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(gMain, ARM_THREAD_STATE64, (thread_state_t)&state, &count) == KERN_SUCCESS) {
        pc = arm_thread_state64_get_pc(state); frame = arm_thread_state64_get_fp(state); low = arm_thread_state64_get_sp(state);
        link = arm_thread_state64_get_lr(state) & 0x7fffffffffff;
    }
#else
    x86_thread_state64_t state;
    mach_msg_type_number_t count = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(gMain, x86_THREAD_STATE64, (thread_state_t)&state, &count) == KERN_SUCCESS) {
        pc = state.__rip; frame = state.__rbp; low = state.__rsp;
    }
#endif
    if (pc) found[total++] = pc;
    // A function that calls no other leaves no trace on the stack: who called it is only here.
    if (link) found[total++] = link - 1;
    // Only inside the part of the stack in use, always outwards: code that keeps something else there ends the walk.
    while (low && total < kDepth && frame >= low && frame + 16 <= gStackTop && frame % 8 == 0) {
        uintptr_t next = ((uintptr_t *)frame)[0], back = ((uintptr_t *)frame)[1] & 0x7fffffffffff; // without its signature
        if (!back) break;
        found[total++] = back - 1; // the call, not the line after it
        if (next <= frame) break;
        frame = next;
    }
    thread_resume(gMain);
    return total;
}

static NSString *SMCPlain(const char *symbol) {
    static char *(*demangle)(const char *, size_t, char *, size_t *, uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ demangle = dlsym(RTLD_DEFAULT, "swift_demangle"); });
    char *plain = demangle ? demangle(symbol, strlen(symbol), NULL, NULL, 0) : NULL;
    NSString *result = plain ? @(plain) : @(symbol);
    free(plain);
    return result ?: @"";
}

/// Main thread, once it is back.
static void SMCNoteFreeze(const uintptr_t *stack, unsigned total, double took) {
    Dl_info self, info, before;
    dladdr((void *)SMCNoteFreeze, &self);
    NSMutableArray *refs = [NSMutableArray array];
    NSString *system = @"";
    for (unsigned i = 0; i < total && refs.count < 8; i++) {
        if (!dladdr((void *)stack[i], &info) || !info.dli_fname) continue;
        const char *symbol = info.dli_sname ?: "";
        // The same function twice in a row: the one it was called from last, still noted after it came back.
        if (i == 1 && dladdr((void *)stack[0], &before) && before.dli_saddr == info.dli_saddr) continue;
        // Waiting for something to do: it is the Mac, too busy to run it, and not the app.
        if (i == 0 && strstr(symbol, "mach_msg")) {
            Dl_info outer;
            for (unsigned k = 1; k < total && k < 6; k++)
                if (dladdr((void *)stack[k], &outer) && outer.dli_sname && strstr(outer.dli_sname, "CFRunLoopServiceMachPort")) return;
        }
        if (info.dli_fbase == self.dli_fbase) { if (!refs.count) return; continue; } // Simulacro's own work is not the app's
        if (!SMCIsOwn(info.dli_fname)) { if (!system.length) system = SMCPlain(symbol); continue; }
        [refs addObject:@{@"name": SMCPlain(symbol), @"own": @YES, @"image": @(info.dli_fname), @"symbol": @(symbol),
                          @"base": @((unsigned long long)info.dli_fbase), @"address": @((unsigned long long)stack[i])}];
    }
    SMCNoteEventAt(@"hang", refs.firstObject[@"name"], system, @{@"ms": @((NSInteger)(took * 1000)), @"refs": refs},
                   NSDate.date.timeIntervalSince1970 - took);
}

static void *SMCWatch(void *unused) {
    pthread_setname_np("simulacro.hangs");
    uintptr_t *stack = calloc(kDepth, sizeof(uintptr_t));
    unsigned total = 0;
    double sent = 0, last = SMCNow();
    BOOL waiting = NO;
    while (stack) {
        usleep(100000);
        double now = SMCNow();
        // The whole app was stopped (a breakpoint, the Mac asleep or with no time to give): that wait says nothing.
        BOOL stopped = now - last > 0.35;
        last = now;
        if (waiting && atomic_load(&gAnswered)) {
            if (total && !stopped && atomic_load(&gFront)) {
                uintptr_t *copy = malloc(kDepth * sizeof(uintptr_t));
                if (copy) {
                    memcpy(copy, stack, kDepth * sizeof(uintptr_t));
                    unsigned depth = total;
                    double took = now - sent;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        @try { SMCNoteFreeze(copy, depth, took); } @catch (__unused NSException *exception) {}
                        free(copy);
                    });
                }
            }
            waiting = NO;
        }
        if (stopped || !atomic_load(&gFront)) { total = 0; sent = now; if (waiting) continue; }
        if (!waiting) {
            if (!atomic_load(&gFront)) continue;
            atomic_store(&gAnswered, false);
            waiting = YES; sent = now; total = 0;
            dispatch_async(dispatch_get_main_queue(), ^{ atomic_store(&gAnswered, true); });
        } else if (!total && now - sent > kFreeze) {
            total = SMCMainStack(stack);
        }
    }
    return NULL;
}

/// From the first time the app is in front: what it does before that is its launch, and is told as such.
void SMCHangsInstall(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            gMain = mach_thread_self();
            gStackTop = (uintptr_t)pthread_get_stackaddr_np(pthread_self());
            pthread_t thread;
            if (pthread_create(&thread, NULL, SMCWatch, NULL) == 0) pthread_detach(thread);
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            atomic_store(&gFront, UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
        });
    }];
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        atomic_store(&gFront, false);
    }];
}
