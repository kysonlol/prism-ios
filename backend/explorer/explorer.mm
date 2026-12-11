#import "../dispatch/PrismDispatcher.h"
#include "../memory/memory.h"

#include <array>
#include <charconv>
#include <cmath>
#include <limits>

namespace {
    using Address = memory::Address;

    enum class Kind {
        Boolean, Flag, Float, Double, Int32, Int64, UInt64,
        Enum8, Enum16, Enum32, String, Pointer, Vector2, Vector3, Color3, UDim2, CFrame
    };
    enum class Root { Instance, Primitive, World };

    struct Property {
        const char *className;
        const char *group;
        const char *label;
        Address offset;
        Kind kind;
        Root root = Root::Instance;
        Address mask = 0;
        bool writable = true;
    };

    constexpr Property properties[] = {
        {"DataModel", "Game", "PlaceId", offsets::DataModel::PlaceId, Kind::UInt64, Root::Instance, 0, false},
        {"DataModel", "Game", "GameId", offsets::DataModel::GameId, Kind::UInt64, Root::Instance, 0, false},
        {"DataModel", "Game", "CreatorId", offsets::DataModel::CreatorId, Kind::UInt64, Root::Instance, 0, false},
        {"DataModel", "Game", "JobId", offsets::DataModel::JobId, Kind::String},
        {"DataModel", "Game", "Workspace", offsets::DataModel::Workspace, Kind::Pointer},
        {"Model", "Data", "PrimaryPart", offsets::Model::PrimaryPart, Kind::Pointer},
        {"BasePart", "Appearance", "Color", offsets::BasePart::Color3, Kind::Color3},
        {"BasePart", "Appearance", "Material", offsets::Primitive::Material, Kind::Enum16, Root::Primitive},
        {"BasePart", "Appearance", "Reflectance", offsets::BasePart::Reflectance, Kind::Float},
        {"BasePart", "Appearance", "Transparency", offsets::BasePart::Transparency, Kind::Float},
        {"BasePart", "Appearance", "CastShadow", offsets::BasePart::CastShadow, Kind::Boolean},
        {"BasePart", "Appearance", "Locked", offsets::BasePart::Locked, Kind::Boolean},
        {"BasePart", "Appearance", "Massless", offsets::BasePart::Massless, Kind::Boolean},
        {"BasePart", "Appearance", "Shape", offsets::BasePart::Shape, Kind::Enum8},
        {"BasePart", "Transform", "Position", offsets::Primitive::Position, Kind::Vector3, Root::Primitive},
        {"BasePart", "Transform", "Size", offsets::Primitive::Size, Kind::Vector3, Root::Primitive},
        {"BasePart", "Transform", "CFrame", offsets::Primitive::CFrame, Kind::CFrame, Root::Primitive},
        {"BasePart", "Behavior", "Anchored", offsets::Primitive::PrimitiveFlags, Kind::Flag, Root::Primitive, offsets::PrimitiveFlags::Anchored},
        {"BasePart", "Behavior", "CanCollide", offsets::Primitive::PrimitiveFlags, Kind::Flag, Root::Primitive, offsets::PrimitiveFlags::CanCollide},
        {"BasePart", "Behavior", "CanTouch", offsets::Primitive::PrimitiveFlags, Kind::Flag, Root::Primitive, offsets::PrimitiveFlags::CanTouch},
        {"BasePart", "Behavior", "CanQuery", offsets::Primitive::PrimitiveFlags, Kind::Flag, Root::Primitive, offsets::PrimitiveFlags::CanQuery},
        {"Humanoid", "Humanoid", "Health", offsets::Humanoid::Health, Kind::Float},
        {"Humanoid", "Humanoid", "MaxHealth", offsets::Humanoid::MaxHealth, Kind::Float},
        {"Humanoid", "Humanoid", "WalkSpeed", offsets::Humanoid::WalkSpeed, Kind::Float},
        {"Humanoid", "Humanoid", "JumpPower", offsets::Humanoid::JumpPower, Kind::Float},
        {"Humanoid", "Humanoid", "JumpHeight", offsets::Humanoid::JumpHeight, Kind::Float},
        {"Humanoid", "Humanoid", "HipHeight", offsets::Humanoid::HipHeight, Kind::Float},
        {"Humanoid", "Humanoid", "MaxSlopeAngle", offsets::Humanoid::MaxSlopeAngle, Kind::Float},
        {"Humanoid", "Humanoid", "HealthDisplayDistance", offsets::Humanoid::HealthDisplayDistance, Kind::Float},
        {"Humanoid", "Humanoid", "NameDisplayDistance", offsets::Humanoid::NameDisplayDistance, Kind::Float},
        {"Humanoid", "Humanoid", "UseJumpPower", offsets::Humanoid::UseJumpPower, Kind::Boolean},
        {"Humanoid", "Humanoid", "AutoRotate", offsets::Humanoid::AutoRotate, Kind::Boolean},
        {"Humanoid", "Humanoid", "AutoJumpEnabled", offsets::Humanoid::AutoJumpEnabled, Kind::Boolean},
        {"Humanoid", "Humanoid", "Sit", offsets::Humanoid::Sit, Kind::Boolean},
        {"Humanoid", "Humanoid", "BreakJointsOnDeath", offsets::Humanoid::BreakJointsOnDeath, Kind::Boolean},
        {"Humanoid", "Humanoid", "RequiresNeck", offsets::Humanoid::RequiresNeck, Kind::Boolean},
        {"Humanoid", "Humanoid", "AutomaticScalingEnabled", offsets::Humanoid::AutomaticScalingEnabled, Kind::Boolean},
        {"Humanoid", "Humanoid", "EvaluateStateMachine", offsets::Humanoid::EvaluateStateMachine, Kind::Boolean},
        {"Humanoid", "Humanoid", "RigType", offsets::Humanoid::RigType, Kind::Enum8},
        {"Humanoid", "Humanoid", "CameraOffset", offsets::Humanoid::CameraOffset, Kind::Vector3},
        {"Humanoid", "Humanoid", "WalkToPoint", offsets::Humanoid::WalkToPoint, Kind::Vector3},
        {"Humanoid", "Humanoid", "TargetPoint", offsets::Humanoid::TargetPoint, Kind::Vector3},
        {"Camera", "Camera", "FieldOfView", offsets::Camera::FieldOfView, Kind::Float},
        {"Camera", "Camera", "Position", offsets::Camera::Position, Kind::Vector3},
        {"Camera", "Camera", "CFrame", offsets::Camera::CFrame, Kind::CFrame},
        {"Camera", "Camera", "ViewportSize", offsets::Camera::ViewportSize, Kind::Vector2, Root::Instance, 0, false},
        {"Lighting", "World", "Ambient", offsets::Lighting::Ambient, Kind::Color3},
        {"Lighting", "World", "OutdoorAmbient", offsets::Lighting::OutdoorAmbient, Kind::Color3},
        {"Lighting", "World", "ColorShift_Top", offsets::Lighting::ColorShift_Top, Kind::Color3},
        {"Lighting", "World", "ColorShift_Bottom", offsets::Lighting::ColorShift_Bottom, Kind::Color3},
        {"Lighting", "World", "FogColor", offsets::Lighting::FogColor, Kind::Color3},
        {"Lighting", "World", "FogStart", offsets::Lighting::FogStart, Kind::Float},
        {"Lighting", "World", "FogEnd", offsets::Lighting::FogEnd, Kind::Float},
        {"Lighting", "Lighting", "ClockTime", offsets::Lighting::ClockTime, Kind::Float},
        {"Lighting", "Lighting", "Brightness", offsets::Lighting::Brightness, Kind::Float},
        {"Lighting", "Lighting", "ShadowSoftness", offsets::Lighting::ShadowSoftness, Kind::Float},
        {"Lighting", "Lighting", "ExposureCompensation", offsets::Lighting::ExposureCompensation, Kind::Float},
        {"Lighting", "Lighting", "EnvironmentDiffuseScale", offsets::Lighting::EnvironmentDiffuseScale, Kind::Float},
        {"Lighting", "Lighting", "EnvironmentSpecularScale", offsets::Lighting::EnvironmentSpecularScale, Kind::Float},
        {"Lighting", "Lighting", "Sky", offsets::Lighting::Sky, Kind::Pointer},
        {"Lighting", "Lighting", "Atmosphere", offsets::Lighting::Atmosphere, Kind::Pointer},
        {"Atmosphere", "Atmosphere", "Color", offsets::Atmosphere::Color, Kind::Color3},
        {"Atmosphere", "Atmosphere", "Decay", offsets::Atmosphere::Decay, Kind::Color3},
        {"Atmosphere", "Atmosphere", "Density", offsets::Atmosphere::Density, Kind::Float},
        {"Atmosphere", "Atmosphere", "Offset", offsets::Atmosphere::Offset, Kind::Float},
        {"Atmosphere", "Atmosphere", "Glare", offsets::Atmosphere::Glare, Kind::Float},
        {"Atmosphere", "Atmosphere", "Haze", offsets::Atmosphere::Haze, Kind::Float},
        {"BloomEffect", "BloomEffect", "Intensity", offsets::BloomEffect::Intensity, Kind::Float},
        {"BloomEffect", "BloomEffect", "Size", offsets::BloomEffect::Size, Kind::Float},
        {"BloomEffect", "BloomEffect", "Threshold", offsets::BloomEffect::Threshold, Kind::Float},
        {"Sky", "Sky", "StarCount", offsets::Sky::StarCount, Kind::Int32},
        {"Sky", "Sky", "SunAngularSize", offsets::Sky::SunAngularSize, Kind::Float},
        {"Sky", "Sky", "MoonAngularSize", offsets::Sky::MoonAngularSize, Kind::Float},
        {"Sky", "Sky", "SkyboxOrientation", offsets::Sky::SkyboxOrientation, Kind::Vector3},
        {"Sky", "Sky", "SunTextureId", offsets::Sky::SunTextureId, Kind::String},
        {"Sky", "Sky", "MoonTextureId", offsets::Sky::MoonTextureId, Kind::String},
        {"Sky", "Sky", "SkyboxBk", offsets::Sky::SkyboxBk, Kind::String},
        {"Sky", "Sky", "SkyboxDn", offsets::Sky::SkyboxDn, Kind::String},
        {"Sky", "Sky", "SkyboxFt", offsets::Sky::SkyboxFt, Kind::String},
        {"Sky", "Sky", "SkyboxLf", offsets::Sky::SkyboxLf, Kind::String},
        {"Sky", "Sky", "SkyboxRt", offsets::Sky::SkyboxRt, Kind::String},
        {"Sky", "Sky", "SkyboxUp", offsets::Sky::SkyboxUp, Kind::String},
        {"GuiObject", "Layout", "Size", offsets::GuiObject::Size, Kind::UDim2},
        {"GuiObject", "Layout", "Position", offsets::GuiObject::Position, Kind::UDim2},
        {"GuiObject", "Layout", "AnchorPoint", offsets::GuiObject::AnchorPoint, Kind::Vector2},
        {"GuiObject", "Layout", "Rotation", offsets::GuiObject::Rotation, Kind::Float},
        {"GuiObject", "Layout", "ZIndex", offsets::GuiObject::ZIndex, Kind::Int32},
        {"GuiObject", "Layout", "LayoutOrder", offsets::GuiObject::LayoutOrder, Kind::Int32},
        {"GuiObject", "Layout", "AutomaticSize", offsets::GuiObject::AutomaticSize, Kind::Enum32},
        {"GuiObject", "Appearance", "BackgroundColor3", offsets::GuiObject::BackgroundColor3, Kind::Color3},
        {"GuiObject", "Appearance", "BackgroundTransparency", offsets::GuiObject::BackgroundTransparency, Kind::Float},
        {"GuiObject", "Appearance", "BorderColor3", offsets::GuiObject::BorderColor3, Kind::Color3},
        {"GuiObject", "Appearance", "BorderSizePixel", offsets::GuiObject::BorderSizePixel, Kind::Int32},
        {"GuiObject", "Appearance", "BorderMode", offsets::GuiObject::BorderMode, Kind::Enum32},
        {"GuiObject", "Behavior", "Visible", offsets::GuiObject::Visible, Kind::Boolean},
        {"GuiObject", "Behavior", "Active", offsets::GuiObject::Active, Kind::Boolean},
        {"GuiObject", "Behavior", "Selectable", offsets::GuiObject::Selectable, Kind::Boolean},
        {"GuiObject", "Behavior", "Interactable", offsets::GuiObject::Interactable, Kind::Boolean},
        {"GuiObject", "Behavior", "ClipsDescendants", offsets::GuiObject::ClipsDescendants, Kind::Boolean},
        {"GuiObject", "Absolute", "AbsolutePosition", offsets::GuiBase2D::AbsolutePosition, Kind::Vector2, Root::Instance, 0, false},
        {"GuiObject", "Absolute", "AbsoluteSize", offsets::GuiBase2D::AbsoluteSize, Kind::Vector2, Root::Instance, 0, false},
        {"GuiObject", "Absolute", "AbsoluteRotation", offsets::GuiBase2D::AbsoluteRotation, Kind::Float, Root::Instance, 0, false},
        {"Players", "Players", "LocalPlayer", offsets::Players::LocalPlayer, Kind::Pointer},
        {"Player", "Player", "UserId", offsets::Player::UserId, Kind::UInt64, Root::Instance, 0, false},
        {"Player", "Player", "AccountAge", offsets::Player::AccountAge, Kind::Int32, Root::Instance, 0, false},
        {"Player", "Player", "DisplayName", offsets::Player::DisplayName, Kind::String},
        {"Player", "Player", "LocaleId", offsets::Player::LocaleId, Kind::String},
        {"Player", "Player", "Team", offsets::Player::Team, Kind::Pointer},
        {"Player", "Player", "Character", offsets::Player::ModelInstance, Kind::Pointer},
        {"Player", "Name Display", "HealthDisplayDistance", offsets::Player::HealthDisplayDistance, Kind::Float},
        {"Player", "Name Display", "NameDisplayDistance", offsets::Player::NameDisplayDistance, Kind::Float},
        {"Player", "Name Display", "TeamColor", offsets::Player::TeamColor, Kind::Int32, Root::Instance, 0, false},
        {"Tool", "Tool", "Tooltip", offsets::Tool::Tooltip, Kind::String},
        {"Tool", "Tool", "Enabled", offsets::Tool::Enabled, Kind::Boolean},
        {"Tool", "Tool", "CanBeDropped", offsets::Tool::CanBeDropped, Kind::Boolean},
        {"Tool", "Tool", "ManualActivationOnly", offsets::Tool::ManualActivationOnly, Kind::Boolean},
        {"Tool", "Tool", "RequiresHandle", offsets::Tool::RequiresHandle, Kind::Boolean},
        {"Tool", "Tool", "Grip", offsets::Tool::Grip, Kind::CFrame},
        {"Tool", "Tool", "GripPos", offsets::Tool::GripPos, Kind::Vector3},
        {"ProximityPrompt", "ProximityPrompt", "ActionText", offsets::ProximityPrompt::ActionText, Kind::String},
        {"ProximityPrompt", "ProximityPrompt", "ObjectText", offsets::ProximityPrompt::ObjectText, Kind::String},
        {"ProximityPrompt", "ProximityPrompt", "HoldDuration", offsets::ProximityPrompt::HoldDuration, Kind::Float},
        {"ProximityPrompt", "ProximityPrompt", "MaxActivationDistance", offsets::ProximityPrompt::MaxActivationDistance, Kind::Float},
        {"ProximityPrompt", "ProximityPrompt", "KeyboardKeyCode", offsets::ProximityPrompt::KeyboardKeyCode, Kind::Int32},
        {"ProximityPrompt", "ProximityPrompt", "Enabled", offsets::ProximityPrompt::Enabled, Kind::Boolean},
        {"ProximityPrompt", "ProximityPrompt", "RequiresLineOfSight", offsets::ProximityPrompt::RequiresLineOfSight, Kind::Boolean},
        {"Workspace", "Workspace", "CurrentCamera", offsets::Workspace::CurrentCamera, Kind::Pointer},
        {"Workspace", "Workspace", "ReadOnlyGravity", offsets::Workspace::ReadOnlyGravity, Kind::Float, Root::Instance, 0, false},
        {"Workspace", "Workspace", "World", offsets::Workspace::World, Kind::Pointer},
        {"Workspace", "Workspace", "Gravity", offsets::World::Gravity, Kind::Float, Root::World},
        {"Terrain", "Terrain", "WaterColor", offsets::Terrain::WaterColor, Kind::Color3},
        {"Terrain", "Terrain", "WaterTransparency", offsets::Terrain::WaterTransparency, Kind::Float},
        {"Terrain", "Terrain", "WaterReflectance", offsets::Terrain::WaterReflectance, Kind::Float},
        {"Terrain", "Terrain", "WaterWaveSize", offsets::Terrain::WaterWaveSize, Kind::Float},
        {"Terrain", "Terrain", "WaterWaveSpeed", offsets::Terrain::WaterWaveSpeed, Kind::Float},
        {"Terrain", "Terrain", "GrassLength", offsets::Terrain::GrassLength, Kind::Float},
        {"Team", "Team", "TeamColor", offsets::Team::TeamColor, Kind::Int32, Root::Instance, 0, false},
        {"MeshPart", "Mesh", "MeshId", offsets::MeshPart::MeshId, Kind::String},
        {"MeshPart", "Mesh", "TextureId", offsets::MeshPart::TextureId, Kind::String},
        {"CharacterMesh", "Mesh", "MeshId", offsets::CharacterMesh::MeshId, Kind::String},
        {"CharacterMesh", "Mesh", "BaseTextureId", offsets::CharacterMesh::BaseTextureId, Kind::String},
        {"CharacterMesh", "Mesh", "OverlayTextureId", offsets::CharacterMesh::OverlayTextureId, Kind::String},
        {"CharacterMesh", "Mesh", "BodyPart", offsets::CharacterMesh::BodyPart, Kind::Enum32},
        {"BoolValue", "Value", "Value", offsets::Value::Value, Kind::Boolean},
        {"IntValue", "Value", "Value", offsets::Value::Value, Kind::Int64},
        {"NumberValue", "Value", "Value", offsets::Value::Value, Kind::Double},
        {"StringValue", "Value", "Value", offsets::Value::Value, Kind::String},
        {"ObjectValue", "Value", "Value", offsets::Value::Value, Kind::Pointer},
        {"Vector3Value", "Value", "Value", offsets::Value::Value, Kind::Vector3},
        {"Color3Value", "Value", "Value", offsets::Value::Value, Kind::Color3},
        {"CFrameValue", "Value", "Value", offsets::Value::Value, Kind::CFrame},
        {"BrickColorValue", "Value", "Value", offsets::Value::Value, Kind::Int32, Root::Instance, 0, false}
    };

