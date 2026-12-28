// What stays in memory of a Flutter app: Dart keeps its own objects, where malloc does not see them. See Flutter.h.
#import "Flutter.h"

/// A private name without the number Dart adds to it: `_listeners@67102275`.
static NSString *SMCPlain(NSString *name) { return [name componentsSeparatedByString:@"@"].firstObject; }

/// The class of an object of Dart, or the variable that holds it, as its author would write it.
static NSString *SMCHolder(NSDictionary *element) {
    NSDictionary *value = SMCDictionary(element[@"value"]);
    NSString *type = SMCString(value[@"type"]), *class = SMCString(SMCDictionary(value[@"class"])[@"name"]) ?: @"";
    if ([type isEqualToString:@"@Field"] || [type isEqualToString:@"Field"]) { // a static or a global: the end of the way
        NSString *owner = SMCString(SMCDictionary(value[@"owner"])[@"name"]), *name = SMCPlain(SMCString(value[@"name"])) ?: @"";
        return owner.length ? [NSString stringWithFormat:@"%@.%@", owner, name] : name;
    }
    if ([class isEqualToString:@"_Closure"]) return @"closure";
    if (element[@"parentListIndex"] || element[@"parentMapKey"]) return nil; // the list itself: who has it says more
    NSString *field = SMCPlain(SMCString(element[@"parentField"]));
    return field.length ? [NSString stringWithFormat:@"%@.%@", class, field] : class;
}

/// The class of what holds, if it is Flutter's.
static NSString *SMCFlutterClass(id element) {
    NSDictionary *class = SMCDictionary(SMCDictionary(SMCDictionary(element)[@"value"])[@"class"]);
    return [SMCString(SMCDictionary(class[@"library"])[@"uri"]) hasPrefix:@"package:flutter/"] ? SMCString(class[@"name"]) : nil;
}

/// Whether it is Flutter itself that has not let go, and will: it keeps the last text field used, and with it the widgets
/// around, until another one is.
static BOOL SMCHeldByKeyboard(NSArray *elements) {
    for (id element in elements) if ([SMCFlutterClass(element) isEqualToString:@"TextInputConnection"]) return YES;
    return NO;
}

/// Whether an instance is the state of a widget that is gone: a `State` has no element once disposed of.
static BOOL SMCDisposed(NSDictionary *object) {
    for (id each in SMCArray(object[@"fields"])) {
        NSDictionary *field = SMCDictionary(each), *declared = SMCDictionary(field[@"decl"]);
        if (![SMCString(declared[@"name"]) isEqualToString:@"_element"]) continue;
        if (![SMCString(SMCDictionary(declared[@"owner"])[@"name"]) isEqualToString:@"State"]) continue;
        return [SMCString(SMCDictionary(field[@"value"])[@"kind"]) isEqualToString:@"Null"];
    }
    return NO;
}

/// Where the first library of each package is on this Mac. The app's own packages are the ones that are neither
/// Flutter's nor downloaded.
static NSDictionary<NSString *, NSString *> *SMCOwnPackages(NSString *isolate, NSArray *members) {
    NSMutableDictionary<NSString *, NSString *> *first = [NSMutableDictionary dictionary];
    for (id each in members) {
        NSString *uri = SMCString(SMCDictionary(SMCDictionary(SMCDictionary(each)[@"class"])[@"library"])[@"uri"]);
        NSString *package = [uri hasPrefix:@"package:"] ? [uri componentsSeparatedByString:@"/"].firstObject : nil;
        if (package && !first[package]) first[package] = uri;
    }
    NSArray<NSString *> *packages = first.allKeys;
    NSString *asked = [NSString stringWithFormat:@"[%@]", [[first objectsForKeys:packages notFoundMarker:@""] componentsJoinedByString:@", "]];
    NSArray *found = SMCArray(SMCAsk(@"lookupResolvedPackageUris", @{@"isolateId": isolate, @"uris": asked})[@"uris"]);
    NSMutableDictionary<NSString *, NSString *> *folders = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < packages.count && i < found.count; i++) {
        NSString *path = [NSURL URLWithString:SMCString(found[i]) ?: @""].path, *inside = [first[packages[i]] substringFromIndex:packages[i].length];
        if ([path hasSuffix:inside]) folders[packages[i]] = [path substringToIndex:path.length - inside.length]; // …/lib
    }
    NSString *flutter = folders[@"package:flutter"];
    NSRange sdk = [flutter rangeOfString:@"/packages/flutter/lib" options:NSBackwardsSearch];
    NSString *root = sdk.location != NSNotFound && flutter ? [[flutter substringToIndex:sdk.location] stringByAppendingString:@"/"] : nil;
    for (NSString *package in packages) {
        NSString *folder = folders[package];
        if ([folder containsString:@"/.pub-cache/"] || [folder containsString:@"/hosted/pub.dev/"] || (root && [folder hasPrefix:root])) folders[package] = nil;
    }
    return folders;
}

