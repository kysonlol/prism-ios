#import "PrismDispatcher.h"
#import "../server/server.h"
#import "../esp/esprenderer.h"
#import "../aimbot/aimbot.h"
#import "../triggerbot/triggerbot.h"
#include "../memory/memory.h"

#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <exception>

NSString * const PrismBridgeHandlerName = @"prismBridge";
NSString * const PrismResourceScheme = @"prism-resource";
NSString * const PrismDispatchDidReceiveActionNotification = @"PrismDispatchDidReceiveActionNotification";

namespace {
    enum class Payload {
        None, Boolean, Number, Choice, Color, Keys, Text, URL, Address,
        Root, ProfileName, Profile, State, Background, Server, ServerPage, Property, DragRegion,
        PlayerTarget, PlayerToggle, PlayerSession, TriggerPosition, Any
    };

    struct ActionSpec {
        const char* name;
        Payload payload;
        double minimum = 0;
        double maximum = 0;
        const char* choices = nullptr;
    };

    constexpr ActionSpec actions[] = {
        {"setNoclip", Payload::Boolean},
        {"setAntiFling", Payload::Boolean},
        {"setFullbright", Payload::Boolean},
        {"setAimbot", Payload::Boolean},
        {"setAimbotWallCheck", Payload::Boolean},
        {"setAimbotTeamCheck", Payload::Boolean},
        {"setAimbotFOVVisible", Payload::Boolean},
        {"setAimbotPrediction", Payload::Boolean},
        {"setTriggerbot", Payload::Boolean},
        {"setESPBoxes", Payload::Boolean},
        {"setESPTracers", Payload::Boolean},
        {"setESPIgnoreTeam", Payload::Boolean},
        {"setESPSkeleton", Payload::Boolean},
        {"setESPHighlightChams", Payload::Boolean},
        {"setESPName", Payload::Boolean},
        {"setESPHealth", Payload::Boolean},
        {"setESPDistance", Payload::Boolean},
        {"setESPPerformanceMode", Payload::Boolean},
        {"setAlwaysOnTop", Payload::Boolean},
        {"setMenuBarMode", Payload::Boolean},
        {"setWindowVibrancy", Payload::Boolean},
        {"setWalkspeed", Payload::Number, 16, 100},
        {"setJumpPower", Payload::Number, 0, 100},
        {"setGravity", Payload::Number, 0, 1000},
        {"resetLocalPlayer", Payload::None},
        {"setAimbotFOV", Payload::Number, 20, 400},
        {"setAimbotSmoothness", Payload::Number, 0, 20},
        {"setAimbotMaxDist", Payload::Number, 10, 2000},
        {"setAimbotDelay", Payload::Number, 0, 1000},
        {"setAimbotPredictionStrength", Payload::Number, 0, 3},
        {"setTriggerCPS", Payload::Number, 1, 50},
        {"setTriggerPosition", Payload::TriggerPosition},
        {"setESPUpdateInterval", Payload::Number, 1, 1000},
        {"setESPLineWidth", Payload::Number, 0.5, 8},
        {"setESPNameSize", Payload::Number, 6, 32},
        {"setESPDistanceSize", Payload::Number, 6, 24},
        {"setESPLabelOpacity", Payload::Number, 0, 1},
        {"setESPTracerOpacity", Payload::Number, 0, 1},
        {"setESPChamsOpacity", Payload::Number, 0, 1},
        {"setESPNameOffset", Payload::Number, -300, 300},
        {"setESPDistanceOffset", Payload::Number, -300, 300},
        {"setESPHealthScale", Payload::Number, 0.1, 4},
        {"setESPHealthOffset", Payload::Number, -300, 300},
        {"setESPNameOffsetX", Payload::Number, -300, 300},
        {"setESPDistanceOffsetX", Payload::Number, -300, 300},
        {"setAimbotTriggerMode", Payload::Choice, 0, 0, "hold|toggle"},
        {"setAimbotMode", Payload::Choice, 0, 0, "camera"},
        {"setAimbotAimType", Payload::Choice, 0, 0, "closest_to_center|closest_to_player"},
        {"setAimbotTargetPart", Payload::Choice, 0, 0, "head|torso|arms|legs|random"},
        {"setTriggerMode", Payload::Choice, 0, 0, "hold|click|spam"},
        {"setTriggerClickKey", Payload::Choice, 0, 0, "left_click|right_click|custom"},
        {"setESPColorMode", Payload::Choice, 0, 0, "team|custom"},
        {"setESPTracerPosition", Payload::Choice, 0, 0, "bottom|middle|top"},
        {"setAimbotToggleKey", Payload::Keys},
        {"setAimbotFOVToggleKey", Payload::Keys},
        {"setTriggerToggleKey", Payload::Keys},
        {"setTriggerCustomKey", Payload::Keys},
        {"setFOVColor", Payload::Color},
        {"setESPEnemyColor", Payload::Color},
        {"setESPAllyColor", Payload::Color},
        {"setESPBoxColor", Payload::Color},
        {"setESPTracerColor", Payload::Color},
        {"setESPSkeletonColor", Payload::Color},
        {"setESPChamsColor", Payload::Color},
        {"setESPNameColor", Payload::Color},
        {"setESPHealthColor", Payload::Color},
        {"setESPDistColor", Payload::Color},
        {"openExternalURL", Payload::URL},
        {"closeWindow", Payload::None},
        {"minimizeWindow", Payload::None},
        {"maximizeWindow", Payload::None},
        {"setDragRegion", Payload::DragRegion},
        {"getSystemInfo", Payload::None},
        {"getKeyExpiry", Payload::None},
        {"getESPState", Payload::None},
        {"resetESP", Payload::None},
        {"getAimbotState", Payload::None},
        {"resetAimbot", Payload::None},
        {"resetFeatureStates", Payload::None},
        {"attach", Payload::None},
        {"setBgState", Payload::Background},
        {"importBgImage", Payload::None},
        {"resetAllSettings", Payload::None},
        {"exportSessionLog", Payload::Text, 1, 4 * 1024 * 1024},
        {"getGameInfo", Payload::None},
        {"getPlayerList", Payload::None},
        {"teleportToPlayer", Payload::PlayerTarget},
        {"setPlayerSpectate", Payload::PlayerToggle},
        {"setPlayerHighlight", Payload::PlayerToggle},
        {"resetPlayerActions", Payload::PlayerSession},
        {"getServerStatus", Payload::None},
        {"getServerPage", Payload::ServerPage},
        {"joinPlaceId", Payload::Server},
        {"joinJobId", Payload::Server},
        {"serverHop", Payload::Server},
        {"rejoinServer", Payload::Server},
        {"joinHigherPopServer", Payload::Server},
        {"joinLowerPopServer", Payload::Server},
        {"getExplorerTree", Payload::Root},
        {"getExplorerChildren", Payload::Address},
        {"getExplorerDetails", Payload::Address},
        {"writeExplorerProperty", Payload::Property},
        {"listConfigProfiles", Payload::None},
        {"saveConfigProfile", Payload::Profile},
        {"loadConfigProfile", Payload::ProfileName},
        {"deleteConfigProfile", Payload::ProfileName},
        {"exportConfig", Payload::State},
        {"importConfig", Payload::None},
        {"listImportedFonts", Payload::None},
        {"applyImportedFont", Payload::ProfileName},
        {"deleteImportedFont", Payload::ProfileName},
        {"restoreDefaultFonts", Payload::None},
        {"getFontStatus", Payload::None},
        {"runConsoleCommand", Payload::Text, 1, 4096},
        {"getConsoleLogs", Payload::None},
        {"getRobloxLogs", Payload::None},
        {"readMemoryPath", Payload::Any},
        {"importCustomFont", Payload::Any},
        {"applyPresetFont", Payload::Any}
    };

    constexpr NSUInteger profileLimit = 1024 * 1024;
    constexpr NSUInteger replyLimit = 4 * 1024 * 1024;
    NSString * const profilesKey = @"prism.dispatch.profiles";

