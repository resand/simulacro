// Commands from Simulacro to the connected app: shake, memory warning, slow animations and describing
// the current screen (visible controllers and elements with an accessibility identifier).
// The Mac writes /tmp/simulacro-command with "<id> <command>"; the app in the foreground runs it.
// ponytail: the file is polled every quarter of a second (the simulator has no notifyutil to signal with);
// only the active app handles the command, so with two booted simulators both would answer.
#import "Flutter/Flutter.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import "OwnFile.h"
#import <objc/runtime.h>

static NSString *const kCommand = @"/tmp/simulacro-command";
static NSString *const kSlow = @"/tmp/simulacro-slow";
static NSString *const kScreen = @"/tmp/simulacro-screen.json";
static NSString *const kDone = @"/tmp/simulacro-done"; // id of the last command handled
static NSString *const kInspect = @"/tmp/simulacro-inspect"; // while it exists, touches are inspected

/// A mode file counts only while Simulacro keeps touching it (every half second). If the Mac app dies with a mode
/// on, the file is left behind, and without this the app would keep swallowing touches or running slow for good.
static BOOL SMCFresh(NSString *path) {
    struct stat info;
    return SMCOwnFile(path.fileSystemRepresentation, &info) && time(NULL) - info.st_mtime < 10;
}

/// "Slow animations" is on; also Flutter/Dart.m, whose animations do not follow the windows.
BOOL SMCAnimationsSlowed(void) { return SMCFresh(kSlow); }
static NSString *const kTouch = @"/tmp/simulacro-touch.json";
static NSString *const kTouches = @"/tmp/simulacro-touches"; // while it exists, touches are drawn as dots
static BOOL gInspecting, gShowingTouches;

static NSString *const kRecord = @"/tmp/simulacro-record"; // while it exists, touches and typing are noted as flow steps
// Recorder.m
void SMCRecordMode(BOOL on);
void SMCRecordEvent(UIEvent *event);
void SMCActivityEvent(UIEvent *event); // Events.m
// Agent.m
void SMCShowTouches(UIEvent *event);
BOOL SMCAgentCommand(NSString *command, NSString *payload, NSString *commandId);

/// Writes atomically and readable only by the user: the screen carries text from the app.
void SMCWrite(NSData *data, NSString *path);

// An answer as JSON. `dataWithJSONObject:` raises on what JSON cannot hold (a NaN, a date, an object of the app's):
// that would take the user's app down, so such an answer is dropped and the Mac reports that nobody answered.
void SMCWriteJSON(id object, NSString *path) {
    if (!object || ![NSJSONSerialization isValidJSONObject:object]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (data) SMCWrite(data, path);
}

void SMCWrite(NSData *data, NSString *path) {
    NSString *temporary = [path stringByAppendingFormat:@".%d", getpid()];
    const char *name = temporary.fileSystemRepresentation;
    unlink(name);
    int file = open(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600); // a new file: a link left there is not followed
    if (file < 0) return;
    BOOL whole = [[[NSFileHandle alloc] initWithFileDescriptor:file closeOnDealloc:YES] writeData:data error:nil];
    if (!whole || rename(name, path.fileSystemRepresentation) != 0) unlink(name);
}

/// Readable "Module.Class"; Swift generic classes (UIHostingController<View>) arrive with a mangled name.
NSString *SMCName(Class class) {
    NSString *name = NSStringFromClass(class);
    if (![name hasPrefix:@"_Tt"] && ![name hasPrefix:@"$s"]) return name;
    static char *(*demangle)(const char *, size_t, char *, size_t *, uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ demangle = dlsym(RTLD_DEFAULT, "swift_demangle"); });
    char *plain = demangle ? demangle(name.UTF8String, strlen(name.UTF8String), NULL, NULL, 0) : NULL;
    if (!plain) return name;
    NSString *result = @(plain);
    free(plain);
    return result;
}

NSArray<UIWindow *> *SMCWindows(void) {
    NSMutableArray *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (!window.hidden) [windows addObject:window];
    }
    return windows;
}

