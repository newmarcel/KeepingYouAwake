//
//  KYALidPolicyTests.m
//  KYALidService
//

#import <XCTest/XCTest.h>
#import <sys/stat.h>
#import <unistd.h>
#import "KYALidPolicy.h"

static BOOL KYATestFail(NSError **error, KYALidPolicyError code)
{
    if(error != NULL)
    {
        *error = [NSError errorWithDomain:KYALidPolicyErrorDomain code:code userInfo:nil];
    }
    return NO;
}

/// Stands in for pmset and the kernel flag; survives a policy "restart".
@interface KYAFakeSleepSetting : NSObject <KYALidSleepSetting>
@property (nonatomic) BOOL hasLid;
@property (nonatomic) KYALidSleepState state;
@property (nonatomic) BOOL failsReads;
/// Disabling fails and changes nothing.
@property (nonatomic) BOOL failsDisabling;
/// Disabling persists but never reaches the kernel, so it fails its readback.
@property (nonatomic) BOOL disablingNeverTakesEffect;
@property (nonatomic) BOOL failsEnabling;
/// Enabling is stored but the kernel lags behind past the readback timeout.
@property (nonatomic) BOOL enablingLags;
@property (nonatomic) NSUInteger disableCount;
@property (nonatomic) NSUInteger enableCount;
@end

@implementation KYAFakeSleepSetting

- (void)reboot
{
    // The kernel starts from the persistent setting.
    self.state = (self.state & KYALidSleepStateDisabledPersistently) != 0 ? KYALidSleepStateDisabled : 0;
}

- (BOOL)readHasLid:(BOOL *)hasLid error:(NSError **)error
{
    *hasLid = self.hasLid;
    return YES;
}

- (BOOL)readSleepState:(KYALidSleepState *)state error:(NSError **)error
{
    if(self.failsReads)
    {
        return KYATestFail(error, KYALidPolicyErrorPowerSetting);
    }
    *state = self.state;
    return YES;
}

- (BOOL)writeSleepDisabled:(BOOL)sleepDisabled error:(NSError **)error
{
    if(!sleepDisabled)
    {
        self.enableCount += 1;
        if(self.failsEnabling)
        {
            return KYATestFail(error, KYALidPolicyErrorPowerSetting);
        }
        self.state = self.enablingLags ? KYALidSleepStateDisabledInEffect : 0;
        if(self.enablingLags)
        {
            return KYATestFail(error, KYALidPolicyErrorPowerSetting);
        }
        return YES;
    }

    self.disableCount += 1;
    if(self.failsDisabling)
    {
        return KYATestFail(error, KYALidPolicyErrorPowerSetting);
    }
    if(self.disablingNeverTakesEffect)
    {
        self.state |= KYALidSleepStateDisabledPersistently;
        return KYATestFail(error, KYALidPolicyErrorPowerSetting);
    }
    self.state = KYALidSleepStateDisabled;
    return YES;
}

@end

/// Stands in for the durable journal; survives a policy "restart".
@interface KYAFakeRestoreJournal : NSObject <KYALidRestoreJournal>
@property (nonatomic) BOOL pending;
@property (nonatomic) BOOL failsReads;
@property (nonatomic) BOOL failsRecords;
@property (nonatomic) BOOL failsClears;
@end

@implementation KYAFakeRestoreJournal

- (BOOL)readPending:(BOOL *)pending error:(NSError **)error
{
    if(self.failsReads)
    {
        return KYATestFail(error, KYALidPolicyErrorJournal);
    }
    *pending = self.pending;
    return YES;
}

- (BOOL)recordPendingWithError:(NSError **)error
{
    if(self.failsRecords)
    {
        return KYATestFail(error, KYALidPolicyErrorJournal);
    }
    self.pending = YES;
    return YES;
}

- (BOOL)clearPendingWithError:(NSError **)error
{
    if(self.failsClears)
    {
        return KYATestFail(error, KYALidPolicyErrorJournal);
    }
    self.pending = NO;
    return YES;
}

@end

@interface KYALidPolicyTests : XCTestCase
@property (nonatomic) KYAFakeSleepSetting *setting;
@property (nonatomic) KYAFakeRestoreJournal *journal;
@end

@implementation KYALidPolicyTests

- (void)setUp
{
    [super setUp];
    self.setting = [KYAFakeSleepSetting new];
    self.setting.hasLid = YES;
    self.journal = [KYAFakeRestoreJournal new];
}