    struct AimbotBooleanSetting { const char* action; BOOL AimbotConfig::*field; };
    constexpr AimbotBooleanSetting aimbotBooleanSettings[] = {
        {"setAimbot", &AimbotConfig::enabled},
        {"setAimbotWallCheck", &AimbotConfig::wallCheck},
        {"setAimbotTeamCheck", &AimbotConfig::teamCheck},
        {"setAimbotFOVVisible", &AimbotConfig::fovVisible},
        {"setAimbotPrediction", &AimbotConfig::predictionEnabled}
    };
    struct AimbotNumberSetting { const char* action; float AimbotConfig::*field; };
    constexpr AimbotNumberSetting aimbotNumberSettings[] = {
        {"setAimbotFOV", &AimbotConfig::fovPixels},
        {"setAimbotSmoothness", &AimbotConfig::smoothness},
        {"setAimbotMaxDist", &AimbotConfig::maxDistance},
        {"setAimbotPredictionStrength", &AimbotConfig::predictionStrength}
    };

    struct ESPBooleanSetting { const char* action; BOOL ESPConfig::*field; };
    constexpr ESPBooleanSetting espBooleanSettings[] = {
        {"setESPBoxes", &ESPConfig::showBoxes},
        {"setESPTracers", &ESPConfig::showTracers},
        {"setESPIgnoreTeam", &ESPConfig::ignoreTeam},
        {"setESPSkeleton", &ESPConfig::showSkeleton},
        {"setESPHighlightChams", &ESPConfig::showHighlightChams},
        {"setESPName", &ESPConfig::showName},
        {"setESPHealth", &ESPConfig::showHealth},
        {"setESPDistance", &ESPConfig::showDistance},
        {"setESPPerformanceMode", &ESPConfig::performanceMode}
    };

    struct ESPNumberSetting { const char* action; float ESPConfig::*field; double bridgeScale = 1; };
    constexpr ESPNumberSetting espNumberSettings[] = {
        {"setESPUpdateInterval", &ESPConfig::updateInterval, 1000},
        {"setESPLineWidth", &ESPConfig::lineWidth},
        {"setESPNameSize", &ESPConfig::nameSize},
        {"setESPDistanceSize", &ESPConfig::distanceSize},
        {"setESPLabelOpacity", &ESPConfig::labelOpacity},
        {"setESPTracerOpacity", &ESPConfig::tracerOpacity},
        {"setESPChamsOpacity", &ESPConfig::chamsOpacity},
        {"setESPNameOffset", &ESPConfig::nameOffset},
        {"setESPDistanceOffset", &ESPConfig::distanceOffset},
        {"setESPHealthScale", &ESPConfig::healthScale},
        {"setESPHealthOffset", &ESPConfig::healthOffset},
        {"setESPNameOffsetX", &ESPConfig::nameOffsetX},
        {"setESPDistanceOffsetX", &ESPConfig::distanceOffsetX}
    };

    struct ESPColorSetting { const char* action; ESPColor ESPConfig::*field; };
    constexpr ESPColorSetting espColorSettings[] = {
        {"setESPBoxColor", &ESPConfig::boxColor},
        {"setESPTracerColor", &ESPConfig::tracerColor},
        {"setESPSkeletonColor", &ESPConfig::skeletonColor},
        {"setESPChamsColor", &ESPConfig::chamsColor},
        {"setESPNameColor", &ESPConfig::nameColor},
        {"setESPHealthColor", &ESPConfig::healthColor},
        {"setESPDistColor", &ESPConfig::distanceColor}
    };

    NSString* espHexColor(float r, float g, float b) {
        auto byte = [](float value) { return static_cast<unsigned>(std::lround(std::fmax(0, std::fmin(1, value)) * 255)); };
        return [NSString stringWithFormat:@"#%02X%02X%02X", byte(r), byte(g), byte(b)];
    }

    ESPColor espColorValue(NSString* value) {
        unsigned long rgb = std::strtoul(value.UTF8String + 1, nullptr, 16);
        return {static_cast<float>((rgb >> 16) & 255) / 255.f,
                static_cast<float>((rgb >> 8) & 255) / 255.f,
                static_cast<float>(rgb & 255) / 255.f};
    }

    NSDictionary* espState(ESPConfig config, ESPRenderer* renderer, NSUInteger revision) {
        NSMutableDictionary* toggles = [NSMutableDictionary dictionary];
        NSMutableDictionary* sliders = [NSMutableDictionary dictionary];
        NSMutableDictionary* colors = [NSMutableDictionary dictionary];
        for (const auto& setting : espBooleanSettings)
            toggles[[NSString stringWithUTF8String:setting.action]] = @(config.*setting.field);
        for (const auto& setting : espNumberSettings)
            sliders[[NSString stringWithUTF8String:setting.action]] = @(config.*setting.field * setting.bridgeScale);
        for (const auto& setting : espColorSettings) {
            const ESPColor color = config.*setting.field;
            colors[[NSString stringWithUTF8String:setting.action]] = espHexColor(color.r, color.g, color.b);
        }
        colors[@"setESPEnemyColor"] = espHexColor(config.enemyR, config.enemyG, config.enemyB);
        colors[@"setESPAllyColor"] = espHexColor(config.allyR, config.allyG, config.allyB);
        return @{@"enabled": @(config.enabled), @"available": @(renderer.available), @"running": @(renderer.running),
                 @"revision": @(revision), @"toggles": toggles, @"sliders": sliders, @"colors": colors,
                 @"selects": @{@"setESPColorMode": config.teamColors ? @"team" : @"custom",
                                @"setESPTracerPosition": @[@"bottom", @"middle", @"top"][config.tracerPosition]}};
    }

    NSDictionary* aimbotState(AimbotConfig config, AimbotRenderer* renderer, NSUInteger revision) {
        NSMutableDictionary* toggles = [NSMutableDictionary dictionary];
        NSMutableDictionary* sliders = [NSMutableDictionary dictionary];
        for (const auto& setting : aimbotBooleanSettings)
            toggles[[NSString stringWithUTF8String:setting.action]] = @(config.*setting.field);
        for (const auto& setting : aimbotNumberSettings)
            sliders[[NSString stringWithUTF8String:setting.action]] = @(config.*setting.field);
        sliders[@"setAimbotDelay"] = @(config.lockDelayMS);
        return @{@"enabled": @(config.enabled), @"available": @(renderer.available), @"running": @(renderer.running),
                 @"revision": @(revision), @"toggles": toggles, @"sliders": sliders,
                 @"colors": @{@"setFOVColor": espHexColor(config.fovR, config.fovG, config.fovB)},
                 @"selects": @{@"setAimbotMode": @"camera",
                     @"setAimbotAimType": config.aimType == AB_AimTypeClosestToPlayer ? @"closest_to_player" : @"closest_to_center",
                     @"setAimbotTargetPart": config.randomAimPart ? @"random" : @[@"head", @"torso", @"arms", @"legs"][config.targetPart]}};
    }

    const ActionSpec* specForAction(NSString* action) {
        if (![action isKindOfClass:NSString.class] || action.length == 0 || action.length > 128) return nullptr;
        const char* name = action.UTF8String;
        if (name == nullptr) return nullptr;
        for (const auto& spec : actions) {
            if (std::strcmp(name, spec.name) == 0) return &spec;
        }
        return nullptr;
    }

    bool isBoolean(id value) {
        return [value isKindOfClass:NSNumber.class] &&
            CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
    }

    bool isNumber(id value) {
        return [value isKindOfClass:NSNumber.class] && !isBoolean(value) && std::isfinite([value doubleValue]);
    }

    bool isText(id value, NSUInteger minimum, NSUInteger maximum) {
        return [value isKindOfClass:NSString.class] && [value length] >= minimum && [value length] <= maximum;
    }

