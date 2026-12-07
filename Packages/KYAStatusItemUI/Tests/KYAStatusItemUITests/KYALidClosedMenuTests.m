#import <XCTest/XCTest.h>
#import <KYAStatusItemUI/KYALidClosedMenu.h>

@interface KYALidClosedMenuTests : XCTestCase
@end

@implementation KYALidClosedMenuTests

- (void)openSettings:(id)sender { XCTFail(@"Inspecting the menu must not open settings."); }
- (void)reinstall:(id)sender { XCTFail(@"Inspecting the menu must not reinstall the service."); }

- (NSMenuItem *)visibleAction:(SEL)action inMenu:(NSMenu *)menu
{
    for(NSMenuItem *item in menu.itemArray)
    {
        if(!item.hidden && item.action == action) { return item; }
    }
    return nil;
}

- (void)checkRecoveryActionForError:(KYALidClosedError)code releaseFirst:(BOOL)releaseFirst
{
    // AppKit uses NSApp to validate menu actions, even in a hostless test.
    [NSApplication sharedApplication];
    NSMenu *menu = [NSMenu new];
    id target = self;
    SEL settings = @selector(openSettings:);
    SEL reinstall = @selector(reinstall:);
    KYALidClosedMenu *section = [[KYALidClosedMenu alloc] initWithMenu:menu target:target openSettingsAction:settings reinstallAction:reinstall];
    NSError *release = [NSError errorWithDomain:KYALidClosedErrorDomain code:KYALidClosedErrorReleaseFailed userInfo:@{
        NSLocalizedDescriptionKey: @"Release unconfirmed", NSLocalizedRecoverySuggestionErrorKey: @"Check sleep before closing the lid"
    }];
    NSError *activation = [NSError errorWithDomain:KYALidClosedErrorDomain code:code userInfo:@{
        NSLocalizedDescriptionKey: @"Activation failed", NSLocalizedRecoverySuggestionErrorKey: @"Recover this activation"
    }];

    [section reportError:releaseFirst ? release : activation];
    [section reportError:releaseFirst ? activation : release];
    [menu update];

    NSMenuItem *warning = [menu itemWithTitle:release.localizedDescription];
    XCTAssertNotNil(warning);
    XCTAssertFalse(warning.hidden);
    XCTAssertEqual(warning.action, (SEL)NULL);
    XCTAssertEqualObjects(warning.toolTip, release.localizedRecoverySuggestion);
    NSMenuItem *status = [menu itemWithTitle:activation.localizedDescription];
    XCTAssertNotNil(status);
    XCTAssertFalse(status.hidden);
    XCTAssertEqualObjects(status.toolTip, activation.localizedRecoverySuggestion);
    NSMenuItem *action = [self visibleAction:code == KYALidClosedErrorRequiresApproval ? settings : reinstall inMenu:menu];
    XCTAssertEqualObjects(action.target, target);
    XCTAssertTrue(action.enabled);
    XCTAssertNil([self visibleAction:code == KYALidClosedErrorRequiresApproval ? reinstall : settings inMenu:menu]);

    section.protection = KYALidClosedProtectionActive;
    section.protection = KYALidClosedProtectionOff;
    XCTAssertFalse(warning.hidden);
    XCTAssertTrue(status.hidden);
    XCTAssertNil([self visibleAction:reinstall inMenu:menu]);
}

- (void)testApprovalActionCoexistsWithEarlierReleaseFailure
{
    [self checkRecoveryActionForError:KYALidClosedErrorRequiresApproval releaseFirst:YES];
}

- (void)testApprovalActionCoexistsWithLaterReleaseFailure
{
    [self checkRecoveryActionForError:KYALidClosedErrorRequiresApproval releaseFirst:NO];
}

- (void)testReinstallActionCoexistsWithEarlierReleaseFailure
{
    [self checkRecoveryActionForError:KYALidClosedErrorAcquireFailed releaseFirst:YES];
}

- (void)testReinstallActionCoexistsWithLaterReleaseFailure
{
    [self checkRecoveryActionForError:KYALidClosedErrorAcquireFailed releaseFirst:NO];
}

@end