UIWindow *SMCKeyWindow(void) {
    for (UIWindow *window in SMCWindows()) if (window.isKeyWindow) return window;
    return SMCWindows().firstObject;
}

/// The visible controllers, from the outside in. Returns the innermost one.
static UIViewController *SMCWalk(UIViewController *controller, NSInteger depth, NSString *how, NSMutableArray *list) {
    if (!controller || list.count > 60) return controller;
    [list addObject:@{@"name": SMCName(controller.class), @"title": controller.title ?: controller.navigationItem.title ?: @"",
                      @"depth": @(depth), @"how": how}];
    UIViewController *deepest = controller;
    if ([controller isKindOfClass:UINavigationController.class]) {
        deepest = SMCWalk(((UINavigationController *)controller).topViewController, depth + 1, @"stack", list);
    } else if ([controller isKindOfClass:UITabBarController.class]) {
        deepest = SMCWalk(((UITabBarController *)controller).selectedViewController, depth + 1, @"tab", list);
    } else {
        for (UIViewController *child in controller.childViewControllers) {
            if (child.viewIfLoaded.window) deepest = SMCWalk(child, depth + 1, @"child", list);
        }
    }
    UIViewController *presented = controller.presentedViewController;
    if (presented && presented.presentingViewController == controller && !presented.isBeingDismissed) {
        deepest = SMCWalk(presented, depth + 1, @"presented", list);
    }
    return deepest ?: controller;
}

BOOL SMCIsSecret(id field); // Recorder.m
NSDictionary *SMCScreenSays(UIViewController *front, BOOL wholeWindow); // Events.m

/// The accessibility elements inside something. Flutter's containers only answer one by one, by index.
NSArray *SMCChildren(id object) {
    NSArray *elements = [object respondsToSelector:@selector(accessibilityElements)] ? [object accessibilityElements] : nil;
    if (elements.count || !SMCIsFlutter()) return elements;
    NSString *name = NSStringFromClass([object class]);
    if (![name isEqualToString:@"SemanticsObjectContainer"] && ![name isEqualToString:@"FlutterSemanticsScrollView"]) return elements;
    NSMutableArray *children = [NSMutableArray array];
    NSInteger count = MIN([object accessibilityElementCount], 400);
    for (NSInteger index = 0; index < count; index++) {
        id child = [object accessibilityElementAtIndex:index];
        if (child) [children addObject:child];
    }
    return children;
}

