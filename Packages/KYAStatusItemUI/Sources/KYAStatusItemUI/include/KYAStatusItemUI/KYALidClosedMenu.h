#import <AppKit/AppKit.h>
#import <KYASleepWakeTimer/KYASleepWakeTimer.h>

NS_ASSUME_NONNULL_BEGIN

/// The status and recovery items at the top of the application's menu.
@interface KYALidClosedMenu : NSObject

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithMenu:(NSMenu *)menu target:(id)target
          openSettingsAction:(SEL)openSettingsAction reinstallAction:(SEL)reinstallAction;

@property (nonatomic) KYALidClosedProtection protection;
- (void)reportError:(NSError *)error;
- (void)clearActivationError;

@end

NS_ASSUME_NONNULL_END
