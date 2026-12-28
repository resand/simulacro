// Records what the user does in the app as the steps of a flow: each tap by the name of what was tapped,
// each scroll by its direction, each text entry by its final value. While /tmp/simulacro-record exists (and
// Simulacro keeps touching it), the steps are kept in /tmp/simulacro-recording.json.
// The touches still reach the app: this only watches.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kRecording = @"/tmp/simulacro-recording.json";

// Inspector.m, Agent.m
void SMCWriteJSON(id object, NSString *path); // Inspector.m: never raises
void SMCElementAt(id object, UIWindow *window, CGPoint point, NSInteger depth, id __strong *best, CGFloat *area);
NSArray *SMCChildren(id object); // Inspector.m
NSInteger SMCIndexOf(UIWindow *window, NSString *identifier, NSString *label, id element); // Agent.m

static BOOL gRecording;
static NSMutableArray<NSMutableDictionary *> *gSteps;
static __weak id gTyping; // the field the last step is typing into: more typing there updates that step

static void SMCSaveSteps(void) {
    SMCWriteJSON(gSteps ?: @[], kRecording);
}

/// The keyboard and the text selection handles live in windows of their own: touches there are typing, not steps.
static BOOL SMCIsSystemWindow(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return [name containsString:@"Keyboard"] || [name containsString:@"TextEffects"];
}

/// The smallest thing a tap can be aimed at that contains the point: an accessibility element or a control,
/// with an identifier when `named`. A bare container that only carries an identifier does not count: UIKit names
/// its bars itself ("Toolbar"), and a step that taps a bar does nothing (seen in a recording of a real app).
void SMCTargetAt(id object, UIWindow *window, CGPoint point, NSInteger depth, BOOL named, id __strong *best, CGFloat *area) { // also Events.m
    if (depth > 60) return;
    NSString *identifier = [object respondsToSelector:@selector(accessibilityIdentifier)] ? [object accessibilityIdentifier] : nil;
    if (([object isAccessibilityElement] || [object isKindOfClass:UIControl.class]) && (!named || identifier.length)) {
        CGRect frame = [object isKindOfClass:UIView.class] ? [(UIView *)object convertRect:((UIView *)object).bounds toView:nil]
                                                           : [window convertRect:[object accessibilityFrame] fromWindow:nil];
        CGFloat size = frame.size.width * frame.size.height;
        if (CGRectContainsPoint(frame, point) && size > 0 && size < *area) { *best = object; *area = size; }
    }
    NSArray *elements = SMCChildren(object);
    if (elements.count) {
        for (id child in elements) if (child != object) SMCTargetAt(child, window, point, depth + 1, named, best, area);
    } else if ([object isKindOfClass:UIView.class]) {
        for (UIView *child in ((UIView *)object).subviews) if (!child.hidden && child.alpha > 0.01) SMCTargetAt(child, window, point, depth + 1, named, best, area);
    }
}

/// What is under a point, as a step would name it: identifier first, then label, and how many earlier elements
/// carry the same name (so the step can say which one).
static NSMutableDictionary *SMCTapStep(UIWindow *window, CGPoint point) {
    id element = nil;
    CGFloat area = CGFLOAT_MAX;
    SMCTargetAt(window, window, point, 0, NO, &element, &area);
    NSString *identifier = [element respondsToSelector:@selector(accessibilityIdentifier)] ? [element accessibilityIdentifier] : nil;
    if (!identifier.length) {
        // The smallest thing under the finger is often an unnamed part of a named control (seen with TestApp: the
        // placeholder inside a text field). An identifier outlives a label, so the named control is taken instead,
        // unless it is so much bigger that it is a container and not the thing tapped.
        id named = nil;
        CGFloat namedArea = CGFLOAT_MAX;
        SMCTargetAt(window, window, point, 0, YES, &named, &namedArea);
        if (named && namedArea <= area * 6) { element = named; identifier = [named accessibilityIdentifier]; }
    }
    NSString *label = [element isAccessibilityElement] ? [element accessibilityLabel] : nil;
    // The label of a field can be what it holds, which is not a name to find it by (and may be private).
    if ([element conformsToProtocol:@protocol(UITextInput)] && [element respondsToSelector:@selector(text)]
        && !([element respondsToSelector:@selector(isSecureTextEntry)] && [element isSecureTextEntry])
        && [[element text] length] && [label containsString:[element text]]) label = nil;
    NSMutableDictionary *step = [@{@"do": @"tap", @"x": @(round(point.x)), @"y": @(round(point.y)),
                                   @"id": identifier ?: @"", @"label": label ?: @""} mutableCopy];
    if (!identifier.length && !label.length) return step;
    NSInteger index = SMCIndexOf(window, identifier, label, element);
    if (index > 0) step[@"index"] = @(index);
    // Its name would not find it again (a step without an index taps the first with that name): by position.
    if (index < 0) { step[@"id"] = @""; step[@"label"] = @""; }
    return step;
}

