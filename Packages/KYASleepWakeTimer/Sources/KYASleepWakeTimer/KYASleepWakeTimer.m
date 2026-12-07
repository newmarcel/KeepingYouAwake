//
//  KYASleepWakeTimer.m
//  KeepingYouAwake
//
//  Created by Marcel Dierkes on 07.11.14.
//  Copyright (c) 2014 Marcel Dierkes. All rights reserved.
//

#import <KYASleepWakeTimer/KYASleepWakeTimer.h>
#import <KYACommon/KYACommon.h>

NSTimeInterval const KYASleepWakeTimeIntervalIndefinite = 0;

// caffeinate cannot keep a MacBook awake with its lid closed; the
// `pmset disablesleep` flag can, but it is global and needs root. This script
// sets it through a sudoers rule limited to these two exact commands, and
// restores it when the session ends or when the app ($1) is gone, even after a
// crash. The traps come first so a TERM while the flag is being set still
// restores it; `wait` (unlike a foreground sleep) lets the TERM trap run at once.
#define KYA_DISABLE_SLEEP "/usr/bin/pmset -a disablesleep 1"
#define KYA_ALLOW_SLEEP "/usr/bin/pmset -a disablesleep 0"

static NSString * const KYALidClosedScript =
    @"trap '/usr/bin/sudo -n " KYA_ALLOW_SLEEP "' EXIT\n"
    @"trap 'exit 0' TERM INT HUP\n"
    @"/usr/bin/sudo -n " KYA_DISABLE_SLEEP " || exit 1\n"
    @"while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 2 & wait $!; done\n";

/// The rule is the user's own, by ID (digits only: sudo skips files whose
/// names contain a dot, so the installer's temporary file is never read).
static NSString *KYALidClosedRulePath(void)
{
    return [NSString stringWithFormat:@"/private/etc/sudoers.d/keepingyouawake-lid-closed-%u", getuid()];
}

@interface KYASleepWakeTimer ()
@property (copy, nonatomic, readwrite) NSDate *fireDate;
@property (nonatomic, readwrite) NSTimeInterval scheduledTimeInterval;
@property (nonatomic) NSTask *caffeinateTask;
@property (nonatomic, nullable) NSTask *lidClosedTask;
@property (nonatomic) os_log_t log;
@end

@implementation KYASleepWakeTimer

- (instancetype)init
{
    self = [super init];
    if(self)
    {
        // Terminate all remaining tasks on app quit
        AutoWeak weakSelf = self;
        Auto center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:NSApplicationWillTerminateNotification
                            object:nil
                             queue:nil
                        usingBlock:^(NSNotification *note) {
            [weakSelf invalidate];
        }];
        
        self.log = KYALogCreateWithCategory("SleepWakeTimer");
    }
    return self;
}

- (void)dealloc
{
    [self invalidate];
}

#pragma mark - Scheduling

- (void)scheduleWithTimeInterval:(NSTimeInterval)timeInterval completion:(KYASleepWakeTimerCompletionBlock)completion
{
    os_log(self.log, "%{public}@ will activate with time interval %{public}@.", self, @(timeInterval));
    
    Auto delegate = self.delegate;
    if([self.delegate respondsToSelector:@selector(sleepWakeTimer:willActivateWithTimeInterval:)])
    {
        [delegate sleepWakeTimer:self willActivateWithTimeInterval:timeInterval];
    }
    
    if(completion)
    {
        self.completionBlock = completion;
    }

    // Set the fireDate
    self.scheduledTimeInterval = timeInterval;
    if(timeInterval != KYASleepWakeTimeIntervalIndefinite)
    {
        self.fireDate = [NSDate dateWithTimeIntervalSinceNow:timeInterval];
    }

    // Spawn caffeinate
    [self spawnCaffeinateTaskForTimeInterval:timeInterval];

    // Re-scheduling while active must not orphan the running lid closed task.
    [self terminateLidClosedTask];
    if([NSUserDefaults.standardUserDefaults kya_shouldKeepAwakeWithLidClosed])
    {
        [self spawnLidClosedTask];
    }
}

- (void)invalidate
{
    self.fireDate = nil;
    self.scheduledTimeInterval = KYASleepWakeTimeIntervalIndefinite;
    [self terminateCaffeinateTask];
}

- (BOOL)isScheduled
{
    if(self.caffeinateTask && [self.caffeinateTask isRunning])
    {
        return YES;
    }

    return NO;
}

#pragma mark - Caffeinate Task Handling

