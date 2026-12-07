//
//  KYALidSessionTests.m
//  KYASleepWakeTimerTests
//

#import <XCTest/XCTest.h>
#import <KYACommon/KYACommon.h>
#import "../../Sources/KYASleepWakeTimer/KYALidSession.h"
#import <KYASleepWakeTimer/KYALidSessionProtocol.h>
#import <KYASleepWakeTimer/KYALidClosedService.h>
#import <errno.h>

/// Stands in for the privileged service behind a real anonymous XPC listener.
@interface KYAFakeLidService : NSObject <KYALidSessionProtocol, NSXPCListenerDelegate>
@property (nonatomic, readonly) NSXPCListener *listener;
@property (atomic) BOOL acquireResult;
@property (atomic) BOOL releaseResult;
@property (atomic) BOOL defersAcquireReply;
@property (atomic) BOOL defersReleaseReply;
@property (atomic, copy, nullable) void (^acquireReply)(BOOL success);
@property (atomic, copy, nullable) void (^releaseReply)(BOOL success);
@property (atomic, nullable) XCTestExpectation *acquireReceived;
@property (atomic, nullable) XCTestExpectation *releaseReceived;
@property (atomic) NSUInteger releaseCount;
@property (atomic, nullable) NSXPCConnection *clientConnection;
@end

@implementation KYAFakeLidService

- (instancetype)init
{
    self = [super init];
    if(self)
    {
        _acquireResult = YES;
        _releaseResult = YES;
        _listener = [NSXPCListener anonymousListener];
        _listener.delegate = self;
        [_listener resume];
    }
    return self;
}

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection
{
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(KYALidSessionProtocol)];
    connection.exportedObject = self;
    self.clientConnection = connection;
    [connection resume];
    return YES;
}

- (void)acquireWithReply:(void (^)(BOOL))reply
{
    if(self.defersAcquireReply) { self.acquireReply = reply; }
    else { reply(self.acquireResult); }
    [self.acquireReceived fulfill];
}

- (void)releaseWithReply:(void (^)(BOOL))reply
{
    self.releaseCount += 1;
    if(self.defersReleaseReply) { self.releaseReply = reply; }
    else { reply(self.releaseResult); }
    [self.releaseReceived fulfill];
}

@end

@interface KYATestLidSession : KYALidSession
@property (copy, nonatomic) dispatch_block_t replyDeadline;
@end

@implementation KYATestLidSession
- (void)scheduleReplyTimeout:(dispatch_block_t)timeout
{
    self.replyDeadline = timeout;
}
@end

@interface KYALidSessionTests : XCTestCase
@property (nonatomic) KYAFakeLidService *service;
@property (nonatomic) NSMutableArray<NSNumber *> *events;
@property (nonatomic) NSMutableDictionary<NSNumber *, XCTestExpectation *> *eventExpectations;
@property (nonatomic, nullable) NSError *lastError;
@end

@implementation KYALidSessionTests

- (void)setUp
{
    [super setUp];

    self.service = [KYAFakeLidService new];
    self.events = [NSMutableArray new];
    self.eventExpectations = [NSMutableDictionary new];
}

- (void)tearDown
{
    [self.service.clientConnection invalidate];
    [self.service.listener invalidate];

    [super tearDown];
}

- (KYATestLidSession *)makeSession
{
    Auto endpoint = self.service.listener.endpoint;
    return [[KYATestLidSession alloc] initWithConnectionFactory:^NSXPCConnection *(NSError **error) {
        return [[NSXPCConnection alloc] initWithListenerEndpoint:endpoint];
    } eventHandler:^(KYALidSession *session, KYALidSessionEvent event, NSError *error) {
        XCTAssertTrue(NSThread.isMainThread);
        [self.events addObject:@(event)];
        self.lastError = error;
        [self.eventExpectations[@(event)] fulfill];
    }];
}

- (XCTestExpectation *)expectEvent:(KYALidSessionEvent)event
{
    Auto expectation = [self expectationWithDescription:[NSString stringWithFormat:@"Event %ld", (long)event]];
    self.eventExpectations[@(event)] = expectation;
    return expectation;
}

- (void)testAcknowledgedLeaseIsReleasedOnRequest
{
    Auto session = [self makeSession];
    Auto acquired = [self expectEvent:KYALidSessionEventAcquired];
    [session acquire];
    [self waitForExpectations:@[acquired] timeout:5.0];

    Auto released = [self expectEvent:KYALidSessionEventReleased];
    [session releaseLease];
    [self waitForExpectations:@[released] timeout:5.0];

    XCTAssertEqual(self.service.releaseCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.events, (@[@(KYALidSessionEventAcquired), @(KYALidSessionEventReleased)]));
}

