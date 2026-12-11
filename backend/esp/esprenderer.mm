#import "esprenderer.h"
#include "espprojection.h"
#include "../memory/memory.h"

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>

#include <math.h>
#include <string.h>
#include <vector>
#include <utility>
#include <os/lock.h>
#include <unordered_map>
#include <unordered_set>
#include <algorithm>
#include <deque>
#include <atomic>
#include <memory>

static BOOL IsValidPtr(uint64_t addr) {
    return addr >= 0x1000ULL && addr < 0x00007fffffffffffULL;
}

template <typename T>
static T ReadPOD(uint64_t addr) {
    T v{};
    (void)memory::read(addr, v);
    return v;
}

static BOOL ReadRGB(uint64_t addr, float *r, float *g, float *b) {
    float rgb[3] = {0.f, 0.f, 0.f};
    if (!memory::read(addr, rgb)) return NO;
    if (!isfinite(rgb[0])||!isfinite(rgb[1])||!isfinite(rgb[2])||
        rgb[0]<0.f||rgb[0]>1.f||rgb[1]<0.f||rgb[1]>1.f||rgb[2]<0.f||rgb[2]>1.f) return NO;
    *r=rgb[0]; *g=rgb[1]; *b=rgb[2];
    return YES;
}

static BOOL ReadRGB8(uint64_t addr, float *r, float *g, float *b) {
    uint8_t rgb[3] = {0,0,0};
    if (!memory::read(addr, rgb)) return NO;
    *r=(float)rgb[0]/255.f; *g=(float)rgb[1]/255.f; *b=(float)rgb[2]/255.f;
    return (*r>0.f||*g>0.f||*b>0.f);
}

struct RblxCFrame {
    float m[9];
    float pos[3];
};

struct CameraState {
    RblxCFrame cf;
    float viewMatrix[16];
};

static BOOL W2S(const float world[3], const CameraState &cam, float *ndcX, float *ndcY) {
    return prism_esp::project(world, cam.viewMatrix, *ndcX, *ndcY);
}

static void ReadInstanceName(uint64_t instance, char *buf, size_t bufSize) {
    buf[0]='\0';
    if (!IsValidPtr(instance)||bufSize<2) return;
    std::string name;
    if (!memory::instanceName(instance, name) || name.size() >= bufSize) return;
    memcpy(buf, name.data(), name.size());
    buf[name.size()] = '\0';
}

static void GetChildren(uint64_t instance, uint64_t *out, NSUInteger *outCount, NSUInteger max) {
    *outCount=0;
    if (!IsValidPtr(instance)) return;
    std::vector<memory::Address> children;
    if (!memory::children(instance, children, max)) return;
    for (memory::Address child : children) out[(*outCount)++] = child;
}

static const char *const kR15Parts[] = {
    "Head", "UpperTorso", "LowerTorso", "LeftUpperArm", "LeftLowerArm",
    "RightUpperArm", "RightLowerArm", "LeftUpperLeg", "LeftLowerLeg",
    "RightUpperLeg", "RightLowerLeg", "LeftHand", "RightHand", "LeftFoot", "RightFoot"
};
static const char *const kR6Parts[] = {"Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg"};
static const int kR15Count=15;
static const int kR6Count=6;

static const int kSkelR15[][2]={{0,1},{1,2},{1,3},{3,4},{1,5},{5,6},{2,7},{7,8},{2,9},{9,10},{4,11},{6,12},{8,13},{10,14}};
static const int kSkelR6[][2]={{0,1},{1,2},{1,3},{1,4},{1,5}};
static const int kSkelR15Count=14;
static const int kSkelR6Count=5;

static uint32_t StrHash(const char *s) {
    uint32_t h=5381;
    while (*s) h=((h<<5)+h)^(uint8_t)*s++;
    return h;
}

struct PartHashEntry { uint32_t hash; int8_t idx; };
static PartHashEntry gR15Hashes[kR15Count];
static PartHashEntry gR6Hashes[kR6Count];
static bool gPartHashesReady=false;

static void EnsurePartHashes(void) {
    if (gPartHashesReady) return;
    for (int i=0;i<kR15Count;i++) gR15Hashes[i]={StrHash(kR15Parts[i]),(int8_t)i};
    for (int i=0;i<kR6Count;i++)  gR6Hashes[i]={StrHash(kR6Parts[i]),(int8_t)i};
    gPartHashesReady=true;
}

static const int kMaxParts=15;

struct PartBox3D {
    float corners[8][2];
    BOOL  valid;
};

struct BulletTracer {
    double       spawnTime;
    float        origin[3];
    float        target[3];
};

struct ObjectESP {
    uint64_t instance=0;
    uint64_t parent=0;
    char  name[64];
    float corners[8][3];
    float position[3];
};

struct ObjectScan {
    std::vector<ObjectESP> objects;
    std::deque<memory::Address> pending;
    std::vector<memory::Address> children;
    std::size_t childIndex=0, examined=0;
    NSTimeInterval nextScan=0;
    bool scanning=false;
};

struct CharData {
    uint64_t playerAddr;
    uint64_t characterAddr;
    uint64_t teamAddr;

    float worldPos[kMaxParts][3];
    BOOL  worldValid[kMaxParts];

    int  partCount;
    int  rigType;

    float health;
    float maxHealth;

    char name[64];

    float scrPts[kMaxParts][2];
    BOOL  scrValid[kMaxParts];

    float headWorldPos[3];
    BOOL  headWorldValid;

    float headSX, headSY;
    float feetSX, feetSY;
    float bbMinX, bbMinY, bbMaxX, bbMaxY;
    BOOL  onScreen;

    float teamR, teamG, teamB;
    BOOL  hasTeamColor;
    NSTimeInterval teamColorExpiry;
    BOOL  teamColorValid;

    uint32_t generation;

    uint64_t childCacheBegin;
    uint64_t childCacheEnd;
    uint64_t cachedChildPtrs[256];
    NSUInteger cachedChildCount;
    bool childCacheValid;

    uint64_t cachedPartPrims[kMaxParts];
    uint64_t cachedParts[kMaxParts];
    bool     cachedPartPrimValid[kMaxParts];
    bool     partPrimCacheValid;

    uint64_t cachedHumanoid;
    bool     humanoidCacheValid;

    float dist;

    float viewDirNX, viewDirNY, viewDirEndNX, viewDirEndNY;
    BOOL  hasViewDir;

    PartBox3D partBoxes[kMaxParts];
    int       partBoxCount;
    prism_esp::PartHull partChams[kMaxParts];
    int       partChamCount;

    float box3dEdges[12][4];
    int   box3dEdgeCount;

    float partCorners[kMaxParts][8][3];
    BOOL  partCornersValid[kMaxParts];
    float viewDirOrigin[3];
    float viewDirTarget[3];
    BOOL  viewDirCached;

    NSTimeInterval lastFullRescan;
};

static BOOL GetChildListBounds(uint64_t instance, uint64_t *outBegin, uint64_t *outEnd) {
    if (!IsValidPtr(instance)) return NO;
    const uint64_t container=memory::resolve(instance, {offsets::Instance::ChildrenStart});
    if (!IsValidPtr(container)) return NO;
    return memory::read(container, *outBegin) &&
        memory::read(container, offsets::Instance::ChildrenEnd, *outEnd);
}

struct ChildEntry { uint64_t addr; char name[64]; };

static void NameChildren(const uint64_t *children, NSUInteger count, ChildEntry *entries) {
    for (NSUInteger i=0;i<count;i++) {
        entries[i].addr=children[i];
        ReadInstanceName(children[i],entries[i].name,sizeof(entries[i].name));
    }
}

static int ReadRigPositionsNamed(const ChildEntry *entries, NSUInteger childCount,
                                 const char * const *partNames, int maxParts,
                                  const PartHashEntry *hashTable,
                                  float worldPos[][3], BOOL *worldValid,
                                  uint64_t *outPrims, uint64_t *outParts) {
    EnsurePartHashes();
    for (int i=0;i<maxParts;i++) {
        worldValid[i]=NO;
        if (outPrims) outPrims[i]=0;
        if (outParts) outParts[i]=0;
    }
    int found=0;
    for (NSUInteger ci=0;ci<childCount;ci++) {
        const char *cname=entries[ci].name;
        if (!cname[0]) continue;
        uint32_t h=StrHash(cname);
        int8_t pi=-1;
        for (int hi=0;hi<maxParts;hi++) {
            if (hashTable[hi].hash==h && strcmp(cname,partNames[hashTable[hi].idx])==0) {
                pi=hashTable[hi].idx; break;
            }
        }
        if (pi<0) continue;
        uint64_t prim=memory::primitive(entries[ci].addr);
        if (!IsValidPtr(prim)) continue;
        float pos[3]={};
        if (!memory::read(prim, offsets::Primitive::Position, pos)) continue;
        if (!isfinite(pos[0])||!isfinite(pos[1])||!isfinite(pos[2])) continue;
        worldPos[pi][0]=pos[0]; worldPos[pi][1]=pos[1]; worldPos[pi][2]=pos[2];
        worldValid[pi]=YES;
        if (outPrims) outPrims[pi]=prim;
        if (outParts) outParts[pi]=entries[ci].addr;
        found++;
    }
    return found;
}

static int ReadRigPositionsCached(const uint64_t *cachedPrims, const uint64_t *cachedParts,
                                   uint64_t character, int maxParts,
                                   float worldPos[][3], BOOL *worldValid) {
    int found=0;
    for (int i=0;i<maxParts;i++) {
        worldValid[i]=NO;
        uint64_t prim=cachedPrims[i];
        if (!IsValidPtr(prim)) continue;
        if (memory::resolve(cachedParts[i], {offsets::Instance::Parent}) != character ||
            memory::primitive(cachedParts[i]) != prim) return -1;
        float pos[3]={};
        if (!memory::read(prim, offsets::Primitive::Position, pos)) return -1;
        if (!isfinite(pos[0])||!isfinite(pos[1])||!isfinite(pos[2])) return -1;
        worldPos[i][0]=pos[0]; worldPos[i][1]=pos[1]; worldPos[i][2]=pos[2];
        worldValid[i]=YES;
        found++;
    }
    return found;
}

static void CachePartCorners(CharData *cd) {
    int nParts=(cd->rigType==0)?kR15Count:kR6Count;
    for (int i=0;i<kMaxParts;i++) cd->partCornersValid[i]=NO;
    for (int i=0;i<nParts;i++) {
        if (!cd->cachedPartPrimValid[i] || !cd->worldValid[i]) continue;
        uint64_t prim=cd->cachedPartPrims[i];
        if (!IsValidPtr(prim)) continue;
        float cf[12]; float sz[3];
        if (!memory::read(prim, offsets::Primitive::CFrame, cf)) continue;
        if (!memory::read(prim, offsets::Primitive::Size, sz)) continue;
        BOOL ok=YES;
        for (int k=0;k<12;k++) if (!isfinite(cf[k])) ok=NO;
        for (int k=0;k<3;k++) if (!isfinite(sz[k])||sz[k]<=0.f||sz[k]>400.f) ok=NO;
        if (!ok) continue;
        prism_esp::partCorners(cf, sz, cd->partCorners[i]);
        cd->partCornersValid[i]=YES;
    }
}

static BOOL ProjectPartCorners(const float corners[8][3], const CameraState &cam, PartBox3D *out) {
    for (int b=0;b<8;b++) {
        float nx,ny;
        if (!W2S(corners[b],cam,&nx,&ny)) return NO;
        out->corners[b][0]=nx;
        out->corners[b][1]=ny;
    }
    out->valid=YES;
    return YES;
}

static void BuildBox3DEdges(CharData *cd, const CameraState &cam) {
    cd->box3dEdgeCount=0;
    float xmin=1e9f,xmax=-1e9f,ymin=1e9f,ymax=-1e9f,zmin=1e9f,zmax=-1e9f;
    int count=0;
    int nParts=(cd->rigType==0)?kR15Count:kR6Count;
    for (int i=0;i<nParts;i++) {
        if (!cd->partCornersValid[i]) continue;
        for (const auto &p : cd->partCorners[i]) {
            xmin=fminf(xmin,p[0]); xmax=fmaxf(xmax,p[0]);
            ymin=fminf(ymin,p[1]); ymax=fmaxf(ymax,p[1]);
            zmin=fminf(zmin,p[2]); zmax=fmaxf(zmax,p[2]);
            count++;
        }
    }
    if (count<2) return;

    float corners[8][3]={
        {xmin,ymin,zmin},{xmax,ymin,zmin},{xmin,ymax,zmin},{xmax,ymax,zmin},
        {xmin,ymin,zmax},{xmax,ymin,zmax},{xmin,ymax,zmax},{xmax,ymax,zmax},
    };
    static const int edges[12][2]={
        {0,1},{2,3},{4,5},{6,7},
        {0,2},{1,3},{4,6},{5,7},
        {0,4},{1,5},{2,6},{3,7},
    };
    int ecount=0;
    for (int e=0;e<12;e++) {
        float na[2],nb[2];
        BOOL oa=W2S(corners[edges[e][0]],cam,&na[0],&na[1]);
        BOOL ob=W2S(corners[edges[e][1]],cam,&nb[0],&nb[1]);
        if (!oa||!ob) continue;
        cd->box3dEdges[ecount][0]=na[0]; cd->box3dEdges[ecount][1]=na[1];
        cd->box3dEdges[ecount][2]=nb[0]; cd->box3dEdges[ecount][3]=nb[1];
        ecount++;
    }
    cd->box3dEdgeCount=ecount;
}

static void CacheViewDir(CharData *cd, float viewDirLength) {
    cd->viewDirCached=NO;
    if (!cd->worldValid[0]) return;
    uint64_t headPrim=cd->cachedPartPrims[0];
    if (!IsValidPtr(headPrim)) return;
    float cf[12];
    if (!memory::read(headPrim, offsets::Primitive::CFrame, cf)) return;
    float dir[3]={-cf[2],-cf[5],-cf[8]};
    float l=sqrtf(dir[0]*dir[0]+dir[1]*dir[1]+dir[2]*dir[2]);
    if (!isfinite(l)||l<1e-5f) return;
    const float *hw=cd->worldPos[0];
    for (int k=0;k<3;k++) {
        cd->viewDirOrigin[k]=hw[k];
        cd->viewDirTarget[k]=hw[k]+(dir[k]/l)*viewDirLength;
    }
    cd->viewDirCached=YES;
}

