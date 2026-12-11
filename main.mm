#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <limits>
#include <zlib.h>
#import "headers/OverlayManager.h"
#import "backend/info/info.h"
#import "backend/auth/keyclient.h"
#import "backend/auth/keypanel.h"
#import "backend/esp/esprenderer.h"
#import "backend/aimbot/aimbot.h"
#import "backend/triggerbot/triggerbot.h"

#define PANEL_WIDTH_PCT  0.94f
#define PANEL_MAX_WIDTH  560.0f
#define PANEL_HEIGHT_PCT 0.76f

static constexpr CGFloat KeyPanelMargin = 16.0;
static constexpr CGFloat KeyPanelSignInHeight = 304.0;
static constexpr CGFloat KeyPanelRedeemHeight = 432.0;
#define TOGGLE_SIZE      52.0f
#define TOGGLE_PADDING   28.0f
#define TOGGLE_IMAGE_SIZE 36.0f

static NSData *PrismDecodeHTML(const char *section) {
    Dl_info image = {};
    if (!dladdr(reinterpret_cast<const void *>(&PrismDecodeHTML), &image) || !image.dli_fbase) return nil;
    const auto *header = static_cast<const mach_header_64 *>(image.dli_fbase);
    if (header->magic != MH_MAGIC_64) return nil;
    unsigned long size = 0;
    const uint8_t *bytes = getsectiondata(header, "__TEXT", section, &size);
    if (!bytes || size < 18 || size > std::numeric_limits<uInt>::max()) return nil;

#ifdef PRISM_RESOURCE_SEED

    __attribute__((objc_precise_lifetime)) NSMutableData *compressedData = [NSMutableData dataWithBytes:bytes length:size];
    if (!compressedData) return nil;
    uint8_t *decodedBytes = static_cast<uint8_t *>(compressedData.mutableBytes);
    uint32_t state = PRISM_RESOURCE_SEED;
    for (unsigned long i = 0; i < size; ++i) {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        decodedBytes[i] ^= static_cast<uint8_t>(state);
    }
    bytes = decodedBytes;
#endif


    uint32_t decodedSize = 0;
    memcpy(&decodedSize, bytes + size - sizeof(decodedSize), sizeof(decodedSize));
    decodedSize = CFSwapInt32LittleToHost(decodedSize);
    if (!decodedSize || decodedSize > 16 * 1024 * 1024) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:decodedSize];
    z_stream stream = {};
    stream.next_in = const_cast<Bytef *>(bytes);
    stream.avail_in = static_cast<uInt>(size);
    stream.next_out = static_cast<Bytef *>(data.mutableBytes);
    stream.avail_out = decodedSize;
    if (inflateInit2(&stream, MAX_WBITS + 16) != Z_OK) return nil;
    const int status = inflate(&stream, Z_FINISH);
    const BOOL valid = status == Z_STREAM_END && stream.total_out == decodedSize && stream.avail_in == 0;
    inflateEnd(&stream);
    return valid ? data : nil;
}

static NSData *PrismEmbeddedHTML(BOOL server) {
    static NSData *indexHTML;
    static NSData *serverHTML;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        indexHTML = PrismDecodeHTML("__prism_index");
        serverHTML = PrismDecodeHTML("__prism_server");
    });
    return server ? serverHTML : indexHTML;
}

@interface PrismResourceHandler : NSObject <WKURLSchemeHandler>
- (instancetype)initWithBundle:(NSBundle *)bundle access:(BOOL (^)(void))access;
@end

@implementation PrismResourceHandler {
    NSBundle *_bundle;
    BOOL (^_access)(void);
}

