#import "../dispatch/PrismDispatcher.h"
#import "../esp/esprenderer.h"
#import "../aimbot/aimbot.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#include "../memory/memory.h"
#include <simd/simd.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <optional>
#include <unordered_map>
#include <unordered_set>

namespace {
    using PAAddress = memory::Address;
    using PAVector = simd_float3;
    char playerActionsControllerKey;
    enum class PAIdentity { Matching, Changed, Unavailable };

    struct PAFrame {
        float rotation[9];
        float position[3];
    };
    static_assert(sizeof(PAFrame) == 48);
    static_assert(offsets::Primitive::Position - offsets::Primitive::CFrame == offsetof(PAFrame, position));

    struct PAPlayer {
        PAAddress address = 0, character = 0, root = 0, primitive = 0;
    };

    PAVector paVector(const float *values) { return {values[0], values[1], values[2]}; }
    void paStore(float *values, PAVector vector) { values[0] = vector.x; values[1] = vector.y; values[2] = vector.z; }

    bool paFinite(const float *values, std::size_t count, float limit = 10000000.f) {
        for (std::size_t index = 0; index < count; ++index)
            if (!std::isfinite(values[index]) || std::abs(values[index]) > limit) return false;
        return true;
    }

    bool paReadFrame(PAAddress address, PAAddress offset, PAFrame& frame) {
        if (!memory::read(address, offset, frame) || !paFinite(frame.position, 3) || !paFinite(frame.rotation, 9, 1.1f)) return false;
        for (int row = 0; row < 3; ++row) {
            const PAVector axis = paVector(frame.rotation + row * 3);
            if (std::abs(simd_length_squared(axis) - 1.f) > 0.15f) return false;
            for (int other = row + 1; other < 3; ++other)
                if (std::abs(simd_dot(axis, paVector(frame.rotation + other * 3))) > 0.15f) return false;
        }
        return true;
    }

    bool paClass(PAAddress instance, const char *expected) {
        std::string name;
        return memory::className(instance, name) && name == expected;
    }

    bool paPartClass(const std::string& name) {
        for (const char *type : {"BasePart", "Part", "MeshPart", "TrussPart", "WedgePart", "CornerWedgePart",
             "SpawnLocation", "Seat", "VehicleSeat", "UnionOperation", "NegateOperation", "PartOperation"})
            if (name == type) return true;
        return false;
    }

    PAAddress paRootPart(PAAddress character) {
        PAAddress root = memory::findChild(character, "HumanoidRootPart");
        if (!root) root = memory::primaryPart(character);
        std::string name;
        return memory::isDescendant(root, character) && memory::className(root, name) && paPartClass(name) ? root : 0;
    }