static void BuildViewDir(CharData *cd, const CameraState &cam) {
    cd->hasViewDir=NO;
    if (!cd->viewDirCached) return;
    float na[2],nb[2];
    if (!W2S(cd->viewDirOrigin,cam,&na[0],&na[1])) return;
    if (!W2S(cd->viewDirTarget,cam,&nb[0],&nb[1])) return;
    cd->viewDirNX=na[0]; cd->viewDirNY=na[1];
    cd->viewDirEndNX=nb[0]; cd->viewDirEndNY=nb[1];
    cd->hasViewDir=YES;
}

static BOOL BuildCharData(uint64_t playerAddr, CharData *out, uint64_t charModelAddr);

static const NSTimeInterval kTeamRefreshInterval=3.0;

static void RefreshTeamColorIfStale(CharData *cd, NSTimeInterval now) {
    if (cd->teamColorValid && now<cd->teamColorExpiry) return;
    float r=0.f,g=0.f,b=0.f; BOOL got=NO;
    if (!got&&IsValidPtr(cd->teamAddr)) {
        if (ReadRGB8(cd->teamAddr+offsets::Team::TeamColor,&r,&g,&b)) got=YES;
        if (!got) {
            uint64_t p=ReadPOD<uint64_t>(cd->teamAddr+offsets::Team::TeamColor);
            if (IsValidPtr(p)) {
                if (ReadRGB8(p+offsets::BasePart::Color3,&r,&g,&b)) got=YES;
                if (!got&&ReadRGB(p+offsets::BasePart::Color3,&r,&g,&b)) got=YES;
            }
        }
    }
    if (!got&&IsValidPtr(cd->playerAddr)) {
        if (ReadRGB8(cd->playerAddr+offsets::Player::TeamColor,&r,&g,&b)) got=YES;
        if (!got) {
            uint64_t p=ReadPOD<uint64_t>(cd->playerAddr+offsets::Player::TeamColor);
            if (IsValidPtr(p)) {
                if (ReadRGB8(p+offsets::BasePart::Color3,&r,&g,&b)) got=YES;
                if (!got&&ReadRGB(p+offsets::BasePart::Color3,&r,&g,&b)) got=YES;
            }
        }
    }
    cd->teamR=r; cd->teamG=g; cd->teamB=b;
    cd->hasTeamColor=got;
    cd->teamColorExpiry=now+kTeamRefreshInterval;
    cd->teamColorValid=YES;
}

static void ProjectPlayerAll(CharData *cd, const CameraState &cam, const ESPConfig &cfg) {
    cd->onScreen=NO; cd->dist=0.f;
    cd->box3dEdgeCount=0; cd->partBoxCount=0; cd->partChamCount=0; cd->hasViewDir=NO;
    cd->headWorldValid=NO;

    const int nParts=(cd->rigType==0)?kR15Count:kR6Count;
    float minX=INFINITY,minY=INFINITY,maxX=-INFINITY,maxY=-INFINITY;
    int referencePart=-1;
    for (int i=0;i<nParts;i++) {
        cd->scrValid[i]=NO;
        if (!cd->worldValid[i]) continue;
        if (referencePart<0) referencePart=i;
        cd->scrValid[i]=W2S(cd->worldPos[i],cam,&cd->scrPts[i][0],&cd->scrPts[i][1]);
        float bounds[4];
        if (!cd->partCornersValid[i] || !prism_esp::projectBounds(cd->partCorners[i],cam.viewMatrix,bounds)) continue;
        minX=fminf(minX,bounds[0]); minY=fminf(minY,bounds[1]);
        maxX=fmaxf(maxX,bounds[2]); maxY=fmaxf(maxY,bounds[3]);
    }
    if (referencePart<0) return;
    const float *position=cd->worldPos[referencePart];
    const float dx=position[0]-cam.cf.pos[0],dy=position[1]-cam.cf.pos[1],dz=position[2]-cam.cf.pos[2];
    cd->dist=sqrtf(dx*dx+dy*dy+dz*dz);
    if (!isfinite(cd->dist)) return;
    cd->onScreen=minX<maxX && minY<maxY && maxX>=-1.f && minX<=1.f && maxY>=-1.f && minY<=1.f;
    if (!cd->onScreen) return;
    cd->bbMinX=minX; cd->bbMinY=minY; cd->bbMaxX=maxX; cd->bbMaxY=maxY;
    cd->headSX=cd->feetSX=(minX+maxX)*0.5f;
    cd->headSY=maxY; cd->feetSY=minY;
    cd->headWorldValid=cd->worldValid[0];
    if (cd->headWorldValid) memcpy(cd->headWorldPos,cd->worldPos[0],sizeof(cd->headWorldPos));
    if (cfg.showBox3D) BuildBox3DEdges(cd,cam);
    if (cfg.showPartBoxes||cfg.showPartBoxBorder) {
        for (int i=0;i<nParts;i++) {
            if (!cd->partCornersValid[i]) continue;
            PartBox3D box{};
            if (ProjectPartCorners(cd->partCorners[i],cam,&box)) cd->partBoxes[cd->partBoxCount++]=box;
        }
    }
    if (cfg.showHighlightChams) {
        for (int i=0;i<nParts;i++) {
            if (!cd->partCornersValid[i]) continue;
            float shell[8][3];
            for (int axis=0;axis<3;axis++) {
                const float center=(cd->partCorners[i][0][axis]+cd->partCorners[i][7][axis])*0.5f;
                for (int corner=0;corner<8;corner++)
                    shell[corner][axis]=center+(cd->partCorners[i][corner][axis]-center)*1.035f;
            }
            prism_esp::PartHull hull{};
            if (prism_esp::projectPartHull(shell,cam.viewMatrix,hull)) cd->partChams[cd->partChamCount++]=hull;
        }
    }
    if (cfg.showViewDir) BuildViewDir(cd,cam);
}

static BOOL BuildCharData(uint64_t playerAddr, CharData *out, uint64_t charModelAddr) {
    const uint64_t charModel=IsValidPtr(charModelAddr)?charModelAddr:memory::character(playerAddr);
    if (!IsValidPtr(charModel)) return NO;
    if (out->characterAddr!=charModel) {
        *out=CharData{};
        out->characterAddr=charModel;
    }
    const uint64_t previousTeam=out->teamAddr;
    float savedTR=out->teamR, savedTG=out->teamG, savedTB=out->teamB;
    BOOL savedHTC=out->hasTeamColor;
    NSTimeInterval savedExp=out->teamColorExpiry;
    BOOL savedTCV=out->teamColorValid;
    uint32_t savedGen=out->generation;

    uint64_t savedCacheBegin=out->childCacheBegin, savedCacheEnd=out->childCacheEnd;
    bool savedCacheValid=out->childCacheValid;
    NSUInteger savedChildCount=out->cachedChildCount;
    uint64_t savedChildPtrs[256];
    if (savedCacheValid&&savedChildCount>0)
        memcpy(savedChildPtrs,out->cachedChildPtrs,savedChildCount*sizeof(uint64_t));

    bool savedPartPrimCacheValid=out->partPrimCacheValid;
    int savedRigType=out->rigType;
    uint64_t savedPartPrims[kMaxParts]; bool savedPartPrimValid[kMaxParts];
    uint64_t savedParts[kMaxParts];
    memcpy(savedPartPrims,out->cachedPartPrims,sizeof(savedPartPrims));
    memcpy(savedParts,out->cachedParts,sizeof(savedParts));
    memcpy(savedPartPrimValid,out->cachedPartPrimValid,sizeof(savedPartPrimValid));

    uint64_t savedHumanoid=out->cachedHumanoid;
    bool savedHumanoidValid=out->humanoidCacheValid;

    float savedWorldPos[kMaxParts][3];
    BOOL savedWorldValid[kMaxParts];
    memcpy(savedWorldPos,out->worldPos,sizeof(savedWorldPos));
    memcpy(savedWorldValid,out->worldValid,sizeof(savedWorldValid));

    NSTimeInterval nowTS=[NSDate timeIntervalSinceReferenceDate];
    static const NSTimeInterval kForceFullRescanInterval=2.0;
    bool forceRescan=(nowTS-out->lastFullRescan)>kForceFullRescanInterval ||
        (savedHumanoidValid && memory::resolve(savedHumanoid,{offsets::Instance::Parent})!=charModel);

    out->playerAddr=playerAddr; out->teamAddr=0; out->partCount=0; out->rigType=0;
    out->health=-1.f; out->maxHealth=100.f; out->name[0]='\0';
    out->onScreen=NO;
    out->headSX=out->headSY=out->feetSX=out->feetSY=0.f;
    out->bbMinX=out->bbMinY=out->bbMaxX=out->bbMaxY=0.f;
    out->dist=0.f; out->box3dEdgeCount=0; out->partBoxCount=0; out->partChamCount=0; out->hasViewDir=NO;
    out->headWorldValid=NO;
    memset(out->worldPos,0,sizeof(out->worldPos));
    memset(out->worldValid,0,sizeof(out->worldValid));
    memset(out->scrPts,0,sizeof(out->scrPts));
    memset(out->scrValid,0,sizeof(out->scrValid));

    out->teamR=savedTR; out->teamG=savedTG; out->teamB=savedTB;
    out->hasTeamColor=savedHTC; out->teamColorExpiry=savedExp;
    out->teamColorValid=savedTCV; out->generation=savedGen;

    out->teamAddr=memory::team(playerAddr);
    if (previousTeam!=out->teamAddr) out->teamColorValid=NO;

    ReadInstanceName(playerAddr,out->name,sizeof(out->name));
    if (out->name[0]=='\0') return NO;

    uint64_t newBegin=0,newEnd=0;
    BOOL hdrOk=GetChildListBounds(charModel,&newBegin,&newEnd);
    bool childListUnchanged=(hdrOk&&savedCacheValid&&newBegin==savedCacheBegin&&
                             newEnd==savedCacheEnd&&savedChildCount>0&&!forceRescan);

    if (childListUnchanged) {
        out->childCacheBegin=savedCacheBegin; out->childCacheEnd=savedCacheEnd;
        out->cachedChildCount=savedChildCount;
        memcpy(out->cachedChildPtrs,savedChildPtrs,savedChildCount*sizeof(uint64_t));
        out->childCacheValid=true;
    } else {
        GetChildren(charModel,out->cachedChildPtrs,&out->cachedChildCount,256);
        out->childCacheBegin=newBegin; out->childCacheEnd=newEnd;
        out->childCacheValid=(out->cachedChildCount>0);
        savedPartPrimCacheValid=false; savedHumanoidValid=false;
    }
    if (out->cachedChildCount==0) return NO;

    int found=0;
    if (childListUnchanged&&savedPartPrimCacheValid) {
        int maxParts=(savedRigType==0)?kR15Count:kR6Count;
        found=ReadRigPositionsCached(savedPartPrims,savedParts,charModel,maxParts,out->worldPos,out->worldValid);
        BOOL implausible=NO;
        if (found>=2) {
            static const float kMaxPlausibleJump2=40.f*40.f;
            for (int i=0;i<maxParts;i++) {
                if (!out->worldValid[i]||!savedWorldValid[i]) continue;
                float dx=out->worldPos[i][0]-savedWorldPos[i][0];
                float dy=out->worldPos[i][1]-savedWorldPos[i][1];
                float dz=out->worldPos[i][2]-savedWorldPos[i][2];
                if (dx*dx+dy*dy+dz*dz>kMaxPlausibleJump2) { implausible=YES; break; }
            }
        }
        if (found>=2&&!implausible) {
            out->rigType=savedRigType; out->partCount=found; out->partPrimCacheValid=true;
            memcpy(out->cachedPartPrims,savedPartPrims,sizeof(savedPartPrims));
            memcpy(out->cachedParts,savedParts,sizeof(savedParts));
            memcpy(out->cachedPartPrimValid,savedPartPrimValid,sizeof(savedPartPrimValid));
        } else {
            savedPartPrimCacheValid=false;
            savedHumanoidValid=false;
            GetChildren(charModel,out->cachedChildPtrs,&out->cachedChildCount,256);
            out->childCacheValid=out->cachedChildCount>0;
            if (!out->childCacheValid) return NO;
            memset(out->worldPos,0,sizeof(out->worldPos));
            memset(out->worldValid,0,sizeof(out->worldValid));
        }
    }

    if (!savedPartPrimCacheValid||found<2) {
        out->lastFullRescan=nowTS;
        static __thread ChildEntry childEntries[256];
        NameChildren(out->cachedChildPtrs,out->cachedChildCount,childEntries);
        found=ReadRigPositionsNamed(childEntries,out->cachedChildCount,
                                    kR15Parts,kR15Count,gR15Hashes,
                                    out->worldPos,out->worldValid,out->cachedPartPrims,out->cachedParts);
        if (found>=2) {
            out->rigType=0; out->partCount=found; out->partPrimCacheValid=true;
            for (int i=0;i<kR15Count;i++) out->cachedPartPrimValid[i]=IsValidPtr(out->cachedPartPrims[i]);
        } else {
            memset(out->worldPos,0,sizeof(out->worldPos));
            memset(out->worldValid,0,sizeof(out->worldValid));
            found=ReadRigPositionsNamed(childEntries,out->cachedChildCount,
                                        kR6Parts,kR6Count,gR6Hashes,
                                        out->worldPos,out->worldValid,out->cachedPartPrims,out->cachedParts);
            if (found==0) return NO;
            out->rigType=1; out->partCount=found; out->partPrimCacheValid=true;
            for (int i=0;i<kR6Count;i++) out->cachedPartPrimValid[i]=IsValidPtr(out->cachedPartPrims[i]);
        }
        if (!savedHumanoidValid) {
            for (NSUInteger ci=0;ci<out->cachedChildCount;ci++) {
                if (strcmp(childEntries[ci].name,"Humanoid")==0) {
                    out->cachedHumanoid=childEntries[ci].addr;
                    out->humanoidCacheValid=savedHumanoidValid=true;
                    break;
                }
            }
        }
    } else {
        out->humanoidCacheValid=savedHumanoidValid;
        out->cachedHumanoid=savedHumanoid;
    }

    if (!out->humanoidCacheValid) {
        static __thread ChildEntry childEntries[256];
        NameChildren(out->cachedChildPtrs,out->cachedChildCount,childEntries);
        for (NSUInteger ci=0;ci<out->cachedChildCount;ci++) {
            if (strcmp(childEntries[ci].name,"Humanoid")==0) {
                out->cachedHumanoid=childEntries[ci].addr;
                out->humanoidCacheValid=true; break;
            }
        }
    }

    uint64_t humanoid=out->cachedHumanoid;
    if (IsValidPtr(humanoid) && memory::resolve(humanoid,{offsets::Instance::Parent})==charModel) {
        float health=0.f,maxHealth=0.f;
        if (memory::read(humanoid,offsets::Humanoid::Health,health) && isfinite(health) && health>=0.f) out->health=health;
        if (memory::read(humanoid,offsets::Humanoid::MaxHealth,maxHealth) && isfinite(maxHealth) && maxHealth>0.f) out->maxHealth=maxHealth;
        if (out->health==0.f) return NO;
    }
    out->generation=savedGen+1;
    return YES;
}