/// A fresh policy over the same durable state, as after a service restart.
- (KYALidPolicy *)startPolicy
{
    return [[KYALidPolicy alloc] initWithSleepSetting:self.setting journal:self.journal];
}

#pragma mark - Leases

- (void)testLeaseTurnsSleepOffAndRestoresIt
{
    KYALidPolicy *policy = [self startPolicy];

    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabled);
    XCTAssertTrue(self.journal.pending);

    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
    XCTAssertFalse(policy.needsRecovery);
}

- (void)testLeaseLeavesThePersistentSettingOfOthersAlone
{
    self.setting.state = KYALidSleepStateDisabled;
    KYALidPolicy *policy = [self startPolicy];

    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertTrue([policy releaseWithError:NULL]);

    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabled);
    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testSleepTurnedOffOnlyInEffectGetsNoLease
{
    self.setting.state = KYALidSleepStateDisabledInEffect;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabledInEffect);
    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testOverlappingLeaseIsRefusedWhileTheSettingsDisagree
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);

    self.setting.state = KYALidSleepStateDisabledPersistently;
    XCTAssertFalse([policy acquireWithError:NULL]);
    self.setting.state = KYALidSleepStateDisabledInEffect;
    XCTAssertFalse([policy acquireWithError:NULL]);

    XCTAssertEqual(policy.leaseCount, 1);
    XCTAssertEqual(self.setting.disableCount, 1);
    XCTAssertEqual(self.setting.enableCount, 0);
}

- (void)testPersistentSettingNotYetInEffectGetsNoLease
{
    self.setting.state = KYALidSleepStateDisabledPersistently;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testOverlappingLeasesRestoreOnlyAfterTheLastRelease
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertTrue([policy acquireWithError:NULL]);

    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabled);
    XCTAssertTrue(self.journal.pending);

    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
    XCTAssertEqual(self.setting.disableCount, 1);
    XCTAssertEqual(self.setting.enableCount, 1);
}

- (void)testExtraReleaseDoesNotTouchTheSetting
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertTrue([policy releaseWithError:NULL]);
    self.setting.state = KYALidSleepStateDisabled; // someone else turned sleep off since

    XCTAssertTrue([policy releaseWithError:NULL]);

    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabled);
    XCTAssertEqual(self.setting.enableCount, 1);
    XCTAssertEqual(policy.leaseCount, 0);
}

- (void)testReleaseDoesNotRewriteSleepTurnedBackOnByOthers
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.state = 0;

    XCTAssertTrue([policy releaseWithError:NULL]);

    XCTAssertEqual(self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testNewLeaseIsRefusedAfterOthersTurnedSleepBackOn
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.state = 0;

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 1);
    XCTAssertEqual(self.setting.disableCount, 1);
    XCTAssertEqual(self.setting.state, 0);
}

- (void)testOverlappingLeasesNeverOverrideOthersWhoTurnedSleepBackOn
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.state = 0;

    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertTrue([policy releaseWithError:NULL]);

    XCTAssertEqual(self.setting.state, 0);
    XCTAssertEqual(self.setting.disableCount, 1);
    XCTAssertEqual(self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testNewLeaseIsRefusedWhileTheSettingIsUnreadable
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.failsReads = YES;

    XCTAssertFalse([policy acquireWithError:NULL]);
    XCTAssertEqual(policy.leaseCount, 1);
}

#pragma mark - Failed acquire

- (void)testMacWithoutLidGetsNoLease
{
    self.setting.hasLid = NO;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorNoLid);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.disableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testUnreadableSettingFailsWithoutChangingAnything
{
    self.setting.failsReads = YES;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testUnrecordableIntentFailsBeforeChangingTheSetting
{
    self.journal.failsRecords = YES;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorJournal);
    XCTAssertEqual(self.setting.disableCount, 0);
    XCTAssertEqual(policy.leaseCount, 0);
}

- (void)testFailedDisableLeavesTheJournalToRecovery
{
    self.setting.failsDisabling = YES;
    KYALidPolicy *policy = [self startPolicy];

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);
    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertTrue(self.journal.pending);
    XCTAssertTrue(policy.needsRecovery);

    XCTAssertTrue([policy recoverWithError:NULL]);
    XCTAssertEqual(self.setting.enableCount, 0);
    XCTAssertFalse(self.journal.pending);
    XCTAssertFalse(policy.needsRecovery);
}

