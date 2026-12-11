#import "aimbot.h"
#include "../memory/memory.h"
#include "../esp/espprojection.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#include <os/lock.h>
#include <mach/mach_time.h>
#include <math.h>
#include <string.h>
#include <algorithm>
#include <atomic>
#include <memory>
#include <unordered_set>
#include <vector>

struct AB_RblxCFrame {
    float m[9];
    float pos[3];
};

struct AB_CameraState {
    AB_RblxCFrame cf;
    float fovRad;
    float aspect;
    float vpW, vpH;
    float htan, htanAspect;
    float viewMatrix[16];
    BOOL viewMatrixValid;
};

enum AB_PartSlot {
    AB_PartSlotHead = 0,
    AB_PartSlotTorso = 1,
    AB_PartSlotRoot = 2,
    AB_PartSlotLowerTorso = 3,
    AB_PartSlotLeftArm = 4,
    AB_PartSlotRightArm = 5,
    AB_PartSlotLeftLeg = 6,
    AB_PartSlotRightLeg = 7,
    AB_PartSlotLeftHand = 8,
    AB_PartSlotRightHand = 9,
    AB_PartSlotCount = 10
};

struct AB_CharData {
    uint64_t playerAddr;
    uint64_t characterAddr;
    uint64_t humanoidAddr;
    uint64_t partAddr[AB_PartSlotCount];
    uint64_t primAddr[AB_PartSlotCount];
    float worldPos[AB_PartSlotCount][3];
    BOOL worldValid[AB_PartSlotCount];
    float assemblyVelocity[AB_PartSlotCount][3];
    BOOL velValid[AB_PartSlotCount];
    float health, maxHealth;
};

struct AB_OBB {
    float pos[3];
    float rot[9];
    float half[3];
    float mn[3];
    float mx[3];
};

static const float kAabbInset = 0.60f;

static const int kAB_MaxPrims = 131072;
static const NSTimeInterval kAabbTTL = 0.25;
static const NSTimeInterval kLosCacheTTL = 0.08;
static const float kLosMoveTresh2 = 0.25f;
static const float kHysteresisMs = 60.f;
static const int kAcquireGraceFrameCount = 3;
static const float kCameraBreakThreshold = 8.f;
static const NSTimeInterval kCameraBreakCooldownSec = 0.25;
static const NSTimeInterval kAimTickSleep = 0.002;
static const NSTimeInterval kPlayerScanInterval = 0.016;

struct AB_AabbSnapshot {
    std::atomic<int> refCount{1};
    std::vector<AB_OBB> boxes;
};

static std::atomic<AB_AabbSnapshot *> gAabbSnapshot{nullptr};
static os_unfair_lock gAabbSnapshotLock = OS_UNFAIR_LOCK_INIT;
static std::atomic<uint64_t> gAabbGeneration{0};
static std::atomic<bool> gAabbBuildPending{false};
static os_unfair_lock gLocalPrimsLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_set<uint64_t> gLocalCharPrims;

static AB_AabbSnapshot *AB_AcquireAabbSnapshot(void) {
    os_unfair_lock_lock(&gAabbSnapshotLock);
    AB_AabbSnapshot *snap = gAabbSnapshot.load(std::memory_order_relaxed);
    if (snap)
        snap->refCount.fetch_add(1, std::memory_order_relaxed);
    os_unfair_lock_unlock(&gAabbSnapshotLock);
    return snap;
}

static void AB_ReleaseAabbSnapshot(AB_AabbSnapshot *snap) {
    if (snap && snap->refCount.fetch_sub(1, std::memory_order_acq_rel) == 1)
        delete snap;
}

static void AB_SwapAabbSnapshot(std::vector<AB_OBB> &built, uint64_t generation) {
    auto next = std::make_unique<AB_AabbSnapshot>();
    next->boxes.swap(built);
    os_unfair_lock_lock(&gAabbSnapshotLock);
    if (gAabbGeneration.load(std::memory_order_relaxed) != generation) {
        os_unfair_lock_unlock(&gAabbSnapshotLock);
        return;
    }
    AB_AabbSnapshot *old = gAabbSnapshot.exchange(next.release(), std::memory_order_acq_rel);
    os_unfair_lock_unlock(&gAabbSnapshotLock);
    AB_ReleaseAabbSnapshot(old);
}

static void AB_ClearAabbSnapshot(void) {
    os_unfair_lock_lock(&gAabbSnapshotLock);
    gAabbGeneration.fetch_add(1, std::memory_order_relaxed);
    AB_AabbSnapshot *old = gAabbSnapshot.exchange(nullptr, std::memory_order_acq_rel);
    os_unfair_lock_unlock(&gAabbSnapshotLock);
    AB_ReleaseAabbSnapshot(old);
}

static void AB_SetLocalCharPrims(std::unordered_set<uint64_t> &&prims) {
    os_unfair_lock_lock(&gLocalPrimsLock);
    gLocalCharPrims = std::move(prims);
    os_unfair_lock_unlock(&gLocalPrimsLock);
}

static std::unordered_set<uint64_t> AB_CopyLocalCharPrims(void) {
    os_unfair_lock_lock(&gLocalPrimsLock);
    std::unordered_set<uint64_t> copy = gLocalCharPrims;
    os_unfair_lock_unlock(&gLocalPrimsLock);
    return copy;
}

struct AB_LosEntry {
    uint64_t playerAddr;
    bool visible;
    float fromPos[3];
    float toPos[3];
    NSTimeInterval expiry;
};

static std::vector<AB_LosEntry> gLosCache;
static uint64_t gLockedPlayerAddr = 0;
static uint64_t gLockedPrimAddr = 0;
static int gLockedPartIdx = -1;
static AB_TargetPart gLockedAimPart = AB_TargetPartHead;
static uint64_t gAcquireGraceAddr = 0;
static int gAcquireGraceFrames = 0;
static NSTimeInterval gLockedMissSince = 0.0;
static NSTimeInterval gLockDelayEnteredAt = 0.0;
static uint64_t gLockDelayPlayerAddr = 0;
static BOOL gLockDelayFired = NO;
static std::atomic<BOOL> gTargetOnScreen{NO};
static std::atomic<uint64_t> gTriggerTarget{0};
static std::atomic<double> gTriggerUpdateTime{0};
static uint64_t gLockedCharacterAddr = 0, gLockedHumanoidAddr = 0;
static NSTimeInterval gCameraBreakCooldownUntil = 0.0;
static std::atomic<uint64_t> gCameraInputSequence{0};

extern "C" BOOL AB_HasLockedTarget(void) {
    return gTargetOnScreen.load(std::memory_order_acquire);
}

extern "C" uint64_t AB_LockedTargetID(void) {
    if (CACurrentMediaTime() - gTriggerUpdateTime.load(std::memory_order_acquire) > 0.1) return 0;
    return gTriggerTarget.load(std::memory_order_acquire);
}

static inline BOOL AB_IsPtr(uint64_t a) {
    return a >= 0x1000ULL && a < 0x00007fffffffffffULL;
}

static void AB_LosCacheSet(uint64_t addr, bool visible, const float from[3], const float to[3], NSTimeInterval now) {
    for (AB_LosEntry &e : gLosCache) {
        if (e.playerAddr == addr) {
            e.visible = visible;
            e.expiry = now + kLosCacheTTL;
            memcpy(e.fromPos, from, sizeof(e.fromPos));
            memcpy(e.toPos, to, sizeof(e.toPos));
            return;
        }
    }
    AB_LosEntry ne{};
    ne.playerAddr = addr;
    ne.visible = visible;
    ne.expiry = now + kLosCacheTTL;
    memcpy(ne.fromPos, from, sizeof(ne.fromPos));
    memcpy(ne.toPos, to, sizeof(ne.toPos));
    gLosCache.push_back(ne);
}

static bool AB_LosCacheGet(uint64_t addr, NSTimeInterval now, const float from[3], const float to[3], bool *outVis) {
    for (const AB_LosEntry &e : gLosCache) {
        if (e.playerAddr != addr || e.expiry <= now)
            continue;
        float dx = from[0] - e.fromPos[0];
        float dy = from[1] - e.fromPos[1];
        float dz = from[2] - e.fromPos[2];
        if (dx * dx + dy * dy + dz * dz > kLosMoveTresh2)
            continue;
        dx = to[0] - e.toPos[0];
        dy = to[1] - e.toPos[1];
        dz = to[2] - e.toPos[2];
        if (dx * dx + dy * dy + dz * dz > kLosMoveTresh2)
            continue;
        *outVis = e.visible;
        return true;
    }
    return false;
}

