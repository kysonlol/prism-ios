#pragma once

#import <UIKit/UIKit.h>

struct ESPColor { float r, g, b; };

struct ESPConfig {
    BOOL enabled = NO;
    BOOL showBoxes = NO;
    BOOL showSkeleton = NO;
    BOOL showHighlightChams = NO;
    BOOL showBrackets = NO;
    BOOL showHealth = NO;
    BOOL showName = NO;
    BOOL showDistance = NO;
    BOOL showTracers = NO;
    BOOL showViewDir = NO;
    BOOL teamColors = YES;
    BOOL showBox3D = NO;
    BOOL showPartBoxes = NO;
    BOOL showPartBoxBorder = NO;
    BOOL showBulletTracers = NO;
    BOOL showObjectESP = NO;
    BOOL performanceMode = NO;
    BOOL ignoreTeam = NO;
    float updateInterval = 1.f / 60.f;
    float enemyR = 1.f, enemyG = 84.f / 255.f, enemyB = 112.f / 255.f;
    float allyR = 47.f / 255.f, allyG = 214.f / 255.f, allyB = 122.f / 255.f;
    ESPColor boxColor = {165.f / 255.f, 180.f / 255.f, 252.f / 255.f};
    ESPColor tracerColor = {165.f / 255.f, 180.f / 255.f, 252.f / 255.f};
    ESPColor skeletonColor = {1.f, 1.f, 1.f};
    ESPColor chamsColor = {165.f / 255.f, 180.f / 255.f, 252.f / 255.f};
    ESPColor nameColor = {240.f / 255.f, 241.f / 255.f, 1.f};
    ESPColor healthColor = {47.f / 255.f, 214.f / 255.f, 122.f / 255.f};
    ESPColor distanceColor = {204.f / 255.f, 204.f / 255.f, 1.f};
    float viewDirLength = 6.f;
    float maxDistance = 1000.f, minDistance = 0.f;
    float tracerLifetime = 4.f;
    float lineWidth = 1.5f;
    float nameSize = 11.f, distanceSize = 10.f;
    float labelOpacity = 0.95f, tracerOpacity = 0.4f;
    float chamsOpacity = 0.35f;
    float nameOffset = 0.f, distanceOffset = 13.f;
    float healthScale = 1.f;
    int tracerPosition = 0;
    float healthOffset = 0.f, nameOffsetX = 0.f, distanceOffsetX = 0.f;
};

typedef void (^ESPRendererLogHandler)(NSString *message, NSString *level);
typedef void (^ESPRendererStateHandler)(ESPConfig config);

@interface ESPRenderer : NSObject
@property (nonatomic, assign) ESPConfig config;
@property (nonatomic, copy) ESPRendererLogHandler logHandler;
@property (nonatomic, copy) ESPRendererStateHandler stateHandler;
@property (atomic, readonly, getter=isRunning) BOOL running;
@property (atomic, readonly, getter=isAvailable) BOOL available;
@property (atomic, readonly) BOOL hasPlayerHighlights;

+ (instancetype)sharedRenderer;
- (void)attachToView:(UIView *)view resourceBundle:(NSBundle *)bundle;
- (void)detach;
- (void)reset;
- (void)stop;
- (void)disable;
- (void)setAttached:(BOOL)attached;
- (void)setHighlightedPlayerIDs:(NSSet<NSNumber *> *)userIDs dataModel:(uint64_t)dataModel placeID:(uint64_t)placeID jobID:(NSString *)jobID;
- (void)recordBulletHitFrom:(float[3])origin to:(float[3])target;
@end
