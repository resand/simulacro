// Simulacro's simulated camera. Injected into a simulator app with
// SIMCTL_CHILD_DYLD_INSERT_LIBRARIES, it makes AVFoundation "have" a camera:
// the frames come from the shared file Simulacro writes on the Mac or, if
// there is none, from a test image with a QR code.
//
// ponytail: a back and a front camera that see the same, no zoom/focus, a flash that lights nothing, and the
// connection's orientation and mirroring are stored but do not turn the frames. Extend when
// a real app needs it.
#import <Accelerate/Accelerate.h>
#import "Flutter/Flutter.h"
#import "Movie.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <UIKit/UIKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <Vision/Vision.h>
#import <objc/runtime.h>
#import <sys/mman.h>
#import "OwnFile.h"

#define SMC_FILE "/tmp/simulacro-camera.bin"
#define SMC_MAGIC 0x52434D53u // "SMCR"
typedef struct { uint32_t magic, width, height, seq; } SMCHeader; // followed by: BGRA, no padding

void SMCSwap(Class cls, SEL a, SEL b) {
    Method ma = class_getInstanceMethod(cls, a), mb = class_getInstanceMethod(cls, b);
    if (!ma || !mb) { NSLog(@"Simulacro: %@ is missing in %@", NSStringFromSelector(ma ? b : a), cls); return; }
    if (class_addMethod(cls, a, method_getImplementation(mb), method_getTypeEncoding(mb)))
        class_replaceMethod(cls, b, method_getImplementation(ma), method_getTypeEncoding(ma));
    else method_exchangeImplementations(ma, mb);
}

#pragma mark - Fake objects (created with alloc and no init: their public inits do not exist)

static CMVideoDimensions SMCDimensions(void);
static NSArray *SMCPortsOf(AVCaptureOutput *output);
static CGRect SMCSeen(AVCaptureSession *session, CGSize picture);
static BOOL gLandscape; // the app, or the device, is on its side: there the sensor is not

// Nothing, for any property: nil, 0, NO, and a structure of zeros when it comes back in registers (points, sizes…).
__attribute__((naked)) static void SMCNothing(void) {
#if __arm64__
    __asm__("mov x0, #0\n mov x1, #0\n movi d0, #0\n movi d1, #0\n movi d2, #0\n movi d3, #0\n ret");
#else
    __asm__("xorl %eax, %eax\n xorl %edx, %edx\n xorps %xmm0, %xmm0\n xorps %xmm1, %xmm1\n retq");
#endif
}
#if !__arm64__
// On Intel a rectangle comes back in memory of the caller, not in registers.
static CGRect SMCNoRect(id self, SEL _cmd) { return CGRectZero; }
#endif
static CMTime SMCNoTime(id self, SEL _cmd) { return kCMTimeInvalid; }

/// Every getter a fake class does not answer by itself answers nothing, and every setter does nothing. The real ones would
/// read an object that was never initialized: 75 public ones closed the app (2026-12-21).
static void SMCAnswerNothing(Class fake, BOOL getters) {
    for (Class real = class_getSuperclass(fake); real != NSObject.class; real = class_getSuperclass(real)) {
        unsigned count = 0;
        Method *methods = class_copyMethodList(real, &count);
        for (unsigned i = 0; i < count; i++) {
            SEL name = method_getName(methods[i]);
            const char *text = sel_getName(name), *types = method_getTypeEncoding(methods[i]);
            unsigned arguments = method_getNumberOfArguments(methods[i]) - 2; // without self and _cmd
            BOOL setter = arguments == 1 && (!strncmp(text, "set", 3) || !strncmp(text, "_set", 4));
            if (!(setter || (getters && arguments == 0)) || text[0] == '.' || !strncmp(text, "init", 4)
                || [NSObject instancesRespondToSelector:name]) continue; // `description`, `dealloc`… are fine
            NSUInteger size = 0;
            if (types[0] == '{') NSGetSizeAndAlignment(types, &size, NULL);
            if (size > 32) continue;
            IMP nothing = size == sizeof(CMTime) ? (IMP)SMCNoTime : (IMP)SMCNothing;
#if !__arm64__
            if (size == sizeof(CGRect)) nothing = (IMP)SMCNoRect;
            else if (size > 16 && size != sizeof(CMTime)) continue;
#endif
            class_addMethod(fake, name, nothing, types); // not over one it has
        }
        free(methods);
    }
}

@interface SMCRange : AVFrameRateRange
@end
@implementation SMCRange
- (Float64)minFrameRate { return 1; }
- (Float64)maxFrameRate { return 30; }
- (CMTime)minFrameDuration { return CMTimeMake(1, 30); }
- (CMTime)maxFrameDuration { return CMTimeMake(1, 1); }
@end

/// The formats of the simulated camera: the two every iPhone camera has, which apps look for by name. Apps that size their preview from `activeFormat` (Flutter's camera
/// plugin) crashed on the nil it used to be (2026-12-19).
// ponytail: both at the size of the frames; what is not listed here answers nothing (`SMCAnswerNothing`).
@interface SMCFormat : AVCaptureDeviceFormat {
    CMVideoFormatDescriptionRef _described; // replaced when the frames change size; the old one leaks
}
@property (nonatomic) OSType smcPixels;
@end
@implementation SMCFormat
+ (NSArray<SMCFormat *> *)all {
    static NSArray *formats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SMCFormat *video = [self alloc], *full = [self alloc];
        video.smcPixels = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        full.smcPixels = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange;
        formats = @[video, full];
    });
    return formats;
}
- (AVMediaType)mediaType { return AVMediaTypeVideo; }
- (CMFormatDescriptionRef)formatDescription {
    @synchronized (self) {
        CMVideoDimensions size = SMCDimensions();
        CMVideoDimensions known = _described ? CMVideoFormatDescriptionGetDimensions(_described) : (CMVideoDimensions){0, 0};
        if (known.width != size.width || known.height != size.height)
            CMVideoFormatDescriptionCreate(NULL, self.smcPixels, size.width, size.height, NULL, &_described);
        return _described;
    }
}
- (NSArray *)videoSupportedFrameRateRanges {
    static SMCRange *range;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ range = [SMCRange alloc]; });
    return @[range];
}
- (CMVideoDimensions)highResolutionStillImageDimensions { return SMCDimensions(); }
- (NSArray *)supportedMaxPhotoDimensions {
    CMVideoDimensions size = SMCDimensions();
    return @[[NSValue valueWithBytes:&size objCType:@encode(CMVideoDimensions)]];
}
- (CGFloat)videoMaxZoomFactor { return 1; }
- (CGFloat)videoZoomFactorUpscaleThreshold { return 1; }
- (float)videoFieldOfView { return 60; }
- (BOOL)isVideoBinned { return NO; }
- (BOOL)isVideoHDRSupported { return NO; }
- (BOOL)isVideoStabilizationModeSupported:(AVCaptureVideoStabilizationMode)mode { return NO; }
- (float)minISO { return 50; }
- (float)maxISO { return 800; }
- (CMTime)minExposureDuration { return CMTimeMake(1, 1000); }
- (CMTime)maxExposureDuration { return CMTimeMake(1, 30); }
- (CMVideoDimensions)defaultPhotoDimensionsWithHighResolutionCaptureEnabled:(BOOL)enabled { return SMCDimensions(); }
- (NSString *)description { return @"<Simulacro Camera format>"; }
@end

static AVCaptureTorchMode gTorch;
static AVCaptureFlashMode gFlash;

@interface SMCDevice : AVCaptureDevice
@property (nonatomic, strong) SMCFormat *smcFormat;
@end
@implementation SMCDevice
+ (instancetype)shared {
    static SMCDevice *device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ device = [self alloc]; });
    return device;
}
- (NSString *)uniqueID { return @"simulacro-camera"; }
- (NSString *)modelID { return @"Simulacro"; }
- (NSString *)localizedName { return @"Simulacro Camera"; }
- (NSString *)manufacturer { return @"Simulacro"; }
- (NSString *)description { return @"<Simulacro Camera>"; }
- (AVCaptureDevicePosition)position { return AVCaptureDevicePositionBack; }
- (AVCaptureDeviceType)deviceType { return AVCaptureDeviceTypeBuiltInWideAngleCamera; }
- (BOOL)hasMediaType:(AVMediaType)type { return [type isEqualToString:AVMediaTypeVideo]; }
- (BOOL)supportsAVCaptureSessionPreset:(AVCaptureSessionPreset)preset { return YES; }
- (BOOL)isConnected { return YES; }
- (BOOL)isSuspended { return NO; }
- (BOOL)lockForConfiguration:(NSError **)error { return YES; }
- (void)unlockForConfiguration {}
- (NSArray *)formats { return SMCFormat.all; }
- (AVCaptureDeviceFormat *)activeFormat { return self.smcFormat ?: SMCFormat.all.firstObject; }
- (void)setActiveFormat:(AVCaptureDeviceFormat *)format { self.smcFormat = (id)format; }
// A back camera has both, and an app that asks for either ("flash off", before a photo of a document) takes a no for an
// error. They light nothing: what is set is only remembered.
- (BOOL)hasTorch { return YES; }
- (BOOL)hasFlash { return YES; }
- (BOOL)isTorchAvailable { return YES; }
- (BOOL)isFlashAvailable { return YES; }
- (BOOL)isTorchModeSupported:(AVCaptureTorchMode)mode { return YES; }
- (BOOL)isFlashModeSupported:(AVCaptureFlashMode)mode { return YES; }
- (AVCaptureTorchMode)torchMode { return gTorch; }
- (void)setTorchMode:(AVCaptureTorchMode)mode { gTorch = mode; }
- (BOOL)isTorchActive { return gTorch == AVCaptureTorchModeOn; }
- (float)torchLevel { return self.isTorchActive ? 1 : 0; }
- (BOOL)setTorchModeOnWithLevel:(float)level error:(NSError **)error { self.torchMode = AVCaptureTorchModeOn; return YES; }
- (AVCaptureFlashMode)flashMode { return gFlash; }
- (void)setFlashMode:(AVCaptureFlashMode)mode { gFlash = mode; }
- (BOOL)isFocusModeSupported:(AVCaptureFocusMode)mode { return NO; }
- (BOOL)isExposureModeSupported:(AVCaptureExposureMode)mode { return NO; }
- (BOOL)isWhiteBalanceModeSupported:(AVCaptureWhiteBalanceMode)mode { return NO; }
- (BOOL)isFocusPointOfInterestSupported { return NO; }
- (BOOL)isExposurePointOfInterestSupported { return NO; }
- (AVCaptureFocusMode)focusMode { return AVCaptureFocusModeLocked; }
- (AVCaptureExposureMode)exposureMode { return AVCaptureExposureModeLocked; }
- (void)setFocusMode:(AVCaptureFocusMode)mode {}
- (void)setExposureMode:(AVCaptureExposureMode)mode {}
- (CGFloat)videoZoomFactor { return 1; }
- (void)setVideoZoomFactor:(CGFloat)factor {}
- (CGFloat)minAvailableVideoZoomFactor { return 1; }
- (CGFloat)maxAvailableVideoZoomFactor { return 1; }
- (CMTime)activeVideoMinFrameDuration { return CMTimeMake(1, 30); }
- (CMTime)activeVideoMaxFrameDuration { return CMTimeMake(1, 30); }
- (void)setActiveVideoMinFrameDuration:(CMTime)duration {}
- (void)setActiveVideoMaxFrameDuration:(CMTime)duration {}
- (BOOL)canPerformReactionEffects { return NO; }
- (NSArray *)reactionEffectsInProgress { return @[]; }
@end