static const int kMaxRenderPlayers=64;
static const int kMaxRenderMarkers=256;

struct PlayerHighlights {
    uint64_t dataModel=0, placeID=0;
    std::string jobID;
    std::unordered_set<int64_t> userIDs;
};

struct RenderMarker {
    int64_t userID;
    char name[64];
    float dist;
    float anchorNX, anchorNY;
    float directionNX, directionNY;
    BOOL onScreen, behind, isLocal;
};

struct RenderPlayer {
    char  name[64];
    float dist;
    float health, maxHealth;
    int   relation;
    int   rigType;

    float headNX, headNY;
    float feetNX, feetNY;
    float bbMinX, bbMinY, bbMaxX, bbMaxY;
    BOOL  onScreen;

    float scrPts[kMaxParts][2];
    BOOL  scrValid[kMaxParts];

    float colR, colG, colB;

    float viewDirNX, viewDirNY, viewDirEndNX, viewDirEndNY;
    BOOL  hasViewDir;

    PartBox3D partBoxes[kMaxParts];
    int       partBoxCount;
    prism_esp::PartHull partChams[kMaxParts];
    int       partChamCount;

    float box3dEdges[12][4];
    int   box3dEdgeCount;
};

struct RenderObject {
    char  name[64];
    float corners[8][2];
    float labelNX, labelNY;
};

static const int kMaxRenderObjects=200;

struct RenderSnapshot {
    RenderPlayer  players[kMaxRenderPlayers];
    int           count;
    RenderMarker  markers[kMaxRenderMarkers];
    int           markerCount;
    uint64_t      markerGeneration;
    RenderObject  objects[kMaxRenderObjects];
    int           objectCount;
    ESPConfig     cfg;
    BulletTracer  tracers[128];
    int           tracerCount;
    double        frameTime;
    CameraState   camera;
    uint64_t      generation;
};

static BOOL ReadMarkerPart(uint64_t part, uint64_t character, float position[3], float *halfHeight) {
    if (!position || !halfHeight || !IsValidPtr(part) || !memory::isDescendant(part,character)) return NO;
    std::string className;
    if (!memory::className(part,className) ||
        (className!="BasePart" && className!="Part" && className!="MeshPart" && className!="UnionOperation" &&
         className!="WedgePart" && className!="TrussPart" && className!="CornerWedgePart" &&
         className!="SpawnLocation" && className!="Seat" && className!="VehicleSeat" &&
         className!="NegateOperation" && className!="PartOperation")) return NO;
    const uint64_t primitive=memory::primitive(part);
    if (!IsValidPtr(primitive) || !memory::readBytes(memory::addOffset(primitive,offsets::Primitive::Position),position,3*sizeof(float))) return NO;
    for (int axis=0;axis<3;axis++) if (!isfinite(position[axis])) return NO;
    *halfHeight=0.5f;
    float cframe[12],size[3];
    if (memory::read(primitive,offsets::Primitive::CFrame,cframe) &&
        memory::read(primitive,offsets::Primitive::Size,size)) {
        BOOL valid=YES;
        for (float value : cframe) if (!isfinite(value)) valid=NO;
        for (float value : size) if (!isfinite(value) || value<=0.f || value>400.f) valid=NO;
        if (valid) {
            const float extent=0.5f*(fabsf(cframe[3])*size[0]+fabsf(cframe[4])*size[1]+fabsf(cframe[5])*size[2]);
            if (isfinite(extent) && extent>0.f && extent<=600.f) *halfHeight=extent;
        }
    }
    return memory::primitive(part)==primitive && memory::isDescendant(part,character);
}

static BOOL BuildRenderMarker(uint64_t player, int64_t userID, uint64_t players, uint64_t workspace,
                             uint64_t localPlayer, const CameraState &camera, RenderMarker *out) {
    if (!out) return NO;
    const uint64_t character=memory::character(player);
    if (!IsValidPtr(character) || !memory::isDescendant(character,workspace)) return NO;
    std::string characterClass;
    if (!memory::className(character,characterClass) || characterClass!="Model") return NO;
    float position[3]={},halfHeight=0.5f;
    BOOL found=NO,hasHead=NO;
    uint64_t root=0;
    std::vector<memory::Address> parts;
    if (memory::children(character,parts,256)) {
        for (uint64_t part : parts) {
            char name[64];
            ReadInstanceName(part,name,sizeof(name));
            if (strcmp(name,"HumanoidRootPart")==0) root=part;
            if (strcmp(name,"Head")==0 && ReadMarkerPart(part,character,position,&halfHeight)) {
                found=hasHead=YES;
                break;
            }
        }
    }
    if (!found) {
        if (!root) root=memory::findChild(character,"HumanoidRootPart");
        found=ReadMarkerPart(root,character,position,&halfHeight);
    }
    if (!found) found=ReadMarkerPart(memory::primaryPart(character),character,position,&halfHeight);
    if (!found) return NO;
    const double dx=(double)position[0]-camera.cf.pos[0];
    const double dy=(double)position[1]-camera.cf.pos[1];
    const double dz=(double)position[2]-camera.cf.pos[2];
    out->dist=(float)std::hypot(std::hypot(dx,dy),dz);
    if (!isfinite(out->dist)) return NO;

    position[1]+=halfHeight+(hasHead?0.75f:2.75f);
    const prism_esp::ClipPoint clip=prism_esp::worldToClip(position,camera.viewMatrix);
    if (!isfinite(clip.x) || !isfinite(clip.y) || !isfinite(clip.w)) return NO;
    out->onScreen=W2S(position,camera,&out->anchorNX,&out->anchorNY) &&
        fabsf(out->anchorNX)<=1.f && fabsf(out->anchorNY)<=1.f;
    out->behind=clip.w<0.f;
    const double length=std::hypot((double)clip.x,(double)clip.y);
    out->directionNX=length>1e-6?(float)(clip.x/length):0.f;
    out->directionNY=length>1e-6?(float)(clip.y/length):-1.f;
    out->userID=userID;
    out->isLocal=player==localPlayer;
    ReadInstanceName(player,out->name,sizeof(out->name));
    int64_t currentID=0;
    return memory::character(player)==character && memory::isDescendant(character,workspace) &&
        memory::resolve(player,{offsets::Instance::Parent})==players &&
        memory::read(player,offsets::Player::UserId,currentID) && currentID==userID;
}

static uint64_t GlyphKeyContent(NSString *s, CTFontRef font) {
    const char *utf8=[s UTF8String];
    uint64_t h=14695981039346656037ULL;
    if (utf8) { while (*utf8) { h^=(uint8_t)*utf8++; h*=1099511628211ULL; } }
    h^=(uintptr_t)font; h*=1099511628211ULL;
    return h;
}

struct GlyphEntry {
    id<MTLTexture> tex;
    int w,h;
    NSUInteger lastUsed;
    uint64_t   mapKey;
    GlyphEntry *prev, *next;
};

static const NSUInteger kGlyphCacheMax=256;

@interface GlyphCache : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device scale:(CGFloat)scale;
- (GlyphEntry *)entryForString:(NSString *)s font:(CTFontRef)font frame:(NSUInteger)frame;
- (void)evictIfNeeded;
@end

@implementation GlyphCache {
    id<MTLDevice> _device;
    std::unordered_map<uint64_t,GlyphEntry *> _map;
    GlyphEntry *_head, *_tail;
    NSUInteger _count;
    CGFloat _scale;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device scale:(CGFloat)scale {
    self=[super init]; _device=device; _scale=scale; _head=nullptr; _tail=nullptr; _count=0; return self;
}
- (void)_moveToHead:(GlyphEntry *)e {
    if (e==_head) return;
    if (e->prev) e->prev->next=e->next;
    if (e->next) e->next->prev=e->prev;
    if (e==_tail) _tail=e->prev;
    e->prev=nullptr; e->next=_head;
    if (_head) _head->prev=e;
    _head=e; if (!_tail) _tail=e;
}
- (GlyphEntry *)entryForString:(NSString *)s font:(CTFontRef)font frame:(NSUInteger)frame {
    if (!s.length || !font) return nullptr;
    uint64_t key=GlyphKeyContent(s,font);
    auto it=_map.find(key);
    if (it!=_map.end()) {
        GlyphEntry *e=it->second; e->lastUsed=frame; [self _moveToHead:e]; return e;
    }
    NSDictionary *attrs=@{(NSString *)kCTFontAttributeName:(__bridge id)font,
                          (NSString *)kCTForegroundColorFromContextAttributeName:@(YES)};
    NSAttributedString *astr=[[NSAttributedString alloc] initWithString:s attributes:attrs];
    CTLineRef line=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)astr);
    CGRect bounds=CTLineGetImageBounds(line,NULL);
    int tw=(int)ceil(bounds.size.width*_scale)+2;
    int th=(int)ceil(bounds.size.height*_scale)+2;
    if (tw<1) tw=1; if (th<1) th=1;
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceGray();
    CGContextRef ctx=CGBitmapContextCreate(NULL,tw,th,8,tw,cs,kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) { CFRelease(line); return nullptr; }
    CGContextScaleCTM(ctx,_scale,_scale);
    CGContextSetGrayFillColor(ctx,1.0,1.0);
    CGContextSetTextPosition(ctx,1.f/_scale-bounds.origin.x,1.f/_scale-bounds.origin.y);
    CTLineDraw(line,ctx); CFRelease(line);
    void *pixels=CGBitmapContextGetData(ctx);
    MTLTextureDescriptor *desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                  width:tw height:th mipmapped:NO];
    desc.storageMode=MTLStorageModeShared;
    id<MTLTexture> tex=[_device newTextureWithDescriptor:desc];
    if (!tex) { CGContextRelease(ctx); return nullptr; }
    [tex replaceRegion:MTLRegionMake2D(0,0,tw,th) mipmapLevel:0 withBytes:pixels bytesPerRow:tw];
    CGContextRelease(ctx);
    GlyphEntry *entry=new GlyphEntry();
    entry->tex=tex; entry->w=tw; entry->h=th;
    entry->lastUsed=frame; entry->mapKey=key;
    entry->prev=nullptr; entry->next=_head;
    if (_head) _head->prev=entry;
    _head=entry; if (!_tail) _tail=entry;
    _map[key]=entry; _count++;
    return entry;
}
- (void)evictIfNeeded {
    while (_count>kGlyphCacheMax&&_tail) {
        GlyphEntry *e=_tail; _tail=e->prev;
        if (_tail) _tail->next=nullptr; else _head=nullptr;
        _map.erase(e->mapKey); delete e; _count--;
    }
}
- (void)dealloc {
    GlyphEntry *e=_head;
    while (e) { GlyphEntry *n=e->next; delete e; e=n; }
}
@end

struct TextDrawCall { id<MTLTexture> tex; NSUInteger vertexOffset; };
struct TextReq {
    NSString *str; CTFontRef font;
    float cx,cy,r,g,b,a;
    id<MTLTexture> tex; int tw,th;
};

struct GeoVert  { float x,y,r,g,b,a; };
struct TextVert { float x,y,u,v,r,g,b,a; };

struct ESPFrameBuffers {
    id<MTLBuffer> lines, quads, chams, text;
    NSUInteger lineCapacity=0, quadCapacity=0, chamCapacity=0, textCapacity=0;
};

static const float kLineHalfWidth=1.5f;

@interface MetalESPDraw : NSObject
- (instancetype)initWithLayer:(CAMetalLayer *)layer resourceBundle:(NSBundle *)bundle;
- (BOOL)buildPipelinesWithBundle:(NSBundle *)bundle;
- (void)renderFrame:(const RenderSnapshot *)snap width:(float)W height:(float)H
   markerGeneration:(const std::atomic<uint64_t> *)markerGeneration;
- (void)thickLineFromPX:(float)ax PY:(float)ay toPX:(float)bx toPY:(float)by
                      r:(float)r g:(float)g b:(float)b a:(float)a halfWidth:(float)hw;
@end

@implementation MetalESPDraw {
    id<MTLDevice>              _device;
    id<MTLCommandQueue>        _queue;
    id<MTLRenderPipelineState> _geoPSO;
    id<MTLRenderPipelineState> _textPSO;
    id<MTLSamplerState>        _sampler;
    CAMetalLayer              *_layer;

    std::vector<GeoVert>      _lineVerts;
    std::vector<GeoVert>      _quadVerts;
    std::vector<GeoVert>      _chamVerts;
    std::vector<TextVert>     _textVerts;
    std::vector<TextDrawCall> _textDrawCalls;
    std::vector<TextReq>      _textReqs;

    GlyphCache *_glyphCache;
    CTFontRef   _fontName;
    CTFontRef   _fontDist;
    std::unordered_map<int, CTFontRef> _nameFontCache;
    NSUInteger  _frameIndex;

    ESPFrameBuffers _buffers[3];
    NSUInteger _bufferIndex;
    dispatch_semaphore_t _inflight[3];
    CGFloat _glyphScale;

    float _vpW, _vpH;
    float _lineWidth;
}