- (void)testDisableThatPersistsWithoutTakingEffectIsUndone
{
    self.setting.disablingNeverTakesEffect = YES;
    KYALidPolicy *policy = [self startPolicy];

    XCTAssertFalse([policy acquireWithError:NULL]);
    XCTAssertTrue([policy recoverWithError:NULL]);

    XCTAssertEqual(self.setting.enableCount, 1);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testDisableThatLandsAfterItFailedIsUndone
{
    self.setting.failsDisabling = YES;
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertFalse([policy acquireWithError:NULL]);
    self.setting.state = KYALidSleepStateDisabled;

    XCTAssertTrue([policy recoverWithError:NULL]);

    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testRecoveryAfterFailedDisableRetriesUntilTheJournalIsGone
{
    self.setting.failsDisabling = YES;
    self.journal.failsClears = YES;
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertFalse([policy acquireWithError:NULL]);

    XCTAssertFalse([policy recoverWithError:NULL]);
    XCTAssertTrue(self.journal.pending);
    XCTAssertTrue(policy.needsRecovery);

    self.journal.failsClears = NO;
    XCTAssertTrue([policy recoverWithError:NULL]);
    XCTAssertFalse(self.journal.pending);
    XCTAssertFalse(policy.needsRecovery);
}

- (void)testReacquireDuringReleaseLagIsRefusedUntilSettled
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.enablingLags = YES;
    XCTAssertFalse([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabledInEffect);

    // The stale kernel flag is not a lease, and recovery does not write 0
    // over a stored setting that is already off.
    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);
    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.enableCount, 1);
    XCTAssertEqual(self.setting.disableCount, 1);
    XCTAssertFalse(self.journal.pending);

    self.setting.enablingLags = NO;
    self.setting.state = 0;
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertEqual(self.setting.disableCount, 2);
    XCTAssertTrue(self.journal.pending);
    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(self.setting.state, 0);
}

#pragma mark - Failed release

- (void)testFailedRestoreEndsTheLeaseAndKeepsTheJournal
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.failsEnabling = YES;

    NSError *error = nil;
    XCTAssertFalse([policy releaseWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertTrue(policy.needsRecovery);
    XCTAssertTrue(self.journal.pending);
    XCTAssertFalse([policy recoverWithError:NULL]);

    self.setting.failsEnabling = NO;
    XCTAssertTrue([policy recoverWithError:NULL]);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
    XCTAssertFalse(policy.needsRecovery);
}

- (void)testAcquireAfterFailedRestoreIsRefusedUntilRecovered
{
    KYALidPolicy *policy = [self startPolicy];
    XCTAssertTrue([policy acquireWithError:NULL]);
    self.setting.failsEnabling = YES;
    XCTAssertFalse([policy releaseWithError:NULL]);

    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorRecoveryPending);
    NSError *underlyingError = error.userInfo[NSUnderlyingErrorKey];
    XCTAssertEqual(underlyingError.code, KYALidPolicyErrorPowerSetting);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(self.setting.disableCount, 1);
}

#pragma mark - Restart

- (void)testRestartAfterCrashDuringALeaseRestoresSleep
{
    XCTAssertTrue([[self startPolicy] acquireWithError:NULL]);

    KYALidPolicy *restarted = [self startPolicy];
    XCTAssertTrue(restarted.needsRecovery);
    XCTAssertTrue([restarted recoverWithError:NULL]);

    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
    XCTAssertFalse(restarted.needsRecovery);
}