    struct UDim2 {
        float scaleX;
        std::int32_t offsetX;
        float scaleY;
        std::int32_t offsetY;
    };
    static_assert(sizeof(UDim2) == 16, "UDim2 storage must contain two float/int32 pairs");

    bool isClass(const std::string& name, std::initializer_list<const char *> classes) {
        for (const char *candidate : classes) if (name == candidate) return true;
        return false;
    }

    bool appliesTo(const Property& property, const std::string& name) {
        if (name == property.className) return true;
        if (std::strcmp(property.className, "BasePart") == 0) {
            return isClass(name, {"Part", "MeshPart", "TrussPart", "WedgePart", "CornerWedgePart",
                "SpawnLocation", "Seat", "VehicleSeat", "SkateboardPlatform", "Platform",
                "UnionOperation", "NegateOperation", "IntersectOperation", "PartOperation", "FormFactorPart"});
        }
        if (std::strcmp(property.className, "GuiObject") == 0) {
            return isClass(name, {"Frame", "ScrollingFrame", "CanvasGroup", "TextLabel", "TextButton",
                "TextBox", "ImageLabel", "ImageButton", "ViewportFrame", "VideoFrame"});
        }
        return false;
    }

    NSString *text(const std::string& value) {
        return [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
    }

    NSString *hex(Address value) {
        return [NSString stringWithFormat:@"0x%llx", static_cast<unsigned long long>(value)];
    }

    NSString *number(double value, bool single = true) {
        if (!std::isfinite(value)) return nil;
        return [NSString stringWithFormat:single ? @"%.9g" : @"%.17g", value == 0 ? 0 : value];
    }

    Address propertyRoot(Address instance, const Property& property) {
        if (property.root == Root::Primitive) return memory::primitive(instance);
        if (property.root == Root::World) return memory::resolve(instance, {offsets::Workspace::World});
        return instance;
    }

    const char *writeType(const Property& property) {
        if (!property.writable) return nullptr;
        switch (property.kind) {
            case Kind::Boolean: return "bool";
            case Kind::Flag: return "boolflag";
            case Kind::Float: return "float";
            case Kind::Double: return "double";
            case Kind::Int32: return "int32";
            case Kind::Int64: return "int64";
            case Kind::UInt64: return "uint64";
            case Kind::Vector2: return "vector2";
            case Kind::Vector3: return "vector3";
            case Kind::Color3: return "color3";
            case Kind::UDim2: return "udim2";
            case Kind::CFrame: return "cframe";
            default: return nullptr;
        }
    }

    NSUInteger flagBit(Address mask) {
        NSUInteger bit = 0;
        while (mask > 1) { mask >>= 1; ++bit; }
        return bit;
    }

    NSString *enumName(const Property& property, std::uint32_t value) {
        if (std::strcmp(property.label, "Material") == 0) {
            static NSDictionary<NSNumber *, NSString *> *materials;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                materials = @{@256: @"Plastic", @272: @"SmoothPlastic", @288: @"Neon", @512: @"Wood",
                    @528: @"WoodPlanks", @784: @"Marble", @788: @"Basalt", @800: @"Slate", @804: @"CrackedLava",
                    @816: @"Concrete", @820: @"Limestone", @832: @"Granite", @836: @"Pavement", @848: @"Brick",
                    @864: @"Pebble", @880: @"Cobblestone", @896: @"Rock", @912: @"Sandstone", @1040: @"CorrodedMetal",
                    @1056: @"DiamondPlate", @1072: @"Foil", @1088: @"Metal", @1280: @"Grass", @1284: @"LeafyGrass",
                    @1296: @"Sand", @1312: @"Fabric", @1328: @"Snow", @1344: @"Mud", @1360: @"Ground",
                    @1376: @"Asphalt", @1392: @"Salt", @1536: @"Ice", @1552: @"Glacier", @1568: @"Glass",
                    @1584: @"ForceField", @1792: @"Air", @2048: @"Water", @2304: @"Cardboard", @2305: @"Carpet",
                    @2306: @"CeramicTiles", @2307: @"ClayRoofTiles", @2308: @"RoofShingles", @2309: @"Leather",
                    @2310: @"Plaster", @2311: @"Rubber"};
            });
            if (materials[@(value)]) return materials[@(value)];
        }
        NSArray<NSString *> *names = nil;
        if (std::strcmp(property.label, "Shape") == 0) names = @[@"Ball", @"Block", @"Cylinder", @"Wedge", @"CornerWedge"];
        else if (std::strcmp(property.label, "RigType") == 0) names = @[@"R6", @"R15"];
        else if (std::strcmp(property.label, "AutomaticSize") == 0) names = @[@"None", @"X", @"Y", @"XY"];
        else if (std::strcmp(property.label, "BorderMode") == 0) names = @[@"Outline", @"Middle", @"Inset"];
        return value < names.count ? names[value] : [NSString stringWithFormat:@"%u", value];
    }

    template <std::size_t Count>
    NSString *readVector(Address address, NSMutableDictionary *row) {
        std::array<float, Count> values;
        if (!memory::read(address, values)) return nil;
        NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:Count];
        for (float value : values) {
            NSString *part = number(value);
            if (!part) return nil;
            [parts addObject:part];
        }
        row[@"count"] = @(Count);
        if (Count <= 3) {
            row[@"x"] = parts[0];
            row[@"y"] = parts[1];
            if (Count == 3) row[@"z"] = parts[2];
        }
        return [parts componentsJoinedByString:@", "];
    }

    NSDictionary *readProperty(const Property& property, Address base) {
        const Address address = memory::addOffset(base, property.offset);
        NSMutableDictionary *row = [@{@"label": [NSString stringWithUTF8String:property.label]} mutableCopy];
        NSString *value = nil;
        NSString *type = @"number";
        switch (property.kind) {
            case Kind::Boolean:
            case Kind::Flag: {
                bool enabled = false;
                const bool success = property.kind == Kind::Flag ?
                    memory::readFlag<std::uint8_t>(base, property.offset, property.mask, enabled) : memory::read(address, enabled);
                if (!success) return nil;
                value = enabled ? @"true" : @"false";
                type = property.kind == Kind::Flag ? @"boolflag" : @"bool";
                if (property.kind == Kind::Flag) row[@"bit"] = @(flagBit(property.mask));
                break;
            }
            case Kind::Float: {
                float raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = number(raw);
                break;
            }
            case Kind::Double: {
                double raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = number(raw, false);
                break;
            }
            case Kind::Int32: {
                std::int32_t raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = [NSString stringWithFormat:@"%d", raw];
                type = @"int32";
                break;
            }
            case Kind::Int64: {
                std::int64_t raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = [NSString stringWithFormat:@"%lld", static_cast<long long>(raw)];
                type = @"int64";
                break;
            }
            case Kind::UInt64: {
                std::uint64_t raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(raw)];
                type = @"uint64";
                break;
            }
            case Kind::Enum8:
            case Kind::Enum16:
            case Kind::Enum32: {
                std::uint32_t raw = 0;
                if (property.kind == Kind::Enum8) {
                    std::uint8_t byte = 0;
                    if (!memory::read(address, byte)) return nil;
                    raw = byte;
                } else if (property.kind == Kind::Enum16) {
                    std::uint16_t word = 0;
                    if (!memory::read(address, word)) return nil;
                    raw = word;
                } else if (!memory::read(address, raw)) return nil;
                value = enumName(property, raw);
                row[@"raw"] = [NSString stringWithFormat:@"%u", raw];
                type = @"enum";
                break;
            }
            case Kind::String: {
                std::string raw;
                if (!memory::readString(address, raw)) return nil;
                value = text(raw);
                type = @"text";
                break;
            }
            case Kind::Pointer: {
                Address raw = 0;
                if (!memory::read(address, raw)) return nil;
                value = hex(raw);
                type = @"addr";
                break;
            }
            case Kind::Vector2: value = readVector<2>(address, row); type = @"vector"; break;
            case Kind::Vector3: value = readVector<3>(address, row); type = @"vector"; break;
            case Kind::CFrame: value = readVector<12>(address, row); type = @"cframe"; break;
            case Kind::Color3: {
                std::array<float, 3> color;
                if (!memory::read(address, color)) return nil;
                for (float channel : color) if (!std::isfinite(channel) || channel < 0 || channel > 1) return nil;
                value = [NSString stringWithFormat:@"#%02X%02X%02X", static_cast<unsigned>(std::lround(color[0] * 255)),
                    static_cast<unsigned>(std::lround(color[1] * 255)), static_cast<unsigned>(std::lround(color[2] * 255))];
                row[@"hex"] = value;
                type = @"color";
                break;
            }
            case Kind::UDim2: {
                UDim2 raw;
                if (!memory::read(address, raw) || !std::isfinite(raw.scaleX) || !std::isfinite(raw.scaleY)) return nil;
                value = [NSString stringWithFormat:@"%@, %d, %@, %d", number(raw.scaleX), raw.offsetX, number(raw.scaleY), raw.offsetY];
                row[@"count"] = @4;
                type = @"udim2";
                break;
            }
        }
        if (!value) return nil;
        row[@"value"] = value;
        row[@"type"] = type;
        if (const char *storage = writeType(property)) {
            row[@"writeType"] = [NSString stringWithUTF8String:storage];
            row[@"writeAddr"] = hex(address);
        }
        return row;
    }

    NSDictionary *buildNode(Address instance, bool details) {
        std::string name;
        std::string className;
        if (!memory::className(instance, className) || className.empty() || !text(className)) return nil;
        if (!memory::instanceName(instance, name)) name.clear();
        std::vector<Address> children;
        const bool hasChildren = memory::children(instance, children);
        NSMutableDictionary *node = [@{@"address": hex(instance), @"name": text(name) ?: @"(unnamed)",
            @"className": text(className), @"childrenCount": @(children.size()), @"children": @[]} mutableCopy];
        if (name.empty()) node[@"name"] = @"(unnamed)";
        if (!hasChildren) node[@"childrenError"] = @"Could not read children";
        if (!details) return node;

        NSMutableArray *rows = [NSMutableArray arrayWithArray:@[
            @{@"label": @"Name", @"value": node[@"name"], @"type": @"text"},
            @{@"label": @"ClassName", @"value": node[@"className"], @"type": @"text"},
            @{@"label": @"Address", @"value": node[@"address"], @"type": @"addr"}]];
        Address parent = 0;
        if (memory::read(instance, offsets::Instance::Parent, parent)) [rows addObject:@{@"label": @"Parent", @"value": hex(parent), @"type": @"addr"}];
        NSMutableDictionary *data = [@{@"name": @"Data", @"rows": rows} mutableCopy];
        NSMutableArray *groups = [NSMutableArray arrayWithObject:data];
        NSMutableDictionary *byName = [NSMutableDictionary dictionaryWithObject:data forKey:@"Data"];
        NSMutableDictionary *values = [NSMutableDictionary dictionary];
        for (NSDictionary *row in rows) values[row[@"label"]] = row[@"value"];
        for (const Property& property : properties) {
            if (!appliesTo(property, className)) continue;
            NSDictionary *row = readProperty(property, propertyRoot(instance, property));
            if (!row) continue;
            NSString *groupName = [NSString stringWithUTF8String:property.group];
            NSMutableDictionary *group = byName[groupName];
            if (!group) {
                group = [@{@"name": groupName, @"rows": [NSMutableArray array]} mutableCopy];
                byName[groupName] = group;
                [groups addObject:group];
            }
            [group[@"rows"] addObject:row];
            values[row[@"label"]] = row[@"value"];
        }
        node[@"groups"] = groups;
        node[@"properties"] = values;
        return node;
    }

    template <typename T>
    bool parseInteger(NSString *value, T& result, int base = 10) {
        if (![value isKindOfClass:NSString.class]) return false;
        NSString *trimmed = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([trimmed hasPrefix:@"+"]) trimmed = [trimmed substringFromIndex:1];
        const char *begin = trimmed.UTF8String;
        if (!begin || *begin == '\0') return false;
        const char *end = begin + std::strlen(begin);
        const auto parsed = std::from_chars(begin, end, result, base);
        return parsed.ec == std::errc() && parsed.ptr == end;
    }

    Address parseAddress(NSString *value) {
        if (![value isKindOfClass:NSString.class] || ![value hasPrefix:@"0x"]) return 0;
        Address result = 0;
        return parseInteger([value substringFromIndex:2], result, 16) ? result : 0;
    }

    bool parseNumber(NSString *value, double& result) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        return [scanner scanDouble:&result] && scanner.isAtEnd && std::isfinite(result);
    }

    bool parseFloat(NSString *value, float& result) {
        double number = 0;
        if (!parseNumber(value, number) || std::abs(number) > std::numeric_limits<float>::max()) return false;
        result = static_cast<float>(number);
        return true;
    }

    template <std::size_t Count>
    bool writeVector(Address address, NSString *value) {
        NSArray<NSString *> *parts = [value componentsSeparatedByString:@","];
        if (parts.count != Count) return false;
        std::array<float, Count> numbers;
        for (std::size_t index = 0; index < Count; ++index) if (!parseFloat(parts[index], numbers[index])) return false;
        return memory::write(address, numbers);
    }

    bool writeProperty(const Property& property, Address base, NSString *value) {
        const Address address = memory::addOffset(base, property.offset);
        switch (property.kind) {
            case Kind::Boolean:
            case Kind::Flag: {
                if (![value isEqual:@"true"] && ![value isEqual:@"false"]) return false;
                const bool enabled = [value isEqual:@"true"];
                return property.kind == Kind::Flag ? memory::writeFlag<std::uint8_t>(base, property.offset, property.mask, enabled) :
                    memory::write(address, enabled);
            }
            case Kind::Float: {
                float number = 0;
                return parseFloat(value, number) && memory::write(address, number);
            }
            case Kind::Double: {
                double number = 0;
                return parseNumber(value, number) && memory::write(address, number);
            }
            case Kind::Int32: {
                std::int32_t number = 0;
                return parseInteger(value, number) && memory::write(address, number);
            }
            case Kind::Int64: {
                std::int64_t number = 0;
                return parseInteger(value, number) && memory::write(address, number);
            }
            case Kind::UInt64: {
                std::uint64_t number = 0;
                return parseInteger(value, number) && memory::write(address, number);
            }
            case Kind::Vector2: return writeVector<2>(address, value);
            case Kind::Vector3: return writeVector<3>(address, value);
            case Kind::CFrame: return writeVector<12>(address, value);
            case Kind::UDim2: {
                NSArray<NSString *> *parts = [value componentsSeparatedByString:@","];
                UDim2 number;
                return parts.count == 4 && parseFloat(parts[0], number.scaleX) && parseInteger(parts[1], number.offsetX) &&
                    parseFloat(parts[2], number.scaleY) && parseInteger(parts[3], number.offsetY) && memory::write(address, number);
            }
            case Kind::Color3: {
                if (value.length != 7 || ![value hasPrefix:@"#"]) return false;
                NSCharacterSet *hexDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
                NSString *digits = [value substringFromIndex:1];
                if ([digits rangeOfCharacterFromSet:hexDigits.invertedSet].location != NSNotFound) return false;
                std::uint32_t color = 0;
                if (!parseInteger(digits, color, 16)) return false;
                const std::array<float, 3> channels = {((color >> 16) & 255) / 255.0f, ((color >> 8) & 255) / 255.0f, (color & 255) / 255.0f};
                return memory::write(address, channels);
            }
            default: return false;
        }
    }
}