static BOOL AB_W2S(const float world[3], const AB_CameraState &cam, float *ndcX, float *ndcY) {
    float dx = world[0] - cam.cf.pos[0];
    float dy = world[1] - cam.cf.pos[1];
    float dz = world[2] - cam.cf.pos[2];

    float camX = cam.cf.m[0] * dx + cam.cf.m[3] * dy + cam.cf.m[6] * dz;
    float camY = cam.cf.m[1] * dx + cam.cf.m[4] * dy + cam.cf.m[7] * dz;
    float camZ = cam.cf.m[2] * dx + cam.cf.m[5] * dy + cam.cf.m[8] * dz;

    float depth = -camZ;
    if (depth < 0.01f)
        return NO;

    *ndcX = camX / (depth * cam.htanAspect);
    *ndcY = camY / (depth * cam.htan);

    return isfinite(*ndcX) && isfinite(*ndcY);
}

static inline float AB_NX2PX(float nx, float W) {
    return (nx + 1.f) * 0.5f * W;
}

static BOOL AB_ViewportProject(const float world[3], const AB_CameraState &camera, float *nx, float *ny) {
    if (camera.viewMatrixValid) return prism_esp::project(world, camera.viewMatrix, *nx, *ny);
    return AB_W2S(world, camera, nx, ny);
}

static inline float AB_NY2PY(float ny, float H) {
    return (1.f - ny) * 0.5f * H;
}

static inline bool AB_PointInAABB(const float p[3], const AB_OBB &box) {
    return
        p[0] >= box.mn[0] + kAabbInset && p[0] <= box.mx[0] - kAabbInset &&
        p[1] >= box.mn[1] + kAabbInset && p[1] <= box.mx[1] - kAabbInset &&
        p[2] >= box.mn[2] + kAabbInset && p[2] <= box.mx[2] - kAabbInset;
}

static bool AB_SegHitsAABB(const float o[3], const float d[3], const AB_OBB &box) {
    float tmin = 0.f;
    float tmax = 1.f;

    for (int i = 0; i < 3; i++) {
        if (fabsf(d[i]) < 1e-6f) {
            if (o[i] < box.mn[i] || o[i] > box.mx[i])
                return false;
        } else {
            float inv = 1.f / d[i];
            float t0 = (box.mn[i] - o[i]) * inv;
            float t1 = (box.mx[i] - o[i]) * inv;

            if (t0 > t1)
                std::swap(t0, t1);

            tmin = fmaxf(tmin, t0);
            tmax = fminf(tmax, t1);

            if (tmin > tmax)
                return false;
        }
    }

    return true;
}

static bool AB_SegHitsOBB(const float o[3], const float d[3], const AB_OBB &box) {
    float rel[3] = {
        o[0] - box.pos[0],
        o[1] - box.pos[1],
        o[2] - box.pos[2]
    };

    float localO[3] = {
        box.rot[0] * rel[0] + box.rot[3] * rel[1] + box.rot[6] * rel[2],
        box.rot[1] * rel[0] + box.rot[4] * rel[1] + box.rot[7] * rel[2],
        box.rot[2] * rel[0] + box.rot[5] * rel[1] + box.rot[8] * rel[2]
    };

    float localD[3] = {
        box.rot[0] * d[0] + box.rot[3] * d[1] + box.rot[6] * d[2],
        box.rot[1] * d[0] + box.rot[4] * d[1] + box.rot[7] * d[2],
        box.rot[2] * d[0] + box.rot[5] * d[1] + box.rot[8] * d[2]
    };

    float tmin = 0.f;
    float tmax = 1.f;

    for (int i = 0; i < 3; i++) {
        float lo = -box.half[i];
        float hi = box.half[i];

        if (fabsf(localD[i]) < 1e-6f) {
            if (localO[i] < lo || localO[i] > hi)
                return false;
            continue;
        }

        float inv = 1.f / localD[i];
        float t0 = (lo - localO[i]) * inv;
        float t1 = (hi - localO[i]) * inv;

        if (t0 > t1)
            std::swap(t0, t1);

        tmin = fmaxf(tmin, t0);
        tmax = fminf(tmax, t1);

        if (tmin > tmax)
            return false;
    }

    return true;
}

static bool AB_HasLOS(const float from[3], const float to[3], const float *bodyCenter = nullptr) {
    AB_AabbSnapshot *snap = AB_AcquireAabbSnapshot();

    if (!snap || snap->boxes.empty()) {
        AB_ReleaseAabbSnapshot(snap);
        return true;
    }

    float nudged[3] = {
        from[0],
        from[1] + 1.5f,
        from[2]
    };

    float hx = to[0] - from[0];
    float hz = to[2] - from[2];
    float hlen2 = hx * hx + hz * hz;

    if (hlen2 > 1e-6f) {
        float inv = kAabbInset / sqrtf(hlen2);
        nudged[0] += hx * inv;
        nudged[2] += hz * inv;
    }

    float dir[3] = {
        to[0] - nudged[0],
        to[1] - nudged[1],
        to[2] - nudged[2]
    };

    static const float kTargetRadius2 = 36.0f;

    for (const AB_OBB &box : snap->boxes) {
        if (AB_PointInAABB(nudged, box))
            continue;

        float bcx = box.pos[0];
        float bcy = box.pos[1];
        float bcz = box.pos[2];

        float tdx = bcx - to[0];
        float tdy = bcy - to[1];
        float tdz = bcz - to[2];

        if (tdx * tdx + tdy * tdy + tdz * tdz < kTargetRadius2)
            continue;

        if (bodyCenter) {
            float bdx = bcx - bodyCenter[0];
            float bdy = bcy - bodyCenter[1];
            float bdz = bcz - bodyCenter[2];

            if (bdx * bdx + bdy * bdy + bdz * bdz < kTargetRadius2)
                continue;
        }

        if (!AB_SegHitsAABB(nudged, dir, box))
            continue;

        if (AB_SegHitsOBB(nudged, dir, box)) {
            AB_ReleaseAabbSnapshot(snap);
            return false;
        }
    }

    AB_ReleaseAabbSnapshot(snap);
    return true;
}

static void AB_RebuildAabbCache(uint64_t world, uint64_t generation) {
    if (!AB_IsPtr(world) || generation != gAabbGeneration.load()) return;
    const uint64_t primitiveList = memory::addOffset(world, offsets::World::Primitives);
    uint64_t begin = 0, end = 0;
    if (!memory::read(primitiveList, begin) || !memory::read(primitiveList, sizeof(uint64_t), end) ||
        end < begin || end - begin > uint64_t(kAB_MaxPrims) * sizeof(uint64_t) ||
        (end - begin) % sizeof(uint64_t) != 0) return;
    const size_t count = (end - begin) / sizeof(uint64_t);
    std::vector<uint64_t> prims(count);
    if (count && (!AB_IsPtr(begin) || !memory::readBytes(begin, prims.data(), count * sizeof(uint64_t)))) return;
    const auto localPrims = AB_CopyLocalCharPrims();
    std::vector<AB_OBB> built;
    built.reserve(count);
    for (uint64_t prim : prims) {
        if (generation != gAabbGeneration.load()) return;
        if (!AB_IsPtr(prim) || localPrims.count(prim)) continue;
        uint8_t flags = 0;
        float cf[12], sz[3];
        if (!memory::read(prim, offsets::Primitive::PrimitiveFlags, flags) ||
            !(flags & (offsets::PrimitiveFlags::CanCollide | offsets::PrimitiveFlags::CanQuery)) ||
            !memory::read(prim, offsets::Primitive::CFrame, cf) ||
            !memory::read(prim, offsets::Primitive::Size, sz)) continue;
        bool valid = true;
        for (float v : cf) if (!isfinite(v)) valid = false;
        for (float v : sz) if (!isfinite(v) || v < 0.f || v > 4096.f) valid = false;
        if (!valid || fmaxf(sz[0], fmaxf(sz[1], sz[2])) < 1.f) continue;
        AB_OBB box{};
        memcpy(box.pos, cf + 9, sizeof(box.pos));
        memcpy(box.rot, cf, sizeof(box.rot));
        box.half[0] = sz[0] * 0.5f;
        box.half[1] = sz[1] * 0.5f;
        box.half[2] = sz[2] * 0.5f;
        float ex = fabsf(cf[0]) * box.half[0] +
                   fabsf(cf[3]) * box.half[1] +
                   fabsf(cf[6]) * box.half[2];
        float ey = fabsf(cf[1]) * box.half[0] +
                   fabsf(cf[4]) * box.half[1] +
                   fabsf(cf[7]) * box.half[2];
        float ez = fabsf(cf[2]) * box.half[0] +
                   fabsf(cf[5]) * box.half[1] +
                   fabsf(cf[8]) * box.half[2];
        if (!isfinite(ex) || !isfinite(ey) || !isfinite(ez)) continue;
        box.mn[0] = box.pos[0] - ex;
        box.mx[0] = box.pos[0] + ex;
        box.mn[1] = box.pos[1] - ey;
        box.mx[1] = box.pos[1] + ey;
        box.mn[2] = box.pos[2] - ez;
        box.mx[2] = box.pos[2] + ez;
        for (int axis = 0; axis < 3; ++axis) {
            if (!isfinite(box.mn[axis]) || !isfinite(box.mx[axis]) || box.mn[axis] > box.mx[axis]) valid = false;
        }
        if (valid) built.push_back(box);
    }
    AB_SwapAabbSnapshot(built, generation);
}

