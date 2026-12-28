// What stays in memory, for the Memory tab: how many objects of the app's own classes are alive, and which screens
// were closed and are still there. Only counted, never touched: no object is retained, called or changed.
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <malloc/malloc.h>
#import <objc/message.h>
#import <objc/runtime.h>

NSString *SMCName(Class class); // Inspector.m
NSArray *SMCOwnImages(void); // Inspector.m
NSDictionary *SMCClassRef(Class class); // Inspector.m
NSString *SMCRootViewType(UIViewController *front); // Events.m
extern const uintptr_t objc_debug_isa_class_mask;

#pragma mark - Objects

typedef struct { uintptr_t *classes; size_t *least; unsigned *count; size_t *bytes; unsigned total; } SMCTable;

static kern_return_t SMCRead(task_t task, vm_address_t address, vm_size_t size, void **out) {
    *out = (void *)address;
    return KERN_SUCCESS;
}

/// Runs with the zone locked: nothing here may allocate.
static void SMCCount(task_t task, void *context, unsigned type, vm_range_t *ranges, unsigned total) {
    SMCTable *table = context;
    for (unsigned i = 0; i < total; i++) {
        if (ranges[i].size < 16) continue;
        uintptr_t class = *(uintptr_t *)ranges[i].address & objc_debug_isa_class_mask;
        unsigned low = 0, high = table->total;
        while (low < high) {
            unsigned middle = (low + high) / 2;
            if (table->classes[middle] < class) low = middle + 1; else high = middle;
        }
        // A table of classes also starts with one: an object is at least as long as its class says.
        if (low < table->total && table->classes[low] == class && ranges[i].size >= table->least[low]) { table->count[low]++; table->bytes[low] += ranges[i].size; }
    }
}

static int SMCOrder(const void *a, const void *b) {
    uintptr_t one = *(const uintptr_t *)a, two = *(const uintptr_t *)b;
    return one < two ? -1 : one > two;
}

