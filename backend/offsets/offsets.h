








#pragma once
#include <cstdint>


namespace offsets {
    inline constexpr const char* roblox_version = "2.748.1526";
    inline constexpr const char* architecture = "arm64";

    namespace Atmosphere {
        inline constexpr uintptr_t Color = 0xA0;
        inline constexpr uintptr_t Decay = 0xAC;
        inline constexpr uintptr_t Density = 0xB8;
        inline constexpr uintptr_t Glare = 0xBC;
        inline constexpr uintptr_t Haze = 0xC0;
        inline constexpr uintptr_t Offset = 0xC4;
    }

    namespace BasePart {
        inline constexpr uintptr_t CastShadow = 0x118;
        inline constexpr uintptr_t Color3 = 0x114;
        inline constexpr uintptr_t Locked = 0x119;
        inline constexpr uintptr_t Massless = 0x11A;
        inline constexpr uintptr_t Primitive = 0x168;
        inline constexpr uintptr_t Reflectance = 0xEC;
        inline constexpr uintptr_t Shape = 0x190;
        inline constexpr uintptr_t Transparency = 0x110;
    }

    namespace BloomEffect {
        inline constexpr uintptr_t Intensity = 0x98;
        inline constexpr uintptr_t Size = 0x9C;
        inline constexpr uintptr_t Threshold = 0xA0;
    }

    namespace Camera {
        inline constexpr uintptr_t CFrame = 0xB8;
        inline constexpr uintptr_t FieldOfView = 0x120;
        inline constexpr uintptr_t Position = 0xDC;
        inline constexpr uintptr_t Rotation = 0xB8;
        inline constexpr uintptr_t ViewportInt16 = 0x27C;
        inline constexpr uintptr_t ViewportSize = 0x2BC;
    }

    namespace CharacterMesh {
        inline constexpr uintptr_t BaseTextureId = 0xB0;
        inline constexpr uintptr_t BodyPart = 0x118;
        inline constexpr uintptr_t MeshId = 0xD8;
        inline constexpr uintptr_t OverlayTextureId = 0x100;
    }

    namespace DataModel {
        inline constexpr uintptr_t CreatorId = 0x178;
        inline constexpr uintptr_t GameId = 0x180;
        inline constexpr uintptr_t GameLoaded = 0x84C;
        inline constexpr uintptr_t JobId = 0x108;
        inline constexpr uintptr_t PlaceId = 0x188;
        inline constexpr uintptr_t ServerIP = 0x548;
        inline constexpr uintptr_t Workspace = 0x150;
    }

    namespace FakeDataModel {
        inline constexpr uintptr_t RealDataModel = 0x1F8;
    }

    namespace GuiBase2D {
        inline constexpr uintptr_t AbsolutePosition = 0xF0;
        inline constexpr uintptr_t AbsoluteRotation = 0xD0;
        inline constexpr uintptr_t AbsoluteSize = 0xFC;
    }

    namespace GuiObject {
        inline constexpr uintptr_t Active = 0x340;
        inline constexpr uintptr_t AnchorPoint = 0x2F0;
        inline constexpr uintptr_t AutomaticSize = 0x2F8;
        inline constexpr uintptr_t BackgroundColor3 = 0x2D8;
        inline constexpr uintptr_t BackgroundTransparency = 0x2FC;
        inline constexpr uintptr_t BorderColor3 = 0x2E4;
        inline constexpr uintptr_t BorderMode = 0x300;
        inline constexpr uintptr_t BorderSizePixel = 0x304;
        inline constexpr uintptr_t ClipsDescendants = 0x341;
        inline constexpr uintptr_t GuiState = 0x310;
        inline constexpr uintptr_t Interactable = 0x343;
        inline constexpr uintptr_t LayoutOrder = 0x314;
        inline constexpr uintptr_t Position = 0x2A8;
        inline constexpr uintptr_t Rotation = 0xD0;
        inline constexpr uintptr_t Selectable = 0x344;
        inline constexpr uintptr_t SelectionOrder = 0x330;
        inline constexpr uintptr_t Size = 0x2C8;
        inline constexpr uintptr_t SizeConstraint = 0x338;
        inline constexpr uintptr_t Visible = 0x345;
        inline constexpr uintptr_t ZIndex = 0x33C;
    }

