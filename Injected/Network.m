// Simulacro's network monitor. A custom NSURLProtocol sees every HTTP(S) request made through
// URLSession, forwards it through an internal session and appends request and response as
// one JSON line to the session log (SessionLog.m), which Simulacro reads on the Mac. A request matching a
// mocked-response rule is answered here and never sent.
//
// ponytail: URLSession with data tasks only. Not covered: background sessions,
// WebSocket, WKWebView and traffic that bypasses URLSession (Dart's HttpClient).
// Authentication challenges and the app delegate's pinning never reach the app:
// the internal session uses default validation. Nor does the session's cache policy reach us: the shared
// cache may answer an app that turned caching off. The upload body is read whole
// into memory. Extend when a real app needs it.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "OwnFile.h"

#define SMC_NETWORK_MAX (256 * 1024) // cap on the body that gets logged; the app receives everything

#define SMC_NETWORK_MODE "/tmp/simulacro-network-mode" // written by Simulacro: "<latency ms> <KB/s> <% of failures>"

void SMCSwap(Class cls, SEL a, SEL b);

/// Network condition chosen in the panel; no file means normal network. Read on every request.
// ponytail: speed is imitated by sleeping according to the bytes received (download only, not upload),
// and it only affects what goes through this protocol. A real limiter would sit at system level.
void SMCMode(int *latency, int *kbps, int *failures) {
    *latency = *kbps = *failures = 0;
    struct stat info;
    FILE *file = SMCOwnFile(SMC_NETWORK_MODE, &info) ? fopen(SMC_NETWORK_MODE, "r") : NULL;
    if (!file) return;
    char keep[8] = "";
    fscanf(file, "%d %d %d %7s", latency, kbps, failures, keep);
    fclose(file);
    // The panel keeps touching its file; one it stopped touching was left behind by a Simulacro that died, and
    // would keep the app offline for good. The command line writes "keep" because nothing is running to touch it.
    if (strcmp(keep, "keep") != 0 && time(NULL) - info.st_mtime >= 10) {
        *latency = *kbps = *failures = 0;
        return;
    }
    // The file can hold anything: a negative latency would wrap into a wait that never ends.
    *latency = MAX(0, MIN(*latency, 60000));
    *kbps = MAX(0, *kbps);
    *failures = MAX(0, MIN(*failures, 100));
}
static NSString *const kMark = @"simulacro.network";

#define SMC_MOCKS "/tmp/simulacro-mocks.json" // written by Simulacro: [{"method", "pattern", "status", "body", "contentType"}]

/// The pattern's pieces between `*` must appear in the URL in that order; a pattern without `*` is "URL contains".
static BOOL SMCMatches(NSString *url, NSString *pattern) {
    NSUInteger from = 0;
    for (NSString *piece in [pattern componentsSeparatedByString:@"*"]) {
        if (!piece.length) continue;
        NSRange found = [url rangeOfString:piece options:0 range:NSMakeRange(from, url.length - from)];
        if (found.location == NSNotFound) return NO;
        from = NSMaxRange(found);
    }
    return YES;
}

/// The first mocked-response rule that matches the request, or nil. Read on every request, so rules apply at once.
// ponytail: the file is read and parsed per request; cache it by content if it shows in apps with heavy traffic.
static NSDictionary *SMCMock(NSURLRequest *request) {
    struct stat info;
    // Like the mode files: rules Simulacro stopped touching were left behind, and would keep faking answers for good.
    // The file can hold anything, so its size is capped and every field is type-checked before use.
    if (!SMCOwnFile(SMC_MOCKS, &info) || time(NULL) - info.st_mtime >= 10 || info.st_size > 4 * 1024 * 1024) return nil;
    NSData *data = [NSData dataWithContentsOfFile:@SMC_MOCKS];
    NSArray *rules = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![rules isKindOfClass:NSArray.class]) return nil;
    NSString *url = request.URL.absoluteString ?: @"", *method = request.HTTPMethod ?: @"GET";
    for (NSDictionary *rule in rules) {
        if (![rule isKindOfClass:NSDictionary.class]) continue;
        NSString *wanted = rule[@"method"], *pattern = rule[@"pattern"];
        if (![pattern isKindOfClass:NSString.class] || !pattern.length) continue;
        if ([wanted isKindOfClass:NSString.class] && wanted.length && [wanted caseInsensitiveCompare:method] != NSOrderedSame) continue;
        if (SMCMatches(url, pattern)) return rule;
    }
    return nil;
}