/// The classes come from the app's own binaries, one by one: asking for every class of the process took seconds.
// ponytail: a generic Swift class has no fixed class to look for, so its objects are not counted.
static NSArray *SMCObjects(void) {
    NSMutableData *classes = [NSMutableData data];
    for (NSString *image in SMCOwnImages()) {
        if ([image hasSuffix:@"/Flutter.framework/Flutter"]) continue; // the engine travels in the app, and nobody's code is there
        unsigned count = 0;
        const char **names = objc_copyClassNamesForImage(image.fileSystemRepresentation, &count);
        for (unsigned i = 0; i < count; i++) {
            uintptr_t class = (uintptr_t)(__bridge void *)objc_getClass(names[i]);
            if (class) [classes appendBytes:&class length:sizeof(class)];
        }
        free(names);
    }
    SMCTable table = {.classes = classes.mutableBytes, .total = (unsigned)(classes.length / sizeof(uintptr_t))};
    if (!table.total) return @[];
    qsort(table.classes, table.total, sizeof(uintptr_t), SMCOrder);
    table.count = calloc(table.total, sizeof(unsigned));
    table.bytes = calloc(table.total, sizeof(size_t));
    table.least = calloc(table.total, sizeof(size_t));
    BOOL ready = table.count && table.bytes && table.least;
    for (unsigned i = 0; ready && i < table.total; i++) table.least[i] = class_getInstanceSize((__bridge Class)(void *)table.classes[i]);
    vm_address_t *zones = NULL;
    unsigned zoneCount = 0;
    if (ready && malloc_get_all_zones(mach_task_self(), SMCRead, &zones, &zoneCount) == KERN_SUCCESS) {
        for (unsigned i = 0; i < zoneCount; i++) {
            malloc_zone_t *zone = (malloc_zone_t *)zones[i];
            malloc_introspection_t *inside = zone ? zone->introspect : NULL;
            if (!inside || !inside->enumerator || !inside->force_lock || !inside->force_unlock) continue;
            inside->force_lock(zone); // or another thread frees what is being read
            inside->enumerator(mach_task_self(), &table, MALLOC_PTR_IN_USE_RANGE_TYPE, zones[i], SMCRead, SMCCount);
            inside->force_unlock(zone);
        }
    }
    NSMutableArray *found = [NSMutableArray array];
    for (unsigned i = 0; ready && i < table.total; i++) {
        if (!table.count[i]) continue;
        [found addObject:@{@"name": SMCName((__bridge Class)(void *)table.classes[i]), @"count": @(table.count[i]), @"bytes": @(table.bytes[i])}];
    }
    free(table.count);
    free(table.bytes);
    free(table.least);
    // The most numerous: the answer has to fit in one file and in someone's head.
    [found sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"count" ascending:NO], [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
    return found.count > 1000 ? [found subarrayWithRange:NSMakeRange(0, 1000)] : found;
}

#pragma mark - Closed screens

static NSMapTable<UIViewController *, NSNumber *> *gClosed; // weak controller → when it went away

/// From `viewDidAppear:` and `viewDidDisappear:` (Events.m).
void SMCMemoryScreen(__unsafe_unretained UIViewController *controller, BOOL shown) {
    if (!gClosed) gClosed = [NSMapTable weakToStrongObjectsMapTable];
    if (shown) { [gClosed removeObjectForKey:controller]; return; }
    // One that goes while it is being freed cannot be referred to weakly: trying closes the app.
    SEL freeing = NSSelectorFromString(@"_isDeallocating");
    if (![controller respondsToSelector:freeing] || ((BOOL (*)(id, SEL))objc_msgSend)(controller, freeing)) return;
    [gClosed setObject:@(CACurrentMediaTime()) forKey:controller];
}

/// The screens that went away over two seconds ago, hang from nothing on screen and still exist. Usually something
/// keeps them (a closure, a timer, a delegate); an app that saves a screen to show it again does it on purpose.
static NSArray *SMCClosedScreens(void) {
    NSMutableArray *found = [NSMutableArray array];
    for (UIViewController *controller in gClosed.keyEnumerator.allObjects) {
        double ago = CACurrentMediaTime() - [gClosed objectForKey:controller].doubleValue;
        if (ago < 2) continue;
        // What it is inside of says whether it is still in use: something may be keeping a whole navigation that was closed.
        UIViewController *outer = controller;
        while (outer.parentViewController) outer = outer.parentViewController;
        if (outer.presentingViewController || outer.viewIfLoaded.window || controller.viewIfLoaded.window) continue;
        if ([outer isKindOfClass:UISearchController.class]) continue; // the screen that searches keeps it, to show it again
        // The root of a window that is only hidden, or of one behind another.
        BOOL root = NO;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
            if ([scene isKindOfClass:UIWindowScene.class])
                for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.rootViewController == outer) root = YES;
        if (root) continue;
        NSDictionary *ref = SMCClassRef(controller.class);
        NSString *view = [ref[@"own"] boolValue] ? @"" : [SMCRootViewType(controller) componentsSeparatedByString:@"\n"].firstObject;
        if (![ref[@"own"] boolValue] && !view.length) continue; // a system controller with nothing of the app's in it
        [found addObject:@{@"name": view.length ? view : ref[@"name"], @"ago": @(ago), @"title": controller.title ?: @""}];
    }
    return found;
}

/// How many screens the deepest navigation has, one over another: one that only grows is pushed and never popped.
static NSUInteger SMCStack(UIViewController *controller, NSUInteger depth) {
    if (!controller || depth > 30) return 0;
    NSUInteger deepest = [controller isKindOfClass:UINavigationController.class] ? ((UINavigationController *)controller).viewControllers.count : 0;
    for (UIViewController *child in controller.childViewControllers) deepest = MAX(deepest, SMCStack(child, depth + 1));
    if (controller.presentedViewController.presentingViewController == controller) deepest = MAX(deepest, SMCStack(controller.presentedViewController, depth + 1));
    return deepest;
}

/// The answer to the "objects" command. On the main thread: some 15 ms.
NSDictionary *SMCMemory(void) {
    NSMutableDictionary *answer = [@{@"ok": @YES, @"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"pid": @(getpid())} mutableCopy];
    answer[@"screens"] = SMCClosedScreens();
    NSUInteger stack = 0;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *window in ((UIWindowScene *)scene).windows) stack = MAX(stack, SMCStack(window.rootViewController, 0));
    if (stack) answer[@"stack"] = @(stack);
    // Built with a sanitizer, the app has another malloc, which cannot be gone through: nothing found would mean nothing.
    NSString *sanitizer = dlsym(RTLD_DEFAULT, "__tsan_init") ? @"Thread Sanitizer" : dlsym(RTLD_DEFAULT, "__asan_init") ? @"Address Sanitizer" : nil;
    if (sanitizer) answer[@"sanitizer"] = sanitizer;
    answer[@"objects"] = sanitizer ? @[] : SMCObjects();
    task_vm_info_data_t memory;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&memory, &count) == KERN_SUCCESS) answer[@"memory"] = @(memory.phys_footprint);
    return answer;
}
