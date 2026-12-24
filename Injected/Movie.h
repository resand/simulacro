#import <AVFoundation/AVFoundation.h>

/// A movie file made from the frames of the simulated camera. Not thread-safe: one queue at a time.
// ponytail: H.264 and no sound. Sound would need the simulator's microphone, and with it its permission.
@interface SMCMovie : NSObject
@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly) NSError *error; // set when the file could not be started, or stopped being writable
@property (nonatomic, readonly) CMTime duration;
@property (nonatomic) BOOL paused;
@property (nonatomic, copy) void (^finished)(NSError *error);
- (instancetype)initWithURL:(NSURL *)url size:(CMVideoDimensions)size;
- (void)append:(CVPixelBufferRef)buffer;
- (void)appendImage:(CGImageRef)image;
/// Calls `finished`, on the main queue, once the file can be read. `reason` is why it ended, if the app did not ask for it.
- (void)finishBecause:(NSError *)reason;
@end

