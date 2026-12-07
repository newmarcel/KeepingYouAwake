//
//  KYALidClosedService+Private.h
//  KYASleepWakeTimer
//

#import <KYASleepWakeTimer/KYALidClosedService.h>

NS_ASSUME_NONNULL_BEGIN

/// Creates an error with the code's localized description and recovery suggestion.
NSError *KYALidClosedErrorCreate(KYALidClosedError code, NSError *_Nullable underlyingError);

@interface KYALidClosedService ()

/// Connects to the service if it is allowed to run, without registering it.
/// Blocks on Service Management; call off the main thread.
+ (nullable NSXPCConnection *)makeConnectionWithError:(NSError *_Nullable *_Nullable)error API_AVAILABLE(macos(13.0));

@end

NS_ASSUME_NONNULL_END