    NSArray<NSString *> *paIdentifiers(NSSet<NSNumber *> *identifiers) {
        NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:identifiers.count];
        for (NSNumber *identifier in [identifiers.allObjects sortedArrayUsingSelector:@selector(compare:)])
            [result addObject:identifier.stringValue];
        return result;
    }

    NSString *instanceName(memory::Address instance) {
        std::string name;
        if (!memory::instanceName(instance, name)) return nil;
        return [[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSUTF8StringEncoding];
    }

    NSCache<NSNumber *, NSString *> *avatarURLs() {
        static NSCache<NSNumber *, NSString *> *cache;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            cache = [NSCache new];
            cache.countLimit = 1024;
        });
        return cache;
    }

    void fetchAvatars(NSArray<NSNumber *> *userIDs) {
        static NSMutableSet<NSNumber *> *pending;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ pending = [NSMutableSet set]; });
        NSMutableArray<NSNumber *> *missing = [NSMutableArray array];
        for (NSNumber *userID in userIDs) {
            if ([avatarURLs() objectForKey:userID] || [pending containsObject:userID]) continue;
            [pending addObject:userID];
            [missing addObject:userID];
        }

        for (NSUInteger start = 0; start < missing.count; start += 100) {
            NSArray<NSNumber *> *batch = [missing subarrayWithRange:NSMakeRange(start, MIN((NSUInteger)100, missing.count - start))];
            NSMutableArray<NSString *> *identifiers = [NSMutableArray arrayWithCapacity:batch.count];
            for (NSNumber *userID in batch) [identifiers addObject:userID.stringValue];
            NSString *endpoint = [NSString stringWithFormat:
                @"https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=%@&size=48x48&format=Png&isCircular=false",
                [identifiers componentsJoinedByString:@","]];
            NSURL *url = [NSURL URLWithString:endpoint];
            if (!url) {
                [pending minusSet:[NSSet setWithArray:batch]];
                continue;
            }
            NSURLRequest *request = [NSURLRequest requestWithURL:url
                                                   cachePolicy:NSURLRequestUseProtocolCachePolicy
                                               timeoutInterval:6.0];
            [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSArray *entries = nil;
                NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
                if (data && !error && status >= 200 && status < 300) {
                    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if ([json isKindOfClass:NSDictionary.class] && [json[@"data"] isKindOfClass:NSArray.class]) entries = json[@"data"];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [pending minusSet:[NSSet setWithArray:batch]];
                    for (id entry in entries) {
                        if (![entry isKindOfClass:NSDictionary.class]) continue;
                        NSNumber *userID = [entry[@"targetId"] isKindOfClass:NSNumber.class] ? entry[@"targetId"] : nil;
                        NSString *imageURL = [entry[@"imageUrl"] isKindOfClass:NSString.class] ? entry[@"imageUrl"] : nil;
                        if (userID && [batch containsObject:userID] && imageURL.length > 0) {
                            [avatarURLs() setObject:imageURL forKey:userID];
                        }
                    }
                });
            }] resume];
        }
    }
}

@class PrismPlayerActionsController;
@interface PrismPlayerCameraTick : NSObject
@property (nonatomic, weak) PrismPlayerActionsController *controller;
- (void)tick:(CADisplayLink *)link;
@end

@interface PrismPlayerActionsController : NSObject
@property (nonatomic, weak) PrismDispatcher *dispatcher;
- (NSDictionary *)state;
- (BOOL)refresh;
- (void)synchronizeDataModel:(PAAddress)model playersService:(PAAddress)service localPlayer:(PAAddress)localPlayer
                   addresses:(const std::vector<PAAddress>&)addresses placeID:(std::uint64_t)placeID jobID:(const std::string&)jobID;
- (void)handleAction:(NSString *)action value:(NSDictionary *)value completion:(PrismDispatchCompletion)completion;
- (void)reset;
- (BOOL)clearSelections;
- (PAIdentity)gameIdentity;
- (BOOL)gameMatches;
- (BOOL)readRootForPlayer:(std::int64_t)userID frame:(PAFrame *)frame;
- (void)teleportToPlayer:(std::int64_t)userID completion:(PrismDispatchCompletion)completion;
- (NSString *)updateCamera;
- (void)frameCamera:(CADisplayLink *)link;
- (BOOL)releaseCamera;
- (BOOL)updateScheduling;
- (void)publishStateWithError:(NSString *)error;
@end

@implementation PrismPlayerActionsController {
    PAAddress _model, _service, _workspace, _localPlayer;
    std::int64_t _localUserID;
    std::uint64_t _placeID, _revision;
    std::string _jobID;
    NSString *_sessionID;
    NSMutableSet<NSNumber *> *_highlighted, *_spectated;
    std::unordered_map<std::int64_t, PAPlayer> _players;
    CADisplayLink *_cameraLink;
    BOOL _suspended, _cameraActive;
    PAAddress _camera, _humanoid, _offsetCharacter;
    std::optional<std::array<float, 3>> _originalOffset, _followFocus;
    NSTimeInterval _followSample;

}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _highlighted = [NSMutableSet set];
    _spectated = [NSMutableSet set];
    _suspended = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(willResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(willResignActive:) name:UISceneWillDeactivateNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive:) name:UISceneDidActivateNotification object:nil];
    return self;
}