- (void)spawnCaffeinateTaskForTimeInterval:(NSTimeInterval)timeInterval
{
    Auto defaults = NSUserDefaults.standardUserDefaults;
    Auto arguments = [NSMutableArray<NSString *> new];
    if([defaults kya_shouldAllowDisplaySleep])
    {
        [arguments addObject:@"-i"];
    }
    else
    {
        [arguments addObject:@"-di"];
    }

    if(timeInterval != KYASleepWakeTimeIntervalIndefinite)
    {
        [arguments addObject:[NSString stringWithFormat:@"-t %.f", timeInterval]];
    }

    [arguments addObject:[NSString stringWithFormat:@"-w %i",
                          NSProcessInfo.processInfo.processIdentifier]];

    [self willChangeValueForKey:@"scheduled"];
    self.caffeinateTask = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/caffeinate"
                                                   arguments:[arguments copy]];

    // Termination Handler
    AutoWeak weakSelf = self;
    self.caffeinateTask.terminationHandler = ^(NSTask *task) {
        [weakSelf terminateWithForce:NO];
    };
    [self didChangeValueForKey:@"scheduled"];
}

#pragma mark - Lid Closed Task Handling

- (void)spawnLidClosedTask
{
    Auto arguments = @[@"-c", KYALidClosedScript, @"kya-lid-closed",
                       [NSString stringWithFormat:@"%i", NSProcessInfo.processInfo.processIdentifier]];
    self.lidClosedTask = [NSTask launchedTaskWithLaunchPath:@"/bin/sh" arguments:arguments];

    AutoWeak weakSelf = self;
    self.lidClosedTask.terminationHandler = ^(NSTask *task) {
        if(task.terminationReason == NSTaskTerminationReasonExit && task.terminationStatus != 0)
        {
            os_log_error(weakSelf.log, "%{public}@ could not keep the Mac awake with the lid closed: sudo -n pmset -a disablesleep 1 failed (is the sudoers rule installed?).", weakSelf);
        }
    };
}

- (void)terminateLidClosedTask
{
    // Wait for the restore so a quick re-activation cannot be undone by it.
    Auto task = self.lidClosedTask;
    self.lidClosedTask = nil;
    [task terminate];
    [task waitUntilExit];
}

+ (BOOL)ensureLidClosedRule:(NSError **)error
{
    NSAssert(NSThread.isMainThread, @"The password dialog is modal on the main thread.");
    // `sudo -n -l` cannot tell whether the rule exists: it asks for a password
    // while any of the user's rules needs one. Only root can create files in
    // /etc/sudoers.d, and only this installer writes this one.
    Auto path = KYALidClosedRulePath();
    if([NSFileManager.defaultManager fileExistsAtPath:path]) return YES;

    // The temporary file is made by root inside /etc/sudoers.d, which no
    // other user can write to, checked by visudo and renamed into place.
    Auto shell = [NSString stringWithFormat:
        @"f=$(/usr/bin/mktemp /private/etc/sudoers.d/.kya.XXXXXX) && "
        @"/usr/bin/printf '#%u ALL=(root) NOPASSWD: " KYA_DISABLE_SLEEP ", " KYA_ALLOW_SLEEP "\\n' > \"$f\" && "
        @"/usr/sbin/visudo -cf \"$f\" >/dev/null && /bin/chmod 440 \"$f\" && /bin/mv -f \"$f\" %@; "
        @"s=$?; /bin/rm -f \"$f\"; exit $s",
        getuid(), path];
    Auto quoted = [[shell stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
                   stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    Auto source = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", quoted];

    NSDictionary<NSString *, id> *scriptError = nil;
    [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&scriptError];
    if(scriptError == nil) return YES;

    if(error)
    {
        // -128: the user cancelled the password dialog.
        BOOL cancelled = [scriptError[NSAppleScriptErrorNumber] integerValue] == -128;
        *error = cancelled ? nil : [NSError errorWithDomain:@"KYASleepWakeTimer" code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"The lid closed rule could not be installed.",
            NSLocalizedFailureReasonErrorKey: scriptError[NSAppleScriptErrorMessage] ?: @""}];
    }
    return NO;
}

- (void)terminateCaffeinateTask
{
    self.caffeinateTask.terminationHandler = nil;
    [self.caffeinateTask terminate];

    [self terminateWithForce:YES];
}

- (void)terminateWithForce:(BOOL)forcedTermination
{
    [self terminateLidClosedTask];

    [self willChangeValueForKey:@"scheduled"];
    self.caffeinateTask = nil;
    self.scheduledTimeInterval = KYASleepWakeTimeIntervalIndefinite;
    self.fireDate = nil;
    [self didChangeValueForKey:@"scheduled"];

    if(self.completionBlock)
    {
        AutoWeak weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.completionBlock(forcedTermination);
        });
    }
    
    dispatch_async(dispatch_get_main_queue(), ^{
        Auto delegate = self.delegate;
        if([delegate respondsToSelector:@selector(sleepWakeTimerDidDeactivate:)])
        {
            [delegate sleepWakeTimerDidDeactivate:self];
        }
    });
    
    os_log(self.log, "%{public}@ did deactivate.", self);
}

@end