static inline void AB_Norm3(float v[3]) {
    float l2 = v[0] * v[0] + v[1] * v[1] + v[2] * v[2];

    if (l2 < 1e-10f)
        return;

    float inv = 1.f / sqrtf(l2);

    v[0] *= inv;
    v[1] *= inv;
    v[2] *= inv;
}

static inline void AB_Cross3(const float a[3], const float b[3], float out[3]) {
    out[0] = a[1] * b[2] - a[2] * b[1];
    out[1] = a[2] * b[0] - a[0] * b[2];
    out[2] = a[0] * b[1] - a[1] * b[0];
}

static inline void AB_Sub3(const float a[3], const float b[3], float out[3]) {
    out[0] = a[0] - b[0];
    out[1] = a[1] - b[1];
    out[2] = a[2] - b[2];
}

static void AB_AimCamera(uint64_t camAddr,
                         const float camPos[3],
                         const float target[3],
                         float alpha,
                         const float currentM[9]) {
    float fwd[3];
    AB_Sub3(target, camPos, fwd);

    float len2 = fwd[0] * fwd[0] + fwd[1] * fwd[1] + fwd[2] * fwd[2];

    if (len2 < 1e-10f)
        return;

    AB_Norm3(fwd);

    float worldUp[3] = {0.f, 1.f, 0.f};
    float right[3];

    AB_Cross3(fwd, worldUp, right);

    if (right[0] * right[0] +
        right[1] * right[1] +
        right[2] * right[2] < 1e-10f)
        return;

    AB_Norm3(right);

    float up[3];
    AB_Cross3(right, fwd, up);

    if (up[0] * up[0] +
        up[1] * up[1] +
        up[2] * up[2] < 1e-10f)
        return;

    AB_Norm3(up);

    float targetM[9] = {
        right[0], up[0], -fwd[0],
        right[1], up[1], -fwd[1],
        right[2], up[2], -fwd[2]
    };

    float a = fmaxf(0.f, fminf(1.f, alpha));
    float newM[9];

    for (int i = 0; i < 9; i++)
        newM[i] = currentM[i] + (targetM[i] - currentM[i]) * a;

    for (float value : newM) if (!isfinite(value)) return;
    if (!memory::write(camAddr, offsets::Camera::CFrame, newM))
        gTargetOnScreen.store(NO, std::memory_order_release);
}

static BOOL AB_ReadCamera(uint64_t dm, AB_CameraState *out, uint64_t *outCamAddr) {
    const uint64_t cam = memory::resolve(dm, {offsets::DataModel::Workspace, offsets::Workspace::CurrentCamera});
    if (!AB_IsPtr(cam)) return NO;
    AB_CameraState cs{};
    if (!memory::read(cam, offsets::Camera::CFrame, cs.cf)) return NO;
    for (float v : cs.cf.m) if (!isfinite(v)) return NO;
    for (float v : cs.cf.pos) if (!isfinite(v)) return NO;
    if (!memory::read(cam, offsets::Camera::FieldOfView, cs.fovRad)) return NO;
    if (!isfinite(cs.fovRad) || cs.fovRad < 0.01f || cs.fovRad > float(M_PI)) cs.fovRad = 1.2217f;
    float vpf[2] = {};
    const bool floatViewport = memory::read(cam, offsets::Camera::ViewportSize, vpf);
    cs.vpW = vpf[0];
    cs.vpH = vpf[1];
    if (!floatViewport || cs.vpW <= 16.f || cs.vpH <= 16.f ||
        cs.vpW > 65535.f || cs.vpH > 65535.f || !isfinite(cs.vpW) || !isfinite(cs.vpH)) {
        uint32_t vpInt = 0;
        if (!memory::read(cam, offsets::Camera::ViewportInt16, vpInt)) return NO;
        cs.vpW = float(vpInt & 0xFFFF);
        cs.vpH = float((vpInt >> 16) & 0xFFFF);
        if (cs.vpW <= 16.f || cs.vpH <= 16.f) return NO;
    }
    cs.aspect = cs.vpW / cs.vpH;
    cs.htan = tanf(cs.fovRad * 0.5f);
    cs.htanAspect = cs.htan * cs.aspect;
    if (!isfinite(cs.aspect) || cs.aspect <= 0.f || !isfinite(cs.htan) || cs.htan <= 0.f ||
        !isfinite(cs.htanAspect) || cs.htanAspect <= 0.f) return NO;
    cs.viewMatrixValid = memory::read(memory::visualEngine(), offsets::VisualEngine::ViewMatrix, cs.viewMatrix);
    if (cs.viewMatrixValid) {
        for (float value : cs.viewMatrix) if (!isfinite(value)) cs.viewMatrixValid = NO;
        if (cs.viewMatrix[12] == 0.f && cs.viewMatrix[13] == 0.f && cs.viewMatrix[14] == 0.f) cs.viewMatrixValid = NO;
    }
    *out = cs;
    *outCamAddr = cam;
    return YES;
}

static bool AB_IsPart(uint64_t part) {
    std::string type;
    if (!memory::className(part, type)) return false;
    for (const char *name : {"BasePart", "Part", "MeshPart", "TrussPart", "WedgePart", "CornerWedgePart",
         "SpawnLocation", "Seat", "VehicleSeat", "UnionOperation", "NegateOperation", "PartOperation"}) {
        if (type == name) return true;
    }
    return false;
}

static void AB_CollectLocalCharPrims(uint64_t localModel) {
    std::unordered_set<uint64_t> prims;
    std::vector<uint64_t> pending{localModel};
    size_t budget = 512;
    while (!pending.empty() && budget--) {
        const uint64_t instance = pending.back();
        pending.pop_back();
        if (!memory::isDescendant(instance, localModel)) continue;
        if (AB_IsPart(instance)) {
            const uint64_t prim = memory::primitive(instance);
            if (AB_IsPtr(prim)) prims.insert(prim);
        }
        std::vector<memory::Address> children;
        if (memory::children(instance, children, 256)) pending.insert(pending.end(), children.begin(), children.end());
    }
    AB_SetLocalCharPrims(std::move(prims));
}

static int AB_PartSlotForName(const char *name) {
    if (!strcmp(name, "Head")) return AB_PartSlotHead;
    if (!strcmp(name, "UpperTorso") || !strcmp(name, "Torso")) return AB_PartSlotTorso;
    if (!strcmp(name, "LowerTorso")) return AB_PartSlotLowerTorso;
    if (!strcmp(name, "HumanoidRootPart")) return AB_PartSlotRoot;
    if (!strcmp(name, "LeftUpperArm") || !strcmp(name, "Left Arm")) return AB_PartSlotLeftArm;
    if (!strcmp(name, "RightUpperArm") || !strcmp(name, "Right Arm")) return AB_PartSlotRightArm;
    if (!strcmp(name, "LeftUpperLeg") || !strcmp(name, "Left Leg")) return AB_PartSlotLeftLeg;
    if (!strcmp(name, "RightUpperLeg") || !strcmp(name, "Right Leg")) return AB_PartSlotRightLeg;
    if (!strcmp(name, "LeftHand")) return AB_PartSlotLeftHand;
    if (!strcmp(name, "RightHand")) return AB_PartSlotRightHand;
    return -1;
}

struct AB_PartCacheEntry {
    uint64_t playerAddr, modelAddr, childBegin, childEnd;
    uint64_t partAddr[AB_PartSlotCount];
    uint64_t primAddr[AB_PartSlotCount];
    uint64_t humanoidAddr;
    float previousPos[AB_PartSlotCount][3];
    BOOL previousValid[AB_PartSlotCount];
    NSTimeInterval sampledAt, rescanAt;
};

static std::vector<AB_PartCacheEntry> gPartCache;