- (instancetype)initWithBundle:(NSBundle *)bundle access:(BOOL (^)(void))access {
    if ((self = [super init])) {
        _bundle = bundle;
        _access = [access copy];
    }
    return self;
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
    if (!_access()) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUserAuthenticationRequired userInfo:nil]];
        return;
    }
    NSURL *url = task.request.URL;
    if (![url.scheme.lowercaseString isEqual:PrismResourceScheme] ||
        ![url.host.lowercaseString isEqual:@"overlay"] || url.user || url.password || url.port || url.hasDirectoryPath) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUnsupportedURL userInfo:nil]];
        return;
    }

    NSData *data = nil;
    NSString *mimeType = @"application/octet-stream";
    NSString *encoding = nil;
    if ([url.path isEqual:@"/index.html"] || [url.path isEqual:@"/server.html"]) {
        data = PrismEmbeddedHTML([url.path isEqual:@"/server.html"]);
        mimeType = @"text/html";
        encoding = @"UTF-8";
    } else if (_bundle && ![url.path.pathExtension.lowercaseString isEqual:@"html"] && [url.path hasPrefix:@"/"]) {
        NSURL *root = _bundle.resourceURL.URLByStandardizingPath.URLByResolvingSymlinksInPath;
        NSURL *asset = [root URLByAppendingPathComponent:[url.path substringFromIndex:1]].URLByStandardizingPath.URLByResolvingSymlinksInPath;
        if ([asset.path hasPrefix:[root.path stringByAppendingString:@"/"]] &&
            ![asset.pathExtension.lowercaseString isEqual:@"html"]) {
            data = [NSData dataWithContentsOfURL:asset];
            mimeType = @{@"png": @"image/png", @"jpg": @"image/jpeg", @"jpeg": @"image/jpeg",
                         @"svg": @"image/svg+xml", @"woff": @"font/woff", @"woff2": @"font/woff2",
                         @"ttf": @"font/ttf"}[asset.pathExtension.lowercaseString] ?: mimeType;
        }
    }
    if (!data) {
        [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorFileDoesNotExist userInfo:nil]];
        return;
    }
    NSURLResponse *response = [[NSURLResponse alloc] initWithURL:url MIMEType:mimeType
                                         expectedContentLength:data.length textEncodingName:encoding];
    [task didReceiveResponse:response];
    [task didReceiveData:data];
    [task didFinish];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task {
}

@end

@interface PassthroughContainer : UIView
@end

@implementation PassthroughContainer

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01f || !self.userInteractionEnabled) return nil;
    for (UIView *v in [self.subviews reverseObjectEnumerator]) {
        if (v.hidden || v.alpha < 0.01f || !v.userInteractionEnabled) continue;
        CGPoint p = [self convertPoint:point toView:v];
        UIView *hit = [v hitTest:p withEvent:event];
        if (hit) return hit;
    }
    return nil;
}

@end

@implementation PrismWebView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled) return nil;
    return [super hitTest:point withEvent:event];
}

@end

@implementation DraggableButton {
    CGPoint _startCenter;
    CGPoint _startTouch;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    _startCenter = self.center;
    _startTouch  = [t locationInView:self.superview];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *t = touches.anyObject;
    CGPoint cur = [t locationInView:self.superview];
    CGFloat dx  = cur.x - _startTouch.x;
    CGFloat dy  = cur.y - _startTouch.y;

    CGRect b     = self.superview.bounds;
    CGFloat half = TOGGLE_SIZE / 2.0f;
    CGFloat newX = MAX(half, MIN(_startCenter.x + dx, b.size.width  - half));
    CGFloat newY = MAX(half, MIN(_startCenter.y + dy, b.size.height - half));
    self.center  = CGPointMake(newX, newY);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    CGFloat dist = hypot(self.center.x - _startCenter.x, self.center.y - _startCenter.y);
    if (dist < 6.0f) {
        [[OverlayManager shared] togglePanel];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
}

@end

@implementation PassthroughWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}

@end

@interface OverlayManager () <WKUIDelegate, UIGestureRecognizerDelegate>
- (BOOL)toggleMaximizedPanel;
- (BOOL)hasKeyAccess;
- (void)handlePanelPan:(UIPanGestureRecognizer *)recognizer;
@end