/// The camera of selfies and identity checks. It sees what the other does.
@interface SMCFrontDevice : SMCDevice
@end
@implementation SMCFrontDevice
+ (instancetype)shared {
    static SMCFrontDevice *device;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ device = [self alloc]; });
    return device;
}
- (NSString *)uniqueID { return @"simulacro-camera-front"; }
- (NSString *)localizedName { return @"Simulacro Front Camera"; }
- (NSString *)description { return @"<Simulacro Front Camera>"; }
- (AVCaptureDevicePosition)position { return AVCaptureDevicePositionFront; }
- (BOOL)hasTorch { return NO; }
- (BOOL)isTorchAvailable { return NO; }
- (BOOL)isTorchModeSupported:(AVCaptureTorchMode)mode { return mode == AVCaptureTorchModeOff; }
@end

static NSArray<SMCDevice *> *SMCDevicesAt(AVCaptureDevicePosition position) {
    return position == AVCaptureDevicePositionBack ? @[SMCDevice.shared] : position == AVCaptureDevicePositionFront ? @[SMCFrontDevice.shared]
        : @[SMCDevice.shared, SMCFrontDevice.shared];
}
static SMCDevice *SMCDeviceOf(AVCaptureOutput *output);

@interface SMCInput : AVCaptureDeviceInput
@property (nonatomic, strong) SMCDevice *smcDevice;
@end
/// The one stream of the simulated camera. An app may ask it for the size of the picture, and wait for it to be announced
/// (`SMCAnnounce`): a face recognition SDK stayed for ever on its first screen without it (2026-12-28).
@interface SMCPort : AVCaptureInputPort
@property (nonatomic, weak) SMCInput *smcInput;
@end
@implementation SMCPort
- (AVCaptureInput *)input { return self.smcInput; }
- (AVMediaType)mediaType { return AVMediaTypeVideo; }
- (CMFormatDescriptionRef)formatDescription { return SMCFormat.all.firstObject.formatDescription; }
- (BOOL)isEnabled { return YES; }
- (CMClockRef)clock { return CMClockGetHostTimeClock(); }
- (AVCaptureDeviceType)sourceDeviceType { return self.smcInput.smcDevice.deviceType; }
- (AVCaptureDevicePosition)sourceDevicePosition { return self.smcInput.smcDevice.position; }
- (NSString *)description { return @"<Simulacro Camera port>"; }
@end

@implementation SMCInput
- (AVCaptureDevice *)device { return self.smcDevice; }
- (NSArray *)ports {
    @synchronized (self) {
        SMCPort *port = objc_getAssociatedObject(self, @selector(ports));
        if (!port) {
            port = [SMCPort alloc];
            CFRetain((__bridge CFTypeRef)port); // ponytail: never released, as its input (`SMCMakeInput`)
            port.smcInput = self;
            objc_setAssociatedObject(self, @selector(ports), port, OBJC_ASSOCIATION_RETAIN);
        }
        return @[port];
    }
}
- (NSArray *)portsWithMediaType:(AVMediaType)type sourceDeviceType:(AVCaptureDeviceType)device sourceDevicePosition:(AVCaptureDevicePosition)position {
    return !type || [type isEqualToString:AVMediaTypeVideo] ? self.ports : @[];
}
@end
/// Whether a connection made from these is one for the simulated camera.
static BOOL SMCArePorts(NSArray *ports) { return ports.count == 0 || [ports.firstObject isKindOfClass:SMCPort.class]; }

@interface SMCConnection : AVCaptureConnection
@property (nonatomic, weak) AVCaptureOutput *smcOutput;
@property (nonatomic) AVCaptureVideoOrientation smcOrientation;
@property (nonatomic) CGFloat smcAngle;
@property (nonatomic) BOOL smcMirrored;
@property (nonatomic, readonly) BOOL smcLying;
@end
@implementation SMCConnection
- (AVCaptureOutput *)output { return self.smcOutput; }
- (NSArray *)inputPorts { return SMCPortsOf(self.smcOutput); }
// Private. AVFoundation asks for it to check the `videoSettings` and `maxPhotoDimensions` of an output that already has
// its connection, and reading it from an uninitialized object closed the app (Flutter's camera plugin, 2026-12-21).
- (AVCaptureDevice *)sourceDevice { return SMCDeviceOf(self.smcOutput); }
- (BOOL)isEnabled { return YES; }
- (void)setEnabled:(BOOL)enabled {}
- (BOOL)isActive { return YES; }
- (BOOL)isVideoOrientationSupported { return YES; }
/// The sensor of an iPhone held upright lies on its side: frames arrive that way until the app asks its video output for another
/// orientation. Landscape right is the sensor's own.
- (BOOL)smcLying {
    if (gLandscape || ![self.smcOutput isKindOfClass:AVCaptureVideoDataOutput.class]) return NO;
    return self.smcOrientation ? self.smcOrientation == AVCaptureVideoOrientationLandscapeRight : !self.smcAngle;
}
- (AVCaptureVideoOrientation)videoOrientation {
    if (self.smcOrientation) return self.smcOrientation;
    BOOL native = !self.smcAngle && [self.smcOutput isKindOfClass:AVCaptureVideoDataOutput.class];
    return native ? AVCaptureVideoOrientationLandscapeRight : AVCaptureVideoOrientationPortrait;
}
- (void)setVideoOrientation:(AVCaptureVideoOrientation)orientation { self.smcOrientation = orientation; }
- (BOOL)isVideoRotationAngleSupported:(CGFloat)angle { return YES; }
- (CGFloat)videoRotationAngle { return self.smcAngle; }
- (void)setVideoRotationAngle:(CGFloat)angle { self.smcAngle = angle; }
- (BOOL)isVideoMirroringSupported { return YES; }
- (BOOL)isVideoMirrored { return self.smcMirrored; }
- (void)setVideoMirrored:(BOOL)mirrored { self.smcMirrored = mirrored; }
- (BOOL)automaticallyAdjustsVideoMirroring { return NO; }
- (void)setAutomaticallyAdjustsVideoMirroring:(BOOL)value {}
- (BOOL)isVideoStabilizationSupported { return NO; }
- (void)setPreferredVideoStabilizationMode:(AVCaptureVideoStabilizationMode)mode {}
@end

@interface SMCCode : AVMetadataMachineReadableCodeObject
@property (nonatomic, copy) NSString *smcValue;
@property (nonatomic, copy) AVMetadataObjectType smcType;
@property (nonatomic) CGRect smcBounds;
@end
@implementation SMCCode
- (NSString *)stringValue { return self.smcValue; }
- (AVMetadataObjectType)type { return self.smcType; }
- (CGRect)bounds { return self.smcBounds; }
- (CMTime)time { return CMClockGetTime(CMClockGetHostTimeClock()); }
- (CMTime)duration { return kCMTimeInvalid; }
- (NSArray *)corners {
    CGRect r = self.smcBounds;
    NSMutableArray *corners = [NSMutableArray array];
    for (NSValue *p in @[@(CGPointMake(CGRectGetMinX(r), CGRectGetMinY(r))), @(CGPointMake(CGRectGetMinX(r), CGRectGetMaxY(r))),
                         @(CGPointMake(CGRectGetMaxX(r), CGRectGetMaxY(r))), @(CGPointMake(CGRectGetMaxX(r), CGRectGetMinY(r)))])
        [corners addObject:CFBridgingRelease(CGPointCreateDictionaryRepresentation(p.CGPointValue))];
    return corners;
}
@end

@interface SMCResolved : AVCaptureResolvedPhotoSettings
@property (nonatomic) int64_t smcID;
@property (nonatomic) CMVideoDimensions smcDimensions;
@end
@implementation SMCResolved
- (int64_t)uniqueID { return self.smcID; }
- (CMVideoDimensions)photoDimensions { return self.smcDimensions; }
- (NSUInteger)expectedPhotoCount { return 1; }
@end

@interface SMCPhoto : AVCapturePhoto
@property (nonatomic, strong) NSData *smcData;
@property (nonatomic, strong) UIImage *smcImage;
@property (nonatomic, strong) SMCResolved *smcResolved;
@end
@implementation SMCPhoto
- (NSData *)fileDataRepresentation { return self.smcData; }
- (CGImageRef)CGImageRepresentation { return self.smcImage.CGImage; }
- (CGImageRef)previewCGImageRepresentation { return NULL; }
- (CVPixelBufferRef)pixelBuffer { return NULL; }
- (CVPixelBufferRef)previewPixelBuffer { return NULL; }
- (NSDictionary *)metadata { return @{}; }
- (AVCaptureResolvedPhotoSettings *)resolvedSettings { return self.smcResolved; }
- (NSInteger)photoCount { return 1; }
- (BOOL)isRawPhoto { return NO; }
- (CMTime)timestamp { return CMClockGetTime(CMClockGetHostTimeClock()); }
@end

#pragma mark - State

@interface SMCState : NSObject
@property BOOL fake, running;
@property CGSize announced; // the size its ports have said, zero for none yet
@property (strong) NSMutableArray<AVCaptureInput *> *inputs;
@property (strong) NSMutableArray<AVCaptureOutput *> *outputs;
@end
@implementation SMCState
- (instancetype)init {
    if ((self = [super init])) { _inputs = [NSMutableArray array]; _outputs = [NSMutableArray array]; }
    return self;
}
@end

