#import "../dispatch/PrismDispatcher.h"
#import <objc/runtime.h>
#include "../memory/memory.h"

#include <cmath>
#include <array>
#include <optional>
#include <unordered_map>

namespace {
    using LPAddress = memory::Address;
    char localPlayerControllerKey;

    struct CollisionSnapshot {
        LPAddress part;
        LPAddress player;
        LPAddress character;
        std::string className;
        bool canCollide;
        bool seen;
    };

    bool localPlayerPartClass(LPAddress instance, std::string& name) {
        if (!memory::className(instance, name)) return false;
        for (const char *type : {"BasePart", "Part", "MeshPart", "TrussPart", "WedgePart", "CornerWedgePart",
             "SpawnLocation", "Seat", "VehicleSeat", "UnionOperation", "NegateOperation", "PartOperation"}) {
            if (name == type) return true;
        }
        return false;
    }

    template <typename Object>
    std::optional<float> localPlayerReadFloat(const Object& object, LPAddress offset) {
        float value = 0;
        if (!object.read(offset, value) || !std::isfinite(value)) return std::nullopt;
        return value;
    }

    template <typename Object>
    void localPlayerWriteFloat(const Object& object, LPAddress offset, float value) {
        const auto current = localPlayerReadFloat(object, offset);
        if (current && *current != value) (void)object.write(offset, value);
    }
}

@interface PrismLocalPlayerController : NSObject
- (void)configureAction:(NSString *)action value:(id)value;
- (void)refresh;
- (void)reset;
- (void)stopTimer;
- (void)disableCharacterCollisions:(LPAddress)character player:(LPAddress)player budget:(std::size_t *)budget;
@end

namespace {
    char fullbrightControllerKey;
    struct FullbrightField { LPAddress offset; float target; };
    constexpr FullbrightField fullbrightLightingFields[] = {
        {offsets::Lighting::Ambient, 1}, {offsets::Lighting::Ambient + sizeof(float), 1},
        {offsets::Lighting::Ambient + 2 * sizeof(float), 1},
        {offsets::Lighting::OutdoorAmbient, 1}, {offsets::Lighting::OutdoorAmbient + sizeof(float), 1},
        {offsets::Lighting::OutdoorAmbient + 2 * sizeof(float), 1},
        {offsets::Lighting::Brightness, 2}, {offsets::Lighting::ClockTime, 14},
        {offsets::Lighting::FogStart, 100000}, {offsets::Lighting::FogEnd, 100000},
        {offsets::Lighting::ShadowSoftness, 0}, {offsets::Lighting::ExposureCompensation, 0}
    };
    constexpr FullbrightField fullbrightAtmosphereFields[] = {
        {offsets::Atmosphere::Density, 0}, {offsets::Atmosphere::Haze, 0},
        {offsets::Atmosphere::Glare, 0}, {offsets::Atmosphere::Offset, 0}
    };

    template <std::size_t Count>
    bool captureFullbrightFields(LPAddress base, const FullbrightField (&fields)[Count], std::array<float, Count>& values) {
        for (std::size_t index = 0; index < Count; ++index) {
            if (!memory::read(base, fields[index].offset, values[index]) || !std::isfinite(values[index])) return false;
        }
        return true;
    }

    template <std::size_t Count>
    bool writeFullbrightFields(LPAddress base, const FullbrightField (&fields)[Count], const std::array<float, Count> *originals = nullptr) {
        bool success = true;
        for (std::size_t index = 0; index < Count; ++index) {
            float current = 0;
            const float target = originals ? (*originals)[index] : fields[index].target;
            if (!memory::read(base, fields[index].offset, current) || !std::isfinite(current)) { success = false; continue; }
            if (std::abs(current - target) > 0.0001f && !memory::write(base, fields[index].offset, target)) success = false;
        }
        return success;
    }

    bool fullbrightClass(LPAddress instance, const char *expected) {
        std::string name;
        return memory::className(instance, name) && name == expected;
    }

    void invalidateFullbrightRender() {
        const memory::RenderView view;
        if (view.address()) {
            (void)view.write(offsets::RenderView::LightingValid, false);
            (void)view.write(offsets::RenderView::SkyboxValid, false);
        }
    }
}

