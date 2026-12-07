//
//  KYALidService.h
//  KYALidService
//

#import <Foundation/Foundation.h>
#import <KYASleepWakeTimer/KYALidSessionProtocol.h>
#import "KYALidPolicy.h"

NS_ASSUME_NONNULL_BEGIN

@class KYALidService;

/// A connection's claim on the lid policy, exported to and kept alive by
/// that connection.
@interface KYALidLease : NSObject <KYALidSessionProtocol>
- (instancetype)initWithService:(KYALidService *)service NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Accepts the app's connections and applies their leases to the policy, one
/// at a time on its serial queue.
@interface KYALidService : NSObject <NSXPCListenerDelegate>
/// The serial queue that owns the policy.
@property (nonatomic, readonly) dispatch_queue_t queue;
- (instancetype)initWithPolicy:(KYALidPolicy *)policy listener:(NSXPCListener *)listener NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
/// Recovers, then accepts connections from the app signed by this service's team.
- (void)run;
/// Accepts connections meeting the requirement; nil rejects every connection.
- (void)listenWithClientRequirement:(nullable NSString *)requirement;
- (void)acquireLease:(KYALidLease *)lease reply:(void (^)(BOOL success))reply;
- (void)releaseLease:(KYALidLease *)lease reply:(void (^)(BOOL success))reply;
/// Ends the lease of a connection that is gone.
- (void)endLease:(KYALidLease *)lease;
@end

NS_ASSUME_NONNULL_END