static void AB_ReadPlayers(uint64_t dm, uint64_t ps, uint64_t localPlayer,
                           std::vector<AB_CharData> &out, NSTimeInterval nowSec,
                           BOOL teamCheckEnabled, AB_TargetPart targetPart) {
    out.clear();
    int slotLimit = AB_PartSlotRoot + 1;
    if (targetPart == AB_TargetPartTorso) slotLimit = AB_PartSlotLowerTorso + 1;
    else if (targetPart == AB_TargetPartLegs) slotLimit = AB_PartSlotRightLeg + 1;
    else if (targetPart == AB_TargetPartArms) slotLimit = AB_PartSlotRightHand + 1;
    const uint64_t localTeam = memory::team(localPlayer);
    std::vector<memory::Address> players;
    if (!memory::children(ps, players, 256)) return;
    std::vector<uint64_t> liveAddrs;
    for (uint64_t player : players) {
        std::string type;
        if (player == localPlayer || !memory::className(player, type) || type != "Player") continue;
        liveAddrs.push_back(player);
        const uint64_t team = memory::team(player);
        if (teamCheckEnabled && AB_IsPtr(localTeam) && localTeam == team) continue;
        const uint64_t model = memory::character(player);
        if (!memory::isDescendant(model, dm)) continue;
        const uint64_t container = memory::resolve(model, {offsets::Instance::ChildrenStart});
        uint64_t begin = 0, end = 0;
        if (!memory::read(container, begin) || !memory::read(container, offsets::Instance::ChildrenEnd, end)) continue;
        auto found = std::find_if(gPartCache.begin(), gPartCache.end(),
            [player](const AB_PartCacheEntry &e) { return e.playerAddr == player; });
        bool usable = found != gPartCache.end() && found->modelAddr == model &&
            found->childBegin == begin && found->childEnd == end && nowSec < found->rescanAt;
        if (usable) {
            for (int idx = 0; idx < AB_PartSlotCount; ++idx) {
                if (found->partAddr[idx] && (memory::resolve(found->partAddr[idx], {offsets::Instance::Parent}) != model ||
                    memory::primitive(found->partAddr[idx]) != found->primAddr[idx])) usable = false;
            }
            if (found->humanoidAddr && memory::resolve(found->humanoidAddr, {offsets::Instance::Parent}) != model) usable = false;
        }
        if (!usable) {
            std::vector<memory::Address> children;
            if (!memory::children(model, children, 512)) continue;
            AB_PartCacheEntry fresh{};
            fresh.playerAddr = player;
            fresh.modelAddr = model;
            fresh.childBegin = begin;
            fresh.childEnd = end;
            fresh.rescanAt = nowSec + 0.5;
            for (uint64_t child : children) {
                std::string name;
                if (!memory::className(child, type)) continue;
                if (type == "Humanoid") { fresh.humanoidAddr = child; continue; }
                if (!memory::instanceName(child, name)) continue;
                const int idx = AB_PartSlotForName(name.c_str());
                if (idx < 0 || !AB_IsPart(child)) continue;
                const uint64_t prim = memory::primitive(child);
                if (!AB_IsPtr(prim)) continue;
                fresh.partAddr[idx] = child;
                fresh.primAddr[idx] = prim;
            }
            if (found == gPartCache.end()) {
                gPartCache.push_back(fresh);
                found = gPartCache.end() - 1;
            } else *found = fresh;
        }
        AB_PartCacheEntry &cache = *found;
        AB_CharData cd{};
        cd.playerAddr = player;
        cd.characterAddr = model;
        cd.humanoidAddr = cache.humanoidAddr;
        cd.health = -1.f;
        cd.maxHealth = 100.f;
        const NSTimeInterval sampleDelta = nowSec - cache.sampledAt;
        for (int idx = 0; idx < slotLimit; ++idx) {
            float pos[3];
            if (!AB_IsPtr(cache.primAddr[idx]) || !memory::read(cache.primAddr[idx], offsets::Primitive::Position, pos) ||
                !isfinite(pos[0]) || !isfinite(pos[1]) || !isfinite(pos[2])) {
                cache.previousValid[idx] = NO;
                continue;
            }
            memcpy(cd.worldPos[idx], pos, sizeof(pos));
            cd.partAddr[idx] = cache.partAddr[idx];
            cd.primAddr[idx] = cache.primAddr[idx];
            cd.worldValid[idx] = YES;
            if (cache.previousValid[idx] && sampleDelta >= 0.001 && sampleDelta <= 0.25) {
                bool valid = true;
                for (int axis = 0; axis < 3; ++axis) {
                    const float velocity = (pos[axis] - cache.previousPos[idx][axis]) / float(sampleDelta);
                    cd.assemblyVelocity[idx][axis] = velocity;
                    if (!isfinite(velocity) || fabsf(velocity) > 1000.f) valid = false;
                }
                cd.velValid[idx] = valid;
            }
            memcpy(cache.previousPos[idx], pos, sizeof(pos));
            cache.previousValid[idx] = YES;
        }
        cache.sampledAt = nowSec;
        if (cache.humanoidAddr) {
            float health = 0, maximum = 0;
            if (!memory::read(cache.humanoidAddr, offsets::Humanoid::Health, health) || !isfinite(health) || health <= 0.f) continue;
            cd.health = health;
            if (memory::read(cache.humanoidAddr, offsets::Humanoid::MaxHealth, maximum) && isfinite(maximum) && maximum > 0.f)
                cd.maxHealth = maximum;
        }
        if (cd.worldValid[AB_PartSlotHead] || cd.worldValid[AB_PartSlotTorso] || cd.worldValid[AB_PartSlotRoot]) out.push_back(cd);
    }
    gPartCache.erase(std::remove_if(gPartCache.begin(), gPartCache.end(), [&](const AB_PartCacheEntry &e) {
        return std::find(liveAddrs.begin(), liveAddrs.end(), e.playerAddr) == liveAddrs.end();
    }), gPartCache.end());
    gLosCache.erase(std::remove_if(gLosCache.begin(), gLosCache.end(), [nowSec](const AB_LosEntry &e) {
        return e.expiry <= nowSec;
    }), gLosCache.end());
}

static bool AB_ReadLivePartPos(const AB_CharData &cd, int idx, float out[3]) {
    if (idx < 0 || idx >= AB_PartSlotCount || !cd.worldValid[idx] ||
        memory::character(cd.playerAddr) != cd.characterAddr ||
        memory::resolve(cd.partAddr[idx], {offsets::Instance::Parent}) != cd.characterAddr) return false;
    const uint64_t primitive = memory::primitive(cd.partAddr[idx]);
    if (AB_IsPtr(primitive) && memory::readBytes(memory::addOffset(primitive, offsets::Primitive::Position), out, sizeof(float) * 3) &&
        isfinite(out[0]) && isfinite(out[1]) && isfinite(out[2])) return true;
    memcpy(out, cd.worldPos[idx], sizeof(float) * 3);
    return isfinite(out[0]) && isfinite(out[1]) && isfinite(out[2]);
}

static int AB_PartCandidates(AB_TargetPart targetPart, int out[4]) {
    out[0] = AB_PartSlotHead;
    out[1] = -1;
    out[2] = -1;
    out[3] = -1;

    switch (targetPart) {
        case AB_TargetPartTorso:
            out[0] = AB_PartSlotTorso;
            out[1] = AB_PartSlotLowerTorso;
            return 2;

        case AB_TargetPartArms:
            out[0] = AB_PartSlotLeftArm;
            out[1] = AB_PartSlotRightArm;
            out[2] = AB_PartSlotLeftHand;
            out[3] = AB_PartSlotRightHand;
            return 4;

        case AB_TargetPartLegs:
            out[0] = AB_PartSlotLeftLeg;
            out[1] = AB_PartSlotRightLeg;
            return 2;

        case AB_TargetPartHead:
        default:
            return 1;
    }
}

static int AB_PartFallbacks(AB_TargetPart targetPart, int out[3]) {
    out[0] = AB_PartSlotTorso;
    out[1] = AB_PartSlotRoot;
    out[2] = AB_PartSlotHead;

    switch (targetPart) {
        case AB_TargetPartHead:
            out[0] = AB_PartSlotTorso;
            out[1] = AB_PartSlotRoot;
            out[2] = -1;
            return 2;

        case AB_TargetPartTorso:
            out[0] = AB_PartSlotRoot;
            out[1] = AB_PartSlotHead;
            out[2] = -1;
            return 2;

        case AB_TargetPartArms:
        case AB_TargetPartLegs:
            return 3;

        default:
            return 1;
    }
}