- (NSDictionary *)state {
    return @{ @"sessionId": _sessionID ?: @"", @"revision": @(_revision),
              @"highlightedUserIds": paIdentifiers(_highlighted), @"spectatedUserIds": paIdentifiers(_spectated),
              @"cameraActive": @(_cameraActive) };
}

- (void)publishStateWithError:(NSString *)error {
    if (!_sessionID) return;
    ++_revision;
    NSMutableDictionary *state = [[self state] mutableCopy];
    if (error.length) state[@"error"] = error;
    [self.dispatcher publishEvent:@"onPlayerActionsState" payload:state];
}

- (PAIdentity)gameIdentity {
    const PAAddress model = memory::dataModel();
    if (!model) return PAIdentity::Unavailable;
    if (model != _model) return PAIdentity::Changed;
    std::uint64_t placeID = 0;
    std::int64_t userID = 0;
    PAAddress parent = 0, localPlayer = 0, workspace = 0;
    std::string jobID;
    if (!memory::read(model, offsets::DataModel::PlaceId, placeID) ||
        !memory::readString(memory::addOffset(model, offsets::DataModel::JobId), jobID, 36) ||
        !memory::read(model, offsets::DataModel::Workspace, workspace) ||
        !memory::read(_service, offsets::Instance::Parent, parent) ||
        !memory::read(_service, offsets::Players::LocalPlayer, localPlayer) ||
        !memory::read(_localPlayer, offsets::Player::UserId, userID)) return PAIdentity::Unavailable;
    return placeID == _placeID && placeID != 0 && jobID == _jobID && parent == _model &&
        workspace == _workspace && localPlayer == _localPlayer && userID == _localUserID ? PAIdentity::Matching : PAIdentity::Changed;
}

- (BOOL)gameMatches { return [self gameIdentity] == PAIdentity::Matching; }

- (void)synchronizeDataModel:(PAAddress)model playersService:(PAAddress)service localPlayer:(PAAddress)localPlayer
                   addresses:(const std::vector<PAAddress>&)addresses placeID:(std::uint64_t)placeID jobID:(const std::string&)jobID {
    PAAddress workspace = 0;
    std::int64_t localUserID = 0;
    if (!memory::read(model, offsets::DataModel::Workspace, workspace) ||
        !memory::read(localPlayer, offsets::Player::UserId, localUserID)) return;
    if (model != _model || service != _service || localPlayer != _localPlayer || workspace != _workspace ||
        localUserID != _localUserID || placeID != _placeID || jobID != _jobID || !_sessionID) {
        [self reset];
        _model = model; _service = service; _localPlayer = localPlayer;
        _workspace = workspace;
        _placeID = placeID; _jobID = jobID;
        _sessionID = NSUUID.UUID.UUIDString;
        _revision = 0;
        _localUserID = localUserID;
    }
    std::unordered_map<std::int64_t, PAPlayer> players;
    for (PAAddress address : addresses) {
        std::int64_t userID = 0;
        if (!paClass(address, "Player") || !memory::read(address, offsets::Player::UserId, userID) || userID <= 0) continue;
        const auto existing = _players.find(userID);
        players[userID] = existing != _players.end() && existing->second.address == address ? existing->second : PAPlayer{address};
    }
    _players.swap(players);
    BOOL changed = NO;
    for (NSMutableSet<NSNumber *> *selection in @[_highlighted, _spectated]) {
        for (NSNumber *userID in selection.allObjects) {
            if (_players.count(userID.longLongValue)) continue;
            [selection removeObject:userID];
            changed = YES;
        }
    }
    if (_highlighted.count && !ESPRenderer.sharedRenderer.hasPlayerHighlights) {
        [_highlighted removeAllObjects];
        changed = YES;
    }
    if (changed) {
        [ESPRenderer.sharedRenderer setHighlightedPlayerIDs:_highlighted dataModel:_model placeID:_placeID
                                                     jobID:[NSString stringWithUTF8String:_jobID.c_str()]];
        [self updateScheduling];
        [self publishStateWithError:nil];
    }
}

