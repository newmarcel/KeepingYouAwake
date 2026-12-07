//
//  main.m
//  KYALidService
//

#import <Security/Security.h>
#import <os/log.h>
#import <signal.h>
#import "KYALidService.h"

NS_ASSUME_NONNULL_BEGIN

/// The code signing identifier of the only app allowed to hold leases.
static NSString * const KYAClientIdentifier = @"info.marcel-dierkes.KeepingYouAwake";

static NSString *KYARequirement(NSString *identifier, NSString *teamIdentifier)
{
    return [NSString stringWithFormat:@"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"%@\"", identifier, teamIdentifier];
}

/// Returns the team that signed this service, or nil when the service is
/// unsigned, ad hoc signed or not signed with an Apple issued certificate.
static NSString *_Nullable KYAVerifiedTeamIdentifier(os_log_t log)
{
    SecCodeRef rawCode = NULL;
    OSStatus status = SecCodeCopySelf(kSecCSDefaultFlags, &rawCode);
    id code = CFBridgingRelease(rawCode);
    if(status != errSecSuccess)
    {
        os_log_error(log, "Could not read the service's code signature (%d).", (int)status);
        return nil;
    }

    CFDictionaryRef rawInformation = NULL;
    status = SecCodeCopySigningInformation((__bridge SecStaticCodeRef)code, kSecCSSigningInformation, &rawInformation);
    NSDictionary *information = CFBridgingRelease(rawInformation);
    NSString *teamIdentifier = information[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
    NSCharacterSet *invalidCharacters = NSCharacterSet.alphanumericCharacterSet.invertedSet;
    if(status != errSecSuccess || teamIdentifier.length == 0 || [teamIdentifier rangeOfCharacterFromSet:invalidCharacters].location != NSNotFound)
    {
        os_log_error(log, "The service has no team signature (%d).", (int)status);
        return nil;
    }

    SecRequirementRef rawRequirement = NULL;
    status = SecRequirementCreateWithString((__bridge CFStringRef)KYARequirement(KYA_LID_SERVICE_NAME, teamIdentifier), kSecCSDefaultFlags, &rawRequirement);
    id requirement = CFBridgingRelease(rawRequirement);
    if(status == errSecSuccess)
    {
        status = SecCodeCheckValidity((__bridge SecCodeRef)code, kSecCSDefaultFlags, (__bridge SecRequirementRef)requirement);
    }
    if(status != errSecSuccess)
    {
        os_log_error(log, "The service's signature is not valid for team %{public}@ (%d).", teamIdentifier, (int)status);
        return nil;
    }
    return teamIdentifier;
}

@interface KYALidLease ()
@property (nonatomic, readonly) KYALidService *service;
/// Set once the connection is gone. Only the service queue touches it.
@property (nonatomic) BOOL ended;
@end

@implementation KYALidLease

- (instancetype)initWithService:(KYALidService *)service
{
    self = [super init];
    if(self)
    {
        _service = service;
    }
    return self;
}

- (void)acquireWithReply:(void (^)(BOOL))reply
{
    [self.service acquireLease:self reply:reply];
}

- (void)releaseWithReply:(void (^)(BOOL))reply
{
    [self.service releaseLease:self reply:reply];
}

@end

@interface KYALidService ()
@property (nonatomic, readonly) os_log_t log;
@property (nonatomic, readonly) KYALidPolicy *policy;
@property (nonatomic, readonly) NSMutableSet<KYALidLease *> *heldLeases;
@property (nonatomic, readonly) NSXPCListener *listener;
@property (nonatomic, copy, nullable) NSString *clientRequirement;
@property (nonatomic, copy) NSArray<dispatch_source_t> *signalSources;
@end

@implementation KYALidService

- (instancetype)initWithPolicy:(KYALidPolicy *)policy listener:(NSXPCListener *)listener
{
    self = [super init];
    if(self)
    {
        _queue = dispatch_queue_create("info.marcel-dierkes.KeepingYouAwake.LidService.policy", DISPATCH_QUEUE_SERIAL);
        _log = os_log_create("info.marcel-dierkes.KeepingYouAwake.LidService", "Service");
        _policy = policy;
        _heldLeases = [NSMutableSet new];
        _listener = listener;
    }
    return self;
}

- (void)run
{
    self.signalSources = @[[self terminateOnSignal:SIGTERM], [self terminateOnSignal:SIGINT]];

    // A previous run may have crashed while holding leases.
    dispatch_sync(self.queue, ^{
        [self exitIfRecoveryFails];
    });

    NSString *teamIdentifier = KYAVerifiedTeamIdentifier(self.log);
    [self listenWithClientRequirement:teamIdentifier == nil ? nil : KYARequirement(KYAClientIdentifier, teamIdentifier)];
}

- (void)listenWithClientRequirement:(nullable NSString *)requirement
{
    self.clientRequirement = requirement;
    if(requirement != nil)
    {
        [self.listener setConnectionCodeSigningRequirement:requirement];
    }
    self.listener.delegate = self;
    [self.listener activate];
}

- (dispatch_source_t)terminateOnSignal:(int)signalNumber
{
    signal(signalNumber, SIG_IGN);
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)signalNumber, 0, self.queue);
    __weak KYALidService *weakSelf = self;
    dispatch_source_set_event_handler(source, ^{
        [weakSelf terminate];
    });
    dispatch_resume(source);
    return source;
}