@interface PrismFullbrightController : NSObject
@property (nonatomic, weak) PrismDispatcher *dispatcher;
- (BOOL)setEnabled:(BOOL)enabled;
- (BOOL)isEnabled;
- (BOOL)refresh;
- (void)stop;
@end

@implementation PrismFullbrightController {
    dispatch_source_t _timer;
    BOOL _enabled;
    LPAddress _model;
    std::uint64_t _place;
    std::string _job;
    LPAddress _lighting;
    LPAddress _atmosphere;
    std::optional<std::array<float, 12>> _originalLighting;
    std::optional<std::array<float, 4>> _originalAtmosphere;
}

- (BOOL)isEnabled { return _enabled; }

- (void)stop {
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    _enabled = NO;
}

- (BOOL)setEnabled:(BOOL)enabled {
    if (!enabled) {
        [self stop];
        const LPAddress model = memory::dataModel();
        std::uint64_t place = 0;
        std::string job;
        const bool sameGame = model && model == _model && memory::read(model, offsets::DataModel::PlaceId, place) && place == _place &&
            memory::readString(memory::addOffset(model, offsets::DataModel::JobId), job, 36) && job == _job;
        if (sameGame && _lighting && memory::isDescendant(_lighting, model) && fullbrightClass(_lighting, "Lighting") &&
            memory::findChild(model, "Lighting") == _lighting) {
            if (_originalLighting) (void)writeFullbrightFields(_lighting, fullbrightLightingFields, &*_originalLighting);
            if (_originalAtmosphere && memory::atmosphere(_lighting) == _atmosphere &&
                memory::isDescendant(_atmosphere, _lighting) && fullbrightClass(_atmosphere, "Atmosphere")) {
                (void)writeFullbrightFields(_atmosphere, fullbrightAtmosphereFields, &*_originalAtmosphere);
            }
            invalidateFullbrightRender();
        }
        _originalLighting.reset();
        _originalAtmosphere.reset();
        _model = _lighting = _atmosphere = 0;
        _job.clear();
        return YES;
    }
    _enabled = YES;
    if (![self refresh]) { [self setEnabled:NO]; return NO; }
    if (!_enabled || _timer) return YES;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), NSEC_PER_SEC / 2, NSEC_PER_MSEC * 10);
    __weak PrismFullbrightController *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        PrismFullbrightController *controller = weakSelf;
        if (!controller) return;
        @autoreleasepool {
            try {
                @try {
                    if (![controller refresh]) {
                        [controller setEnabled:NO];
                        [controller.dispatcher publishEvent:@"onFullbrightState" payload:@NO];
                    }
                } @catch (NSException *exception) {
                    [controller stop];
                    [controller.dispatcher publishEvent:@"onFullbrightState" payload:@NO];
                }
            } catch (...) {
                [controller stop];
                [controller.dispatcher publishEvent:@"onFullbrightState" payload:@NO];
            }
        }
    });
    dispatch_resume(_timer);
    return YES;
}

- (BOOL)refresh {
    if (!_enabled) return YES;
    const LPAddress model = memory::dataModel();
    std::uint64_t place = 0;
    std::string job;
    if (!model || !memory::read(model, offsets::DataModel::PlaceId, place) ||
        !memory::readString(memory::addOffset(model, offsets::DataModel::JobId), job, 36)) return YES;
    if (_model && (model != _model || place != _place || job != _job)) {

        [self stop];
        _originalLighting.reset();
        _originalAtmosphere.reset();
        _lighting = _atmosphere = 0;
        [self.dispatcher publishEvent:@"onFullbrightState" payload:@NO];
        return YES;
    }
    _model = model;
    _place = place;
    _job = job;
    const LPAddress lighting = memory::findChild(model, "Lighting");
    if (!lighting || !memory::isDescendant(lighting, model) || !fullbrightClass(lighting, "Lighting")) return YES;
    if (lighting != _lighting) {
        _lighting = lighting;
        _originalLighting.reset();
        _originalAtmosphere.reset();
        _atmosphere = 0;
    }
    if (!_originalLighting) {
        std::array<float, 12> values;
        if (!captureFullbrightFields(lighting, fullbrightLightingFields, values)) return NO;
        _originalLighting = values;
    }
    bool success = writeFullbrightFields(lighting, fullbrightLightingFields);
    LPAddress atmosphere = memory::atmosphere(lighting);
    if (!memory::isDescendant(atmosphere, lighting) || !fullbrightClass(atmosphere, "Atmosphere")) atmosphere = 0;
    if (atmosphere != _atmosphere) { _atmosphere = atmosphere; _originalAtmosphere.reset(); }
    if (atmosphere) {
        if (!_originalAtmosphere) {
            std::array<float, 4> values;
            if (!captureFullbrightFields(atmosphere, fullbrightAtmosphereFields, values)) return NO;
            _originalAtmosphere = values;
        }
        success = writeFullbrightFields(atmosphere, fullbrightAtmosphereFields) && success;
    }
    invalidateFullbrightRender();
    return success;
}