- (instancetype)initWithLayer:(CAMetalLayer *)layer resourceBundle:(NSBundle *)bundle {
    self=[super init];
    if (!self) return nil;
    _layer=layer; _device=layer.device; _queue=[_device newCommandQueue];
    if (!_queue) return nil;
    _glyphScale=layer.contentsScale;
    _glyphCache=[[GlyphCache alloc] initWithDevice:_device scale:_glyphScale];
    _fontName=CTFontCreateUIFontForLanguage(kCTFontUIFontSystem,11.0,NULL);
    _fontDist=CTFontCreateUIFontForLanguage(kCTFontUIFontSystem,10.0,NULL);
    _frameIndex=0; _bufferIndex=0;
    for (auto &slot : _inflight) slot=dispatch_semaphore_create(1);
    _vpW=1.f; _vpH=1.f; _lineWidth=kLineHalfWidth;
    if (![self buildPipelinesWithBundle:bundle]) return nil;
    _lineVerts.reserve(8192); _quadVerts.reserve(4096); _chamVerts.reserve(4096);
    _textVerts.reserve(1024); _textDrawCalls.reserve(128); _textReqs.reserve(256);
    return self;
}

- (BOOL)buildPipelinesWithBundle:(NSBundle *)bundle {
    NSError *err=nil;
    NSURL *libraryURL=[bundle URLForResource:@"espshaders" withExtension:@"metallib"];
    id<MTLLibrary> lib=libraryURL?[_device newLibraryWithURL:libraryURL error:&err]:nil;
    if (!lib) { NSLog(@"[ESP] Metal library unavailable: %@",err ?: @"overlay.bundle/espshaders.metallib is missing"); return NO; }

    auto setBlend=[](MTLRenderPipelineColorAttachmentDescriptor *ca){
        ca.blendingEnabled=YES;
        ca.sourceRGBBlendFactor=MTLBlendFactorSourceAlpha;
        ca.destinationRGBBlendFactor=MTLBlendFactorOneMinusSourceAlpha;
        ca.sourceAlphaBlendFactor=MTLBlendFactorOne;
        ca.destinationAlphaBlendFactor=MTLBlendFactorOneMinusSourceAlpha;
    };
    {
        MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
        d.vertexFunction=[lib newFunctionWithName:@"geo_vert"];
        d.fragmentFunction=[lib newFunctionWithName:@"geo_frag"];
        d.colorAttachments[0].pixelFormat=_layer.pixelFormat;
        setBlend(d.colorAttachments[0]);
        MTLVertexDescriptor *vd=[MTLVertexDescriptor new];
        vd.attributes[0].format=MTLVertexFormatFloat2; vd.attributes[0].offset=offsetof(GeoVert,x); vd.attributes[0].bufferIndex=0;
        vd.attributes[1].format=MTLVertexFormatFloat4; vd.attributes[1].offset=offsetof(GeoVert,r); vd.attributes[1].bufferIndex=0;
        vd.layouts[0].stride=sizeof(GeoVert);
        d.vertexDescriptor=vd;
        _geoPSO=[_device newRenderPipelineStateWithDescriptor:d error:&err];
        if (!_geoPSO) { NSLog(@"[ESP] Geometry pipeline failed: %@",err); return NO; }
    }
    {
        MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
        d.vertexFunction=[lib newFunctionWithName:@"text_vert"];
        d.fragmentFunction=[lib newFunctionWithName:@"text_frag"];
        d.colorAttachments[0].pixelFormat=_layer.pixelFormat;
        setBlend(d.colorAttachments[0]);
        MTLVertexDescriptor *vd=[MTLVertexDescriptor new];
        vd.attributes[0].format=MTLVertexFormatFloat2; vd.attributes[0].offset=offsetof(TextVert,x); vd.attributes[0].bufferIndex=0;
        vd.attributes[1].format=MTLVertexFormatFloat2; vd.attributes[1].offset=offsetof(TextVert,u); vd.attributes[1].bufferIndex=0;
        vd.attributes[2].format=MTLVertexFormatFloat4; vd.attributes[2].offset=offsetof(TextVert,r); vd.attributes[2].bufferIndex=0;
        vd.layouts[0].stride=sizeof(TextVert);
        d.vertexDescriptor=vd;
        _textPSO=[_device newRenderPipelineStateWithDescriptor:d error:&err];
        if (!_textPSO) { NSLog(@"[ESP] Text pipeline failed: %@",err); return NO; }
    }
    MTLSamplerDescriptor *sd=[MTLSamplerDescriptor new];
    sd.minFilter=MTLSamplerMinMagFilterLinear;
    sd.magFilter=MTLSamplerMinMagFilterLinear;
    _sampler=[_device newSamplerStateWithDescriptor:sd];
    return _sampler!=nil;
}

- (CTFontRef)nameFontForSize:(int)pt {
    auto it=_nameFontCache.find(pt);
    if (it!=_nameFontCache.end()) return it->second;
    CTFontRef f=CTFontCreateUIFontForLanguage(kCTFontUIFontSystem,(CGFloat)pt,NULL);
    _nameFontCache[pt]=f;
    return f;
}

static inline float PX2NX(float px,float W) { return (px/W)*2.f-1.f; }
static inline float PX2NY(float py,float H) { return 1.f-(py/H)*2.f; }
static inline float ENX2PX(float n,float W) { return (n+1.f)*0.5f*W; }
static inline float ENY2PY(float n,float H) { return (1.f-n)*0.5f*H; }

- (void)thickLineFromPX:(float)ax PY:(float)ay toPX:(float)bx toPY:(float)by
                      r:(float)r g:(float)g b:(float)b a:(float)a halfWidth:(float)hw {
    float dx=bx-ax, dy=by-ay;
    float len=sqrtf(dx*dx+dy*dy);
    if (len<0.001f) return;
    float px=-(dy/len)*hw, py=(dx/len)*hw;
    float nx0=PX2NX(ax+px,_vpW),ny0=PX2NY(ay+py,_vpH);
    float nx1=PX2NX(ax-px,_vpW),ny1=PX2NY(ay-py,_vpH);
    float nx2=PX2NX(bx+px,_vpW),ny2=PX2NY(by+py,_vpH);
    float nx3=PX2NX(bx-px,_vpW),ny3=PX2NY(by-py,_vpH);
    _lineVerts.push_back({nx0,ny0,r,g,b,a}); _lineVerts.push_back({nx1,ny1,r,g,b,a}); _lineVerts.push_back({nx2,ny2,r,g,b,a});
    _lineVerts.push_back({nx1,ny1,r,g,b,a}); _lineVerts.push_back({nx3,ny3,r,g,b,a}); _lineVerts.push_back({nx2,ny2,r,g,b,a});
}

- (void)lineSegPX:(float)ax PY:(float)ay PX:(float)bx PY:(float)by
                r:(float)r g:(float)g b:(float)b a:(float)a {
    [self thickLineFromPX:ax PY:ay toPX:bx toPY:by r:r g:g b:b a:a halfWidth:_lineWidth];
}

- (void)lineSegNX:(float)anx NY:(float)any NX:(float)bnx NY:(float)bny
                r:(float)r g:(float)g b:(float)b a:(float)a {
    [self lineSegPX:ENX2PX(anx,_vpW) PY:ENY2PY(any,_vpH)
                 PX:ENX2PX(bnx,_vpW) PY:ENY2PY(bny,_vpH) r:r g:g b:b a:a];
}

- (void)quadP:(float)x0 :(float)y0 :(float)x1 :(float)y1
            W:(float)W H:(float)H
            r:(float)r g:(float)g b:(float)b a:(float)a {
    float nx0=PX2NX(x0,W),nx1=PX2NX(x1,W);
    float ny0=PX2NY(y0,H),ny1=PX2NY(y1,H);
    _quadVerts.push_back({nx0,ny0,r,g,b,a}); _quadVerts.push_back({nx1,ny0,r,g,b,a}); _quadVerts.push_back({nx0,ny1,r,g,b,a});
    _quadVerts.push_back({nx1,ny0,r,g,b,a}); _quadVerts.push_back({nx1,ny1,r,g,b,a}); _quadVerts.push_back({nx0,ny1,r,g,b,a});
}

- (void)brackets:(float)x1 :(float)y1 :(float)x2 :(float)y2
               r:(float)cr g:(float)cg b:(float)cb {
    float arm=fminf(20.f,fmaxf(4.f,(x2-x1)*0.2f));
    float a=0.95f;
    [self lineSegPX:x1+arm PY:y1 PX:x1 PY:y1 r:cr g:cg b:cb a:a];
    [self lineSegPX:x1 PY:y1 PX:x1 PY:y1+arm r:cr g:cg b:cb a:a];
    [self lineSegPX:x2-arm PY:y1 PX:x2 PY:y1 r:cr g:cg b:cb a:a];
    [self lineSegPX:x2 PY:y1 PX:x2 PY:y1+arm r:cr g:cg b:cb a:a];
    [self lineSegPX:x1 PY:y2-arm PX:x1 PY:y2 r:cr g:cg b:cb a:a];
    [self lineSegPX:x1 PY:y2 PX:x1+arm PY:y2 r:cr g:cg b:cb a:a];
    [self lineSegPX:x2 PY:y2-arm PX:x2 PY:y2 r:cr g:cg b:cb a:a];
    [self lineSegPX:x2 PY:y2 PX:x2-arm PY:y2 r:cr g:cg b:cb a:a];
}

- (void)drawPartBox:(const PartBox3D *)pb r:(float)r g:(float)g b:(float)b a:(float)a border:(BOOL)border {
    static const int edges[12][2]={{0,1},{2,3},{4,5},{6,7},{0,2},{1,3},{4,6},{5,7},{0,4},{1,5},{2,6},{3,7}};
    float hw=border?fmaxf(2.0f,_lineWidth):_lineWidth;
    for (int e=0;e<12;e++) {
        float ax=ENX2PX(pb->corners[edges[e][0]][0],_vpW), ay=ENY2PY(pb->corners[edges[e][0]][1],_vpH);
        float bx=ENX2PX(pb->corners[edges[e][1]][0],_vpW), by=ENY2PY(pb->corners[edges[e][1]][1],_vpH);
        [self thickLineFromPX:ax PY:ay toPX:bx toPY:by r:r g:g b:b a:a halfWidth:hw];
    }
}

- (void)drawPartCham:(const prism_esp::PartHull *)hull color:(ESPColor)color opacity:(float)opacity {
    if (opacity<=0.f || hull->count<3 || hull->count>24) return;
    for (int index=1;index<hull->count-1;index++) {
        for (int corner : {0,index,index+1})
            _chamVerts.push_back({hull->points[corner][0],hull->points[corner][1],color.r,color.g,color.b,opacity});
    }
    const float edgeOpacity=fminf(0.9f,opacity*1.8f);
    const float halfWidth=fmaxf(0.5f,fminf(1.25f,_lineWidth*0.6f));
    for (int index=0;index<hull->count;index++) {
        const int next=(index+1)%hull->count;
        [self thickLineFromPX:ENX2PX(hull->points[index][0],_vpW) PY:ENY2PY(hull->points[index][1],_vpH)
                        toPX:ENX2PX(hull->points[next][0],_vpW) toPY:ENY2PY(hull->points[next][1],_vpH)
                           r:color.r g:color.g b:color.b a:edgeOpacity halfWidth:halfWidth];
    }
}

