// Simulacro's camera for the system's own camera screens: UIImagePickerController and VisionKit's document scanner
// (VNDocumentCameraViewController). The first captures through private paths the library does not intercept (it shows
// gray); the second does use the simulated camera, but expects its frames turned as a sensor gives them, marks the wrong
// edges and never finishes. So both get our own screen, which shows the same frames and delivers the photo or the movie to
// the app's delegate.
//
// ponytail: fixed 3:4 portrait framing, no flash, button to turn the camera, second look at what was taken, editing
// (allowsEditing returns the same image) or cameraOverlayView. A scan is one page, as framed: no edges are
// looked for or straightened.
#import <UIKit/UIKit.h>
#import <VisionKit/VisionKit.h> // for its types: the framework is not linked, only used in an app that brings it
#import <objc/message.h>
#import <objc/runtime.h>
#import "Movie.h"

void SMCSwap(Class cls, SEL a, SEL b);
CGImageRef SMCCopyCurrentImage(void); // Camera.m

@interface SMCPickerCamera : UIViewController
@property (nonatomic, copy) void (^taken)(UIImage *image);
@property (nonatomic, copy) void (^cancelled)(void);
/// Set by a picker that takes movies: what it records goes here instead of a photo going to `taken`.
@property (nonatomic, copy) void (^recorded)(NSURL *movie);
@property (nonatomic) BOOL choosesPhotos; // it takes both: a control on top switches between them
@property (nonatomic) BOOL startsInVideo;
@property (nonatomic) NSTimeInterval longest; // of a movie, in seconds; 0 is no limit
@end

@implementation SMCPickerCamera {
    UIView *_preview;
    UIButton *_shutter, *_cancel;
    UISegmentedControl *_kind;
    UILabel *_time;
    CADisplayLink *_link;
    SMCMovie *_movie;
}

- (BOOL)takesMovie { return self.recorded && (!_kind || _kind.selectedSegmentIndex == 1); }

