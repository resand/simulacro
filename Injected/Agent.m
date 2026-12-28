// Simulacro: acting on the connected app from the Mac — tap, type, scroll, read and edit its user defaults,
// and dots that show where the screen is touched (so they appear in a recording).
//
// Everything goes through public API from inside the app: a tap activates the control or the accessibility
// element, as VoiceOver would. What only answers to a finger gets a real touch (Touch.m).

#import "Flutter/Flutter.h"
#import <UIKit/UIKit.h>
#import <sys/stat.h>

static NSString *const kResult = @"/tmp/simulacro-result.json";
static NSString *const kDone = @"/tmp/simulacro-done"; // as in Inspector.m, for an answer that comes later
static NSString *const kDefaults = @"/tmp/simulacro-defaults.json";

// Inspector.m
NSArray<UIWindow *> *SMCWindows(void);
UIWindow *SMCKeyWindow(void);
void SMCWrite(NSData *data, NSString *path);
void SMCWriteJSON(id object, NSString *path); // Inspector.m: never raises
void SMCElementAt(id object, UIWindow *window, CGPoint point, NSInteger depth, id __strong *best, CGFloat *area);
NSString *SMCName(Class class);
NSArray *SMCChildren(id object); // Inspector.m

BOOL SMCTouchTap(UIWindow *window, CGPoint point, double hold, NSInteger times); // Touch.m
NSDictionary *SMCRuntime(void); // Runtime.m

static CGRect SMCFrame(id object, UIWindow *window) {
    return [object isKindOfClass:UIView.class] ? [(UIView *)object convertRect:((UIView *)object).bounds toView:nil]
                                               : [window convertRect:[object accessibilityFrame] fromWindow:nil];
}

/// What a tap is looked up by: the identifier when one is given, the label otherwise.
static BOOL SMCIsMatch(id object, NSString *identifier, NSString *label) {
    NSString *own = [object respondsToSelector:@selector(accessibilityIdentifier)] ? [object accessibilityIdentifier] : nil;
    return identifier.length ? [own isEqualToString:identifier]
                             : ([object isAccessibilityElement] && [object accessibilityLabel].length // nil would compare as equal
                                && [[object accessibilityLabel] caseInsensitiveCompare:label] == NSOrderedSame);
}

/// First element whose identifier or label is the wanted one (`index` skips earlier matches).
void SMCFind(id object, NSString *identifier, NSString *label, NSInteger depth, NSInteger *skip, id __strong *found) {
    if (*found || depth > 60) return;
    if (SMCIsMatch(object, identifier, label) && (*skip)-- <= 0) { *found = object; return; }
    NSArray *elements = SMCChildren(object);
    if (elements.count) {
        for (id child in elements) if (child != object) SMCFind(child, identifier, label, depth + 1, skip, found);
    } else if ([object isKindOfClass:UIView.class]) {
        for (UIView *child in ((UIView *)object).subviews) if (!child.hidden && child.alpha > 0.01) SMCFind(child, identifier, label, depth + 1, skip, found);
    }
}

/// The same walk as `SMCFind`, counting the matches that come before `element`.
static void SMCCountBefore(id object, NSString *identifier, NSString *label, NSInteger depth, id element, NSInteger *count, BOOL *reached) {
    if (*reached || depth > 60) return;
    if (SMCIsMatch(object, identifier, label)) {
        if (object == element) { *reached = YES; return; }
        (*count)++;
    }
    NSArray *elements = SMCChildren(object);
    if (elements.count) {
        for (id child in elements) if (child != object) SMCCountBefore(child, identifier, label, depth + 1, element, count, reached);
    } else if ([object isKindOfClass:UIView.class]) {
        for (UIView *child in ((UIView *)object).subviews) if (!child.hidden && child.alpha > 0.01) SMCCountBefore(child, identifier, label, depth + 1, element, count, reached);
    }
}