@implementation OverlayManager {
    UIWindow              *_hostWindow;
    UIViewController      *_containerVC;
    PassthroughContainer  *_container;
    DraggableButton       *_toggleBtn;
    UIViewController      *_panelVC;
    PrismWebView          *_webView;
    PrismDispatcher       *_dispatcher;
    PrismKeyClient        *_keyClient;
    PrismKeyPanel         *_keyPanel;
    BOOL                   _keyPageLoaded;
    UIView                *_panelBackdrop;
    NSLayoutConstraint    *_panelWidthConstraint;
    NSLayoutConstraint    *_panelHeightConstraint;
    NSLayoutConstraint    *_panelMaxWidthConstraint;
    NSArray<NSLayoutConstraint *> *_keyPanelSizeConstraints;
    NSLayoutConstraint *_keyPanelHeightConstraint;
    NSLayoutConstraint    *_panelCenterXConstraint;
    NSLayoutConstraint    *_panelCenterYConstraint;
    UIPanGestureRecognizer *_panelPanRecognizer;
    CGRect                 _panelDragRegion;
    CGPoint                _panelDragCenter;
    CGPoint                _panelLastTranslation;
    BOOL                   _panelVisible;
    BOOL                   _panelMaximized;
    BOOL                   _keepOnTop;
    NSInteger              _attempts;
}

+ (instancetype)shared {
    static OverlayManager *instance;
    static dispatch_once_t token;
    dispatch_once(&token, ^{ instance = [OverlayManager new]; });
    return instance;
}

- (UIWindow *)_findAppWindow {
    UIWindow *fallback = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w.hidden || !w.rootViewController) continue;
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    return fallback;
}

- (NSBundle *)_loadResourceBundle {
    NSString *frameworkDir = [[NSBundle.mainBundle bundlePath] stringByAppendingPathComponent:@"Frameworks"];
    NSString *dylibDir = [frameworkDir stringByAppendingPathComponent:@"libprism"];

    for (NSString *candidate in @[
        [dylibDir stringByAppendingPathComponent:@"libprism.bundle"],
        [dylibDir stringByAppendingPathComponent:@"frontend.bundle"],
        dylibDir,
    ]) {
        NSBundle *b = [NSBundle bundleWithPath:candidate];
        if (b && ([b pathForResource:@"AppIcon" ofType:@"png"] || [b pathForResource:@"espshaders" ofType:@"metallib"])) {
            return b;
        }
    }

    NSBundle *mainBundle = NSBundle.mainBundle;
    if ([mainBundle pathForResource:@"AppIcon" ofType:@"png"] || [mainBundle pathForResource:@"espshaders" ofType:@"metallib"]) {
        return mainBundle;
    }

    return nil;
}

- (void)setup {
    UIWindow *window = [self _findAppWindow];
    if (!window) {
        if (++_attempts < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self setup]; });
        }
        return;
    }

    _hostWindow = window;
    _keepOnTop = YES;

    _containerVC = [UIViewController new];
    _container = [[PassthroughContainer alloc] initWithFrame:window.rootViewController.view.bounds];
    _container.backgroundColor  = UIColor.clearColor;
    _container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _containerVC.view = _container;

    [window.rootViewController addChildViewController:_containerVC];
    [window.rootViewController.view addSubview:_container];
    [_containerVC didMoveToParentViewController:window.rootViewController];

    [[ESPRenderer sharedRenderer] attachToView:_container resourceBundle:[self _loadResourceBundle]];
    [[AimbotRenderer sharedRenderer] attachToView:_container];
    [[PrismTriggerbot sharedController] attachToView:_container];
    [self _buildToggleButton:_container];
    [self _buildPanel:_containerVC];

    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        UIWindow *window = [self _findAppWindow];
        UIViewController *root = window.rootViewController;
        if (root && self->_container.superview != root.view) {
            [self->_containerVC willMoveToParentViewController:nil];
            [self->_container removeFromSuperview];
            [self->_containerVC removeFromParentViewController];
            self->_hostWindow = window;
            self->_container.frame = root.view.bounds;
            [root addChildViewController:self->_containerVC];
            [root.view addSubview:self->_container];
            [self->_containerVC didMoveToParentViewController:root];
        }
        UIView *parent = self->_container.superview;

        if ((self->_keepOnTop || ESPRenderer.sharedRenderer.config.enabled || ESPRenderer.sharedRenderer.hasPlayerHighlights || AimbotRenderer.sharedRenderer.config.enabled) &&
            parent && parent.subviews.lastObject != self->_container) {
            [parent bringSubviewToFront:self->_container];
        }
    }];
}

