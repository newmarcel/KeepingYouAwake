//
//  KYALidPolicy.h
//  KYALidService
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const KYALidPolicyErrorDomain;

typedef NS_ERROR_ENUM(KYALidPolicyErrorDomain, KYALidPolicyError) {
    /// The global `SleepDisabled` setting could not be read, changed or
    /// confirmed.
    KYALidPolicyErrorPowerSetting = 1,
    /// The durable restore journal could not be read, written or removed.
    KYALidPolicyErrorJournal = 2,
    /// A previous lease left `SleepDisabled` to restore and that failed again.
    KYALidPolicyErrorRecoveryPending = 3,
    /// This Mac has no lid, so no lease may override sleep.
    KYALidPolicyErrorNoLid = 4,
};

typedef NS_OPTIONS(NSUInteger, KYALidSleepState) {
    /// The persistent system-wide setting that `pmset disablesleep` writes.
    KYALidSleepStateDisabledPersistently = 1 << 0,
    /// The kernel flag that power management applies from that setting.
    KYALidSleepStateDisabledInEffect = 1 << 1,
    /// Sleep is off and the stored and applied settings agree.
    KYALidSleepStateDisabled = KYALidSleepStateDisabledPersistently | KYALidSleepStateDisabledInEffect,
};

/// The machine-wide `SleepDisabled` setting and the hardware it is allowed for.
@protocol KYALidSleepSetting <NSObject>
/// Succeeds with `hasLid` NO when the Mac has no lid; fails only when that
/// cannot be determined.
- (BOOL)readHasLid:(BOOL *)hasLid error:(NSError **)error;
/// Fails when either part of the state is unreadable or ambiguous.
- (BOOL)readSleepState:(KYALidSleepState *)state error:(NSError **)error;
/// Changes the persistent setting and succeeds only once both the stored and
/// the applied setting read back as the new value.
- (BOOL)writeSleepDisabled:(BOOL)sleepDisabled error:(NSError **)error;
@end

/// Durable record that the service changed the persistent `SleepDisabled`
/// from NO to YES and owes a restore to NO. It survives crashes and restarts.
@protocol KYALidRestoreJournal <NSObject>
- (BOOL)readPending:(BOOL *)pending error:(NSError **)error;
- (BOOL)recordPendingWithError:(NSError **)error;
- (BOOL)clearPendingWithError:(NSError **)error;
@end

/// Changes the setting only through `/usr/bin/pmset -a disablesleep 1|0`
/// (fixed arguments, no shell, empty environment, only /dev/null inherited),
/// because the kernel accepts it solely from entitled Apple processes. Reads
/// the persistent value from `/usr/bin/pmset -g`, the value in effect from
/// IOPMrootDomain "SleepDisabled", and a lid from a boolean
/// "AppleClamshellState" on IOPMrootDomain.
@interface KYALidPmsetSleepSetting : NSObject <KYALidSleepSetting>
@end

/// Reads the persistent `SleepDisabled` from `pmset -g` output. Returns NO
/// for anything but the known layout: the key is only listed, as 0 or 1,
/// under "System-wide power settings:" when it was ever set, and
/// "Currently in use:" always follows.
FOUNDATION_EXPORT BOOL KYALidParsePersistentSleepDisabled(NSData *pmsetOutput, BOOL *sleepDisabled);

/// Keeps the journal as a marker file, replaced atomically and flushed to
/// disk, inside a directory that must be owned by the effective user and
/// closed to everyone else; anything else fails closed.
@interface KYALidFileRestoreJournal : NSObject <KYALidRestoreJournal>
- (instancetype)initWithDirectoryPath:(NSString *)directoryPath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Counts lid sleep leases machine-wide and owns the `SleepDisabled` change
/// they need. The setting is only changed when it was off both persistently
/// and in effect, the intent is journaled durably before the change, and it is
/// restored when the last lease ends or, after a failure or crash, on recovery.
///
/// Not thread-safe: call every method from one serial queue.
@interface KYALidPolicy : NSObject

/// pmset backend and a journal in
/// `/private/var/db/info.marcel-dierkes.KeepingYouAwake.LidService`.
+ (instancetype)systemPolicy;

- (instancetype)initWithSleepSetting:(id<KYALidSleepSetting>)sleepSetting
                             journal:(id<KYALidRestoreJournal>)journal NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (nonatomic, readonly) NSUInteger leaseCount;

/// YES from creation until `recoverWithError:` succeeds, and again whenever a
/// failed acquire or release leaves restore state behind.
@property (nonatomic, readonly) BOOL needsRecovery;

/// Restores `SleepDisabled` from a journal left behind by a crash or a failed
/// acquire or release. Safe to repeat; does nothing while a lease is active.
- (BOOL)recoverWithError:(NSError **)error;

/// Adds a lease. The first lease recovers if needed, fails on a Mac without a
/// lid, then disables sleep when it is on, or relies on others when it is off.
/// Later leases only succeed while sleep is still off. Whenever the stored and
/// applied settings disagree, as while a change is still being applied, the
/// lease is refused and nothing is written; a retry succeeds once they settle.
/// Success confirms the state at that moment only: nothing reports when others
/// turn sleep back on later, and the policy never overrides them. On failure
/// `leaseCount` is unchanged.
- (BOOL)acquireWithError:(NSError **)error;

/// Always ends one lease (no-op without leases). Returning NO means the
/// restore failed and `needsRecovery` is YES.
- (BOOL)releaseWithError:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