- (void)dealloc { if (_timer) dispatch_source_cancel(_timer); }
@end

@implementation PrismDispatcher (Fullbright)
- (void)setFullbrightEnabled:(BOOL)enabled completion:(PrismDispatchCompletion)completion {
    PrismFullbrightController *controller = objc_getAssociatedObject(self, &fullbrightControllerKey);
    if (!controller && enabled) {
        controller = [PrismFullbrightController new];
        controller.dispatcher = self;
        objc_setAssociatedObject(self, &fullbrightControllerKey, controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    const BOOL success = !controller || [controller setEnabled:enabled];
    [self publishEvent:@"onFullbrightState" payload:@(success && [controller isEnabled])];
    completion(success ? @"ok" : nil, success ? nil : @"Could not update Fullbright lighting");
}

- (void)resetFullbright {
    PrismFullbrightController *controller = objc_getAssociatedObject(self, &fullbrightControllerKey);
    [controller setEnabled:NO];
    objc_setAssociatedObject(self, &fullbrightControllerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self publishEvent:@"onFullbrightState" payload:@NO];
}
@end

@implementation PrismLocalPlayerController {
    dispatch_source_t _timer;
    BOOL _noclip;
    BOOL _antiFling;
    std::optional<float> _walkspeed;
    std::optional<float> _jumpPower;
    std::optional<float> _gravity;
    LPAddress _model;
    std::uint64_t _place;
    std::string _job;
    LPAddress _workspace;
    LPAddress _world;
    LPAddress _localPlayer;
    LPAddress _character;
    LPAddress _humanoid;
    std::optional<float> _originalWalkspeed;
    std::optional<float> _originalWalkspeedCheck;
    std::optional<float> _originalJumpPower;
    std::optional<bool> _originalUseJumpPower;
    std::optional<float> _originalGravity;
    std::unordered_map<LPAddress, CollisionSnapshot> _collisions;
}

- (void)configureAction:(NSString *)action value:(id)value {
    if ([action isEqual:@"setNoclip"]) _noclip = [value boolValue];
    else if ([action isEqual:@"setAntiFling"]) _antiFling = [value boolValue];
    else if ([action isEqual:@"setWalkspeed"]) _walkspeed = [value floatValue];
    else if ([action isEqual:@"setJumpPower"]) _jumpPower = [value floatValue];
    else if ([action isEqual:@"setGravity"]) _gravity = [value floatValue];

    [self refresh];
    if (!_noclip && !_antiFling && !_walkspeed && !_jumpPower && !_gravity) {
        [self stopTimer];
        return;
    }
    if (_timer) return;
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20), NSEC_PER_SEC / 20, NSEC_PER_MSEC * 5);
    __weak PrismLocalPlayerController *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        PrismLocalPlayerController *controller = weakSelf;
        if (!controller) return;
        @autoreleasepool {
            try {
                @try { [controller refresh]; }
                @catch (NSException *exception) {
                    NSLog(@"[LocalPlayer] %@", exception.reason);
                    [controller stopTimer];
                }
            } catch (...) {
                NSLog(@"[LocalPlayer] Native update failed");
                [controller stopTimer];
            }
        }
    });
    dispatch_resume(_timer);
}

