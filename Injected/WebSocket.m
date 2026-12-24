// WebSocket messages of the connected app. NSURLProtocol never sees them, so the task's own send and receive
// methods are wrapped, and each message becomes a line of the session log with origin "websocket <url>".
//
// ponytail: messages go to the log, not to a list per connection; text is cut at 16 KB and binary is noted as its
// size. Only URLSessionWebSocketTask: a socket opened with Network.framework or a third-party library that
// brings its own implementation is not seen.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

void SMCLogAppend(NSDictionary *entry); // SessionLog.m

#define SMC_WS_MAX (16 * 1024)

static void SMCWSLog(NSURLSessionTask *task, NSString *level, NSString *text) {
    NSString *url = task.originalRequest.URL.absoluteString ?: @"";
    SMCLogAppend(@{@"app": NSBundle.mainBundle.bundleIdentifier ?: @"", @"time": @(NSDate.date.timeIntervalSince1970),
                   @"console": @{@"level": level, @"message": text, @"page": @"",
                                 @"origin": [@"websocket " stringByAppendingString:url]}});
}

static NSString *SMCWSText(NSURLSessionWebSocketMessage *message) {
    if (message.type != NSURLSessionWebSocketMessageTypeString)
        return [NSString stringWithFormat:@"<%lu binary bytes>", (unsigned long)message.data.length];
    NSString *text = message.string ?: @"";
    if (text.length <= SMC_WS_MAX) return text;
    return [[text substringToIndex:SMC_WS_MAX] stringByAppendingFormat:@"… (%lu characters in total)", (unsigned long)text.length];
}

/// The method as the concrete task class resolves it. Both selectors belong to web socket tasks only, so replacing
/// the implementation wherever it lives touches no other kind of task.
static void SMCWSWrap(Class cls, SEL selector, id (^make)(IMP original)) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))));
}

__attribute__((constructor)) static void SMCWSInstall(void) {
    // The class that really runs is private; ask a task that is never started what it is. Later, on the main
    // queue: creating a session while the app's libraries are still loading is asking for trouble.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
        NSURLSessionWebSocketTask *probe = [session webSocketTaskWithURL:[NSURL URLWithString:@"ws://localhost"]];
        Class cls = object_getClass(probe);
        [probe cancel];
        [session invalidateAndCancel];
        if (!cls) return;

        SEL send = @selector(sendMessage:completionHandler:);
        SMCWSWrap(cls, send, ^id(IMP original) {
            return ^(NSURLSessionWebSocketTask *task, NSURLSessionWebSocketMessage *message, void (^done)(NSError *)) {
                SMCWSLog(task, @"info", [@"↑ " stringByAppendingString:SMCWSText(message)]);
                ((void (*)(id, SEL, id, id))original)(task, send, message, ^(NSError *error) {
                    if (error) SMCWSLog(task, @"error", [@"↑ failed: " stringByAppendingString:error.localizedDescription]);
                    if (done) done(error);
                });
            };
        });
        SEL receive = @selector(receiveMessageWithCompletionHandler:);
        SMCWSWrap(cls, receive, ^id(IMP original) {
            return ^(NSURLSessionWebSocketTask *task, void (^done)(NSURLSessionWebSocketMessage *, NSError *)) {
                ((void (*)(id, SEL, id))original)(task, receive, ^(NSURLSessionWebSocketMessage *message, NSError *error) {
                    if (message) SMCWSLog(task, @"info", [@"↓ " stringByAppendingString:SMCWSText(message)]);
                    // A receive left waiting when the app itself closes ends in "cancelled": that is not news.
                    else if (error && error.code != NSURLErrorCancelled)
                        SMCWSLog(task, @"error", [@"closed: " stringByAppendingString:error.localizedDescription]);
                    if (done) done(message, error);
                });
            };
        });
        SEL close = @selector(cancelWithCloseCode:reason:);
        SMCWSWrap(cls, close, ^id(IMP original) {
            return ^(NSURLSessionWebSocketTask *task, NSURLSessionWebSocketCloseCode code, NSData *reason) {
                SMCWSLog(task, @"info", [NSString stringWithFormat:@"closed by the app (code %ld)", (long)code]);
                ((void (*)(id, SEL, NSInteger, id))original)(task, close, code, reason);
            };
        });
    });
}