/// White for a photo; red for a movie, and a square with "Stop" while it records.
- (void)showShutter {
    BOOL movie = [self takesMovie];
    _shutter.backgroundColor = movie ? UIColor.systemRedColor : UIColor.whiteColor;
    _shutter.layer.cornerRadius = _movie ? 12 : 36;
    _shutter.accessibilityLabel = _movie ? @"Stop" : movie ? @"Record Video" : @"Take Photo";
    _time.hidden = !movie;
    _kind.hidden = _movie != nil;
    int seconds = CMTimeGetSeconds(_movie ? _movie.duration : kCMTimeZero);
    _time.text = [NSString stringWithFormat:@"%02d:%02d", seconds / 60, seconds % 60];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    _preview = [UIView new];
    _preview.layer.contentsGravity = kCAGravityResizeAspectFill;
    _preview.layer.masksToBounds = YES;
    [self.view addSubview:_preview];

    _shutter = [UIButton buttonWithType:UIButtonTypeCustom];
    _shutter.layer.borderWidth = 4;
    _shutter.layer.borderColor = [UIColor colorWithWhite:0.6 alpha:1].CGColor;
    _shutter.accessibilityIdentifier = @"simulacro.shutter";
    [_shutter addTarget:self action:@selector(shoot) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_shutter];

    _cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    // "Cancel" in the simulator's language, taken from UIKit's translations.
    [_cancel setTitle:[[NSBundle bundleForClass:UIButton.class] localizedStringForKey:@"Cancel" value:@"Cancel" table:nil] forState:UIControlStateNormal];
    _cancel.tintColor = UIColor.whiteColor;
    _cancel.titleLabel.font = [UIFont systemFontOfSize:18];
    [_cancel addTarget:self action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_cancel];

    _time = [UILabel new];
    _time.textColor = UIColor.whiteColor;
    _time.textAlignment = NSTextAlignmentCenter;
    _time.font = [UIFont monospacedDigitSystemFontOfSize:18 weight:UIFontWeightRegular];
    [self.view addSubview:_time];
    if (self.recorded && self.choosesPhotos) {
        UIImage *photo = [UIImage systemImageNamed:@"camera"], *video = [UIImage systemImageNamed:@"video"];
        photo.accessibilityLabel = @"Photo";
        video.accessibilityLabel = @"Video";
        _kind = [[UISegmentedControl alloc] initWithItems:@[photo, video]];
        _kind.selectedSegmentIndex = self.startsInVideo ? 1 : 0;
        _kind.accessibilityIdentifier = @"simulacro.kind";
        _kind.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [_kind addTarget:self action:@selector(showShutter) forControlEvents:UIControlEventValueChanged];
        [self.view addSubview:_kind];
    }
    [self showShutter];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat controls = 120, width = bounds.size.width;
    CGFloat available = bounds.size.height - safe.top - safe.bottom - controls;
    CGFloat height = MIN(width * 4 / 3, available);
    _preview.frame = CGRectMake(0, safe.top + (available - height) / 2, width, height);
    CGFloat centerY = bounds.size.height - safe.bottom - controls / 2;
    _shutter.frame = CGRectMake(width / 2 - 36, centerY - 36, 72, 72);
    _cancel.frame = CGRectMake(16, centerY - 22, 100, 44);
    _time.frame = CGRectMake(width - 116, centerY - 22, 100, 44);
    _kind.frame = CGRectMake(width / 2 - 60, safe.top + 8, 120, 32);
    // As a view added by hand, viewWillAppear/viewDidDisappear do not always arrive: the refresh
    // starts here and stops by itself when the view leaves the window (see refresh).
    if (!_link && self.view.window) {
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(refresh)];
        _link.preferredFramesPerSecond = 30;
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

/// The current frame cropped to 3:4 portrait, like a photo taken with the phone upright.
- (CGImageRef)copyFrame CF_RETURNS_RETAINED {
    CGImageRef full = SMCCopyCurrentImage();
    if (!full) return NULL;
    size_t width = CGImageGetWidth(full), height = CGImageGetHeight(full), wanted = height * 3 / 4;
    if (wanted >= width) return full;
    CGImageRef cropped = CGImageCreateWithImageInRect(full, CGRectMake((width - wanted) / 2, 0, wanted, height));
    CGImageRelease(full);
    return cropped;
}

- (void)refresh {
    if (!self.viewIfLoaded.window) { // the display link retains its target: release it on disappearing
        [_link invalidate];
        _link = nil;
        [self dropMovie]; // closed by the app halfway through
        return;
    }
    CGImageRef image = [self copyFrame];
    _preview.layer.contents = (__bridge id)image;
    if (_movie) {
        [_movie appendImage:image];
        [self showShutter];
        if (_movie.error || (self.longest > 0 && CMTimeGetSeconds(_movie.duration) >= self.longest)) [self shoot];
    }
    CGImageRelease(image);
}

- (void)dropMovie {
    if (!_movie) return;
    NSURL *url = _movie.url;
    _movie.finished = ^(NSError *error) { [NSFileManager.defaultManager removeItemAtURL:url error:nil]; };
    [_movie finishBecause:nil];
    _movie = nil;
}

/// Starts recording, or ends it and hands the movie over.
- (void)record {
    if (_movie) {
        SMCMovie *movie = _movie;
        NSURL *url = movie.url;
        _movie = nil;
        _shutter.enabled = NO; // until the file is ready: one movie is all the app expects
        __weak SMCPickerCamera *camera = self;
        movie.finished = ^(NSError *error) {
            [camera shutterIsBack];
            if (!error && camera.recorded) camera.recorded(url);
        };
        [movie finishBecause:nil];
    } else {
        CGImageRef frame = [self copyFrame];
        if (!frame) return;
        NSString *name = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"MOV"];
        CMVideoDimensions size = {(int32_t)CGImageGetWidth(frame), (int32_t)CGImageGetHeight(frame)};
        _movie = [[SMCMovie alloc] initWithURL:[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]] size:size];
        [_movie appendImage:frame];
        CGImageRelease(frame);
    }
    [self showShutter];
}

- (void)shutterIsBack { _shutter.enabled = YES; }

- (void)shoot {
    if ([self takesMovie]) return [self record];
    CGImageRef frame = [self copyFrame];
    if (!frame) return;
    UIImage *image = [UIImage imageWithCGImage:frame];
    CGImageRelease(frame);
    if (self.taken) self.taken(image);
}

- (void)cancel {
    [self dropMovie];
    if (self.cancelled) self.cancelled();
}
@end

static void SMCShowCamera(SMCPickerCamera *camera, UIViewController *inside) {
    [inside addChildViewController:camera];
    camera.view.frame = inside.view.bounds;
    camera.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [inside.view addSubview:camera.view];
    [camera didMoveToParentViewController:inside];
}

static char kMediaTypes, kCaptureMode;