/// Which `--index` a tap needs to land on `element` when looked up by that identifier (or, with none, that label):
/// 0 for the first. -1 when a lookup by that name would never reach it, so only its point finds it again.
/// One walk of the window, whatever the answer. Used by the recorder and by the events of a session.
NSInteger SMCIndexOf(UIWindow *window, NSString *identifier, NSString *label, id element) {
    if (!element || (!identifier.length && !label.length)) return -1;
    NSInteger count = 0;
    BOOL reached = NO;
    SMCCountBefore(window, identifier.length ? identifier : nil, label, 0, element, &count, &reached);
    return reached ? count : -1;
}

// MARK: Touch dots

static CALayer *SMCDot(UIWindow *window, CGPoint point) {
    CALayer *dot = [CALayer layer];
    dot.bounds = CGRectMake(0, 0, 44, 44);
    dot.cornerRadius = 22;
    dot.backgroundColor = [UIColor colorWithWhite:0.45 alpha:0.4].CGColor; // grey: shows on white and on black alike
    dot.borderColor = [UIColor colorWithWhite:1 alpha:0.9].CGColor;
    dot.borderWidth = 2;
    dot.shadowOpacity = 0.35;
    dot.shadowRadius = 4;
    dot.shadowOffset = CGSizeZero;
    dot.zPosition = FLT_MAX;
    dot.position = point;
    [window.layer addSublayer:dot];
    return dot;
}

static void SMCFade(CALayer *dot) {
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [dot removeFromSuperlayer]; }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.toValue = @0;
    fade.duration = 0.25;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    [dot addAnimation:fade forKey:@"fade"];
    [CATransaction commit];
}

/// Called for every touch event while the mode is on: one dot per finger, following it.
void SMCShowTouches(UIEvent *event) {
    static NSMapTable<UITouch *, CALayer *> *dots;
    if (!dots) dots = [NSMapTable weakToStrongObjectsMapTable];
    for (UITouch *touch in event.allTouches) {
        UIWindow *window = touch.window;
        CALayer *dot = [dots objectForKey:touch];
        if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled || !window) {
            if (dot) SMCFade(dot);
            [dots removeObjectForKey:touch];
            continue;
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (dot) dot.position = [touch locationInView:window];
        else [dots setObject:SMCDot(window, [touch locationInView:window]) forKey:touch];
        [CATransaction commit];
    }
}

// MARK: Tap, type, swipe

static UIResponder *SMCFirstResponder(UIView *view) {
    if (view.isFirstResponder) return view;
    for (UIView *child in view.subviews) {
        UIResponder *found = SMCFirstResponder(child);
        if (found) return found;
    }
    return nil;
}

static BOOL SMCIsTextInput(UIView *view) {
    return [view isKindOfClass:UITextField.class] || [view isKindOfClass:UITextView.class] || [view isKindOfClass:UISearchBar.class];
}

/// What a tap would do, without a touch. Returns how it was done, or nil if nothing could be activated.
static BOOL gDisabled; // the last thing SMCActivate looked at was a disabled control

