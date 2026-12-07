//
//  KYALidServiceConnectionTests.m
//  KYALidService
//

#import <XCTest/XCTest.h>
#import <Security/Security.h>
#import "KYALidService.h"

NS_ASSUME_NONNULL_BEGIN

static const NSTimeInterval KYAConnectionTestTimeout = 5;

typedef void (^KYAConnectionTestMessage)(id<KYALidSessionProtocol> proxy, void (^reply)(BOOL success));

static KYAConnectionTestMessage const KYAConnectionTestAcquire = ^(id<KYALidSessionProtocol> proxy, void (^reply)(BOOL)) {
    [proxy acquireWithReply:reply];
};

static KYAConnectionTestMessage const KYAConnectionTestRelease = ^(id<KYALidSessionProtocol> proxy, void (^reply)(BOOL)) {
    [proxy releaseWithReply:reply];
};

/// A Mac with a lid whose `SleepDisabled` starts as NO.
@interface KYAConnectionTestSleepSetting : NSObject <KYALidSleepSetting>
@property (nonatomic) BOOL sleepDisabled;
@property (nonatomic) NSUInteger writeCount;
@end

@implementation KYAConnectionTestSleepSetting

- (BOOL)readHasLid:(BOOL *)hasLid error:(NSError **)error
{
    *hasLid = YES;
    return YES;
}

- (BOOL)readSleepState:(KYALidSleepState *)state error:(NSError **)error
{
    *state = self.sleepDisabled ? (KYALidSleepStateDisabledPersistently | KYALidSleepStateDisabledInEffect) : 0;
    return YES;
}

- (BOOL)writeSleepDisabled:(BOOL)sleepDisabled error:(NSError **)error
{
    self.sleepDisabled = sleepDisabled;
    self.writeCount += 1;
    return YES;
}

@end

@interface KYAConnectionTestJournal : NSObject <KYALidRestoreJournal>
@property (nonatomic) BOOL pending;
@end

@implementation KYAConnectionTestJournal

- (BOOL)readPending:(BOOL *)pending error:(NSError **)error
{
    *pending = self.pending;
    return YES;
}

- (BOOL)recordPendingWithError:(NSError **)error
{
    self.pending = YES;
    return YES;
}

- (BOOL)clearPendingWithError:(NSError **)error
{
    self.pending = NO;
    return YES;
}

@end

/// The designated requirement of the test process, which is also the client.
static NSString *KYAConnectionTestOwnRequirement(void)
{
    SecCodeRef rawCode = NULL;
    SecCodeCopySelf(kSecCSDefaultFlags, &rawCode);
    id code = CFBridgingRelease(rawCode);
    SecRequirementRef rawRequirement = NULL;
    SecCodeCopyDesignatedRequirement((__bridge SecCodeRef)code, kSecCSDefaultFlags, &rawRequirement);
    id requirement = CFBridgingRelease(rawRequirement);
    CFStringRef requirementString = NULL;
    SecRequirementCopyString((__bridge SecRequirementRef)requirement, kSecCSDefaultFlags, &requirementString);
    return CFBridgingRelease(requirementString);
}

@interface KYALidServiceConnectionTests : XCTestCase
@property (nonatomic) KYAConnectionTestSleepSetting *sleepSetting;
@property (nonatomic) KYALidPolicy *policy;
@property (nonatomic) NSXPCListener *listener;
@property (nonatomic) KYALidService *service;
@property (nonatomic) NSMutableArray<NSXPCConnection *> *connections;
@end

@implementation KYALidServiceConnectionTests

- (void)setUp
{
    [super setUp];
    self.sleepSetting = [KYAConnectionTestSleepSetting new];
    self.policy = [[KYALidPolicy alloc] initWithSleepSetting:self.sleepSetting journal:[KYAConnectionTestJournal new]];
    self.listener = [NSXPCListener anonymousListener];
    self.service = [[KYALidService alloc] initWithPolicy:self.policy listener:self.listener];
    self.connections = [NSMutableArray new];
}

