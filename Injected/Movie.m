// Recording with the simulated camera: the file behind AVCaptureMovieFileOutput (Camera.m feeds it) and behind the
// system's camera screen in video mode (ImagePicker.m).
#import "Movie.h"

@implementation SMCMovie {
    AVAssetWriter *_writer;
    AVAssetWriterInput *_input;
    AVAssetWriterInputPixelBufferAdaptor *_adaptor;
    CMTime _last; // when the previous frame arrived; invalid at the start and after a pause
    CMTime _written;
}

- (instancetype)initWithURL:(NSURL *)url size:(CMVideoDimensions)size {
    if (!(self = [super init])) return nil;
    _url = url;
    _last = _written = kCMTimeInvalid;
    _duration = kCMTimeZero;
    NSError *error = nil;
    _writer = [AVAssetWriter assetWriterWithURL:url
                                       fileType:[url.pathExtension.lowercaseString isEqualToString:@"mp4"] ? AVFileTypeMPEG4 : AVFileTypeQuickTimeMovie
                                          error:&error];
    // The encoder only takes even sizes.
    _input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @(size.width & ~1), AVVideoHeightKey: @(size.height & ~1)}];
    _input.expectsMediaDataInRealTime = YES;
    _adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:_input sourcePixelBufferAttributes:@{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(size.width & ~1), (id)kCVPixelBufferHeightKey: @(size.height & ~1)}];
    if (_writer) [_writer addInput:_input];
    if ([_writer startWriting]) [_writer startSessionAtSourceTime:kCMTimeZero];
    else _error = error ?: _writer.error ?: [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorUnknown userInfo:nil];
    return self;
}

/// Where the next frame goes, or an invalid time if it does not. What is recorded is time not paused.
- (CMTime)nextTime {
    if (self.paused) _last = kCMTimeInvalid;
    if (self.paused || _error) return kCMTimeInvalid;
    CMTime now = CMClockGetTime(CMClockGetHostTimeClock());
    if (CMTIME_IS_VALID(_last)) _duration = CMTimeAdd(_duration, CMTimeSubtract(now, _last));
    _last = now;
    BOOL later = CMTIME_IS_INVALID(_written) || CMTimeCompare(_duration, _written) > 0;
    return later && _input.readyForMoreMediaData ? _duration : kCMTimeInvalid;
}

- (void)append:(CVPixelBufferRef)buffer at:(CMTime)time {
    if ([_adaptor appendPixelBuffer:buffer withPresentationTime:time]) _written = time;
    else _error = _writer.error;
}

- (void)append:(CVPixelBufferRef)buffer {
    CMTime time = [self nextTime];
    if (CMTIME_IS_VALID(time)) [self append:buffer at:time];
}

- (void)appendImage:(CGImageRef)image {
    CMTime time = [self nextTime];
    CVPixelBufferRef buffer = NULL;
    if (!image || CMTIME_IS_INVALID(time) || CVPixelBufferPoolCreatePixelBuffer(NULL, _adaptor.pixelBufferPool, &buffer) != kCVReturnSuccess) return;
    CVPixelBufferLockBaseAddress(buffer, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    CGContextRef context = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(buffer), width, height, 8, CVPixelBufferGetBytesPerRow(buffer), space,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    [self append:buffer at:time];
    CVPixelBufferRelease(buffer);
}

- (void)finishBecause:(NSError *)reason {
    void (^finished)(NSError *) = self.finished;
    self.finished = nil;
    void (^tell)(NSError *) = ^(NSError *error) { if (finished) dispatch_async(dispatch_get_main_queue(), ^{ finished(error); }); };
    if (_error) return tell(_error);
    if (CMTIME_IS_INVALID(_written)) { // not one frame: there is no movie to close
        [_writer cancelWriting];
        return tell([NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorNoDataCaptured userInfo:nil]);
    }
    if (!self.paused && CMTIME_IS_VALID(_last)) // the last frame lasts until now
        _duration = CMTimeAdd(_duration, CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), _last));
    [_input markAsFinished];
    [_writer endSessionAtSourceTime:_duration];
    AVAssetWriter *writer = _writer;
    [writer finishWritingWithCompletionHandler:^{ tell(writer.status == AVAssetWriterStatusCompleted ? reason : writer.error); }];
}
@end