static NSString *SMCActivate(id object, UIWindow *window, CGPoint point) {
    gDisabled = NO;
    UIView *view = [object isKindOfClass:UIView.class] ? object : [window hitTest:point withEvent:nil];
    for (UIView *candidate = view; candidate; candidate = candidate.superview) {
        if (SMCIsTextInput(candidate)) return [candidate becomeFirstResponder] ? @"focus" : nil;
        if (![candidate isKindOfClass:UIControl.class]) continue;
        UIControl *control = (UIControl *)candidate;
        if (!control.enabled) { gDisabled = YES; return nil; }
        if ([control isKindOfClass:UISwitch.class]) {
            [(UISwitch *)control setOn:!((UISwitch *)control).on animated:YES];
            [control sendActionsForControlEvents:UIControlEventValueChanged];
            return @"switch";
        }
        if (control.allControlEvents & (UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered)) {
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
            // A button runs its primary action on its own when it gets the first: sent too, it would run twice.
            if (![control isKindOfClass:UIButton.class]) [control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
            return @"control";
        }
        break; // a control with no tap action (SwiftUI wraps some): let accessibility try
    }
    if (object && [object accessibilityActivate]) return @"accessibility";
    return nil;
}

static NSDictionary *SMCTap(NSDictionary *query) {
    NSString *identifier = [query[@"id"] isKindOfClass:NSString.class] ? query[@"id"] : nil;
    NSString *label = [query[@"label"] isKindOfClass:NSString.class] ? query[@"label"] : nil;
    id target = nil;
    UIWindow *home = nil;
    CGPoint point = CGPointZero;
    if (identifier.length || label.length) {
        for (UIWindow *window in SMCWindows().reverseObjectEnumerator) { // topmost first: a sheet covers what is below
            NSInteger skip = [query[@"index"] respondsToSelector:@selector(integerValue)] ? [query[@"index"] integerValue] : 0;
            SMCFind(window, identifier, label, 0, &skip, &target);
            if (target) { home = window; break; }
        }
        if (!target) return @{@"ok": @NO, @"error": @"No element with that identifier or label is on screen. See `simulacro screen`."};
        CGRect frame = SMCFrame(target, home);
        point = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    } else if ([query[@"x"] isKindOfClass:NSNumber.class] && [query[@"y"] isKindOfClass:NSNumber.class]) {
        home = SMCKeyWindow();
        point = CGPointMake([query[@"x"] doubleValue], [query[@"y"] doubleValue]);
        CGFloat area = CGFLOAT_MAX;
        SMCElementAt(home, home, point, 0, &target, &area);
        // A view that only has an identifier (a bar) is not what a finger there would press: the hit view is.
        if ([target isKindOfClass:UIView.class] && ![target isAccessibilityElement] && ![target isKindOfClass:UIControl.class]) target = nil;
    } else {
        return @{@"ok": @NO, @"error": @"Give an identifier, a label or a point."};
    }
    if (!home) return @{@"ok": @NO, @"error": @"The app has no window."};
    // A long press and a double tap have no action to send: only a finger makes them.
    double hold = [query[@"hold"] isKindOfClass:NSNumber.class] ? MIN(MAX([query[@"hold"] doubleValue], 0.06), 10) : 0.06;
    NSInteger times = [query[@"double"] isEqual:@YES] ? 2 : 1;
    BOOL finger = times > 1 || query[@"hold"];
    NSString *how = finger ? nil : SMCActivate(target, home, point);
    if (!how && !finger && gDisabled) return @{@"ok": @NO, @"error": @"Found it, but it is disabled."};
    // No action to send and nothing accessibility can activate: what is left is what the app itself listens to,
    // a gesture recognizer (UIKit), `onTapGesture` (SwiftUI) or a cell selection. Those only answer to a touch.
    if (!how && CGRectContainsPoint(home.bounds, point) && SMCTouchTap(home, point, hold, times)) how = @"touch";
    if (!how) return @{@"ok": @NO, @"error": @"Found it, but nothing there could be tapped (is it off screen?)."};
    CALayer *dot = SMCDot(home, point);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{ SMCFade(dot); });
    return @{@"ok": @YES, @"how": how, @"type": target ? SMCName([target class]) : @"",
             @"identifier": [target respondsToSelector:@selector(accessibilityIdentifier)] ? ([target accessibilityIdentifier] ?: @"") : @"",
             @"label": [target accessibilityLabel] ?: @"", @"point": [NSString stringWithFormat:@"%.0f,%.0f", point.x, point.y]};
}

void SMCMarkSecret(id field); // Recorder.m
extern BOOL gTypingSecret; // Recorder.m
BOOL SMCFlutterMarkSecret(UIView *view); // Flutter/Typing.m