- (void)tearDown
{
    for(NSXPCConnection *connection in self.connections)
    {
        [connection invalidate];
    }
    [self.listener invalidate];
    [super tearDown];
}

#pragma mark - Helpers

- (NSXPCConnection *)connect
{
    NSXPCConnection *connection = [[NSXPCConnection alloc] initWithListenerEndpoint:self.listener.endpoint];
    connection.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(KYALidSessionProtocol)];
    [connection activate];
    [self.connections addObject:connection];
    return connection;
}

/// Sends a message and waits a bounded time for its reply. Returns nil with
/// the connection error, or fails the test and invalidates the connection
/// when neither arrives in time.
- (nullable NSNumber *)send:(KYAConnectionTestMessage)message on:(NSXPCConnection *)connection error:(NSError *_Nullable *_Nullable)error
{
    // Not tied to the test case, so a callback after a timeout is harmless.
    XCTestExpectation *answered = [[XCTestExpectation alloc] initWithDescription:@"reply or connection error"];
    __block NSNumber *reply = nil;
    __block NSError *connectionError = nil;
    id<KYALidSessionProtocol> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *proxyError) {
        connectionError = proxyError;
        [answered fulfill];
    }];
    message(proxy, ^(BOOL success) {
        reply = @(success);
        [answered fulfill];
    });

    if([XCTWaiter waitForExpectations:@[answered] timeout:KYAConnectionTestTimeout] != XCTWaiterResultCompleted)
    {
        [connection invalidate];
        XCTFail(@"The service neither replied nor failed the connection within %.0f seconds.", KYAConnectionTestTimeout);
        return nil;
    }
    if(error != NULL)
    {
        *error = connectionError;
    }
    return reply;
}

/// Returns the reply of an authenticated client, failing on connection errors.
- (BOOL)send:(KYAConnectionTestMessage)message on:(NSXPCConnection *)connection
{
    NSError *error;
    NSNumber *reply = [self send:message on:connection error:&error];
    XCTAssertNil(error);
    return reply.boolValue;
}

- (void)assertRejectsConnection
{
    NSXPCConnection *connection = [self connect];
    NSError *error;
    XCTAssertNil([self send:KYAConnectionTestAcquire on:connection error:&error]);
    XCTAssertEqualObjects(error.domain, NSCocoaErrorDomain);
    // Rejection surfaces as interruption or invalidation depending on timing.
    XCTAssertGreaterThanOrEqual(error.code, NSXPCConnectionErrorMinimum);
    XCTAssertLessThanOrEqual(error.code, NSXPCConnectionErrorMaximum);
    XCTAssertEqual([self leaseCount], 0u);
    XCTAssertEqual(self.sleepSetting.writeCount, 0u);
}

/// Reads the policy on the service queue, after every operation queued so far.
- (NSUInteger)leaseCount
{
    __block NSUInteger leaseCount = 0;
    dispatch_sync(self.service.queue, ^{
        leaseCount = self.policy.leaseCount;
    });
    return leaseCount;
}

- (BOOL)sleepDisabled
{
    __block BOOL sleepDisabled = NO;
    dispatch_sync(self.service.queue, ^{
        sleepDisabled = self.sleepSetting.sleepDisabled;
    });
    return sleepDisabled;
}

/// Waits for the service to handle a disconnect, which arrives asynchronously.
- (void)waitForLeaseCount:(NSUInteger)leaseCount
{
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(id _Nullable object, NSDictionary *_Nullable bindings) {
        return [self leaseCount] == leaseCount;
    }];
    XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:nil];
    [self waitForExpectations:@[expectation] timeout:KYAConnectionTestTimeout];
}

- (BOOL)acquireLease:(KYALidLease *)lease
{
    XCTestExpectation *replied = [[XCTestExpectation alloc] initWithDescription:@"acquire reply"];
    __block BOOL success = NO;
    [self.service acquireLease:lease reply:^(BOOL replySuccess) {
        success = replySuccess;
        [replied fulfill];
    }];
    XCTAssertEqual([XCTWaiter waitForExpectations:@[replied] timeout:KYAConnectionTestTimeout], XCTWaiterResultCompleted);
    return success;
}

