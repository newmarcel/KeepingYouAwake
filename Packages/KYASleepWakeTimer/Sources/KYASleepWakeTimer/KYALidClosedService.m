//
//  KYALidClosedService.m
//  KYASleepWakeTimer
//

#import "KYALidClosedService+Private.h"
#import <KYASleepWakeTimer/KYALidSessionProtocol.h>
#import <KYACommon/KYACommon.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/pwr_mgt/IOPM.h>
#import <ServiceManagement/ServiceManagement.h>

NSErrorDomain const KYALidClosedErrorDomain = @"info.marcel-dierkes.KeepingYouAwake.LidClosed";

#define KYA_L10N_LID_MAY_SLEEP NSLocalizedString(@"Your Mac may sleep when you close the lid", @"Your Mac may sleep when you close the lid")
#define KYA_L10N_LID_REQUIRES_APPROVAL NSLocalizedString(@"Allow KeepingYouAwake to run in the background in System Settings under Login Items.", @"Allow KeepingYouAwake to run in the background in System Settings under Login Items.")
#define KYA_L10N_LID_NOT_REGISTERED NSLocalizedString(@"Turn “Keep awake with the lid closed” off and on again in KeepingYouAwake’s Advanced settings.", @"Turn “Keep awake with the lid closed” off and on again in KeepingYouAwake’s Advanced settings.")
#define KYA_L10N_LID_REGISTRATION_FAILED NSLocalizedString(@"Couldn’t set up keeping awake with the lid closed", @"Couldn’t set up keeping awake with the lid closed")
#define KYA_L10N_LID_ACQUIRE_FAILED NSLocalizedString(@"KeepingYouAwake couldn’t reach its background service. While the lid is open, your Mac stays awake as usual.", @"KeepingYouAwake couldn’t reach its background service. While the lid is open, your Mac stays awake as usual.")
#define KYA_L10N_LID_STATUS_UNAVAILABLE NSLocalizedString(@"KeepingYouAwake couldn’t check the status of its background service. Try activating again.", @"KeepingYouAwake couldn’t check the status of its background service. Try activating again.")
#define KYA_L10N_LID_REFUSED NSLocalizedString(@"The background service couldn’t change the sleep setting. While the lid is open, your Mac stays awake as usual.", @"The background service couldn’t change the sleep setting. While the lid is open, your Mac stays awake as usual.")
#define KYA_L10N_LID_LOST NSLocalizedString(@"KeepingYouAwake lost the connection to its background service. While the lid is open, your Mac stays awake as usual.", @"KeepingYouAwake lost the connection to its background service. While the lid is open, your Mac stays awake as usual.")
#define KYA_L10N_LID_MAY_STAY_AWAKE NSLocalizedString(@"Your Mac may stay awake with the lid closed", @"Your Mac may stay awake with the lid closed")
#define KYA_L10N_LID_RELEASE_FAILED NSLocalizedString(@"KeepingYouAwake couldn’t confirm that closing the lid puts your Mac to sleep again.", @"KeepingYouAwake couldn’t confirm that closing the lid puts your Mac to sleep again.")

NSError *KYALidClosedErrorCreate(KYALidClosedError code, NSError *underlyingError)
{
    NSString *description = KYA_L10N_LID_MAY_SLEEP;
    NSString *recoverySuggestion = nil;
    switch(code)
    {
        case KYALidClosedErrorRequiresApproval:
            recoverySuggestion = KYA_L10N_LID_REQUIRES_APPROVAL;
            break;
        case KYALidClosedErrorNotRegistered:
            recoverySuggestion = KYA_L10N_LID_NOT_REGISTERED;
            break;
        case KYALidClosedErrorRegistrationFailed:
            description = KYA_L10N_LID_REGISTRATION_FAILED;
            recoverySuggestion = underlyingError.localizedDescription;
            break;
        case KYALidClosedErrorAcquireFailed:
            recoverySuggestion = KYA_L10N_LID_ACQUIRE_FAILED;
            break;
        case KYALidClosedErrorStatusUnavailable:
            recoverySuggestion = KYA_L10N_LID_STATUS_UNAVAILABLE;
            break;
        case KYALidClosedErrorRefused:
            recoverySuggestion = KYA_L10N_LID_REFUSED;
            break;
        case KYALidClosedErrorLost:
            recoverySuggestion = KYA_L10N_LID_LOST;
            break;
        case KYALidClosedErrorReleaseFailed:
            description = KYA_L10N_LID_MAY_STAY_AWAKE;
            recoverySuggestion = KYA_L10N_LID_RELEASE_FAILED;
            break;
    }

    Auto userInfo = [NSMutableDictionary<NSErrorUserInfoKey, id> new];
    userInfo[NSLocalizedDescriptionKey] = description;
    userInfo[NSLocalizedRecoverySuggestionErrorKey] = recoverySuggestion;
    userInfo[NSUnderlyingErrorKey] = underlyingError;
    return [NSError errorWithDomain:KYALidClosedErrorDomain code:code userInfo:userInfo];
}