- (BOOL)refresh {
    const PAAddress model = memory::dataModel();
    std::uint64_t placeID = 0;
    std::string jobID;
    if (!model) { [self releaseCamera]; return NO; }
    if (!memory::read(model, offsets::DataModel::PlaceId, placeID) ||
        !memory::readString(memory::addOffset(model, offsets::DataModel::JobId), jobID, 36)) {
        [self releaseCamera];
        return NO;
    }
    if (!placeID) { [self reset]; return NO; }
    PAAddress service = _model == model ? _service : 0;
    if (!service || memory::resolve(service, {offsets::Instance::Parent}) != model) service = memory::findChild(model, "Players");
    const PAAddress localPlayer = memory::localPlayer(service);
    std::vector<PAAddress> addresses;
    if (!service || !localPlayer || !paClass(localPlayer, "Player") ||
        memory::resolve(localPlayer, {offsets::Instance::Parent}) != service || !memory::children(service, addresses, 256)) {
        [self releaseCamera];
        return NO;
    }
    [self synchronizeDataModel:model playersService:service localPlayer:localPlayer addresses:addresses placeID:placeID jobID:jobID];
    return [self gameMatches];
}

- (BOOL)readRootForPlayer:(std::int64_t)userID frame:(PAFrame *)frame {
    if (!frame) return NO;
    const auto found = _players.find(userID);
    if (found == _players.end()) return NO;
    PAPlayer &player = found->second;
    std::int64_t currentID = 0;
    if (memory::resolve(player.address, {offsets::Instance::Parent}) != _service ||
        !memory::read(player.address, offsets::Player::UserId, currentID) || currentID != userID) return NO;
    const PAAddress character = memory::character(player.address);
    if (!memory::isDescendant(character, _workspace)) return NO;
    if (character != player.character || memory::resolve(player.root, {offsets::Instance::Parent}) != character ||
        memory::primitive(player.root) != player.primitive) {
        player.character = character;
        player.root = paRootPart(character);
        player.primitive = memory::primitive(player.root);
    }
    return player.root && paReadFrame(player.primitive, offsets::Primitive::CFrame, *frame);
}

- (void)teleportToPlayer:(std::int64_t)userID completion:(PrismDispatchCompletion)completion {
    if (_suspended || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        completion(nil, @"Roblox is not active");
        return;
    }
    if (userID == _localUserID) { completion(nil, @"This is your player"); return; }
    PAFrame localFrame{}, targetFrame{};
    if (![self readRootForPlayer:_localUserID frame:&localFrame]) {
        completion(nil, @"Your character's root part is not available");
        return;
    }
    if (![self readRootForPlayer:userID frame:&targetFrame]) {
        completion(nil, @"The selected player's root part is not available");
        return;
    }
    const PAPlayer local = _players.at(_localUserID), target = _players.at(userID);

    if (![instanceName(local.root) isEqualToString:@"HumanoidRootPart"] ||
        ![instanceName(target.root) isEqualToString:@"HumanoidRootPart"]) {
        completion(nil, @"Both characters need a HumanoidRootPart to teleport");
        return;
    }
    bool anchored = false;
    if (!memory::PrimitiveFlags<std::uint8_t>(local.primitive).read(offsets::PrimitiveFlags::Anchored, anchored)) {
        completion(nil, @"Could not read your character's physics state");
        return;
    }
    if (anchored) { completion(nil, @"Your character is anchored and cannot be teleported"); return; }
    targetFrame.position[1] += 3.f;
    if (!paFinite(targetFrame.position, 3)) { completion(nil, @"The teleport destination is invalid"); return; }

    if (![self gameMatches] || memory::character(local.address) != local.character ||
        memory::character(target.address) != target.character ||
        memory::resolve(local.root, {offsets::Instance::Parent}) != local.character ||
        memory::resolve(target.root, {offsets::Instance::Parent}) != target.character ||
        memory::primitive(local.root) != local.primitive || memory::primitive(target.root) != target.primitive) {
        completion(nil, @"The game or selected character changed during teleport");
        return;
    }


    struct RootState {
        PAFrame frame;
        float linearVelocity[3];
        float angularVelocity[3];
    };
    static_assert(sizeof(RootState) == 72);
    static_assert(offsets::Primitive::LinearVelocity - offsets::Primitive::CFrame == offsetof(RootState, linearVelocity));
    static_assert(offsets::Primitive::AngularVelocity - offsets::Primitive::CFrame == offsetof(RootState, angularVelocity));
    const RootState destination{targetFrame, {}, {}};
    if (!memory::Primitive(local.primitive).write(offsets::Primitive::CFrame, destination)) {
        completion(nil, @"Could not write your character's teleport destination");
        return;
    }
    completion([self state], nil);
}

