#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Swift cannot catch an Objective-C exception: one raised under Swift code ends the app. Some
/// AppKit and AVFoundation calls raise them for conditions the caller cannot check beforehand,
/// such as AVAudioEngine while the microphone is being switched.
@interface ObjCException : NSObject

/// Runs `block`; an Objective-C exception it raises comes back as a thrown error in Swift.
+ (BOOL)catching:(NS_NOESCAPE void (^)(void))block error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