/// Body text for the log: UTF-8 if it is, or a note with the size.
NSString *SMCBodyText(NSData *data, NSUInteger total) {
    if (!data.length) return @"";
    NSString *text = nil;
    // Cutting at the cap can split a character: try dropping up to 3 bytes.
    for (NSUInteger cut = 0; cut < 4 && cut < data.length && !text; cut++)
        text = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, data.length - cut)] encoding:NSUTF8StringEncoding];
    if (!text) return [NSString stringWithFormat:@"<%lu binary bytes>", (unsigned long)total];
    if (total > data.length) text = [text stringByAppendingFormat:@"\n… (%lu bytes in total)", (unsigned long)total];
    return text;
}

void SMCLogAppend(NSDictionary *entry); // SessionLog.m

@interface SMCNetwork : NSURLProtocol <NSURLSessionDataDelegate>
@end

@implementation SMCNetwork {
    NSURLSession *_session;
    NSData *_body;
    NSMutableData *_data;
    NSUInteger _total;
    NSURLResponse *_response;
    CFAbsoluteTime _start;
    BOOL _stopped, _redirected, _finished, _mocked;
    int _kbps;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    NSString *scheme = request.URL.scheme.lowercaseString;
    return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])
        && ![NSURLProtocol propertyForKey:kMark inRequest:request];
}

+ (BOOL)canInitWithTask:(NSURLSessionTask *)task {
    if ([task isKindOfClass:NSURLSessionWebSocketTask.class] || [task isKindOfClass:NSURLSessionStreamTask.class]) return NO;
    return task.currentRequest && [self canInitWithRequest:task.currentRequest];
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }

/// The configuration used to send the request on. Being one object, every request shares its cookies and cache.
+ (NSURLSessionConfiguration *)forwardingConfiguration {
    static NSURLSessionConfiguration *configuration;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ configuration = NSURLSessionConfiguration.defaultSessionConfiguration; });
    return configuration;
}

- (void)startLoading {
    NSMutableURLRequest *request = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kMark inRequest:request]; // so we do not intercept ourselves
    // Inside an NSURLProtocol the body usually arrives as a stream, not as HTTPBody.
    _body = request.HTTPBody;
    _data = [NSMutableData data];
    _start = CFAbsoluteTimeGetCurrent();
    // The app's own task keeps its timeout, which cannot be seen from here: without this the forwarded copy gave up
    // after the default 60 seconds, however long the app had asked to wait.
    request.timeoutInterval = 7 * 24 * 3600;
    if (_body || !request.HTTPBodyStream) return [self send:request];
    // This thread is the one every request of the app starts on, and the app may write its stream slowly, or wait for
    // another answer before going on: read here, it stopped all of the app's networking.
    // ponytail: if the app cancels and never closes its end, this one read stays waiting for as long as the app runs.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        NSInputStream *stream = request.HTTPBodyStream;
        NSMutableData *body = [NSMutableData data];
        uint8_t buffer[16384];
        [stream open];
        NSInteger read;
        while (!self->_stopped && (read = [stream read:buffer maxLength:sizeof buffer]) > 0) [body appendBytes:buffer length:read];
        [stream close];
        self->_body = body;
        request.HTTPBody = body;
        [self send:request];
    });
}