- (void)drawPlayerMarker:(const RenderMarker *)marker {
    const float W=_vpW,H=_vpH;
    if (W<64.f || H<64.f || !isfinite(marker->dist) || marker->dist<0.f) return;
    NSString *name=marker->name[0]?[[NSString alloc] initWithUTF8String:marker->name]:nil;
    name=name.length?[@"@" stringByAppendingString:name]:
        [NSString stringWithFormat:@"User %lld",(long long)marker->userID];
    NSString *distance=marker->dist>=10000.f?
        [NSString stringWithFormat:@"%.1fk studs ",marker->dist/1000.f]:
        [NSString stringWithFormat:@"%.0f studs ",marker->dist];
    NSString *label=[NSString stringWithFormat:@"%@%@ | %@%@",name,marker->isLocal?@" (you)":@"",
        distance,marker->behind?@" | behind":@""];
    CTFontRef font=_fontName;
    GlyphEntry *glyph=[_glyphCache entryForString:label font:font frame:_frameIndex];
    for (int pt=10;glyph && glyph->w/_glyphScale>W-16.f && pt>=6;pt--) {
        font=[self nameFontForSize:pt];
        glyph=[_glyphCache entryForString:label font:font frame:_frameIndex];
    }
    const float halfW=glyph?glyph->w*0.5f/_glyphScale:0.f;
    const float halfH=glyph?glyph->h*0.5f/_glyphScale:0.f;
    float x,y,labelX,labelY;
    auto stroke=[&](float ax,float ay,float bx,float by) {
        [self thickLineFromPX:ax PY:ay toPX:bx toPY:by r:0.01f g:0.04f b:0.08f a:0.9f halfWidth:3.f];
        [self thickLineFromPX:ax PY:ay toPX:bx toPY:by r:0.15f g:0.93f b:1.f a:1.f halfWidth:1.25f];
    };
    if (marker->onScreen) {
        if (!isfinite(marker->anchorNX) || !isfinite(marker->anchorNY)) return;
        x=std::clamp(ENX2PX(marker->anchorNX,W),18.f,W-18.f);
        y=ENY2PY(marker->anchorNY,H);
        stroke(x,y-20.f,x+8.f,y-10.f);
        stroke(x+8.f,y-10.f,x,y);
        stroke(x,y,x-8.f,y-10.f);
        stroke(x-8.f,y-10.f,x,y-20.f);
        stroke(x-17.f,y-10.f,x-12.f,y-10.f);
        stroke(x+12.f,y-10.f,x+17.f,y-10.f);
        [self quadP:x-2.f:y-12.f:x+2.f:y-8.f W:W H:H r:1.f g:0.72f b:0.2f a:1.f];
        labelX=x;
        labelY=y>=40.f?y-33.f:y+15.f;
    } else {
        if (!isfinite(marker->directionNX) || !isfinite(marker->directionNY)) return;
        double dx=(double)marker->directionNX*W,dy=-(double)marker->directionNY*H;
        double length=std::hypot(dx,dy);
        if (!isfinite(length) || length<1e-6) { dx=0; dy=1; length=1; }
        const float ux=(float)(dx/length),uy=(float)(dy/length);
        const float insetX=fminf(28.f,W*0.25f),insetY=fminf(28.f,H*0.25f);
        const float t=fminf((W*0.5f-insetX)/fmaxf(fabsf(ux),1e-6f),
                           (H*0.5f-insetY)/fmaxf(fabsf(uy),1e-6f));
        x=std::clamp(W*0.5f+ux*t,insetX,W-insetX);
        y=std::clamp(H*0.5f+uy*t,insetY,H-insetY);
        for (int step=0;step<2;step++) {
            const float cx=x-ux*step*9.f,cy=y-uy*step*9.f;
            stroke(cx+ux*7.f,cy+uy*7.f,cx-ux*5.f-uy*6.f,cy-uy*5.f+ux*6.f);
            stroke(cx+ux*7.f,cy+uy*7.f,cx-ux*5.f+uy*6.f,cy-uy*5.f-ux*6.f);
        }
        labelX=x-ux*(halfW+24.f);
        labelY=y-uy*(halfH+24.f);
    }
    if (!glyph || !glyph->tex) return;
    const float labelInsetX=fminf(halfW+5.f,W*0.5f),labelInsetY=fminf(halfH+4.f,H*0.5f);
    labelX=std::clamp(labelX,labelInsetX,W-labelInsetX);
    labelY=std::clamp(labelY,labelInsetY,H-labelInsetY);
    [self quadP:labelX-halfW-4.f:labelY-halfH-3.f:labelX+halfW+4.f:labelY+halfH+3.f
              W:W H:H r:0.015f g:0.035f b:0.065f a:0.88f];
    [self quadP:labelX-halfW-4.f:labelY-halfH-3.f:labelX-halfW-2.f:labelY+halfH+3.f
              W:W H:H r:1.f g:0.72f b:0.2f a:1.f];
    _textReqs.push_back({label,font,labelX+1.f,labelY+1.f,0,0,0,0.7f,nil,0,0});
    _textReqs.push_back({label,font,labelX,labelY,0.93f,0.98f,1.f,1.f,nil,0,0});
}

- (id<MTLBuffer>)updateBuffer:(id<MTLBuffer> __strong *)buf cap:(NSUInteger *)cap
                        bytes:(const void *)bytes count:(NSUInteger)count elemSize:(NSUInteger)elemSize {
    NSUInteger needed=count*elemSize;
    if (!needed) return nil;
    if (!(*buf)||*cap<needed) {
        NSUInteger newCap=needed*2;
        if (newCap<4096) newCap=4096;
        *buf=[_device newBufferWithLength:newCap options:MTLResourceStorageModeShared];
        *cap=newCap;
    }
    if (!*buf) return nil;
    memcpy((*buf).contents,bytes,needed);
    return *buf;
}

- (void)renderFrame:(const RenderSnapshot *)snap width:(float)W height:(float)H
   markerGeneration:(const std::atomic<uint64_t> *)markerGeneration {
    if (!isfinite(W) || !isfinite(H) || W<=0.f || H<=0.f || !_geoPSO || !_textPSO) return;
    if (_glyphScale!=_layer.contentsScale) {
        _glyphScale=_layer.contentsScale;
        _glyphCache=[[GlyphCache alloc] initWithDevice:_device scale:_glyphScale];
    }
    _vpW=W; _vpH=H;
    _lineVerts.clear(); _quadVerts.clear(); _chamVerts.clear(); _textVerts.clear();
    _textDrawCalls.clear(); _textReqs.clear();
    _frameIndex++;

    const ESPConfig &cfg=snap->cfg;
    _lineWidth=fmaxf(0.5f,fminf(8.f,cfg.lineWidth));

    auto resolveCol=[&](const RenderPlayer &p, float &or_, float &og_, float &ob_){
        if (p.relation==1) { or_=cfg.allyR; og_=cfg.allyG; ob_=cfg.allyB; }
        else if (cfg.teamColors&&(p.colR>0.f||p.colG>0.f||p.colB>0.f)) { or_=p.colR; og_=p.colG; ob_=p.colB; }
        else { or_=cfg.enemyR; og_=cfg.enemyG; ob_=cfg.enemyB; }
    };

    const BOOL hasPlayerVisuals=cfg.showBoxes || cfg.showBrackets || cfg.showSkeleton || cfg.showHighlightChams || cfg.showHealth ||
        cfg.showName || cfg.showDistance || cfg.showTracers || cfg.showViewDir || cfg.showBox3D ||
        cfg.showPartBoxes || cfg.showPartBoxBorder;
    for (int pi=0;pi<snap->count && hasPlayerVisuals;pi++) {
        const RenderPlayer &p=snap->players[pi];
        if (!p.onScreen) continue;

        float hpx=ENX2PX(p.headNX,W);
        float fpx=ENX2PX(p.feetNX,W), fpy=ENY2PY(p.feetNY,H);
        float bx1=ENX2PX(p.bbMinX,W), bx2=ENX2PX(p.bbMaxX,W);
        float boxTop=ENY2PY(p.bbMaxY,H), boxBot=ENY2PY(p.bbMinY,H);
        if (boxTop>boxBot) { float t=boxTop; boxTop=boxBot; boxBot=t; }
        if (bx2<=bx1||boxBot<=boxTop) continue;

        float boxHeightPx = boxBot - boxTop;
        float uiScale = fmaxf(0.6f, fminf(2.2f, boxHeightPx / 150.f));
        float stackCursorY = boxTop;

        float cr,cg,cb; resolveCol(p,cr,cg,cb);
        const ESPColor teamColor={cr,cg,cb};
        const ESPColor boxColor=cfg.teamColors?teamColor:cfg.boxColor;
        const ESPColor tracerColor=cfg.teamColors?teamColor:cfg.tracerColor;
        const ESPColor skeletonColor=cfg.teamColors?teamColor:cfg.skeletonColor;
        const ESPColor chamsColor=cfg.teamColors?teamColor:cfg.chamsColor;
        const ESPColor nameColor=cfg.teamColors?teamColor:cfg.nameColor;
        const ESPColor distanceColor=cfg.teamColors?ESPColor{0.859f,0.859f,0.859f}:cfg.distanceColor;

        if (cfg.showHighlightChams) {
            for (int part=0;part<p.partChamCount;part++)
                [self drawPartCham:&p.partChams[part] color:chamsColor opacity:cfg.chamsOpacity];
        }

        if (cfg.showSkeleton) {
            const int (*segs)[2]=(p.rigType==1)?kSkelR6:kSkelR15;
            int nSegs=(p.rigType==1)?kSkelR6Count:kSkelR15Count;
            for (int si=0;si<nSegs;si++) {
                int ia=segs[si][0], ib=segs[si][1];
                if (!p.scrValid[ia]||!p.scrValid[ib]) continue;
                float ax=ENX2PX(p.scrPts[ia][0],W), ay=ENY2PY(p.scrPts[ia][1],H);
                float bx=ENX2PX(p.scrPts[ib][0],W), by=ENY2PY(p.scrPts[ib][1],H);
                [self thickLineFromPX:ax PY:ay toPX:bx toPY:by r:skeletonColor.r g:skeletonColor.g b:skeletonColor.b a:0.82f halfWidth:_lineWidth];
            }
        }

        if (cfg.showTracers) {
            float tracerStartY = H;
            if (cfg.tracerPosition == 1) tracerStartY = H * 0.5f;
            else if (cfg.tracerPosition == 2) tracerStartY = 0.f;
            [self thickLineFromPX:W*0.5f PY:tracerStartY toPX:fpx toPY:fpy r:tracerColor.r g:tracerColor.g b:tracerColor.b a:cfg.tracerOpacity halfWidth:_lineWidth];
        }

        if (cfg.showBrackets)
            [self brackets:bx1:boxTop:bx2:boxBot r:boxColor.r g:boxColor.g b:boxColor.b];

        if (cfg.showBoxes) {
            [self lineSegPX:bx1 PY:boxTop PX:bx2 PY:boxTop r:boxColor.r g:boxColor.g b:boxColor.b a:0.95f];
            [self lineSegPX:bx2 PY:boxTop PX:bx2 PY:boxBot r:boxColor.r g:boxColor.g b:boxColor.b a:0.95f];
            [self lineSegPX:bx2 PY:boxBot PX:bx1 PY:boxBot r:boxColor.r g:boxColor.g b:boxColor.b a:0.95f];
            [self lineSegPX:bx1 PY:boxBot PX:bx1 PY:boxTop r:boxColor.r g:boxColor.g b:boxColor.b a:0.95f];
        }

        if (cfg.showBox3D && p.box3dEdgeCount>0) {
            for (int e=0;e<p.box3dEdgeCount;e++) {
                [self lineSegNX:p.box3dEdges[e][0] NY:p.box3dEdges[e][1]
                             NX:p.box3dEdges[e][2] NY:p.box3dEdges[e][3]
                              r:boxColor.r g:boxColor.g b:boxColor.b a:0.55f];
            }
        }

        if ((cfg.showPartBoxes||cfg.showPartBoxBorder) && p.partBoxCount>0) {
            for (int pb=0;pb<p.partBoxCount;pb++) {
                if (!p.partBoxes[pb].valid) continue;
                if (cfg.showPartBoxBorder)
                    [self drawPartBox:&p.partBoxes[pb] r:0.f g:0.f b:0.f a:0.6f border:YES];
                if (cfg.showPartBoxes)
                    [self drawPartBox:&p.partBoxes[pb] r:boxColor.r g:boxColor.g b:boxColor.b a:0.75f border:NO];
            }
        }

        if (cfg.showViewDir && p.hasViewDir) {
            [self lineSegNX:p.viewDirNX NY:p.viewDirNY NX:p.viewDirEndNX NY:p.viewDirEndNY
                          r:1.f g:0.85f b:0.f a:0.8f];
        }

        if (cfg.showHealth && p.health>=0.f && p.maxHealth>0.f) {
            float pct=fmaxf(0.f,fminf(1.f,p.health/p.maxHealth));
            float barW=fmaxf(8.f,fminf(450.f,fmaxf(16.f,fminf(180.f,boxHeightPx*0.32f))*cfg.healthScale));
            float barH=fmaxf(1.f,fminf(45.f,fmaxf(2.f,fminf(18.f,boxHeightPx*0.028f))*cfg.healthScale));
            float stackGap=fmaxf(2.f,barH*0.6f)+4.f;
            stackCursorY-=stackGap;
            stackCursorY+=cfg.healthOffset;
            float by_=stackCursorY-barH;
            float bx_=hpx-barW*0.5f;
            [self quadP:bx_-1:by_-1 :bx_+barW+1:by_+barH+1 W:W H:H r:0 g:0 b:0 a:0.5f];
            float hr=fminf(1.f,2.f-2.f*pct);
            float hg=fminf(1.f,2.f*pct)*0.824f;
            const ESPColor healthColor=cfg.teamColors?ESPColor{hr,hg,0.12f}:cfg.healthColor;
            [self quadP:bx_:by_ :bx_+barW*pct:by_+barH W:W H:H r:healthColor.r g:healthColor.g b:healthColor.b a:1.f];
            stackCursorY=by_;
        }

        if (cfg.showName && p.name[0]) {
            NSString *ns=[[NSString alloc] initWithUTF8String:p.name];
            int namePt=(int)roundf(fmaxf(6.f,fminf(32.f,cfg.nameSize*uiScale)));
            CTFontRef nameFont=[self nameFontForSize:namePt];
            float estNameH=namePt*1.35f;
            float stackGap=fmaxf(2.f,estNameH*0.12f);
            stackCursorY-=stackGap;
            float ty=stackCursorY-estNameH*0.5f-cfg.nameOffset;
            stackCursorY-=estNameH;
            _textReqs.push_back({ns,nameFont,hpx+1.f+cfg.nameOffsetX,ty+1.f,0,0,0,0.6f,nil,0,0});
            _textReqs.push_back({ns,nameFont,hpx+cfg.nameOffsetX,ty,nameColor.r,nameColor.g,nameColor.b,cfg.labelOpacity,nil,0,0});
        }

        if (cfg.showDistance && p.dist>0.f) {
            NSString *ds=[NSString stringWithFormat:@"%dm",(int)p.dist];
            float ty=fpy+cfg.distanceOffset;
            CTFontRef distanceFont=[self nameFontForSize:(int)roundf(fmaxf(6.f,fminf(24.f,cfg.distanceSize)))];
            _textReqs.push_back({ds,distanceFont,fpx+1.f+cfg.distanceOffsetX,ty+1.f,0,0,0,0.5f,nil,0,0});
            _textReqs.push_back({ds,distanceFont,fpx+cfg.distanceOffsetX,ty,distanceColor.r,distanceColor.g,distanceColor.b,cfg.labelOpacity,nil,0,0});
        }
    }

    if (cfg.showBulletTracers && snap->tracerCount>0) {
        double lifetime=cfg.tracerLifetime>0.f?cfg.tracerLifetime:4.0;
        for (int ti=0;ti<snap->tracerCount;ti++) {
            const BulletTracer &tr=snap->tracers[ti];
            double age=(snap->frameTime-tr.spawnTime)/lifetime;
            if (age>=1.0||age<0.0) continue;
            float alpha=(float)(1.0-age)*0.8f;
            float originX,originY,targetX,targetY;
            if (!W2S(tr.origin,snap->camera,&originX,&originY) || !W2S(tr.target,snap->camera,&targetX,&targetY)) continue;
            [self lineSegNX:originX NY:originY NX:targetX NY:targetY r:1.f g:0.55f b:0.f a:alpha];
        }
    }

    if (cfg.showObjectESP && snap->objectCount>0) {
        static const int objEdges[12][2]={{0,1},{2,3},{4,5},{6,7},{0,2},{1,3},{4,6},{5,7},{0,4},{1,5},{2,6},{3,7}};
        for (int oi=0;oi<snap->objectCount;oi++) {
            const RenderObject &obj=snap->objects[oi];
            for (int e=0;e<12;e++) {
                [self lineSegNX:obj.corners[objEdges[e][0]][0] NY:obj.corners[objEdges[e][0]][1]
                             NX:obj.corners[objEdges[e][1]][0] NY:obj.corners[objEdges[e][1]][1]
                              r:0.9f g:0.9f b:0.2f a:0.6f];
            }
            if (obj.name[0]) {
                NSString *ns=[[NSString alloc] initWithUTF8String:obj.name];
                float lx=ENX2PX(obj.labelNX,W), ly=ENY2PY(obj.labelNY,H)-12.f;
                _textReqs.push_back({ns,_fontDist,lx+1.f,ly+1.f,0,0,0,0.5f,nil,0,0});
                _textReqs.push_back({ns,_fontDist,lx,ly,0.9f,0.9f,0.2f,0.85f,nil,0,0});
            }
        }
    }

    if (snap->markerGeneration==markerGeneration->load())
        for (int mi=0;mi<snap->markerCount;mi++) [self drawPlayerMarker:&snap->markers[mi]];

    for (TextReq &req:_textReqs) {
        GlyphEntry *e=[_glyphCache entryForString:req.str font:req.font frame:_frameIndex];
        if (e&&e->tex) { req.tex=e->tex; req.tw=e->w; req.th=e->h; }
    }
    std::stable_sort(_textReqs.begin(),_textReqs.end(),
        [](const TextReq &a,const TextReq &b){ return (uintptr_t)(__bridge void *)a.tex<(uintptr_t)(__bridge void *)b.tex; });
    for (const TextReq &req:_textReqs) {
        if (!req.tex) continue;
        NSUInteger vertOffset=_textVerts.size();
        if (_textDrawCalls.empty()||_textDrawCalls.back().tex!=req.tex)
            _textDrawCalls.push_back({req.tex,vertOffset});
        float hw=req.tw*0.5f/_glyphScale, hh=req.th*0.5f/_glyphScale;
        float x0=PX2NX(req.cx-hw,W), x1=PX2NX(req.cx+hw,W);
        float y0=PX2NY(req.cy-hh,H), y1=PX2NY(req.cy+hh,H);
        float r=req.r,g=req.g,b=req.b,a=req.a;
        _textVerts.push_back({x0,y0,0,0,r,g,b,a}); _textVerts.push_back({x1,y0,1,0,r,g,b,a});
        _textVerts.push_back({x0,y1,0,1,r,g,b,a}); _textVerts.push_back({x1,y0,1,0,r,g,b,a});
        _textVerts.push_back({x1,y1,1,1,r,g,b,a}); _textVerts.push_back({x0,y1,0,1,r,g,b,a});
    }
    [_glyphCache evictIfNeeded];

    dispatch_semaphore_t inflight=_inflight[_bufferIndex%3];
    if (dispatch_semaphore_wait(inflight,DISPATCH_TIME_NOW)!=0) return;
    id<CAMetalDrawable> drawable=[_layer nextDrawable];
    if (!drawable) { dispatch_semaphore_signal(inflight); return; }
    ESPFrameBuffers &buffers=_buffers[_bufferIndex%3];

    if (snap->markerCount && snap->markerGeneration!=markerGeneration->load()) {
        _lineVerts.clear(); _quadVerts.clear(); _chamVerts.clear(); _textVerts.clear(); _textDrawCalls.clear();
    }

    MTLRenderPassDescriptor *rpd=[MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture=drawable.texture;
    rpd.colorAttachments[0].loadAction=MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction=MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0);

    id<MTLCommandBuffer> cmd=[_queue commandBuffer];
    id<MTLRenderCommandEncoder> enc=[cmd renderCommandEncoderWithDescriptor:rpd];
    if (!cmd || !enc) { dispatch_semaphore_signal(inflight); return; }
    [enc setViewport:(MTLViewport){0,0,(double)drawable.texture.width,(double)drawable.texture.height,0,1}];
    [enc setRenderPipelineState:_geoPSO];

    if (!_chamVerts.empty()) {
        id<MTLBuffer> cb=[self updateBuffer:&buffers.chams cap:&buffers.chamCapacity
                                      bytes:_chamVerts.data() count:_chamVerts.size() elemSize:sizeof(GeoVert)];
        if (cb) {
            [enc setVertexBuffer:cb offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:_chamVerts.size()];
        }
    }
    if (!_lineVerts.empty()) {
        id<MTLBuffer> lb=[self updateBuffer:&buffers.lines cap:&buffers.lineCapacity
                                      bytes:_lineVerts.data() count:_lineVerts.size() elemSize:sizeof(GeoVert)];
        if (lb) {
            [enc setVertexBuffer:lb offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:_lineVerts.size()];
        }
    }
    if (!_quadVerts.empty()) {
        id<MTLBuffer> qb=[self updateBuffer:&buffers.quads cap:&buffers.quadCapacity
                                      bytes:_quadVerts.data() count:_quadVerts.size() elemSize:sizeof(GeoVert)];
        if (qb) {
            [enc setVertexBuffer:qb offset:0 atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:_quadVerts.size()];
        }
    }
    if (!_textDrawCalls.empty()) {
        id<MTLBuffer> tb=[self updateBuffer:&buffers.text cap:&buffers.textCapacity
                                      bytes:_textVerts.data() count:_textVerts.size() elemSize:sizeof(TextVert)];
        if (tb) {
            [enc setRenderPipelineState:_textPSO];
            [enc setFragmentSamplerState:_sampler atIndex:0];
            [enc setVertexBuffer:tb offset:0 atIndex:0];
            for (NSUInteger di=0;di<_textDrawCalls.size();di++) {
                const TextDrawCall &dc=_textDrawCalls[di];
                NSUInteger nextOff=(di+1<_textDrawCalls.size())?_textDrawCalls[di+1].vertexOffset:_textVerts.size();
                NSUInteger cnt=nextOff-dc.vertexOffset;
                if (!cnt) continue;
                [enc setFragmentTexture:dc.tex atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:dc.vertexOffset vertexCount:cnt];
            }
        }
    }
    [enc endEncoding];
    if (snap->markerCount && snap->markerGeneration!=markerGeneration->load() &&
        (!_lineVerts.empty() || !_quadVerts.empty() || !_chamVerts.empty() || !_textVerts.empty())) {
        dispatch_semaphore_signal(inflight);
        return;
    }
    [cmd presentDrawable:drawable];
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) { (void)buffer; dispatch_semaphore_signal(inflight); }];
    _bufferIndex++;
    [cmd commit];
}