    bool isPlaceId(id value) {
        if (!isText(value, 1, 20)) return false;
        NSCharacterSet* digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
        if ([value rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) return false;
        errno = 0;
        unsigned long long identifier = std::strtoull([value UTF8String], nullptr, 10);
        return identifier != 0 && errno != ERANGE;
    }

    bool isPlayerId(id value) {
        return isPlaceId(value) && std::strtoull([value UTF8String], nullptr, 10) <=
            static_cast<unsigned long long>(std::numeric_limits<std::int64_t>::max());
    }

    bool validPlayerActionsState(id value) {
        if (![value isKindOfClass:NSDictionary.class] || !isText(value[@"sessionId"], 1, 128) ||
            !isNumber(value[@"revision"]) || [value[@"revision"] doubleValue] < 0 ||
            [value[@"revision"] doubleValue] > 9007199254740991.0 ||
            std::floor([value[@"revision"] doubleValue]) != [value[@"revision"] doubleValue] ||
            !isBoolean(value[@"cameraActive"]) || (value[@"error"] && !isText(value[@"error"], 1, 2048))) return false;
        for (NSString *key in @[@"highlightedUserIds", @"spectatedUserIds"]) {
            id identifiers = value[key];
            if (![identifiers isKindOfClass:NSArray.class] || [identifiers count] > 256) return false;
            for (id identifier in identifiers) if (!isPlayerId(identifier)) return false;
        }
        return true;
    }

    bool isJSONSafe(id value, NSUInteger depth, NSUInteger& budget) {
        if (value == nil || depth > 32 || budget == 0) return false;
        --budget;
        if (value == NSNull.null) return true;
        if ([value isKindOfClass:NSString.class]) return [value length] <= replyLimit;
        if ([value isKindOfClass:NSNumber.class]) return isBoolean(value) || isNumber(value);
        if ([value isKindOfClass:NSArray.class]) {
            for (id item in value) if (!isJSONSafe(item, depth + 1, budget)) return false;
            return true;
        }
        if ([value isKindOfClass:NSDictionary.class]) {
            for (id key in value) {
                if (!isText(key, 0, 4096) || !isJSONSafe(value[key], depth + 1, budget)) return false;
            }
            return true;
        }
        return false;
    }

    NSData* JSONData(id value, NSUInteger limit) {
        @try {
            NSUInteger budget = 65536;
            if (!isJSONSafe(value ?: NSNull.null, 0, budget)) return nil;
            NSData* data = [NSJSONSerialization dataWithJSONObject:value ?: NSNull.null
                                                          options:NSJSONWritingFragmentsAllowed error:nil];
            return data.length <= limit ? data : nil;
        } @catch (NSException* exception) {
            return nil;
        }
    }

    NSString* JSONText(id value, NSUInteger limit = replyLimit) {
        NSData* data = JSONData(value, limit);
        if (!data) return nil;
        NSString* text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        text = [text stringByReplacingOccurrencesOfString:@"\u2028" withString:@"\\u2028"];
        text = [text stringByReplacingOccurrencesOfString:@"\u2029" withString:@"\\u2029"];
        return [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit ? text : nil;
    }

    bool isAddress(id value) {
        if (!isText(value, 3, 18)) return false;
        const char* text = [value UTF8String];
        if (!text || text[0] != '0' || text[1] != 'x') return false;
        NSString* suffix = [value substringFromIndex:2];
        NSCharacterSet* hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
        if ([suffix rangeOfCharacterFromSet:hex.invertedSet].location != NSNotFound) return false;
        errno = 0;
        char* end = nullptr;
        unsigned long long address = std::strtoull(text + 2, &end, 16);
        return errno != ERANGE && end && *end == '\0' && address != 0;
    }

    bool isProfileName(id value) {
        if (!isText(value, 1, 80)) return false;
        NSString* text = value;
        if ([text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) return false;
        NSCharacterSet* forbidden = [NSCharacterSet characterSetWithCharactersInString:@"/\\"];
        return ![text isEqual:@"."] && ![text isEqual:@".."] &&
            [text rangeOfCharacterFromSet:forbidden].location == NSNotFound &&
            [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
    }

    bool validPayload(const ActionSpec& spec, id value);

    bool validState(id value) {
        if (![value isKindOfClass:NSDictionary.class] || !JSONData(value, profileLimit)) return false;
        NSDictionary* state = value;
        NSDictionary* kinds = @{@"toggles": @(static_cast<int>(Payload::Boolean)),
                                @"sliders": @(static_cast<int>(Payload::Number)),
                                @"colors": @(static_cast<int>(Payload::Color)),
                                @"selects": @(static_cast<int>(Payload::Choice)),
                                @"keybinds": @(static_cast<int>(Payload::Keys))};
        for (NSString* group in kinds) {
            id fields = state[group];
            if (!fields) continue;
            if (![fields isKindOfClass:NSDictionary.class]) return false;
            for (NSString* action in fields) {

                if ([group isEqual:@"toggles"] && [action isEqual:@"setESPEnabled"]) {
                    if (!isBoolean(fields[action])) return false;
                    continue;
                }
                const auto* spec = specForAction(action);
                if (!spec || static_cast<int>(spec->payload) != [kinds[group] intValue]) return false;
                id field = fields[action];

                if ([group isEqual:@"selects"] &&
                    (([action isEqual:@"setAimbotMode"] && [field isEqual:@"cursor"]) ||
                     ([action isEqual:@"setAimbotAimType"] && [@[@"closest_to_mouse", @"closest_to_viewport_center"] containsObject:field]))) continue;
                if (spec->payload == Payload::Keys) {
                    if (!isText(field, 2, 4096)) return false;
                    id keys = [NSJSONSerialization JSONObjectWithData:[field dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                    if (![keys isKindOfClass:NSArray.class] || [keys count] > 16) return false;
                    for (id key in keys) {
                        if (!isText(key, 1, 64) || [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return false;
                    }
                } else if (!validPayload(*spec, field)) {
                    return false;
                }
            }
        }
        return !state[@"theme"] || [state[@"theme"] isKindOfClass:NSDictionary.class];
    }

    bool boundedNumber(id value, double minimum, double maximum) {
        double number = 0;
        if (isNumber(value)) {
            number = [value doubleValue];
        } else if ([value isKindOfClass:NSString.class]) {
            NSScanner* scanner = [NSScanner scannerWithString:value];
            if (![scanner scanDouble:&number] || !scanner.isAtEnd) return false;
        } else {
            return false;
        }
        return std::isfinite(number) && number >= minimum && number <= maximum;
    }

    bool validPayload(const ActionSpec& spec, id value) {
        switch (spec.payload) {
            case Payload::None:
                return value == NSNull.null;
            case Payload::Boolean:
                return isBoolean(value);
            case Payload::Number:
                return isNumber(value) && [value doubleValue] >= spec.minimum && [value doubleValue] <= spec.maximum;
            case Payload::DragRegion:
                return [value isKindOfClass:NSDictionary.class] && [value count] == 4 &&
                    isNumber(value[@"x"]) && [value[@"x"] doubleValue] >= 0 && [value[@"x"] doubleValue] <= 10000 &&
                    isNumber(value[@"y"]) && [value[@"y"] doubleValue] >= 0 && [value[@"y"] doubleValue] <= 10000 &&
                    isNumber(value[@"width"]) && [value[@"width"] doubleValue] >= 0 && [value[@"width"] doubleValue] <= 10000 &&
                    isNumber(value[@"height"]) && [value[@"height"] doubleValue] >= 0 && [value[@"height"] doubleValue] <= 10000;
            case Payload::Choice:
                return [value isKindOfClass:NSString.class] &&
                    [[[NSString stringWithUTF8String:spec.choices] componentsSeparatedByString:@"|"] containsObject:value];
            case Payload::Color: {
                if (!isText(value, 7, 7) || ![value hasPrefix:@"#"]) return false;
                NSCharacterSet* hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
                return [[value substringFromIndex:1] rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
            }
            case Payload::Keys: {
                if (!isText(value, 1, 512)) return false;
                NSArray* keys = [value componentsSeparatedByString:@","];
                if (keys.count > 16) return false;
                for (NSString* key in keys) {
                    if (key.length == 0 || key.length > 64 ||
                        [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return false;
                }
                return true;
            }
            case Payload::Text:
                return isText(value, static_cast<NSUInteger>(spec.minimum), static_cast<NSUInteger>(spec.maximum));
            case Payload::URL: {
                if (!isText(value, 1, 2048) || [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return false;
                NSURLComponents* url = [NSURLComponents componentsWithString:value];
                return url.URL != nil && url.host.length > 0 && url.user == nil && url.password == nil &&
                    ([url.scheme.lowercaseString isEqual:@"https"] || [url.scheme.lowercaseString isEqual:@"http"]);
            }
            case Payload::Address:
                return isAddress(value);
            case Payload::Root:
                return value == NSNull.null || ([value isKindOfClass:NSString.class] && [value length] == 0);
            case Payload::ProfileName:
                return isProfileName(value);
            case Payload::Profile:
                return [value isKindOfClass:NSDictionary.class] && isProfileName(value[@"name"]) && validState(value[@"state"]);
            case Payload::State:
                return validState(value);
            case Payload::Background: {
                if (!isText(value, 2, 65536)) return false;
                id state = [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                if (![state isKindOfClass:NSDictionary.class]) return false;
                return [@[@"none", @"image", @"liquidglass"] containsObject:state[@"mode"] ?: NSNull.null] &&
                    state[@"dataUrl"] == NSNull.null && isBoolean(state[@"isGif"]) &&
                    boundedNumber(state[@"uiOpacity"], 0, 100) && boundedNumber(state[@"imageOpacity"], 0, 100) &&
                    boundedNumber(state[@"blur"], 0, 40);
            }
            case Payload::Server: {
                if (![value isKindOfClass:NSDictionary.class]) return false;
                NSString* place = value[@"placeId"];
                NSString* job = value[@"jobId"];
                if (!isPlaceId(place) || !isText(job, 0, 36) ||
                    (value[@"requestId"] && !isText(value[@"requestId"], 1, 80))) return false;
                if (job.length > 0 && [[NSUUID alloc] initWithUUIDString:job] == nil) return false;
                bool requiresJob = std::strcmp(spec.name, "joinJobId") == 0 || std::strcmp(spec.name, "rejoinServer") == 0;
                return !requiresJob || job.length > 0;
            }
            case Payload::ServerPage:
                return [value isKindOfClass:NSDictionary.class] && isPlaceId(value[@"placeId"]) &&
                    isText(value[@"cursor"], 0, 2048) && isText(value[@"requestId"], 1, 80) &&
                    [@[@"asc", @"desc"] containsObject:value[@"sortOrder"] ?: NSNull.null];
            case Payload::PlayerTarget:
            case Payload::PlayerToggle:
            case Payload::PlayerSession: {
                const bool sessionOnly = spec.payload == Payload::PlayerSession;
                const bool toggle = spec.payload == Payload::PlayerToggle;
                return [value isKindOfClass:NSDictionary.class] && [value count] == (sessionOnly ? 1 : toggle ? 3 : 2) &&
                    isText(value[@"sessionId"], 1, 128) && (sessionOnly || isPlayerId(value[@"userId"])) &&
                    (!toggle || isBoolean(value[@"enabled"]));
            }
            case Payload::Property: {
                if (![value isKindOfClass:NSDictionary.class] || !isAddress(value[@"address"]) ||
                    !isAddress(value[@"instanceAddress"]) || !isText(value[@"className"], 1, 128)) return false;
                NSString* type = value[@"type"];
                id text = value[@"value"];
                id bit = value[@"bit"];
                NSArray* types = @[@"bool", @"boolflag", @"float", @"double", @"int", @"int32", @"uint", @"uint32",
                                   @"int64", @"uint64", @"string", @"text", @"vector2", @"vector3", @"color3", @"udim2", @"cframe", @"pointer"];
                if (!isText(type, 1, 32) || ![types containsObject:type.lowercaseString] || !isText(text, 0, 4096) ||
                    !isNumber(bit) || [bit doubleValue] < 0 || [bit doubleValue] > 63 || std::floor([bit doubleValue]) != [bit doubleValue]) return false;
                if ([type.lowercaseString isEqual:@"bool"] || [type.lowercaseString isEqual:@"boolflag"]) return [text isEqual:@"true"] || [text isEqual:@"false"];
                return true;
            }
            case Payload::TriggerPosition:
                return [value isKindOfClass:NSDictionary.class] && [value count] == 3 &&
                    isNumber(value[@"x"]) && [value[@"x"] doubleValue] >= 0 && [value[@"x"] doubleValue] <= 100 &&
                    isNumber(value[@"y"]) && [value[@"y"] doubleValue] >= 0 && [value[@"y"] doubleValue] <= 100 &&
                    isNumber(value[@"size"]) && [value[@"size"] doubleValue] >= 4 && [value[@"size"] doubleValue] <= 48;
            case Payload::Any:
                return JSONData(value, profileLimit) != nil;
        }
        return false;
    }

    NSSet<NSString*>* JSONActions() {
        static NSSet* names;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            names = [NSSet setWithArray:@[@"getSystemInfo", @"getGameInfo", @"getPlayerList", @"readMemoryPath",
                @"getExplorerTree", @"getExplorerChildren", @"getExplorerDetails", @"writeExplorerProperty",
                @"listConfigProfiles", @"listImportedFonts", @"getFontStatus", @"getConsoleLogs", @"getRobloxLogs",
                @"getServerStatus", @"getServerPage", @"getESPState", @"getAimbotState",
                @"teleportToPlayer", @"setPlayerSpectate", @"setPlayerHighlight", @"resetPlayerActions"]];
        });
        return names;
    }

    NSSet<NSString*>* gameActions() {
        static NSSet* names;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            names = [NSSet setWithArray:@[@"getGameInfo", @"getPlayerList", @"readMemoryPath", @"getExplorerTree",
                @"getExplorerChildren", @"getExplorerDetails", @"writeExplorerProperty", @"setNoclip", @"setAntiFling",
                @"setWalkspeed", @"setJumpPower", @"setGravity", @"resetLocalPlayer", @"setFullbright", @"getServerStatus", @"getServerPage",
                @"serverHop", @"rejoinServer", @"joinHigherPopServer", @"joinLowerPopServer",
                @"teleportToPlayer", @"setPlayerSpectate", @"setPlayerHighlight", @"resetPlayerActions"]];
        });
        return names;
    }

    NSString* hexAddress(memory::Address address) {
        return [NSString stringWithFormat:@"0x%llx", static_cast<unsigned long long>(address)];
    }
}

@interface PrismDispatcher ()
- (void)publishESPState:(ESPConfig)config;
- (BOOL)handleESPAction:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion;
- (void)publishAimbotState:(AimbotConfig)config;
- (BOOL)handleAimbotAction:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion;
- (void)refreshAttachmentState:(BOOL)publishSnapshot;
@end

@implementation PrismDispatcher {
    NSMutableDictionary<NSString*, PrismDispatchHandler>* _handlers;
    NSMutableArray<NSString*>* _pendingScripts;
    NSMutableArray<NSDictionary*>* _consoleLogs;
    NSMutableArray<NSDictionary*>* _robloxLogs;
    BOOL _ready;
    BOOL _installed;
    BOOL _attached;
    dispatch_source_t _attachmentTimer;
    NSUInteger _documentGeneration;
    NSUInteger _gameGeneration;
    NSUInteger _pendingBytes;
    NSUInteger _espRevision;
    ESPRendererStateHandler _espStateHandler;
    ESPRendererLogHandler _espLogHandler;
    NSUInteger _aimbotRevision;
    AimbotRendererStateHandler _aimbotStateHandler;
    AimbotRendererLogHandler _aimbotLogHandler;
}

+ (NSArray<NSString*>*)supportedActions {
    static NSArray* names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray* result = [NSMutableArray array];
        for (const auto& action : actions) [result addObject:[NSString stringWithUTF8String:action.name]];
        names = [result sortedArrayUsingSelector:@selector(compare:)];
    });
    return names;
}

- (instancetype)initWithWebView:(WKWebView*)webView closeHandler:(void (^)(void))closeHandler {
    self = [super init];
    if (!self) return nil;
    _webView = webView;
    _closeHandler = [closeHandler copy];
    _handlers = [NSMutableDictionary dictionary];
    _pendingScripts = [NSMutableArray array];
    _consoleLogs = [NSMutableArray array];
    _robloxLogs = [NSMutableArray array];
    _attached = memory::moduleBase() != 0;
    return self;
}

- (void)install {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self install]; }); return; }
    if (!self.webView) return;
    WKUserContentController* controller = self.webView.configuration.userContentController;
    [controller removeScriptMessageHandlerForName:PrismBridgeHandlerName];
    [controller addScriptMessageHandler:self name:PrismBridgeHandlerName];
    self.webView.navigationDelegate = self;
    _ready = NO;
    _installed = YES;
    __weak PrismDispatcher* weakSelf = self;
    PrismTriggerbot.sharedController.stateHandler = ^(BOOL enabled, NSString *error) {
        [weakSelf publishEvent:@"onNativeTriggerbotToggle" payload:@(enabled)];
        if (error.length) [weakSelf publishEvent:@"onConsoleLine" payload:@{@"level": @"error", @"message": error}];
    };
    _espStateHandler = ^(ESPConfig config) { [weakSelf publishESPState:config]; };
    _espLogHandler = ^(NSString* message, NSString* level) {
        NSString* text = [@"[ESP] " stringByAppendingString:message ?: @""];
        if (text.length > 2048) text = [text substringToIndex:2048];
        [weakSelf publishEvent:@"onConsoleLine" payload:@{@"message": text, @"level": level ?: @"info"}];
    };
    ESPRenderer* renderer = ESPRenderer.sharedRenderer;
    renderer.stateHandler = _espStateHandler;
    renderer.logHandler = _espLogHandler;
    [renderer setAttached:_attached];
    [self publishESPState:renderer.config];
    _aimbotStateHandler = ^(AimbotConfig config) { [weakSelf publishAimbotState:config]; };
    _aimbotLogHandler = ^(NSString* message, NSString* level) {
        NSString* text = [@"[Aimbot] " stringByAppendingString:message ?: @""];
        if (text.length > 2048) text = [text substringToIndex:2048];
        [weakSelf publishEvent:@"onConsoleLine" payload:@{@"message": text, @"level": level ?: @"info"}];
    };
    AimbotRenderer* aimbot = AimbotRenderer.sharedRenderer;
    aimbot.stateHandler = _aimbotStateHandler;
    aimbot.logHandler = _aimbotLogHandler;
    [aimbot setAttached:_attached];
    [self publishAimbotState:aimbot.config];
    if (!_attachmentTimer) {
        _attachmentTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(_attachmentTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 2, NSEC_PER_MSEC * 10);
        dispatch_source_set_event_handler(_attachmentTimer, ^{
            [weakSelf refreshAttachmentState:NO];
            [weakSelf refreshPlayerActions];
        });
        dispatch_resume(_attachmentTimer);
    }
}

- (void)uninstall {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self uninstall]; }); return; }
    if (_attachmentTimer) { dispatch_source_cancel(_attachmentTimer); _attachmentTimer = nil; }
    [self resetFeatureStates];
    ESPRenderer* renderer = ESPRenderer.sharedRenderer;
    [renderer setAttached:NO];
    if (renderer.stateHandler == _espStateHandler) renderer.stateHandler = nil;
    if (renderer.logHandler == _espLogHandler) renderer.logHandler = nil;
    _espStateHandler = nil;
    _espLogHandler = nil;
    AimbotRenderer* aimbot = AimbotRenderer.sharedRenderer;
    [aimbot setAttached:NO];
    if (aimbot.stateHandler == _aimbotStateHandler) aimbot.stateHandler = nil;
    if (aimbot.logHandler == _aimbotLogHandler) aimbot.logHandler = nil;
    _aimbotStateHandler = nil;
    _aimbotLogHandler = nil;
    _attached = NO;
    ++_gameGeneration;
    [self.webView.configuration.userContentController removeScriptMessageHandlerForName:PrismBridgeHandlerName];
    if (self.webView.navigationDelegate == self) self.webView.navigationDelegate = nil;
    _ready = NO;
    _installed = NO;
    ++_documentGeneration;
    [_pendingScripts removeAllObjects];
    _pendingBytes = 0;
}