- (BOOL)releaseCamera {
    BOOL success = YES;
    if (_originalOffset) {
        const PAIdentity identity = [self gameIdentity];
        if (identity == PAIdentity::Unavailable) success = NO;
        else if (identity == PAIdentity::Matching) {
            [AimbotRenderer.sharedRenderer setCameraControlSuspended:YES];
            PAAddress character = 0, parent = 0;
            std::string name;
            if (!memory::read(_localPlayer, offsets::Player::ModelInstance, character)) success = NO;
            else if (character == _offsetCharacter) {
                if (!memory::read(_humanoid, offsets::Instance::Parent, parent) || !memory::className(_humanoid, name)) success = NO;
                else if (parent == _offsetCharacter && name == "Humanoid" &&
                    (![self gameMatches] || !memory::Humanoid(_humanoid).write(offsets::Humanoid::CameraOffset, *_originalOffset))) success = NO;
            }
        }
        const PAIdentity current = [self gameIdentity];
        if (current == PAIdentity::Changed) success = YES;
        else if (current == PAIdentity::Unavailable) success = NO;

        if (success) {
            _originalOffset.reset();
            _camera = _humanoid = _offsetCharacter = 0;
        }
    }
    _followFocus.reset();
    _followSample = 0;
    [AimbotRenderer.sharedRenderer setCameraControlSuspended:NO];
    if (_cameraActive) {
        _cameraActive = NO;
        [self publishStateWithError:success ? nil : @"Camera restoration is pending and will retry when memory is available"];
    }
    return success;
}