- (void)dealloc {
    if (_fontName) CFRelease(_fontName);
    if (_fontDist) CFRelease(_fontDist);
    for (auto &kv:_nameFontCache) if (kv.second) CFRelease(kv.second);
}
@end

@interface ESPRenderer ()
@property (atomic, readwrite, getter=isRunning) BOOL running;
@property (atomic, readwrite, getter=isAvailable) BOOL available;
@property (atomic,   assign) uint64_t       cachedBase;
@property (atomic,   assign) uint64_t       cachedDataModel;
@property (atomic,   assign) uint64_t       cachedPlayersService;
- (void)refreshScheduling;
- (void)hostWindowDidChange;
- (void)refreshSnapshotForGeneration:(uint64_t)generation;
- (void)invalidateHighlightsIfCurrent:(const std::shared_ptr<const PlayerHighlights> &)highlights
                      clearSelection:(BOOL)clearSelection generation:(uint64_t)generation;
@end

@interface ESPMetalView : UIView
@property (nonatomic, weak) ESPRenderer *renderer;
@end

@implementation ESPMetalView
+ (Class)layerClass { return CAMetalLayer.class; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale=self.window.screen.scale ?: UIScreen.mainScreen.scale;
    self.contentScaleFactor=scale;
    CAMetalLayer *layer=(CAMetalLayer *)self.layer;
    layer.contentsScale=scale;
    CGSize size=CGSizeMake(round(self.bounds.size.width*scale),round(self.bounds.size.height*scale));
    if (!CGSizeEqualToSize(layer.drawableSize,size)) layer.drawableSize=size;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self.renderer hostWindowDidChange];
}
@end

@implementation ESPRenderer {
    ESPConfig      _config;
    os_unfair_lock _cfgLock;
    std::shared_ptr<const PlayerHighlights> _playerHighlights;
    std::atomic<uint64_t> _markerGeneration;

    RenderSnapshot  _snapBuf[3];
    int             _writeIdx;
    int             _readIdx;
    os_unfair_lock  _snapLock;

    std::unordered_map<uint64_t,CharData> _playerMap;
    ObjectScan _objectScan;
    CAMetalLayer  *_metalLayer;
    MetalESPDraw  *_metalDraw;
    ESPMetalView  *_overlayView;
    CADisplayLink *_displayLink;
    dispatch_queue_t _workQueue;
    dispatch_source_t _updateTimer;
    std::atomic<uint64_t> _runGeneration;
    BOOL _applicationActive;
    BOOL _scenePaused;
    BOOL _attached;
    NSTimeInterval _lastPlayerUpdate;
    std::uint64_t _placeID;
    std::string _jobID;

    std::deque<BulletTracer> _bulletTracers;
    os_unfair_lock _tracerLock;
}

+ (instancetype)sharedRenderer {
    static ESPRenderer *r;
    static dispatch_once_t t;
    dispatch_once(&t,^{ r=[[ESPRenderer alloc] init]; });
    return r;
}

