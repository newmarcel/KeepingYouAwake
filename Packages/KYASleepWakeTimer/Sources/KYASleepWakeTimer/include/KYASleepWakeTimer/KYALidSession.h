//
//  KYALidSession.h
//  KYASleepWakeTimer
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class KYALidSession;

typedef NS_ENUM(NSInteger, KYALidSessionEvent)
{
    /// The service acknowledged the lease: the Mac stays awake with the lid closed.
    KYALidSessionEventAcquired = 0,

    /// The lease could not be acquired or was lost; the error says why.
    KYALidSessionEventFailed,

    /// The service confirmed the release, or no lease was ever requested.
    KYALidSessionEventReleased,

    /// The release was not confirmed; the error says why.
    KYALidSessionEventReleaseFailed,
};

/// Creates the connection to the lid service, or fails with a user-presentable error.
/// Called once, off the main thread.
typedef NSXPCConnection *_Nullable (^KYALidSessionConnectionFactory)(NSError *_Nullable *_Nullable error);

/// Called on the main queue. A session reports at most one of Acquired, and
/// then exactly one of Failed, Released or ReleaseFailed.
typedef void (^KYALidSessionEventHandler)(KYALidSession *session, KYALidSessionEvent event, NSError *_Nullable error);

/// One activation's lease on the lid service, held by its own XPC connection.
///
/// Use on the main thread only. A session is single use: after it fails or is
/// released, create a new one.
@interface KYALidSession : NSObject

- (instancetype)init NS_UNAVAILABLE;

/// @param connectionFactory Creates the session's connection
/// @param eventHandler Receives the session's events
- (instancetype)initWithConnectionFactory:(KYALidSessionConnectionFactory)connectionFactory
                             eventHandler:(KYALidSessionEventHandler)eventHandler NS_DESIGNATED_INITIALIZER;

/// How long connecting, acquiring and releasing may each take before the
/// session fails (or reports a failed release). Defaults to 10 seconds; read
/// when each step starts.
@property (nonatomic) NSTimeInterval replyTimeout;

/// Connects and asks the service for the lease.
- (void)acquire;

/// Gives the lease back and closes the connection. Does nothing once the
/// session has failed or was released.
- (void)releaseLease;

@end

NS_ASSUME_NONNULL_END