    namespace Humanoid {
        inline constexpr uintptr_t AutoJumpEnabled = 0x1BC;
        inline constexpr uintptr_t AutoRotate = 0x1BD;
        inline constexpr uintptr_t AutomaticScalingEnabled = 0x1BE;
        inline constexpr uintptr_t BreakJointsOnDeath = 0x1C0;
        inline constexpr uintptr_t CameraOffset = 0x100;
        inline constexpr uintptr_t DisplayDistanceType = 0x164;
        inline constexpr uintptr_t EvaluateStateMachine = 0x1C1;
        inline constexpr uintptr_t Health = 0x174;
        inline constexpr uintptr_t HealthDisplayDistance = 0x16C;
        inline constexpr uintptr_t HealthDisplayType = 0x170;
        inline constexpr uintptr_t HipHeight = 0x178;
        inline constexpr uintptr_t JumpHeight = 0x188;
        inline constexpr uintptr_t JumpPower = 0x18C;
        inline constexpr uintptr_t MaxHealth = 0x190;
        inline constexpr uintptr_t MaxSlopeAngle = 0x194;
        inline constexpr uintptr_t NameDisplayDistance = 0x198;
        inline constexpr uintptr_t NameOcclusion = 0x19C;
        inline constexpr uintptr_t RequiresNeck = 0x1C6;
        inline constexpr uintptr_t RigType = 0x1A8;
        inline constexpr uintptr_t Sit = 0x1C7;
        inline constexpr uintptr_t TargetPoint = 0x130;
        inline constexpr uintptr_t UseJumpPower = 0x1C9;
        inline constexpr uintptr_t WalkSpeed = 0x1B8;
        inline constexpr uintptr_t WalkSpeedCheck = 0x38C;
        inline constexpr uintptr_t WalkToPoint = 0x148;
    }

    namespace Instance {
        inline constexpr uintptr_t ChildrenEnd = 0x8;
        inline constexpr uintptr_t ChildrenStart = 0x70;
        inline constexpr uintptr_t ClassDescriptor = 0x18;
        inline constexpr uintptr_t ClassName = 0x8;
        inline constexpr uintptr_t ComponentMap = 0x38;
        inline constexpr uintptr_t Name = 0x0;
        inline constexpr uintptr_t NameContainer = 0x68;
        inline constexpr uintptr_t Parent = 0x60;
    }

    namespace Lighting {
        inline constexpr uintptr_t Ambient = 0xB8;
        inline constexpr uintptr_t Atmosphere = 0x1C8;
        inline constexpr uintptr_t Brightness = 0x100;
        inline constexpr uintptr_t ClockTime = 0xB0;
        inline constexpr uintptr_t ColorShift_Bottom = 0xC4;
        inline constexpr uintptr_t ColorShift_Top = 0xD0;
        inline constexpr uintptr_t EnvironmentDiffuseScale = 0x104;
        inline constexpr uintptr_t EnvironmentSpecularScale = 0x108;
        inline constexpr uintptr_t ExposureCompensation = 0x10C;
        inline constexpr uintptr_t FogColor = 0xDC;
        inline constexpr uintptr_t FogEnd = 0x114;
        inline constexpr uintptr_t FogStart = 0x118;
        inline constexpr uintptr_t OutdoorAmbient = 0xE8;
        inline constexpr uintptr_t ShadowSoftness = 0x128;
        inline constexpr uintptr_t Sky = 0x1B8;
    }

    namespace LightingParameters {
        inline constexpr uintptr_t GeographicLatitude = 0x11C;
        inline constexpr uintptr_t LightColor = 0x14C;
        inline constexpr uintptr_t LightDirection = 0x158;
        inline constexpr uintptr_t SkyAmbient = 0x140;
        inline constexpr uintptr_t SkyAmbient2 = 0x120;
        inline constexpr uintptr_t Source = 0x164;
        inline constexpr uintptr_t TrueMoonPosition = 0x174;
        inline constexpr uintptr_t TrueSunPosition = 0x168;
    }

    namespace MaterialColors {
        inline constexpr uintptr_t Asphalt = 0x30;
        inline constexpr uintptr_t Basalt = 0x27;
        inline constexpr uintptr_t Brick = 0xF;
        inline constexpr uintptr_t Cobblestone = 0x33;
        inline constexpr uintptr_t Concrete = 0xC;
        inline constexpr uintptr_t CrackedLava = 0x2D;
        inline constexpr uintptr_t Glacier = 0x1B;
        inline constexpr uintptr_t Grass = 0x6;
        inline constexpr uintptr_t Ground = 0x2A;
        inline constexpr uintptr_t Ice = 0x36;
        inline constexpr uintptr_t LeafyGrass = 0x39;
        inline constexpr uintptr_t Limestone = 0x3F;
        inline constexpr uintptr_t Mud = 0x24;
        inline constexpr uintptr_t Pavement = 0x42;
        inline constexpr uintptr_t Rock = 0x18;
        inline constexpr uintptr_t Salt = 0x3C;
        inline constexpr uintptr_t Sand = 0x12;
        inline constexpr uintptr_t Sandstone = 0x21;
        inline constexpr uintptr_t Slate = 0x9;
        inline constexpr uintptr_t Snow = 0x1E;
        inline constexpr uintptr_t WoodPlanks = 0x15;
    }

    namespace MeshPart {
        inline constexpr uintptr_t MeshId = 0x2E0;
        inline constexpr uintptr_t TextureId = 0x308;
    }

    namespace Model {
        inline constexpr uintptr_t PrimaryPart = 0x200;
    }

    namespace MouseService {
        inline constexpr uintptr_t InputObject = 0x0;
    }