static NSDictionary *SMCType(NSDictionary *query) {
    // A saved text may be a password for one app: never into another that is in front by now.
    if ([query[@"app"] isKindOfClass:NSString.class] && ![query[@"app"] isEqualToString:NSBundle.mainBundle.bundleIdentifier ?: @""])
        return @{@"ok": @NO, @"error": @"Another app is in front now."};
    NSString *text = [query[@"text"] isKindOfClass:NSString.class] ? query[@"text"] : @"";
    UIResponder *first = nil;
    for (UIWindow *window in SMCWindows().reverseObjectEnumerator) if ((first = SMCFirstResponder(window))) break;
    if (![first conformsToProtocol:@protocol(UIKeyInput)])
        return @{@"ok": @NO, @"error": @"Nothing has the keyboard. Tap a text field first (`simulacro tap`)."};
    id<UIKeyInput> input = (id<UIKeyInput>)first;
    if ([query[@"clear"] isEqual:@YES] && [first conformsToProtocol:@protocol(UITextInput)]) {
        id<UITextInput> field = (id<UITextInput>)first;
        UITextRange *all = [field textRangeFromPosition:field.beginningOfDocument toPosition:field.endOfDocument];
        if (all) [field replaceRange:all withText:@""];
    }
    BOOL secret = [query[@"secret"] isEqual:@YES];
    if (secret && !SMCFlutterMarkSecret((UIView *)first)) SMCMarkSecret(first);
    gTypingSecret = secret;
    @try {
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    for (NSUInteger index = 0; index < lines.count; index++) {
        if (lines[index].length) [input insertText:lines[index]];
        if (index + 1 == lines.count) break;
        if ([first isKindOfClass:UITextField.class]) { // a new line in a one-line field is the return key
            UITextField *field = (UITextField *)first;
            if (![field.delegate respondsToSelector:@selector(textFieldShouldReturn:)] || [field.delegate textFieldShouldReturn:field])
                [field sendActionsForControlEvents:UIControlEventEditingDidEndOnExit];
        } else if (!SMCFlutterInsert(input, @"\n")) {
            [input insertText:@"\n"];
        }
    }
    } @finally { gTypingSecret = NO; }
    return @{@"ok": @YES, @"type": SMCName([first class])};
}

static UIScrollView *SMCLargestScroll(UIView *view, UIScrollView *best) {
    if ([view isKindOfClass:UIScrollView.class] && ((UIScrollView *)view).scrollEnabled && !view.hidden
        && view.bounds.size.width * view.bounds.size.height > best.bounds.size.width * best.bounds.size.height) best = (UIScrollView *)view;
    for (UIView *child in view.subviews) best = SMCLargestScroll(child, best);
    return best;
}

