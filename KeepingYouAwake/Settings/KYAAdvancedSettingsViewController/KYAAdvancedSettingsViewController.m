//
//  KYAAdvancedSettingsViewController.m
//  KeepingYouAwake
//
//  Created by Marcel Dierkes on 18.12.15.
//  Copyright © 2015 Marcel Dierkes. All rights reserved.
//

#import "KYAAdvancedSettingsViewController.h"
#import <KYACommon/KYACommon.h>
#import "KYALocalizedStrings.h"
#import "KYAUserDefaultsSetting.h"
#import "KYABatteryCapacityThreshold.h"
#import <KYASleepWakeTimer/KYALidClosedService.h>

@interface KYAAdvancedSettingsViewController ()
@property (nonatomic) NSArray<KYAUserDefaultsSetting *> *settings;
@property (nonatomic, readwrite) BOOL batteryStatusAvailable;
@property (weak, nonatomic) IBOutlet NSUserDefaultsController *defaultsController;

- (void)confirmKeepAwakeWithLidClosedWithCompletion:(void (^)(BOOL enable))completion API_AVAILABLE(macos(13.0));
- (void)showLidClosedApprovalAlert API_AVAILABLE(macos(13.0));
@end

@implementation KYAAdvancedSettingsViewController

+ (NSImage *)tabViewItemImage
{
    return [NSImage imageWithSystemSymbolName:@"gearshape.2" accessibilityDescription:nil];
}

+ (NSString *)preferredTitle
{
    return KYA_SETTINGS_L10N_ADVANCED;
}

- (BOOL)resizesView
{
    return NO;
}

#pragma mark -

- (void)viewDidLoad
{
    [super viewDidLoad];

    [self configureAdvancedSettings];
}

#pragma mark - Configuration

- (void)configureAdvancedSettings
{
    Auto settings = [NSMutableArray<KYAUserDefaultsSetting *> new];
    
    [settings addObject:[[KYAUserDefaultsSetting alloc] initWithTitle:KYA_L10N_QUIT_ON_TIMER_EXPIRATION key:KYAUserDefaultsKeyIsQuitOnTimerExpirationEnabled]];
    [settings addObject:[[KYAUserDefaultsSetting alloc] initWithTitle:KYA_L10N_ALLOW_DISPLAY_SLEEP key:KYAUserDefaultsKeyAllowDisplaySleep]];
    if(@available(macOS 13.0, *))
    {
        // Only offered where the service is embedded and the Mac has a lid.
        if(KYALidClosedService.isSupported)
        {
            Auto lidClosed = [[KYAUserDefaultsSetting alloc] initWithTitle:KYA_L10N_KEEP_AWAKE_WITH_LID_CLOSED key:KYAUserDefaultsKeyKeepAwakeWithLidClosedService];
            AutoWeak weakSelf = self;
            lidClosed.enableHandler = ^(void (^completion)(BOOL)) {
                [weakSelf confirmKeepAwakeWithLidClosedWithCompletion:completion];
            };
            [settings addObject:lidClosed];
        }
    }
    [settings addObject:[[KYAUserDefaultsSetting alloc] initWithTitle:KYA_L10N_ACTIVATE_ON_EXTERNAL_DISPLAY key:KYAUserDefaultsKeyActivateOnExternalDisplayConnectedEnabled]];
    [settings addObject:[[KYAUserDefaultsSetting alloc] initWithTitle:KYA_L10N_DEACTIVATE_ON_USER_SWITCH key:KYAUserDefaultsKeyDeactivateOnUserSwitchEnabled]];
    
    self.settings = [settings copy];
}

#pragma mark - Keep Awake with the Lid Closed

- (void)confirmKeepAwakeWithLidClosedWithCompletion:(void (^)(BOOL enable))completion
{
    Auto alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = KYA_L10N_LID_CLOSED_CONSENT_TITLE;
    alert.informativeText = KYA_L10N_LID_CLOSED_CONSENT_MESSAGE;
    Auto continueButton = [alert addButtonWithTitle:KYA_L10N_CONTINUE];
    continueButton.tag = NSModalResponseOK;
    [alert addButtonWithTitle:KYA_L10N_CANCEL];

    AutoWeak weakSelf = self;
    [self presentSheetWithAlert:alert completionHandler:^(NSModalResponse returnCode) {
        if(returnCode != NSModalResponseOK)
        {
            completion(NO);
            return;
        }

        [KYALidClosedService registerWithCompletion:^(KYALidClosedApproval approval, NSError *error) {
            // Waiting for approval is not enabled yet.
            Auto strongSelf = weakSelf;
            completion(approval == KYALidClosedApprovalApproved);
            switch(approval)
            {
                case KYALidClosedApprovalApproved:
                    break;
                case KYALidClosedApprovalRequired:
                    [strongSelf showLidClosedApprovalAlert];
                    break;
                case KYALidClosedApprovalFailed:
                    [strongSelf presentSheetWithAlert:[NSAlert alertWithError:error] completionHandler:nil];
                    break;
            }
        }];
    }];
}

- (void)showLidClosedApprovalAlert
{
    Auto alert = [NSAlert new];
    alert.messageText = KYA_L10N_LID_CLOSED_APPROVAL_TITLE;
    alert.informativeText = KYA_L10N_LID_CLOSED_APPROVAL_MESSAGE;
    Auto openButton = [alert addButtonWithTitle:KYA_L10N_OPEN_SYSTEM_SETTINGS];
    openButton.tag = NSModalResponseOK;
    [alert addButtonWithTitle:KYA_L10N_CANCEL];

    [self presentSheetWithAlert:alert completionHandler:^(NSModalResponse returnCode) {
        if(returnCode == NSModalResponseOK)
        {
            [KYALidClosedService openSystemSettings];
        }
    }];
}

- (void)presentSheetWithAlert:(NSAlert *)alert completionHandler:(void (^)(NSModalResponse))completionHandler
{
    // The settings window may have closed in the meantime.
    Auto window = self.view.window;
    if(window == nil) { return; }
    [alert beginSheetModalForWindow:window completionHandler:completionHandler];
}

#pragma mark - Reset Advanced Settings

- (IBAction)resetAdvancedSettings:(id)sender
{
    for(KYAUserDefaultsSetting *setting in self.settings)
    {
        [setting reset];
    }
    [NSUserDefaults.standardUserDefaults synchronize];
    [self.tableView reloadData];
}

#pragma mark - Table View Delegate & Data Source

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return (NSInteger)self.settings.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row
{
    return self.settings[(NSUInteger)row];
}

@end
