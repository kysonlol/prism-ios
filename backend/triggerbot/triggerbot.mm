#import "triggerbot.h"
#import "../aimbot/aimbot.h"
#include "../memory/memory.h"
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <algorithm>

@interface UITouch (PrismInjection)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)count;
- (void)setPhase:(UITouchPhase)phase;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)_setLocationInWindow:(CGPoint)point resetPrevious:(BOOL)reset;
- (void)_setIsFirstTouchForView:(BOOL)first;
- (void)_setHidEvent:(CFTypeRef)event;
@end

@interface UIEvent (PrismInjection)
- (instancetype)_init;
- (void)_setTimestamp:(NSTimeInterval)timestamp;
- (void)_addTouch:(UITouch *)touch forDelayedDelivery:(BOOL)delayed;
- (void)_setHIDEvent:(CFTypeRef)event;
@end

namespace {
    using CreateHand = CFTypeRef (*)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
        uint32_t, uint32_t, double, double, double, double, double, Boolean, Boolean, uint32_t);
    using CreateFinger = CFTypeRef (*)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
        double, double, double, double, double, Boolean, Boolean, uint32_t);
    using SetInteger = void (*)(CFTypeRef, uint32_t, CFIndex);
    using AppendEvent = void (*)(CFTypeRef, CFTypeRef, uint32_t);
    CreateHand createHand;
    CreateFinger createFinger;
    SetInteger setInteger;
    AppendEvent appendEvent;

    bool injectionAvailable() {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            void *library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_LOCAL);
            if (!library) library = dlopen("/System/Library/PrivateFrameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_LOCAL);
            if (!library) return;
            createHand = reinterpret_cast<CreateHand>(dlsym(library, "IOHIDEventCreateDigitizerEvent"));
            createFinger = reinterpret_cast<CreateFinger>(dlsym(library, "IOHIDEventCreateDigitizerFingerEvent"));
            setInteger = reinterpret_cast<SetInteger>(dlsym(library, "IOHIDEventSetIntegerValue"));
            appendEvent = reinterpret_cast<AppendEvent>(dlsym(library, "IOHIDEventAppendEvent"));
        });
        for (NSString *name in @[@"setWindow:", @"setView:", @"setTapCount:", @"setPhase:",
                                @"setTimestamp:", @"_setLocationInWindow:resetPrevious:", @"_setHidEvent:"]) {
            if (![UITouch instancesRespondToSelector:NSSelectorFromString(name)]) return false;
        }
        return createHand && createFinger && setInteger && appendEvent &&
            [NSClassFromString(@"UITouchesEvent") instancesRespondToSelector:@selector(_init)] &&
            [NSClassFromString(@"UITouchesEvent") instancesRespondToSelector:@selector(_addTouch:forDelayedDelivery:)] &&
            [NSClassFromString(@"UITouchesEvent") instancesRespondToSelector:@selector(_setHIDEvent:)];
    }
}

@implementation PrismTriggerbot {
    __weak UIView *_host;
    UIView *_dot;
    dispatch_source_t _timer;
    UITouch *_touch;
    UIEvent *_event;
    NSString *_mode;
    CGFloat _x, _y, _size;
    double _cps;
    uint64_t _target, _dataModel, _place;
    NSTimeInterval _touchBegan, _nextTap;
    CGRect _touchBounds;
}

+ (instancetype)sharedController {
    static PrismTriggerbot *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ controller = [PrismTriggerbot new]; });
    return controller;
}

- (instancetype)init {
    if ((self = [super init])) {
        _x = _y = 50;
        _size = 12;
        _cps = 12;
        _mode = @"hold";
        _dot = [UIView new];
        _dot.backgroundColor = [UIColor colorWithRed:61.0/255 green:125.0/255 blue:252.0/255 alpha:0.85];
        _dot.userInteractionEnabled = NO;
        _dot.hidden = YES;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interrupted:)
            name:UIApplicationWillResignActiveNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(interrupted:)
            name:UISceneWillDeactivateNotification object:nil];
    }
    return self;
}

- (void)attachToView:(UIView *)view {
    [self cancelTouch];
    [_dot removeFromSuperview];
    _host = view;
    [view addSubview:_dot];
    [self updateDot];
}

- (NSString *)setEnabled:(BOOL)enabled {
    [self stop];
    if (enabled) {
        if (!injectionAvailable()) return @"Touch injection is unavailable on this iOS version";
        if (!_host.window || !memory::dataModel()) return @"No active game window";
        _dataModel = memory::dataModel();
        if (!memory::read(_dataModel, offsets::DataModel::PlaceId, _place) || !_place) return @"No active game";
        _enabled = YES;
        _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 240, NSEC_PER_MSEC);
        __weak PrismTriggerbot *weakSelf = self;
        dispatch_source_set_event_handler(_timer, ^{ [weakSelf frame]; });
        dispatch_resume(_timer);
    }
    [self updateDot];
    if (self.stateHandler) self.stateHandler(_enabled, nil);
    return nil;
}

- (void)setPositionX:(CGFloat)x y:(CGFloat)y size:(CGFloat)size {
    if (_x == x && _y == y && _size == size) return;
    [self cancelTouch];
    _x = x; _y = y; _size = size;
    [self updateDot];
}

- (void)setFireMode:(NSString *)mode {
    [self cancelTouch];
    _target = 0;
    _mode = [mode copy];
}

- (void)setCPS:(double)cps { _cps = cps; _nextTap = 0; }

- (CGPoint)position {
    const CGRect bounds = _host.window.bounds;
    return CGPointMake(CGRectGetMinX(bounds) + std::min(bounds.size.width - 0.5, bounds.size.width * _x / 100),
                       CGRectGetMinY(bounds) + std::min(bounds.size.height - 0.5, bounds.size.height * _y / 100));
}