static bool AB_ReadAimPos(const AB_CharData &cd,
                          AB_TargetPart targetPart,
                          const AB_CameraState &cs,
                          float cx,
                          float cy,
                          float outPos[3],
                          int *outPrimaryIdx,
                          bool *outComposite) {
    if (outPrimaryIdx) *outPrimaryIdx = -1;
    if (outComposite)  *outComposite  = false;

    int cands[4] = {};
    int candCount = AB_PartCandidates(targetPart, cands);

    int idxs[5] = {};
    int idxCount = 0;
    bool requestedGroup = false;

    for (int i = 0; i < candCount && idxCount < 5; i++) {
        int idx = cands[i];

        if (idx < 0 || idx >= AB_PartSlotCount || !cd.worldValid[idx])
            continue;

        idxs[idxCount++] = idx;
    }

    if (idxCount > 0) {
        requestedGroup = true;
    } else {
        int fallbacks[3] = {};
        int fallbackCount = AB_PartFallbacks(targetPart, fallbacks);

        for (int i = 0; i < fallbackCount; i++) {
            int idx = fallbacks[i];

            if (idx < 0 || idx >= AB_PartSlotCount || !cd.worldValid[idx])
                continue;

            idxs[idxCount++] = idx;
            break;
        }

        if (idxCount == 0)
            return false;
    }

    bool averageTorso =
        requestedGroup &&
        targetPart == AB_TargetPartTorso &&
        idxCount > 1;

    int chosen = idxs[0];

    if (!averageTorso && gLockedPlayerAddr == cd.playerAddr && gLockedPartIdx >= 0) {
        for (int i = 0; i < idxCount; i++) {
            if (idxs[i] == gLockedPartIdx) {
                chosen = idxs[i];
                break;
            }
        }
    } else if (!averageTorso && idxCount > 1) {
        float bestDist2 = -1.f;

        for (int i = 0; i < idxCount; i++) {
            float p[3];

            if (!AB_ReadLivePartPos(cd, idxs[i], p))
                continue;

            float ndcX, ndcY;

            if (!AB_W2S(p, cs, &ndcX, &ndcY))
                continue;

            float ddx = AB_NX2PX(ndcX, cs.vpW) - cx;
            float ddy = AB_NY2PY(ndcY, cs.vpH) - cy;
            float d2 = ddx * ddx + ddy * ddy;

            if (bestDist2 < 0.f || d2 < bestDist2) {
                bestDist2 = d2;
                chosen = idxs[i];
            }
        }
    }

    float sum[3] = { 0.f, 0.f, 0.f };
    int sumCount = 0;

    if (averageTorso) {
        for (int i = 0; i < idxCount; i++) {
            float p[3];

            if (!AB_ReadLivePartPos(cd, idxs[i], p))
                continue;

            sum[0] += p[0];
            sum[1] += p[1];
            sum[2] += p[2];
            sumCount++;
        }
    }

    if (sumCount > 0) {
        outPos[0] = sum[0] / (float)sumCount;
        outPos[1] = sum[1] / (float)sumCount;
        outPos[2] = sum[2] / (float)sumCount;

        if (outComposite)
            *outComposite = sumCount > 1;
    } else if (!AB_ReadLivePartPos(cd, chosen, outPos)) {
        return false;
    }

    if (outPrimaryIdx)
        *outPrimaryIdx = chosen;

    return true;
}

static int AB_BuildLosCandidates(const AB_CharData &cd,
                                 AB_TargetPart targetPart,
                                 int out[8]) {
    int cands[4] = {};
    int candCount = AB_PartCandidates(targetPart, cands);
    int count = 0;

    auto push = [&](int idx) {
        if (idx < 0 || idx >= AB_PartSlotCount || !cd.worldValid[idx] || count >= 8)
            return;

        for (int i = 0; i < count; i++) {
            if (out[i] == idx)
                return;
        }

        out[count++] = idx;
    };

    for (int i = 0; i < candCount; i++)
        push(cands[i]);

    push(AB_PartSlotHead);
    push(AB_PartSlotTorso);
    push(AB_PartSlotRoot);

    return count;
}

static void AB_ApplyPrediction(float aimPos[3], const AB_CharData &cd, int partIdx, float strength) {
    if (partIdx < 0 || partIdx >= AB_PartSlotCount || !cd.velValid[partIdx])
        return;

    const float kLookahead = 0.1f;
    float scale = kLookahead * strength;

    aimPos[0] += cd.assemblyVelocity[partIdx][0] * scale;
    aimPos[1] += cd.assemblyVelocity[partIdx][1] * scale;
    aimPos[2] += cd.assemblyVelocity[partIdx][2] * scale;
}

static inline uint64_t AB_CameraInputEventCount(void) {
    return gCameraInputSequence.load(std::memory_order_acquire);
}

static void AB_ClearLock(void) {
    gTriggerTarget.store(0, std::memory_order_release);
    gLockedPlayerAddr = gLockedPrimAddr = gAcquireGraceAddr = 0;
    gLockedPartIdx = -1;
    gAcquireGraceFrames = 0;
    gLockedMissSince = 0.0;
    gLockedCharacterAddr = gLockedHumanoidAddr = 0;
    gTargetOnScreen.store(NO, std::memory_order_release);
}

static void AB_ResetTarget(void) {
    AB_ClearLock();
    gLockedAimPart = AB_TargetPartHead;
    gLockDelayEnteredAt = 0.0;
    gLockDelayPlayerAddr = 0;
    gLockDelayFired = NO;
}

static void AB_ResetGameCaches(void) {
    AB_ClearAabbSnapshot();
    gLosCache.clear();
    AB_SetLocalCharPrims({});
    gPartCache.clear();
    AB_ResetTarget();
    gCameraBreakCooldownUntil = 0.0;
}

struct AB_Runtime {
    std::vector<AB_CharData> players;
    mach_timebase_info_data_t timebase{};
    uint64_t lastTick = 0, lastCameraInputCount = AB_CameraInputEventCount();
    uint64_t dataModel = 0, place = 0, camera = 0, playersService = 0, localPlayer = 0, localCharacter = 0;
    std::string job;
    NSTimeInterval lastPlayerScan = 0, lastAabbRebuild = 0, lastLocalPrimScan = 0;
    float viewportW = 0, viewportH = 0;
    BOOL wallCheck = NO;

    AB_Runtime() { mach_timebase_info(&timebase); players.reserve(32); }
};

static void AB_ResetRuntime(AB_Runtime &runtime) {
    AB_ResetGameCaches();
    runtime.players.clear();
    runtime.lastTick = 0;
    runtime.lastCameraInputCount = AB_CameraInputEventCount();
    runtime.dataModel = runtime.place = runtime.camera = runtime.playersService = runtime.localPlayer = runtime.localCharacter = 0;
    runtime.job.clear();
    runtime.lastPlayerScan = runtime.lastAabbRebuild = runtime.lastLocalPrimScan = 0;
    runtime.viewportW = runtime.viewportH = 0;
    runtime.wallCheck = NO;
}

static bool AB_PlayerVisible(const AB_CharData &cd, AB_TargetPart targetPart, const AB_CameraState &cs, NSTimeInterval nowSec) {
    float bodyCenter[3];
    bool bodyValid = AB_ReadLivePartPos(cd, AB_PartSlotRoot, bodyCenter);
    int losCands[8] = {};
    int losCount = AB_BuildLosCandidates(cd, targetPart, losCands);
    for (int li = 0; li < losCount; li++) {
        float checkPos[3];
        if (!AB_ReadLivePartPos(cd, losCands[li], checkPos)) continue;
        bool visible = false;
        if (!AB_LosCacheGet(cd.playerAddr, nowSec, cs.cf.pos, checkPos, &visible)) {
            visible = AB_HasLOS(cs.cf.pos, checkPos, bodyValid ? bodyCenter : nullptr);
            AB_LosCacheSet(cd.playerAddr, visible, cs.cf.pos, checkPos, nowSec);
        }
        if (visible) return true;
    }
    return false;
}

