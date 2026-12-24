// The code of what is on screen: Flutter keeps where each widget was written, for its own inspector. See Flutter.h.
#import "Flutter.h"

/// A widget of the app's own as a reference to code: here Dart gives the file and line itself.
static NSDictionary *SMCWidget(NSDictionary *node, NSDictionary *at) {
    NSDictionary *place = SMCDictionary(at[@"creationLocation"]);
    NSString *file = [NSURL URLWithString:SMCString(place[@"file"]) ?: @""].path;
    if (!file.length || ![SMCNumberOrNil(place[@"line"]) integerValue]) return nil;
    NSString *name = SMCString(node[@"widgetRuntimeType"]) ?: SMCString(node[@"description"]) ?: @"";
    return @{@"name": name, @"own": @YES, @"file": file, @"line": place[@"line"]};
}

/// Goes down the widgets the app wrote. `trail`: the ones around the node, outermost first.
/// `screens`: every scaffold, as [its reference, whether the title is in it]. `named`: the trail of what says `label`.
static BOOL SMCWalkWidgets(NSDictionary *node, NSMutableArray<NSDictionary *> *trail, NSString *title, NSString *label,
                           NSMutableArray<NSArray *> *screens, NSArray **named) {
    if (!node || trail.count > 200) return NO;
    BOOL own = SMCDictionary(node[@"creationLocation"]) != nil, says = NO;
    NSString *text = SMCString(node[@"textPreview"]), *type = SMCString(node[@"widgetRuntimeType"]) ?: @"";
    if (text.length && title.length && [text isEqualToString:title]) says = YES;
    NSDictionary *around = trail.lastObject;
    if (own) [trail addObject:node];
    if (text.length && label.length && [text isEqualToString:label]) *named = [trail copy];
    NSUInteger place = screens.count;
    // A screen is what builds a scaffold: its name is the widget around it, its file where the scaffold is written.
    NSDictionary *screen = own && around && [type hasSuffix:@"Scaffold"] ? SMCWidget(around, node) : nil;
    if (screen) [screens addObject:@[screen, @NO]];
    for (id child in SMCArray(node[@"children"])) if (SMCWalkWidgets(SMCDictionary(child), trail, title, label, screens, named)) says = YES;
    if (screen) screens[place] = @[screen, says ? @YES : @NO];
    if (own) [trail removeLastObject];
    return says;
}

/// Where in the app's Dart code is the screen with that title, and what says `label` on it (it first, then what holds
/// it). `done` runs on the main thread, with nil where the app was not built to say it (`flutter run` and Xcode do).
// ponytail: found by its text, so something with only an icon, or two with the same words, gives its screen or the last.
void SMCFlutterCode(NSString *title, NSString *label, void (^done)(NSDictionary *screen, NSArray *widgets)) {
    if (!gDart) return done(nil, nil);
    dispatch_async(gDart, ^{
        NSDictionary *screen = nil;
        NSMutableArray *widgets = [NSMutableArray array];
        @try {
            for (NSDictionary *each in SMCArray(SMCAsk(@"getVM", @{})[@"isolates"])) {
                NSString *isolate = SMCString(SMCDictionary(each)[@"id"]) ?: @"";
                NSDictionary *root = SMCDictionary(SMCAsk(@"ext.flutter.inspector.getRootWidgetSummaryTreeWithPreviews",
                                                          @{@"isolateId": isolate, @"groupName": @"simulacro"})[@"result"]);
                if (!root) continue;
                NSMutableArray<NSArray *> *screens = [NSMutableArray array];
                NSArray *named = nil;
                SMCWalkWidgets(root, [NSMutableArray array], title, [label componentsSeparatedByString:@"\n"].firstObject, screens, &named);
                for (NSArray *one in screens) if ([one[1] boolValue]) screen = one[0]; // the innermost that says the title
                screen = screen ?: screens.lastObject.firstObject;
                for (NSDictionary *node in named.reverseObjectEnumerator) {
                    NSDictionary *widget = SMCWidget(node, node);
                    if (widget && widgets.count < 6) [widgets addObject:widget];
                }
                SMCAsk(@"ext.flutter.inspector.disposeGroup", @{@"isolateId": isolate, @"objectGroup": @"simulacro"});
                break;
            }
        } @catch (NSException *exception) {}
        dispatch_async(dispatch_get_main_queue(), ^{ done(screen, widgets); });
    });
}