static const void *kState = &kState, *kConnection = &kConnection, *kTypes = &kTypes, *kSublayer = &kSublayer, *kPhotoSize = &kPhotoSize,
    *kMovie = &kMovie, *kPosition = &kPosition;
static char kBusy; // set on a video output while its delegate is still handling the previous frame
static NSHashTable<AVCaptureSession *> *gSessions;          // weak
// Non-zero while AVFoundation attaches or detaches a preview layer: during that it must see
// only what is real (no fake inputs or connection), because it touches those objects' internals.
static _Thread_local int gLayerDying;
static NSHashTable<AVCaptureVideoPreviewLayer *> *gLayers;  // weak
static NSMapTable<AVCaptureOutput *, AVCaptureSession *> *gOwners; // weak → weak
static NSObject *gLock;
static dispatch_queue_t gQueue;
static CVPixelBufferRef gLatest; // guarded by gLock

/// The size of the frames being delivered; before the first one, the size the Mac's camera sends.
static CMVideoDimensions SMCDimensions(void) {
    @synchronized (gLock) {
        if (gLatest) return (CMVideoDimensions){(int32_t)CVPixelBufferGetWidth(gLatest), (int32_t)CVPixelBufferGetHeight(gLatest)};
    }
    return (CMVideoDimensions){1920, 1080};
}

static SMCState *SMCStateOf(AVCaptureSession *session) {
    if (!session) return nil;
    SMCState *state = objc_getAssociatedObject(session, kState);
    if (!state) {
        state = [SMCState new];
        objc_setAssociatedObject(session, kState, state, OBJC_ASSOCIATION_RETAIN);
        @synchronized (gLock) { [gSessions addObject:session]; }
    }
    return state;
}

static SMCState *SMCFakeStateOfOutput(AVCaptureOutput *output) {
    AVCaptureSession *session;
    @synchronized (gLock) { session = [gOwners objectForKey:output]; }
    SMCState *state = session ? objc_getAssociatedObject(session, kState) : nil;
    return state.fake ? state : nil;
}

static SMCDevice *SMCDeviceOf(AVCaptureOutput *output) {
    SMCState *state = output ? SMCFakeStateOfOutput(output) : nil;
    @synchronized (gLock) { return ((SMCInput *)state.inputs.firstObject).smcDevice ?: SMCDevice.shared; }
}

static NSArray *SMCPortsOf(AVCaptureOutput *output) {
    SMCState *state = output && !gLayerDying ? SMCFakeStateOfOutput(output) : nil;
    @synchronized (gLock) { return ((SMCInput *)state.inputs.firstObject).ports ?: @[]; }
}

static SMCConnection *SMCConnectionOf(AVCaptureOutput *output) {
    if (!output) return nil;
    @synchronized (output) { // the app asks for it while the frames do: two would be made, and what is set on one of them lost
    SMCConnection *connection = objc_getAssociatedObject(output, kConnection);
    if (!connection) {
        connection = [SMCConnection alloc];
        // ponytail: never released. It is an uninitialized object and `-[AVCaptureConnection dealloc]` touches
        // its internals (crash of 2026-12-16 when its layer died). A leak of a few bytes per layer or output.
        CFRetain((__bridge CFTypeRef)connection);
        connection.smcOutput = output;
        objc_setAssociatedObject(output, kConnection, connection, OBJC_ASSOCIATION_RETAIN);
    }
    return connection;
    }
}

#pragma mark - Frames

static CVPixelBufferRef SMCNewBuffer(size_t width, size_t height) {
    NSDictionary *attributes = @{
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
    };
    CVPixelBufferRef buffer = NULL;
    CVPixelBufferCreate(NULL, width, height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &buffer);
    return buffer;
}

static CGContextRef SMCContext(CVPixelBufferRef buffer) { // the buffer must be locked
    static CGColorSpaceRef space;
    if (!space) space = CGColorSpaceCreateDeviceRGB();
    return CGBitmapContextCreate(CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetWidth(buffer),
                                 CVPixelBufferGetHeight(buffer), 8, CVPixelBufferGetBytesPerRow(buffer), space,
                                 kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
}

/// Test image: a background with a moving bar (to show it is alive) and a readable QR code.
static CVPixelBufferRef SMCTestFrame(uint64_t tick) {
    static CGImageRef qr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        [filter setValue:[@"simulacro://test" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
        CIImage *image = filter.outputImage;
        qr = [[CIContext context] createCGImage:image fromRect:image.extent];
    });
    size_t width = 1280, height = 720;
    CVPixelBufferRef buffer = SMCNewBuffer(width, height);
    if (!buffer) return NULL;
    CVPixelBufferLockBaseAddress(buffer, 0);
    CGContextRef context = SMCContext(buffer);
    CGContextSetRGBFillColor(context, 0.13, 0.17, 0.24, 1);
    CGContextFillRect(context, CGRectMake(0, 0, width, height));
    CGContextSetRGBFillColor(context, 0.95, 0.55, 0.2, 1);
    CGContextFillRect(context, CGRectMake((tick * 8) % width, 0, 40, height));
    CGContextSetRGBFillColor(context, 1, 1, 1, 1);
    CGContextFillRect(context, CGRectMake(410, 130, 460, 460));
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    if (qr) CGContextDrawImage(context, CGRectMake(440, 160, 400, 400), qr);
    CGContextRelease(context);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return buffer;
}

/// The Mac's file was just found and its counter has not moved yet: for up to a second nothing is shown, instead of a
/// flash of the test image, whose QR code an app that scans codes would read.
static int gWaking;

/// Frame from the Mac, if Simulacro is writing the shared file; otherwise NULL.
static CVPixelBufferRef SMCSharedFrame(void) {
    static const SMCHeader *map;
    static size_t mapSize;
    static uint32_t lastSeq;
    static int stale;
    static uint64_t calls;
    static ino_t known; // the file already waited for: one left behind is not waited for again at every check
    if (calls++ % 30 == 0) { // check the file once per second
        struct stat info;
        BOOL exists = SMCOwnFile(SMC_FILE, &info) && info.st_size > (off_t)sizeof(SMCHeader);
        // A frozen mapping is dropped too: the file may have been deleted and replaced by one of the same size.
        if (map && (!exists || (size_t)info.st_size != mapSize || stale > 60)) { munmap((void *)map, mapSize); map = NULL; }
        if (!map && exists) {
            int fd = open(SMC_FILE, O_RDONLY);
            if (fd >= 0) {
                void *address = mmap(NULL, info.st_size, PROT_READ, MAP_SHARED, fd, 0);
                close(fd);
                // A file just found counts as frozen until its counter moves: one left behind by a Simulacro that
                // was killed must never be shown (it used to alternate with the test image every two seconds).
                if (address != MAP_FAILED) { map = address; mapSize = info.st_size; lastSeq = map->seq; stale = 61; }
                if (map && info.st_ino != known) { known = info.st_ino; gWaking = 30; }
            }
        }
    }
    if (gWaking) gWaking--;
    if (!map) gWaking = 0;
    if (!map || map->magic != SMC_MAGIC) return NULL;
    size_t width = map->width, height = map->height;
    if (!width || !height || sizeof(SMCHeader) + width * height * 4 > mapSize) return NULL;
    // If the counter has not moved for 2 s, Simulacro stopped sending.
    if (map->seq == lastSeq) {
        if (stale > 60 || ++stale > 60) return NULL; // frozen: the test image, until the counter moves again
    } else { stale = gWaking = 0; lastSeq = map->seq; }
    CVPixelBufferRef buffer = SMCNewBuffer(width, height);
    if (!buffer) return NULL;
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t *destination = CVPixelBufferGetBaseAddress(buffer);
    size_t rowBytes = CVPixelBufferGetBytesPerRow(buffer);
    const uint8_t *source = (const uint8_t *)(map + 1);
    for (size_t y = 0; y < height; y++) memcpy(destination + y * rowBytes, source + y * width * 4, width * 4);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return buffer;
}

static CGImageRef SMCCopyImage(CVPixelBufferRef buffer) {
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    CGContextRef context = SMCContext(buffer);
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return image;
}

/// The frame right now, whether or not a capture session is running (used by ImagePicker.m).
CGImageRef SMCCopyCurrentImage(void) {
    __block CGImageRef image = NULL;
    dispatch_sync(gQueue, ^{ // frames are always produced on this queue
        static uint64_t tick;
        CVPixelBufferRef buffer = SMCSharedFrame();
        if (!buffer && !gWaking) buffer = SMCTestFrame(++tick);
        if (!buffer) return;
        image = SMCCopyImage(buffer);
        CVPixelBufferRelease(buffer);
    });
    return image;
}

/// The frame as the sensor of an iPhone held upright gives it: the same size, with the scene lying on its left side. Apps that
/// ask for no orientation turn it themselves, and given one already upright they turned the face over (2026-12-28).
// ponytail: an upright iPhone sees a tall scene, so the sides of the Mac's wide picture are left out, as an aspect-fill preview
// does. Photos and movies still take the whole of it.
static CVPixelBufferRef SMCCopyLying(CVPixelBufferRef buffer) {
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    CVPixelBufferRef lying = width > height ? SMCNewBuffer(width, height) : NULL;
    if (!lying) return CVPixelBufferRetain(buffer);
    size_t seen = height * height / width;
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferLockBaseAddress(lying, 0);
    size_t row = CVPixelBufferGetBytesPerRow(buffer);
    vImage_Buffer from = {(uint8_t *)CVPixelBufferGetBaseAddress(buffer) + (width - seen) / 2 * 4, height, seen, row};
    vImage_Buffer turned = {malloc(height * seen * 4), seen, height, height * 4};
    vImage_Buffer to = {CVPixelBufferGetBaseAddress(lying), height, width, CVPixelBufferGetBytesPerRow(lying)};
    const uint8_t black[4] = {0, 0, 0, 255};
    if (turned.data) {
        vImageRotate90_ARGB8888(&from, &turned, kRotate90DegreesCounterClockwise, black, kvImageNoFlags);
        vImageScale_ARGB8888(&turned, &to, NULL, kvImageNoFlags);
        free(turned.data);
    }
    CVPixelBufferUnlockBaseAddress(lying, 0);
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return lying;
}

/// The frame in the format the app asked its output for (`videoSettings`); in ours, BGRA, if it asked for none.
static CVPixelBufferRef SMCCopyFor(AVCaptureVideoDataOutput *output, CVPixelBufferRef buffer) { // only on gQueue
    static VTPixelTransferSessionRef transfer;
    OSType wanted = [output.videoSettings[(id)kCVPixelBufferPixelFormatTypeKey] unsignedIntValue];
    CVPixelBufferRef copy = NULL;
    if (wanted && wanted != CVPixelBufferGetPixelFormatType(buffer) && (transfer || VTPixelTransferSessionCreate(NULL, &transfer) == noErr)
        && CVPixelBufferCreate(NULL, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), wanted,
                               (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &copy) == kCVReturnSuccess) {
        if (VTPixelTransferSessionTransferImage(transfer, buffer, copy) == noErr) return copy;
        CVPixelBufferRelease(copy);
    }
    return CVPixelBufferRetain(buffer);
}

static CMSampleBufferRef SMCCopySample(CVPixelBufferRef buffer) {
    CMVideoFormatDescriptionRef format = NULL;
    CMVideoFormatDescriptionCreateForImageBuffer(NULL, buffer, &format);
    CMSampleTimingInfo timing = { CMTimeMake(1, 30), CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid };
    CMSampleBufferRef sample = NULL;
    if (format) CMSampleBufferCreateReadyWithImageBuffer(NULL, buffer, format, &timing, &sample);
    if (format) CFRelease(format);
    return sample;
}

static AVMetadataObjectType SMCTypeFor(VNBarcodeSymbology symbology) {
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            VNBarcodeSymbologyQR: AVMetadataObjectTypeQRCode, VNBarcodeSymbologyEAN13: AVMetadataObjectTypeEAN13Code,
            VNBarcodeSymbologyEAN8: AVMetadataObjectTypeEAN8Code, VNBarcodeSymbologyCode128: AVMetadataObjectTypeCode128Code,
            VNBarcodeSymbologyCode39: AVMetadataObjectTypeCode39Code, VNBarcodeSymbologyCode93: AVMetadataObjectTypeCode93Code,
            VNBarcodeSymbologyPDF417: AVMetadataObjectTypePDF417Code, VNBarcodeSymbologyAztec: AVMetadataObjectTypeAztecCode,
            VNBarcodeSymbologyDataMatrix: AVMetadataObjectTypeDataMatrixCode, VNBarcodeSymbologyUPCE: AVMetadataObjectTypeUPCECode,
            VNBarcodeSymbologyITF14: AVMetadataObjectTypeITF14Code,
        };
    });
    return map[symbology];
}

