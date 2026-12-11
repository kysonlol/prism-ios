#import "info.h"
#import "../dispatch/PrismDispatcher.h"
#import <UIKit/UIKit.h>

#include "../offsets/offsets.h"

void PrismRegisterInfoHandlers(PrismDispatcher *dispatcher) {
    [dispatcher registerHandlerForAction:@"getSystemInfo" handler:^(id value, PrismDispatchCompletion completion) {
        NSString *iosVersion = UIDevice.currentDevice.systemVersion;
        NSString *robloxVersion = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
        completion(@{
            @"macosVersion": iosVersion,
            @"architecture": [NSString stringWithUTF8String:offsets::architecture],
            @"robloxVersion": robloxVersion,
            @"expectedRobloxVersion": [NSString stringWithUTF8String:offsets::roblox_version],
            @"module": @"RobloxLib"
        }, nil);
    }];
}