- (void)_buildToggleButton:(UIView *)parent {
    _toggleBtn = [DraggableButton buttonWithType:UIButtonTypeCustom];
    _toggleBtn.frame = CGRectMake(
        parent.bounds.size.width - TOGGLE_SIZE - TOGGLE_PADDING,
        parent.bounds.size.height * 0.35f,
        TOGGLE_SIZE, TOGGLE_SIZE
    );
    _toggleBtn.backgroundColor     = [UIColor clearColor];
    _toggleBtn.layer.cornerRadius  = TOGGLE_SIZE / 2.0f;
    _toggleBtn.layer.borderWidth   = 0.0f;
    _toggleBtn.layer.shadowColor   = UIColor.blackColor.CGColor;
    _toggleBtn.layer.shadowOpacity = 0.25f;
    _toggleBtn.layer.shadowRadius  = 10.0f;
    _toggleBtn.layer.shadowOffset  = CGSizeMake(0, 4);
    _toggleBtn.layer.masksToBounds = NO;

    NSBundle *bundle = [self _loadResourceBundle];
    NSString *imagePath = bundle ? [bundle pathForResource:@"AppIcon" ofType:@"png"] : nil;
    if (!imagePath) {
        imagePath = [NSBundle.mainBundle pathForResource:@"AppIcon" ofType:@"png"];
    }
    if (imagePath) {
        UIImage *image = [UIImage imageWithContentsOfFile:imagePath];
        if (image) {
            [_toggleBtn setImage:image forState:UIControlStateNormal];
            _toggleBtn.imageView.contentMode = UIViewContentModeScaleAspectFit;
            [_toggleBtn setImageEdgeInsets:UIEdgeInsetsMake(
                (TOGGLE_SIZE - TOGGLE_IMAGE_SIZE) / 2.0f,
                (TOGGLE_SIZE - TOGGLE_IMAGE_SIZE) / 2.0f,
                (TOGGLE_SIZE - TOGGLE_IMAGE_SIZE) / 2.0f,
                (TOGGLE_SIZE - TOGGLE_IMAGE_SIZE) / 2.0f
            )];
        } else {
            _toggleBtn.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0];
        }
    } else {
        _toggleBtn.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0];
    }

    [parent addSubview:_toggleBtn];
}