/// Portable Macs publish a boolean clamshell state on the power management root domain.
static BOOL KYAMacHasLid(void)
{
    io_service_t rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if(rootDomain == IO_OBJECT_NULL) { return NO; }

    CFTypeRef clamshellState = IORegistryEntryCreateCFProperty(rootDomain, CFSTR(kAppleClamshellStateKey), kCFAllocatorDefault, 0);
    IOObjectRelease(rootDomain);
    if(clamshellState == NULL) { return NO; }

    BOOL hasLid = (CFGetTypeID(clamshellState) == CFBooleanGetTypeID());
    CFRelease(clamshellState);
    return hasLid;
}

static SMAppService *KYALidClosedAppService(void) API_AVAILABLE(macos(13.0))
{
    return [SMAppService daemonServiceWithPlistName:KYA_LID_SERVICE_PLIST_NAME];
}

static KYALidClosedApproval KYALidClosedServiceRegister(NSError **error) API_AVAILABLE(macos(13.0))
{
    Auto service = KYALidClosedAppService();
    AutoVar status = service.status;
    NSError *registrationError = nil;
    if(status == SMAppServiceStatusNotRegistered || status == SMAppServiceStatusNotFound)
    {
        // A daemon waits for approval after registering; the status tells the outcome.
        [service registerAndReturnError:&registrationError];
        status = service.status;
    }

    if(status == SMAppServiceStatusEnabled) { return KYALidClosedApprovalApproved; }
    if(status == SMAppServiceStatusRequiresApproval) { return KYALidClosedApprovalRequired; }

    if(error)
    {
        *error = KYALidClosedErrorCreate(KYALidClosedErrorRegistrationFailed, registrationError);
    }
    return KYALidClosedApprovalFailed;
}

@implementation KYALidClosedService

+ (BOOL)isSupported
{
    static BOOL supported = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if(@available(macOS 13.0, *))
        {
            // Only the Direct build embeds the service.
            Auto plistURL = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Library/LaunchDaemons/" KYA_LID_SERVICE_PLIST_NAME];
            supported = [NSFileManager.defaultManager fileExistsAtPath:plistURL.path] && KYAMacHasLid();
        }
    });
    return supported;
}

+ (void)registerWithCompletion:(void (^)(KYALidClosedApproval, NSError *))completion
{
    NSParameterAssert(completion);

    // Service Management calls block on a system daemon.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        Auto approval = KYALidClosedServiceRegister(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(approval, error);
        });
    });
}

+ (void)reinstallWithCompletion:(void (^)(KYALidClosedApproval, NSError *))completion
{
    NSParameterAssert(completion);

    // Registering an enabled service again does nothing; only a new
    // registration picks up a changed service. Re-register once the old one is gone.
    [KYALidClosedAppService() unregisterWithCompletionHandler:^(NSError *unregisterError) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            AutoVar approval = KYALidClosedApprovalFailed;
            if(unregisterError != nil && unregisterError.code != kSMErrorJobNotFound)
            {
                error = KYALidClosedErrorCreate(KYALidClosedErrorRegistrationFailed, unregisterError);
            }
            else
            {
                approval = KYALidClosedServiceRegister(&error);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(approval, error);
            });
        });
    }];
}

+ (void)openSystemSettings
{
    [SMAppService openSystemSettingsLoginItems];
}

+ (NSXPCConnection *)makeConnectionWithError:(NSError **)error
{
    // Never registers: an activation must not ask for approval on its own.
    Auto status = KYALidClosedAppService().status;
    if(status == SMAppServiceStatusEnabled)
    {
        return [[NSXPCConnection alloc] initWithMachServiceName:KYA_LID_SERVICE_NAME
                                                        options:NSXPCConnectionPrivileged];
    }

    Auto code = (status == SMAppServiceStatusRequiresApproval) ? KYALidClosedErrorRequiresApproval : KYALidClosedErrorNotRegistered;

    if(error)
    {
        *error = KYALidClosedErrorCreate(code, nil);
    }
    return nil;
}

@end
