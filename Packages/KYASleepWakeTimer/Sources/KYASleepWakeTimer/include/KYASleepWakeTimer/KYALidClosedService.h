//
//  KYALidClosedService.h
//  KYASleepWakeTimer
//

#import <Foundation/Foundation.h>
#import <KYACommon/KYAExport.h>

NS_ASSUME_NONNULL_BEGIN

KYA_EXPORT NSErrorDomain const KYALidClosedErrorDomain;

/// Errors with a localized description and recovery suggestion.
typedef NS_ERROR_ENUM(KYALidClosedErrorDomain, KYALidClosedError)
{
    /// The service is registered but not allowed to run in System Settings.
    KYALidClosedErrorRequiresApproval = 1,

    /// The service is not registered.
    KYALidClosedErrorNotRegistered,

    /// The service could not be registered; see `NSUnderlyingErrorKey`.
    KYALidClosedErrorRegistrationFailed,

    /// The approved service could not be reached or did not answer in time.
    KYALidClosedErrorAcquireFailed,

    /// The connection to the service ended during the activation.
    KYALidClosedErrorLost,

    /// The service did not confirm the release of the lease.
    KYALidClosedErrorReleaseFailed,

    /// The service answered, but refused the lease.
    KYALidClosedErrorRefused,

    /// The service's approval status could not be determined.
    KYALidClosedErrorStatusUnavailable,
};

typedef NS_ENUM(NSInteger, KYALidClosedApproval)
{
    /// The service is allowed to run.
    KYALidClosedApprovalApproved = 0,

    /// The user must allow the service in System Settings.
    KYALidClosedApprovalRequired,

    /// The service could not be registered.
    KYALidClosedApprovalFailed,
};

/// The privileged service that keeps a portable Mac awake with its lid closed.
@interface KYALidClosedService : NSObject

- (instancetype)init NS_UNAVAILABLE;

/// YES on macOS 13 or later when this app embeds the service and the Mac has a lid.
@property (class, nonatomic, readonly, getter=isSupported) BOOL supported;

/// Registers the service unless it already is. Call only after the user
/// opted in; registering asks macOS for approval in System Settings.
/// @param completion Called on the main queue; the error is set for
///                   `KYALidClosedApprovalFailed`.
+ (void)registerWithCompletion:(void (^)(KYALidClosedApproval approval, NSError *_Nullable error))completion API_AVAILABLE(macos(13.0));

/// Unregisters and registers the service again, so macOS picks up a changed
/// service, for example after an update. Unregistering stops the service at
/// once and ends every user account's lease: call only after the user
/// confirmed that no account is keeping the Mac awake with the lid closed.
/// @param completion Called on the main queue; the error is set for
///                   `KYALidClosedApprovalFailed`.
+ (void)reinstallWithCompletion:(void (^)(KYALidClosedApproval approval, NSError *_Nullable error))completion API_AVAILABLE(macos(13.0));

/// Opens the System Settings pane where the user allows the service.
+ (void)openSystemSettings API_AVAILABLE(macos(13.0));

@end

NS_ASSUME_NONNULL_END