/// Vision asks the simulator for hardware it does not have ("Could not create inference context"), and faces, image classes
/// and much more fail. On the processor alone they work, so every request is made that way.
@implementation VNRequest (SMC)
- (instancetype)smc_initWithCompletionHandler:(VNRequestCompletionHandler)handler {
    VNRequest *request = [self smc_initWithCompletionHandler:handler];
    if ([request respondsToSelector:@selector(setUsesCPUOnly:)]) request.usesCPUOnly = YES;
    return request;
}
@end

/// Codes are the exception: that way the newer revisions fail no more, but find nothing (2026-12-21). So an app that
/// reads codes from the frames by itself (Flutter's mobile_scanner does) gets the first one.
@implementation VNImageRequestHandler (SMC)
- (BOOL)smc_performRequests:(NSArray<VNRequest *> *)requests error:(NSError **)error {
    for (VNRequest *request in requests) {
        if (![request isKindOfClass:VNDetectBarcodesRequest.class] || request.revision == VNDetectBarcodesRequestRevision1) continue;
        VNDetectBarcodesRequest *codes = (id)request;
        NSArray *wanted = codes.symbologies;
        codes.revision = VNDetectBarcodesRequestRevision1;
        // It knows fewer kinds, and one it does not know is an error for all of them.
        NSArray *known = [codes supportedSymbologiesAndReturnError:nil] ?: @[];
        codes.symbologies = [wanted filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", known]];
    }
    return [self smc_performRequests:requests error:error];
}
@end

/// The codes of the part of the picture the app sees, placed in it: one outside its preview was read too.
static NSArray<SMCCode *> *SMCCodesIn(CGRect seen, NSArray<SMCCode *> *codes) {
    if (seen.size.width == 1) return codes;
    NSMutableArray *inside = [NSMutableArray array];
    for (SMCCode *code in codes) {
        CGRect box = code.smcBounds;
        if (!CGRectContainsPoint(seen, CGPointMake(CGRectGetMidX(box), CGRectGetMidY(box)))) continue;
        SMCCode *placed = [SMCCode alloc];
        placed.smcValue = code.smcValue;
        placed.smcType = code.smcType;
        placed.smcBounds = CGRectMake((box.origin.x - seen.origin.x) / seen.size.width, box.origin.y, box.size.width / seen.size.width, box.size.height);
        [inside addObject:placed];
    }
    return inside;
}

/// Reads codes from the frame with Vision and delivers them to the metadata outputs.
static void SMCDetectCodes(CVPixelBufferRef buffer, NSArray<AVCaptureMetadataOutput *> *outputs) {
    static BOOL busy;
    if (busy || outputs.count == 0) return;
    busy = YES;
    CVPixelBufferRetain(buffer);
    CGSize picture = CGSizeMake(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer));
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        VNDetectBarcodesRequest *request = [VNDetectBarcodesRequest new];
        // Newer revisions need an inference context the simulator does not have.
        request.revision = VNDetectBarcodesRequestRevision1;
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:buffer options:@{}];
        NSError *visionError = nil;
        [handler performRequests:@[request] error:&visionError];
        CVPixelBufferRelease(buffer);
        NSMutableArray<SMCCode *> *codes = [NSMutableArray array];
        for (VNBarcodeObservation *found in request.results) {
            AVMetadataObjectType type = SMCTypeFor(found.symbology);
            if (!type || !found.payloadStringValue) continue;
            SMCCode *code = [SMCCode alloc];
            code.smcValue = found.payloadStringValue;
            code.smcType = type;
            CGRect box = found.boundingBox; // Vision: origin at the bottom; metadata: origin at the top
            code.smcBounds = CGRectMake(box.origin.x, 1 - box.origin.y - box.size.height, box.size.width, box.size.height);
            [codes addObject:code];
        }
        for (AVCaptureMetadataOutput *output in outputs) {
            NSArray *wanted = objc_getAssociatedObject(output, kTypes);
            AVCaptureSession *session;
            @synchronized (gLock) { session = [gOwners objectForKey:output]; }
            CGRect seen = SMCSeen(session, picture);
            NSArray *matches = [SMCCodesIn(seen, codes) filteredArrayUsingPredicate:
                [NSPredicate predicateWithBlock:^BOOL(SMCCode *code, id bindings) { return [wanted containsObject:code.smcType]; }]];
            id<AVCaptureMetadataOutputObjectsDelegate> delegate = output.metadataObjectsDelegate;
            if (matches.count == 0 || !delegate) continue;
            dispatch_async(output.metadataObjectsCallbackQueue ?: dispatch_get_main_queue(), ^{
                [delegate captureOutput:output didOutputMetadataObjects:matches fromConnection:SMCConnectionOf(output)];
            });
        }
        busy = NO;
    });
}

/// Ends what an output is recording, if anything. The delegate is told once the file is ready.
static void SMCEndRecording(AVCaptureOutput *output, NSError *reason) {
    SMCMovie *movie = objc_getAssociatedObject(output, kMovie);
    objc_setAssociatedObject(output, kMovie, nil, OBJC_ASSOCIATION_RETAIN);
    if (movie) dispatch_async(gQueue, ^{ [movie finishBecause:reason]; }); // after the frame being written, if there is one
}

static void SMCRecord(AVCaptureMovieFileOutput *output, CVPixelBufferRef buffer) { // on gQueue
    SMCMovie *movie = objc_getAssociatedObject(output, kMovie);
    if (!movie) return;
    [movie append:buffer];
    CMTime most = output.maxRecordedDuration;
    if (movie.error) SMCEndRecording(output, nil);
    else if (CMTIME_IS_NUMERIC(most) && CMTimeCompare(most, kCMTimeZero) > 0 && CMTimeCompare(movie.duration, most) >= 0)
        SMCEndRecording(output, [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorMaximumDurationReached
                                                userInfo:@{AVErrorRecordingSuccessfullyFinishedKey: @YES}]);
}

/// The part of the picture a preview shows, from 0 to 1: what the app's frames carry. Showing the whole of it while they were
/// the tall middle (`SMCCopyLying`), a face could be on the screen and not in front of the app.
static CGRect SMCSeen(AVCaptureSession *session, CGSize picture) {
    SMCState *state = objc_getAssociatedObject(session, kState);
    NSArray *outputs;
    @synchronized (gLock) { outputs = [state.outputs copy]; }
    if (picture.width > picture.height)
        for (AVCaptureOutput *output in outputs)
            if ([output isKindOfClass:AVCaptureVideoDataOutput.class] && SMCConnectionOf(output).smcLying) {
                CGFloat part = picture.height * picture.height / (picture.width * picture.width);
                return CGRectMake((1 - part) / 2, 0, part, 1);
            }
    return CGRectMake(0, 0, 1, 1);
}

/// A real camera says the size of its picture once it is known, some time after it starts, and again if it changes.
static void SMCAnnounce(NSArray<AVCaptureSession *> *sessions, CGSize size) {
    for (AVCaptureSession *session in sessions) {
        SMCState *state = objc_getAssociatedObject(session, kState);
        NSArray *inputs;
        @synchronized (gLock) {
            if (CGSizeEqualToSize(state.announced, size)) continue;
            state.announced = size;
            inputs = [state.inputs copy];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            for (SMCInput *input in inputs)
                for (AVCaptureInputPort *port in input.ports)
                    [NSNotificationCenter.defaultCenter postNotificationName:AVCaptureInputPortFormatDescriptionDidChangeNotification object:port];
        });
    }
}

/// On the main thread, when a session starts and once a second: `smcLying` is asked from any.
static void SMCNoteOrientation(void) {
    BOOL landscape = UIDeviceOrientationIsLandscape(UIDevice.currentDevice.orientation);
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class] && scene.activationState == UISceneActivationStateForegroundActive)
            landscape |= UIInterfaceOrientationIsLandscape(((UIWindowScene *)scene).interfaceOrientation);
    gLandscape = landscape;
}

