//
//  KYASleepWakeTimer.m
//  KeepingYouAwake
//
//  Created by Marcel Dierkes on 07.11.14.
//  Copyright (c) 2014 Marcel Dierkes. All rights reserved.
//

#import <KYASleepWakeTimer/KYASleepWakeTimer.h>
#import <KYASleepWakeTimer/KYALidSession.h>
#import <KYACommon/KYACommon.h>
#import "KYALidClosedService+Private.h"

NSTimeInterval const KYASleepWakeTimeIntervalIndefinite = 0;

@interface KYASleepWakeTimer ()
@property (copy, nonatomic, readwrite) NSDate *fireDate;
@property (nonatomic, readwrite) NSTimeInterval scheduledTimeInterval;
@property (nonatomic) NSTask *caffeinateTask;
@property (nonatomic, readwrite) KYALidClosedProtection lidClosedProtection;
@property (nonatomic, getter=isLidClosedRequested) BOOL lidClosedRequested;
@property (nonatomic, nullable) KYALidSession *lidSession;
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

        // Turning the lid closed setting on or off applies to a running activation
        self.lidClosedRequested = [self shouldKeepAwakeWithLidClosed];
        [center addObserverForName:NSUserDefaultsDidChangeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(NSNotification *note) {
            [weakSelf lidClosedSettingDidChange];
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

    // Re-scheduling keeps the lease of the running activation
    if(self.lidSession == nil && [self shouldKeepAwakeWithLidClosed])
    {
        [self beginLidSession];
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

    // A re-scheduled activation replaces the running task
    Auto previousTask = self.caffeinateTask;
    previousTask.terminationHandler = nil;
    [previousTask terminate];

    [self willChangeValueForKey:@"scheduled"];
    self.caffeinateTask = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/caffeinate"
                                                   arguments:[arguments copy]];

    // Termination Handler
    AutoWeak weakSelf = self;
    self.caffeinateTask.terminationHandler = ^(NSTask *task) {
        dispatch_async(dispatch_get_main_queue(), ^{
            Auto strongSelf = weakSelf;
            if(strongSelf.caffeinateTask != task) { return; }
            [strongSelf terminateWithForce:NO];
        });
    };
    [self didChangeValueForKey:@"scheduled"];
}

- (void)terminateCaffeinateTask
{
    self.caffeinateTask.terminationHandler = nil;
    [self.caffeinateTask terminate];

    [self terminateWithForce:YES];
}

- (void)terminateWithForce:(BOOL)forcedTermination
{
    [self endLidSession];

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

#pragma mark - Lid Closed Handling

- (BOOL)shouldKeepAwakeWithLidClosed
{
    return KYALidClosedService.isSupported && [NSUserDefaults.standardUserDefaults kya_shouldKeepAwakeWithLidClosed];
}

- (void)lidClosedSettingDidChange
{
    BOOL requested = [self shouldKeepAwakeWithLidClosed];
    if(requested == [self isLidClosedRequested]) { return; }
    self.lidClosedRequested = requested;

    if([self isScheduled] == NO) { return; }

    if(requested)
    {
        [self beginLidSession];
    }
    else
    {
        // Ends only this activation's lease; other activations keep theirs.
        [self endLidSession];
    }
}

- (void)beginLidSession
{
    if(@available(macOS 13.0, *))
    {
        AutoWeak weakSelf = self;
        Auto session = [[KYALidSession alloc] initWithConnectionFactory:^NSXPCConnection *(NSError **error) {
            return [KYALidClosedService makeConnectionWithError:error];
        } eventHandler:^(KYALidSession *session, KYALidSessionEvent event, NSError *error) {
            [weakSelf lidSession:session didReportEvent:event error:error];
        }];

        [self endLidSession];
        self.lidSession = session;
        self.lidClosedProtection = KYALidClosedProtectionPending;
        [session acquire];
    }
}

- (void)endLidSession
{
    Auto session = self.lidSession;
    if(session == nil) { return; }

    self.lidSession = nil;
    self.lidClosedProtection = KYALidClosedProtectionOff;
    [session releaseLease];
}

- (void)lidSession:(KYALidSession *)session didReportEvent:(KYALidSessionEvent)event error:(NSError *)error
{
    // Only the current session changes the protection; a replaced one
    // still reports a failed release.
    BOOL isCurrent = (session == self.lidSession);
    switch(event)
    {
        case KYALidSessionEventAcquired:
            if(isCurrent)
            {
                self.lidClosedProtection = KYALidClosedProtectionActive;
            }
            break;
        case KYALidSessionEventFailed:
            if(isCurrent)
            {
                self.lidSession = nil;
                self.lidClosedProtection = KYALidClosedProtectionOff;
                [self reportLidClosedError:error];
            }
            break;
        case KYALidSessionEventReleaseFailed:
            [self reportLidClosedError:error];
            break;
        case KYALidSessionEventReleased:
            break;
    }
}

- (void)setLidClosedProtection:(KYALidClosedProtection)lidClosedProtection
{
    if(_lidClosedProtection == lidClosedProtection) { return; }
    _lidClosedProtection = lidClosedProtection;

    Auto delegate = self.delegate;
    if([delegate respondsToSelector:@selector(sleepWakeTimerDidChangeLidClosedProtection:)])
    {
        [delegate sleepWakeTimerDidChangeLidClosedProtection:self];
    }
}

- (void)reportLidClosedError:(NSError *)error
{
    os_log_error(self.log, "%{public}@ lid closed error: %{public}@", self, error);

    Auto delegate = self.delegate;
    if([delegate respondsToSelector:@selector(sleepWakeTimer:lidClosedProtectionDidFailWithError:)])
    {
        [delegate sleepWakeTimer:self lidClosedProtectionDidFailWithError:error];
    }
}

@end
