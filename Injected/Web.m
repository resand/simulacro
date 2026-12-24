// Web views of the connected app. WebKit does its networking in another process, out of reach of
// Network.m, so every WKWebView gets a script (Web.js) that reports the console and
// fetch/XMLHttpRequest. The reports go to the same log Simulacro reads.
// As a side effect the web view becomes inspectable from Safari, in case the full inspector is needed.
//
// ponytail: images, CSS, scripts and the load of the page itself are not seen; neither is
// SFSafariViewController (another process). If the app calls removeAllUserScripts, it is lost.
#import <WebKit/WebKit.h>
#import <dlfcn.h>
#import <mach-o/getsect.h>
#import <objc/runtime.h>

void SMCSwap(Class cls, SEL a, SEL b);
void SMCLogAppend(NSDictionary *entry); // SessionLog.m

@interface SMCWeb : NSObject <WKScriptMessageHandler>
@end

static NSString *SMCString(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
static NSDictionary *SMCHeaders(id value) {
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    if ([value isKindOfClass:NSDictionary.class])
        for (id key in value) headers[[key description]] = [value[key] description];
    return headers;
}

@implementation SMCWeb
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    NSDictionary *body = message.body; // built by a page: do not trust the types
    if (![body isKindOfClass:NSDictionary.class]) return;
    NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"";
    NSNumber *time = @(NSDate.date.timeIntervalSince1970);
    if ([body[@"kind"] isEqual:@"console"]) {
        SMCLogAppend(@{@"app": app, @"time": time, @"console": @{
            @"level": SMCString(body[@"level"]), @"message": SMCString(body[@"message"]), @"page": SMCString(body[@"page"])}});
    } else if ([body[@"kind"] isEqual:@"net"]) {
        NSNumber *(^number)(id) = ^(id value) { return [value isKindOfClass:NSNumber.class] ? @([value integerValue]) : @0; };
        SMCLogAppend(@{
            @"app": app, @"time": time, @"source": @"web",
            @"method": SMCString(body[@"method"]), @"url": SMCString(body[@"url"]),
            @"requestHeaders": SMCHeaders(body[@"requestHeaders"]), @"requestBody": SMCString(body[@"requestBody"]),
            @"status": number(body[@"status"]), @"responseHeaders": SMCHeaders(body[@"responseHeaders"]),
            @"responseBody": SMCString(body[@"responseBody"]), @"error": SMCString(body[@"error"]), @"ms": number(body[@"ms"]),
        });
    }
}
@end

/// Web.js travels inside the library, in a section of its own (see build.sh).
static NSString *SMCScript(void) {
    Dl_info info;
    unsigned long size = 0;
    if (!dladdr((void *)SMCScript, &info)) return nil;
    uint8_t *data = getsectiondata((const struct mach_header_64 *)info.dli_fbase, "__TEXT", "__smc_webjs", &size);
    return data ? [[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding] : nil;
}

static const void *kPrepared = &kPrepared;

static void SMCPrepare(WKWebView *web) {
    if (!web) return;
    web.inspectable = YES;
    // Several web views can share a controller, and registering the same name twice throws an exception.
    WKUserContentController *controller = web.configuration.userContentController;
    if (objc_getAssociatedObject(controller, kPrepared)) return;
    objc_setAssociatedObject(controller, kPrepared, @YES, OBJC_ASSOCIATION_RETAIN);
    static SMCWeb *handler;
    static NSString *script;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ handler = [SMCWeb new]; script = SMCScript(); });
    if (!script) { NSLog(@"Simulacro: Web.js is missing from the library"); return; }
    [controller addScriptMessageHandler:handler name:@"simulacro"];
    [controller addUserScript:[[WKUserScript alloc] initWithSource:script
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:NO]];
}

@implementation WKWebView (Simulacro)
- (instancetype)smc_initWithFrame:(CGRect)frame configuration:(WKWebViewConfiguration *)configuration {
    WKWebView *web = [self smc_initWithFrame:frame configuration:configuration];
    SMCPrepare(web);
    return web;
}
- (instancetype)smc_initWithCoder:(NSCoder *)coder {
    WKWebView *web = [self smc_initWithCoder:coder];
    SMCPrepare(web);
    return web;
}
@end

void SMCWebInstall(void) {
    SMCSwap(WKWebView.class, @selector(initWithFrame:configuration:), @selector(smc_initWithFrame:configuration:));
    SMCSwap(WKWebView.class, @selector(initWithCoder:), @selector(smc_initWithCoder:));
}