- (void)send:(NSMutableURLRequest *)request {
    int latency, failures;
    SMCMode(&latency, &_kbps, &failures);
    BOOL fail = failures > 0 && arc4random_uniform(100) < (uint32_t)failures;
    // A simulated failure wins over a mocked response (offline is offline); the simulated latency applies to both.
    NSDictionary *mock = fail ? nil : SMCMock(request);
    NSURLSessionTask *task = nil;
    if (!mock) { // a mocked request never reaches the network: no session is created for it
        // ponytail: one session per request; share a single one if it shows in apps with heavy traffic.
        @synchronized (self) { // the app may cancel while its body is still being read
            if (_stopped) return;
            _session = [NSURLSession sessionWithConfiguration:[self.class forwardingConfiguration] delegate:self delegateQueue:nil];
            task = [_session dataTaskWithRequest:request];
        }
    }
    int64_t wait = latency; // the rule's own delay goes on top of the simulated network's
    if ([mock[@"delay"] isKindOfClass:NSNumber.class]) wait += MAX(0, MIN(60000, [mock[@"delay"] longLongValue]));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, wait * (int64_t)NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        if (self->_stopped) return;
        if (mock) return [self answerWithMock:mock];
        if (!fail) return [task resume];
        // 100 % failures = offline; less = unstable network that drops.
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain
                                             code:failures >= 100 ? NSURLErrorNotConnectedToInternet : NSURLErrorNetworkConnectionLost
                                         userInfo:@{NSLocalizedDescriptionKey: failures >= 100 ? @"No connection (simulated by Simulacro)" : @"Connection lost (simulated by Simulacro)",
                                                    NSURLErrorFailingURLErrorKey: request.URL ?: NSNull.null}];
        self->_finished = YES; // cancelling the task below also reports a "cancelled" completion: it is ignored
        [self->_session invalidateAndCancel];
        [self logTask:nil error:error];
        [self.client URLProtocol:self didFailWithError:error];
    });
}

/// Answers with the rule's status and body instead of asking the server.
- (void)answerWithMock:(NSDictionary *)mock {
    NSString *text = [mock[@"body"] isKindOfClass:NSString.class] ? mock[@"body"] : @"";
    NSString *type = [mock[@"contentType"] isKindOfClass:NSString.class] && [mock[@"contentType"] length] ? mock[@"contentType"] : @"application/json";
    NSInteger status = [mock[@"status"] isKindOfClass:NSNumber.class] ? [mock[@"status"] integerValue] : 200;
    if (status < 100 || status > 599) status = 200;
    NSData *body = [text dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data;
    NSMutableDictionary<NSString *, NSString *> *fields = [NSMutableDictionary dictionary];
    NSDictionary *own = [mock[@"headers"] isKindOfClass:NSDictionary.class] ? mock[@"headers"] : nil;
    for (id name in own) {
        if (![name isKindOfClass:NSString.class] || ![own[name] isKindOfClass:NSString.class]) continue;
        // These two describe the body as it is sent: they are set below.
        if ([name caseInsensitiveCompare:@"Content-Type"] == NSOrderedSame || [name caseInsensitiveCompare:@"Content-Length"] == NSOrderedSame) continue;
        fields[name] = own[name];
    }
    fields[@"Content-Type"] = type;
    fields[@"Content-Length"] = @(body.length).stringValue;
    _response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL ?: [NSURL URLWithString:@"about:blank"]
                                            statusCode:status
                                           HTTPVersion:@"HTTP/1.1"
                                          headerFields:fields];
    _total = body.length;
    [_data appendData:[body subdataWithRange:NSMakeRange(0, MIN(body.length, (NSUInteger)SMC_NETWORK_MAX))]];
    _mocked = _finished = YES;
    [self logTask:nil error:nil];
    [self.client URLProtocol:self didReceiveResponse:_response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:body];
    [self.client URLProtocolDidFinishLoading:self];
}

- (void)stopLoading {
    @synchronized (self) {
        _stopped = YES;
        [_session invalidateAndCancel];
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // The redirect is handed back to the system: the app follows it and it comes through here again as another request.
    NSMutableURLRequest *next = [request mutableCopy];
    [NSURLProtocol removePropertyForKey:kMark inRequest:next];
    _redirected = YES;
    _response = response;
    [self logTask:task error:nil];
    [self.client URLProtocol:self wasRedirectedToRequest:next redirectResponse:response];
    completionHandler(nil);
    [task cancel];
    // An app may decline the redirect to read where it leads (signing in with OAuth): then this response is its answer,
    // and without it the request hung until its timeout. When the app follows it, the system ignores these two.
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocolDidFinishLoading:self];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    _response = response;
    if (_stopped) return completionHandler(NSURLSessionResponseCancel); // the client must not hear from us after stopLoading
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    _total += data.length;
    if (_data.length < SMC_NETWORK_MAX) [_data appendData:[data subdataWithRange:NSMakeRange(0, MIN(data.length, SMC_NETWORK_MAX - _data.length))]];
    if (_kbps > 0) usleep((useconds_t)MIN(data.length * 1000000ull / (_kbps * 1024ull), 30000000ull)); // this request's own queue
    if (!_stopped) [self.client URLProtocol:self didLoadData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    [session finishTasksAndInvalidate];
    if (_redirected || _finished) return;
    // The app's timeout reaches us as a cancellation, with nothing to tell it by but the time gone without an answer.
    // ponytail: a shorter timeout set on the session is still logged as cancelled: only the request's can be seen.
    if (_stopped && !_response && error.code == NSURLErrorCancelled && CFAbsoluteTimeGetCurrent() - _start >= self.request.timeoutInterval)
        error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:@{NSLocalizedDescriptionKey: @"The request timed out."}];
    [self logTask:task error:error];
    if (_stopped) return; // the app cancelled: it no longer expects anything
    if (error) [self.client URLProtocol:self didFailWithError:error];
    else [self.client URLProtocolDidFinishLoading:self];
}

