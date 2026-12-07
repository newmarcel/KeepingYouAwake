#import <KYAStatusItemUI/KYALidClosedMenu.h>
#import "KYAStatusItemUILocalizedStrings.h"

@implementation KYALidClosedMenu
{
    NSMenuItem *_status;
    NSMenuItem *_releaseWarning;
    NSMenuItem *_reinstall;
    NSMenuItem *_separator;
    SEL _openSettingsAction;
    NSError *_activationError;
    BOOL _releaseUnconfirmed;
}

- (instancetype)initWithMenu:(NSMenu *)menu target:(id)target
          openSettingsAction:(SEL)openSettingsAction reinstallAction:(SEL)reinstallAction
{
    self = [super init];
    if(self)
    {
        _openSettingsAction = openSettingsAction;
        _releaseWarning = [menu insertItemWithTitle:@"" action:nil keyEquivalent:@"" atIndex:0];
        _status = [menu insertItemWithTitle:@"" action:nil keyEquivalent:@"" atIndex:1];
        _status.target = target;
        _reinstall = [menu insertItemWithTitle:KYA_L10N_LID_CLOSED_REINSTALL_ELLIPSIS action:reinstallAction keyEquivalent:@"" atIndex:2];
        _reinstall.target = target;
        _separator = NSMenuItem.separatorItem;
        [menu insertItem:_separator atIndex:3];
        [self updateItems];
    }
    return self;
}

- (void)setProtection:(KYALidClosedProtection)protection
{
    _protection = protection;
    if(protection == KYALidClosedProtectionActive) { _activationError = nil; }
    [self updateItems];
}

- (void)clearActivationError
{
    _activationError = nil;
    [self updateItems];
}

- (void)reportError:(NSError *)error
{
    if([error.domain isEqualToString:KYALidClosedErrorDomain] && error.code == KYALidClosedErrorReleaseFailed)
    {
        // A later acquisition does not confirm release of this lease.
        _releaseUnconfirmed = YES;
        _releaseWarning.title = error.localizedDescription;
        _releaseWarning.toolTip = error.localizedRecoverySuggestion;
    }
    else
    {
        _activationError = error;
    }
    [self updateItems];
}

/// Shows whether the activation keeps the Mac awake with the lid closed,
/// or why it does not.
- (void)updateItems
{
    BOOL off = (_protection == KYALidClosedProtectionOff);
    BOOL lidError = off && [_activationError.domain isEqualToString:KYALidClosedErrorDomain];
    _status.action = (lidError && _activationError.code == KYALidClosedErrorRequiresApproval) ? _openSettingsAction : NULL;
    _status.toolTip = off ? _activationError.localizedRecoverySuggestion : nil;
    switch(_protection)
    {
        case KYALidClosedProtectionPending: _status.title = KYA_L10N_LID_CLOSED_PENDING; break;
        case KYALidClosedProtectionActive: _status.title = KYA_L10N_LID_CLOSED_ACTIVE; break;
        case KYALidClosedProtectionOff: _status.title = _activationError.localizedDescription ?: @""; break;
    }
    _status.hidden = off && _activationError == nil;
    _releaseWarning.hidden = !off || !_releaseUnconfirmed;
    // Only an approved service that could not be reached may need reinstalling.
    _reinstall.hidden = !(lidError && _activationError.code == KYALidClosedErrorAcquireFailed);
    _separator.hidden = _status.hidden && _releaseWarning.hidden;
}

@end