- (NSString *)updateCamera {
    if (_suspended || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        !_spectated.count || ![self gameMatches]) { [self releaseCamera]; return nil; }
    std::vector<PAVector> positions;
    for (NSNumber *userID in _spectated) {
        PAFrame frame{};
        if ([self readRootForPlayer:userID.longLongValue frame:&frame]) positions.push_back(paVector(frame.position));
    }
    const PAAddress camera = memory::currentCamera();
    if (positions.empty() || !camera) { [self releaseCamera]; return nil; }
    if (!memory::isDescendant(camera, _model) || !paClass(camera, "Camera")) return @"The current camera is invalid";
    PAFrame localFrame{};
    if (![self readRootForPlayer:_localUserID frame:&localFrame]) { [self releaseCamera]; return nil; }
    const PAAddress localCharacter = _players.at(_localUserID).character;
    PAAddress humanoid = _humanoid;
    if (memory::resolve(humanoid, {offsets::Instance::Parent}) != localCharacter || !paClass(humanoid, "Humanoid"))
        humanoid = memory::findChild(localCharacter, "Humanoid");
    if (!humanoid || !paClass(humanoid, "Humanoid")) { [self releaseCamera]; return nil; }
    if (humanoid != _humanoid || localCharacter != _offsetCharacter || camera != _camera) {
        if (![self releaseCamera]) return @"Could not restore the previous camera offset";
    }
    if (!_originalOffset) {
        std::array<float, 3> offset{};
        if (!memory::Humanoid(humanoid).read(offsets::Humanoid::CameraOffset, offset) || !paFinite(offset.data(), 3))
            return @"Could not read the local camera offset";
        _camera = camera; _humanoid = humanoid; _offsetCharacter = localCharacter; _originalOffset = offset;
    }
    [AimbotRenderer.sharedRenderer setCameraControlSuspended:YES];
    PAVector minimum = positions.front(), maximum = positions.front();
    for (PAVector position : positions) { minimum = simd_min(minimum, position); maximum = simd_max(maximum, position); }
    const PAVector center = (minimum + maximum) * 0.5f;
    const NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    PAVector focus = center;
    if (_followFocus && simd_length(center - paVector(_followFocus->data())) < 64.f) {
        const float alpha = 1.f - std::exp(-24.f * std::clamp((float)(now - _followSample), 0.001f, 0.1f));
        focus = paVector(_followFocus->data()) + (center - paVector(_followFocus->data())) * alpha;
    }

    if (![self readRootForPlayer:_localUserID frame:&localFrame] ||
        memory::character(_localPlayer) != _offsetCharacter || memory::resolve(_humanoid, {offsets::Instance::Parent}) != _offsetCharacter) {
        [self releaseCamera];
        return nil;
    }
    const PAVector worldOffset = focus - paVector(localFrame.position);
    const float *m = localFrame.rotation;
    const PAVector localOffset = {m[0]*worldOffset.x+m[3]*worldOffset.y+m[6]*worldOffset.z,
        m[1]*worldOffset.x+m[4]*worldOffset.y+m[7]*worldOffset.z, m[2]*worldOffset.x+m[5]*worldOffset.y+m[8]*worldOffset.z};
    std::array<float, 3> offset{};
    paStore(offset.data(), localOffset);
    if (!paFinite(offset.data(), 3) || !paClass(_humanoid, "Humanoid") || ![self gameMatches] || memory::currentCamera() != camera ||
        !memory::Humanoid(_humanoid).write(offsets::Humanoid::CameraOffset, offset)) return @"Could not update the camera offset";
    paStore(offset.data(), focus);
    _followFocus = offset;
    _followSample = now;
    if (!_cameraActive) { _cameraActive = YES; [self publishStateWithError:nil]; }
    return nil;
}

- (void)frameCamera:(CADisplayLink *)link {
    @autoreleasepool {
        NSString *error = nil;
        try {
            @try { error = [self updateCamera]; }
            @catch (NSException *exception) { error = @"Spectate stopped after a native update failure"; }
        } catch (...) { error = @"Spectate stopped after a native update failure"; }
        if (error) {
            [_spectated removeAllObjects];
            [self updateScheduling];
            [self publishStateWithError:error];
        }
    }
}