/// One finger, from where it went down to where it came up. `described` is what was under it when it went down:
/// by the time it comes up the screen may already be another.
void SMCRecordTouch(UIWindow *window, CGPoint start, CGPoint end, NSMutableDictionary *described, double held, NSUInteger count) {
    if (!gRecording) return;
    CGFloat dx = end.x - start.x, dy = end.y - start.y;
    NSMutableDictionary *step = described ?: SMCTapStep(window, start);
    if (hypot(dx, dy) >= 12) {
        // The finger went up the screen: the content scrolls up, which is what `swipe up` does.
        NSString *direction = fabs(dy) >= fabs(dx) ? (dy < 0 ? @"up" : @"down") : (dx < 0 ? @"left" : @"right");
        step = [@{@"do": @"swipe", @"direction": direction, @"x": @(round(start.x)), @"y": @(round(start.y))} mutableCopy];
    } else if (held >= 0.5) { // what UIKit takes for a long press
        step[@"hold"] = @(round(held * 10) / 10);
    } else if (count == 2 && gSteps.count) {
        // The second tap of two in a row on the same thing: one step. On a button it presses twice, as was done.
        NSMutableDictionary *last = gSteps.lastObject;
        BOOL same = [last[@"do"] isEqual:@"tap"] && !last[@"hold"] && [last[@"id"] isEqual:step[@"id"]] && [last[@"label"] isEqual:step[@"label"]]
            && hypot([last[@"x"] doubleValue] - start.x, [last[@"y"] doubleValue] - start.y) < 40;
        if (same) { last[@"double"] = @YES; SMCSaveSteps(); return; }
    }
    if (gSteps.count >= 500) return; // ponytail: a flow that long is a recording left on by mistake
    [gSteps addObject:step];
    gTyping = nil;
    SMCSaveSteps();
}

void SMCRecordEvent(UIEvent *event) {
    if (!gRecording) return; // this runs inside every touch of the app: nothing is looked at unless asked to
    static NSMapTable<UITouch *, NSDictionary *> *down;
    if (!down) down = [NSMapTable weakToStrongObjectsMapTable];
    @try { // an app's accessibility code can throw; a recorder must never take the app down
    for (UITouch *touch in event.allTouches) {
        UIWindow *window = touch.window;
        if (touch.phase == UITouchPhaseBegan && window && !SMCIsSystemWindow(window)) {
            CGPoint point = [touch locationInView:window];
            [down setObject:@{@"point": [NSValue valueWithCGPoint:point], @"step": SMCTapStep(window, point), @"time": @(touch.timestamp)} forKey:touch];
        } else if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
            NSDictionary *began = [down objectForKey:touch];
            if (!began) continue;
            [down removeObjectForKey:touch];
            CGPoint start = [began[@"point"] CGPointValue];
            SMCRecordTouch(window, start, window ? [touch locationInView:window] : start, began[@"step"],
                           touch.timestamp - [began[@"time"] doubleValue], touch.tapCount);
        }
    }
    } @catch (NSException *exception) {}
}

