// The Dart VM service: the requests of the app, slow animations, and the questions Widgets.m asks. See Flutter.h.
#import "Flutter.h"
#import <objc/runtime.h>
#import <arpa/inet.h>
#import <dlfcn.h>
#import <netinet/in.h>
#import <sys/socket.h>

#define SMC_BODY_MAX (256 * 1024) // as in Network.m
#define SMC_ANSWER_MAX (64 * 1024 * 1024) // of the VM service: a body arrives as a list of numbers

void SMCLogAppend(NSDictionary *entry); // SessionLog.m
NSString *SMCBodyText(NSData *data, NSUInteger total); // Network.m
BOOL SMCAnimationsSlowed(void); // Inspector.m

dispatch_queue_t gDart; // every question goes through it, never the main thread: Dart answers from there
static struct sockaddr_in gService;
static NSString *gPath; // "/<token>/"

/// One question, one connection. A plain socket: URLSession would log it as a request of the app, and App Transport
/// Security does not let an app speak http. Only ever to 127.0.0.1.
NSDictionary *SMCAsk(NSString *method, NSDictionary<NSString *, NSString *> *arguments) {
    NSURLComponents *parts = [NSURLComponents new];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *name in arguments) [items addObject:[NSURLQueryItem queryItemWithName:name value:arguments[name]]];
    parts.queryItems = items;
    NSString *question = [NSString stringWithFormat:@"GET %@%@?%@ HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n", gPath, method, parts.percentEncodedQuery ?: @""];
    int line = socket(AF_INET, SOCK_STREAM, 0);
    if (line < 0) return nil;
    struct timeval limit = {5, 0};
    int yes = 1;
    setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
    setsockopt(line, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
    setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    NSMutableData *answer = [NSMutableData data];
    if (connect(line, (struct sockaddr *)&gService, sizeof gService) == 0
        && write(line, question.UTF8String, strlen(question.UTF8String)) > 0) {
        char buffer[65536];
        ssize_t count;
        while ((count = read(line, buffer, sizeof buffer)) > 0 && answer.length < SMC_ANSWER_MAX) [answer appendBytes:buffer length:count];
    }
    close(line);
    NSRange head = [answer rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, answer.length)];
    if (head.location == NSNotFound) return nil;
    NSData *body = [answer subdataWithRange:NSMakeRange(NSMaxRange(head), answer.length - NSMaxRange(head))];
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    id result = [json isKindOfClass:NSDictionary.class] ? json[@"result"] : nil;
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
}


/// Dart keeps each header as a list of values.
static NSDictionary *SMCHeaders(id headers) {
    NSMutableDictionary *plain = [NSMutableDictionary dictionary];
    for (NSString *name in SMCDictionary(headers)) {
        id value = headers[name];
        plain[name] = [value isKindOfClass:NSArray.class] ? [value componentsJoinedByString:@", "] : [value description];
    }
    return plain;
}

static NSString *SMCDartBody(id numbers) {
    NSArray *bytes = SMCArray(numbers);
    NSUInteger kept = MIN(bytes.count, (NSUInteger)SMC_BODY_MAX);
    NSMutableData *data = [NSMutableData dataWithLength:kept];
    uint8_t *to = data.mutableBytes;
    for (NSUInteger index = 0; index < kept; index++) to[index] = (uint8_t)SMCNumber(bytes[index]);
    return SMCBodyText(data, bytes.count);
}