- (BOOL)updateScheduling {
    const UIWindow *window = self.dispatcher.webView.window;
    const BOOL active = !_suspended && UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        (!window.windowScene || window.windowScene.activationState == UISceneActivationStateForegroundActive);
    if (!_spectated.count || !active || !_sessionID) {
        [_cameraLink invalidate];
        _cameraLink = nil;
        return [self releaseCamera];
    }
    if (_cameraLink) return YES;
    PrismPlayerCameraTick *ticker = [PrismPlayerCameraTick new];
    ticker.controller = self;
    _cameraLink = [CADisplayLink displayLinkWithTarget:ticker selector:@selector(tick:)];
    const NSInteger screenRate = window.screen.maximumFramesPerSecond;
    _cameraLink.preferredFrameRateRange = CAFrameRateRangeMake(30, 120, screenRate > 0 ? MAX(30, MIN(screenRate, 120)) : 120);
    [_cameraLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    return YES;
}

- (BOOL)clearSelections {
    [_highlighted removeAllObjects];
    [_spectated removeAllObjects];
    [ESPRenderer.sharedRenderer setHighlightedPlayerIDs:[NSSet set] dataModel:0 placeID:0 jobID:@""];
    const BOOL restored = [self updateScheduling];
    [self publishStateWithError:nil];
    return restored;
}

- (void)reset {
    const BOOL restored = [self clearSelections];
    _sessionID = nil;
    if (restored) {
        _model = _service = _workspace = _localPlayer = 0;
        _localUserID = 0; _placeID = 0; _jobID.clear();
        _players.clear();
    }
}

- (void)handleAction:(NSString *)action value:(NSDictionary *)value completion:(PrismDispatchCompletion)completion {
    if (![self refresh]) { completion(nil, @"Game data is not available. Refresh the player list"); return; }
    if (![value[@"sessionId"] isEqual:_sessionID]) { completion(nil, @"The game changed. Refresh the player list"); return; }
    if ([action isEqual:@"resetPlayerActions"]) {
        const BOOL restored = [self clearSelections];
        completion(restored ? [self state] : nil, restored ? nil : @"Player state cleanup is pending and will retry when memory is available");
        return;
    }
    const std::int64_t userID = std::strtoll([value[@"userId"] UTF8String], nullptr, 10);
    if (!_players.count(userID)) { completion(nil, @"The selected player is no longer in this server"); return; }
    if ([action isEqual:@"teleportToPlayer"]) {
        [self teleportToPlayer:userID completion:completion];
        return;
    }
    const BOOL highlight = [action isEqual:@"setPlayerHighlight"];
    const BOOL enabled = [value[@"enabled"] boolValue];
    if (highlight && enabled && !ESPRenderer.sharedRenderer.available) { completion(nil, @"The ESP renderer is not available"); return; }
    NSMutableSet<NSNumber *> *selection = highlight ? _highlighted : _spectated;
    if (enabled) [selection addObject:@(userID)];
    else [selection removeObject:@(userID)];
    if (!highlight) { _followFocus.reset(); _followSample = 0; }
    if (highlight) {
        [ESPRenderer.sharedRenderer setHighlightedPlayerIDs:_highlighted dataModel:_model placeID:_placeID
                                                     jobID:[NSString stringWithUTF8String:_jobID.c_str()]];
    }
    const BOOL scheduled = [self updateScheduling];
    NSString *error = !highlight && !scheduled ? @"Camera restoration is pending and will retry when memory is available" :
        !highlight && enabled ? [self updateCamera] : nil;
    if (error) {
        [selection removeObject:@(userID)];
        if (!highlight) { _followFocus.reset(); _followSample = 0; }
        [self updateScheduling];
    }
    [self publishStateWithError:nil];
    completion(error ? nil : [self state], error);
}

- (void)willResignActive:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIScene.class] && notification.object != self.dispatcher.webView.window.windowScene) return;
    _suspended = YES;
    [self updateScheduling];
}

- (void)didBecomeActive:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIScene.class] && notification.object != self.dispatcher.webView.window.windowScene) return;
    _suspended = NO;
    [self refresh];
    [self updateScheduling];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_cameraLink invalidate];
}

@end

@implementation PrismPlayerCameraTick
- (void)tick:(CADisplayLink *)link {
    PrismPlayerActionsController *controller = self.controller;
    if (controller) [controller frameCamera:link];
    else [link invalidate];
}
@end

