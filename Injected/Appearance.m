// Light/dark mode in the connected app. On some simulators the setting changes (with simctl
// or from Device Hub) but the system does not propagate it to apps: the screen stays as it
// was. Here the simulator's real setting is read and, only if the system has not applied it,
// it is forced window by window. When the system does apply it, nothing is touched.
// ponytail: polls every half second; while forcing, it overwrites any overrideUserInterfaceStyle
// the app had set on its windows.
#import <UIKit/UIKit.h>

static void SMCApplyAppearance(void) {
    static BOOL forced;
    CFStringRef domain = CFSTR("com.apple.uikitservices.userInterfaceStyleMode");
    CFPreferencesAppSynchronize(domain);
    NSNumber *mode = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("UserInterfaceStyleMode"), domain));
    if (![mode isKindOfClass:NSNumber.class]) return;
    // 1 = light, 2 = dark; other values (automatic) are left to the system.
    UIUserInterfaceStyle wanted = mode.intValue == 2 ? UIUserInterfaceStyleDark : mode.intValue == 1 ? UIUserInterfaceStyleLight : UIUserInterfaceStyleUnspecified;
    BOOL stale = wanted != UIUserInterfaceStyleUnspecified && UIScreen.mainScreen.traitCollection.userInterfaceStyle != wanted;
    if (!stale && !forced) return;
    forced = stale;
    UIUserInterfaceStyle style = stale ? wanted : UIUserInterfaceStyleUnspecified;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows)
            if (window.overrideUserInterfaceStyle != style) window.overrideUserInterfaceStyle = style;
    }
}

void SMCAppearanceInstall(void) {
    // An app that is always light (or always dark) says so here, and forcing the simulator's setting on it would show
    // it as it never looks.
    if ([@[@"Light", @"Dark"] containsObject:[NSBundle.mainBundle objectForInfoDictionaryKey:@"UIUserInterfaceStyle"] ?: @""]) return;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(timer, ^{ SMCApplyAppearance(); });
    dispatch_resume(timer);
    static dispatch_source_t keep;
    keep = timer;
}