- (void)testRebootAfterCrashDuringALeaseRestoresThePersistentSetting
{
    XCTAssertTrue([[self startPolicy] acquireWithError:NULL]);
    [self.setting reboot];

    XCTAssertTrue([[self startPolicy] recoverWithError:NULL]);

    XCTAssertEqual(self.setting.enableCount, 1);
    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testJournalWithoutPersistentChangeIsOnlyRemoved
{
    // Crash after journaling but before disabling, or after restoring but
    // before removing the journal; with or without a reboot in between.
    self.journal.pending = YES;
    XCTAssertTrue([[self startPolicy] recoverWithError:NULL]);
    XCTAssertFalse(self.journal.pending);

    self.journal.pending = YES;
    [self.setting reboot];
    XCTAssertTrue([[self startPolicy] recoverWithError:NULL]);
    XCTAssertFalse(self.journal.pending);

    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
}

- (void)testRebootWithoutJournalLeavesThePersistentSettingOfOthersAlone
{
    self.setting.state = KYALidSleepStateDisabledPersistently;
    [self.setting reboot];

    XCTAssertTrue([[self startPolicy] recoverWithError:NULL]);

    XCTAssertEqual(self.setting.state, KYALidSleepStateDisabled);
    XCTAssertEqual(self.setting.enableCount, 0);
}

- (void)testUnreadableJournalAdmitsNoLease
{
    self.journal.failsReads = YES;
    KYALidPolicy *policy = [self startPolicy];

    XCTAssertFalse([policy recoverWithError:NULL]);
    NSError *error = nil;
    XCTAssertFalse([policy acquireWithError:&error]);

    XCTAssertEqual(error.code, KYALidPolicyErrorRecoveryPending);
    XCTAssertEqual(self.setting.disableCount + self.setting.enableCount, 0);
    XCTAssertEqual(policy.leaseCount, 0);
}

- (void)testFirstAcquireAfterRestartRecoversBeforeLeasing
{
    XCTAssertTrue([[self startPolicy] acquireWithError:NULL]);

    KYALidPolicy *restarted = [self startPolicy];
    XCTAssertTrue([restarted acquireWithError:NULL]);
    XCTAssertEqual(self.setting.enableCount, 1);
    XCTAssertTrue([restarted releaseWithError:NULL]);

    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
}

- (void)testRecoveryDoesNotDependOnALid
{
    XCTAssertTrue([[self startPolicy] acquireWithError:NULL]);
    self.setting.hasLid = NO;

    XCTAssertTrue([[self startPolicy] recoverWithError:NULL]);

    XCTAssertEqual(self.setting.state, 0);
    XCTAssertFalse(self.journal.pending);
}

@end

#pragma mark - pmset output

@interface KYALidPmsetOutputTests : XCTestCase
@end

@implementation KYALidPmsetOutputTests

- (BOOL)parse:(NSString *)output sleepDisabled:(BOOL *)sleepDisabled
{
    return KYALidParsePersistentSleepDisabled([output dataUsingEncoding:NSUTF8StringEncoding], sleepDisabled);
}

- (void)testReadsTheSystemWideSetting
{
    BOOL sleepDisabled = NO;
    XCTAssertTrue([self parse:@"System-wide power settings:\n SleepDisabled\t\t1\nCurrently in use:\n standby              1\n" sleepDisabled:&sleepDisabled]);
    XCTAssertTrue(sleepDisabled);

    XCTAssertTrue([self parse:@"System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n" sleepDisabled:&sleepDisabled]);
    XCTAssertFalse(sleepDisabled);
}

- (void)testSettingThatWasNeverSetIsOff
{
    BOOL sleepDisabled = YES;
    XCTAssertTrue([self parse:@"Currently in use:\n sleep                1\n" sleepDisabled:&sleepDisabled]);
    XCTAssertFalse(sleepDisabled);

    sleepDisabled = YES;
    XCTAssertTrue([self parse:@"System-wide power settings:\n DestroyFVKeyOnStandby\t\t0\nCurrently in use:\n" sleepDisabled:&sleepDisabled]);
    XCTAssertFalse(sleepDisabled);
}

- (void)testIgnoresLiveStateThatMentionsTheKey
{
    BOOL sleepDisabled = YES;
    XCTAssertTrue([self parse:@"Currently in use:\n sleep                1 (sleep prevented by SleepDisabled 1)\n" sleepDisabled:&sleepDisabled]);
    XCTAssertFalse(sleepDisabled);
}

- (void)testRejectsUnknownLayouts
{
    NSArray<NSString *> *outputs = @[
        @"",
        @"System-wide power settings:\n SleepDisabled\t\t1\n",
        @"System-wide power settings:\n SleepDisabled\t\t2\nCurrently in use:\n",
        @"System-wide power settings:\n SleepDisabled\t\tyes\nCurrently in use:\n",
        @"System-wide power settings:\n SleepDisabled\nCurrently in use:\n",
        @"System-wide power settings:\n SleepDisabled\t\t0\n SleepDisabled\t\t1\nCurrently in use:\n",
        @" SleepDisabled\t\t0\nSystem-wide power settings:\nCurrently in use:\n",
        @"System-wide power settings:\nSystem-wide power settings:\nCurrently in use:\n",
    ];
    for(NSString *output in outputs)
    {
        BOOL sleepDisabled = NO;
        XCTAssertFalse([self parse:output sleepDisabled:&sleepDisabled], @"%@", output);
    }

    const char invalidUTF8[] = { 'C', (char)0xff, '\n' };
    BOOL sleepDisabled = NO;
    XCTAssertFalse(KYALidParsePersistentSleepDisabled([NSData dataWithBytes:invalidUTF8 length:sizeof(invalidUTF8)], &sleepDisabled));
}

@end

#pragma mark - File journal

@interface KYALidFileRestoreJournal (DirectorySync)
- (BOOL)syncDirectoryAtPath:(NSString *)path error:(NSError **)error;
@end

@interface KYAFaultingFileJournal : KYALidFileRestoreJournal
@property (nonatomic, copy) NSString *failingSyncPath;
@end

@implementation KYAFaultingFileJournal

- (BOOL)syncDirectoryAtPath:(NSString *)path error:(NSError **)error
{
    if([path isEqualToString:self.failingSyncPath])
    {
        return KYATestFail(error, KYALidPolicyErrorJournal);
    }
    return [super syncDirectoryAtPath:path error:error];
}

@end

@interface KYALidFileRestoreJournalTests : XCTestCase
@property (nonatomic) NSString *parentPath;
@property (nonatomic) NSString *directoryPath;
@property (nonatomic) NSString *markerPath;
@end

@implementation KYALidFileRestoreJournalTests

- (void)setUp
{
    [super setUp];
    self.parentPath = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:self.parentPath withIntermediateDirectories:NO attributes:nil error:NULL]);
    self.directoryPath = [self.parentPath stringByAppendingPathComponent:@"LidService"];
    self.markerPath = [self.directoryPath stringByAppendingPathComponent:@"restore-sleep-disabled"];
}