- (instancetype)init {
    self=[super init];
    if (!self) return nil;
    _cfgLock=OS_UNFAIR_LOCK_INIT; _snapLock=OS_UNFAIR_LOCK_INIT;
    _tracerLock=OS_UNFAIR_LOCK_INIT;
    _writeIdx=0; _readIdx=-1;
    _workQueue=dispatch_queue_create("prism.esp.memory",DISPATCH_QUEUE_SERIAL);
    _runGeneration=0;
    _markerGeneration=0;
    _applicationActive=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(applicationStateChanged:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(applicationStateChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(applicationStateChanged:) name:UISceneWillDeactivateNotification object:nil];
    [center addObserver:self selector:@selector(applicationStateChanged:) name:UISceneDidActivateNotification object:nil];
    return self;
}

- (void)log:(NSString *)msg level:(NSString *)level {
    ESPRendererLogHandler h=self.logHandler;
    if (h) h(msg,level);
    NSLog(@"[ESP][%@] %@",level,msg);
}

- (ESPConfig)config {
    os_unfair_lock_lock(&_cfgLock);
    ESPConfig config=_config;
    os_unfair_lock_unlock(&_cfgLock);
    return config;
}

- (BOOL)hasPlayerHighlights {
    os_unfair_lock_lock(&_cfgLock);
    const BOOL hasHighlights=(bool)_playerHighlights;
    os_unfair_lock_unlock(&_cfgLock);
    return hasHighlights;
}

- (void)setHighlightedPlayerIDs:(NSSet<NSNumber *> *)userIDs dataModel:(uint64_t)dataModel placeID:(uint64_t)placeID jobID:(NSString *)jobID {
    if (!NSThread.isMainThread) {
        NSSet<NSNumber *> *copiedIDs=[userIDs copy];
        NSString *copiedJob=[jobID copy];
        dispatch_async(dispatch_get_main_queue(),^{
            [self setHighlightedPlayerIDs:copiedIDs dataModel:dataModel placeID:placeID jobID:copiedJob];
        });
        return;
    }
    std::shared_ptr<const PlayerHighlights> highlights;
    if (userIDs.count) {
        const char *job=jobID.UTF8String;
        if (!IsValidPtr(dataModel) || !placeID || !job || userIDs.count>kMaxRenderMarkers) return;
        auto selection=std::make_shared<PlayerHighlights>();
        selection->dataModel=dataModel; selection->placeID=placeID; selection->jobID=job;
        for (NSNumber *number in userIDs) {
            const int64_t userID=number.longLongValue;
            if (userID<=0) return;
            selection->userIDs.insert(userID);
        }
        highlights=std::move(selection);
    }
    std::shared_ptr<const PlayerHighlights> previous;
    os_unfair_lock_lock(&_cfgLock);
    previous=_playerHighlights;
    const BOOL changed=(bool)previous!=(bool)highlights || (previous && highlights &&
        (previous->dataModel!=highlights->dataModel || previous->placeID!=highlights->placeID ||
         previous->jobID!=highlights->jobID || previous->userIDs!=highlights->userIDs));
    if (changed) {
        _playerHighlights=std::move(highlights);
        _markerGeneration.fetch_add(1);
    }
    os_unfair_lock_unlock(&_cfgLock);
    [self refreshScheduling];
    if (changed) [self displayLinkFired:nil];
}

- (void)invalidateHighlightsIfCurrent:(const std::shared_ptr<const PlayerHighlights> &)highlights
                      clearSelection:(BOOL)clearSelection generation:(uint64_t)generation {
    os_unfair_lock_lock(&_cfgLock);
    const BOOL current=highlights && self.running && generation==_runGeneration.load() && _playerHighlights==highlights;
    if (current) {
        _markerGeneration.fetch_add(1);
        if (clearSelection) _playerHighlights.reset();
    }
    os_unfair_lock_unlock(&_cfgLock);
    if (current && clearSelection) dispatch_async(dispatch_get_main_queue(),^{
        [self refreshScheduling];
        [self displayLinkFired:nil];
    });
}

- (void)setConfig:(ESPConfig)config {
    const ESPConfig defaults;
    auto clamp=[](float value,float fallback,float low,float high) {
        return fmaxf(low,fminf(high,isfinite(value)?value:fallback));
    };
    config.updateInterval=clamp(config.updateInterval,defaults.updateInterval,1.f/120.f,1.f);
    config.minDistance=clamp(config.minDistance,defaults.minDistance,0.f,10000.f);
    config.maxDistance=clamp(config.maxDistance,defaults.maxDistance,config.minDistance,10000.f);
    config.lineWidth=clamp(config.lineWidth,defaults.lineWidth,0.5f,8.f);
    config.nameSize=clamp(config.nameSize,defaults.nameSize,6.f,32.f);
    config.distanceSize=clamp(config.distanceSize,defaults.distanceSize,6.f,24.f);
    config.labelOpacity=clamp(config.labelOpacity,defaults.labelOpacity,0.f,1.f);
    config.tracerOpacity=clamp(config.tracerOpacity,defaults.tracerOpacity,0.f,1.f);
    config.chamsOpacity=clamp(config.chamsOpacity,defaults.chamsOpacity,0.f,1.f);
    config.healthScale=clamp(config.healthScale,defaults.healthScale,0.1f,4.f);
    config.viewDirLength=clamp(config.viewDirLength,defaults.viewDirLength,0.1f,100.f);
    config.tracerLifetime=clamp(config.tracerLifetime,defaults.tracerLifetime,0.1f,30.f);
    config.nameOffset=clamp(config.nameOffset,defaults.nameOffset,-300.f,300.f);
    config.distanceOffset=clamp(config.distanceOffset,defaults.distanceOffset,-300.f,300.f);
    config.healthOffset=clamp(config.healthOffset,defaults.healthOffset,-300.f,300.f);
    config.nameOffsetX=clamp(config.nameOffsetX,defaults.nameOffsetX,-300.f,300.f);
    config.distanceOffsetX=clamp(config.distanceOffsetX,defaults.distanceOffsetX,-300.f,300.f);
    config.enemyR=clamp(config.enemyR,defaults.enemyR,0.f,1.f);
    config.enemyG=clamp(config.enemyG,defaults.enemyG,0.f,1.f);
    config.enemyB=clamp(config.enemyB,defaults.enemyB,0.f,1.f);
    config.allyR=clamp(config.allyR,defaults.allyR,0.f,1.f);
    config.allyG=clamp(config.allyG,defaults.allyG,0.f,1.f);
    config.allyB=clamp(config.allyB,defaults.allyB,0.f,1.f);
    auto clampColor=[&](ESPColor color,ESPColor fallback) {
        return ESPColor{clamp(color.r,fallback.r,0.f,1.f),clamp(color.g,fallback.g,0.f,1.f),clamp(color.b,fallback.b,0.f,1.f)};
    };
    config.boxColor=clampColor(config.boxColor,defaults.boxColor);
    config.tracerColor=clampColor(config.tracerColor,defaults.tracerColor);
    config.skeletonColor=clampColor(config.skeletonColor,defaults.skeletonColor);
    config.chamsColor=clampColor(config.chamsColor,defaults.chamsColor);
    config.nameColor=clampColor(config.nameColor,defaults.nameColor);
    config.healthColor=clampColor(config.healthColor,defaults.healthColor);
    config.distanceColor=clampColor(config.distanceColor,defaults.distanceColor);
    config.tracerPosition=std::max(0,std::min(2,config.tracerPosition));
    config.enabled=config.showBoxes || config.showBrackets || config.showSkeleton || config.showHighlightChams || config.showHealth ||
        config.showName || config.showDistance || config.showTracers || config.showViewDir ||
        config.showBox3D || config.showPartBoxes || config.showPartBoxBorder ||
        config.showBulletTracers || config.showObjectESP;
    os_unfair_lock_lock(&_cfgLock);
    _config=config;
    os_unfair_lock_unlock(&_cfgLock);
    void (^update)(void)=^{
        [self refreshScheduling];
        ESPRendererStateHandler handler=self.stateHandler;
        if (handler) handler(self.config);
    };
    if (NSThread.isMainThread) update();
    else dispatch_async(dispatch_get_main_queue(),update);
}

- (void)displayLinkFired:(CADisplayLink *)link {
    if (!self.running) return;
    const ESPConfig cfg=self.config;
    if (!cfg.enabled && !self.hasPlayerHighlights) { [self refreshScheduling]; return; }

    os_unfair_lock_lock(&_snapLock);
    int readIdx=_writeIdx;
    _readIdx=readIdx;
    os_unfair_lock_unlock(&_snapLock);

    RenderSnapshot *snap=&_snapBuf[readIdx];
    if (snap->generation!=_runGeneration.load() ||
        [NSDate timeIntervalSinceReferenceDate]-snap->frameTime>fmax(0.25,cfg.updateInterval*2.0)) {
        snap->count=0; snap->markerCount=0; snap->objectCount=0; snap->tracerCount=0;
    }
    if (snap->markerGeneration!=_markerGeneration.load()) snap->markerCount=0;
    CGSize sz=_overlayView.bounds.size;
    float W=(float)sz.width, H=(float)sz.height;

    if (W>=1.f&&H>=1.f)
        [_metalDraw renderFrame:snap width:W height:H markerGeneration:&_markerGeneration];

    os_unfair_lock_lock(&_snapLock);
    _readIdx=-1;
    os_unfair_lock_unlock(&_snapLock);
}

- (void)stop {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self stop]; }); return; }
    self.running=NO;
    _runGeneration.fetch_add(1);
    [_displayLink invalidate]; _displayLink=nil;
    if (_updateTimer) { dispatch_source_cancel(_updateTimer); _updateTimer=nil; }
    _overlayView.hidden=YES;
}

- (void)disable {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self disable]; }); return; }
    [self setHighlightedPlayerIDs:[NSSet set] dataModel:0 placeID:0 jobID:@""];
    ESPConfig config=self.config;
    config.showBoxes=config.showBrackets=config.showSkeleton=config.showHealth=NO;
    config.showHighlightChams=NO;
    config.showName=config.showDistance=config.showTracers=config.showViewDir=NO;
    config.showBox3D=config.showPartBoxes=config.showPartBoxBorder=NO;
    config.showBulletTracers=config.showObjectESP=NO;
    self.config=config;
}

- (void)setAttached:(BOOL)attached {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self setAttached:attached]; }); return; }
    if (_attached==attached) return;
    _attached=attached;
    [self refreshScheduling];
    ESPRendererStateHandler handler=self.stateHandler;
    if (handler) handler(self.config);
}

- (BOOL)readCameraForWorkspace:(uint64_t)ws state:(CameraState *)out {
    uint64_t cam=memory::resolve(ws,{offsets::Workspace::CurrentCamera});
    if (!IsValidPtr(cam)) return NO;
    CameraState cs{};
    if (!memory::read(cam,offsets::Camera::CFrame,cs.cf)) return NO;
    const uint64_t engine=memory::resolve(self.cachedBase,{offsets::VisualEngine::Pointer});
    if (!memory::read(engine,offsets::VisualEngine::ViewMatrix,cs.viewMatrix)) return NO;
    for (float value : cs.cf.pos) if (!isfinite(value)) return NO;
    for (float value : cs.viewMatrix) if (!isfinite(value)) return NO;
    if (cs.viewMatrix[12]==0.f && cs.viewMatrix[13]==0.f && cs.viewMatrix[14]==0.f) return NO;
    *out=cs;
    return YES;
}

static bool ReadObjectGeometry(ObjectESP &object) {
    const uint64_t parent=memory::resolve(object.instance,{offsets::Instance::Parent});
    if (!parent || (object.parent && object.parent!=parent)) return false;
    const uint64_t primitive=memory::primitive(object.instance);
    float cframe[12],size[3];
    if (!memory::read(primitive,offsets::Primitive::CFrame,cframe) ||
        !memory::read(primitive,offsets::Primitive::Size,size)) return false;
    for (float value : cframe) if (!isfinite(value)) return false;
    for (float value : size) if (!isfinite(value) || value<=0.f || value>2000.f) return false;
    object.parent=parent;
    memcpy(object.position,cframe+9,sizeof(object.position));
    prism_esp::partCorners(cframe,size,object.corners);
    return true;
}

static void CollectObjectESP(uint64_t workspace, const CameraState &cam, ObjectScan &scan,
                              RenderObject *outObjects, int *outCount, int maxObj,
                              int budget, NSTimeInterval now) {
    *outCount=0;
    auto visible=[&](const ObjectESP &object) {
        float x,y;
        return W2S(object.position,cam,&x,&y) && fabsf(x)<=1.f && fabsf(y)<=1.f;
    };
    scan.objects.erase(std::remove_if(scan.objects.begin(),scan.objects.end(),
        [](ObjectESP &object) { return !ReadObjectGeometry(object); }),scan.objects.end());
    if (!scan.scanning && now>=scan.nextScan) {
        scan.objects.erase(std::remove_if(scan.objects.begin(),scan.objects.end(),
            [&](const ObjectESP &object) { return !visible(object); }),scan.objects.end());
        scan.pending={workspace}; scan.children.clear();
        scan.childIndex=0; scan.examined=0; scan.scanning=true;
    }

    constexpr std::size_t maxWork=3000;
    while (scan.scanning && budget>0) {
        if (scan.examined>=maxWork || (scan.childIndex>=scan.children.size() && scan.pending.empty())) {
            scan.scanning=false; scan.nextScan=now+0.5; break;
        }
        if (scan.childIndex>=scan.children.size()) {
            const uint64_t node=scan.pending.front(); scan.pending.pop_front();
            --budget; ++scan.examined;
            scan.children.clear(); scan.childIndex=0;
            if (scan.examined<maxWork) (void)memory::children(node,scan.children,std::min<std::size_t>(256,maxWork-scan.examined));
            continue;
        }
        const uint64_t child=scan.children[scan.childIndex++];
        --budget; ++scan.examined;
        if (scan.pending.size()<maxWork) scan.pending.push_back(child);
        std::string className;
        if (!memory::className(child,className) ||
            (className!="Part" && className!="MeshPart" && className!="UnionOperation" &&
             className!="WedgePart" && className!="TrussPart" && className!="CornerWedgePart")) continue;
        auto cached=std::find_if(scan.objects.begin(),scan.objects.end(),
            [&](const ObjectESP &object) { return object.instance==child; });
        if (cached!=scan.objects.end()) { ReadInstanceName(child,cached->name,sizeof(cached->name)); continue; }
        ObjectESP object{}; object.instance=child;
        if (!ReadObjectGeometry(object) || !visible(object)) continue;
        ReadInstanceName(child,object.name,sizeof(object.name));
        if (scan.objects.size()<(std::size_t)maxObj) scan.objects.push_back(object);
        else {
            auto hidden=std::find_if(scan.objects.begin(),scan.objects.end(),
                [&](const ObjectESP &candidate) { return !visible(candidate); });
            if (hidden!=scan.objects.end()) *hidden=object;
        }
    }
    for (const ObjectESP &object : scan.objects) {
        if (*outCount>=maxObj || !visible(object)) continue;
        RenderObject &output=outObjects[*outCount];
        BOOL valid=YES;
        for (int corner=0;corner<8;corner++) {
            if (!W2S(object.corners[corner],cam,&output.corners[corner][0],&output.corners[corner][1])) { valid=NO; break; }
        }
        if (!valid) continue;
        (void)W2S(object.position,cam,&output.labelNX,&output.labelNY);
        memcpy(output.name,object.name,sizeof(output.name));
        ++*outCount;
    }
}

- (void)handleGameChangeToDataModel:(uint64_t)dm {
    [self log:[NSString stringWithFormat:@"DataModel changed -> 0x%llx, resetting game caches",
               (unsigned long long)dm] level:@"info"];

    self.cachedDataModel=dm;
    self.cachedPlayersService=0;

    _playerMap.clear();
    _objectScan=ObjectScan{};

    os_unfair_lock_lock(&_tracerLock);
    _bulletTracers.clear();
    os_unfair_lock_unlock(&_tracerLock);

    _lastPlayerUpdate=0;
}

- (void)publishEmptySnapshotForGeneration:(uint64_t)generation {
    if (generation!=_runGeneration.load()) return;
    os_unfair_lock_lock(&_snapLock);
    int nextWrite=0;
    while (nextWrite==_writeIdx || nextWrite==_readIdx) nextWrite++;
    os_unfair_lock_unlock(&_snapLock);
    RenderSnapshot &snap=_snapBuf[nextWrite];
    snap.count=0; snap.markerCount=0; snap.objectCount=0; snap.tracerCount=0;
    snap.markerGeneration=_markerGeneration.load();
    snap.cfg=self.config;
    snap.generation=generation;
    snap.frameTime=[NSDate timeIntervalSinceReferenceDate];
    os_unfair_lock_lock(&_snapLock);
    if (generation==_runGeneration.load()) _writeIdx=nextWrite;
    os_unfair_lock_unlock(&_snapLock);
}