/// "up" moves the content up, as a finger swiping up does: what was below comes into view.
static NSDictionary *SMCSwipe(NSDictionary *query) {
    NSString *direction = [query[@"direction"] isKindOfClass:NSString.class] ? query[@"direction"] : @"up";
    UIWindow *window = SMCKeyWindow();
    if (SMCIsFlutter()) {
        BOOL placed = [query[@"x"] isKindOfClass:NSNumber.class] && [query[@"y"] isKindOfClass:NSNumber.class];
        CGPoint point = placed ? CGPointMake([query[@"x"] doubleValue], [query[@"y"] doubleValue]) : CGPointMake(CGRectGetMidX(window.bounds), CGRectGetMidY(window.bounds));
        // VoiceOver names the way one goes through the content; a swipe, the way the finger does.
        NSNumber *way = @{@"up": @(UIAccessibilityScrollDirectionDown), @"down": @(UIAccessibilityScrollDirectionUp),
                          @"left": @(UIAccessibilityScrollDirectionRight), @"right": @(UIAccessibilityScrollDirectionLeft)}[direction];
        if (!way) return @{@"ok": @NO, @"error": @"Direction must be up, down, left or right."};
        id element = nil;
        CGFloat area = CGFLOAT_MAX;
        SMCElementAt(window, window, point, 0, &element, &area);
        if (element && SMCFlutterScroll(element, way.integerValue)) return @{@"ok": @YES, @"moved": @YES, @"type": SMCName([element class])};
    }
    UIScrollView *scroll = nil;
    if ([query[@"x"] isKindOfClass:NSNumber.class] && [query[@"y"] isKindOfClass:NSNumber.class]) {
        for (UIView *view = [window hitTest:CGPointMake([query[@"x"] doubleValue], [query[@"y"] doubleValue]) withEvent:nil]; view; view = view.superview)
            if ([view isKindOfClass:UIScrollView.class] && ((UIScrollView *)view).scrollEnabled) { scroll = (UIScrollView *)view; break; }
    } else {
        for (UIWindow *candidate in SMCWindows().reverseObjectEnumerator) if ((scroll = SMCLargestScroll(candidate, nil))) break;
    }
    if (!scroll) return @{@"ok": @NO, @"error": @"Nothing scrolls there."};
    NSDictionary *steps = @{@"up": @[@0, @1], @"down": @[@0, @-1], @"left": @[@1, @0], @"right": @[@-1, @0]};
    NSArray<NSNumber *> *step = steps[direction];
    if (!step) return @{@"ok": @NO, @"error": @"Direction must be up, down, left or right."};
    UIEdgeInsets inset = scroll.adjustedContentInset;
    CGPoint offset = scroll.contentOffset, before = offset;
    offset.x += step[0].doubleValue * scroll.bounds.size.width * 0.8;
    offset.y += step[1].doubleValue * scroll.bounds.size.height * 0.8;
    offset.x = MAX(-inset.left, MIN(offset.x, MAX(-inset.left, scroll.contentSize.width - scroll.bounds.size.width + inset.right)));
    offset.y = MAX(-inset.top, MIN(offset.y, MAX(-inset.top, scroll.contentSize.height - scroll.bounds.size.height + inset.bottom)));
    [scroll setContentOffset:offset animated:YES];
    return @{@"ok": @YES, @"moved": @(!CGPointEqualToPoint(before, offset)), @"type": SMCName(scroll.class)};
}

// MARK: User defaults

static NSUserDefaults *SMCStore(NSString *suite, NSString **domain) {
    if (suite.length) { *domain = suite; return [[NSUserDefaults alloc] initWithSuiteName:suite]; }
    *domain = NSBundle.mainBundle.bundleIdentifier ?: @"";
    return NSUserDefaults.standardUserDefaults;
}

static NSDictionary *SMCDefaultsItem(NSString *key, id value) {
    NSString *type = @"other", *text = [value description];
    if ([value isKindOfClass:NSString.class]) type = @"string";
    else if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) { type = @"bool"; text = [value boolValue] ? @"true" : @"false"; }
        else type = CFNumberIsFloatType((__bridge CFNumberRef)value) ? @"real" : @"int";
    } else if ([value isKindOfClass:NSDate.class]) {
        type = @"date";
        text = [[NSISO8601DateFormatter new] stringFromDate:value];
    } else if ([value isKindOfClass:NSData.class]) {
        // Apps often store text or JSON as data (Codable): show it when that is what it is. Anything else gets its
        // size and first bytes; it stays read-only either way.
        type = @"data";
        NSData *data = value;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil] : nil;
        NSString *plain = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSCharacterSet *control = NSCharacterSet.controlCharacterSet;
        if (json && [NSJSONSerialization isValidJSONObject:json]) {
            NSData *pretty = [NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
            text = [[NSString alloc] initWithData:pretty ?: data encoding:NSUTF8StringEncoding] ?: @"";
        } else if (plain.length && [[plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                                    rangeOfCharacterFromSet:control].location == NSNotFound) {
            text = plain;
        } else {
            NSMutableString *hex = [NSMutableString stringWithFormat:@"<%lu bytes, not text> ", (unsigned long)data.length];
            const uint8_t *bytes = data.bytes;
            for (NSUInteger index = 0; index < MIN(data.length, (NSUInteger)24); index++) [hex appendFormat:@"%02x", bytes[index]];
            if (data.length > 24) [hex appendString:@"…"];
            text = hex;
        }
    } else if (([value isKindOfClass:NSArray.class] || [value isKindOfClass:NSDictionary.class]) && [NSJSONSerialization isValidJSONObject:value]) {
        type = @"json";
        NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
        text = [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding] ?: @"";
    }
    // A cut value must never be written back: the editor shows it read-only.
    BOOL cut = text.length > 16384;
    return @{@"key": key, @"type": type, @"value": cut ? [text substringToIndex:16384] : (text ?: @""), @"truncated": @(cut)};
}