static void SMCElement(id object, UIWindow *window, NSMutableArray *list) {
    NSString *identifier = [object respondsToSelector:@selector(accessibilityIdentifier)] ? [object accessibilityIdentifier] : nil;
    BOOL element = [object isAccessibilityElement];
    if (!identifier.length && !element) return;
    CGRect frame = [object isKindOfClass:UIView.class] ? [(UIView *)object convertRect:((UIView *)object).bounds toView:nil]
                                                       : [window convertRect:[object accessibilityFrame] fromWindow:nil];
    NSString *value = [[object accessibilityValue] description];
    // A password on show ("show password") is for the person to read, not for what reads the screen: that there is one.
    BOOL field = [object isKindOfClass:UITextField.class] || [object isKindOfClass:UITextView.class];
    if (field && [(id<UIKeyInput>)object hasText] && SMCIsSecret(object)) value = @"••••";
    if (SMCIsFlutter()) value = SMCFlutterValue(object, value);
    UIAccessibilityTraits traits = [object accessibilityTraits];
    NSMutableArray *names = [NSMutableArray array];
    NSDictionary *known = @{@"button": @(UIAccessibilityTraitButton), @"link": @(UIAccessibilityTraitLink), @"image": @(UIAccessibilityTraitImage),
                            @"header": @(UIAccessibilityTraitHeader), @"adjustable": @(UIAccessibilityTraitAdjustable),
                            @"selected": @(UIAccessibilityTraitSelected), @"disabled": @(UIAccessibilityTraitNotEnabled),
                            @"text": @(UIAccessibilityTraitStaticText), @"search": @(UIAccessibilityTraitSearchField)};
    for (NSString *name in [known.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (traits & [known[name] unsignedLongLongValue]) [names addObject:name];
    if ([object isKindOfClass:UIControl.class] && ![names containsObject:@"button"]) [names addObject:@"control"];
    [list addObject:@{@"type": SMCName([object class]), @"identifier": identifier ?: @"", @"label": [object accessibilityLabel] ?: @"",
                      @"value": value ?: @"", @"traits": [names componentsJoinedByString:@","], @"accessible": @(element),
                      @"frame": [NSString stringWithFormat:@"%.0f,%.0f %.0f×%.0f", frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]}];
}

/// Walks views and, where there are any, the accessibility elements that are not views (SwiftUI, cells).
void SMCElements(id object, UIWindow *window, NSMutableArray *list, NSInteger depth) {
    if (list.count >= 400 || depth > 60) return;
    SMCElement(object, window, list);
    NSArray *elements = SMCChildren(object);
    if (elements.count) {
        for (id child in elements) if (child != object) SMCElements(child, window, list, depth + 1);
    } else if ([object isKindOfClass:UIView.class]) {
        for (UIView *child in ((UIView *)object).subviews) if (!child.hidden && child.alpha > 0.01) SMCElements(child, window, list, depth + 1);
    }
}

static void SMCDescribe(NSString *commandId) {
    NSMutableArray *controllers = [NSMutableArray array], *elements = [NSMutableArray array];
    UIWindow *key = SMCKeyWindow();
    SMCWalk(key.rootViewController, 0, @"root", controllers);
    for (UIWindow *window in SMCWindows()) SMCElements(window, window, elements, 0);
    if (SMCIsFlutter()) {
        // Flutter does not pass on that the title of a bar is a header, which is what a screen is called by.
        NSDictionary *says = SMCScreenSays(key.rootViewController, NO);
        for (NSUInteger index = 0; says[@"top"] && !says[@"heading"] && index < elements.count; index++) {
            if (![elements[index][@"label"] isEqual:says[@"top"]]) continue;
            NSMutableDictionary *title = [elements[index] mutableCopy];
            title[@"traits"] = [title[@"traits"] stringByAppendingString:@",header"];
            elements[index] = title;
            break;
        }
    }
    NSDictionary *screen = @{@"id": commandId, @"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"time": @(NSDate.date.timeIntervalSince1970),
                             @"controllers": controllers, @"elements": elements, @"speed": @(key.layer.speed)};
    SMCWriteJSON(screen, kScreen);
}

// MARK: Inspecting what is touched

/// Is the code in the app (and not in UIKit or another system framework)?
BOOL SMCIsOwn(const char *image) {
    const char *bundle = NSBundle.mainBundle.bundlePath.fileSystemRepresentation;
    return image && strncmp(image, bundle, strlen(bundle)) == 0;
}

/// Code reference: name and, if it belongs to the app, an address inside its binary. With it the Mac
/// gets the file and line from the debug information.
static NSDictionary *SMCRef(NSString *name, IMP imp, BOOL own) {
    Dl_info info;
    if (imp && dladdr((void *)imp, &info) && SMCIsOwn(info.dli_fname)) {
        // The symbol lets the Mac get from the Objective-C thunk (no file) to the Swift function.
        return @{@"name": name, @"own": @YES, @"image": @(info.dli_fname), @"symbol": info.dli_sname ? @(info.dli_sname) : @"",
                 @"base": @((unsigned long long)info.dli_fbase), @"address": @((unsigned long long)imp)};
    }
    return @{@"name": name, @"own": @(own)};
}

NSDictionary *SMCClassRef(Class class) {
    BOOL own = SMCIsOwn(class_getImageName(class));
    IMP found = NULL;
    if (own) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(class, &count);
        Dl_info info;
        for (unsigned int i = 0; i < count && !found; i++) {
            IMP imp = method_getImplementation(methods[i]);
            if (dladdr((void *)imp, &info) && SMCIsOwn(info.dli_fname)) found = imp;
        }
        free(methods);
    }
    return SMCRef(SMCName(class), found, own);
}

static NSString *SMCEventName(UIControlEvents events) {
    NSDictionary<NSNumber *, NSString *> *names = @{
        @(UIControlEventTouchDown): @"touchDown", @(UIControlEventTouchUpInside): @"touchUpInside",
        @(UIControlEventValueChanged): @"valueChanged", @(UIControlEventPrimaryActionTriggered): @"primaryActionTriggered",
        @(UIControlEventEditingChanged): @"editingChanged", @(UIControlEventEditingDidBegin): @"editingDidBegin",
        @(UIControlEventEditingDidEnd): @"editingDidEnd", @(UIControlEventEditingDidEndOnExit): @"editingDidEndOnExit",
        @(UIControlEventMenuActionTriggered): @"menuActionTriggered"};
    NSMutableArray *found = [NSMutableArray array];
    for (NSNumber *event in names) if (events & event.unsignedIntegerValue) [found addObject:names[event]];
    return found.count ? [[found sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]
                       : [NSString stringWithFormat:@"0x%lx", (unsigned long)events];
}

/// The smallest accessibility element containing the point (SwiftUI has no view per control, but it does have an element).
void SMCElementAt(id object, UIWindow *window, CGPoint point, NSInteger depth, id __strong *best, CGFloat *area) {
    if (depth > 60) return;
    NSString *identifier = [object respondsToSelector:@selector(accessibilityIdentifier)] ? [object accessibilityIdentifier] : nil;
    if (identifier.length || [object isAccessibilityElement]) {
        CGRect frame = [object isKindOfClass:UIView.class] ? [(UIView *)object convertRect:((UIView *)object).bounds toView:nil]
                                                           : [window convertRect:[object accessibilityFrame] fromWindow:nil];
        CGFloat size = frame.size.width * frame.size.height;
        if (CGRectContainsPoint(frame, point) && size > 0 && size < *area) { *best = object; *area = size; }
    }
    NSArray *elements = SMCChildren(object);
    if (elements.count) {
        for (id child in elements) if (child != object) SMCElementAt(child, window, point, depth + 1, best, area);
    } else if ([object isKindOfClass:UIView.class]) {
        for (UIView *child in ((UIView *)object).subviews) if (!child.hidden && child.alpha > 0.01) SMCElementAt(child, window, point, depth + 1, best, area);
    }
}

/// The app's binaries, in case the Mac has to look a type up by name.
NSArray *SMCOwnImages(void) {
    NSMutableArray *images = [NSMutableArray array];
    unsigned int imageCount = 0;
    const char **names = objc_copyImageNames(&imageCount);
    for (unsigned int i = 0; i < imageCount; i++) if (SMCIsOwn(names[i])) [images addObject:@(names[i])];
    free(names);
    return images;
}

static UIView *gOutline; // box over the last thing inspected
static UILabel *gBanner; // reminds that touches do not reach the app

static void SMCInspect(UIWindow *window, CGPoint point, NSString *commandId) {
    gOutline.hidden = YES; // so it does not hit itself
    UIView *view = [window hitTest:point withEvent:nil] ?: window;
    NSMutableDictionary *touch = [NSMutableDictionary dictionary];
    touch[@"id"] = commandId;
    touch[@"app"] = NSBundle.mainBundle.bundleIdentifier ?: @"";
    touch[@"point"] = [NSString stringWithFormat:@"%.0f,%.0f", point.x, point.y];
    CGRect frame = [view convertRect:view.bounds toView:nil];
    touch[@"frame"] = [NSString stringWithFormat:@"%.0f,%.0f %.0f×%.0f", frame.origin.x, frame.origin.y, frame.size.width, frame.size.height];

    touch[@"images"] = SMCOwnImages();

    // From the touched view upwards: views, controllers, the control with its actions and the gestures.
    NSMutableArray *path = [NSMutableArray array], *controllers = [NSMutableArray array];
    NSMutableArray *actions = [NSMutableArray array], *gestures = [NSMutableArray array];
    UIControl *control = nil;
    NSInteger level = 0;
    for (UIResponder *responder = view; responder; responder = responder.nextResponder, level++) {
        if ([responder isKindOfClass:UIView.class]) {
            UIView *current = (UIView *)responder;
            if (path.count < 14) [path addObject:SMCClassRef(current.class)];
            if (!control && level < 5 && [current isKindOfClass:UIControl.class]) control = (UIControl *)current;
            for (UIGestureRecognizer *recognizer in current.gestureRecognizers) {
                // ponytail: a gesture's targets are only visible through a private key; if it goes away, no gestures are listed.
                @try {
                    for (id pair in [recognizer valueForKey:@"targets"]) {
                        id target = [pair valueForKey:@"target"];
                        if (!target || !SMCIsOwn(class_getImageName([target class]))) continue;
                        NSString *text = [pair description];
                        NSRange start = [text rangeOfString:@"action="];
                        if (start.location == NSNotFound) continue;
                        NSString *rest = [text substringFromIndex:NSMaxRange(start)];
                        NSString *selector = [rest componentsSeparatedByString:@","].firstObject;
                        IMP imp = class_getMethodImplementation([target class], NSSelectorFromString(selector));
                        [gestures addObject:@{@"gesture": SMCName(recognizer.class), @"on": SMCName(current.class), @"selector": selector,
                                              @"ref": SMCRef(SMCName([target class]), imp, YES)}];
                    }
                } @catch (__unused NSException *exception) {}
            }
        } else if ([responder isKindOfClass:UIViewController.class]) {
            UIViewController *controller = (UIViewController *)responder;
            if (controllers.count < 14) [controllers addObject:@{@"ref": SMCClassRef(controller.class),
                                                                 @"title": controller.title ?: controller.navigationItem.title ?: @""}];
        }
    }
    [control enumerateEventHandlers:^(UIAction *action, id target, SEL selector, UIControlEvents events, BOOL *stop) {
        if (action) {
            // A closure-based action (UIAction or SwiftUI) has no named method.
            [actions addObject:@{@"event": SMCEventName(events), @"selector": action.title.length ? action.title : action.identifier,
                                 @"ref": @{@"name": @"UIAction (closure)", @"own": @NO}}];
        } else {
            Class class = [target class];
            IMP imp = class && [target respondsToSelector:selector] ? class_getMethodImplementation(class, selector) : NULL;
            [actions addObject:@{@"event": SMCEventName(events), @"selector": NSStringFromSelector(selector),
                                 @"ref": SMCRef(class ? SMCName(class) : @"first responder", imp, class && SMCIsOwn(class_getImageName(class)))}];
        }
    }];
    touch[@"path"] = path;
    touch[@"controllers"] = controllers;
    touch[@"actions"] = actions;
    touch[@"gestures"] = gestures;
    if (control) touch[@"control"] = SMCName(control.class);

    id element = nil;
    CGFloat area = CGFLOAT_MAX;
    SMCElementAt(window, window, point, 0, &element, &area);
    if (element) {
        NSString *identifier = [element respondsToSelector:@selector(accessibilityIdentifier)] ? [element accessibilityIdentifier] : nil;
        touch[@"identifier"] = identifier ?: @"";
        touch[@"label"] = [element accessibilityLabel] ?: @"";
        if (![element isKindOfClass:UIView.class]) frame = [window convertRect:[element accessibilityFrame] fromWindow:nil];
    }
    if (SMCIsFlutter()) {
        NSDictionary *says = SMCScreenSays(window.rootViewController, NO);
        SMCFlutterCode(says[@"heading"] ?: says[@"top"], touch[@"label"], ^(NSDictionary *screen, NSArray *widgets) {
            // The app's widgets in front of UIKit's views, which are the same three for the whole app.
            touch[@"path"] = [(widgets ?: @[]) arrayByAddingObjectsFromArray:path];
            if (screen) touch[@"controllers"] = [@[@{@"ref": screen, @"title": says[@"heading"] ?: says[@"top"] ?: @""}] arrayByAddingObjectsFromArray:controllers];
            SMCWriteJSON(touch, kTouch);
        });
    } else SMCWriteJSON(touch, kTouch);

    // Box over what was inspected: the element if there is one, or the view.
    if (!gOutline) {
        gOutline = [UIView new];
        gOutline.userInteractionEnabled = NO;
        gOutline.layer.borderWidth = 2;
        gOutline.layer.borderColor = UIColor.systemPinkColor.CGColor;
        gOutline.backgroundColor = [UIColor.systemPinkColor colorWithAlphaComponent:0.12];
        gOutline.isAccessibilityElement = NO;
    }
    gOutline.frame = frame;
    gOutline.hidden = NO;
    [window addSubview:gOutline];
}

static void SMCInspectionMode(BOOL on) {
    if (on == gInspecting) return;
    gInspecting = on;
    if (!on) { [gOutline removeFromSuperview]; [gBanner removeFromSuperview]; return; }
    UIWindow *window = SMCKeyWindow();
    if (!gBanner) {
        gBanner = [UILabel new];
        gBanner.text = @"  Simulacro: inspecting. Touches do not reach the app.  ";
        gBanner.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        gBanner.textColor = UIColor.whiteColor;
        gBanner.backgroundColor = UIColor.systemPinkColor;
        gBanner.layer.cornerRadius = 9;
        gBanner.layer.masksToBounds = YES;
        gBanner.userInteractionEnabled = NO;
        gBanner.isAccessibilityElement = NO;
    }
    [gBanner sizeToFit];
    gBanner.frame = CGRectMake((window.bounds.size.width - gBanner.bounds.size.width) / 2, window.safeAreaInsets.top + 2,
                              gBanner.bounds.size.width, 18);
    [window addSubview:gBanner];
}

/// Describing the screen runs the app's own accessibility code, which can throw: that must not take the app down.
static BOOL SMCGuarded(void (^work)(void)) {
    @try { work(); return YES; } @catch (__unused NSException *exception) { return NO; }
}

@implementation UIApplication (SMCInspector)
/// In inspection mode the touch is not delivered: what lies under it is described.
- (void)smc_sendEvent:(UIEvent *)event {
    if (gShowingTouches && event.type == UIEventTypeTouches) SMCShowTouches(event);
    // Before the touch is delivered: what it lands on is described as it is now, not as the tap leaves it.
    if (!gInspecting && event.type == UIEventTypeTouches) { SMCRecordEvent(event); SMCActivityEvent(event); }
    if (!gInspecting || event.type != UIEventTypeTouches) return [self smc_sendEvent:event];
    for (UITouch *touch in event.allTouches) {
        if (touch.phase != UITouchPhaseBegan || !touch.window) continue;
        NSString *commandId = [NSString stringWithFormat:@"%.0f", NSDate.date.timeIntervalSince1970 * 1000];
        SMCGuarded(^{ SMCInspect(touch.window, [touch locationInView:touch.window], commandId); });
        break;
    }
}
@end

static void SMCShake(void) {
    UIWindow *window = SMCKeyWindow();
    // From the innermost controller, so the gesture climbs the whole chain up to the window and the app.
    UIResponder *target = SMCWalk(window.rootViewController, 0, @"", [NSMutableArray array]).viewIfLoaded ?: window;
    [target motionBegan:UIEventSubtypeMotionShake withEvent:nil];
    [target motionEnded:UIEventSubtypeMotionShake withEvent:nil];
}

static void SMCMemoryWarning(void) {
    // ponytail: private selector, the same warning the simulator gives; it reaches the delegate, the controllers
    // and goes out as a notification. If it disappears, only the notification is left.
    SEL warn = NSSelectorFromString(@"_performMemoryWarning");
    UIApplication *app = UIApplication.sharedApplication;
    if ([app respondsToSelector:warn]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [app performSelector:warn];
#pragma clang diagnostic pop
    } else {
        [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidReceiveMemoryWarningNotification object:app];
    }
}

/// SwiftUI only builds its accessibility elements while "app accessibility" is on in the simulator. Xcode's tools
/// usually leave it on, but a fresh simulator, or one where something turned it off, has it off: `screen` would
/// list no elements and `tap` would find nothing. The same switch UI tests flip, from the same private function.
// ponytail: it is a setting of the whole simulator and stays on afterwards; that is what running a UI test leaves too.
static void SMCEnableAccessibility(void) {
    void *library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY);
    Boolean (*enabled)(void) = library ? dlsym(library, "_AXSApplicationAccessibilityEnabled") : NULL;
    void (*enable)(Boolean) = library ? dlsym(library, "_AXSApplicationAccessibilitySetEnabled") : NULL;
    if (enable && !(enabled && enabled())) enable(true);
}

static void SMCPoll(void) {
    // Slow animations: while the file exists, every window runs at a fifth of the speed.
    static BOOL slowed;
    BOOL slow = SMCFresh(kSlow);
    if (slow || slowed) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) window.layer.speed = slow ? 0.2 : 1;
        }
        slowed = slow;
    }

    SMCInspectionMode(SMCFresh(kInspect)
                      && UIApplication.sharedApplication.applicationState == UIApplicationStateActive);

    gShowingTouches = SMCFresh(kTouches);
    SMCRecordMode(SMCFresh(kRecord));

    static NSString *seen;
    struct stat info; // this runs on the main thread four times a second: never read a file that is not a short command
    BOOL sane = SMCOwnFile(kCommand.fileSystemRepresentation, &info) && info.st_size <= 32768; // room for typed text or a defaults value
    NSString *content = sane ? [NSString stringWithContentsOfFile:kCommand encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!content.length || [content isEqualToString:seen]) return;
    // Not marked as seen while in the background: the app may come to the front in time to obey.
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    seen = content;
    NSArray<NSString *> *parts = [content componentsSeparatedByString:@" "];
    if (parts.count < 2) return;
    // The id is the Mac's clock in milliseconds, and the Mac waits three seconds: anything older (left from before
    // launch, or from while the app was in the background) is stale and must not run now.
    if (fabs(NSDate.date.timeIntervalSince1970 - parts[0].doubleValue / 1000) > 4) return;
    NSString *command = [parts[1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([command isEqualToString:@"shake"]) SMCShake();
    else if ([command isEqualToString:@"memory"]) SMCMemoryWarning();
    else if ([command isEqualToString:@"screen"]) { if (!SMCGuarded(^{ SMCDescribe(parts[0]); })) return; } // unanswered: the Mac says so
    else if ([command isEqualToString:@"inspect"] && parts.count >= 4) {
        // Inspect a point without touching it (for the CLI): window coordinates, like those of "screen".
        UIWindow *window = SMCKeyWindow();
        if (window && !SMCGuarded(^{ SMCInspect(window, CGPointMake(parts[2].doubleValue, parts[3].doubleValue), parts[0]); })) return;
        // "quiet" (a flow noting what its tap will land on): no box, it would show in the flow's next screenshot.
        if (parts.count >= 5 && !gInspecting) [gOutline removeFromSuperview];
        else if (!gInspecting) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (!gInspecting) [gOutline removeFromSuperview];
        });
    }
    else {
        // "<id> <command> <JSON>": tap, type, swipe and the defaults editor.
        NSUInteger skip = parts[0].length + parts[1].length + 2;
        if (!SMCAgentCommand(command, skip <= content.length ? [content substringFromIndex:skip] : @"", parts[0])) return;
    }
    SMCWrite([parts[0] dataUsingEncoding:NSUTF8StringEncoding], kDone); // acknowledgement: the Mac knows someone obeyed
}

void SMCSwap(Class cls, SEL a, SEL b); // Camera.m

void SMCInspectorInstall(void) {
    SMCSwap(UIApplication.class, @selector(sendEvent:), @selector(smc_sendEvent:));
    SMCEnableAccessibility();
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), NSEC_PER_SEC / 4, NSEC_PER_SEC / 20);
    dispatch_source_set_event_handler(timer, ^{ SMCPoll(); });
    dispatch_resume(timer);
    static dispatch_source_t keep;
    keep = timer;
}
