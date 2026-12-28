// What the app did and what was done to it, for the Activity tab: the screens that came into view, taps, swipes and
// typing, and the app coming and going. One `event` line each in the session log (SessionLog.m), always on: this is
// what tells a request or a crash what led to it.
//
// What is kept of a touch is the name of what was touched. What is typed is never read: only that a field was typed in,
// or that a key of a number pad of the app's own was tapped.
#import "Flutter/Flutter.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

void SMCLogAppend(NSDictionary *entry); // SessionLog.m
NSString *SMCName(Class class); // Inspector.m
NSDictionary *SMCClassRef(Class class); // Inspector.m
NSArray *SMCOwnImages(void); // Inspector.m
void SMCElements(id object, UIWindow *window, NSMutableArray *list, NSInteger depth); // Inspector.m
NSString *SMCSwiftRootViewType(id object); // Reflect.swift
BOOL SMCIsOwn(const char *image); // Inspector.m
void SMCTargetAt(id object, UIWindow *window, CGPoint point, NSInteger depth, BOOL named, id __strong *best, CGFloat *area); // Recorder.m
NSInteger SMCIndexOf(UIWindow *window, NSString *identifier, NSString *label, id element); // Agent.m
void SMCRecordReturn(void); // Recorder.m
void SMCMemoryScreen(__unsafe_unretained UIViewController *controller, BOOL shown); // Memory.m

static NSString *SMCShort(NSString *text, NSUInteger limit) {
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return text.length > limit ? [[text substringToIndex:limit] stringByAppendingString:@"…"] : text;
}

/// Main thread only. Data, not sentences: the Mac puts the words, in the reader's language. `more` adds fields of a
/// kind (`id`, `x`, `y`, `secure`). Also Hangs.m.
void SMCNoteEventAt(NSString *kind, NSString *title, NSString *detail, NSDictionary *more, NSTimeInterval time) {
    static NSInteger count;
    if (++count > 5000) return; // ponytail: a run with more events than this keeps its first 5000; raise it if real runs hit it
    NSMutableDictionary *event = [@{@"kind": kind, @"title": SMCShort(title ?: @"", 200), @"detail": SMCShort(detail ?: @"", 300)} mutableCopy];
    [event addEntriesFromDictionary:more ?: @{}];
    SMCLogAppend(@{@"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"time": @(time), @"event": event});
}

static void SMCNoteEvent(NSString *kind, NSString *title, NSString *detail, NSDictionary *more) {
    SMCNoteEventAt(kind, title, detail, more, NSDate.date.timeIntervalSince1970);
}

#pragma mark - Screens

static UIWindow *SMCFrontWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        UIWindow *key = ((UIWindowScene *)scene).keyWindow;
        if (key) return key;
    }
    return nil;
}

/// The controller the user is looking at: what is presented wins, then the top of a stack, the chosen tab, and a
/// child that fills its parent (SwiftUI's navigation lives inside a hosting controller as a child).
static UIViewController *SMCFrontController(UIViewController *controller, NSInteger depth) {
    if (!controller || depth > 24) return controller;
    UIViewController *next = nil;
    UIViewController *presented = controller.presentedViewController;
    if (presented && !presented.isBeingDismissed) next = presented;
    else if ([controller isKindOfClass:UINavigationController.class]) next = ((UINavigationController *)controller).topViewController;
    else if ([controller isKindOfClass:UITabBarController.class]) next = ((UITabBarController *)controller).selectedViewController;
    else {
        CGSize whole = controller.viewIfLoaded.bounds.size;
        for (UIViewController *child in controller.childViewControllers.reverseObjectEnumerator) {
            UIView *view = child.viewIfLoaded;
            if (!view.window || view.hidden) continue;
            if (view.bounds.size.width * view.bounds.size.height >= whole.width * whole.height * 0.6) { next = child; break; }
        }
    }
    return next ? SMCFrontController(next, depth + 1) : controller;
}