- (void)stopTimer {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)refresh {
    const LPAddress model = memory::dataModel();
    std::uint64_t place = 0;
    std::string job;
    const bool ready = model && memory::read(model, offsets::DataModel::PlaceId, place) && place != 0;
    if (ready) (void)memory::readString(memory::addOffset(model, offsets::DataModel::JobId), job, 36);
    if (model != _model || place != _place || job != _job) {

        _collisions.clear();
        _originalWalkspeed.reset();
        _originalWalkspeedCheck.reset();
        _originalJumpPower.reset();
        _originalUseJumpPower.reset();
        _originalGravity.reset();
        _workspace = _world = _localPlayer = _character = _humanoid = 0;
        _model = model;
        _place = place;
        _job = job;
    }
    if (!ready) return;

    if (_gravity || _originalGravity) {
        const LPAddress workspace = memory::resolve(model, {offsets::DataModel::Workspace});

        const LPAddress worldAddress = memory::isDescendant(workspace, model) ? memory::resolve(workspace, {offsets::Workspace::World}) : 0;
        if (workspace != _workspace || worldAddress != _world) {
            _workspace = workspace;
            _world = worldAddress;
            _originalGravity.reset();
        }
        if (_world) {
            const memory::World world(_world);
            if (_gravity) {
                if (!_originalGravity) _originalGravity = localPlayerReadFloat(world, offsets::World::Gravity);
                if (_originalGravity) localPlayerWriteFloat(world, offsets::World::Gravity, *_gravity);
            } else {
                if (_originalGravity) localPlayerWriteFloat(world, offsets::World::Gravity, *_originalGravity);
                _originalGravity.reset();
            }
        }
    }

    const LPAddress players = memory::findChild(model, "Players");
    LPAddress local = memory::localPlayer(players);
    if (!memory::isDescendant(local, players)) local = 0;
    LPAddress character = memory::character(local);
    if (!memory::isDescendant(character, model)) character = 0;
    LPAddress humanoidAddress = 0;
    std::vector<LPAddress> children;
    if (memory::children(character, children, 512)) {
        for (LPAddress child : children) {
            std::string name;
            if (memory::className(child, name) && name == "Humanoid") { humanoidAddress = child; break; }
        }
    }
    if (local != _localPlayer || character != _character || humanoidAddress != _humanoid) {
        _originalWalkspeed.reset();
        _originalWalkspeedCheck.reset();
        _originalJumpPower.reset();
        _originalUseJumpPower.reset();
        _localPlayer = local;
        _character = character;
        _humanoid = humanoidAddress;
    }

    if (_humanoid && memory::isDescendant(_humanoid, _character)) {
        const memory::Humanoid humanoid(_humanoid);
        if (_walkspeed) {
            if (!_originalWalkspeed) _originalWalkspeed = localPlayerReadFloat(humanoid, offsets::Humanoid::WalkSpeed);
            if (!_originalWalkspeedCheck) _originalWalkspeedCheck = localPlayerReadFloat(humanoid, offsets::Humanoid::WalkSpeedCheck);
            if (_originalWalkspeed) localPlayerWriteFloat(humanoid, offsets::Humanoid::WalkSpeed, *_walkspeed);
            if (_originalWalkspeedCheck) localPlayerWriteFloat(humanoid, offsets::Humanoid::WalkSpeedCheck, *_walkspeed);
        } else {
            if (_originalWalkspeed) localPlayerWriteFloat(humanoid, offsets::Humanoid::WalkSpeed, *_originalWalkspeed);
            if (_originalWalkspeedCheck) localPlayerWriteFloat(humanoid, offsets::Humanoid::WalkSpeedCheck, *_originalWalkspeedCheck);
            _originalWalkspeed.reset();
            _originalWalkspeedCheck.reset();
        }
        if (_jumpPower) {
            if (!_originalJumpPower) _originalJumpPower = localPlayerReadFloat(humanoid, offsets::Humanoid::JumpPower);
            bool usePower = false;
            if (!_originalUseJumpPower && humanoid.read(offsets::Humanoid::UseJumpPower, usePower)) _originalUseJumpPower = usePower;
            if (_originalJumpPower && _originalUseJumpPower) {
                localPlayerWriteFloat(humanoid, offsets::Humanoid::JumpPower, *_jumpPower);
                if (humanoid.read(offsets::Humanoid::UseJumpPower, usePower) && !usePower) (void)humanoid.write(offsets::Humanoid::UseJumpPower, true);
            }
        } else {
            if (_originalJumpPower) localPlayerWriteFloat(humanoid, offsets::Humanoid::JumpPower, *_originalJumpPower);
            if (_originalUseJumpPower) (void)humanoid.write(offsets::Humanoid::UseJumpPower, *_originalUseJumpPower);
            _originalJumpPower.reset();
            _originalUseJumpPower.reset();
        }
    }

    for (auto& entry : _collisions) entry.second.seen = false;
    std::size_t budget = 8192;
    if (_noclip && character) [self disableCharacterCollisions:character player:local budget:&budget];
    if (_antiFling && local && memory::children(players, children, 256)) {
        for (LPAddress player : children) {
            if (player == local || budget == 0) continue;
            std::string name;
            if (!memory::className(player, name) || name != "Player") continue;
            const LPAddress otherCharacter = memory::character(player);
            if (memory::isDescendant(otherCharacter, model)) [self disableCharacterCollisions:otherCharacter player:player budget:&budget];
        }
    }
    for (auto entry = _collisions.begin(); entry != _collisions.end();) {
        const CollisionSnapshot& snapshot = entry->second;
        if (snapshot.seen) { ++entry; continue; }
        std::string name;
        if (memory::isDescendant(snapshot.player, model) && memory::character(snapshot.player) == snapshot.character &&
            memory::isDescendant(snapshot.part, snapshot.character) && memory::primitive(snapshot.part) == entry->first &&
            memory::className(snapshot.part, name) && name == snapshot.className) {
            (void)memory::PrimitiveFlags<std::uint8_t>(entry->first).write(offsets::PrimitiveFlags::CanCollide, snapshot.canCollide);
        }
        entry = _collisions.erase(entry);
    }
}