/// Who holds it, from the nearest to the root: the nearest says what to fix, and the last who has it all.
static NSArray<NSString *> *SMCKept(NSArray *elements) {
    if (SMCHeldByKeyboard(elements)) return @[@"TextInputConnection"];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSUInteger i = 1; i < elements.count; i++) {
        NSString *from = SMCFlutterClass(elements[i]), *holder = SMCHolder(SMCDictionary(elements[i]) ?: @{});
        if ([from hasSuffix:@"Element"]) break; // held by something on screen: from there on it is the tree of widgets
        if (holder.length && ![holder isEqualToString:kept.lastObject]) [kept addObject:holder];
        if ([from hasSuffix:@"Binding"]) break; // there for as long as the app is
    }
    if (kept.count > 6) [kept replaceObjectsInRange:NSMakeRange(3, kept.count - 5) withObjectsFromArray:@[@"…"]];
    return kept;
}

/// The file and line of a class of the app. `folder`: where its package is.
static NSDictionary *SMCWritten(NSDictionary *class, NSString *folder, NSString *package) {
    NSDictionary *place = SMCDictionary(class[@"location"]);
    NSString *script = SMCString(SMCDictionary(place[@"script"])[@"uri"]);
    if (!SMCNumberOrNil(place[@"line"]) || ![script hasPrefix:package]) return @{};
    return @{@"file": [folder stringByAppendingString:[script substringFromIndex:package.length]], @"line": place[@"line"]};
}

/// How many routes the deepest navigator has, one over another. 0 if it cannot be told.
static NSUInteger SMCRoutes(NSString *isolate, NSArray *members) {
    NSUInteger deepest = 0;
    for (id member in members) {
        NSDictionary *class = SMCDictionary(SMCDictionary(member)[@"class"]);
        if (![class[@"name"] isEqual:@"NavigatorState"] || ![SMCString(SMCDictionary(class[@"library"])[@"uri"]) hasPrefix:@"package:flutter/"]) continue;
        NSDictionary *found = SMCAsk(@"getInstances", @{@"isolateId": isolate, @"objectId": SMCString(class[@"id"]) ?: @"", @"limit": @"20"});
        for (id one in SMCArray(found[@"instances"])) {
            NSDictionary *value = SMCDictionary(one);
            // Its `_history`, which has the list in `_value`.
            for (NSString *name in @[@"_history", @"_value"]) {
                NSDictionary *next = nil;
                for (id field in SMCArray(SMCAsk(@"getObject", @{@"isolateId": isolate, @"objectId": SMCString(value[@"id"]) ?: @""})[@"fields"]))
                    if ([SMCString(SMCDictionary(SMCDictionary(field)[@"decl"])[@"name"]) isEqualToString:name]) next = SMCDictionary(SMCDictionary(field)[@"value"]);
                value = next;
            }
            deepest = MAX(deepest, (NSUInteger)SMCNumber(value[@"length"]));
        }
    }
    return deepest;
}