/// A finished request as the line Network.m writes for one of URLSession.
static void SMCLogDart(NSString *isolate, NSDictionary *request) {
    NSDictionary *sent = SMCDictionary(request[@"request"]), *received = SMCDictionary(request[@"response"]);
    NSDictionary *headers = SMCHeaders(received[@"headers"]);
    NSString *type = [headers[@"content-type"] lowercaseString] ?: @"";
    NSString *requestBody = @"", *responseBody = @"";
    // Pictures come through here too (Image.network): their bytes are not fetched only to say how many they are.
    BOOL media = [type hasPrefix:@"image/"] || [type hasPrefix:@"video/"] || [type hasPrefix:@"audio/"] || [type hasPrefix:@"font/"];
    double length = SMCNumber(received[@"contentLength"]);
    if (media || length > 8 * 1024 * 1024) {
        responseBody = length > 0 ? [NSString stringWithFormat:@"<%.0f binary bytes>", length] : @"<binary>";
    } else {
        NSDictionary *whole = SMCAsk(@"ext.dart.io.getHttpProfileRequest", @{@"isolateId": isolate, @"id": SMCString(request[@"id"]) ?: @""});
        requestBody = SMCDartBody(whole[@"requestBody"]);
        responseBody = SMCDartBody(whole[@"responseBody"]);
    }
    double start = SMCNumber(request[@"startTime"]), end = SMCNumber(received[@"endTime"]) ?: SMCNumber(request[@"endTime"]) ?: start;
    SMCLogAppend(@{
        @"app": NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"time": @(end / 1e6), // when it finished, as the others
        @"method": SMCString(request[@"method"]) ?: @"GET", @"url": SMCString(request[@"uri"]) ?: @"",
        @"requestHeaders": SMCHeaders(sent[@"headers"]), @"requestBody": requestBody,
        @"status": @((NSInteger)SMCNumber(received[@"statusCode"])),
        @"responseHeaders": headers, @"responseBody": responseBody,
        @"error": SMCString(sent[@"error"]) ?: SMCString(received[@"error"]) ?: @"",
        @"ms": @((NSInteger)MAX(0, (end - start) / 1000)), @"mocked": @NO, @"source": @"flutter",
    });
}

// The requests of the launch leave before anything can ask Dart to keep them. So the app starts paused, as Flutter's
// own tools do to see them, and goes on as soon as the profile is on: some tenths of a second.
static BOOL gPaused;

/// There while the app is paused. Found at launch, the last time it was never let go: that one starts as always.
static NSString *SMCPauseMark(void) { return [NSTemporaryDirectory() stringByAppendingPathComponent:@"simulacro-paused"]; }

static NSArray *(*gArguments)(__unsafe_unretained id, SEL);
static NSArray *SMCArguments(__unsafe_unretained id self, SEL _cmd) {
    NSArray *arguments = gArguments(self, _cmd);
    Dl_info caller;
    if (!gPaused || !dladdr(__builtin_return_address(0), &caller) || !caller.dli_fname || !strstr(caller.dli_fname, "/Flutter.framework/")) return arguments;
    return [arguments arrayByAddingObject:@"--start-paused"];
}

void SMCPauseAtStart(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    if ([files fileExistsAtPath:SMCPauseMark()]) { [files removeItemAtPath:SMCPauseMark() error:nil]; return; }
    Method arguments = class_getInstanceMethod(object_getClass(NSProcessInfo.processInfo), @selector(arguments)); // a private subclass
    if (!arguments || ![files createFileAtPath:SMCPauseMark() contents:nil attributes:nil]) return;
    gArguments = (NSArray *(*)(__unsafe_unretained id, SEL))method_setImplementation(arguments, (IMP)SMCArguments);
    gPaused = YES;
}

static void SMCNotPaused(void) {
    gPaused = NO;
    [NSFileManager.defaultManager removeItemAtPath:SMCPauseMark() error:nil];
}

/// Turns the profile on and lets the app go on. Paused, Dart does not answer the first until it does the second: it is
/// left asked, on a thread of its own, and is the first thing done when the app goes on.
static void SMCResume(NSArray *isolates) {
    for (NSDictionary *each in isolates) {
        NSString *isolate = SMCString(SMCDictionary(each)[@"id"]);
        if (isolate) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            SMCAsk(@"ext.dart.io.httpEnableTimelineLogging", @{@"isolateId": isolate, @"enabled": @"true"});
        });
    }
    usleep(50000); // for the question to get there first
    // First the isolates to come (`compute`, plugins): they would stop at their start too.
    SMCAsk(@"setFlag", @{@"name": @"pause_isolates_on_start", @"value": @"false"});
    BOOL going = NO;
    for (NSDictionary *each in isolates) {
        NSString *isolate = SMCString(SMCDictionary(each)[@"id"]);
        if (isolate && SMCAsk(@"resume", @{@"isolateId": isolate})) going = YES;
    }
    if (going) SMCNotPaused(); // or not there yet: the next turn, a fiftieth of a second later
}

