//
//  KYALidSessionProtocol.h
//  KYASleepWakeTimer
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The launchd label and privileged Mach service name of the lid service.
#define KYA_LID_SERVICE_NAME @"info.marcel-dierkes.KeepingYouAwake.LidService"

/// The launch daemon property list embedded in the Direct app bundle.
#define KYA_LID_SERVICE_PLIST_NAME KYA_LID_SERVICE_NAME @".plist"

/// The XPC interface of the lid service.
///
/// A lease keeps a portable Mac awake with its lid closed. It belongs to a
/// single XPC connection: invalidating the connection ends the lease, and
/// the policy is restored only after the last lease of every client ends.
@protocol KYALidSessionProtocol

/// Acquires the connection's lease.
/// @param reply YES once the Mac is kept awake with the lid closed.
- (void)acquireWithReply:(void (^)(BOOL success))reply;

/// Releases the connection's lease.
/// @param reply YES once the lease no longer keeps the Mac awake.
- (void)releaseWithReply:(void (^)(BOOL success))reply;

@end

NS_ASSUME_NONNULL_END