static void SMCTick(void) {
    static uint64_t tick;
    NSMutableArray<AVCaptureOutput *> *outputs = [NSMutableArray array];
    NSMutableArray<AVCaptureVideoPreviewLayer *> *layers = [NSMutableArray array];
    NSMutableArray<AVCaptureSession *> *sessions = [NSMutableArray array];
    @synchronized (gLock) {
        for (AVCaptureSession *session in gSessions) {
            SMCState *state = objc_getAssociatedObject(session, kState);
            if (!state.fake || !state.running) continue;
            [outputs addObjectsFromArray:state.outputs];
            [sessions addObject:session];
        }
        for (AVCaptureVideoPreviewLayer *layer in gLayers) {
            SMCState *state = layer.session ? objc_getAssociatedObject(layer.session, kState) : nil;
            if (state.fake && state.running) [layers addObject:layer];
        }
    }
    if (outputs.count == 0 && layers.count == 0) return;
    if (tick++ % 30 == 0) dispatch_async(dispatch_get_main_queue(), ^{ SMCNoteOrientation(); });
    CVPixelBufferRef buffer = SMCSharedFrame();
    if (!buffer && !gWaking) buffer = SMCTestFrame(tick);
    if (!buffer) return;
    @synchronized (gLock) {
        if (gLatest) CVPixelBufferRelease(gLatest);
        gLatest = CVPixelBufferRetain(buffer);
    }
    SMCAnnounce(sessions, CGSizeMake(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer)));

    NSMutableArray<AVCaptureMetadataOutput *> *metadataOutputs = [NSMutableArray array];
    for (AVCaptureOutput *output in outputs) {
        if ([output isKindOfClass:AVCaptureMetadataOutput.class]) [metadataOutputs addObject:(id)output];
        if ([output isKindOfClass:AVCaptureMovieFileOutput.class]) SMCRecord((id)output, buffer);
        if (![output isKindOfClass:AVCaptureVideoDataOutput.class]) continue;
        AVCaptureVideoDataOutput *video = (id)output;
        id<AVCaptureVideoDataOutputSampleBufferDelegate> delegate = video.sampleBufferDelegate;
        dispatch_queue_t queue = video.sampleBufferCallbackQueue;
        if (!delegate || !queue) continue;
        // A delegate slower than the frame rate drops frames, like a real camera: queueing them all would grow
        // memory by megabytes per second (a breakpoint in the delegate is enough).
        @synchronized (video) {
            if (objc_getAssociatedObject(video, &kBusy)) continue;
            objc_setAssociatedObject(video, &kBusy, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        CVPixelBufferRef seen = SMCConnectionOf(video).smcLying ? SMCCopyLying(buffer) : CVPixelBufferRetain(buffer);
        CVPixelBufferRef frame = SMCCopyFor(video, seen);
        CVPixelBufferRelease(seen);
        CMSampleBufferRef sample = SMCCopySample(frame);
        CVPixelBufferRelease(frame);
        dispatch_async(queue, ^{
            if (sample) {
                [delegate captureOutput:video didOutputSampleBuffer:sample fromConnection:SMCConnectionOf(video)];
                CFRelease(sample);
            }
            @synchronized (video) { objc_setAssociatedObject(video, &kBusy, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        });
    }
    if (tick % 6 == 0) SMCDetectCodes(buffer, metadataOutputs);

    if (layers.count) {
        CGImageRef image = SMCCopyImage(buffer);
        dispatch_async(dispatch_get_main_queue(), ^{
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            for (AVCaptureVideoPreviewLayer *layer in layers) {
                CALayer *sublayer = objc_getAssociatedObject(layer, kSublayer);
                if (!sublayer) {
                    sublayer = [CALayer layer];
                    sublayer.masksToBounds = YES;
                    [layer addSublayer:sublayer];
                    objc_setAssociatedObject(layer, kSublayer, sublayer, OBJC_ASSOCIATION_RETAIN);
                }
                sublayer.frame = layer.bounds;
                AVLayerVideoGravity gravity = layer.videoGravity;
                sublayer.contentsGravity = [gravity isEqualToString:AVLayerVideoGravityResizeAspectFill] ? kCAGravityResizeAspectFill
                    : [gravity isEqualToString:AVLayerVideoGravityResize] ? kCAGravityResize : kCAGravityResizeAspect;
                sublayer.contentsRect = SMCSeen(layer.session, CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image)));
                sublayer.contents = (__bridge id)image;
            }
            [CATransaction commit];
            CGImageRelease(image);
        });
    }
    CVPixelBufferRelease(buffer);
}

#pragma mark - Swizzles

@implementation AVCaptureDevice (SMC)
+ (AVCaptureDevice *)smc_defaultDeviceWithMediaType:(AVMediaType)type {
    return [type isEqualToString:AVMediaTypeVideo] ? SMCDevice.shared : [self smc_defaultDeviceWithMediaType:type];
}
+ (AVCaptureDevice *)smc_defaultDeviceWithDeviceType:(AVCaptureDeviceType)deviceType mediaType:(AVMediaType)type
                                            position:(AVCaptureDevicePosition)position {
    if (type == nil || [type isEqualToString:AVMediaTypeVideo]) return SMCDevicesAt(position).firstObject;
    return [self smc_defaultDeviceWithDeviceType:deviceType mediaType:type position:position];
}
+ (NSArray *)smc_devicesWithMediaType:(AVMediaType)type {
    return [type isEqualToString:AVMediaTypeVideo] ? SMCDevicesAt(AVCaptureDevicePositionUnspecified) : [self smc_devicesWithMediaType:type];
}
+ (AVCaptureDevice *)smc_deviceWithUniqueID:(NSString *)uniqueID {
    for (SMCDevice *device in SMCDevicesAt(AVCaptureDevicePositionUnspecified)) if ([uniqueID isEqualToString:device.uniqueID]) return device;
    return [self smc_deviceWithUniqueID:uniqueID];
}
+ (AVAuthorizationStatus)smc_authorizationStatusForMediaType:(AVMediaType)type {
    return [type isEqualToString:AVMediaTypeVideo] ? AVAuthorizationStatusAuthorized : [self smc_authorizationStatusForMediaType:type];
}
+ (void)smc_requestAccessForMediaType:(AVMediaType)type completionHandler:(void (^)(BOOL))handler {
    if (![type isEqualToString:AVMediaTypeVideo]) return [self smc_requestAccessForMediaType:type completionHandler:handler];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ if (handler) handler(YES); });
}
@end

@implementation AVCaptureDeviceDiscoverySession (SMC)
+ (instancetype)smc_discoverySessionWithDeviceTypes:(NSArray *)types mediaType:(AVMediaType)media position:(AVCaptureDevicePosition)position {
    AVCaptureDeviceDiscoverySession *found = [self smc_discoverySessionWithDeviceTypes:types mediaType:media position:position];
    if (!media || [media isEqualToString:AVMediaTypeVideo]) objc_setAssociatedObject(found, kPosition, @(position), OBJC_ASSOCIATION_RETAIN);
    return found;
}
- (NSArray *)smc_devices {
    NSNumber *position = objc_getAssociatedObject(self, kPosition); // only one that looks for cameras has it
    NSArray *real = [self smc_devices];
    return real.count || !position ? real : SMCDevicesAt(position.integerValue);
}
@end

@implementation AVCaptureDeviceInput (SMC)
/// The fake input is never released. `smc_initWithDevice:` is not in the init family for ARC, so it would hand it
/// back autoreleased to a caller that expects to own it, and the session would be left holding a freed object.
// ponytail: leaks one tiny object per input created; apps create one or two.
static id SMCMakeInput(AVCaptureDevice *device) {
    SMCInput *input = [SMCInput alloc];
    input.smcDevice = (id)device;
    CFRetain((__bridge CFTypeRef)input);
    return input;
}

+ (instancetype)smc_deviceInputWithDevice:(AVCaptureDevice *)device error:(NSError **)error {
    if ([device isKindOfClass:SMCDevice.class]) return SMCMakeInput(device);
    return [self smc_deviceInputWithDevice:device error:error];
}
- (instancetype)smc_initWithDevice:(AVCaptureDevice *)device error:(NSError **)error {
    if ([device isKindOfClass:SMCDevice.class]) return SMCMakeInput(device);
    return [self smc_initWithDevice:device error:error];
}
@end