static NSDictionary *SMCDefaultsRead(NSDictionary *query, NSString *commandId) {
    NSString *domain = nil;
    NSUserDefaults *store = SMCStore([query[@"suite"] isKindOfClass:NSString.class] ? query[@"suite"] : nil, &domain);
    NSDictionary *all = [store persistentDomainForName:domain] ?: @{};
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]) {
        if (items.count >= 2000) break;
        [items addObject:SMCDefaultsItem(key, all[key])];
    }
    NSDictionary *answer = @{@"id": commandId, @"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"suite": domain, @"items": items};
    SMCWriteJSON(answer, kDefaults);
    return @{@"ok": @YES, @"count": @(items.count)};
}

static NSDictionary *SMCDefaultsWrite(NSDictionary *query) {
    NSString *key = [query[@"key"] isKindOfClass:NSString.class] ? query[@"key"] : nil;
    NSString *type = [query[@"type"] isKindOfClass:NSString.class] ? query[@"type"] : nil;
    NSString *text = [query[@"value"] isKindOfClass:NSString.class] ? query[@"value"] : nil;
    if (!key.length) return @{@"ok": @NO, @"error": @"Missing key."};
    // The values on show were read from one app; by now another may be the one in front.
    if ([query[@"app"] isKindOfClass:NSString.class] && [query[@"app"] length] && ![query[@"app"] isEqualToString:NSBundle.mainBundle.bundleIdentifier ?: @""])
        return @{@"ok": @NO, @"error": @"Another app is in front now."};
    NSString *domain = nil;
    NSUserDefaults *store = SMCStore([query[@"suite"] isKindOfClass:NSString.class] ? query[@"suite"] : nil, &domain);
    if ([type isEqualToString:@"remove"]) { [store removeObjectForKey:key]; return @{@"ok": @YES}; }
    if (!text) return @{@"ok": @NO, @"error": @"Missing value."};
    id value = nil;
    if ([type isEqualToString:@"string"]) value = text;
    else if ([type isEqualToString:@"bool"]) {
        if ([text isEqualToString:@"true"]) value = @YES; else if ([text isEqualToString:@"false"]) value = @NO;
    } else if ([type isEqualToString:@"int"]) {
        NSScanner *scanner = [NSScanner scannerWithString:text];
        long long number;
        if ([scanner scanLongLong:&number] && scanner.atEnd) value = @(number);
    } else if ([type isEqualToString:@"real"]) {
        NSScanner *scanner = [NSScanner scannerWithString:text];
        double number;
        if ([scanner scanDouble:&number] && scanner.atEnd) value = @(number);
    } else if ([type isEqualToString:@"json"]) {
        value = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        // JSON null is not a property list value: the write would throw.
        if (value && ![NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0]) value = nil;
    } else {
        return @{@"ok": @NO, @"error": @"Type must be string, bool, int, real, json or remove."};
    }
    if (!value) return @{@"ok": @NO, @"error": @"The value does not fit that type."};
    [store setObject:value forKey:key];
    return @{@"ok": @YES};
}

