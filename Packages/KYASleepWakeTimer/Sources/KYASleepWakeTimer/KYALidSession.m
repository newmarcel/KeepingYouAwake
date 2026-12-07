//
//  KYALidSession.m
//  KYASleepWakeTimer
//

#import "KYALidSession.h"
#import <KYASleepWakeTimer/KYALidSessionProtocol.h>
#import <KYACommon/KYACommon.h>
#import "KYALidClosedService+Private.h"
#import <errno.h>

typedef NS_ENUM(NSInteger, KYALidSessionState)
{
    KYALidSessionStateIdle = 0,
    KYALidSessionStateConnecting,
    KYALidSessionStateAcquiring,
    KYALidSessionStateAcquired,
    KYALidSessionStateReleasing,
    KYALidSessionStateEnded,
};

@interface KYALidSession ()
@property (copy, nonatomic) KYALidSessionConnectionFactory connectionFactory;
@property (copy, nonatomic) KYALidSessionEventHandler eventHandler;
@property (nonatomic) KYALidSessionState state;
@property (nonatomic, nullable) NSXPCConnection *connection;
@property (nonatomic) os_log_t log;
@end

@implementation KYALidSession

- (instancetype)initWithConnectionFactory:(KYALidSessionConnectionFactory)connectionFactory
                             eventHandler:(KYALidSessionEventHandler)eventHandler
{
    NSParameterAssert(connectionFactory);
    NSParameterAssert(eventHandler);

    self = [super init];
    if(self)
    {
        self.connectionFactory = connectionFactory;
        self.eventHandler = eventHandler;
        self.log = KYALogCreateWithCategory("LidSession");
    }
    return self;
}

- (void)dealloc
{
    // The service ends the lease of a closed connection.
    [_connection invalidate];
}

#pragma mark - Acquire

- (void)acquire
{
    NSAssert(NSThread.isMainThread, @"%@ is main thread only.", self);
    if(self.state != KYALidSessionStateIdle) { return; }
    self.state = KYALidSessionStateConnecting;
    [self armTimeoutForState:KYALidSessionStateConnecting];

    // Only the caller keeps the session alive while connecting.
    AutoWeak weakSelf = self;
    Auto connectionFactory = self.connectionFactory;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        Auto connection = connectionFactory(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            Auto strongSelf = weakSelf;
            if(strongSelf == nil)
            {
                [connection invalidate];
                return;
            }
            [strongSelf didMakeConnection:connection error:error];
        });
    });
}

- (void)didMakeConnection:(NSXPCConnection *)connection error:(NSError *)error
{
    if(self.state != KYALidSessionStateConnecting)
    {
        // Released or timed out while connecting: nothing was requested.
        [connection invalidate];
        return;
    }

    if(connection == nil)
    {
        [self failWithError:error ?: KYALidClosedErrorCreate(KYALidClosedErrorStatusUnavailable, nil)];
        return;
    }

    AutoWeak weakSelf = self;
    Auto connectionDidEnd = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf connectionDidEnd:nil];
        });
    };
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(KYALidSessionProtocol)];
    connection.interruptionHandler = connectionDidEnd;
    connection.invalidationHandler = connectionDidEnd;
    self.connection = connection;
    self.state = KYALidSessionStateAcquiring;
    [self armTimeoutForState:KYALidSessionStateAcquiring];
    [connection resume];

    // Pending replies keep the session alive until the service answers or
    // the timeout closes the connection.
    [[self remoteService] acquireWithReply:^(BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self didAcquire:success];
        });
    }];
}

- (void)didAcquire:(BOOL)success
{
    if(self.state != KYALidSessionStateAcquiring) { return; }

    if(success)
    {
        os_log(self.log, "%{public}@ acquired the lid closed lease.", self);
        self.state = KYALidSessionStateAcquired;
        self.eventHandler(self, KYALidSessionEventAcquired, nil);
    }
    else
    {
        [self failWithError:KYALidClosedErrorCreate(KYALidClosedErrorRefused, nil)];
    }
}