- (void)refreshAttachmentState:(BOOL)publishSnapshot {
    const BOOL attached = memory::moduleBase() != 0;
    if (!publishSnapshot && (!_installed || _attached == attached)) return;
    NSMutableDictionary* state = [@{@"state": attached ? @"attached" : @"detached"} mutableCopy];
    if (!attached) state[@"detail"] = @"RobloxLib is not loaded in this process";
    [self publishEvent:@"onAttachmentStateChange" payload:state];
}

- (void)resetFeatureStates {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self resetFeatureStates]; }); return; }
    [AimbotRenderer.sharedRenderer reset];
    [PrismTriggerbot.sharedController stop];
    [AimbotRenderer.sharedRenderer stop];
    [self resetPlayerActions];
    [self resetLocalPlayerFeatures];
    [self resetFullbright];
    [ESPRenderer.sharedRenderer reset];
    [ESPRenderer.sharedRenderer stop];
}

- (BOOL)registerHandlerForAction:(NSString*)action handler:(PrismDispatchHandler)handler {
    if (!specForAction(action) || !handler) return NO;
    @synchronized (self) { _handlers[action] = [handler copy]; }
    return YES;
}

- (void)removeHandlerForAction:(NSString*)action {
    if (!specForAction(action)) return;
    @synchronized (self) { [_handlers removeObjectForKey:action]; }
}