@implementation UIImagePickerController (Simulacro)
+ (BOOL)smc_isSourceTypeAvailable:(UIImagePickerControllerSourceType)type {
    return type == UIImagePickerControllerSourceTypeCamera || [self smc_isSourceTypeAvailable:type];
}
+ (BOOL)smc_isCameraDeviceAvailable:(UIImagePickerControllerCameraDevice)device { return YES; }
+ (NSArray<NSString *> *)smc_availableMediaTypesForSourceType:(UIImagePickerControllerSourceType)type {
    return type == UIImagePickerControllerSourceTypeCamera ? @[@"public.image", @"public.movie"] : [self smc_availableMediaTypesForSourceType:type];
}
+ (NSArray<NSNumber *> *)smc_availableCaptureModesForCameraDevice:(UIImagePickerControllerCameraDevice)device {
    return @[@(UIImagePickerControllerCameraCaptureModePhoto), @(UIImagePickerControllerCameraCaptureModeVideo)];
}

// UIKit checks both against a list of its own, where the simulator has no camera that records: it throws at a movie, or
// drops it in silence if the app asked before choosing the camera. What was asked for is remembered here.
- (void)smc_setMediaTypes:(NSArray<NSString *> *)types {
    NSArray *ours = [types filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN {'public.image', 'public.movie'}"]];
    objc_setAssociatedObject(self, &kMediaTypes, ours.count ? ours : nil, OBJC_ASSOCIATION_RETAIN);
    if (self.sourceType != UIImagePickerControllerSourceTypeCamera || !ours.count) return [self smc_setMediaTypes:types];
    @try { [self smc_setMediaTypes:types]; } @catch (NSException *exception) {}
}
- (NSArray<NSString *> *)smc_mediaTypes {
    NSArray *asked = self.sourceType == UIImagePickerControllerSourceTypeCamera ? objc_getAssociatedObject(self, &kMediaTypes) : nil;
    return asked ?: [self smc_mediaTypes];
}
- (void)smc_setCameraCaptureMode:(UIImagePickerControllerCameraCaptureMode)mode {
    if (mode == UIImagePickerControllerCameraCaptureModeVideo && ![self.mediaTypes containsObject:@"public.movie"])
        return [self smc_setCameraCaptureMode:mode]; // the app's mistake, and the same exception as on an iPhone
    objc_setAssociatedObject(self, &kCaptureMode, @(mode), OBJC_ASSOCIATION_RETAIN);
}
- (UIImagePickerControllerCameraCaptureMode)smc_cameraCaptureMode {
    NSNumber *asked = objc_getAssociatedObject(self, &kCaptureMode);
    return asked ? asked.integerValue : [self smc_cameraCaptureMode];
}

- (void)smc_took:(UIImage *)image {
    NSMutableDictionary *info = [@{UIImagePickerControllerMediaType: @"public.image", UIImagePickerControllerOriginalImage: image} mutableCopy];
    if (self.allowsEditing) info[UIImagePickerControllerEditedImage] = image;
    [self smc_deliver:info];
}
- (void)smc_deliver:(NSDictionary *)info {
    id<UIImagePickerControllerDelegate> delegate = (id)self.delegate;
    if ([delegate respondsToSelector:@selector(imagePickerController:didFinishPickingMediaWithInfo:)])
        [delegate imagePickerController:self didFinishPickingMediaWithInfo:info];
    else [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}
- (void)smc_cancelled {
    id<UIImagePickerControllerDelegate> delegate = (id)self.delegate;
    if ([delegate respondsToSelector:@selector(imagePickerControllerDidCancel:)]) [delegate imagePickerControllerDidCancel:self];
    else [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)smc_installCamera {
    if (self.sourceType != UIImagePickerControllerSourceTypeCamera) return;
    for (UIViewController *child in self.childViewControllers) if ([child isKindOfClass:SMCPickerCamera.class]) return;
    // On top of the system camera, without removing it: taking it off the stack tells the delegate about a cancellation.
    SMCPickerCamera *camera = [SMCPickerCamera new];
    __weak UIImagePickerController *picker = self;
    camera.taken = ^(UIImage *image) { [picker smc_took:image]; };
    camera.cancelled = ^{ [picker smc_cancelled]; };
    if ([self.mediaTypes containsObject:@"public.movie"]) {
        camera.choosesPhotos = [self.mediaTypes containsObject:@"public.image"];
        camera.startsInVideo = self.cameraCaptureMode == UIImagePickerControllerCameraCaptureModeVideo;
        camera.longest = self.videoMaximumDuration;
        camera.recorded = ^(NSURL *movie) {
            [picker smc_deliver:@{UIImagePickerControllerMediaType: @"public.movie", UIImagePickerControllerMediaURL: movie}];
        };
    }
    SMCShowCamera(camera, self);
}
// Installed on appearing, at both moments in case the picker reorders its views.
- (void)smc_viewWillAppear:(BOOL)animated { [self smc_viewWillAppear:animated]; [self smc_installCamera]; }
- (void)smc_viewDidAppear:(BOOL)animated { [self smc_viewDidAppear:animated]; [self smc_installCamera]; }
@end

#pragma mark - The document scanner

/// Answers what an app asks of a VNDocumentCameraScan, whose own init does not exist.
@interface SMCScan : NSObject
@property (nonatomic, strong) UIImage *page;
@end
@implementation SMCScan
- (NSUInteger)pageCount { return 1; }
- (UIImage *)imageOfPageAtIndex:(NSUInteger)index { return self.page; }
- (NSString *)title { return @"Scanned Document"; }
@end

/// Without the system's scanner inside, which its own `init` puts there and starts.
static id SMCScannerInit(UIViewController *self, SEL _cmd) {
    struct objc_super super = {self, UIViewController.class};
    self = ((id (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&super, @selector(initWithNibName:bundle:), nil, nil);
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    return self;
}

static void SMCScannerDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super super = {self, UIViewController.class};
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&super, _cmd);
    __weak VNDocumentCameraViewController *scanner = (id)self;
    SMCPickerCamera *camera = [SMCPickerCamera new];
    camera.taken = ^(UIImage *image) {
        VNDocumentCameraViewController *from = scanner;
        SMCScan *scan = [SMCScan new];
        scan.page = image;
        if ([from.delegate respondsToSelector:@selector(documentCameraViewController:didFinishWithScan:)])
            [from.delegate documentCameraViewController:from didFinishWithScan:(id)scan];
    };
    camera.cancelled = ^{
        VNDocumentCameraViewController *from = scanner;
        if ([from.delegate respondsToSelector:@selector(documentCameraViewControllerDidCancel:)])
            [from.delegate documentCameraViewControllerDidCancel:from];
    };
    SMCShowCamera(camera, self);
}

static BOOL SMCScannerSupported(id self, SEL _cmd) { return YES; }

static void SMCScannerInstall(void) {
    Class scanner = NSClassFromString(@"VNDocumentCameraViewController"); // only in an app that brings VisionKit
    Method init = class_getInstanceMethod(scanner, @selector(init)), supported = class_getClassMethod(scanner, @selector(isSupported));
    if (!init || !supported) return;
    if (!class_addMethod(scanner, @selector(viewDidLoad), (IMP)SMCScannerDidLoad, "v@:")) return; // it has none of its own
    class_replaceMethod(scanner, @selector(init), (IMP)SMCScannerInit, method_getTypeEncoding(init));
    method_setImplementation(supported, (IMP)SMCScannerSupported);
}

void SMCImagePickerInstall(void) {
    SMCScannerInstall();
    Class picker = UIImagePickerController.class, meta = object_getClass(picker);
    SMCSwap(meta, @selector(isSourceTypeAvailable:), @selector(smc_isSourceTypeAvailable:));
    SMCSwap(meta, @selector(isCameraDeviceAvailable:), @selector(smc_isCameraDeviceAvailable:));
    SMCSwap(meta, @selector(availableMediaTypesForSourceType:), @selector(smc_availableMediaTypesForSourceType:));
    SMCSwap(meta, @selector(availableCaptureModesForCameraDevice:), @selector(smc_availableCaptureModesForCameraDevice:));
    SMCSwap(picker, @selector(setMediaTypes:), @selector(smc_setMediaTypes:));
    SMCSwap(picker, @selector(mediaTypes), @selector(smc_mediaTypes));
    SMCSwap(picker, @selector(setCameraCaptureMode:), @selector(smc_setCameraCaptureMode:));
    SMCSwap(picker, @selector(cameraCaptureMode), @selector(smc_cameraCaptureMode));
    SMCSwap(picker, @selector(viewWillAppear:), @selector(smc_viewWillAppear:));
    SMCSwap(picker, @selector(viewDidAppear:), @selector(smc_viewDidAppear:));
}