- (void)disableCharacterCollisions:(LPAddress)character player:(LPAddress)player budget:(std::size_t *)budget {
    std::vector<LPAddress> pending{character};
    while (!pending.empty() && *budget > 0) {
        const LPAddress instance = pending.back();
        pending.pop_back();
        --*budget;
        std::string name;
        if (localPlayerPartClass(instance, name) && memory::isDescendant(instance, character)) {
            const LPAddress primitive = memory::primitive(instance);
            bool canCollide = false;
            const memory::PrimitiveFlags<std::uint8_t> flags(primitive);
            if (flags.read(offsets::PrimitiveFlags::CanCollide, canCollide)) {
                auto found = _collisions.find(primitive);
                if (found != _collisions.end() && (found->second.part != instance || found->second.character != character ||
                    found->second.player != player || found->second.className != name)) {
                    _collisions.erase(found);
                    found = _collisions.end();
                }
                if (found == _collisions.end()) {
                    found = _collisions.emplace(primitive, CollisionSnapshot{instance, player, character, name, canCollide, true}).first;
                }
                found->second.seen = true;
                if (canCollide) (void)flags.write(offsets::PrimitiveFlags::CanCollide, false);
            }
        }
        std::vector<LPAddress> children;
        if (memory::children(instance, children, 512)) {
            for (LPAddress child : children) if (pending.size() < 8192) pending.push_back(child);
        }
    }
}

- (void)reset {
    [self stopTimer];
    _noclip = _antiFling = NO;
    _walkspeed.reset();
    _jumpPower.reset();
    _gravity.reset();
    [self refresh];
    _collisions.clear();
}

- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}

@end

@implementation PrismDispatcher (LocalPlayer)

- (void)handleLocalPlayerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion {
    PrismLocalPlayerController *controller = objc_getAssociatedObject(self, &localPlayerControllerKey);
    if (!controller) {
        controller = [PrismLocalPlayerController new];
        objc_setAssociatedObject(self, &localPlayerControllerKey, controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [controller configureAction:action value:value];
    completion(@"ok", nil);
}

- (void)resetLocalPlayerFeatures {
    PrismLocalPlayerController *controller = objc_getAssociatedObject(self, &localPlayerControllerKey);
    [controller reset];
    objc_setAssociatedObject(self, &localPlayerControllerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end