- (void)dispatchAction:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self dispatchAction:action value:value completion:completion]; });
        return;
    }
    value = value ?: NSNull.null;
    __block BOOL finished = NO;
    PrismDispatchCompletion finish = ^(id result, NSString* error) {
        dispatch_block_t deliver = ^{
            if (finished) return;
            finished = YES;
            if (error.length) {
                [self publishEvent:@"onConsoleLine" payload:@{@"level": @"error", @"message":
                    [NSString stringWithFormat:@"%@: %@", action, error]}];
                if ([action hasPrefix:@"setESP"] || [action isEqual:@"resetESP"])
                    [self publishESPState:ESPRenderer.sharedRenderer.config];
                if ([action hasPrefix:@"setAimbot"] || [action isEqual:@"setFOVColor"] || [action isEqual:@"resetAimbot"])
                    [self publishAimbotState:AimbotRenderer.sharedRenderer.config];
            }
            if (completion) completion(result, error);
        };
        if (NSThread.isMainThread) deliver();
        else dispatch_async(dispatch_get_main_queue(), deliver);
    };
    try {
        @try {
            const auto* spec = specForAction(action);
            if (!spec) { finish(nil, @"Unknown bridge action"); return; }
            if (!validPayload(*spec, value)) {
                finish(nil, [NSString stringWithFormat:@"Invalid payload for %@", action]);
                return;
            }
            [NSNotificationCenter.defaultCenter postNotificationName:PrismDispatchDidReceiveActionNotification
                                                              object:self userInfo:@{@"action": action, @"value": value}];
            PrismDispatchHandler handler;
            @synchronized (self) { handler = _handlers[action]; }
            if (handler) handler(value, finish);
            else if (![self handleBuiltin:action value:value completion:finish])
                finish(nil, [NSString stringWithFormat:@"No native implementation registered for %@", action]);
        } @catch (NSException* exception) {
            finish(nil, exception.reason ?: exception.name);
        }
    } catch (const std::exception& exception) {
        const char* reason = exception.what();
        NSString* message = reason ? [NSString stringWithUTF8String:reason] : nil;
        finish(nil, message ?: @"Native C++ handler failed");
    } catch (...) {
        finish(nil, @"Native C++ handler failed");
    }
}