- (void)_buildPanel:(UIViewController *)parentVC {
    OverlayManager * __weak weakSelf = self;

    _panelBackdrop = [[UIView alloc] init];
    _panelBackdrop.backgroundColor = [UIColor blackColor];
    _panelBackdrop.alpha = 0.0f;
    _panelBackdrop.userInteractionEnabled = NO;
    _panelBackdrop.translatesAutoresizingMaskIntoConstraints = NO;
    _panelBackdrop.layer.cornerRadius = 20.0f;
    _panelBackdrop.layer.cornerCurve = kCACornerCurveContinuous;
    _panelBackdrop.clipsToBounds = YES;

    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    config.websiteDataStore = WKWebsiteDataStore.defaultDataStore;
    config.ignoresViewportScaleLimits = NO;
    NSBundle *resourceBundle = [self _loadResourceBundle];
    [config setURLSchemeHandler:[[PrismResourceHandler alloc] initWithBundle:resourceBundle access:^BOOL{
        return [weakSelf hasKeyAccess];
    }] forURLScheme:PrismResourceScheme];

    _webView = [[PrismWebView alloc] initWithFrame:CGRectZero configuration:config];
    _webView.alpha = 0.0f;
    _webView.userInteractionEnabled = NO;
    _webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _webView.backgroundColor = UIColor.clearColor;
    _webView.scrollView.backgroundColor = [UIColor colorWithRed:0.075 green:0.075 blue:0.075 alpha:1.0];
    _webView.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _webView.scrollView.minimumZoomScale = 1.0;
    _webView.scrollView.maximumZoomScale = 1.0;
    _webView.scrollView.bouncesZoom = NO;
    _webView.scrollView.pinchGestureRecognizer.enabled = NO;
    _webView.opaque = NO;

    _dispatcher = [[PrismDispatcher alloc] initWithWebView:_webView closeHandler:^{
        [weakSelf hidePanel];
    }];
    PrismRegisterInfoHandlers(_dispatcher);

    [_dispatcher registerHandlerForAction:@"getKeyExpiry" handler:^(id value, PrismDispatchCompletion completion) {
        OverlayManager *manager = weakSelf;
        NSDate *expiry = manager ? manager->_keyClient.keyExpiresAt : nil;
        completion(@(expiry.timeIntervalSince1970 * 1000), nil);
    }];

    [_dispatcher registerHandlerForAction:@"maximizeWindow" handler:^(id value, PrismDispatchCompletion completion) {
        if ([weakSelf toggleMaximizedPanel]) completion(@"ok", nil);
        else completion(nil, @"The overlay panel is not available");
    }];
    [_dispatcher registerHandlerForAction:@"setDragRegion" handler:^(id value, PrismDispatchCompletion completion) {
        OverlayManager *manager = weakSelf;
        if (!manager) { completion(nil, @"The overlay panel is not available"); return; }
        manager->_panelDragRegion = CGRectMake([value[@"x"] doubleValue], [value[@"y"] doubleValue],
                                               [value[@"width"] doubleValue], [value[@"height"] doubleValue]);
        completion(@"ok", nil);
    }];
    [_dispatcher registerHandlerForAction:@"setAlwaysOnTop" handler:^(id value, PrismDispatchCompletion completion) {
        OverlayManager *manager = weakSelf;
        if (!manager) { completion(nil, @"The overlay is not available"); return; }
        manager->_keepOnTop = [value boolValue];
        completion(@"ok", nil);
    }];
    [_dispatcher registerHandlerForAction:@"openExternalURL" handler:^(id value, PrismDispatchCompletion completion) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:value] options:@{}
                              completionHandler:^(BOOL success) {
            completion(success ? @"ok" : nil, success ? nil : @"The URL could not be opened");
        }];
    }];
    _webView.UIDelegate = self;
    _webView.hidden = YES;
    _keyClient = [[PrismKeyClient alloc] initWithUpdate:^(BOOL authorized, NSString *message, BOOL pending) {
        [weakSelf updateKeyAccess:authorized message:message pending:pending];
    }];
    NSData *authData = PrismDecodeHTML("__prism_auth");
    NSString *authHTML = authData ? [[NSString alloc] initWithData:authData encoding:NSUTF8StringEncoding] : nil;
    _keyPanel = [[PrismKeyPanel alloc] initWithHTML:authHTML bundle:resourceBundle submit:^(NSString *key) {
        [weakSelf submitAccessKey:key];
    } signIn:^{
        OverlayManager *manager = weakSelf;
        if (manager) [manager->_keyClient signInWithWindow:manager->_panelVC.view.window];
    }];
    _keyClient.profileUpdate = ^(NSDictionary *profile) {
        OverlayManager *manager = weakSelf;
        if (!manager) return;
        [manager->_keyPanel showProfile:profile];
        manager->_keyPanelHeightConstraint.constant = profile ? KeyPanelRedeemHeight : KeyPanelSignInHeight;
    };
    _keyPanel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    _panelVC = [UIViewController new];
    _panelVC.view = [[PassthroughContainer alloc] initWithFrame:CGRectZero];
    _panelVC.view.hidden = YES;
    _panelVC.view.userInteractionEnabled = NO;
    _panelVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    [_panelVC.view addSubview:_webView];
    [_panelVC.view addSubview:_keyPanel];
    _panelVC.view.backgroundColor = UIColor.clearColor;
    _panelVC.view.layer.cornerRadius = _panelBackdrop.layer.cornerRadius;
    _panelVC.view.layer.cornerCurve = _panelBackdrop.layer.cornerCurve;
    _panelVC.view.clipsToBounds = YES;
    _panelPanRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanelPan:)];
    _panelPanRecognizer.maximumNumberOfTouches = 1;
    _panelPanRecognizer.delegate = self;
    [_panelVC.view addGestureRecognizer:_panelPanRecognizer];
    [_webView.scrollView.panGestureRecognizer requireGestureRecognizerToFail:_panelPanRecognizer];
    UIPanGestureRecognizer *keyPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanelPan:)];
    keyPan.maximumNumberOfTouches = 1;
    [_keyPanel addHeaderDragGesture:keyPan];

    [parentVC addChildViewController:_panelVC];
    [parentVC.view insertSubview:_panelBackdrop belowSubview:_toggleBtn];
    [parentVC.view insertSubview:_panelVC.view aboveSubview:_panelBackdrop];
    NSLayoutConstraint *panelWidth = [_panelVC.view.widthAnchor constraintEqualToAnchor:parentVC.view.widthAnchor multiplier:PANEL_WIDTH_PCT];
    panelWidth.priority = UILayoutPriorityDefaultHigh;
    _panelWidthConstraint = panelWidth;
    _panelHeightConstraint = [_panelVC.view.heightAnchor constraintEqualToAnchor:parentVC.view.heightAnchor multiplier:PANEL_HEIGHT_PCT];
    _panelMaxWidthConstraint = [_panelVC.view.widthAnchor constraintLessThanOrEqualToConstant:PANEL_MAX_WIDTH];
    NSLayoutConstraint *keyWidth = [_panelVC.view.widthAnchor constraintEqualToConstant:352];
    _keyPanelHeightConstraint = [_panelVC.view.heightAnchor constraintEqualToConstant:KeyPanelSignInHeight];
    keyWidth.priority = UILayoutPriorityDefaultHigh;
    _keyPanelHeightConstraint.priority = UILayoutPriorityDefaultHigh;
    _keyPanelSizeConstraints = @[
        keyWidth, _keyPanelHeightConstraint,
        [_panelVC.view.leadingAnchor constraintGreaterThanOrEqualToAnchor:parentVC.view.leadingAnchor constant:KeyPanelMargin],
        [_panelVC.view.trailingAnchor constraintLessThanOrEqualToAnchor:parentVC.view.trailingAnchor constant:-KeyPanelMargin],
        [_panelVC.view.topAnchor constraintGreaterThanOrEqualToAnchor:parentVC.view.topAnchor constant:KeyPanelMargin],
        [_panelVC.view.bottomAnchor constraintLessThanOrEqualToAnchor:parentVC.view.bottomAnchor constant:-KeyPanelMargin],
    ];
    _panelCenterXConstraint = [_panelVC.view.centerXAnchor constraintEqualToAnchor:parentVC.view.centerXAnchor];
    _panelCenterYConstraint = [_panelVC.view.centerYAnchor constraintEqualToAnchor:parentVC.view.centerYAnchor];

    _panelCenterXConstraint.priority = UILayoutPriorityDefaultHigh - 1;
    _panelCenterYConstraint.priority = UILayoutPriorityDefaultHigh - 1;
    [NSLayoutConstraint activateConstraints:@[
        _panelCenterXConstraint,
        _panelCenterYConstraint,
        [_panelVC.view.leadingAnchor constraintGreaterThanOrEqualToAnchor:parentVC.view.leadingAnchor],
        [_panelVC.view.trailingAnchor constraintLessThanOrEqualToAnchor:parentVC.view.trailingAnchor],
        [_panelVC.view.topAnchor constraintGreaterThanOrEqualToAnchor:parentVC.view.topAnchor],
        [_panelVC.view.bottomAnchor constraintLessThanOrEqualToAnchor:parentVC.view.bottomAnchor],
        [_panelBackdrop.leadingAnchor constraintEqualToAnchor:_panelVC.view.leadingAnchor],
        [_panelBackdrop.topAnchor constraintEqualToAnchor:_panelVC.view.topAnchor],
        [_panelBackdrop.widthAnchor constraintEqualToAnchor:_panelVC.view.widthAnchor],
        [_panelBackdrop.heightAnchor constraintEqualToAnchor:_panelVC.view.heightAnchor],
    ]];
    [NSLayoutConstraint activateConstraints:_keyPanelSizeConstraints];
    [parentVC.view layoutIfNeeded];
    _webView.frame = _panelVC.view.bounds;
    _keyPanel.frame = _panelVC.view.bounds;
    [_panelVC didMoveToParentViewController:parentVC];

    _panelVisible = NO;
    [_keyClient restoreSavedAccessWithWindow:_panelVC.view.window];
}