/// Runs a command with a JSON payload. NO if the command is not one of these.
/// Sends a request the Mac describes (one from the monitor, perhaps edited) through the shared session, so it
/// goes through the monitor, the simulated network and the mocked responses like any other.
// ponytail: the shared session, not the one the app made the original with: its cookies are the shared ones and
// a pinning delegate is not involved. The whole request must fit in the command file (32 KB).
static NSDictionary *SMCResend(NSDictionary *query) {
    NSString *address = query[@"url"], *method = query[@"method"], *body = query[@"body"];
    NSDictionary *headers = query[@"headers"];
    NSURL *url = [address isKindOfClass:NSString.class] ? [NSURL URLWithString:address] : nil;
    NSString *scheme = url.scheme.lowercaseString;
    if (!url.host.length || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]))
        return @{@"ok": @NO, @"error": @"Not an http or https URL."};
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = [method isKindOfClass:NSString.class] && method.length ? method : @"GET";
    if ([headers isKindOfClass:NSDictionary.class])
        for (id key in headers)
            if ([key isKindOfClass:NSString.class] && [headers[key] isKindOfClass:NSString.class])
                [request setValue:headers[key] forHTTPHeaderField:key];
    if ([body isKindOfClass:NSString.class] && body.length) request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    [[NSURLSession.sharedSession dataTaskWithRequest:request] resume];
    return @{@"ok": @YES, @"detail": @"sent"};
}

NSDictionary *SMCMemory(void); // Memory.m
NSDictionary *SMCRecordProbe(NSDictionary *query, UIWindow *window); // Recorder.m

BOOL SMCAgentCommand(NSString *command, NSString *payload, NSString *commandId) {
    NSDictionary *handlers = @{@"tap": @1, @"type": @2, @"swipe": @3, @"defaults": @4, @"defaults-set": @5, @"request": @6, @"record-touch": @7, @"runtime": @8, @"objects": @9};
    NSInteger which = [handlers[command] integerValue];
    if (!which) return NO;
    id parsed = payload.length ? [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : @{};
    NSDictionary *query = [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
    NSDictionary *result = @{@"ok": @NO, @"error": @"The command arrived damaged."};
    @try {
        if (query) result = which == 1 ? SMCTap(query) : which == 2 ? SMCType(query) : which == 3 ? SMCSwipe(query)
                                     : which == 4 ? SMCDefaultsRead(query, commandId)
                                     : which == 5 ? SMCDefaultsWrite(query) : which == 6 ? SMCResend(query) : which == 8 ? SMCRuntime() : which == 9 ? SMCMemory()
                                     : SMCRecordProbe(query, SMCKeyWindow());
    } @catch (NSException *exception) { // a control that throws on a synthetic action must not take the app down
        result = @{@"ok": @NO, @"error": exception.reason ?: @"The app raised an exception."};
    }
    NSMutableDictionary *answer = [result mutableCopy];
    answer[@"id"] = commandId;
    // Of a Flutter app, also what Dart has. It answers later, and so does this: with its own acknowledgement.
    if (which == 9 && SMCFlutterMemory([query[@"why"] isKindOfClass:NSArray.class] ? query[@"why"] : nil, ^(NSDictionary *found) {
        if (found) {
            answer[@"dart"] = @YES;
            for (NSString *key in @[@"stack", @"partial"]) if (found[key]) answer[key] = found[key];
            for (NSString *list in @[@"objects", @"screens"]) answer[list] = [found[list] arrayByAddingObjectsFromArray:answer[list]];
        }
        SMCWriteJSON(answer, kResult);
        SMCWrite([commandId dataUsingEncoding:NSUTF8StringEncoding], kDone);
    })) return NO;
    if (![NSJSONSerialization isValidJSONObject:answer]) answer = [@{@"ok": @NO, @"error": @"The answer could not be written as JSON.", @"id": commandId} mutableCopy];
    SMCWriteJSON(answer, kResult);
    return YES;
}
