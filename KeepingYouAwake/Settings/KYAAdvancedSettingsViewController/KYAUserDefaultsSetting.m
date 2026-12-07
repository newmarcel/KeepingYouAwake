//
//  KYAUserDefaultsSetting.m
//  KeepingYouAwake
//
//  Created by Marcel Dierkes on 18.12.15.
//  Copyright © 2015 Marcel Dierkes. All rights reserved.
//

#import "KYAUserDefaultsSetting.h"
#import <KYACommon/KYACommon.h>

@interface KYAUserDefaultsSetting ()
@property (copy, nonatomic, readwrite) NSString *title;
@property (copy, nonatomic, readwrite) NSString *key;
/// Changes with every request, so an older enable confirmation is ignored.
@property (nonatomic) NSUInteger requestGeneration;
@end

@implementation KYAUserDefaultsSetting

- (instancetype)initWithTitle:(NSString *)title key:(NSString *)key
{
    NSParameterAssert(title);
    NSParameterAssert(key);
    
    self = [super init];
    if(self)
    {
        self.title = title;
        self.key = key;
    }
    return self;
}

#pragma mark - Value

- (BOOL)value
{
    return [NSUserDefaults.standardUserDefaults boolForKey:self.key];
}

- (void)setValue:(BOOL)value
{
    self.requestGeneration += 1;

    if(value == YES && self.enableHandler)
    {
        // Stays off until the handler confirms; the change notification
        // unticks the checkbox meanwhile.
        AutoWeak weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            Auto strongSelf = weakSelf;
            [strongSelf willChangeValueForKey:@"value"];
            [strongSelf didChangeValueForKey:@"value"];
        });
        NSUInteger generation = self.requestGeneration;
        self.enableHandler(^(BOOL enable) {
            Auto strongSelf = weakSelf;
            if(enable && strongSelf.requestGeneration == generation)
            {
                [strongSelf storeValue:YES];
            }
        });
        return;
    }

    [self storeValue:value];
}

- (void)storeValue:(BOOL)value
{
    [self willChangeValueForKey:@"value"];
    if(value == YES) {
        [NSUserDefaults.standardUserDefaults setBool:value forKey:self.key];
    }
    else
    {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:self.key];
    }
    [self didChangeValueForKey:@"value"];
    
    [NSUserDefaults.standardUserDefaults synchronize];
}

#pragma mark - Reset

- (void)reset
{
    self.requestGeneration += 1;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:self.key];
}

@end