@implementation AVCaptureSession (SMC)
- (BOOL)smc_canAddInput:(AVCaptureInput *)input {
    return [input isKindOfClass:SMCInput.class] ? YES : [self smc_canAddInput:input];
}
- (void)smc_addInput:(AVCaptureInput *)input {
    if (![input isKindOfClass:SMCInput.class]) return [self smc_addInput:input];
    SMCState *state = SMCStateOf(self);
    state.fake = YES;
    @synchronized (gLock) {
        if (![state.inputs containsObject:input]) [state.inputs addObject:input];
        state.announced = CGSizeZero; // the port of a camera changed for another says its size too
    }
}
- (void)smc_addInputWithNoConnections:(AVCaptureInput *)input {
    if ([input isKindOfClass:SMCInput.class]) [self addInput:input];
    else [self smc_addInputWithNoConnections:input];
}
- (void)smc_removeInput:(AVCaptureInput *)input {
    if (![input isKindOfClass:SMCInput.class]) return [self smc_removeInput:input];
    SMCState *state = SMCStateOf(self);
    @synchronized (gLock) { [state.inputs removeObject:input]; }
    state.fake = state.inputs.count > 0;
}
- (NSArray *)smc_inputs {
    SMCState *state = objc_getAssociatedObject(self, kState);
    return state.inputs.count && !gLayerDying ? [[self smc_inputs] arrayByAddingObjectsFromArray:state.inputs] : [self smc_inputs];
}
- (BOOL)smc_canAddOutput:(AVCaptureOutput *)output {
    SMCState *state = SMCStateOf(self);
    @synchronized (gLock) { if ([state.outputs containsObject:output]) return NO; }
    return YES;
}
- (void)smc_addOutput:(AVCaptureOutput *)output {
    // The real session stores it too (so `outputs` stays true); if it refuses, it does not matter.
    // While the real session checks it, the outputs already there must answer with their real connections only: it
    // walks them and asks each connection for its device, which a simulated one does not have (a second
    // `addOutput` of the same kind closed the app, 2026-12-19).
    gLayerDying++;
    @try { [self smc_addOutput:output]; } @catch (NSException *exception) {}
    gLayerDying--;
    SMCState *state = SMCStateOf(self);
    @synchronized (gLock) {
        if (![state.outputs containsObject:output]) [state.outputs addObject:output];
        [gOwners setObject:self forKey:output];
    }
}
- (void)smc_addOutputWithNoConnections:(AVCaptureOutput *)output { [self addOutput:output]; }
- (void)smc_removeOutput:(AVCaptureOutput *)output {
    SMCEndRecording(output, nil);
    gLayerDying++;
    @try { [self smc_removeOutput:output]; } @catch (NSException *exception) {}
    gLayerDying--;
    SMCState *state = SMCStateOf(self);
    @synchronized (gLock) { [state.outputs removeObject:output]; [gOwners removeObjectForKey:output]; }
}
/// Whether the simulator's own session has nothing to do here: the camera is ours, or there is no input at all. Flutter's
/// camera plugin opens a second, empty one for the sound, and the simulator took nine seconds to start or stop it.
// ponytail: the plugin adds the microphone to it later, and it stays stopped: its movies have no sound. Starting it for
// real then would, but opens the Mac's microphone, with its permission.
- (BOOL)smc_isOurs { return SMCStateOf(self).fake || [self smc_inputs].count == 0; }
- (void)smc_startRunning {
    SMCState *state = SMCStateOf(self);
    if (![self smc_isOurs]) return [self smc_startRunning];
    if (NSThread.isMainThread) SMCNoteOrientation(); else dispatch_async(dispatch_get_main_queue(), ^{ SMCNoteOrientation(); });
    [self willChangeValueForKey:@"running"];
    @synchronized (gLock) { state.announced = CGSizeZero; }
    state.running = YES;
    [self didChangeValueForKey:@"running"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:AVCaptureSessionDidStartRunningNotification object:self];
    });
}
- (void)smc_stopRunning {
    SMCState *state = SMCStateOf(self);
    if (!state.running && ![self smc_isOurs]) return [self smc_stopRunning];
    NSArray *outputs;
    @synchronized (gLock) { outputs = [state.outputs copy]; }
    for (AVCaptureOutput *output in outputs) SMCEndRecording(output, nil);
    [self willChangeValueForKey:@"running"];
    state.running = NO;
    [self didChangeValueForKey:@"running"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:AVCaptureSessionDidStopRunningNotification object:self];
    });
}
- (BOOL)smc_isRunning {
    SMCState *state = objc_getAssociatedObject(self, kState);
    return state.fake || state.running ? state.running : [self smc_isRunning];
}
// An app that wires the session by hand (`addInputWithNoConnections:`, `addOutputWithNoConnections:`, then
// `addConnection:`; Flutter's camera plugin does) gets the fake connection of its output from
// `AVCaptureConnection` below. The real session throws on it (crash of 2026-12-19): there is nothing to wire.
- (BOOL)smc_canAddConnection:(AVCaptureConnection *)connection {
    return [connection isKindOfClass:SMCConnection.class] ? YES : [self smc_canAddConnection:connection];
}
- (void)smc_addConnection:(AVCaptureConnection *)connection {
    if (![connection isKindOfClass:SMCConnection.class]) [self smc_addConnection:connection];
}
- (void)smc_removeConnection:(AVCaptureConnection *)connection {
    if (![connection isKindOfClass:SMCConnection.class]) [self smc_removeConnection:connection];
}
@end

@implementation AVCaptureConnection (SMC)
/// A connection made by hand, from the port of the simulated camera (or from none).
// ponytail: the object the caller allocated is left alone, uninitialized (its dealloc touches internals): a few bytes leak per connection.
+ (instancetype)smc_connectionWithInputPorts:(NSArray *)ports output:(AVCaptureOutput *)output {
    // Only for the app's own call: AVFoundation makes connections this way too while it adds an output, and must get a real one.
    return !SMCArePorts(ports) || !output || gLayerDying ? [self smc_connectionWithInputPorts:ports output:output] : (id)SMCConnectionOf(output);
}
- (instancetype)smc_initWithInputPorts:(NSArray *)ports output:(AVCaptureOutput *)output {
    if (!SMCArePorts(ports) || !output || gLayerDying) return [self smc_initWithInputPorts:ports output:output];
    SMCConnection *connection = SMCConnectionOf(output);
    CFRetain((__bridge CFTypeRef)connection); // the caller owns what an init returns and will release it once
    return (id)connection;
}
+ (instancetype)smc_connectionWithInputPort:(AVCaptureInputPort *)port videoPreviewLayer:(AVCaptureVideoPreviewLayer *)layer {
    return [port isKindOfClass:SMCPort.class] ? (id)layer.connection : [self smc_connectionWithInputPort:port videoPreviewLayer:layer];
}
- (instancetype)smc_initWithInputPort:(AVCaptureInputPort *)port videoPreviewLayer:(AVCaptureVideoPreviewLayer *)layer {
    if (![port isKindOfClass:SMCPort.class]) return [self smc_initWithInputPort:port videoPreviewLayer:layer];
    AVCaptureConnection *connection = layer.connection;
    if (connection) CFRetain((__bridge CFTypeRef)connection);
    return (id)connection;
}
@end

@implementation AVCaptureOutput (SMC)
- (AVCaptureConnection *)smc_connectionWithMediaType:(AVMediaType)type {
    AVCaptureConnection *real = [self smc_connectionWithMediaType:type];
    if (real || gLayerDying || !SMCFakeStateOfOutput(self)) return real;
    return [type isEqualToString:AVMediaTypeVideo] || [type isEqualToString:AVMediaTypeMetadataObject] ? SMCConnectionOf(self) : nil;
}
- (NSArray *)smc_connections {
    NSArray *real = [self smc_connections];
    return (real.count || gLayerDying || !SMCFakeStateOfOutput(self)) ? real : @[SMCConnectionOf(self)];
}
@end

// When it is destroyed, the layer asks for its connection to detach it from the session. If it gets the
// fake connection there (an uninitialized object), AVFoundation touches its internals and the app crashes
// (`-[AVCaptureConnection videoPreviewLayer]`, seen on 2026-12-16 when scrolling the preview off screen).
static void (*gLayerDealloc)(__unsafe_unretained id, SEL);
static void SMCLayerDealloc(__unsafe_unretained id self, SEL _cmd) {
    gLayerDying++;
    gLayerDealloc(self, _cmd);
    gLayerDying--;
}

@implementation AVCaptureVideoPreviewLayer (SMC)
- (void)smc_setSession:(AVCaptureSession *)session {
    gLayerDying++; // on a session change it also drops its previous connection (stack trace of 2026-12-16, 10:47)
    [self smc_setSession:session];
    gLayerDying--;
    @synchronized (gLock) { [gLayers addObject:self]; }
}
- (void)smc_setSessionWithNoConnection:(AVCaptureSession *)session {
    gLayerDying++;
    [self smc_setSessionWithNoConnection:session];
    gLayerDying--;
    @synchronized (gLock) { [gLayers addObject:self]; }
}
- (instancetype)smc_initWithSession:(AVCaptureSession *)session {
    AVCaptureVideoPreviewLayer *layer = [self smc_initWithSession:session];
    if (layer) @synchronized (gLock) { [gLayers addObject:layer]; }
    return layer;
}
- (AVCaptureConnection *)smc_connection {
    AVCaptureConnection *real = [self smc_connection];
    if (real || gLayerDying) return real;
    SMCState *state = self.session ? objc_getAssociatedObject(self.session, kState) : nil;
    if (!state.fake) return nil;
    SMCConnection *connection = objc_getAssociatedObject(self, kConnection);
    if (!connection) {
        connection = [SMCConnection alloc];
        // ponytail: never released. It is an uninitialized object and `-[AVCaptureConnection dealloc]` touches
        // its internals (crash of 2026-12-16 when its layer died). A leak of a few bytes per layer or output.
        CFRetain((__bridge CFTypeRef)connection);
        objc_setAssociatedObject(self, kConnection, connection, OBJC_ASSOCIATION_RETAIN);
    }
    return connection;
}
// From the layer to the 0…1 of the frame and back (the area a scanner reads, a tap to focus). The real ones ask the
// connection for the internals of its camera (crash of 2026-12-21).
// ponytail: like the codes below, scaled straight to the layer, without compensating for the aspect-fill crop.
- (BOOL)smc_isSimulated { return !gLayerDying && [self.connection isKindOfClass:SMCConnection.class] && !CGRectIsEmpty(self.bounds); }
- (CGRect)smc_metadataOutputRectOfInterestForRect:(CGRect)rect {
    if (![self smc_isSimulated]) return [self smc_metadataOutputRectOfInterestForRect:rect];
    return CGRectApplyAffineTransform(rect, CGAffineTransformMakeScale(1 / self.bounds.size.width, 1 / self.bounds.size.height));
}
- (CGRect)smc_rectForMetadataOutputRectOfInterest:(CGRect)rect {
    if (![self smc_isSimulated]) return [self smc_rectForMetadataOutputRectOfInterest:rect];
    return CGRectApplyAffineTransform(rect, CGAffineTransformMakeScale(self.bounds.size.width, self.bounds.size.height));
}
- (CGPoint)smc_captureDevicePointOfInterestForPoint:(CGPoint)point {
    if (![self smc_isSimulated]) return [self smc_captureDevicePointOfInterestForPoint:point];
    return CGPointMake(point.x / self.bounds.size.width, point.y / self.bounds.size.height);
}
- (CGPoint)smc_pointForCaptureDevicePointOfInterest:(CGPoint)point {
    if (![self smc_isSimulated]) return [self smc_pointForCaptureDevicePointOfInterest:point];
    return CGPointMake(point.x * self.bounds.size.width, point.y * self.bounds.size.height);
}
- (AVMetadataObject *)smc_transformedMetadataObjectForMetadataObject:(AVMetadataObject *)object {
    if (![object isKindOfClass:SMCCode.class]) return [self smc_transformedMetadataObjectForMetadataObject:object];
    // ponytail: scaled straight to the layer, without compensating for the aspect-fill crop.
    SMCCode *source = (id)object, *code = [SMCCode alloc];
    CGRect box = source.smcBounds, bounds = self.bounds;
    code.smcValue = source.smcValue;
    code.smcType = source.smcType;
    code.smcBounds = CGRectMake(box.origin.x * bounds.size.width, box.origin.y * bounds.size.height,
                                box.size.width * bounds.size.width, box.size.height * bounds.size.height);
    return code;
}
@end