- (void)tearDown
{
    [NSFileManager.defaultManager removeItemAtPath:self.parentPath error:NULL];
    [super tearDown];
}

- (KYALidFileRestoreJournal *)makeJournal
{
    return [[KYALidFileRestoreJournal alloc] initWithDirectoryPath:self.directoryPath];
}

- (void)testPendingRestoreSurvivesANewInstanceUntilCleared
{
    BOOL pending = YES;
    XCTAssertTrue([[self makeJournal] readPending:&pending error:NULL]);
    XCTAssertFalse(pending);
    XCTAssertTrue([[self makeJournal] clearPendingWithError:NULL]);

    XCTAssertTrue([[self makeJournal] recordPendingWithError:NULL]);
    XCTAssertTrue([[self makeJournal] readPending:&pending error:NULL]);
    XCTAssertTrue(pending);

    struct stat info;
    XCTAssertEqual(lstat(self.directoryPath.fileSystemRepresentation, &info), 0);
    XCTAssertEqual(info.st_mode & (S_IRWXG | S_IRWXO), 0);
    XCTAssertEqual(lstat(self.markerPath.fileSystemRepresentation, &info), 0);
    XCTAssertEqual(info.st_mode & (S_IRWXG | S_IRWXO), 0);
    XCTAssertEqual([NSFileManager.defaultManager contentsOfDirectoryAtPath:self.directoryPath error:NULL].count, 1);

    XCTAssertTrue([[self makeJournal] clearPendingWithError:NULL]);
    XCTAssertTrue([[self makeJournal] clearPendingWithError:NULL]);
    XCTAssertTrue([[self makeJournal] readPending:&pending error:NULL]);
    XCTAssertFalse(pending);
}

- (void)testAcquireRetriesParentSyncBeforeChangingSleep
{
    KYAFaultingFileJournal *journal = [[KYAFaultingFileJournal alloc] initWithDirectoryPath:self.directoryPath];
    journal.failingSyncPath = self.parentPath;
    KYAFakeSleepSetting *setting = [KYAFakeSleepSetting new];
    setting.hasLid = YES;
    KYALidPolicy *policy = [[KYALidPolicy alloc] initWithSleepSetting:setting journal:journal];

    XCTAssertFalse([policy acquireWithError:NULL]);
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:self.directoryPath]);
    XCTAssertFalse([policy acquireWithError:NULL]);
    XCTAssertEqual(policy.leaseCount, 0);
    XCTAssertEqual(setting.disableCount, 0);

    journal.failingSyncPath = nil;
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertEqual(setting.state, KYALidSleepStateDisabled);
    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(setting.state, 0);
}