- (BOOL)handleBuiltin:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion {
    if ([action hasPrefix:@"setTrigger"]) {
        PrismTriggerbot *trigger = PrismTriggerbot.sharedController;
        if ([action isEqual:@"setTriggerbot"]) {
            if ([value boolValue] && !_attached) { completion(nil, @"Not attached"); return YES; }
            NSString *error = [trigger setEnabled:[value boolValue]];
            completion(error ? nil : @"ok", error);
            return YES;
        }
        if ([action isEqual:@"setTriggerMode"]) [trigger setFireMode:value];
        else if ([action isEqual:@"setTriggerCPS"]) [trigger setCPS:[value doubleValue]];
        else if ([action isEqual:@"setTriggerPosition"]) {
            [trigger setPositionX:[value[@"x"] doubleValue] y:[value[@"y"] doubleValue] size:[value[@"size"] doubleValue]];
        } else if ([action isEqual:@"setTriggerClickKey"] && ![value isEqual:@"left_click"]) {
            completion(nil, @"iOS triggerbot uses a touch at the selected coordinates"); return YES;
        }
        completion(@"ok", nil);
        return YES;
    }
    if ([self handleESPAction:action value:value completion:completion]) return YES;
    if ([self handleAimbotAction:action value:value completion:completion]) return YES;
    if ([action isEqual:@"resetFeatureStates"] || [action isEqual:@"resetAllSettings"]) {
        [self resetFeatureStates];
        completion(@"ok", nil);
    } else if ([action isEqual:@"getSystemInfo"]) {
        NSString* version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown";
        completion(@{@"macosVersion": NSProcessInfo.processInfo.operatingSystemVersionString,
                     @"architecture": [NSString stringWithUTF8String:offsets::architecture],
                     @"robloxVersion": version,
                     @"expectedRobloxVersion": [NSString stringWithUTF8String:offsets::roblox_version],
                     @"module": @"RobloxLib"}, nil);
    } else if ([action isEqual:@"attach"]) {
        [self refreshAttachmentState:YES];
        NSString* error = _attached ? nil : @"RobloxLib is not loaded in this process";
        completion(error ? nil : @"ok", error);
    } else if ([action isEqual:@"setFullbright"]) {
        if ([value boolValue] && !_attached) { completion(nil, @"Not attached"); return YES; }
        [self setFullbrightEnabled:[value boolValue] completion:completion];
    } else if ([action isEqual:@"resetLocalPlayer"]) {
        [self resetLocalPlayerFeatures];
        completion(@"ok", nil);
    } else if ([@[@"setNoclip", @"setAntiFling", @"setWalkspeed", @"setJumpPower", @"setGravity"] containsObject:action]) {
        if (!_attached) { completion(nil, @"Not attached"); return YES; }
        [self handleLocalPlayerAction:action value:value completion:completion];
    } else if ([@[@"teleportToPlayer", @"setPlayerSpectate", @"setPlayerHighlight", @"resetPlayerActions"] containsObject:action]) {
        if (!_attached) { completion(nil, @"Not attached"); return YES; }
        [self handlePlayerAction:action value:value completion:completion];
    } else if ([action isEqual:@"getGameInfo"] || [action isEqual:@"getPlayerList"]) {
        if (!_attached) { completion(nil, @"Not attached"); return YES; }
        if ([action isEqual:@"getGameInfo"]) [self getGameInfoWithCompletion:completion];
        else [self getPlayerListWithCompletion:completion];
    } else if ([action isEqual:@"getServerStatus"] || [action isEqual:@"getServerPage"]) {
        if (!_attached) { completion(@{@"notAttached": @YES, @"placeId": @"0"}, nil); return YES; }
        if ([action isEqual:@"getServerStatus"]) [self getServerStatusWithCompletion:completion];
        else [self getServerPage:value completion:completion];
    } else if ([@[@"joinPlaceId", @"joinJobId", @"serverHop", @"rejoinServer", @"joinHigherPopServer", @"joinLowerPopServer"] containsObject:action]) {
        if (!_attached && ![action isEqual:@"joinPlaceId"] && ![action isEqual:@"joinJobId"]) {
            completion(nil, @"Not attached");
            return YES;
        }
        [self handleServerAction:action value:value completion:completion];
    } else if ([@[@"getExplorerTree", @"getExplorerChildren", @"getExplorerDetails", @"writeExplorerProperty"] containsObject:action]) {
        if (!_attached) { completion(nil, @"Not attached"); return YES; }
        [self handleExplorerAction:action value:value completion:completion];
    } else if ([action isEqual:@"readMemoryPath"]) {
        if (!memory::moduleBase()) { completion(nil, @"RobloxLib is not loaded in this process"); return YES; }
        completion(@{@"base": hexAddress(memory::moduleBase()), @"visualEngine": hexAddress(memory::visualEngine()),
                     @"fakeDataModel": hexAddress(memory::fakeDataModel()), @"realDataModel": hexAddress(memory::dataModel()),
                     @"workspace": hexAddress(memory::workspace()), @"offsets": @{
                         @"visualEngine": hexAddress(offsets::VisualEngine::Pointer),
                         @"fakeDataModel": hexAddress(offsets::VisualEngine::FakeDataModel),
                         @"realDataModel": hexAddress(offsets::FakeDataModel::RealDataModel),
                         @"workspace": hexAddress(offsets::DataModel::Workspace)}}, nil);
    } else if ([action isEqual:@"closeWindow"] || [action isEqual:@"minimizeWindow"]) {
        if (!self.closeHandler) completion(nil, @"No overlay close handler is available");
        else { self.closeHandler(); completion(@"ok", nil); }
    } else if ([action isEqual:@"getConsoleLogs"]) {
        completion([_consoleLogs copy], nil);
    } else if ([action isEqual:@"getRobloxLogs"]) {
        completion([_robloxLogs copy], nil);
    } else if ([action isEqual:@"listConfigProfiles"] || [action isEqual:@"saveConfigProfile"] ||
               [action isEqual:@"loadConfigProfile"] || [action isEqual:@"deleteConfigProfile"]) {
        NSUserDefaults* preferences = NSUserDefaults.standardUserDefaults;
        NSDictionary* saved = [preferences dictionaryForKey:profilesKey];
        NSMutableDictionary* profiles = saved ? [saved mutableCopy] : [NSMutableDictionary dictionary];
        if ([action isEqual:@"listConfigProfiles"]) {
            completion([profiles.allKeys sortedArrayUsingSelector:@selector(compare:)], nil);
        } else if ([action isEqual:@"saveConfigProfile"]) {
            NSData* data = JSONData(value[@"state"], profileLimit);
            NSUInteger total = data.length;
            for (NSString* name in profiles) {
                if (![name isEqual:value[@"name"]] && [profiles[name] isKindOfClass:NSData.class]) total += [profiles[name] length];
            }
            if (!data || total > 8 * profileLimit || (profiles.count >= 128 && !profiles[value[@"name"]])) {
                completion(nil, @"Profile storage limit exceeded");
            } else {
                profiles[value[@"name"]] = data;
                [preferences setObject:profiles forKey:profilesKey];
                completion(@"ok", nil);
            }
        } else if ([action isEqual:@"loadConfigProfile"]) {
            id data = profiles[value];
            id state = [data isKindOfClass:NSData.class] && [data length] <= profileLimit ?
                [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (!validState(state)) completion(nil, @"Profile is missing or invalid");
            else completion(state, nil);
        } else {
            if (!profiles[value]) completion(nil, @"Profile does not exist");
            else { [profiles removeObjectForKey:value]; [preferences setObject:profiles forKey:profilesKey]; completion(@"ok", nil); }
        }
    } else {
        return NO;
    }
    return YES;
}

- (void)publishESPState:(ESPConfig)config {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self publishESPState:config]; }); return; }
    if (!_installed) return;
    [self publishEvent:@"onESPState" payload:espState(config, ESPRenderer.sharedRenderer, ++_espRevision)];
}