@implementation PrismDispatcher (Explorer)

- (void)handleExplorerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion {
    const Address dataModel = memory::dataModel();
    if (dataModel == 0) { completion(nil, @"DataModel is not available"); return; }

    if ([action isEqual:@"getExplorerTree"] || [action isEqual:@"getExplorerChildren"]) {
        const Address parent = [action isEqual:@"getExplorerTree"] ? dataModel : parseAddress(value);
        if (!memory::isDescendant(parent, dataModel)) { completion(nil, @"Instance is not in the current DataModel"); return; }
        std::vector<Address> children;
        if (!memory::children(parent, children)) { completion(nil, @"Could not read children"); return; }
        NSMutableArray *nodes = [NSMutableArray arrayWithCapacity:children.size()];
        for (Address child : children) {
            NSDictionary *node = buildNode(child, false);
            if (node) [nodes addObject:node];
        }
        if (memory::dataModel() != dataModel) { completion(nil, @"Game changed during explorer read"); return; }
        completion(nodes, nil);
    } else if ([action isEqual:@"getExplorerDetails"]) {
        const Address instance = parseAddress(value);
        if (!memory::isDescendant(instance, dataModel)) { completion(nil, @"Instance is not in the current DataModel"); return; }
        NSDictionary *node = buildNode(instance, true);
        if (!node) { completion(nil, @"Invalid instance address"); return; }
        if (memory::dataModel() != dataModel) { completion(nil, @"Game changed during explorer read"); return; }
        completion(node, nil);
    } else if ([action isEqual:@"writeExplorerProperty"]) {
        const Address instance = parseAddress(value[@"instanceAddress"]);
        const Address requestedAddress = parseAddress(value[@"address"]);
        std::string className;
        if (!memory::isDescendant(instance, dataModel) || !memory::className(instance, className)) {
            completion(nil, @"Instance is not in the current DataModel");
            return;
        }
        if (![value[@"className"] isEqual:text(className)]) {
            completion(nil, @"Instance class changed before property write");
            return;
        }
        for (const Property& property : properties) {
            const char *storage = writeType(property);
            if (!storage || !appliesTo(property, className)) continue;
            const Address base = propertyRoot(instance, property);
            if (requestedAddress != memory::addOffset(base, property.offset) ||
                ![value[@"type"] isEqual:[NSString stringWithUTF8String:storage]]) continue;
            if (property.kind == Kind::Flag && [value[@"bit"] unsignedIntegerValue] != flagBit(property.mask)) continue;
            NSDictionary *row = readProperty(property, base);
            if (!row) { completion(nil, @"Property is no longer readable"); return; }
            if (row[@"count"] && value[@"count"] && ![row[@"count"] isEqual:value[@"count"]]) {
                completion(nil, @"Invalid property component count");
                return;
            }
            if (memory::dataModel() != dataModel || !memory::isDescendant(instance, dataModel)) {
                completion(nil, @"Game changed before property write");
                return;
            }
            if (!writeProperty(property, base, value[@"value"])) {
                completion(nil, @"Invalid property value or memory write failed");
                return;
            }
            completion(@{@"ok": @YES}, nil);
            return;
        }
        completion(nil, @"Address, storage type, or flag bit does not match an editable property");
    } else {
        completion(nil, @"Unsupported explorer action");
    }
}

@end