- (void)updateDot {
    _dot.bounds = CGRectMake(0, 0, _size, _size);
    _dot.layer.cornerRadius = _size / 2;
    _dot.center = [_host convertPoint:[self position] fromView:_host.window];
    _dot.hidden = !_enabled || UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
}

- (BOOL)sendPhase:(UITouchPhase)phase {
    [_touch setPhase:phase];
    [_touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    const bool down = phase != UITouchPhaseEnded && phase != UITouchPhaseCancelled;
    const uint64_t timestamp = mach_absolute_time();
    const CGPoint point = [_touch locationInView:_touch.window];
    const uint32_t mask = 3 | (phase == UITouchPhaseCancelled ? 0x80 : 0);
    CFTypeRef hand = createHand(kCFAllocatorDefault, timestamp, 3, 0, 0, mask, 0, 0, 0, 0, 0, 0, down, down, 0);
    CFTypeRef finger = createFinger(kCFAllocatorDefault, timestamp, 19, 19, mask,
        point.x, point.y, 0, down ? 1 : 0, 0, down, down, 0);
    if (!hand || !finger) {
        if (hand) CFRelease(hand);
        if (finger) CFRelease(finger);
        return NO;
    }
    @try {
        setInteger(hand, (11 << 16) + 25, 1);
        appendEvent(hand, finger, 0);
        [_touch _setHidEvent:hand];
        [_event _setHIDEvent:hand];
        if ([_event respondsToSelector:@selector(_setTimestamp:)]) [_event _setTimestamp:_touch.timestamp];
        [_event _addTouch:_touch forDelayedDelivery:NO];
        [UIApplication.sharedApplication sendEvent:_event];
    } @finally {
        CFRelease(finger);
        CFRelease(hand);
    }
    return YES;
}

- (BOOL)beginTouch {
    UIWindow *window = _host.window;
    const CGPoint point = [self position];
    UIView *hit = [window hitTest:point withEvent:nil];
    if (!hit || [hit isDescendantOfView:_host]) return NO;
    _event = [[NSClassFromString(@"UITouchesEvent") alloc] _init];
    if (!_event) return NO;
    _touch = [UITouch new];
    [_touch setWindow:window];
    [_touch setView:hit];
    [_touch setTapCount:1];
    [_touch _setLocationInWindow:point resetPrevious:YES];
    if ([_touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) [_touch _setIsFirstTouchForView:YES];
    _touchBounds = window.bounds;
    _touchBegan = CACurrentMediaTime();
    if ([self sendPhase:UITouchPhaseBegan]) return YES;
    _touch = nil; _event = nil;
    return NO;
}

- (void)endTouch:(UITouchPhase)phase {
    if (!_touch) return;
    @try { [self sendPhase:phase]; }
    @finally { _touch = nil; _event = nil; }
}

- (void)cancelTouch { [self endTouch:UITouchPhaseCancelled]; }

- (void)interrupted:(NSNotification *)notification {
    @try { [self cancelTouch]; } @catch (NSException *exception) { [self fail]; }
    _target = 0;
    _dot.hidden = YES;
}

- (void)frame {
    @try {
        UIWindow *window = _host.window;
        uint64_t place = 0;
        if (memory::dataModel() != _dataModel ||
            !memory::read(_dataModel, offsets::DataModel::PlaceId, place) || place != _place) { [self stop]; return; }
        [self updateDot];
        const BOOL active = window && !window.hidden &&
            UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
            (!window.windowScene || window.windowScene.activationState == UISceneActivationStateForegroundActive);
        const uint64_t target = active && AimbotRenderer.sharedRenderer.running ? AB_LockedTargetID() : 0;
        if (_touch && (_touch.window != window || !CGRectEqualToRect(_touchBounds, window.bounds))) {
            [self cancelTouch]; _target = 0; _nextTap = 0;
            return;
        }
        if (!target) {
            [self endTouch:active ? UITouchPhaseEnded : UITouchPhaseCancelled];
            _target = 0; _nextTap = 0;
            return;
        }
        UIView *hit = [window hitTest:[self position] withEvent:nil];
        if (!hit || [hit isDescendantOfView:_host]) { [self cancelTouch]; return; }
        const BOOL acquired = target != _target;
        if (acquired) { [self endTouch:UITouchPhaseEnded]; _nextTap = 0; }
        const NSTimeInterval now = CACurrentMediaTime();
        if ([_mode isEqual:@"hold"]) {
            if (!_touch && ![self beginTouch]) { [self fail]; return; }
        } else {
            if (_touch && now - _touchBegan >= std::min(0.03, 0.45 / _cps)) [self endTouch:UITouchPhaseEnded];
            const BOOL fire = [_mode isEqual:@"click"] ? acquired : (!_touch && now >= _nextTap);
            if (fire) {
                if (![self beginTouch]) { [self fail]; return; }
                _nextTap = _nextTap > 0 && now - _nextTap < 1.0 / _cps ? _nextTap + 1.0 / _cps : now + 1.0 / _cps;
            }
        }
        _target = target;
    } @catch (NSException *exception) { [self fail]; }
}

- (void)fail {
    [self stop];
    if (self.stateHandler) self.stateHandler(NO, @"iOS touch delivery failed");
}

- (void)stop {
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    @try { [self cancelTouch]; } @catch (NSException *exception) { _touch = nil; _event = nil; }
    _enabled = NO; _target = 0; _nextTap = 0;
    _dot.hidden = YES;
    if (self.stateHandler) self.stateHandler(NO, nil);
}
@end