#pragma mark - Release

- (void)releaseLease
{
    NSAssert(NSThread.isMainThread, @"%@ is main thread only.", self);
    switch(self.state)
    {
        case KYALidSessionStateIdle:
        case KYALidSessionStateConnecting:
            // No request was sent yet.
            self.state = KYALidSessionStateEnded;
            self.eventHandler(self, KYALidSessionEventReleased, nil);
            break;
        case KYALidSessionStateAcquiring:
            // The service may still grant the request, so release it too.
        case KYALidSessionStateAcquired:
        {
            self.state = KYALidSessionStateReleasing;
            [self armTimeoutForState:KYALidSessionStateReleasing];
            [[self remoteService] releaseWithReply:^(BOOL success) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self didRelease:success];
                });
            }];
            break;
        }
        case KYALidSessionStateReleasing:
        case KYALidSessionStateEnded:
            break;
    }
}

- (void)didRelease:(BOOL)success
{
    if(self.state != KYALidSessionStateReleasing) { return; }

    if(success)
    {
        [self end];
        os_log(self.log, "%{public}@ released the lid closed lease.", self);
        self.eventHandler(self, KYALidSessionEventReleased, nil);
    }
    else
    {
        [self releaseDidFailWithError:nil];
    }
}

#pragma mark - Connection

- (id<KYALidSessionProtocol>)remoteService
{
    return [self.connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self connectionDidEnd:error];
        });
    }];
}

- (void)connectionDidEnd:(NSError *)underlyingError
{
    switch(self.state)
    {
        case KYALidSessionStateAcquiring:
            [self failWithError:KYALidClosedErrorCreate(KYALidClosedErrorAcquireFailed, underlyingError)];
            break;
        case KYALidSessionStateAcquired:
            [self failWithError:KYALidClosedErrorCreate(KYALidClosedErrorLost, underlyingError)];
            break;
        case KYALidSessionStateReleasing:
            [self releaseDidFailWithError:underlyingError];
            break;
        case KYALidSessionStateIdle:
        case KYALidSessionStateConnecting:
        case KYALidSessionStateEnded:
            break;
    }
}

#pragma mark - Timeout

/// A service that is alive but never answers must not leave the session
/// waiting forever.
- (void)armTimeoutForState:(KYALidSessionState)state
{
    AutoWeak weakSelf = self;
    [self scheduleReplyTimeout:^{
        [weakSelf timeOutInState:state];
    }];
}

- (void)scheduleReplyTimeout:(dispatch_block_t)timeout
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), timeout);
}

- (void)timeOutInState:(KYALidSessionState)state
{
    // Each state is entered at most once, so a later state ignores the timeout.
    if(self.state != state) { return; }

    Auto timeout = [NSError errorWithDomain:NSPOSIXErrorDomain code:ETIMEDOUT userInfo:nil];
    if(state == KYALidSessionStateReleasing)
    {
        [self releaseDidFailWithError:timeout];
    }
    else if(state == KYALidSessionStateConnecting)
    {
        [self failWithError:KYALidClosedErrorCreate(KYALidClosedErrorStatusUnavailable, timeout)];
    }
    else
    {
        [self failWithError:KYALidClosedErrorCreate(KYALidClosedErrorAcquireFailed, timeout)];
    }
}

#pragma mark - Ending

- (void)failWithError:(NSError *)error
{
    os_log_error(self.log, "%{public}@ failed: %{public}@", self, error);
    [self end];
    self.eventHandler(self, KYALidSessionEventFailed, error);
}

- (void)releaseDidFailWithError:(NSError *)underlyingError
{
    os_log_error(self.log, "%{public}@ could not release the lid closed lease: %{public}@", self, underlyingError);
    [self end];
    self.eventHandler(self, KYALidSessionEventReleaseFailed, KYALidClosedErrorCreate(KYALidClosedErrorReleaseFailed, underlyingError));
}

- (void)end
{
    self.state = KYALidSessionStateEnded;
    [self.connection invalidate];
    self.connection = nil;
}

@end