@implementation AVCaptureMetadataOutput (SMC)
- (NSArray *)smc_availableMetadataObjectTypes {
    if (!SMCFakeStateOfOutput(self)) return [self smc_availableMetadataObjectTypes];
    return @[AVMetadataObjectTypeQRCode, AVMetadataObjectTypeEAN13Code, AVMetadataObjectTypeEAN8Code,
             AVMetadataObjectTypeCode128Code, AVMetadataObjectTypeCode39Code, AVMetadataObjectTypeCode93Code,
             AVMetadataObjectTypePDF417Code, AVMetadataObjectTypeAztecCode, AVMetadataObjectTypeDataMatrixCode,
             AVMetadataObjectTypeUPCECode, AVMetadataObjectTypeITF14Code];
}
- (void)smc_setMetadataObjectTypes:(NSArray *)types {
    // The real implementation throws an exception for types the simulator does not offer.
    objc_setAssociatedObject(self, kTypes, [types copy], OBJC_ASSOCIATION_RETAIN);
    if (!SMCFakeStateOfOutput(self)) @try { [self smc_setMetadataObjectTypes:types]; } @catch (NSException *exception) {}
}
- (NSArray *)smc_metadataObjectTypes {
    return objc_getAssociatedObject(self, kTypes) ?: [self smc_metadataObjectTypes];
}
@end

@implementation AVCapturePhotoOutput (SMC)
// The real one checks the size against the internals of the camera's format, which the simulated one does not have. Any
// is taken: a photo is always the size of the frames.
- (void)smc_setMaxPhotoDimensions:(CMVideoDimensions)size {
    if (!SMCFakeStateOfOutput(self)) return [self smc_setMaxPhotoDimensions:size];
    objc_setAssociatedObject(self, kPhotoSize, [NSValue valueWithBytes:&size objCType:@encode(CMVideoDimensions)], OBJC_ASSOCIATION_RETAIN);
}
// A burst of one: the system's document scanner makes its burst with as many as this says, and none is an exception.
- (NSUInteger)smc_maxBracketedCapturePhotoCount { return SMCFakeStateOfOutput(self) ? 1 : [self smc_maxBracketedCapturePhotoCount]; }
- (NSArray<NSNumber *> *)smc_supportedFlashModes {
    return SMCFakeStateOfOutput(self) ? @[@(AVCaptureFlashModeOff), @(AVCaptureFlashModeOn), @(AVCaptureFlashModeAuto)] : [self smc_supportedFlashModes];
}
- (CMVideoDimensions)smc_maxPhotoDimensions {
    NSValue *known = SMCFakeStateOfOutput(self) ? objc_getAssociatedObject(self, kPhotoSize) : nil;
    if (!known) return [self smc_maxPhotoDimensions];
    CMVideoDimensions size;
    [known getValue:&size size:sizeof size];
    return size;
}
- (void)smc_capturePhotoWithSettings:(AVCapturePhotoSettings *)settings delegate:(id<AVCapturePhotoCaptureDelegate>)delegate {
    if (!SMCFakeStateOfOutput(self)) return [self smc_capturePhotoWithSettings:settings delegate:delegate];
    CVPixelBufferRef buffer = NULL;
    @synchronized (gLock) { if (gLatest) buffer = CVPixelBufferRetain(gLatest); }
    if (!buffer) buffer = SMCTestFrame(0);
    CGImageRef cgImage = buffer ? SMCCopyImage(buffer) : NULL;
    SMCResolved *resolved = [SMCResolved alloc];
    resolved.smcID = settings.uniqueID;
    SMCPhoto *photo = [SMCPhoto alloc];
    if (cgImage) {
        resolved.smcDimensions = (CMVideoDimensions){ (int32_t)CGImageGetWidth(cgImage), (int32_t)CGImageGetHeight(cgImage) };
        photo.smcImage = [UIImage imageWithCGImage:cgImage];
        photo.smcData = UIImageJPEGRepresentation(photo.smcImage, 0.9);
        CGImageRelease(cgImage);
    }
    photo.smcResolved = resolved;
    if (buffer) CVPixelBufferRelease(buffer);
    NSError *error = photo.smcData ? nil : [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorUnknown userInfo:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([delegate respondsToSelector:@selector(captureOutput:willCapturePhotoForResolvedSettings:)])
            [delegate captureOutput:self willCapturePhotoForResolvedSettings:resolved];
        if ([delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhoto:error:)])
            [delegate captureOutput:self didFinishProcessingPhoto:photo error:error];
        if ([delegate respondsToSelector:@selector(captureOutput:didFinishCaptureForResolvedSettings:error:)])
            [delegate captureOutput:self didFinishCaptureForResolvedSettings:resolved error:error];
    });
}
@end

/// How to encode what the simulated camera gives. An app that writes its own movie takes this from its output, and with the
/// nothing the real one answers the writer closed it (Flutter's camera plugin on starting to record, 2026-12-21).
static NSDictionary *SMCEncoding(void) {
    CMVideoDimensions size = SMCDimensions();
    return @{AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @(size.width), AVVideoHeightKey: @(size.height)};
}

@implementation AVCaptureVideoDataOutput (SMC)
- (NSDictionary *)smc_recommendedVideoSettingsForAssetWriterWithOutputFileType:(AVFileType)type {
    return SMCFakeStateOfOutput(self) ? SMCEncoding() : [self smc_recommendedVideoSettingsForAssetWriterWithOutputFileType:type];
}
- (NSDictionary *)smc_recommendedVideoSettingsForVideoCodecType:(AVVideoCodecType)codec assetWriterOutputFileType:(AVFileType)type {
    return SMCFakeStateOfOutput(self) ? SMCEncoding() : [self smc_recommendedVideoSettingsForVideoCodecType:codec assetWriterOutputFileType:type];
}
- (NSArray *)smc_availableVideoCodecTypesForAssetWriterWithOutputFileType:(AVFileType)type {
    return SMCFakeStateOfOutput(self) ? @[AVVideoCodecTypeH264] : [self smc_availableVideoCodecTypesForAssetWriterWithOutputFileType:type];
}
@end

@implementation AVCaptureMovieFileOutput (SMC)
- (void)smc_startRecordingToOutputFileURL:(NSURL *)url recordingDelegate:(id<AVCaptureFileOutputRecordingDelegate>)delegate {
    if (!SMCFakeStateOfOutput(self)) return [self smc_startRecordingToOutputFileURL:url recordingDelegate:delegate];
    SMCEndRecording(self, nil); // starting another ends the one in progress
    SMCMovie *movie = [[SMCMovie alloc] initWithURL:url size:SMCDimensions()];
    movie.finished = ^(NSError *error) {
        [delegate captureOutput:self didFinishRecordingToOutputFileAtURL:url fromConnections:self.connections error:error];
    };
    if (movie.error) return [movie finishBecause:nil];
    objc_setAssociatedObject(self, kMovie, movie, OBJC_ASSOCIATION_RETAIN);
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([delegate respondsToSelector:@selector(captureOutput:didStartRecordingToOutputFileAtURL:fromConnections:)])
            [delegate captureOutput:self didStartRecordingToOutputFileAtURL:url fromConnections:self.connections];
    });
}
- (void)smc_stopRecording {
    if (SMCFakeStateOfOutput(self)) SMCEndRecording(self, nil);
    else [self smc_stopRecording];
}
- (BOOL)smc_isRecording { return objc_getAssociatedObject(self, kMovie) ? YES : [self smc_isRecording]; }
- (BOOL)smc_isRecordingPaused { return ((SMCMovie *)objc_getAssociatedObject(self, kMovie)).paused || [self smc_isRecordingPaused]; }
// ponytail: the delegate is not told of a pause (`didPauseRecording…`); the property says it.
- (void)smc_pauseRecording {
    if (SMCFakeStateOfOutput(self)) ((SMCMovie *)objc_getAssociatedObject(self, kMovie)).paused = YES;
    else [self smc_pauseRecording];
}
- (void)smc_resumeRecording {
    if (SMCFakeStateOfOutput(self)) ((SMCMovie *)objc_getAssociatedObject(self, kMovie)).paused = NO;
    else [self smc_resumeRecording];
}
- (NSURL *)smc_outputFileURL { return ((SMCMovie *)objc_getAssociatedObject(self, kMovie)).url ?: [self smc_outputFileURL]; }
- (CMTime)smc_recordedDuration {
    SMCMovie *movie = objc_getAssociatedObject(self, kMovie);
    return movie ? movie.duration : [self smc_recordedDuration];
}
- (NSArray *)smc_availableVideoCodecTypes { return SMCFakeStateOfOutput(self) ? @[AVVideoCodecTypeH264] : [self smc_availableVideoCodecTypes]; }
- (NSArray *)smc_supportedOutputSettingsKeysForConnection:(AVCaptureConnection *)connection {
    return SMCFakeStateOfOutput(self) ? @[AVVideoCodecKey] : [self smc_supportedOutputSettingsKeysForConnection:connection];
}
- (NSDictionary *)smc_outputSettingsForConnection:(AVCaptureConnection *)connection {
    return SMCFakeStateOfOutput(self) ? SMCEncoding() : [self smc_outputSettingsForConnection:connection];
}
- (void)smc_setOutputSettings:(NSDictionary *)settings forConnection:(AVCaptureConnection *)connection {
    if (!SMCFakeStateOfOutput(self)) [self smc_setOutputSettings:settings forConnection:connection];
}
@end

void SMCNetworkInstall(void);     // Network.m
void SMCImagePickerInstall(void); // ImagePicker.m
void SMCWebInstall(void);         // Web.m
void SMCEventsInstall(void);      // Events.m
void SMCHangsInstall(void);       // Hangs.m
void SMCSessionLogInstall(void);  // SessionLog.m
void SMCSystemLogInstall(void);   // SystemLog.m
void SMCAppearanceInstall(void);  // Appearance.m
void SMCInspectorInstall(void);   // Inspector.m