- (void)publishAimbotState:(AimbotConfig)config {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self publishAimbotState:config]; }); return; }
    if (!_installed) return;
    [self publishEvent:@"onAimbotState" payload:aimbotState(config, AimbotRenderer.sharedRenderer, ++_aimbotRevision)];
}

- (BOOL)handleAimbotAction:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion {
    if (![action hasPrefix:@"setAimbot"] && ![action isEqual:@"setFOVColor"] &&
        ![action isEqual:@"getAimbotState"] && ![action isEqual:@"resetAimbot"]) return NO;
    AimbotRenderer* renderer = AimbotRenderer.sharedRenderer;
    if ([action isEqual:@"getAimbotState"]) {
        completion(aimbotState(renderer.config, renderer, _aimbotRevision), nil);
        return YES;
    }
    if ([action isEqual:@"resetAimbot"]) {
        [renderer reset];
        completion(@"ok", nil);
        return YES;
    }
    if ([action isEqual:@"setAimbot"] && [value boolValue] && !_attached) {
        completion(nil, @"Not attached");
        return YES;
    }
    AimbotConfig config = renderer.config;
    const char* name = action.UTF8String;
    for (const auto& setting : aimbotBooleanSettings) {
        if (std::strcmp(name, setting.action) != 0) continue;
        config.*setting.field = [value boolValue];
        renderer.config = config;
        completion(@"ok", nil);
        return YES;
    }
    for (const auto& setting : aimbotNumberSettings) {
        if (std::strcmp(name, setting.action) != 0) continue;
        config.*setting.field = [value floatValue];
        renderer.config = config;
        completion(@"ok", nil);
        return YES;
    }
    if ([action isEqual:@"setAimbotDelay"]) config.lockDelayMS = [value integerValue];
    else if ([action isEqual:@"setAimbotMode"]) { completion(@"ok", nil); return YES; }
    else if ([action isEqual:@"setAimbotAimType"])
        config.aimType = [value isEqual:@"closest_to_player"] ? AB_AimTypeClosestToPlayer : AB_AimTypeClosestToViewportCenter;
    else if ([action isEqual:@"setAimbotTargetPart"]) {
        config.randomAimPart = [value isEqual:@"random"];
        if (!config.randomAimPart) config.targetPart = static_cast<AB_TargetPart>([@[@"head", @"torso", @"arms", @"legs"] indexOfObject:value]);
    } else if ([action isEqual:@"setFOVColor"]) {
        const ESPColor color = espColorValue(value);
        config.fovR = color.r; config.fovG = color.g; config.fovB = color.b;
    } else return NO;
    renderer.config = config;
    completion(@"ok", nil);
    return YES;
}

- (BOOL)handleESPAction:(NSString*)action value:(id)value completion:(PrismDispatchCompletion)completion {
    if (![action hasPrefix:@"setESP"] && ![action isEqual:@"getESPState"] && ![action isEqual:@"resetESP"]) return NO;
    ESPRenderer* renderer = ESPRenderer.sharedRenderer;
    if ([action isEqual:@"getESPState"]) {
        completion(espState(renderer.config, renderer, _espRevision), nil);
        return YES;
    }
    if ([action isEqual:@"resetESP"]) {
        [renderer reset];
        [renderer stop];
        completion(@"ok", nil);
        return YES;
    }
    const char* name = action.UTF8String;
    ESPConfig config = renderer.config;
    for (const auto& setting : espBooleanSettings) {
        if (std::strcmp(name, setting.action) != 0) continue;
        config.*setting.field = [value boolValue];
        renderer.config = config;
        completion(@"ok", nil);
        return YES;
    }
    for (const auto& setting : espNumberSettings) {
        if (std::strcmp(name, setting.action) != 0) continue;

        config.*setting.field = static_cast<float>([value doubleValue] / setting.bridgeScale);
        renderer.config = config;
        completion(@"ok", nil);
        return YES;
    }
    for (const auto& setting : espColorSettings) {
        if (std::strcmp(name, setting.action) != 0) continue;
        config.*setting.field = espColorValue(value);
        renderer.config = config;
        completion(@"ok", nil);
        return YES;
    }
    if ([action isEqual:@"setESPEnemyColor"] || [action isEqual:@"setESPAllyColor"]) {
        const ESPColor color = espColorValue(value);
        if ([action isEqual:@"setESPEnemyColor"]) { config.enemyR = color.r; config.enemyG = color.g; config.enemyB = color.b; }
        else { config.allyR = color.r; config.allyG = color.g; config.allyB = color.b; }
    } else if ([action isEqual:@"setESPColorMode"]) {
        config.teamColors = [value isEqual:@"team"];
    } else if ([action isEqual:@"setESPTracerPosition"]) {
        config.tracerPosition = static_cast<int>([@[@"bottom", @"middle", @"top"] indexOfObject:value]);
    } else {
        return NO;
    }
    renderer.config = config;
    completion(@"ok", nil);
    return YES;
}

- (BOOL)isTrustedURL:(NSURL*)url {
    if (!url) return NO;
    if (!self.trustedPageURL) return [url.absoluteString isEqual:@"about:blank"];
    if ([self.trustedPageURL.scheme.lowercaseString isEqual:PrismResourceScheme]) {
        return [url.scheme.lowercaseString isEqual:PrismResourceScheme] &&
            [url.host.lowercaseString isEqual:@"overlay"] &&
            [self.trustedPageURL.host.lowercaseString isEqual:@"overlay"] &&
            !url.user && !url.password && !url.port && !url.query && !url.hasDirectoryPath &&
            [url.path isEqual:@"/index.html"] && [url.path isEqual:self.trustedPageURL.path];
    }
    NSString* host = url.host.lowercaseString ?: @"";
    NSString* trustedHost = self.trustedPageURL.host.lowercaseString ?: @"";
    if ([host isEqual:@"localhost"]) host = @"";
    if ([trustedHost isEqual:@"localhost"]) trustedHost = @"";
    return url.isFileURL && self.trustedPageURL.isFileURL &&
        [host isEqual:trustedHost] &&
        [url.path.stringByStandardizingPath.stringByResolvingSymlinksInPath
            isEqual:self.trustedPageURL.path.stringByStandardizingPath.stringByResolvingSymlinksInPath];
}

- (void)userContentController:(WKUserContentController*)controller didReceiveScriptMessage:(WKScriptMessage*)message {
    if (!_installed || controller != self.webView.configuration.userContentController ||
        ![message.name isEqual:PrismBridgeHandlerName] || message.webView != self.webView || !message.frameInfo.isMainFrame ||
        ![self isTrustedURL:message.frameInfo.request.URL ?: self.webView.URL]) return;
    id body = message.body;
    if (![body isKindOfClass:NSDictionary.class] || !isText(body[@"action"], 1, 128)) {
        [self replyToAction:@"invalid" result:nil error:@"Malformed bridge message" context:nil];
        return;
    }
    NSString* action = body[@"action"];
    id value = body[@"value"] ?: NSNull.null;
    NSString* context = nil;
    if (([action isEqual:@"getExplorerChildren"] || [action isEqual:@"getExplorerDetails"]) && isAddress(value)) context = value;
    else if ([action isEqual:@"writeExplorerProperty"] && [value isKindOfClass:NSDictionary.class] && isAddress(value[@"instanceAddress"]))
        context = value[@"instanceAddress"];
    else if ([@[@"getServerPage", @"joinPlaceId", @"joinJobId", @"serverHop", @"rejoinServer", @"joinHigherPopServer", @"joinLowerPopServer"] containsObject:action] &&
             [value isKindOfClass:NSDictionary.class] && isText(value[@"requestId"], 1, 80)) context = value[@"requestId"];
    else if (([action hasPrefix:@"setESP"] || [action isEqual:@"resetESP"] || [action hasPrefix:@"setAimbot"] ||
              [action isEqual:@"setFOVColor"] || [action isEqual:@"resetAimbot"] ||
              [@[@"getGameInfo", @"getPlayerList", @"getServerStatus", @"teleportToPlayer", @"setPlayerSpectate",
                  @"setPlayerHighlight", @"resetPlayerActions"] containsObject:action]) && isText(body[@"requestId"], 1, 80))
        context = body[@"requestId"];
    NSUInteger document = _documentGeneration;
    NSUInteger game = _gameGeneration;
    [self dispatchAction:action value:value completion:^(id result, NSString* error) {
        if (document != self->_documentGeneration || ([gameActions() containsObject:action] && game != self->_gameGeneration)) return;
        [self replyToAction:action result:result error:error context:context];
    }];
}