/// What a person would call the screen, read off it. A SwiftUI screen has no title of its own and its controller is
/// a system class, so without this every screen of an app would be called "UIViewController".
///
/// `heading`: its accessibility heading, when it is at the top. `top`: failing that, the text of a navigation bar the
/// app draws itself: plain text at the top that is centred or sits next to a button at the leading edge (the back
/// arrow). Any other text up there is content (a score, the user's name: both were taken for titles, 2026-12-19).
/// `selected`: the chosen item of a bar at the bottom, the section the screen belongs to.
static NSDictionary *SMCScreenWords(UIView *view) {
    NSMutableDictionary *words = [NSMutableDictionary dictionary];
    UIWindow *window = [view isKindOfClass:UIWindow.class] ? (UIWindow *)view : view.window;
    if (!window) return words;
    NSMutableArray *elements = [NSMutableArray array];
    SMCElements(view, window, elements, 0);
    CGSize whole = window.bounds.size;
    // ponytail: "the top" is the first 180 points of the window and "the bottom" its last quarter; an app that draws
    // its title or its tabs elsewhere is not read.
    CGFloat near = 180, textY = near, headerY = CGFLOAT_MAX, selectedY = whole.height * 0.75;
    NSString *text, *header;
    NSMutableArray *leading = [NSMutableArray array]; // rows that have a button at the leading edge, by their middle
    NSMutableArray *texts = [NSMutableArray array];
    for (NSDictionary *element in elements) {
        NSString *label = [element[@"label"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *traits = element[@"traits"];
        double x = 0, y = 0, w = 0, h = 0;
        if (sscanf([element[@"frame"] UTF8String], "%lf,%lf %lf×%lf", &x, &y, &w, &h) != 4 || ![element[@"accessible"] boolValue]) continue;
        BOOL pressable = [traits containsString:@"button"] || [traits containsString:@"image"] || [traits containsString:@"link"];
        // A button, not an image: a picture at the leading edge is as often an avatar next to the user's name.
        if ([traits containsString:@"button"] && y >= 0 && y < near && x < 80 && w < 90) [leading addObject:@(y + h / 2)];
        if (label.length < 2 || label.length > 60) continue;
        if ([traits containsString:@"selected"] && y > selectedY) { selectedY = y; words[@"selected"] = label; }
        if (y < 0) continue; // scrolled out
        if ([traits containsString:@"header"]) {
            if (y < headerY) { headerY = y; header = label; }
        } else if ([traits containsString:@"text"] && !pressable && y < near) {
            [texts addObject:@[label, @(x), @(y), @(w), @(h)]];
        }
    }
    for (NSArray *each in texts) {
        double x = [each[1] doubleValue], y = [each[2] doubleValue], w = [each[3] doubleValue], h = [each[4] doubleValue];
        BOOL centred = fabs(x + w / 2 - whole.width / 2) < whole.width * 0.12;
        BOOL besideBack = NO;
        for (NSNumber *row in leading) if (fabs(row.doubleValue - (y + h / 2)) < 16) besideBack = YES;
        if ((centred || besideBack) && y < textY) { textY = y; text = each[0]; }
    }
    if (header && headerY < near) words[@"heading"] = header;
    else if (text) words[@"top"] = text;
    return words;
}

/// The words of the screen: from under its controller, and what is chosen in the bar at the bottom from the whole
/// window, where an app's own tab bar lives.
NSDictionary *SMCScreenSays(UIViewController *front, BOOL wholeWindow) { // also Inspector.m
    UIWindow *window = SMCFrontWindow();
    NSMutableDictionary *words = [SMCScreenWords(front.viewIfLoaded) mutableCopy];
    NSDictionary *all = SMCScreenWords(window);
    [words removeObjectForKey:@"selected"];
    if (all[@"selected"]) words[@"selected"] = all[@"selected"];
    if (wholeWindow && !words[@"heading"] && !words[@"top"]) {
        if (all[@"heading"]) words[@"heading"] = all[@"heading"];
        else if (all[@"top"]) words[@"top"] = all[@"top"];
    }
    return words;
}

/// The first hosting view under a view that is not a cell of a list: where a plain controller keeps its SwiftUI content.
static UIView *SMCHostingView(UIView *view, NSInteger depth) {
    if (depth > 6) return nil;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"HostingView"] && ![name containsString:@"Cell"]) return view;
    for (UIView *child in view.subviews) {
        UIView *found = SMCHostingView(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

/// The app's SwiftUI view the controller shows, as the name of its type; "" for a UIKit screen.
NSString *SMCRootViewType(UIViewController *front) { // also Memory.m
    for (Class each = front.class; each; each = class_getSuperclass(each))
        if ([NSStringFromClass(each) containsString:@"HostingController"]) return SMCSwiftRootViewType(front);
    // A plain system controller that only holds SwiftUI content. Not a controller of the app: that one is the screen,
    // and a piece of SwiftUI inside it is not.
    if ([SMCClassRef(front.class)[@"own"] boolValue] || !front.viewIfLoaded) return @"";
    UIView *hosting = SMCHostingView(front.viewIfLoaded, 0);
    return hosting ? SMCSwiftRootViewType(hosting) : @"";
}

static void SMCCheckScreen(void) {
    static NSString *last;
    @try { // an app's own controller code runs under these getters
        UIViewController *front = SMCFrontController(SMCFrontWindow().rootViewController, 0);
        if (!front) return;
        NSString *title = front.navigationItem.title.length ? front.navigationItem.title : front.title ?: @"";
        // Every screen of a Flutter app is this one controller: what it says at the top is what tells them apart.
        if (!title.length && SMCIsFlutter() && [front isKindOfClass:NSClassFromString(@"FlutterViewController")]) {
            NSDictionary *says = SMCScreenSays(front, NO);
            title = says[@"heading"] ?: says[@"top"] ?: @"";
            // Halfway through a transition, or a screen with no title of its own. In Flutter the first is also waited
            // for: its view is there well before what it draws.
            static CFAbsoluteTime first;
            if (!first) first = CFAbsoluteTimeGetCurrent();
            if (!title.length && (last || CFAbsoluteTimeGetCurrent() - first < 5)) return;
        }
        NSString *name = SMCName(front.class);
        // The same controller under another title is another screen to whoever is looking (SwiftUI reuses controllers).
        NSString *identity = [NSString stringWithFormat:@"%p|%@", front, title];
        if ([identity isEqualToString:last]) return;
        last = identity;
        // Where it is in the code: the controller and the ones it sits in, outwards, each as a reference the Mac can
        // turn into a file. The app's binaries go once, with the first screen: at launch not all are loaded yet.
        NSMutableArray *refs = [NSMutableArray array];
        // First of all the SwiftUI view itself, when there is one: its type carries the app's own view, which the
        // controller's class (`…HostingController<AnyView>`) does not.
        NSString *shown = SMCRootViewType(front);
        NSArray *parts = [shown componentsSeparatedByString:@"\n"]; // the type, and the binary it is declared in
        // @YES/@NO and not @(…): a number would reach the Mac as 1, which is not a JSON boolean.
        BOOL own = parts.count > 1 && [parts[1] length] && SMCIsOwn([parts[1] UTF8String]);
        if ([parts[0] length]) [refs addObject:@{@"name": parts[0], @"own": own ? @YES : @NO}];
        for (UIViewController *each = front; each && refs.count < 7; each = each.parentViewController ?: each.presentingViewController) {
            [refs addObject:SMCClassRef(each.class)];
        }
        static BOOL sentImages;
        NSMutableDictionary *more = [@{@"refs": refs} mutableCopy];
        if (!sentImages) { sentImages = YES; more[@"images"] = SMCOwnImages(); }
        NSDictionary *words = SMCScreenSays(front, NO);
        [more addEntriesFromDictionary:words];
        if (SMCIsFlutter()) {
            NSTimeInterval now = NSDate.date.timeIntervalSince1970;
            SMCFlutterCode(title, nil, ^(NSDictionary *screen, NSArray *widgets) {
                if (screen) more[@"refs"] = [@[screen] arrayByAddingObjectsFromArray:refs];
                SMCNoteEventAt(@"screen", title, screen[@"name"] ?: name, more, now);
            });
            return;
        }
        if (title.length || more[@"heading"] || more[@"top"]) { SMCNoteEvent(@"screen", title, name, more); return; }
        // Nothing to call it by yet: a screen that loads its content draws its title a moment later. One more look,
        // and the event keeps the time the screen appeared at, which is what orders it among the requests it made.
        NSTimeInterval appeared = NSDate.date.timeIntervalSince1970;
        __weak UIViewController *weak = front;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // Still nothing under the controller (its content can live in a sibling view): the transition is over
            // by now, so what the window shows is this screen.
            // Not under something presented: there the window still holds the screen behind it, with its own title.
            @try {
                BOOL covered = SMCFrontWindow().rootViewController.presentedViewController != nil;
                [more addEntriesFromDictionary:SMCScreenSays(weak, !covered)];
            } @catch (NSException *exception) {}
            SMCNoteEventAt(@"screen", title, name, more, appeared);
        });
    } @catch (NSException *exception) {}
}

/// Many controllers appear and disappear in one transition: one look once it has settled.
void SMCScreenMayHaveChanged(void) { // also Flutter.m
    static BOOL pending;
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        pending = NO;
        SMCCheckScreen();
    });
}