static bool AB_Tick(const AimbotConfig &snap, AB_Runtime &runtime, const std::atomic<bool> &mayAim) {
    struct TriggerLockUpdate {
        uint64_t target = 0;
        ~TriggerLockUpdate() {
            gTriggerTarget.store(target, std::memory_order_release);
            gTriggerUpdateTime.store(CACurrentMediaTime(), std::memory_order_release);
        }
    } triggerLock;
    gTargetOnScreen.store(NO, std::memory_order_release);
    if (!snap.enabled || !mayAim.load()) return false;
    const uint64_t nowAbs = mach_absolute_time();
    const uint64_t elapsed = runtime.lastTick ? nowAbs - runtime.lastTick : 0;
    float dt = float(elapsed * runtime.timebase.numer / runtime.timebase.denom) / 1e9f;
    dt = fmaxf(0.0001f, fminf(dt, 0.1f));
    runtime.lastTick = nowAbs;
    const uint64_t cameraInputCount = AB_CameraInputEventCount();
    const uint64_t cameraInputDelta = cameraInputCount >= runtime.lastCameraInputCount ? cameraInputCount - runtime.lastCameraInputCount : 0;
    runtime.lastCameraInputCount = cameraInputCount;
    const NSTimeInterval nowSec = CACurrentMediaTime();
    const uint64_t dm = memory::dataModel();
    uint64_t place = 0;
    std::string job;
    if (!AB_IsPtr(dm) || !memory::read(dm, offsets::DataModel::PlaceId, place) || place == 0 ||
        !memory::readString(memory::addOffset(dm, offsets::DataModel::JobId), job, 36)) {
        if (runtime.dataModel) AB_ResetRuntime(runtime);
        return false;
    }
    if (runtime.dataModel != dm || runtime.place != place || runtime.job != job) {
        AB_ResetRuntime(runtime);
        runtime.dataModel = dm;
        runtime.place = place;
        runtime.job = job;
        runtime.lastTick = nowAbs;
    }
    AB_CameraState cs{};
    uint64_t camAddr = 0;
    if (!AB_ReadCamera(dm, &cs, &camAddr)) { AB_ResetTarget(); return false; }
    runtime.viewportW = cs.vpW;
    runtime.viewportH = cs.vpH;
    if (runtime.camera != camAddr) {
        AB_ResetGameCaches();
        runtime.players.clear();
        runtime.lastPlayerScan = runtime.lastAabbRebuild = runtime.lastLocalPrimScan = 0;
        runtime.camera = camAddr;
    }
    uint64_t ps = runtime.playersService;
    if (!AB_IsPtr(ps) || memory::resolve(ps, {offsets::Instance::Parent}) != dm) {
        ps = memory::findChild(dm, "Players");
        runtime.playersService = ps;
    }
    const uint64_t localPlayer = memory::localPlayer(ps);
    const uint64_t localCharacter = memory::character(localPlayer);
    if (runtime.localPlayer != localPlayer || runtime.localCharacter != localCharacter) {
        AB_ResetGameCaches();
        runtime.players.clear();
        runtime.lastPlayerScan = runtime.lastAabbRebuild = runtime.lastLocalPrimScan = 0;
        runtime.localPlayer = localPlayer;
        runtime.localCharacter = localCharacter;
    }
    if (!memory::isDescendant(localPlayer, ps) || !memory::isDescendant(localCharacter, dm)) {
        runtime.players.clear();
        AB_ResetTarget();
        return true;
    }
    if (snap.wallCheck != runtime.wallCheck) {
        AB_ClearAabbSnapshot();
        gLosCache.clear();
        runtime.lastAabbRebuild = runtime.lastLocalPrimScan = 0;
        runtime.wallCheck = snap.wallCheck;
    }
    if (snap.wallCheck && nowSec - runtime.lastLocalPrimScan >= 0.5) {
        runtime.lastLocalPrimScan = nowSec;
        AB_CollectLocalCharPrims(localCharacter);
    }
    if (snap.wallCheck && nowSec - runtime.lastAabbRebuild >= kAabbTTL) {
        bool expected = false;
        if (gAabbBuildPending.compare_exchange_strong(expected, true)) {
            runtime.lastAabbRebuild = nowSec;
            const uint64_t world = memory::resolve(dm, {offsets::DataModel::Workspace, offsets::Workspace::World});
            const uint64_t generation = gAabbGeneration.load();
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                @autoreleasepool {
                    try { AB_RebuildAabbCache(world, generation); } catch (...) { }
                }
                gAabbBuildPending.store(false);
            });
        }
    }
    if (nowSec - runtime.lastPlayerScan >= kPlayerScanInterval) {
        runtime.lastPlayerScan = nowSec;
        AB_ReadPlayers(dm, ps, localPlayer, runtime.players, nowSec, snap.teamCheck,
                       snap.randomAimPart ? AB_TargetPartArms : snap.targetPart);
    }
    if (runtime.players.empty()) {
        float health = 0;
        const uint64_t localTeam = memory::team(localPlayer);
        if (gLockedPlayerAddr && (memory::resolve(gLockedPlayerAddr, {offsets::Instance::Parent}) != ps ||
            memory::character(gLockedPlayerAddr) != gLockedCharacterAddr ||
            (snap.teamCheck && AB_IsPtr(localTeam) && localTeam == memory::team(gLockedPlayerAddr)) ||
            (gLockedHumanoidAddr && memory::read(gLockedHumanoidAddr, offsets::Humanoid::Health, health) &&
             isfinite(health) && health <= 0.f))) AB_ClearLock();
        return true;
    }
    if (nowSec < gCameraBreakCooldownUntil) return true;
    if (gLockedPlayerAddr && float(cameraInputDelta) > kCameraBreakThreshold) {
        AB_ClearLock();
        gCameraBreakCooldownUntil = nowSec + kCameraBreakCooldownSec;
        return true;
    }
    const float cx = cs.vpW * 0.5f;
    const float cy = cs.vpH * 0.5f;
    const bool aimToPlayer = snap.aimType == AB_AimTypeClosestToPlayer;
    AB_TargetPart targetPart = snap.randomAimPart ? gLockedAimPart : snap.targetPart;
    float bestScore2 = aimToPlayer ? INFINITY : snap.fovPixels * snap.fovPixels;
    const AB_CharData *bestTarget = nullptr;
    float bestWorldPos[3] = {};
    uint64_t bestPrimAddr = 0;
    int bestPartIdx = -1;
    float lockedDriftFrac = -1.f;

    for (const AB_CharData &cd : runtime.players) {
        if (cd.playerAddr != gLockedPlayerAddr) continue;
        if (cd.characterAddr != gLockedCharacterAddr) continue;
        int pi = -1;
        bool compositePos = false;
        float livePos[3];
        if (!AB_ReadAimPos(cd, targetPart, cs, cx, cy, livePos, &pi, &compositePos)) continue;
        float ndcX, ndcY;
        if (!AB_W2S(livePos, cs, &ndcX, &ndcY)) continue;
        const float px = AB_NX2PX(ndcX, cs.vpW);
        const float py = AB_NY2PY(ndcY, cs.vpH);
        const float pdx = px - cx;
        const float pdy = py - cy;
        const float lockedFov = snap.fovPixels * 2.f;
        if (pdx * pdx + pdy * pdy > lockedFov * lockedFov) continue;
        if (snap.wallCheck) {
            bool visAny = AB_PlayerVisible(cd, targetPart, cs, nowSec);
            if (!visAny) {
                if (gLockedMissSince == 0.0) gLockedMissSince = nowSec;
                if ((nowSec - gLockedMissSince) * 1000.0 < NSTimeInterval(kHysteresisMs)) visAny = true;
                else {
                    gAcquireGraceAddr = 0;
                    gAcquireGraceFrames = 0;
                    gLockedMissSince = 0.0;
                    continue;
                }
            } else gLockedMissSince = 0.0;
        }
        bestTarget = &cd;
        bestPartIdx = pi;
        bestPrimAddr = compositePos ? 0 : cd.primAddr[pi];
        memcpy(bestWorldPos, livePos, sizeof(bestWorldPos));
        lockedDriftFrac = sqrtf(pdx * pdx + pdy * pdy) / fmaxf(snap.fovPixels, 1.f);
        break;
    }

    if (!bestTarget) {
        for (const AB_CharData &cd : runtime.players) {
            int pi = -1;
            bool compositePos = false;
            float livePos[3];
            if (!AB_ReadAimPos(cd, targetPart, cs, cx, cy, livePos, &pi, &compositePos)) continue;
            float dx = livePos[0] - cs.cf.pos[0];
            float dy = livePos[1] - cs.cf.pos[1];
            float dz = livePos[2] - cs.cf.pos[2];
            float dist2 = dx * dx + dy * dy + dz * dz;
            if (dist2 < 0.01f || (snap.maxDistance > 0.f && dist2 > snap.maxDistance * snap.maxDistance)) continue;
            float ndcX, ndcY;
            if (!AB_W2S(livePos, cs, &ndcX, &ndcY)) continue;
            float px = AB_NX2PX(ndcX, cs.vpW);
            float py = AB_NY2PY(ndcY, cs.vpH);
            float pdx = px - cx;
            float pdy = py - cy;
            float pixDist2 = pdx * pdx + pdy * pdy;
            if (pixDist2 > snap.fovPixels * snap.fovPixels) continue;
            if (aimToPlayer ? dist2 >= bestScore2 : pixDist2 > bestScore2) continue;
            if (snap.wallCheck) {
                const bool graceActive = cd.playerAddr == gAcquireGraceAddr && gAcquireGraceFrames > 0;
                if (!graceActive && !AB_PlayerVisible(cd, targetPart, cs, nowSec)) continue;
            }

            bestScore2 = aimToPlayer ? dist2 : pixDist2;
            bestTarget = &cd;
            bestPartIdx = pi;
            bestPrimAddr = compositePos ? 0 : cd.primAddr[pi];
            memcpy(bestWorldPos, livePos, sizeof(bestWorldPos));
        }
        if (bestTarget) {
            if (bestTarget->playerAddr != gLockedPlayerAddr) {
                gAcquireGraceAddr = bestTarget->playerAddr;
                gAcquireGraceFrames = kAcquireGraceFrameCount;
                gLockedMissSince = 0.0;
                if (snap.randomAimPart) {
                    gLockedAimPart = AB_TargetPart(arc4random_uniform(4));
                    targetPart = gLockedAimPart;
                }
            } else if (gAcquireGraceFrames > 0) {
                gAcquireGraceFrames--;
                gLockedMissSince = 0.0;
            }
            gLockedPlayerAddr = bestTarget->playerAddr;
            gLockedPrimAddr = bestPrimAddr;
            gLockedPartIdx = bestPartIdx;
        } else AB_ClearLock();
    }
    if (!bestTarget) {
        gLockDelayEnteredAt = 0;
        gLockDelayPlayerAddr = 0;
        gLockDelayFired = NO;
        return true;
    }
    gLockedCharacterAddr = bestTarget->characterAddr;
    gLockedHumanoidAddr = bestTarget->humanoidAddr;
    if (snap.lockDelayMS > 0) {
        if (gLockDelayPlayerAddr != bestTarget->playerAddr) {
            gLockDelayPlayerAddr = bestTarget->playerAddr;
            gLockDelayEnteredAt = nowSec;
            gLockDelayFired = NO;
        }
        if (!gLockDelayFired) {
            const NSTimeInterval elapsedDelay = (nowSec - gLockDelayEnteredAt) * 1000.0;
            if (elapsedDelay < NSTimeInterval(snap.lockDelayMS)) return true;
            gLockDelayFired = YES;
        }
    }
    float aimPos[3];
    if (AB_IsPtr(bestPrimAddr)) {
        if (!AB_ReadLivePartPos(*bestTarget, bestPartIdx, aimPos)) memcpy(aimPos, bestWorldPos, sizeof(aimPos));
    } else memcpy(aimPos, bestWorldPos, sizeof(aimPos));
    if (snap.predictionEnabled && bestPartIdx >= 0)
        AB_ApplyPrediction(aimPos, *bestTarget, bestPartIdx, snap.predictionStrength);
    float alpha;
    if (snap.smoothness <= 0.f) alpha = 1.0f;
    else {
        float tau = snap.smoothness * 0.04f;
        alpha = fmaxf(0.f, fminf(1.f, 1.0f - expf(-dt / tau)));
    }
    if (lockedDriftFrac > 1.f) {
        const float catchup = fminf(1.f, lockedDriftFrac - 1.f);
        alpha = fmaxf(alpha, catchup);
    }
    if (!mayAim.load() || memory::dataModel() != dm) return true;
    const BOOL skipSnap = snap.smoothness <= 0.f && cameraInputDelta > 0;
    if (!skipSnap) AB_AimCamera(camAddr, cs.cf.pos, aimPos, alpha, cs.cf.m);
    gTargetOnScreen.store(YES, std::memory_order_release);
    triggerLock.target = gLockedCharacterAddr;
    return true;
}

