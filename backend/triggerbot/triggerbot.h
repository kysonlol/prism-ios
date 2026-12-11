#pragma once

#import <UIKit/UIKit.h>

@interface PrismTriggerbot : NSObject
@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, copy) void (^stateHandler)(BOOL enabled, NSString *error);
+ (instancetype)sharedController;
- (void)attachToView:(UIView *)view;
- (NSString *)setEnabled:(BOOL)enabled;
- (void)setPositionX:(CGFloat)x y:(CGFloat)y size:(CGFloat)size;
- (void)setFireMode:(NSString *)mode;
- (void)setCPS:(double)cps;
- (void)stop;
@end