/// Reads what is new in the HTTP profile of each isolate, twice a second.
static void SMCReadDart(void) {
    static NSMutableDictionary<NSString *, NSNumber *> *since; // per isolate, on the VM's clock
    static NSMutableDictionary<NSString *, NSMutableSet *> *written;
    if (!since) { since = [NSMutableDictionary dictionary]; written = [NSMutableDictionary dictionary]; }
    NSArray *isolates = SMCArray(SMCAsk(@"getVM", @{})[@"isolates"]);
    if (gPaused) {
        // The engine may have read its arguments before this library was there (the connection code, called late): then
        // nothing is paused, `resume` never works, and the requests must be read all the same.
        static int turns;
        if (isolates.count) SMCResume(isolates);
        if (gPaused && isolates.count && ++turns >= 20) SMCNotPaused();
        return;
    }
    for (NSDictionary *each in isolates) {
        NSString *isolate = SMCString(SMCDictionary(each)[@"id"]);
        if (!isolate) continue;
        if (!since[isolate]) {
            // New (or the app was hot restarted). It keeps no profile until asked to; not ready yet: next time.
            if (!SMCAsk(@"ext.dart.io.httpEnableTimelineLogging", @{@"isolateId": isolate, @"enabled": @"true"})) continue;
            since[isolate] = @0;
            written[isolate] = [NSMutableSet set];
        }
        // Flutter runs its animations on its own clock.
        static NSMutableDictionary<NSString *, NSNumber *> *slowed;
        if (!slowed) slowed = [NSMutableDictionary dictionary];
        BOOL slow = SMCAnimationsSlowed();
        if (slowed[isolate].boolValue != slow
            && SMCAsk(@"ext.flutter.timeDilation", @{@"isolateId": isolate, @"timeDilation": slow ? @"5.0" : @"1.0"})) slowed[isolate] = @(slow);
        NSDictionary *profile = SMCAsk(@"ext.dart.io.getHttpProfile", @{@"isolateId": isolate, @"updatedSince": since[isolate].stringValue});
        if (!profile) continue;
        BOOL waiting = NO;
        for (NSDictionary *request in SMCArray(profile[@"requests"])) {
            NSString *name = SMCString(SMCDictionary(request)[@"id"]);
            if (!name || [written[isolate] containsObject:name]) continue;
            NSDictionary *sent = SMCDictionary(request[@"request"]), *received = SMCDictionary(request[@"response"]);
            // ponytail: one whose answer the app never finishes reading (an endless stream) is not logged.
            if (!received[@"endTime"] && !sent[@"error"] && !received[@"error"]) { waiting = YES; continue; }
            [written[isolate] addObject:name];
            SMCLogDart(isolate, request);
        }
        since[isolate] = profile[@"timestamp"] ?: since[isolate];
        // The profile keeps every body in the app's memory, for good. Emptied now and then, with nothing half way.
        // ponytail: a request started in the instant between both questions is lost.
        if (!waiting && written[isolate].count >= 50) {
            SMCAsk(@"ext.dart.io.clearHttpProfile", @{@"isolateId": isolate});
            [written[isolate] removeAllObjects];
        }
    }
}

void SMCFollowDart(NSURL *service) {
    // Said by the engine itself, and still only this Mac: a token and what the app sent must not go elsewhere.
    if (![service.host isEqualToString:@"127.0.0.1"] || !service.port) return;
    gService = (struct sockaddr_in){.sin_len = sizeof gService, .sin_family = AF_INET, .sin_port = htons(service.port.unsignedShortValue)};
    gService.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    gPath = [service.path hasSuffix:@"/"] ? service.path : [service.path stringByAppendingString:@"/"];
    gDart = dispatch_queue_create("simulacro.dart", DISPATCH_QUEUE_SERIAL);
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gDart);
    // Often at first: the requests of the launch are only kept from the moment the profile is on.
    __block int turns = 0;
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 50, NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        @autoreleasepool { @try { SMCReadDart(); } @catch (NSException *exception) {} }
        if (++turns == 100) dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
    });
    dispatch_resume(timer);
}