- (void)testRefusedLeaseFailsWithoutAcknowledgement
{
    self.service.acquireResult = NO;

    Auto session = [self makeSession];
    Auto failed = [self expectEvent:KYALidSessionEventFailed];
    [session acquire];
    [self waitForExpectations:@[failed] timeout:5.0];

    XCTAssertEqualObjects(self.events, @[@(KYALidSessionEventFailed)]);
    XCTAssertEqualObjects(self.lastError.domain, KYALidClosedErrorDomain);
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorRefused);
}

- (void)testServiceLossAfterAcknowledgementReportsLostLease
{
    Auto session = [self makeSession];
    Auto acquired = [self expectEvent:KYALidSessionEventAcquired];
    [session acquire];
    [self waitForExpectations:@[acquired] timeout:5.0];

    Auto failed = [self expectEvent:KYALidSessionEventFailed];
    [self.service.clientConnection invalidate];
    [self waitForExpectations:@[failed] timeout:5.0];

    XCTAssertEqualObjects(self.events, (@[@(KYALidSessionEventAcquired), @(KYALidSessionEventFailed)]));
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorLost);
}

- (void)testRefusedReleaseIsReported
{
    self.service.releaseResult = NO;

    Auto session = [self makeSession];
    Auto acquired = [self expectEvent:KYALidSessionEventAcquired];
    [session acquire];
    [self waitForExpectations:@[acquired] timeout:5.0];

    Auto releaseFailed = [self expectEvent:KYALidSessionEventReleaseFailed];
    [session releaseLease];
    [self waitForExpectations:@[releaseFailed] timeout:5.0];

    XCTAssertEqualObjects(self.events, (@[@(KYALidSessionEventAcquired), @(KYALidSessionEventReleaseFailed)]));
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorReleaseFailed);
}

- (void)testReleaseWhileAcquiringReleasesWithoutClaimingProtection
{
    Auto service = self.service;
    service.defersAcquireReply = YES;
    service.defersReleaseReply = YES;
    service.acquireReceived = [self expectationWithDescription:@"Acquire received"];
    service.releaseReceived = [self expectationWithDescription:@"Release received"];

    Auto session = [self makeSession];
    [session acquire];
    [self waitForExpectations:@[service.acquireReceived] timeout:5.0];

    [session releaseLease];
    [self waitForExpectations:@[service.releaseReceived] timeout:5.0];

    // The service grants the lease only after the release was sent.
    Auto released = [self expectEvent:KYALidSessionEventReleased];
    service.acquireReply(YES);
    service.releaseReply(YES);
    [self waitForExpectations:@[released] timeout:5.0];

    XCTAssertEqual(service.releaseCount, (NSUInteger)1);
    XCTAssertEqualObjects(self.events, @[@(KYALidSessionEventReleased)]);
}

- (void)testDeadlineBeforeApprovalIsKnownDoesNotReportAnUnreachableApprovedService
{
    Auto session = [self makeSession];
    [session acquire];
    // The factory's result cannot reach the main queue before this deadline.
    session.replyDeadline();

    XCTAssertEqualObjects(self.events, @[@(KYALidSessionEventFailed)]);
    XCTAssertEqualObjects(self.lastError.domain, KYALidClosedErrorDomain);
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorStatusUnavailable);
    NSError *underlyingError = self.lastError.userInfo[NSUnderlyingErrorKey];
    XCTAssertEqual(underlyingError.code, (NSInteger)ETIMEDOUT);
}

- (void)testUnansweredAcquireTimesOutWithoutClaimingProtection
{
    self.service.defersAcquireReply = YES;
    self.service.acquireReceived = [self expectationWithDescription:@"Acquire received"];

    Auto session = [self makeSession];
    [session acquire];
    [self waitForExpectations:@[self.service.acquireReceived] timeout:5.0];
    session.replyDeadline();

    XCTAssertEqualObjects(self.events, @[@(KYALidSessionEventFailed)]);
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorAcquireFailed);
    NSError *underlyingError = self.lastError.userInfo[NSUnderlyingErrorKey];
    XCTAssertEqual(underlyingError.code, (NSInteger)ETIMEDOUT);
}

- (void)testUnansweredReleaseTimesOutAsFailedRelease
{
    self.service.defersReleaseReply = YES;
    self.service.releaseReceived = [self expectationWithDescription:@"Release received"];

    Auto session = [self makeSession];
    Auto acquired = [self expectEvent:KYALidSessionEventAcquired];
    [session acquire];
    [self waitForExpectations:@[acquired] timeout:5.0];

    [session releaseLease];
    [self waitForExpectations:@[self.service.releaseReceived] timeout:5.0];
    session.replyDeadline();

    XCTAssertEqualObjects(self.events, (@[@(KYALidSessionEventAcquired), @(KYALidSessionEventReleaseFailed)]));
    XCTAssertEqual(self.lastError.code, KYALidClosedErrorReleaseFailed);
}

@end