- (void)refreshSnapshotForGeneration:(uint64_t)generation {
    if (!self.running || generation!=_runGeneration.load()) return;
    os_unfair_lock_lock(&_cfgLock);
    const ESPConfig cfg=_config;
    auto highlights=_playerHighlights;
    const uint64_t markerGeneration=_markerGeneration.load();
    os_unfair_lock_unlock(&_cfgLock);
    if (!cfg.enabled && !highlights) return;
    const NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if (!self.cachedBase) self.cachedBase=memory::moduleBase();
    const uint64_t dm=memory::resolve(self.cachedBase,{offsets::VisualEngine::Pointer,
        offsets::VisualEngine::FakeDataModel,offsets::FakeDataModel::RealDataModel});
    std::uint64_t placeID=0;
    std::string jobID;
    const bool ready=dm && memory::read(dm,offsets::DataModel::PlaceId,placeID) && placeID!=0 &&
        memory::readString(memory::addOffset(dm,offsets::DataModel::JobId),jobID,36);
    if (!self.running || generation!=_runGeneration.load()) return;
    if (highlights && (!ready || dm!=highlights->dataModel || placeID!=highlights->placeID || jobID!=highlights->jobID)) {
        const BOOL changedGame=IsValidPtr(dm) && (dm!=highlights->dataModel ||
            (ready && (placeID!=highlights->placeID || jobID!=highlights->jobID)));
        [self invalidateHighlightsIfCurrent:highlights clearSelection:changedGame generation:generation];
        if (changedGame) highlights.reset();
    }
    if (dm!=self.cachedDataModel || placeID!=_placeID || jobID!=_jobID) {
        [self handleGameChangeToDataModel:dm];
        _placeID=placeID; _jobID=jobID;
    }
    const uint64_t ws=memory::resolve(dm,{offsets::DataModel::Workspace});
    CameraState camera{};
    if (!ready || !ws || ![self readCameraForWorkspace:ws state:&camera]) {
        _playerMap.clear();
        _lastPlayerUpdate=0;
        [self publishEmptySnapshotForGeneration:generation];
        return;
    }
    uint64_t players=self.cachedPlayersService;
    if (!players || memory::resolve(players,{offsets::Instance::Parent})!=dm) {
        players=memory::findChild(dm,"Players");
        self.cachedPlayersService=players;
    }
    uint64_t localPlayer=memory::localPlayer(players);
    if (!IsValidPtr(localPlayer) || memory::resolve(localPlayer,{offsets::Instance::Parent})!=players) localPlayer=0;
    if (!players || (!localPlayer && !highlights)) {
        _playerMap.clear(); _lastPlayerUpdate=0;
        [self publishEmptySnapshotForGeneration:generation];
        return;
    }
    const uint64_t localTeam=memory::team(localPlayer);
    const NSTimeInterval interval=cfg.performanceMode?0.05:cfg.updateInterval;
    const bool updatePlayers=cfg.enabled && localPlayer && now-_lastPlayerUpdate>=interval*0.9;
    std::vector<memory::Address> playerAddresses;
    const bool playersReadable=(updatePlayers || highlights) && memory::children(players,playerAddresses,256);
    if (!cfg.enabled || !localPlayer) { _playerMap.clear(); _lastPlayerUpdate=0; }
    if (updatePlayers) {
        _lastPlayerUpdate=now;
        std::unordered_set<uint64_t> livePlayers;
        if (!playersReadable) {
            _playerMap.clear();
        } else {
            for (uint64_t player : playerAddresses) {
                if (player==localPlayer || livePlayers.size()>=kMaxRenderPlayers) continue;
                std::string className;
                if (!memory::className(player,className) || className!="Player") continue;
                const uint64_t character=memory::character(player);
                if (!memory::isDescendant(character,ws)) { _playerMap.erase(player); continue; }
                CharData &data=_playerMap[player];
                if (!BuildCharData(player,&data,character)) { _playerMap.erase(player); continue; }
                RefreshTeamColorIfStale(&data,now);
                CachePartCorners(&data);
                if (cfg.showViewDir) CacheViewDir(&data,cfg.viewDirLength);
                livePlayers.insert(player);
            }
            for (auto entry=_playerMap.begin();entry!=_playerMap.end();) {
                entry=livePlayers.count(entry->first)?std::next(entry):_playerMap.erase(entry);
            }
        }
    }
    int nextWrite=0;
    os_unfair_lock_lock(&_snapLock);
    while (nextWrite==_writeIdx || nextWrite==_readIdx) nextWrite++;
    os_unfair_lock_unlock(&_snapLock);
    RenderSnapshot &snap=_snapBuf[nextWrite];
    snap.cfg=cfg; snap.camera=camera; snap.frameTime=now; snap.generation=generation;
    snap.count=0; snap.markerCount=0; snap.objectCount=0; snap.tracerCount=0;
    snap.markerGeneration=markerGeneration;
    for (auto &entry : _playerMap) {
        CharData &data=entry.second;
        ProjectPlayerAll(&data,camera,cfg);
        if (!data.onScreen || data.dist<cfg.minDistance || data.dist>cfg.maxDistance) continue;
        const bool ally=localTeam && localTeam==data.teamAddr;
        if (cfg.ignoreTeam && ally) continue;
        if (snap.count>=kMaxRenderPlayers) break;
        RenderPlayer &player=snap.players[snap.count++];
        memcpy(player.name,data.name,sizeof(player.name));
        player.dist=data.dist; player.health=data.health; player.maxHealth=data.maxHealth;
        player.relation=ally?1:0; player.rigType=data.rigType;
        player.onScreen=data.onScreen;
        player.headNX=data.headSX; player.headNY=data.headSY;
        player.feetNX=data.feetSX; player.feetNY=data.feetSY;
        player.bbMinX=data.bbMinX; player.bbMinY=data.bbMinY;
        player.bbMaxX=data.bbMaxX; player.bbMaxY=data.bbMaxY;
        player.colR=data.teamR; player.colG=data.teamG; player.colB=data.teamB;
        memcpy(player.scrPts,data.scrPts,sizeof(player.scrPts));
        memcpy(player.scrValid,data.scrValid,sizeof(player.scrValid));
        player.viewDirNX=data.viewDirNX; player.viewDirNY=data.viewDirNY;
        player.viewDirEndNX=data.viewDirEndNX; player.viewDirEndNY=data.viewDirEndNY;
        player.hasViewDir=data.hasViewDir;
        player.partBoxCount=data.partBoxCount;
        memcpy(player.partBoxes,data.partBoxes,sizeof(PartBox3D)*data.partBoxCount);
        player.partChamCount=data.partChamCount;
        memcpy(player.partChams,data.partChams,sizeof(prism_esp::PartHull)*data.partChamCount);
        player.box3dEdgeCount=data.box3dEdgeCount;
        memcpy(player.box3dEdges,data.box3dEdges,sizeof(float)*4*data.box3dEdgeCount);
    }
    if (highlights) {
        std::unordered_set<int64_t> markedIDs;
        auto appendMarker=[&](uint64_t player) {
            int64_t userID=0;
            if (snap.markerCount>=kMaxRenderMarkers || !IsValidPtr(player) ||
                !memory::read(player,offsets::Player::UserId,userID) || userID<=0 ||
                !highlights->userIDs.count(userID)) return;
            std::string className;
            if (!memory::className(player,className) || className!="Player" || !markedIDs.insert(userID).second) return;
            RenderMarker marker{};
            if (BuildRenderMarker(player,userID,players,ws,localPlayer,camera,&marker))
                snap.markers[snap.markerCount++]=marker;
        };
        for (uint64_t player : playerAddresses) appendMarker(player);
        if (localPlayer) appendMarker(localPlayer);
    }
    if (cfg.showObjectESP) CollectObjectESP(ws,camera,_objectScan,snap.objects,&snap.objectCount,kMaxRenderObjects,
        cfg.performanceMode?16:64,now);
    if (cfg.showBulletTracers) {
        os_unfair_lock_lock(&_tracerLock);
        while (!_bulletTracers.empty() && now-_bulletTracers.front().spawnTime>cfg.tracerLifetime) _bulletTracers.pop_front();
        for (const BulletTracer &tracer : _bulletTracers) {
            if (snap.tracerCount>=128) break;
            snap.tracers[snap.tracerCount++]=tracer;
        }
        os_unfair_lock_unlock(&_tracerLock);
    }
    if (snap.markerCount && highlights) {
        const uint64_t currentDM=memory::resolve(self.cachedBase,{offsets::VisualEngine::Pointer,
            offsets::VisualEngine::FakeDataModel,offsets::FakeDataModel::RealDataModel});
        uint64_t currentPlaceID=0;
        std::string currentJobID;
        const bool currentReady=currentDM && memory::read(currentDM,offsets::DataModel::PlaceId,currentPlaceID) &&
            currentPlaceID!=0 && memory::readString(memory::addOffset(currentDM,offsets::DataModel::JobId),currentJobID,36);
        if (!currentReady || currentDM!=highlights->dataModel || currentPlaceID!=highlights->placeID || currentJobID!=highlights->jobID) {
            snap.markerCount=0;
            const BOOL changedGame=IsValidPtr(currentDM) && (currentDM!=highlights->dataModel ||
                (currentReady && (currentPlaceID!=highlights->placeID || currentJobID!=highlights->jobID)));
            [self invalidateHighlightsIfCurrent:highlights clearSelection:changedGame generation:generation];
        }
    }
    if (markerGeneration!=_markerGeneration.load()) snap.markerCount=0;
    if (!self.running || generation!=_runGeneration.load()) return;
    os_unfair_lock_lock(&_snapLock);
    if (generation==_runGeneration.load()) _writeIdx=nextWrite;
    os_unfair_lock_unlock(&_snapLock);
}

- (void)recordBulletHitFrom:(float[3])origin to:(float[3])target {
    if (!origin || !target) return;
    for (int axis=0;axis<3;axis++) if (!isfinite(origin[axis]) || !isfinite(target[axis])) return;
    os_unfair_lock_lock(&_tracerLock);
    BulletTracer tr;
    tr.spawnTime=[NSDate timeIntervalSinceReferenceDate];
    memcpy(tr.origin,origin,12); memcpy(tr.target,target,12);
    _bulletTracers.push_back(tr);
    if (_bulletTracers.size()>128) _bulletTracers.pop_front();
    os_unfair_lock_unlock(&_tracerLock);
}

- (void)attachToView:(UIView *)view resourceBundle:(NSBundle *)bundle {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self attachToView:view resourceBundle:bundle]; }); return; }
    if (!view) { [self detach]; return; }
    if (_overlayView.superview==view) { [self refreshScheduling]; return; }
    [self detach];
    id<MTLDevice> device=MTLCreateSystemDefaultDevice();
    if (!device) { [self log:@"Metal is unavailable" level:@"error"]; [self disable]; return; }
    _overlayView=[[ESPMetalView alloc] initWithFrame:view.bounds];
    _overlayView.renderer=self;
    _overlayView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _overlayView.backgroundColor=UIColor.clearColor;
    _overlayView.opaque=NO;
    _overlayView.userInteractionEnabled=NO;
    _overlayView.hidden=YES;
    _metalLayer=(CAMetalLayer *)_overlayView.layer;
    _metalLayer.device=device;
    _metalLayer.pixelFormat=MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly=YES;
    _metalLayer.opaque=NO;
    _metalLayer.contentsScale=view.window.screen.scale ?: UIScreen.mainScreen.scale;
    _metalLayer.allowsNextDrawableTimeout=YES;
    _metalDraw=[[MetalESPDraw alloc] initWithLayer:_metalLayer resourceBundle:bundle];
    if (!_metalDraw) {
        [self log:@"Could not initialize ESP shaders" level:@"error"];
        [self disable];
        return;
    }
    self.available=YES;
    _scenePaused=NO;
    [view insertSubview:_overlayView atIndex:0];
    [_overlayView setNeedsLayout];
    [_overlayView layoutIfNeeded];
    [self refreshScheduling];
}

- (void)detach {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self detach]; }); return; }
    [self stop];
    self.available=NO;
    [_overlayView removeFromSuperview];
    _overlayView=nil; _metalDraw=nil; _metalLayer=nil;
}

- (void)reset {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self reset]; }); return; }
    [self setHighlightedPlayerIDs:[NSSet set] dataModel:0 placeID:0 jobID:@""];
    self.config=ESPConfig{};
    dispatch_async(_workQueue,^{
        [self handleGameChangeToDataModel:0];
        self->_placeID=0; self->_jobID.clear();
    });
}

- (void)applicationStateChanged:(NSNotification *)notification {
    if ([notification.name isEqual:UIApplicationWillResignActiveNotification]) _applicationActive=NO;
    else if ([notification.name isEqual:UIApplicationDidBecomeActiveNotification]) _applicationActive=YES;
    else {
        if (notification.object!=_overlayView.window.windowScene) return;
        _scenePaused=[notification.name isEqual:UISceneWillDeactivateNotification];
    }
    [self refreshScheduling];
}

- (void)hostWindowDidChange {
    UIWindowScene *scene=_overlayView.window.windowScene;
    _scenePaused=scene && scene.activationState!=UISceneActivationStateForegroundActive;
    [self refreshScheduling];
}

- (void)refreshScheduling {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{ [self refreshScheduling]; }); return; }
    const ESPConfig cfg=self.config;
    UIWindow *window=_overlayView.window;
    const BOOL activeScene=!window.windowScene || window.windowScene.activationState==UISceneActivationStateForegroundActive;
    if ((!cfg.enabled && !self.hasPlayerHighlights) || !_attached || !_metalDraw || !window || !_applicationActive || _scenePaused || !activeScene) {
        [self stop];
        return;
    }
    const NSInteger maxFPS=MAX((NSInteger)1,window.screen.maximumFramesPerSecond);
    const double interval=fmax(cfg.updateInterval,cfg.performanceMode?0.05:1.0/maxFPS);
    if (!self.running) {
        self.running=YES;
        const uint64_t generation=_runGeneration.fetch_add(1)+1;
        _updateTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,_workQueue);
        __weak ESPRenderer *weakSelf=self;
        dispatch_source_set_event_handler(_updateTimer,^{
            ESPRenderer *renderer=weakSelf;
            if (!renderer) return;
            @autoreleasepool {
                try {
                    @try { [renderer refreshSnapshotForGeneration:generation]; }
                    @catch (NSException *exception) {
                        [renderer log:exception.reason ?: @"ESP update failed" level:@"error"];
                        dispatch_async(dispatch_get_main_queue(),^{ [renderer disable]; });
                    }
                } catch (...) {
                    [renderer log:@"Native ESP update failed" level:@"error"];
                    dispatch_async(dispatch_get_main_queue(),^{ [renderer disable]; });
                }
            }
        });
        dispatch_source_set_timer(_updateTimer,DISPATCH_TIME_NOW,(uint64_t)(interval*NSEC_PER_SEC),NSEC_PER_MSEC);
        dispatch_resume(_updateTimer);
        _displayLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(displayLinkFired:)];
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    } else {
        dispatch_source_set_timer(_updateTimer,DISPATCH_TIME_NOW,(uint64_t)(interval*NSEC_PER_SEC),NSEC_PER_MSEC);
    }
    _displayLink.preferredFramesPerSecond=MAX((NSInteger)1,MIN(maxFPS,(NSInteger)round(1.0/interval)));
    _overlayView.hidden=NO;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_displayLink invalidate];
    if (_updateTimer) dispatch_source_cancel(_updateTimer);
}

@end
