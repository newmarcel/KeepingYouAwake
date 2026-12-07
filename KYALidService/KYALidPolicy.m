//
//  KYALidPolicy.m
//  KYALidService
//

#import "KYALidPolicy.h"
#import <IOKit/IOKitLib.h>
#import <fcntl.h>
#import <poll.h>
#import <signal.h>
#import <spawn.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

NSErrorDomain const KYALidPolicyErrorDomain = @"info.marcel-dierkes.KeepingYouAwake.LidService.Policy";

static NSError *KYALidMakeError(KYALidPolicyError code, NSString *description, NSError * underlyingError)
{
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithObject:description forKey:NSLocalizedDescriptionKey];
    if(underlyingError != nil)
    {
        userInfo[NSUnderlyingErrorKey] = underlyingError;
    }
    return [NSError errorWithDomain:KYALidPolicyErrorDomain code:code userInfo:userInfo];
}

static NSError *KYALidPOSIXError(int errorNumber)
{
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:errorNumber userInfo:nil];
}

static BOOL KYALidFail(NSError **error, NSError *failure)
{
    if(error != NULL)
    {
        *error = failure;
    }
    return NO;
}

static uint64_t KYAMonotonicNanoseconds(void)
{
    return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
}

#pragma mark - IOPMrootDomain

// IOPMrootDomain publishes the SleepDisabled kernel flag only once it was set
// (xnu IOPMrootDomain::setProperties) and the kernel starts with it off.
static NSString *const KYASleepDisabledKey = @"SleepDisabled";
// Published as a boolean only on Macs with a lid; YES while it is closed.
static NSString *const KYAClamshellStateKey = @"AppleClamshellState";

/// Sets `value` to the IOPMrootDomain property `key`, or nil when it is
/// absent. Fails only when the root domain cannot be found.
static BOOL KYAReadRootDomainProperty(NSString *key, id *value, NSError **error)
{
    io_service_t rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if(rootDomain == IO_OBJECT_NULL)
    {
        return KYALidFail(error, KYALidMakeError(KYALidPolicyErrorPowerSetting, @"Could not find the power management root domain.", nil));
    }
    *value = CFBridgingRelease(IORegistryEntryCreateCFProperty(rootDomain, (__bridge CFStringRef)key, kCFAllocatorDefault, 0));
    IOObjectRelease(rootDomain);
    return YES;
}