static NSDictionary *SMCDartObjects(NSArray *why) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:7]; // the Mac waits ten
    NSMutableArray *objects = [NSMutableArray array], *screens = [NSMutableArray array];
    BOOL answered = NO, partial = NO;
    NSUInteger stack = 0;
    for (id each in SMCArray(SMCAsk(@"getVM", @{})[@"isolates"])) {
        NSString *isolate = SMCString(SMCDictionary(each)[@"id"]) ?: @"";
        // After collecting: what is left is held by something.
        NSArray *members = SMCArray(SMCAsk(@"getAllocationProfile", @{@"isolateId": isolate, @"gc": @"true"})[@"members"]);
        if (!members) continue;
        answered = YES;
        if (!why) stack = MAX(stack, SMCRoutes(isolate, members));
        NSDictionary<NSString *, NSString *> *own = SMCOwnPackages(isolate, members);
        // Two files may each have an `Item`: those go with their file.
        NSCountedSet<NSString *> *named = [NSCountedSet set];
        for (id one in members) {
            NSDictionary *class = SMCDictionary(SMCDictionary(one)[@"class"]);
            NSString *package = [SMCString(SMCDictionary(class[@"library"])[@"uri"]) componentsSeparatedByString:@"/"].firstObject, *name = SMCString(class[@"name"]);
            if (package && own[package] && name) [named addObject:name];
        }
        for (id one in members) {
            NSDictionary *member = SMCDictionary(one), *class = SMCDictionary(member[@"class"]);
            NSString *uri = SMCString(SMCDictionary(class[@"library"])[@"uri"]), *name = SMCString(class[@"name"]), *classId = SMCString(class[@"id"]);
            NSString *package = [uri componentsSeparatedByString:@"/"].firstObject;
            NSInteger count = (NSInteger)SMCNumber(member[@"instancesCurrent"]);
            if (!count || !name.length || !classId || !package || !own[package]) continue;
            if ([named countForObject:name] > 1) name = [NSString stringWithFormat:@"%@ (%@)", name, uri.lastPathComponent];
            NSMutableDictionary *kind = [@{@"name": name, @"count": @(count), @"bytes": SMCNumberOrNil(member[@"bytesCurrent"]) ?: @0} mutableCopy];
            [objects addObject:kind];
            NSDictionary *written = SMCWritten(class, own[package], package);
            if (why) {
                if (![why containsObject:name] || limit.timeIntervalSinceNow < 0) continue;
                NSArray *some = SMCArray(SMCAsk(@"getInstances", @{@"isolateId": isolate, @"objectId": classId, @"limit": @"20"})[@"instances"]);
                NSArray *elements = SMCArray(SMCAsk(@"getRetainingPath", @{@"isolateId": isolate, @"targetId": SMCString(SMCDictionary(some.lastObject)[@"id"]) ?: @"", @"limit": @"400"})[@"elements"]);
                kind[@"kept"] = SMCKept(elements);
                [kind addEntriesFromDictionary:written];
                continue;
            }
            // ponytail: known by its name, as everyone calls them (`_CartScreenState`): asking each class what it extends
            // takes seconds in a large app. Of each, the first hundred.
            if (![name containsString:@"State"]) continue;
            if (limit.timeIntervalSinceNow < 0) { partial = YES; continue; }
            NSArray *instances = SMCArray(SMCAsk(@"getInstances", @{@"isolateId": isolate, @"objectId": classId, @"limit": @"100"})[@"instances"]);
            for (id instance in instances) {
                NSString *instanceId = SMCString(SMCDictionary(instance)[@"id"]);
                if (!instanceId) break;
                if (limit.timeIntervalSinceNow < 0) { partial = YES; break; }
                NSDictionary *object = SMCAsk(@"getObject", @{@"isolateId": isolate, @"objectId": instanceId});
                if (!SMCDisposed(object)) {
                    if ([SMCString(object[@"kind"]) isEqualToString:@"PlainInstance"] && ![[object[@"fields"] description] containsString:@"_element"]) break; // not a widget's
                    continue;
                }
                NSDictionary *way = SMCAsk(@"getRetainingPath", @{@"isolateId": isolate, @"targetId": instanceId, @"limit": @"400"});
                NSArray *elements = SMCArray(way[@"elements"]);
                if (!elements.count || SMCHeldByKeyboard(elements)) continue; // none: it only has not been collected yet
                NSMutableDictionary *screen = [@{@"name": name, @"ago": @(-1), @"kept": SMCKept(elements)} mutableCopy];
                [screen addEntriesFromDictionary:written];
                [screens addObject:screen];
            }
        }
    }
    [objects sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"count" ascending:NO], [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
    if (objects.count > 1000) [objects removeObjectsInRange:NSMakeRange(1000, objects.count - 1000)];
    if (!answered) return nil;
    NSMutableDictionary *found = [@{@"objects": objects, @"screens": screens} mutableCopy];
    if (stack) found[@"stack"] = @(stack);
    if (partial) found[@"partial"] = @YES;
    return found;
}

/// `done` runs on the main thread, with nil if Dart does not answer. NO, and no `done`, in an app without it. Dart answers
/// from the main thread: waiting for it there would never end.
BOOL SMCFlutterMemory(NSArray *why, void (^done)(NSDictionary *found)) {
    if (!gDart) return NO;
    dispatch_async(gDart, ^{
        NSDictionary *found = nil;
        @try { found = SMCDartObjects(why); } @catch (NSException *exception) {}
        dispatch_async(dispatch_get_main_queue(), ^{ done(found); });
    });
    return YES;
}