#pragma mark - NSXPCListenerDelegate

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection
{
    // Without a verified team, no client can be authenticated.
    if(self.clientRequirement == nil)
    {
        return NO;
    }

    KYALidLease *lease = [[KYALidLease alloc] initWithService:self];
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(KYALidSessionProtocol)];
    connection.exportedObject = lease;
    connection.invalidationHandler = ^{
        [self endLease:lease];
    };
    [connection activate];
    return YES;
}

#pragma mark - Leases

- (void)acquireLease:(KYALidLease *)lease reply:(void (^)(BOOL))reply
{
    dispatch_async(self.queue, ^{
        reply([self holdLease:lease]);
        [self exitIfRecoveryFails];
    });
}

- (void)releaseLease:(KYALidLease *)lease reply:(void (^)(BOOL))reply
{
    dispatch_async(self.queue, ^{
        reply([self dropLease:lease]);
        [self exitIfRecoveryFails];
    });
}

- (void)endLease:(KYALidLease *)lease
{
    dispatch_async(self.queue, ^{
        lease.ended = YES;
        [self dropLease:lease];
        [self exitIfRecoveryFails];
    });
}

- (BOOL)holdLease:(KYALidLease *)lease
{
    // The invalidation handler can run before an acquire sent just before
    // the disconnect; no connection is left to release that lease.
    if(lease.ended)
    {
        return NO;
    }
    if([self.heldLeases containsObject:lease])
    {
        return YES;
    }

    NSError *error;
    if(![self.policy acquireWithError:&error])
    {
        os_log_error(self.log, "Could not keep the Mac awake with the lid closed: %{public}@", error);
        return NO;
    }
    [self.heldLeases addObject:lease];
    return YES;
}

- (BOOL)dropLease:(KYALidLease *)lease
{
    if(![self.heldLeases containsObject:lease])
    {
        return YES;
    }
    [self.heldLeases removeObject:lease];

    NSError *error;
    if(![self.policy releaseWithError:&error])
    {
        os_log_error(self.log, "Could not restore the sleep setting: %{public}@", error);
        return NO;
    }
    return YES;
}

#pragma mark - Recovery

/// Exits with a failure once no lease is held and the sleep setting could not
/// be restored, so launchd relaunches the service and retries the recovery.
- (void)exitIfRecoveryFails
{
    if(self.policy.leaseCount > 0 || [self recover])
    {
        return;
    }
    exit(EXIT_FAILURE);
}

- (BOOL)recover
{
    if(!self.policy.needsRecovery)
    {
        return YES;
    }
    NSError *error;
    if(![self.policy recoverWithError:&error])
    {
        os_log_error(self.log, "Could not recover the sleep setting: %{public}@", error);
        return NO;
    }
    return YES;
}

- (void)terminate
{
    [self.listener invalidate];
    for(KYALidLease *lease in self.heldLeases.allObjects)
    {
        [self dropLease:lease];
    }
    exit([self recover] ? EXIT_SUCCESS : EXIT_FAILURE);
}

@end

NS_ASSUME_NONNULL_END

int main(void)
{
    @autoreleasepool
    {
        NSXPCListener *listener = [[NSXPCListener alloc] initWithMachServiceName:KYA_LID_SERVICE_NAME];
        // The listener only holds its delegate weakly, and ARC may release a
        // local after its last use; keep the service until the process exits.
        NS_VALID_UNTIL_END_OF_SCOPE KYALidService *service = [[KYALidService alloc] initWithPolicy:[KYALidPolicy systemPolicy] listener:listener];
        [service run];
        dispatch_main();
    }
}