- (BOOL)hasKeyAccess {
    return _keyClient.isAuthorized;
}

- (void)submitAccessKey:(NSString *)key {
    [_keyClient authenticateKey:key window:_panelVC.view.window];
}

- (void)updateKeyAccess:(BOOL)authorized message:(NSString *)message pending:(BOOL)pending {
    [_keyPanel showStatus:message pending:pending];
    if (_keyPanel.hidden != authorized) {
        NSArray *mainSize = @[_panelWidthConstraint, _panelHeightConstraint];
        if (authorized) {
            [NSLayoutConstraint deactivateConstraints:_keyPanelSizeConstraints];
            [NSLayoutConstraint activateConstraints:mainSize];
        } else {
            [NSLayoutConstraint deactivateConstraints:mainSize];
            _panelCenterXConstraint.constant = 0;
            _panelCenterYConstraint.constant = 0;
        }
        _panelMaxWidthConstraint.active = authorized && !_panelMaximized;
        if (!authorized) [NSLayoutConstraint activateConstraints:_keyPanelSizeConstraints];
    }
    _keyPanel.hidden = authorized;
    _webView.hidden = !authorized;
    _webView.userInteractionEnabled = authorized && _panelVisible;
    if (authorized && !_keyPageLoaded) {
        [_keyPanel clearKey];
        _keyPageLoaded = YES;
        if (PrismEmbeddedHTML(NO)) {
            NSURL *indexURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@://overlay/index.html", PrismResourceScheme]];
            _dispatcher.trustedPageURL = indexURL;
            [_dispatcher install];
            [_webView loadRequest:[NSURLRequest requestWithURL:indexURL]];
        } else {
            [_webView loadHTMLString:@"<html><body>Embedded frontend unavailable.</body></html>" baseURL:nil];
        }
    } else if (!authorized && _keyPageLoaded) {
        _keyPageLoaded = NO;
        _dispatcher.trustedPageURL = nil;
        [_dispatcher uninstall];
        [_webView stopLoading];
        [_webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]]];
        _panelDragRegion = CGRectZero;
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer != _panelPanRecognizer || !_panelVisible || _panelMaximized) return NO;
    if (!_keyPanel.hidden) return NO;
    return CGRectContainsPoint(_panelDragRegion, [touch locationInView:_webView]);
}