- (void)replyToAction:(NSString*)action result:(id)result error:(NSString*)error context:(NSString*)context {
    NSString* text;
    if (error.length) {
        if ([JSONActions() containsObject:action]) {
            BOOL mutation = [action isEqual:@"writeExplorerProperty"];
            text = JSONText(mutation ? @{@"ok": @NO, @"error": error} : @{@"error": error});
        } else {
            text = [@"error: " stringByAppendingString:error];
        }
    } else {
        text = [result isKindOfClass:NSString.class] ? result : result ? JSONText(result) : @"ok";
    }
    if (!text || !JSONData(@[action, text, context ?: NSNull.null], replyLimit)) {
        NSString* failure = @"Native response is not bounded JSON";
        if ([JSONActions() containsObject:action]) {
            BOOL mutation = [action isEqual:@"writeExplorerProperty"];
            text = JSONText(mutation ? @{@"ok": @NO, @"error": failure} : @{@"error": failure});
        } else {
            text = [@"error: " stringByAppendingString:failure];
        }
    }
    [self enqueueCallback:@"onBridgeResponse" arguments:@[action, text, context ?: NSNull.null]];
}

- (void)publishEvent:(NSString*)callback payload:(id)payload {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self publishEvent:callback payload:payload]; }); return; }
    BOOL valid = NO;
    if ([@[@"onNativeAimbotFOVToggle", @"onNativeAimbotToggle", @"onNativeTriggerbotToggle", @"onFullbrightState"] containsObject:callback]) {
        valid = isBoolean(payload);
    } else if ([callback isEqual:@"onESPState"] || [callback isEqual:@"onAimbotState"]) {
        valid = [payload isKindOfClass:NSDictionary.class] && isBoolean(payload[@"enabled"]) &&
            isBoolean(payload[@"available"]) && isBoolean(payload[@"running"]) && isNumber(payload[@"revision"]) &&
            [payload[@"revision"] doubleValue] >= 0 && validState(payload);
    } else if ([callback isEqual:@"onPlayerActionsState"]) {
        valid = validPlayerActionsState(payload);
    } else if ([callback isEqual:@"onConsoleClear"]) {
        valid = payload == nil || payload == NSNull.null;
        if (valid) [_consoleLogs removeAllObjects];
    } else if ([callback isEqual:@"onConsoleLine"] || [callback isEqual:@"onRobloxLogLine"]) {
        valid = [payload isKindOfClass:NSDictionary.class] && isText(payload[@"message"], 0, 2048) &&
            (!payload[@"level"] || isText(payload[@"level"], 0, 32)) && (!payload[@"time"] || isText(payload[@"time"], 0, 64));
        if (valid) {
            NSMutableDictionary* entry = [payload mutableCopy];
            if (!entry[@"time"]) {
                NSDateFormatter* formatter = [NSDateFormatter new];
                formatter.dateFormat = @"HH:mm:ss";
                entry[@"time"] = [formatter stringFromDate:NSDate.date];
            }
            if (!entry[@"level"]) entry[@"level"] = @"info";
            NSMutableArray* logs = [callback isEqual:@"onConsoleLine"] ? _consoleLogs : _robloxLogs;
            [logs addObject:[entry copy]];
            if (logs.count > 1000) [logs removeObjectAtIndex:0];
            payload = entry;
        }
    } else if ([callback isEqual:@"onConsolePrompt"]) {
        valid = [payload isKindOfClass:NSDictionary.class] && isText(payload[@"user"], 1, 128) &&
            isText(payload[@"host"], 1, 128) && (!payload[@"cwd"] || isText(payload[@"cwd"], 0, 4096));
    } else if ([callback isEqual:@"onGameChanged"]) {
        valid = [payload isKindOfClass:NSDictionary.class] && JSONData(payload, profileLimit) != nil;
        if (valid) { ++_gameGeneration; [self resetPlayerActions]; [PrismTriggerbot.sharedController stop]; }
    } else if ([callback isEqual:@"onAttachmentStateChange"]) {
        valid = [payload isKindOfClass:NSDictionary.class] && isText(payload[@"state"], 1, 32) &&
            (!payload[@"detail"] || isText(payload[@"detail"], 0, 2048));
        if (valid && ![@[@"checking", @"attaching"] containsObject:payload[@"state"]]) {
            BOOL attached = [payload[@"state"] isEqual:@"attached"];
            if (!attached) {
                [PrismTriggerbot.sharedController stop];
                [AimbotRenderer.sharedRenderer disable];
                [self resetPlayerActions];
                [self resetLocalPlayerFeatures];
                [self resetFullbright];
            }
            if (_attached != attached) { ++_gameGeneration; _attached = attached; }
            [ESPRenderer.sharedRenderer setAttached:attached];
            [AimbotRenderer.sharedRenderer setAttached:attached];
        }
    }
    if (!valid) return;
    [self enqueueCallback:callback arguments:[callback isEqual:@"onConsoleClear"] ? @[] : @[payload ?: NSNull.null]];
}

- (void)enqueueCallback:(NSString*)callback arguments:(NSArray*)arguments {
    if (!self.webView) return;
    NSString* name = JSONText(callback);
    NSString* values = JSONText(arguments);
    if (!name || !values) return;
    NSString* script = [NSString stringWithFormat:
        @"(()=>{const callback=window[%@];if(typeof callback==='function'){callback.apply(window,%@);return true;}return false;})()", name, values];
    if (_ready) {
        [self evaluateCallback:script];
    } else {
        NSUInteger bytes = [script lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        while (_pendingScripts.count && (_pendingScripts.count >= 256 || _pendingBytes + bytes > 8 * profileLimit)) {
            _pendingBytes -= [_pendingScripts.firstObject lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            [_pendingScripts removeObjectAtIndex:0];
        }
        [_pendingScripts addObject:script];
        _pendingBytes += bytes;
    }
}

- (void)evaluateCallback:(NSString*)script {
    [self.webView evaluateJavaScript:script completionHandler:^(id result, NSError* error) {
        if (error) NSLog(@"[PrismDispatcher] JavaScript callback failed: %@", error.localizedDescription);
    }];
}

- (void)webView:(WKWebView*)webView decidePolicyForNavigationAction:(WKNavigationAction*)navigationAction
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL allowed = !navigationAction.targetFrame.isMainFrame || [self isTrustedURL:navigationAction.request.URL];
    decisionHandler(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView*)webView didStartProvisionalNavigation:(WKNavigation*)navigation {
    if (webView != self.webView) return;
    ++_documentGeneration;
    _ready = NO;
    [_pendingScripts removeAllObjects];
    _pendingBytes = 0;
    [PrismTriggerbot.sharedController stop];
}

- (void)webView:(WKWebView*)webView didFinishNavigation:(WKNavigation*)navigation {
    if (webView != self.webView || ![self isTrustedURL:webView.URL]) return;
    _ready = YES;
    NSArray* pending = [_pendingScripts copy];
    [_pendingScripts removeAllObjects];
    _pendingBytes = 0;
    for (NSString* script in pending) [self evaluateCallback:script];
}

@end