static char kSecretField;
/// A saved text the person keeps as a secret was typed there: from now on, a password for this field too.
void SMCMarkSecret(id field) { objc_setAssociatedObject(field, &kSecretField, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
BOOL gTypingSecret; // while one is being typed

/// Whether a field takes a password, also after its "show" button: a field once hidden stays secret, and so does one
/// the app declares as a password.
BOOL SMCIsSecret(id field) {
    if (objc_getAssociatedObject(field, &kSecretField)) return YES;
    UITextContentType type = [field respondsToSelector:@selector(textContentType)] ? [field textContentType] : nil;
    BOOL secret = ([field respondsToSelector:@selector(isSecureTextEntry)] && [field isSecureTextEntry])
        || (type && [@[UITextContentTypePassword, UITextContentTypeNewPassword, UITextContentTypeOneTimeCode] containsObject:type]);
    if (secret) SMCMarkSecret(field);
    return secret;
}

/// Marks a field that shows what a hidden one held. SwiftUI swaps a SecureField for a TextField, which is another
/// object: right after a password, a field whose first change already brings several characters is taken for that.
// ponytail: also hides what is pasted or autofilled in the field after a password, and does not see a password typed
// in the clear from the start in a field that says nothing about it.
static BOOL SMCRevealsSecret(NSString *text) {
    if (text.length < 2) return NO;
    for (NSDictionary *step in gSteps.reverseObjectEnumerator)
        if ([step[@"do"] isEqual:@"type"]) return [step[@"secret"] boolValue];
    return NO;
}

@interface SMCRecorder : NSObject
@end

@implementation SMCRecorder
/// The text of a field after each change. A password never leaves the app: the step only says one goes there.
+ (void)changed:(NSNotification *)note {
    if (!gRecording) return;
    @try { [self field:note.object secret:SMCIsSecret(note.object)]; } @catch (NSException *exception) {}
}
+ (void)field:(id)field secret:(BOOL)secret {
    @try {
    if (gTypingSecret) secret = YES;
    BOOL same = gTyping == field && [gSteps.lastObject[@"do"] isEqual:@"type"];
    NSString *text = secret ? @"" : ([field respondsToSelector:@selector(text)] ? [field text] : nil) ?: @"";
    if (text.length > 4000) text = [text substringToIndex:4000];
    if (same && [gSteps.lastObject[@"secret"] boolValue]) secret = YES;
    if (!same && !secret && SMCRevealsSecret(text)) secret = YES;
    if (secret) text = @"";
    if (same) {
        gSteps.lastObject[@"text"] = text;
        gSteps.lastObject[@"secret"] = @(secret);
    } else {
        if (gSteps.count >= 500) return;
        [gSteps addObject:[@{@"do": @"type", @"text": text, @"secret": @(secret)} mutableCopy]];
        gTyping = field;
    }
    SMCSaveSteps();
    } @catch (NSException *exception) {}
}
@end

/// For a field that is no UITextField and posts no notification (Flutter's).
void SMCRecordTyping(id field, BOOL secret) {
    if (!gRecording) return;
    [SMCRecorder field:field secret:secret];
}

/// The return key in a one-line field (seen by Events.m, which watches it for the Activity tab too). In a text view
/// it is a line break, which is already part of the text. What is typed next is another step: an app that clears the
/// field on return would otherwise lose what was typed before it.
void SMCRecordReturn(void) {
    if (!gRecording || gSteps.count >= 500) return;
    [gSteps addObject:[@{@"do": @"return"} mutableCopy]];
    gTyping = nil;
    SMCSaveSteps();
}

void SMCRecordMode(BOOL on) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:SMCRecorder.class selector:@selector(changed:) name:UITextFieldTextDidChangeNotification object:nil];
        [center addObserver:SMCRecorder.class selector:@selector(changed:) name:UITextViewTextDidChangeNotification object:nil];
    });
    if (on && !gRecording) {
        gSteps = [NSMutableArray array];
        gTyping = nil;
        gRecording = YES;
        SMCSaveSteps();
    }
    gRecording = on;
}

/// For checking the recorder without a finger: `record-touch {"x":..,"y":..,"x2":..,"y2":..}` notes the step a
/// touch there would have left. It does not touch anything.
NSDictionary *SMCRecordProbe(NSDictionary *query, UIWindow *window) {
    if (!gRecording) return @{@"ok": @NO, @"error": @"Not recording."};
    CGPoint start = CGPointMake([query[@"x"] doubleValue], [query[@"y"] doubleValue]);
    CGPoint end = query[@"x2"] ? CGPointMake([query[@"x2"] doubleValue], [query[@"y2"] doubleValue]) : start;
    SMCRecordTouch(window, start, end, nil, [query[@"held"] doubleValue], 1);
    return @{@"ok": @YES, @"steps": @(gSteps.count)};
}