static bool AB_CameraSwipeIsForceful(CGPoint translation, CGPoint velocity) {
    const double distance = hypot(translation.x, translation.y);
    const double speed = hypot(velocity.x, velocity.y);
    return isfinite(distance) && isfinite(speed) &&
        ((distance >= 10 && speed >= 250) || (distance >= 4 && speed >= 700));
}

@interface ABCameraInputPan : UIPanGestureRecognizer
@end

@implementation ABCameraInputPan
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
@end

@interface ABAimbotOverlayView : UIView
@property (nonatomic, copy) void (^layoutHandler)(void);
@end

@implementation ABAimbotOverlayView
- (void)layoutSubviews { [super layoutSubviews]; if (self.layoutHandler) self.layoutHandler(); }
- (void)didMoveToWindow { [super didMoveToWindow]; if (self.layoutHandler) self.layoutHandler(); }
@end

@interface AimbotRenderer () <UIGestureRecognizerDelegate>
- (void)updateScheduling;
- (void)updateOverlay;
- (void)displayFrame:(CADisplayLink *)link;
- (void)stopTimer;
- (void)tick;
- (void)cameraPanChanged:(UIPanGestureRecognizer *)pan;
@end

@implementation AimbotRenderer {
    os_unfair_lock _configLock;
    AimbotConfig _config;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    std::unique_ptr<AB_Runtime> _runtime;
    std::atomic<bool> _mayAim;
    std::atomic<bool> _cameraAvailable;
    std::atomic<float> _viewportW, _viewportH;
    __weak UIView *_hostView;
    ABAimbotOverlayView *_overlay;
    CAShapeLayer *_circle;
    CADisplayLink *_displayLink;
    ABCameraInputPan *_cameraPan;
    BOOL _cameraSwipeEscaped;
    BOOL _attached, _suspended, _paused, _cameraControlSuspended;
    BOOL _reportedAvailable;
}

+ (instancetype)sharedRenderer {
    static AimbotRenderer *renderer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ renderer = [AimbotRenderer new]; });
    return renderer;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _configLock = OS_UNFAIR_LOCK_INIT;
    _config = AimbotConfig{};
    _runtime = std::make_unique<AB_Runtime>();
    _queue = dispatch_queue_create("prism.aimbot", DISPATCH_QUEUE_SERIAL);
    _mayAim.store(false);
    _cameraAvailable.store(false);
    _viewportW.store(0);
    _viewportH.store(0);
    _cameraPan = [[ABCameraInputPan alloc] initWithTarget:self action:@selector(cameraPanChanged:)];
    _cameraPan.delegate = self;
    _cameraPan.cancelsTouchesInView = NO;
    _cameraPan.delaysTouchesBegan = NO;
    _cameraPan.delaysTouchesEnded = NO;
    _cameraPan.maximumNumberOfTouches = 1;
    _cameraPan.enabled = NO;
    _suspended = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(willResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(willResignActive:) name:UISceneWillDeactivateNotification object:nil];
    [center addObserver:self selector:@selector(didBecomeActive:) name:UISceneDidActivateNotification object:nil];
    return self;
}

- (BOOL)isRunning { return _mayAim.load(); }
- (BOOL)isAvailable { return _cameraAvailable.load(); }

- (AimbotConfig)config {
    os_unfair_lock_lock(&_configLock);
    const AimbotConfig config = _config;
    os_unfair_lock_unlock(&_configLock);
    return config;
}

- (void)setConfig:(AimbotConfig)config {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ self.config = config; });
        return;
    }
    const AimbotConfig previous = self.config;
    config.fovPixels = isfinite(config.fovPixels) ? std::clamp(config.fovPixels, 20.f, 400.f) : 120.f;
    config.smoothness = isfinite(config.smoothness) ? std::clamp(config.smoothness, 0.f, 20.f) : 5.f;
    config.predictionStrength = isfinite(config.predictionStrength) ? std::clamp(config.predictionStrength, 0.f, 3.f) : 1.f;
    config.maxDistance = isfinite(config.maxDistance) ? std::clamp(config.maxDistance, 0.f, 2000.f) : 500.f;
    config.lockDelayMS = std::clamp(config.lockDelayMS, NSInteger(0), NSInteger(1000));
    if (config.targetPart < AB_TargetPartHead || config.targetPart > AB_TargetPartLegs) config.targetPart = AB_TargetPartHead;
    if (config.aimType != AB_AimTypeClosestToPlayer) config.aimType = AB_AimTypeClosestToViewportCenter;
    config.fovR = isfinite(config.fovR) ? std::clamp(config.fovR, 0.f, 1.f) : 61.f / 255.f;
    config.fovG = isfinite(config.fovG) ? std::clamp(config.fovG, 0.f, 1.f) : 125.f / 255.f;
    config.fovB = isfinite(config.fovB) ? std::clamp(config.fovB, 0.f, 1.f) : 252.f / 255.f;
    const BOOL retarget = previous.targetPart != config.targetPart || previous.randomAimPart != config.randomAimPart ||
        previous.aimType != config.aimType || previous.teamCheck != config.teamCheck || previous.wallCheck != config.wallCheck ||
        previous.lockDelayMS != config.lockDelayMS;
    if (!config.enabled || retarget) _mayAim.store(false);
    os_unfair_lock_lock(&_configLock);
    _config = config;
    os_unfair_lock_unlock(&_configLock);
    if (retarget) dispatch_sync(_queue, ^{ AB_ResetRuntime(*self->_runtime); });
    _paused = NO;
    [self updateScheduling];
    [self updateOverlay];
    if (self.stateHandler) self.stateHandler(self.config);
}