- (void)testRecoveryRequiresDurableUnlinkEvenAfterRestart
{
    KYAFaultingFileJournal *journal = [[KYAFaultingFileJournal alloc] initWithDirectoryPath:self.directoryPath];
    KYAFakeSleepSetting *setting = [KYAFakeSleepSetting new];
    setting.hasLid = YES;
    KYALidPolicy *policy = [[KYALidPolicy alloc] initWithSleepSetting:setting journal:journal];
    XCTAssertTrue([policy acquireWithError:NULL]);

    journal.failingSyncPath = self.directoryPath;
    XCTAssertFalse([policy releaseWithError:NULL]);
    XCTAssertEqual(setting.state, 0);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:self.markerPath]);
    // Someone else disables sleep after our restore but before recovery.
    setting.state = KYALidSleepStateDisabled;
    XCTAssertFalse([policy recoverWithError:NULL]);
    XCTAssertTrue(policy.needsRecovery);

    journal = [[KYAFaultingFileJournal alloc] initWithDirectoryPath:self.directoryPath];
    journal.failingSyncPath = self.directoryPath;
    policy = [[KYALidPolicy alloc] initWithSleepSetting:setting journal:journal];
    XCTAssertFalse([journal clearPendingWithError:NULL]);
    XCTAssertFalse([policy acquireWithError:NULL]);
    XCTAssertTrue(policy.needsRecovery);
    XCTAssertEqual(policy.leaseCount, 0);

    journal.failingSyncPath = nil;
    XCTAssertTrue([policy acquireWithError:NULL]);
    XCTAssertFalse(policy.needsRecovery);
    XCTAssertTrue([policy releaseWithError:NULL]);
    XCTAssertEqual(setting.state, KYALidSleepStateDisabled);
    XCTAssertEqual(setting.enableCount, 1);
    XCTAssertEqual(setting.disableCount, 1);
}

- (void)testInterruptedRecordIsNotPending
{
    XCTAssertEqual(mkdir(self.directoryPath.fileSystemRepresentation, 0700), 0);
    NSString *temporaryPath = [self.directoryPath stringByAppendingPathComponent:@"restore-sleep-disabled.new"];
    XCTAssertTrue([@"Sleep" writeToFile:temporaryPath atomically:NO encoding:NSUTF8StringEncoding error:NULL]);

    BOOL pending = YES;
    XCTAssertTrue([[self makeJournal] readPending:&pending error:NULL]);
    XCTAssertFalse(pending);

    XCTAssertTrue([[self makeJournal] recordPendingWithError:NULL]);
    XCTAssertTrue([[self makeJournal] readPending:&pending error:NULL]);
    XCTAssertTrue(pending);
}

- (void)testDamagedMarkerFailsClosed
{
    XCTAssertEqual(mkdir(self.directoryPath.fileSystemRepresentation, 0700), 0);
    XCTAssertTrue([@"SleepDisabled 1\n" writeToFile:self.markerPath atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    XCTAssertEqual(chmod(self.markerPath.fileSystemRepresentation, 0600), 0);

    BOOL pending = NO;
    NSError *error = nil;
    XCTAssertFalse([[self makeJournal] readPending:&pending error:&error]);
    XCTAssertEqual(error.code, KYALidPolicyErrorJournal);
}

- (void)testMarkerOpenToOthersFailsClosed
{
    XCTAssertTrue([[self makeJournal] recordPendingWithError:NULL]);
    XCTAssertEqual(chmod(self.markerPath.fileSystemRepresentation, 0644), 0);

    BOOL pending = NO;
    XCTAssertFalse([[self makeJournal] readPending:&pending error:NULL]);
}

- (void)testSharedDirectoryIsRefused
{
    XCTAssertEqual(mkdir(self.directoryPath.fileSystemRepresentation, 0755), 0);
    XCTAssertEqual(chmod(self.directoryPath.fileSystemRepresentation, 0755), 0);
    KYALidFileRestoreJournal *journal = [self makeJournal];

    BOOL pending = NO;
    NSError *error = nil;
    XCTAssertFalse([journal readPending:&pending error:&error]);
    XCTAssertEqual(error.code, KYALidPolicyErrorJournal);
    XCTAssertFalse([journal recordPendingWithError:NULL]);
    XCTAssertFalse([journal clearPendingWithError:NULL]);
}

- (void)testSymlinkedDirectoryIsRefused
{
    NSString *target = [self.parentPath stringByAppendingPathComponent:@"Target"];
    XCTAssertEqual(mkdir(target.fileSystemRepresentation, 0700), 0);
    XCTAssertEqual(symlink(target.fileSystemRepresentation, self.directoryPath.fileSystemRepresentation), 0);

    XCTAssertFalse([[self makeJournal] recordPendingWithError:NULL]);
}

@end
