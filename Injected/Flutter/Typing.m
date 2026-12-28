// What is typed in an app made with Flutter. See Flutter.h.
#import "Flutter.h"
#import <objc/runtime.h>

void SMCNoteTyping(NSString *kind, NSString *name, BOOL secret, id field); // Events.m
void SMCRecordTyping(id field, BOOL secret); // Recorder.m
void SMCRecordReturn(void); // Recorder.m
NSArray *SMCChildren(id object); // Inspector.m

static BOOL SMCIsFlutterField(id object) { return [NSStringFromClass([object class]) isEqualToString:@"TextInputSemanticsObject"]; }

/// The field with the keyboard, as the semantics tree has it: the view that takes the keys has no name.
static id SMCFocusedField(id object, NSInteger depth) {
    if (depth > 60) return nil;
    if (SMCIsFlutterField(object) && [object accessibilityElementIsFocused]) return object;
    for (id child in SMCChildren(object) ?: ([object isKindOfClass:UIView.class] ? [object subviews] : nil)) {
        id found = child == object ? nil : SMCFocusedField(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

static NSString *SMCFieldName(id field) {
    return [field accessibilityIdentifier].length ? [field accessibilityIdentifier] : [field accessibilityLabel] ?: @"";
}

/// The fields seen hiding what they hold, by name: once shown ("show password") nothing else says what they are.
static NSMutableSet<NSString *> *gSecret;

/// The value of an element as it can be told: of a field that hides or hid its text, only that it has some.
NSString *SMCFlutterValue(id object, NSString *value) {
    if (!SMCIsFlutterField(object) || !value.length) return value;
    if (!gSecret) gSecret = [NSMutableSet set];
    // Flutter gives a dot (or the app's own character) for each letter of a hidden field.
    unichar first = [value characterAtIndex:0];
    BOOL hidden = (first == 0x2022 || first == '*') && ![value stringByReplacingOccurrencesOfString:[value substringToIndex:1] withString:@""].length;
    if (hidden) [gSecret addObject:SMCFieldName(object)];
    return [gSecret containsObject:SMCFieldName(object)] ? @"••••" : value;
}

/// Whether what goes into Flutter's text view is a password. It is one view for every field: nothing is kept on it.
static BOOL SMCIsFlutterSecret(UIView *view, id field) {
    NSString *type = [(id<UITextInputTraits>)view respondsToSelector:@selector(textContentType)] ? [(id<UITextInputTraits>)view textContentType] : nil;
    BOOL secret = ([(id<UITextInputTraits>)view respondsToSelector:@selector(isSecureTextEntry)] && [(id<UITextInputTraits>)view isSecureTextEntry])
        || (type && [@[UITextContentTypePassword, UITextContentTypeNewPassword, UITextContentTypeOneTimeCode] containsObject:type]);
    if (!gSecret) gSecret = [NSMutableSet set];
    if (secret && field) [gSecret addObject:SMCFieldName(field)];
    return secret || (field && [gSecret containsObject:SMCFieldName(field)]);
}

/// A saved secret text goes into it: the same, by name. NO if it is not Flutter's view.
BOOL SMCFlutterMarkSecret(UIView *view) {
    if (![view isKindOfClass:NSClassFromString(@"FlutterTextInputView")]) return NO;
    id field = SMCFocusedField(view.window, 0);
    if (!gSecret) gSecret = [NSMutableSet set];
    if (field) [gSecret addObject:SMCFieldName(field)];
    return YES;
}

static NSString *gTyped; // the name of the field last typed in, so that typing in it is one event

static void SMCDartTyped(UIView *view, BOOL returned) {
    @try {
        id field = SMCFocusedField(view.window, 0);
        BOOL secret = SMCIsFlutterSecret(view, field);
        NSString *name = field ? SMCFieldName(field) : @"";
        if (returned) {
            SMCNoteTyping(@"return", name, secret, view);
            SMCRecordReturn();
            gTyped = nil;
            return;
        }
        if (![gTyped isEqualToString:name]) SMCNoteTyping(@"typing", name, secret, view);
        gTyped = name;
        SMCRecordTyping(view, secret);
    } @catch (NSException *exception) {}
}

static void (*gInsertText)(__unsafe_unretained id, SEL, __unsafe_unretained NSString *);
static void (*gDeleteBackward)(__unsafe_unretained id, SEL);
static void SMCInsertText(__unsafe_unretained id self, SEL _cmd, __unsafe_unretained NSString *text) {
    gInsertText(self, _cmd, text);
    SMCDartTyped(self, NO);
}
static void SMCDeleteBackward(__unsafe_unretained id self, SEL _cmd) {
    gDeleteBackward(self, _cmd);
    SMCDartTyped(self, NO);
}
/// Flutter is asked before each piece of text. To a line break in a field of one line it says no, having handed the
/// app the action of its return key.
static BOOL (*gShouldChange)(__unsafe_unretained id, SEL, __unsafe_unretained id, __unsafe_unretained NSString *);
static BOOL SMCShouldChange(__unsafe_unretained id self, SEL _cmd, __unsafe_unretained id range, __unsafe_unretained NSString *text) {
    BOOL goes = gShouldChange(self, _cmd, range, text);
    if (!goes && [text isEqualToString:@"\n"]) SMCDartTyped(self, YES);
    return goes;
}

/// `type`, for the view that takes the keys in Flutter: with the question the keyboard asks, or return would be text.
BOOL SMCFlutterInsert(id input, NSString *text) {
    if (![input isKindOfClass:NSClassFromString(@"FlutterTextInputView")]) return NO;
    id<UITextInput> field = input;
    if (![field respondsToSelector:@selector(shouldChangeTextInRange:replacementText:)]
        || [field shouldChangeTextInRange:field.selectedTextRange replacementText:text]) [field insertText:text];
    return YES;
}

void SMCTypingInstall(void) {
    Class input = NSClassFromString(@"FlutterTextInputView");
    Method insert = class_getInstanceMethod(input, @selector(insertText:)), delete = class_getInstanceMethod(input, @selector(deleteBackward));
    Method change = class_getInstanceMethod(input, @selector(shouldChangeTextInRange:replacementText:));
    if (change) gShouldChange = (BOOL (*)(__unsafe_unretained id, SEL, __unsafe_unretained id, __unsafe_unretained NSString *))method_setImplementation(change, (IMP)SMCShouldChange);
    if (insert && delete) {
        gInsertText = (void (*)(__unsafe_unretained id, SEL, __unsafe_unretained NSString *))method_setImplementation(insert, (IMP)SMCInsertText);
        gDeleteBackward = (void (*)(__unsafe_unretained id, SEL))method_setImplementation(delete, (IMP)SMCDeleteBackward);
    }
}