#pragma mark - Connections

- (void)assertLeasesEndIndependentlyWhenFirstEndsFirst:(BOOL)firstEndsFirst
{
    [self.service listenWithClientRequirement:KYAConnectionTestOwnRequirement()];
    NSXPCConnection *first = [self connect];
    NSXPCConnection *second = [self connect];
    XCTAssertTrue([self send:KYAConnectionTestAcquire on:first]);
    XCTAssertTrue([self send:KYAConnectionTestAcquire on:second]);
    XCTAssertEqual([self leaseCount], 2u);
    XCTAssertTrue([self sleepDisabled]);

    NSXPCConnection *disconnecting = firstEndsFirst ? first : second;
    NSXPCConnection *remaining = firstEndsFirst ? second : first;
    [disconnecting invalidate];
    [self waitForLeaseCount:1];
    XCTAssertTrue([self sleepDisabled], @"A disconnect must not end the other connection's lease.");

    XCTAssertTrue([self send:KYAConnectionTestRelease on:remaining]);
    XCTAssertEqual([self leaseCount], 0u);
    XCTAssertFalse([self sleepDisabled]);
    XCTAssertEqual(self.sleepSetting.writeCount, 2u);
}

- (void)testFirstConnectionEndingKeepsSecondLease
{
    [self assertLeasesEndIndependentlyWhenFirstEndsFirst:YES];
}

- (void)testSecondConnectionEndingKeepsFirstLease
{
    [self assertLeasesEndIndependentlyWhenFirstEndsFirst:NO];
}

- (void)testRepeatedAcquireAndReleaseCountOneLeasePerConnection
{
    [self.service listenWithClientRequirement:KYAConnectionTestOwnRequirement()];
    NSXPCConnection *repeating = [self connect];
    NSXPCConnection *other = [self connect];
    XCTAssertTrue([self send:KYAConnectionTestAcquire on:other]);

    XCTAssertTrue([self send:KYAConnectionTestAcquire on:repeating]);
    XCTAssertTrue([self send:KYAConnectionTestAcquire on:repeating]);
    XCTAssertEqual([self leaseCount], 2u);

    XCTAssertTrue([self send:KYAConnectionTestRelease on:repeating]);
    XCTAssertTrue([self send:KYAConnectionTestRelease on:repeating]);
    XCTAssertEqual([self leaseCount], 1u);
    XCTAssertTrue([self sleepDisabled], @"A repeated release must not end the other connection's lease.");

    XCTAssertTrue([self send:KYAConnectionTestRelease on:other]);
    XCTAssertFalse([self sleepDisabled]);
    XCTAssertEqual(self.sleepSetting.writeCount, 2u);
}

- (void)testRejectsClientsNotSignedAsTheApp
{
    [self.service listenWithClientRequirement:@"anchor apple generic and identifier \"info.marcel-dierkes.KeepingYouAwake\""];
    [self assertRejectsConnection];
}

- (void)testRejectsEveryClientWithoutRequirement
{
    [self.service listenWithClientRequirement:nil];
    [self assertRejectsConnection];
}

#pragma mark - Disconnect Races

- (void)testAcquireHandledAfterDisconnectIsRefused
{
    KYALidLease *lease = [[KYALidLease alloc] initWithService:self.service];
    [self.service endLease:lease];
    XCTAssertFalse([self acquireLease:lease]);
    XCTAssertEqual([self leaseCount], 0u);
    XCTAssertEqual(self.sleepSetting.writeCount, 0u);
}

- (void)testDisconnectHandledAfterAcquireEndsLease
{
    KYALidLease *lease = [[KYALidLease alloc] initWithService:self.service];
    XCTAssertTrue([self acquireLease:lease]);
    [self.service endLease:lease];
    XCTAssertEqual([self leaseCount], 0u);
    XCTAssertFalse([self sleepDisabled]);
}

@end

NS_ASSUME_NONNULL_END