namespace {
    PrismPlayerActionsController *playerActionsController(PrismDispatcher *dispatcher) {
        PrismPlayerActionsController *controller = objc_getAssociatedObject(dispatcher, &playerActionsControllerKey);
        if (!controller) {
            controller = [PrismPlayerActionsController new];
            controller.dispatcher = dispatcher;
            objc_setAssociatedObject(dispatcher, &playerActionsControllerKey, controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return controller;
    }
}

@implementation PrismDispatcher (PlayerList)

- (void)handlePlayerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion {
    [playerActionsController(self) handleAction:action value:value completion:completion];
}

- (void)refreshPlayerActions {
    PrismPlayerActionsController *controller = objc_getAssociatedObject(self, &playerActionsControllerKey);
    if (!controller) return;
    try {
        @try { [controller refresh]; [controller updateScheduling]; }
        @catch (NSException *exception) { [controller reset]; }
    } catch (...) { [controller reset]; }
}

- (void)resetPlayerActions {
    [objc_getAssociatedObject(self, &playerActionsControllerKey) reset];
}

- (void)getPlayerListWithCompletion:(PrismDispatchCompletion)completion {
    const memory::Address dataModel = memory::dataModel();
    if (dataModel == 0) {
        [objc_getAssociatedObject(self, &playerActionsControllerKey) releaseCamera];
        completion(nil, @"DataModel is not available");
        return;
    }
    std::uint64_t placeId = 0;
    if (!memory::read(dataModel, offsets::DataModel::PlaceId, placeId)) {
        completion(nil, @"Could not read Place ID");
        return;
    }
    if (placeId == 0) {
        [self resetPlayerActions];
        completion(nil, @"Not in a game");
        return;
    }

    const memory::Address service = memory::findChild(dataModel, "Players");
    if (service == 0) {
        completion(nil, @"Players service not found");
        return;
    }
    const memory::Address localPlayer = memory::localPlayer(service);
    std::vector<memory::Address> addresses;
    if (!memory::children(service, addresses, 256)) {
        completion(nil, @"Could not read player children");
        return;
    }
    std::string jobID;
    if (!memory::readString(memory::addOffset(dataModel, offsets::DataModel::JobId), jobID, 36)) {
        completion(nil, @"Could not read the server identity");
        return;
    }
    PrismPlayerActionsController *controller = playerActionsController(self);
    [controller synchronizeDataModel:dataModel playersService:service localPlayer:localPlayer addresses:addresses placeID:placeId jobID:jobID];

    NSMutableArray<NSDictionary *> *players = [NSMutableArray arrayWithCapacity:addresses.size()];
    NSMutableArray<NSNumber *> *userIDs = [NSMutableArray arrayWithCapacity:addresses.size()];
    BOOL hasTeams = NO;
    for (memory::Address address : addresses) {
        if (!paClass(address, "Player")) continue;
        const memory::Player player(address);
        NSString *username = instanceName(address);
        std::int64_t userId = 0;
        if (username.length == 0 || !player.read(offsets::Player::UserId, userId) || userId <= 0) continue;

        NSString *displayName = nil;
        std::string display;
        if (memory::readString(memory::addOffset(address, offsets::Player::DisplayName), display)) {
            displayName = [[NSString alloc] initWithBytes:display.data() length:display.size() encoding:NSUTF8StringEncoding];
        }
        if (displayName.length == 0) displayName = username;

        std::int32_t accountAge = 0;
        if (!player.read(offsets::Player::AccountAge, accountAge)) accountAge = 0;
        NSString *teamName = instanceName(memory::team(address));
        if (teamName.length > 0) hasTeams = YES;
        else teamName = @"No Team";

        NSMutableDictionary *info = [@{
            @"username": username,
            @"displayName": displayName,
            @"userId": [NSString stringWithFormat:@"%lld", static_cast<long long>(userId)],
            @"accountAge": @(accountAge),
            @"team": teamName,
            @"hasCharacter": @(memory::character(address) != 0),
            @"isLocal": @(address == localPlayer)
        } mutableCopy];
        NSString *avatarURL = [avatarURLs() objectForKey:@(userId)];
        if (avatarURL) info[@"avatarUrl"] = avatarURL;
        [players addObject:info];
        [userIDs addObject:@(userId)];
    }

    if (![controller gameMatches]) { completion(nil, @"The game changed while reading the player list"); return; }
    completion(@{@"players": players, @"hasTeams": @(hasTeams), @"actions": [controller state]}, nil);
    fetchAvatars(userIDs);
}

@end