static BOOL KYAIsBoolean(id value)
{
    return value != nil && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

#pragma mark - pmset

static char *const KYAPmsetPath = "/usr/bin/pmset";
static char *const KYAPmsetReadArguments[] = { "/usr/bin/pmset", "-g", NULL };
static char *const KYAPmsetDisableArguments[] = { "/usr/bin/pmset", "-a", "disablesleep", "1", NULL };
static char *const KYAPmsetAllowArguments[] = { "/usr/bin/pmset", "-a", "disablesleep", "0", NULL };

static const uint64_t KYAPmsetTimeout = 10 * NSEC_PER_SEC;
static const NSUInteger KYAPmsetOutputLimit = 1 << 16;
static const useconds_t KYAPmsetPollInterval = 10000; // 10 ms
// pmset stores the setting synchronously, but power management applies it to
// the kernel asynchronously afterwards.
static const uint64_t KYAReadbackTimeout = 2 * NSEC_PER_SEC;
static const useconds_t KYAReadbackInterval = 100000; // 100 ms

static NSError *KYAPmsetError(NSString *description, NSError *underlyingError)
{
    return KYALidMakeError(KYALidPolicyErrorPowerSetting, description, underlyingError);
}

/// Runs pmset with fixed `arguments`, an empty environment and no inherited
/// descriptors except /dev/null and, when `output` is given, a pipe for its
/// standard output. Succeeds only when pmset exits with status 0 in time.
static BOOL KYARunPmset(char *const arguments[], NSData **output, NSError **error)
{
    int outputPipe[2] = { -1, -1 };
    if(output != NULL && pipe(outputPipe) != 0)
    {
        return KYALidFail(error, KYAPmsetError(@"Could not run pmset.", KYALidPOSIXError(errno)));
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    if(output != NULL)
    {
        posix_spawn_file_actions_adddup2(&actions, outputPipe[1], STDOUT_FILENO);
    }
    else
    {
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    }
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    sigset_t noSignals;
    sigset_t allSignals;
    sigemptyset(&noSignals);
    sigfillset(&allSignals);
    posix_spawnattr_setsigmask(&attributes, &noSignals);
    posix_spawnattr_setsigdefault(&attributes, &allSignals);
    posix_spawnattr_setflags(&attributes, (short)(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF));

    char *const environment[] = { NULL };
    pid_t pid = 0;
    int spawnError = posix_spawn(&pid, KYAPmsetPath, &actions, &attributes, arguments, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);

    int readEnd = outputPipe[0];
    if(outputPipe[1] >= 0)
    {
        close(outputPipe[1]);
    }
    if(spawnError != 0)
    {
        if(readEnd >= 0)
        {
            close(readEnd);
        }
        return KYALidFail(error, KYAPmsetError(@"Could not run pmset.", KYALidPOSIXError(spawnError)));
    }

    NSMutableData *data = [NSMutableData data];
    BOOL outputTooLong = NO;
    int status = 0;
    BOOL exited = NO;
    BOOL lostChild = NO;
    BOOL timedOut = NO;
    uint64_t deadline = KYAMonotonicNanoseconds() + KYAPmsetTimeout;
    while(readEnd >= 0 || !exited)
    {
        if(readEnd >= 0)
        {
            struct pollfd readable = { .fd = readEnd, .events = POLLIN };
            if(poll(&readable, 1, KYAPmsetPollInterval / 1000) > 0)
            {
                char buffer[4096];
                ssize_t count = read(readEnd, buffer, sizeof(buffer));
                if(count > 0)
                {
                    outputTooLong = outputTooLong || data.length + (NSUInteger)count > KYAPmsetOutputLimit;
                    if(!outputTooLong)
                    {
                        [data appendBytes:buffer length:(NSUInteger)count];
                    }
                }
                else if(count == 0 || errno != EINTR)
                {
                    close(readEnd);
                    readEnd = -1;
                }
            }
        }
        else
        {
            usleep(KYAPmsetPollInterval);
        }

        if(!exited)
        {
            pid_t waited = waitpid(pid, &status, WNOHANG);
            lostChild = waited < 0 && errno != EINTR;
            exited = waited == pid || lostChild;
        }
        if(KYAMonotonicNanoseconds() > deadline)
        {
            timedOut = YES;
            break;
        }
    }

    if(readEnd >= 0)
    {
        close(readEnd);
    }
    if(timedOut && !exited)
    {
        kill(pid, SIGKILL);
        while(waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    }
    if(timedOut)
    {
        return KYALidFail(error, KYAPmsetError(@"pmset did not finish in time.", nil));
    }
    if(lostChild || !WIFEXITED(status) || WEXITSTATUS(status) != 0 || outputTooLong)
    {
        return KYALidFail(error, KYAPmsetError(@"pmset failed.", nil));
    }
    if(output != NULL)
    {
        *output = data;
    }
    return YES;
}

BOOL KYALidParsePersistentSleepDisabled(NSData *pmsetOutput, BOOL *sleepDisabled)
{
    NSString *text = [[NSString alloc] initWithData:pmsetOutput encoding:NSUTF8StringEncoding];
    if(text == nil)
    {
        return NO;
    }

    BOOL inSystemSettings = NO;
    BOOL sawSystemSettings = NO;
    BOOL found = NO;
    BOOL value = NO;
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceCharacterSet];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
    {
        if([line isEqualToString:@"Currently in use:"])
        {
            // Everything from here on is live state, including process names.
            *sleepDisabled = found && value;
            return YES;
        }
        if([line isEqualToString:@"System-wide power settings:"])
        {
            if(sawSystemSettings)
            {
                return NO;
            }
            inSystemSettings = YES;
            sawSystemSettings = YES;
            continue;
        }
        if([line rangeOfString:@"SleepDisabled"].location == NSNotFound)
        {
            continue;
        }
        if(!inSystemSettings || found)
        {
            return NO;
        }
        NSArray<NSString *> *fields = [[line componentsSeparatedByCharactersInSet:whitespace] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if(fields.count != 2 || ![fields[0] isEqualToString:@"SleepDisabled"] || !([fields[1] isEqualToString:@"0"] || [fields[1] isEqualToString:@"1"]))
        {
            return NO;
        }
        found = YES;
        value = [fields[1] isEqualToString:@"1"];
    }
    return NO;
}

@implementation KYALidPmsetSleepSetting

- (BOOL)readHasLid:(BOOL *)hasLid error:(NSError **)error
{
    id clamshellState = nil;
    if(!KYAReadRootDomainProperty(KYAClamshellStateKey, &clamshellState, error))
    {
        return NO;
    }
    *hasLid = KYAIsBoolean(clamshellState);
    return YES;
}

- (BOOL)readSleepState:(KYALidSleepState *)state error:(NSError **)error
{
    NSData *output = nil;
    if(!KYARunPmset(KYAPmsetReadArguments, &output, error))
    {
        return NO;
    }
    BOOL persistent = NO;
    if(!KYALidParsePersistentSleepDisabled(output, &persistent))
    {
        return KYALidFail(error, KYAPmsetError(@"Could not understand the sleep settings reported by pmset.", nil));
    }

    id kernelValue = nil;
    if(!KYAReadRootDomainProperty(KYASleepDisabledKey, &kernelValue, error))
    {
        return NO;
    }
    if(kernelValue != nil && !KYAIsBoolean(kernelValue))
    {
        return KYALidFail(error, KYAPmsetError(@"Could not read whether sleep is turned off.", nil));
    }
    BOOL inEffect = [(NSNumber *)kernelValue boolValue];

    *state = (persistent ? KYALidSleepStateDisabledPersistently : 0) | (inEffect ? KYALidSleepStateDisabledInEffect : 0);
    return YES;
}

- (BOOL)writeSleepDisabled:(BOOL)sleepDisabled error:(NSError **)error
{
    if(!KYARunPmset(sleepDisabled ? KYAPmsetDisableArguments : KYAPmsetAllowArguments, NULL, error))
    {
        return NO;
    }

    // pmset exits 0 even when storing the setting failed, so only a readback
    // of both the stored and the applied setting confirms it.
    KYALidSleepState expected = sleepDisabled ? KYALidSleepStateDisabled : 0;
    uint64_t deadline = KYAMonotonicNanoseconds() + KYAReadbackTimeout;
    NSError *readError = nil;
    while(YES)
    {
        KYALidSleepState state = 0;
        readError = nil;
        if([self readSleepState:&state error:&readError] && state == expected)
        {
            return YES;
        }
        if(KYAMonotonicNanoseconds() > deadline)
        {
            NSString *description = sleepDisabled ? @"Sleep did not turn off after pmset changed it." : @"Sleep did not turn back on after pmset changed it.";
            return KYALidFail(error, KYAPmsetError(description, readError));
        }
        usleep(KYAReadbackInterval);
    }
}

@end

#pragma mark - Journal

static NSString *const KYARestoreJournalFileName = @"restore-sleep-disabled";
static NSString *const KYARestoreJournalTemporaryFileName = @"restore-sleep-disabled.new";
static const char KYARestoreJournalContents[] = "SleepDisabled 0\n";

/// Flushes `path` to permanent storage, not only to the drive's cache.
static int KYAFullSync(NSString *path)
{
    int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if(descriptor < 0)
    {
        return errno;
    }
    int result = fcntl(descriptor, F_FULLFSYNC) == 0 ? 0 : errno;
    close(descriptor);
    return result;
}

@implementation KYALidFileRestoreJournal
{
    NSString *_directoryPath;
    NSString *_filePath;
    NSString *_temporaryFilePath;
}

- (instancetype)initWithDirectoryPath:(NSString *)directoryPath
{
    self = [super init];
    if(self)
    {
        _directoryPath = [directoryPath copy];
        _filePath = [directoryPath stringByAppendingPathComponent:KYARestoreJournalFileName];
        _temporaryFilePath = [directoryPath stringByAppendingPathComponent:KYARestoreJournalTemporaryFileName];
    }
    return self;
}

- (NSError *)errorWithDescription:(NSString *)description errorNumber:(int)errorNumber
{
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithDictionary:@{
        NSLocalizedDescriptionKey: description,
        NSFilePathErrorKey: _filePath,
    }];
    if(errorNumber != 0)
    {
        userInfo[NSUnderlyingErrorKey] = KYALidPOSIXError(errorNumber);
    }
    return [NSError errorWithDomain:KYALidPolicyErrorDomain code:KYALidPolicyErrorJournal userInfo:userInfo];
}

/// Fails unless the directory is a real directory owned by the effective user
/// and closed to everyone else. Sets `exists` to NO when it is missing.
- (BOOL)checkDirectoryExists:(BOOL *)exists error:(NSError **)error
{
    struct stat info;
    if(lstat(_directoryPath.fileSystemRepresentation, &info) != 0)
    {
        if(errno == ENOENT)
        {
            *exists = NO;
            return YES;
        }
        return KYALidFail(error, [self errorWithDescription:@"Could not inspect the restore journal folder." errorNumber:errno]);
    }
    if(!S_ISDIR(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & (S_IRWXG | S_IRWXO)) != 0)
    {
        return KYALidFail(error, [self errorWithDescription:@"The restore journal folder is not private to the service." errorNumber:0]);
    }
    *exists = YES;
    return YES;
}

- (BOOL)syncDirectoryAtPath:(NSString *)path error:(NSError **)error
{
    int errorNumber = KYAFullSync(path);
    if(errorNumber != 0)
    {
        return KYALidFail(error, [self errorWithDescription:@"Could not save the restore journal folder." errorNumber:errorNumber]);
    }
    return YES;
}

- (BOOL)readPending:(BOOL *)pending error:(NSError **)error
{
    BOOL directoryExists = NO;
    if(![self checkDirectoryExists:&directoryExists error:error])
    {
        return NO;
    }
    if(!directoryExists)
    {
        *pending = NO;
        return YES;
    }

    int file = open(_filePath.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if(file < 0)
    {
        if(errno == ENOENT)
        {
            // A previous unlink may be visible but not yet durable.
            if(![self syncDirectoryAtPath:_directoryPath error:error])
            {
                return NO;
            }
            *pending = NO;
            return YES;
        }
        return KYALidFail(error, [self errorWithDescription:@"Could not read the restore journal." errorNumber:errno]);
    }

    struct stat info;
    char contents[sizeof(KYARestoreJournalContents)] = { 0 };
    BOOL isServiceFile = fstat(file, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == geteuid() && (info.st_mode & (S_IRWXG | S_IRWXO)) == 0;
    ssize_t length = isServiceFile ? read(file, contents, sizeof(contents)) : -1;
    close(file);

    if(length != (ssize_t)strlen(KYARestoreJournalContents) || memcmp(contents, KYARestoreJournalContents, (size_t)length) != 0)
    {
        return KYALidFail(error, [self errorWithDescription:@"The restore journal is damaged." errorNumber:0]);
    }
    *pending = YES;
    return YES;
}

- (BOOL)recordPendingWithError:(NSError **)error
{
    BOOL directoryExists = NO;
    if(![self checkDirectoryExists:&directoryExists error:error])
    {
        return NO;
    }
    if(!directoryExists && mkdir(_directoryPath.fileSystemRepresentation, S_IRWXU) != 0)
    {
        return KYALidFail(error, [self errorWithDescription:@"Could not create the restore journal folder." errorNumber:errno]);
    }
    // An earlier mkdir may still be visible after its parent sync failed.
    if(![self syncDirectoryAtPath:_directoryPath.stringByDeletingLastPathComponent error:error])
    {
        return NO;
    }

    // A temporary file left by an interrupted record keeps its own owner and
    // mode when reopened, so always start from a new one with exact mode.
    if(unlink(_temporaryFilePath.fileSystemRepresentation) != 0 && errno != ENOENT)
    {
        return KYALidFail(error, [self errorWithDescription:@"Could not write the restore journal." errorNumber:errno]);
    }
    int file = open(_temporaryFilePath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR);
    if(file < 0)
    {
        return KYALidFail(error, [self errorWithDescription:@"Could not write the restore journal." errorNumber:errno]);
    }
    size_t length = strlen(KYARestoreJournalContents);
    BOOL written = fchmod(file, S_IRUSR | S_IWUSR) == 0 && write(file, KYARestoreJournalContents, length) == (ssize_t)length && fcntl(file, F_FULLFSYNC) == 0;
    int errorNumber = written ? 0 : errno;
    if(close(file) != 0 && written)
    {
        written = NO;
        errorNumber = errno;
    }
    if(!written || rename(_temporaryFilePath.fileSystemRepresentation, _filePath.fileSystemRepresentation) != 0)
    {
        errorNumber = errorNumber != 0 ? errorNumber : errno;
        unlink(_temporaryFilePath.fileSystemRepresentation);
        return KYALidFail(error, [self errorWithDescription:@"Could not write the restore journal." errorNumber:errorNumber]);
    }
    return [self syncDirectoryAtPath:_directoryPath error:error];
}

- (BOOL)clearPendingWithError:(NSError **)error
{
    BOOL directoryExists = NO;
    if(![self checkDirectoryExists:&directoryExists error:error])
    {
        return NO;
    }
    if(!directoryExists)
    {
        return YES;
    }
    if(unlink(_filePath.fileSystemRepresentation) != 0 && errno != ENOENT)
    {
        return KYALidFail(error, [self errorWithDescription:@"Could not remove the restore journal." errorNumber:errno]);
    }
    return [self syncDirectoryAtPath:_directoryPath error:error];
}

@end

#pragma mark - Policy

@implementation KYALidPolicy
{
    id<KYALidSleepSetting> _sleepSetting;
    id<KYALidRestoreJournal> _journal;
    // The active leases disabled sleep and the journal records it.
    BOOL _ownsSleepDisabled;
}

+ (instancetype)systemPolicy
{
    KYALidFileRestoreJournal *journal = [[KYALidFileRestoreJournal alloc] initWithDirectoryPath:@"/private/var/db/info.marcel-dierkes.KeepingYouAwake.LidService"];
    return [[self alloc] initWithSleepSetting:[KYALidPmsetSleepSetting new] journal:journal];
}

- (instancetype)initWithSleepSetting:(id<KYALidSleepSetting>)sleepSetting journal:(id<KYALidRestoreJournal>)journal
{
    self = [super init];
    if(self)
    {
        _sleepSetting = sleepSetting;
        _journal = journal;
        _needsRecovery = YES;
    }
    return self;
}

/// Turns the persistent setting back off as the journal demands, then drops
/// the journal. Every step can be repeated, so a failure or crash anywhere
/// leaves a journal that a later attempt completes.
- (BOOL)restoreJournaledSettingWithError:(NSError **)error
{
    KYALidSleepState state = 0;
    if(![_sleepSetting readSleepState:&state error:error])
    {
        return NO;
    }
    // Only the stored setting is ours to undo. Once it is off, a kernel flag
    // still on is either lag or someone else's temporary change; leave it.
    if((state & KYALidSleepStateDisabledPersistently) != 0 && ![_sleepSetting writeSleepDisabled:NO error:error])
    {
        return NO;
    }
    return [_journal clearPendingWithError:error];
}

- (BOOL)recoverWithError:(NSError **)error
{
    if(_leaseCount > 0)
    {
        return YES;
    }

    BOOL pending = NO;
    if(![_journal readPending:&pending error:error] || (pending && ![self restoreJournaledSettingWithError:error]))
    {
        _needsRecovery = YES;
        return NO;
    }
    _needsRecovery = NO;
    return YES;
}

- (BOOL)acquireWithError:(NSError **)error
{
    if(_leaseCount > 0)
    {
        // An earlier confirmation says nothing about changes made since by
        // others; never overwrite them, only refuse.
        KYALidSleepState state = 0;
        if(![_sleepSetting readSleepState:&state error:error])
        {
            return NO;
        }
        if(state != KYALidSleepStateDisabled)
        {
            return KYALidFail(error, KYALidMakeError(KYALidPolicyErrorPowerSetting, @"Sleep was turned back on by something else.", nil));
        }
        _leaseCount += 1;
        return YES;
    }

    NSError *recoveryError = nil;
    if(_needsRecovery && ![self recoverWithError:&recoveryError])
    {
        return KYALidFail(error, KYALidMakeError(KYALidPolicyErrorRecoveryPending, @"Could not restore sleep after an earlier session.", recoveryError));
    }

    BOOL hasLid = NO;
    if(![_sleepSetting readHasLid:&hasLid error:error])
    {
        return NO;
    }
    if(!hasLid)
    {
        return KYALidFail(error, KYALidMakeError(KYALidPolicyErrorNoLid, @"This Mac has no lid to keep awake.", nil));
    }

    KYALidSleepState state = 0;
    if(![_sleepSetting readSleepState:&state error:error])
    {
        return NO;
    }
    if(state == 0)
    {
        if(![_journal recordPendingWithError:error])
        {
            _needsRecovery = YES;
            return NO;
        }
        if(![_sleepSetting writeSleepDisabled:YES error:error])
        {
            // The change may land partly or late; recovery undoes it.
            _needsRecovery = YES;
            return NO;
        }
        _ownsSleepDisabled = YES;
    }
    else if(state != KYALidSleepStateDisabled)
    {
        // The stored and applied settings disagree: someone else's change is
        // still being applied, or a temporary one only lives in the kernel.
        // Either way it is not ours to confirm or overwrite.
        return KYALidFail(error, KYALidMakeError(KYALidPolicyErrorPowerSetting, @"Sleep settings are still changing. Try again in a moment.", nil));
    }

    _leaseCount = 1;
    return YES;
}

- (BOOL)releaseWithError:(NSError **)error
{
    if(_leaseCount == 0)
    {
        return YES;
    }
    _leaseCount -= 1;
    if(_leaseCount > 0 || !_ownsSleepDisabled)
    {
        return YES;
    }

    _ownsSleepDisabled = NO;
    if(![self restoreJournaledSettingWithError:error])
    {
        _needsRecovery = YES;
        return NO;
    }
    return YES;
}

@end