- (void)logTask:(NSURLSessionTask *)task error:(NSError *)error {
    NSHTTPURLResponse *http = [_response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)_response : nil;
    NSMutableDictionary *responseHeaders = [NSMutableDictionary dictionary];
    for (id key in http.allHeaderFields) responseHeaders[[key description]] = [http.allHeaderFields[key] description];
    NSData *body = _body.length > SMC_NETWORK_MAX ? [_body subdataWithRange:NSMakeRange(0, SMC_NETWORK_MAX)] : _body;
    SMCLogAppend(@{
        @"app": NSBundle.mainBundle.bundleIdentifier ?: @"",
        @"time": @(NSDate.date.timeIntervalSince1970),
        @"method": self.request.HTTPMethod ?: @"GET",
        @"url": self.request.URL.absoluteString ?: @"",
        // ponytail: the headers the system adds when sending (User-Agent, cookies) are missing.
        @"requestHeaders": (task.currentRequest ?: self.request).allHTTPHeaderFields ?: @{},
        @"requestBody": SMCBodyText(body, _body.length),
        @"status": @(http.statusCode),
        @"responseHeaders": responseHeaders,
        @"responseBody": SMCBodyText(_data, _total),
        @"error": error.localizedDescription ?: @"",
        @"errorDomain": error.domain ?: @"",
        @"errorCode": @(error.code),
        @"ms": @((NSInteger)((CFAbsoluteTimeGetCurrent() - _start) * 1000)),
        @"mocked": @(_mocked), // answered by a rule: the monitor must not show it as a real response
    });
}
@end

/// For the app's ephemeral sessions: forwards through an ephemeral configuration, so their cookies and cache stay
/// in memory and out of the shared stores, as the app asked.
// ponytail: all ephemeral sessions of the app share one in-memory store, and a configuration with its own cookie
// storage is not honored (a protocol cannot see the configuration of the session that created it).
@interface SMCNetworkEphemeral : SMCNetwork
@end
@implementation SMCNetworkEphemeral
+ (NSURLSessionConfiguration *)forwardingConfiguration {
    static NSURLSessionConfiguration *configuration;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration; });
    return configuration;
}
@end

// Sessions with their own configuration ignore globally registered protocols:
// ours has to be added to every configuration that gets created.
@implementation NSURLSessionConfiguration (Simulacro)
static NSURLSessionConfiguration *SMCWithNetwork(NSURLSessionConfiguration *configuration, Class protocol) {
    configuration.protocolClasses = [@[protocol] arrayByAddingObjectsFromArray:configuration.protocolClasses ?: @[]];
    return configuration;
}
+ (NSURLSessionConfiguration *)smc_defaultSessionConfiguration { return SMCWithNetwork([self smc_defaultSessionConfiguration], SMCNetwork.class); }
+ (NSURLSessionConfiguration *)smc_ephemeralSessionConfiguration { return SMCWithNetwork([self smc_ephemeralSessionConfiguration], SMCNetworkEphemeral.class); }
@end

void SMCNetworkInstall(void) {
    [NSURLProtocol registerClass:SMCNetwork.class]; // covers URLSession.shared
    Class meta = object_getClass(NSURLSessionConfiguration.class);
    SMCSwap(meta, @selector(defaultSessionConfiguration), @selector(smc_defaultSessionConfiguration));
    SMCSwap(meta, @selector(ephemeralSessionConfiguration), @selector(smc_ephemeralSessionConfiguration));
}