__attribute__((constructor)) static void SMCInstall(void) {
    // If the library arrives twice (injected and with dlopen from another path) there are two images and a
    // second swap would undo the first. This is not enough: the duplicated categories break things
    // too, so whoever calls dlopen must check this variable first (the connection code does).
    if (getenv("SIMULACRO_LOADED")) return;
    setenv("SIMULACRO_LOADED", "1", 1);
    SMCSessionLogInstall(); // first: opens the log the others append to
    SMCSystemLogInstall();
    SMCAppearanceInstall(); SMCInspectorInstall();
    SMCNetworkInstall();
    SMCImagePickerInstall();
    SMCWebInstall();
    SMCEventsInstall();
    SMCHangsInstall();
    SMCFlutterInstall();
    gLock = [NSObject new];
    gSessions = [NSHashTable weakObjectsHashTable];
    gLayers = [NSHashTable weakObjectsHashTable];
    gOwners = [NSMapTable weakToWeakObjectsMapTable];
    gQueue = dispatch_queue_create("simulacro.camera", DISPATCH_QUEUE_SERIAL);

    for (Class fake in @[SMCRange.class, SMCFormat.class, SMCInput.class, SMCPort.class, SMCConnection.class, SMCCode.class, SMCResolved.class, SMCPhoto.class])
        SMCAnswerNothing(fake, YES);
    // The real device answers without its internals, but throws at whatever is set: "Not supported by this device".
    SMCAnswerNothing(SMCDevice.class, NO);

    Class deviceMeta = object_getClass(AVCaptureDevice.class);
    SMCSwap(deviceMeta, @selector(defaultDeviceWithMediaType:), @selector(smc_defaultDeviceWithMediaType:));
    SMCSwap(deviceMeta, @selector(defaultDeviceWithDeviceType:mediaType:position:), @selector(smc_defaultDeviceWithDeviceType:mediaType:position:));
    SMCSwap(deviceMeta, @selector(devicesWithMediaType:), @selector(smc_devicesWithMediaType:));
    SMCSwap(deviceMeta, @selector(deviceWithUniqueID:), @selector(smc_deviceWithUniqueID:));
    SMCSwap(deviceMeta, @selector(authorizationStatusForMediaType:), @selector(smc_authorizationStatusForMediaType:));
    SMCSwap(deviceMeta, @selector(requestAccessForMediaType:completionHandler:), @selector(smc_requestAccessForMediaType:completionHandler:));
    SMCSwap(AVCaptureDeviceDiscoverySession.class, @selector(devices), @selector(smc_devices));
    SMCSwap(object_getClass(AVCaptureDeviceDiscoverySession.class), @selector(discoverySessionWithDeviceTypes:mediaType:position:), @selector(smc_discoverySessionWithDeviceTypes:mediaType:position:));
    SMCSwap(object_getClass(AVCaptureDeviceInput.class), @selector(deviceInputWithDevice:error:), @selector(smc_deviceInputWithDevice:error:));
    SMCSwap(AVCaptureDeviceInput.class, @selector(initWithDevice:error:), @selector(smc_initWithDevice:error:));

    Class session = AVCaptureSession.class;
    SMCSwap(session, @selector(canAddInput:), @selector(smc_canAddInput:));
    SMCSwap(session, @selector(addInput:), @selector(smc_addInput:));
    SMCSwap(session, @selector(addInputWithNoConnections:), @selector(smc_addInputWithNoConnections:));
    SMCSwap(session, @selector(removeInput:), @selector(smc_removeInput:));
    SMCSwap(session, @selector(inputs), @selector(smc_inputs));
    SMCSwap(session, @selector(canAddOutput:), @selector(smc_canAddOutput:));
    SMCSwap(session, @selector(addOutput:), @selector(smc_addOutput:));
    SMCSwap(session, @selector(addOutputWithNoConnections:), @selector(smc_addOutputWithNoConnections:));
    SMCSwap(session, @selector(removeOutput:), @selector(smc_removeOutput:));
    SMCSwap(session, @selector(canAddConnection:), @selector(smc_canAddConnection:));
    SMCSwap(session, @selector(addConnection:), @selector(smc_addConnection:));
    SMCSwap(session, @selector(removeConnection:), @selector(smc_removeConnection:));
    SMCSwap(object_getClass(AVCaptureConnection.class), @selector(connectionWithInputPorts:output:), @selector(smc_connectionWithInputPorts:output:));
    SMCSwap(AVCaptureConnection.class, @selector(initWithInputPorts:output:), @selector(smc_initWithInputPorts:output:));
    SMCSwap(object_getClass(AVCaptureConnection.class), @selector(connectionWithInputPort:videoPreviewLayer:), @selector(smc_connectionWithInputPort:videoPreviewLayer:));
    SMCSwap(AVCaptureConnection.class, @selector(initWithInputPort:videoPreviewLayer:), @selector(smc_initWithInputPort:videoPreviewLayer:));
    SMCSwap(session, @selector(startRunning), @selector(smc_startRunning));
    SMCSwap(session, @selector(stopRunning), @selector(smc_stopRunning));
    SMCSwap(session, @selector(isRunning), @selector(smc_isRunning));

    SMCSwap(AVCaptureOutput.class, @selector(connectionWithMediaType:), @selector(smc_connectionWithMediaType:));
    SMCSwap(AVCaptureOutput.class, @selector(connections), @selector(smc_connections));
    Class layer = AVCaptureVideoPreviewLayer.class;
    Method layerDealloc = class_getInstanceMethod(layer, NSSelectorFromString(@"dealloc"));
    gLayerDealloc = (void (*)(__unsafe_unretained id, SEL))method_setImplementation(layerDealloc, (IMP)SMCLayerDealloc);
    SMCSwap(layer, @selector(setSession:), @selector(smc_setSession:));
    SMCSwap(layer, @selector(setSessionWithNoConnection:), @selector(smc_setSessionWithNoConnection:));
    SMCSwap(layer, @selector(initWithSession:), @selector(smc_initWithSession:));
    SMCSwap(layer, @selector(connection), @selector(smc_connection));
    SMCSwap(layer, @selector(transformedMetadataObjectForMetadataObject:), @selector(smc_transformedMetadataObjectForMetadataObject:));
    SMCSwap(layer, @selector(metadataOutputRectOfInterestForRect:), @selector(smc_metadataOutputRectOfInterestForRect:));
    SMCSwap(layer, @selector(rectForMetadataOutputRectOfInterest:), @selector(smc_rectForMetadataOutputRectOfInterest:));
    SMCSwap(layer, @selector(captureDevicePointOfInterestForPoint:), @selector(smc_captureDevicePointOfInterestForPoint:));
    SMCSwap(layer, @selector(pointForCaptureDevicePointOfInterest:), @selector(smc_pointForCaptureDevicePointOfInterest:));
    SMCSwap(VNRequest.class, @selector(initWithCompletionHandler:), @selector(smc_initWithCompletionHandler:));
    SMCSwap(VNImageRequestHandler.class, @selector(performRequests:error:), @selector(smc_performRequests:error:));
    Class metadata = AVCaptureMetadataOutput.class;
    SMCSwap(metadata, @selector(availableMetadataObjectTypes), @selector(smc_availableMetadataObjectTypes));
    SMCSwap(metadata, @selector(setMetadataObjectTypes:), @selector(smc_setMetadataObjectTypes:));
    SMCSwap(metadata, @selector(metadataObjectTypes), @selector(smc_metadataObjectTypes));
    SMCSwap(AVCapturePhotoOutput.class, @selector(capturePhotoWithSettings:delegate:), @selector(smc_capturePhotoWithSettings:delegate:));
    SMCSwap(AVCapturePhotoOutput.class, @selector(setMaxPhotoDimensions:), @selector(smc_setMaxPhotoDimensions:));
    SMCSwap(AVCapturePhotoOutput.class, @selector(maxPhotoDimensions), @selector(smc_maxPhotoDimensions));
    SMCSwap(AVCapturePhotoOutput.class, @selector(supportedFlashModes), @selector(smc_supportedFlashModes));
    SMCSwap(AVCapturePhotoOutput.class, @selector(maxBracketedCapturePhotoCount), @selector(smc_maxBracketedCapturePhotoCount));

    Class data = AVCaptureVideoDataOutput.class, movie = AVCaptureMovieFileOutput.class;
    SMCSwap(data, @selector(recommendedVideoSettingsForAssetWriterWithOutputFileType:), @selector(smc_recommendedVideoSettingsForAssetWriterWithOutputFileType:));
    SMCSwap(data, @selector(recommendedVideoSettingsForVideoCodecType:assetWriterOutputFileType:), @selector(smc_recommendedVideoSettingsForVideoCodecType:assetWriterOutputFileType:));
    SMCSwap(data, @selector(availableVideoCodecTypesForAssetWriterWithOutputFileType:), @selector(smc_availableVideoCodecTypesForAssetWriterWithOutputFileType:));
    SMCSwap(movie, @selector(startRecordingToOutputFileURL:recordingDelegate:), @selector(smc_startRecordingToOutputFileURL:recordingDelegate:));
    SMCSwap(movie, @selector(stopRecording), @selector(smc_stopRecording));
    SMCSwap(movie, @selector(isRecording), @selector(smc_isRecording));
    if (@available(iOS 18.0, *)) {
        SMCSwap(movie, @selector(isRecordingPaused), @selector(smc_isRecordingPaused));
        SMCSwap(movie, @selector(pauseRecording), @selector(smc_pauseRecording));
        SMCSwap(movie, @selector(resumeRecording), @selector(smc_resumeRecording));
    }
    SMCSwap(movie, @selector(outputFileURL), @selector(smc_outputFileURL));
    SMCSwap(movie, @selector(recordedDuration), @selector(smc_recordedDuration));
    SMCSwap(movie, @selector(availableVideoCodecTypes), @selector(smc_availableVideoCodecTypes));
    SMCSwap(movie, @selector(supportedOutputSettingsKeysForConnection:), @selector(smc_supportedOutputSettingsKeysForConnection:));
    SMCSwap(movie, @selector(outputSettingsForConnection:), @selector(smc_outputSettingsForConnection:));
    SMCSwap(movie, @selector(setOutputSettings:forConnection:), @selector(smc_setOutputSettings:forConnection:));

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gQueue);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 30, NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { SMCTick(); } });
    dispatch_resume(timer);
    static dispatch_source_t keep;
    keep = timer;
    NSLog(@"Simulacro: camera and network monitor active in %@", NSBundle.mainBundle.bundleIdentifier);
}