// The original implementations are kept and called directly. Exchanging two methods of a category looped forever
// with the override UIKit's accessibility installs on the same method later (seen opening an image picker, 2026-12-19).
static void (*gDidAppear)(__unsafe_unretained id, SEL, BOOL);
static void (*gDidDisappear)(__unsafe_unretained id, SEL, BOOL);
static void SMCDidAppear(__unsafe_unretained id self, SEL _cmd, BOOL animated) {
    gDidAppear(self, _cmd, animated);
    SMCMemoryScreen(self, YES);
    SMCScreenMayHaveChanged();
}
static void SMCDidDisappear(__unsafe_unretained id self, SEL _cmd, BOOL animated) { // a sheet that closes: what was under it never "appears" again
    gDidDisappear(self, _cmd, animated);
    SMCMemoryScreen(self, NO);
    SMCScreenMayHaveChanged();
}

#pragma mark - Touches

static BOOL SMCIsTypingWindow(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return [name containsString:@"Keyboard"] || [name containsString:@"TextEffects"];
}

/// Whether a tap is on a key of a number pad the app draws itself ("1", or "2, ABC" as on a phone): there each tap is
/// what is being typed, a PIN above all.
// ponytail: known by its look, so the day "5" of a calendar counts too, and a key drawn as a picture with no label and
// no telling identifier does not.
static BOOL SMCIsNumberKey(NSString *label, NSString *identifier) {
    label = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (label.length) return [label rangeOfString:@"^\\d([\\s,]*[A-Z]([\\s,]*[A-Z]){1,3})?$" options:NSRegularExpressionSearch].location != NSNotFound;
    return identifier.length && [identifier rangeOfString:@"(key|digit|num|number|pin|tecla|numero)[._-]?\\d$"
                                                  options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound;
}

/// Called for every touch event of the app, before it is delivered. Nothing is looked up until a finger comes up,
/// and then little: a walk for the element under it, one for the named control it may be part of, and one to see
/// whether it is the first with its name (a flow can be written from these taps afterwards, and it has to tap the
/// same one).
void SMCActivityEvent(UIEvent *event) {
    static NSMapTable<UITouch *, NSValue *> *down;
    if (!down) down = [NSMapTable weakToStrongObjectsMapTable];
    @try { // an app's accessibility code can throw; noting a tap must never take the app down
    for (UITouch *touch in event.allTouches) {
        UIWindow *window = touch.window;
        if (touch.phase == UITouchPhaseBegan) {
            if (window && !SMCIsTypingWindow(window)) [down setObject:[NSValue valueWithCGPoint:[touch locationInView:window]] forKey:touch];
        } else if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
            NSValue *began = [down objectForKey:touch];
            if (!began) continue;
            [down removeObjectForKey:touch];
            CGPoint start = began.CGPointValue, end = window ? [touch locationInView:window] : start;
            CGFloat dx = end.x - start.x, dy = end.y - start.y;
            NSDictionary *where = @{@"x": @(round(start.x)), @"y": @(round(start.y))};
            if (hypot(dx, dy) >= 12) {
                SMCNoteEvent(@"swipe", fabs(dy) >= fabs(dx) ? (dy < 0 ? @"up" : @"down") : (dx < 0 ? @"left" : @"right"), nil, where);
                continue;
            }
            if (!window) continue;
            id element = nil;
            CGFloat area = CGFLOAT_MAX;
            SMCTargetAt(window, window, start, 0, NO, &element, &area);
            // The label is what the person saw; the identifier is what the code calls it. Of something text is typed
            // into, the label is not taken: UIKit may answer with what the field holds.
            // Flutter keeps the two apart: the name in the label, the contents in the value.
            BOOL input = [element conformsToProtocol:@protocol(UITextInput)] && ![element isKindOfClass:NSClassFromString(@"SemanticsObject")];
            NSString *label = !input && [element isAccessibilityElement] ? [element accessibilityLabel] : nil;
            NSString *identifier = [element respondsToSelector:@selector(accessibilityIdentifier)] ? [element accessibilityIdentifier] : nil;
            // No identifier: often a part of a named control (the text of a button, the inside of a text field). The
            // control's identifier is taken, unless it is so much bigger that it is a container (same rule as the
            // recorder: an identifier outlives a label). The label stays the one of what was under the finger.
            if (!identifier.length) {
                id named = nil;
                CGFloat namedArea = CGFLOAT_MAX;
                SMCTargetAt(window, window, start, 0, YES, &named, &namedArea);
                if (named && namedArea <= area * 6) { element = named; identifier = [named accessibilityIdentifier]; }
            }
            // Only that a number key was tapped: not which, nor where, which would say it as well.
            if (SMCIsNumberKey(label, identifier)) { SMCNoteEvent(@"tap", @"", nil, @{@"digit": @YES}); continue; }
            NSMutableDictionary *more = [where mutableCopy];
            if (identifier.length) more[@"id"] = SMCShort(identifier, 120);
            // Which one, when others with the same name come before it; and when its name would not find it at all,
            // that is said, so that nothing written from this tap looks it up by name and lands on another.
            if (identifier.length || label.length) {
                NSInteger index = SMCIndexOf(window, identifier, label, element);
                if (index > 0) more[@"index"] = @(index);
                if (index < 0) more[@"unnamed"] = @YES;
            }
            // The label as sent is not the one to look an element up by when it was shortened or had line breaks.
            // (Asked of nil, the range comes back as zeros, which is not "not found".)
            if (label.length > 80 || (label.length && [label rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound)) more[@"cut"] = @YES;
            SMCNoteEvent(@"tap", SMCShort(label ?: @"", 80), nil, more);
        }
    }
    } @catch (NSException *exception) {}
}

#pragma mark - Typing and the app's state

static __weak id gTypedIn; // the field last noted, so that typing in it is one event

/// `typing` or `return`, with the field's identifier or its placeholder and nothing else: the accessibility label of
/// a field can be its contents.
void SMCNoteTyping(NSString *kind, NSString *name, BOOL secret, id field) { // for a field of Flutter's
    if ([kind isEqual:@"typing"]) gTypedIn = field;
    SMCNoteEvent(kind, name, nil, @{@"id": @"", @"secure": secret ? @YES : @NO});
}

static void SMCNoteField(NSString *kind, id field) {
    NSString *identifier = [field respondsToSelector:@selector(accessibilityIdentifier)] ? [field accessibilityIdentifier] : nil;
    NSString *placeholder = [field respondsToSelector:@selector(placeholder)] ? [field placeholder] : nil;
    BOOL secret = [field respondsToSelector:@selector(isSecureTextEntry)] && [field isSecureTextEntry];
    SMCNoteEvent(kind, placeholder, nil, @{@"id": SMCShort(identifier ?: @"", 120), @"secure": @(secret)});
}

@interface SMCEvents : NSObject
@end

@implementation SMCEvents
/// That a field is being typed in, once per field. Its text is never read, secure or not.
+ (void)typed:(NSNotification *)note {
    id field = note.object;
    if (!field || field == gTypedIn) return;
    gTypedIn = field;
    @try {
        SMCNoteField(@"typing", field);
    } @catch (NSException *exception) {}
}
@end

// The keyboard asks a one-line field whether each piece of text goes in, and the return key is a line break that never
// does. There is no public notice of it: a target for `editingDidEndOnExit` would itself make the field give up the
// keyboard, and the delegate is the app's. So the question is watched, and answered by UIKit as always.
static BOOL (*gShouldInsert)(__unsafe_unretained id, SEL, id, __unsafe_unretained NSString *, BOOL);
static BOOL SMCShouldInsert(__unsafe_unretained UITextField *field, SEL selector, id input, __unsafe_unretained NSString *text, BOOL marked) {
    @try {
        // With marked text, return only accepts what an input method proposes.
        if ([text isKindOfClass:NSString.class] && [text isEqualToString:@"\n"] && !marked && !field.markedTextRange) {
            SMCNoteField(@"return", field);
            gTypedIn = nil; // typing in it again is another event
            SMCRecordReturn();
        }
    } @catch (NSException *exception) {}
    return gShouldInsert(field, selector, input, text, marked);
}

void SMCEventsInstall(void) {
    SMCNoteEvent(@"launch", nil, nil, nil);
    Method appear = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
    Method disappear = class_getInstanceMethod(UIViewController.class, @selector(viewDidDisappear:));
    if (appear && disappear) {
        gDidAppear = (void (*)(__unsafe_unretained id, SEL, BOOL))method_setImplementation(appear, (IMP)SMCDidAppear);
        gDidDisappear = (void (*)(__unsafe_unretained id, SEL, BOOL))method_setImplementation(disappear, (IMP)SMCDidDisappear);
    }
    // Private, so only if it is still what it was: the return key goes unnoticed otherwise, and nothing else changes.
    Method insert = class_getInstanceMethod(UITextField.class, NSSelectorFromString(@"keyboardInput:shouldInsertText:isMarkedText:"));
    if (insert && method_getNumberOfArguments(insert) == 5)
        gShouldInsert = (BOOL (*)(__unsafe_unretained id, SEL, id, __unsafe_unretained NSString *, BOOL))method_setImplementation(insert, (IMP)SMCShouldInsert);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSDictionary<NSNotificationName, NSString *> *states = @{
        UIApplicationDidBecomeActiveNotification: @"active", UIApplicationWillResignActiveNotification: @"inactive",
        UIApplicationDidEnterBackgroundNotification: @"background", UIApplicationWillEnterForegroundNotification: @"foreground",
        UIApplicationDidReceiveMemoryWarningNotification: @"memory", UIApplicationWillTerminateNotification: @"terminate",
    };
    for (NSNotificationName name in states) {
        NSString *kind = states[name];
        [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            SMCNoteEvent(kind, nil, nil, nil);
            if ([kind isEqual:@"active"]) SMCScreenMayHaveChanged();
        }];
    }
    [center addObserver:SMCEvents.class selector:@selector(typed:) name:UITextFieldTextDidChangeNotification object:nil];
    [center addObserver:SMCEvents.class selector:@selector(typed:) name:UITextViewTextDidChangeNotification object:nil];
}