- (void)tick {
    if (!_mayAim.load()) return;
    @autoreleasepool {
        try {
            @try {
                const bool available = AB_Tick(self.config, *_runtime, _mayAim);
                _cameraAvailable.store(available);
                _viewportW.store(_runtime->viewportW);
                _viewportH.store(_runtime->viewportH);
            } @catch (NSException *exception) {
                _mayAim.store(false);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.logHandler) self.logHandler(@"Camera aimbot stopped after a native update failure", @"error");
                    [self disable];
                });
            }
        } catch (...) {
            _mayAim.store(false);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.logHandler) self.logHandler(@"Camera aimbot stopped after a native update failure", @"error");
                [self disable];
            });
        }
    }
}

- (void)stopTimer {
    _mayAim.store(false);
    _cameraPan.enabled = NO;
    _cameraSwipeEscaped = NO;
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    dispatch_sync(_queue, ^{ AB_ResetRuntime(*self->_runtime); });
    _cameraAvailable.store(false);
    _viewportW.store(0);
    _viewportH.store(0);
    [_displayLink invalidate];
    _displayLink = nil;
    _circle.hidden = YES;
}

- (void)updateScheduling {
    UIWindow *window = _hostView.window;
    if (_cameraPan.view != window) {
        [_cameraPan.view removeGestureRecognizer:_cameraPan];
        [window addGestureRecognizer:_cameraPan];
    }
    const BOOL activeScene = !window.windowScene || window.windowScene.activationState == UISceneActivationStateForegroundActive;
    const BOOL shouldRun = self.config.enabled && _attached && !_suspended && !_paused && !_cameraControlSuspended && window && !window.hidden &&
        UIApplication.sharedApplication.applicationState == UIApplicationStateActive && activeScene;
    if (!shouldRun) {
        _cameraPan.enabled = NO;
        if (_timer || _displayLink) [self stopTimer];
        return;
    }
    if (!_cameraPan.enabled) _cameraPan.enabled = YES;
    _mayAim.store(true);
    if (!_timer) {
        _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
        const uint64_t interval = uint64_t(kAimTickSleep * NSEC_PER_SEC);
        dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, interval, NSEC_PER_MSEC / 2);
        __weak AimbotRenderer *weakSelf = self;
        dispatch_source_set_event_handler(_timer, ^{ [weakSelf tick]; });
        dispatch_resume(_timer);
    }
    if (!_displayLink) {
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayFrame:)];
        _displayLink.preferredFramesPerSecond = 60;
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (gesture != _cameraPan) return YES;
    UIView *host = _hostView;
    if (!host || !touch.view || [touch.view isDescendantOfView:host]) return NO;
    const CGPoint point = [touch locationInView:host];
    return CGRectContainsPoint(host.bounds, point) && point.x >= CGRectGetMidX(host.bounds);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

- (void)cameraPanChanged:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) _cameraSwipeEscaped = NO;
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled ||
        pan.state == UIGestureRecognizerStateFailed) { _cameraSwipeEscaped = NO; return; }
    if (pan.state != UIGestureRecognizerStateBegan && pan.state != UIGestureRecognizerStateChanged) return;
    const CGPoint translation = [pan translationInView:_hostView];
    const CGPoint velocity = [pan velocityInView:_hostView];
    [pan setTranslation:CGPointZero inView:_hostView];
    if (!_mayAim.load() || _cameraSwipeEscaped) return;
    if (AB_CameraSwipeIsForceful(translation, velocity)) {
        _cameraSwipeEscaped = YES;
        gCameraInputSequence.fetch_add(uint64_t(kCameraBreakThreshold) + 1, std::memory_order_release);
    }
}

- (void)displayFrame:(CADisplayLink *)link {
    [self updateScheduling];
    [self updateOverlay];
}

- (void)updateOverlay {
    const AimbotConfig config = self.config;
    const BOOL available = self.isAvailable;
    if (_reportedAvailable != available) {
        _reportedAvailable = available;
        if (self.stateHandler) self.stateHandler(config);
    }
    if (!_overlay || !_circle) return;
    const float vpW = _viewportW.load(), vpH = _viewportH.load();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _circle.hidden = !(config.enabled && config.fovVisible && self.isRunning && available && vpW > 0 && vpH > 0);
    if (!_circle.hidden) {
        const CGRect bounds = _overlay.bounds;
        const CGFloat rx = config.fovPixels * bounds.size.width / vpW;
        const CGFloat ry = config.fovPixels * bounds.size.height / vpH;
        _circle.frame = bounds;
        _circle.path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(CGRectGetMidX(bounds) - rx,
            CGRectGetMidY(bounds) - ry, rx * 2, ry * 2)].CGPath;
        _circle.strokeColor = [UIColor colorWithRed:config.fovR green:config.fovG blue:config.fovB alpha:1].CGColor;
        _circle.contentsScale = _hostView.window.screen.scale ?: UIScreen.mainScreen.scale;
    }
    [CATransaction commit];
}

- (void)attachToView:(UIView *)view {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self attachToView:view]; }); return; }
    if (_hostView != view) {
        [self stopTimer];
        _overlay.layoutHandler = nil;
        [_overlay removeFromSuperview];
        _hostView = view;
        _overlay = [[ABAimbotOverlayView alloc] initWithFrame:view.bounds];
        _overlay.backgroundColor = UIColor.clearColor;
        _overlay.opaque = NO;
        _overlay.userInteractionEnabled = NO;
        _overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _circle = [CAShapeLayer layer];
        _circle.fillColor = UIColor.clearColor.CGColor;
        _circle.lineWidth = 1.5f;
        _circle.opacity = 0.85f;
        _circle.hidden = YES;
        [_overlay.layer addSublayer:_circle];
        __weak AimbotRenderer *weakSelf = self;
        _overlay.layoutHandler = ^{ [weakSelf updateScheduling]; [weakSelf updateOverlay]; };
        [view insertSubview:_overlay atIndex:0];
    }
    _paused = NO;
    [self updateScheduling];
    [self updateOverlay];
}

- (void)willResignActive:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIScene.class] && notification.object != _hostView.window.windowScene) return;
    _suspended = YES;
    [self stop];
}

- (void)didBecomeActive:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIScene.class] && notification.object != _hostView.window.windowScene) return;
    _suspended = NO;
    _paused = NO;
    [self updateScheduling];
    [self updateOverlay];
    if (self.stateHandler) self.stateHandler(self.config);
}

- (void)setAttached:(BOOL)attached {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self setAttached:attached]; }); return; }
    _attached = attached;
    _paused = NO;
    [self updateScheduling];
    [self updateOverlay];
    if (self.stateHandler) self.stateHandler(self.config);
}

- (void)setCameraControlSuspended:(BOOL)suspended {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self setCameraControlSuspended:suspended]; }); return; }
    if (_cameraControlSuspended == suspended) return;
    _cameraControlSuspended = suspended;

    if (suspended) [self stopTimer];
    [self updateScheduling];
    [self updateOverlay];
    if (self.stateHandler) self.stateHandler(self.config);
}

- (void)stop {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self stop]; }); return; }
    _paused = YES;
    [self stopTimer];
    [self updateOverlay];
    if (self.stateHandler) self.stateHandler(self.config);
}

- (void)disable {
    AimbotConfig config = self.config;
    config.enabled = NO;
    self.config = config;
}

- (void)reset { self.config = AimbotConfig{}; }

- (void)detach {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self detach]; }); return; }
    [self disable];
    [self stopTimer];
    _attached = NO;
    [_cameraPan.view removeGestureRecognizer:_cameraPan];
    _overlay.layoutHandler = nil;
    [_overlay removeFromSuperview];
    _overlay = nil;
    _circle = nil;
    _hostView = nil;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_timer) dispatch_source_cancel(_timer);
    [_displayLink invalidate];
    [_cameraPan.view removeGestureRecognizer:_cameraPan];
}
@end