    namespace Player {
        inline constexpr uintptr_t AccountAge = 0x31C;
        inline constexpr uintptr_t DisplayName = 0x108;
        inline constexpr uintptr_t HealthDisplayDistance = 0x358;
        inline constexpr uintptr_t LocaleId = 0x678;
        inline constexpr uintptr_t ModelInstance = 0x258;
        inline constexpr uintptr_t NameDisplayDistance = 0x368;
        inline constexpr uintptr_t Team = 0x298;
        inline constexpr uintptr_t TeamColor = 0x370;
        inline constexpr uintptr_t UserId = 0xB8;
    }

    namespace Players {
        inline constexpr uintptr_t LocalPlayer = 0x108;
    }

    namespace Primitive {

        inline constexpr uintptr_t CFrame = 0xB0;

        inline constexpr uintptr_t LinearVelocity = 0xE0;
        inline constexpr uintptr_t AngularVelocity = 0xEC;
        inline constexpr uintptr_t Material = 0x256;
        inline constexpr uintptr_t Orientation = 0xB0;
        inline constexpr uintptr_t Position = 0xD4;
        inline constexpr uintptr_t PrimitiveFlags = 0x1BE;
        inline constexpr uintptr_t Rotation = 0xB0;
        inline constexpr uintptr_t Size = 0x1C4;
    }

    namespace PrimitiveFlags {
        inline constexpr uintptr_t Anchored = 0x2;
        inline constexpr uintptr_t CanCollide = 0x8;
        inline constexpr uintptr_t CanQuery = 0x20;
        inline constexpr uintptr_t CanTouch = 0x10;
    }

    namespace ProximityPrompt {
        inline constexpr uintptr_t ActionText = 0x98;
        inline constexpr uintptr_t Enabled = 0x10E;
        inline constexpr uintptr_t HoldDuration = 0xF8;
        inline constexpr uintptr_t KeyboardKeyCode = 0xFC;
        inline constexpr uintptr_t MaxActivationDistance = 0x100;
        inline constexpr uintptr_t ObjectText = 0xB0;
        inline constexpr uintptr_t RequiresLineOfSight = 0x10F;
    }

    namespace RenderView {
        inline constexpr uintptr_t LightingValid = 0x278;
        inline constexpr uintptr_t SkyboxValid = 0x28D;
    }

    namespace Sky {
        inline constexpr uintptr_t MoonAngularSize = 0x1EC;
        inline constexpr uintptr_t MoonTextureId = 0xB0;
        inline constexpr uintptr_t SkyboxBk = 0xD8;
        inline constexpr uintptr_t SkyboxDn = 0x100;
        inline constexpr uintptr_t SkyboxFt = 0x128;
        inline constexpr uintptr_t SkyboxLf = 0x150;
        inline constexpr uintptr_t SkyboxOrientation = 0x1E0;
        inline constexpr uintptr_t SkyboxRt = 0x178;
        inline constexpr uintptr_t SkyboxUp = 0x1A0;
        inline constexpr uintptr_t StarCount = 0x1F0;
        inline constexpr uintptr_t SunAngularSize = 0x1F4;
        inline constexpr uintptr_t SunTextureId = 0x1C8;
    }

    namespace TaskScheduler {
        inline constexpr uintptr_t Pointer = 0x0;
    }

    namespace Team {
        inline constexpr uintptr_t TeamColor = 0xA0;
    }

    namespace Terrain {
        inline constexpr uintptr_t GrassLength = 0x1C8;
        inline constexpr uintptr_t MaterialColors = 0x490;
        inline constexpr uintptr_t WaterColor = 0x1B8;
        inline constexpr uintptr_t WaterReflectance = 0x1D0;
        inline constexpr uintptr_t WaterTransparency = 0x1D4;
        inline constexpr uintptr_t WaterWaveSize = 0x1D8;
        inline constexpr uintptr_t WaterWaveSpeed = 0x1DC;
    }

    namespace Tool {
        inline constexpr uintptr_t CanBeDropped = 0x430;
        inline constexpr uintptr_t Enabled = 0x431;
        inline constexpr uintptr_t Grip = 0x400;
        inline constexpr uintptr_t GripForward = 0x418;
        inline constexpr uintptr_t GripPos = 0x424;
        inline constexpr uintptr_t GripRight = 0x400;
        inline constexpr uintptr_t GripUp = 0x40C;
        inline constexpr uintptr_t ManualActivationOnly = 0x23C;
        inline constexpr uintptr_t RequiresHandle = 0x433;
        inline constexpr uintptr_t Tooltip = 0x3E8;
    }

    namespace Value {
        inline constexpr uintptr_t Value = 0xA0;
    }

    namespace VisualEngine {
        inline constexpr uintptr_t FakeDataModel = 0xB20;
        inline constexpr uintptr_t Pointer = 0x694B500;
        inline constexpr uintptr_t RenderView = 0xC80;
        inline constexpr uintptr_t ViewMatrix = 0x1E0;
    }

    namespace Workspace {
        inline constexpr uintptr_t CurrentCamera = 0x458;
        inline constexpr uintptr_t ReadOnlyGravity = 0x950;
        inline constexpr uintptr_t World = 0x3B8;
    }

    namespace World {
        inline constexpr uintptr_t Gravity = 0x210;
        inline constexpr uintptr_t Primitives = 0x278;
        inline constexpr uintptr_t WorldSteps = 0x800;
    }

}
