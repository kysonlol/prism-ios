#pragma once

#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, AB_TargetPart) {
    AB_TargetPartHead = 0,
    AB_TargetPartTorso,
    AB_TargetPartArms,
    AB_TargetPartLegs
};

typedef NS_ENUM(NSInteger, AB_AimType) {
    AB_AimTypeClosestToViewportCenter = 0,
    AB_AimTypeClosestToPlayer
};

struct AimbotConfig {
    BOOL enabled = NO;
    BOOL fovVisible = YES;
    BOOL wallCheck = NO;
    BOOL teamCheck = NO;
    BOOL predictionEnabled = NO;
    BOOL randomAimPart = NO;
    AB_TargetPart targetPart = AB_TargetPartHead;
    AB_AimType aimType = AB_AimTypeClosestToViewportCenter;
    float fovPixels = 120.f;
    float smoothness = 5.f;
    float predictionStrength = 1.f;
    float maxDistance = 500.f;
    NSInteger lockDelayMS = 0;
    float fovR = 61.f / 255.f, fovG = 125.f / 255.f, fovB = 252.f / 255.f;
};

typedef void (^AimbotRendererLogHandler)(NSString *message, NSString *level);
typedef void (^AimbotRendererStateHandler)(AimbotConfig config);

@interface AimbotRenderer : NSObject
@property (nonatomic, assign) AimbotConfig config;
@property (nonatomic, copy) AimbotRendererLogHandler logHandler;
@property (nonatomic, copy) AimbotRendererStateHandler stateHandler;
@property (atomic, readonly, getter=isRunning) BOOL running;
@property (atomic, readonly, getter=isAvailable) BOOL available;
+ (instancetype)sharedRenderer;
- (void)attachToView:(UIView *)view;
- (void)detach;
- (void)reset;
- (void)stop;
- (void)disable;
- (void)setAttached:(BOOL)attached;
- (void)setCameraControlSuspended:(BOOL)suspended;
@end

#ifdef __cplusplus
extern "C" BOOL AB_HasLockedTarget(void);
extern "C" uint64_t AB_LockedTargetID(void);
#endif