- (void)handlePanelPan:(UIPanGestureRecognizer *)recognizer {
    UIView *parent = _panelVC.view.superview;
    if (!parent || !_panelVisible || (_panelMaximized && _keyPanel.hidden)) return;
    if (recognizer.state != UIGestureRecognizerStateBegan && recognizer.state != UIGestureRecognizerStateChanged &&
        recognizer.state != UIGestureRecognizerStateEnded) return;

    [parent layoutIfNeeded];
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        _panelDragCenter = _panelVC.view.center;
        _panelLastTranslation = CGPointZero;
    }

    CGPoint translation = [recognizer translationInView:parent];
    _panelDragCenter.x += translation.x - _panelLastTranslation.x;
    _panelDragCenter.y += translation.y - _panelLastTranslation.y;
    _panelLastTranslation = translation;

    CGRect bounds = parent.bounds;
    if (!_keyPanel.hidden) bounds = CGRectInset(bounds, KeyPanelMargin, KeyPanelMargin);
    CGSize size = _panelVC.view.bounds.size;
    CGFloat halfWidth = size.width / 2.0f;
    CGFloat halfHeight = size.height / 2.0f;
    _panelDragCenter.x = MAX(CGRectGetMinX(bounds) + halfWidth, MIN(_panelDragCenter.x, CGRectGetMaxX(bounds) - halfWidth));
    _panelDragCenter.y = MAX(CGRectGetMinY(bounds) + halfHeight, MIN(_panelDragCenter.y, CGRectGetMaxY(bounds) - halfHeight));
    _panelCenterXConstraint.constant = _panelDragCenter.x - CGRectGetMidX(bounds);
    _panelCenterYConstraint.constant = _panelDragCenter.y - CGRectGetMidY(bounds);
    [UIView performWithoutAnimation:^{ [parent layoutIfNeeded]; }];
}

- (BOOL)toggleMaximizedPanel {
    UIView *parent = _panelVC.view.superview;
    if (!parent || !_panelWidthConstraint || !_panelHeightConstraint) return NO;
    _panelMaximized = !_panelMaximized;
    [NSLayoutConstraint deactivateConstraints:@[_panelWidthConstraint, _panelHeightConstraint]];
    _panelWidthConstraint = [_panelVC.view.widthAnchor constraintEqualToAnchor:parent.widthAnchor multiplier:_panelMaximized ? 1.0 : PANEL_WIDTH_PCT];
    _panelHeightConstraint = [_panelVC.view.heightAnchor constraintEqualToAnchor:parent.heightAnchor multiplier:_panelMaximized ? 1.0 : PANEL_HEIGHT_PCT];
    _panelWidthConstraint.priority = UILayoutPriorityDefaultHigh;
    _panelMaxWidthConstraint.active = !_panelMaximized;
    [NSLayoutConstraint activateConstraints:@[_panelWidthConstraint, _panelHeightConstraint]];
    [UIView animateWithDuration:0.2 animations:^{
        [parent layoutIfNeeded];
        self->_webView.frame = self->_panelVC.view.bounds;
    }];
    return YES;
}

- (void)webView:(WKWebView *)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message
    initiatedByFrame:(WKFrameInfo *)frame completionHandler:(void (^)(BOOL))completionHandler {
    UIViewController *presenter = webView.window.rootViewController;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    if (!frame.isMainFrame || !presenter || [presenter isKindOfClass:UIAlertController.class]) {
        completionHandler(NO);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Prism" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) { completionHandler(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Confirm" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { completionHandler(YES); }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)showPanel {
    _panelVisible = YES;
    _panelVC.view.hidden = NO;
    _webView.userInteractionEnabled = [self hasKeyAccess];
    _panelVC.view.userInteractionEnabled = YES;
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self->_panelBackdrop.alpha = 1.0f;
        self->_webView.alpha = 1.0f;
    } completion:nil];
}

- (void)hidePanel {
    _panelVisible = NO;
    [_keyPanel endEditing:YES];
    _webView.userInteractionEnabled = NO;
    _panelVC.view.userInteractionEnabled = NO;
    _panelBackdrop.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
        self->_panelBackdrop.alpha = 0.0f;
        self->_webView.alpha = 0.0f;
    } completion:^(BOOL finished) {
        if (!self->_panelVisible) self->_panelVC.view.hidden = YES;
    }];
}

- (void)togglePanel {
    _panelVisible ? [self hidePanel] : [self showPanel];
}

@end

__attribute__((constructor))
static void init() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[OverlayManager shared] setup];
    });
}
