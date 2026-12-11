#import "keypanel.h"
#import <WebKit/WebKit.h>

@interface PrismKeyMessageHandler : NSObject <WKScriptMessageHandler>
@property (nonatomic, copy) void (^receive)(WKScriptMessage *);
@end

@implementation PrismKeyMessageHandler
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.frameInfo.isMainFrame) self.receive(message);
}
@end

@interface PrismKeyPanel () <WKNavigationDelegate, UIGestureRecognizerDelegate>
@end

@implementation PrismKeyPanel {
    WKWebView *_page;
    WKNavigation *_localNavigation;
    BOOL _loadingLocalPage;
    BOOL _ready;
    BOOL _pending;
    NSString *_status;
    NSDictionary *_profile;
    void (^_signIn)(void);
    void (^_submit)(NSString *);
}

- (instancetype)initWithHTML:(NSString *)html bundle:(NSBundle *)bundle submit:(void (^)(NSString *))submit signIn:(void (^)(void))signIn {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _submit = [submit copy];
    _signIn = [signIn copy];

    if (!html) {
        UILabel *label = [[UILabel alloc] initWithFrame:self.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.textAlignment = NSTextAlignmentCenter;
        label.backgroundColor = UIColor.systemBackgroundColor;
        label.numberOfLines = 0;
        label.text = @"Prism sign-in page unavailable";
        [self addSubview:label];
        return self;
    }
    NSURL *logoURL = [bundle URLForResource:@"AppIcon" withExtension:@"png"];
    NSData *logo = logoURL ? [NSData dataWithContentsOfURL:logoURL] : nil;
    html = [html stringByReplacingOccurrencesOfString:@"__PRISM_LOGO__"
                                          withString:[logo base64EncodedStringWithOptions:0] ?: @""];

    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    PrismKeyMessageHandler *handler = [PrismKeyMessageHandler new];
    __weak PrismKeyPanel *weakSelf = self;
    handler.receive = ^(WKScriptMessage *message) {
        [weakSelf receiveMessage:message];
    };
    [configuration.userContentController addScriptMessageHandler:handler name:@"prismAuth"];

    _page = [[WKWebView alloc] initWithFrame:self.bounds configuration:configuration];
    _page.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _page.navigationDelegate = self;
    _page.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self addSubview:_page];
    _loadingLocalPage = YES;
    _localNavigation = [_page loadHTMLString:html baseURL:nil];
    return self;
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    BOOL initialPage = _loadingLocalPage && action.targetFrame.isMainFrame &&
        [action.request.URL.absoluteString isEqualToString:@"about:blank"];
    if (initialPage) _loadingLocalPage = NO;
    decisionHandler(initialPage ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    if (navigation != _localNavigation) return;
    _ready = YES;
    [self updatePage];
}

- (void)receiveMessage:(WKScriptMessage *)message {
    if (!_ready || self.hidden || ![message.body isKindOfClass:NSDictionary.class]) return;
    NSDictionary *body = message.body;
    if ([body[@"action"] isEqual:@"portal"]) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://getprism.getprism.workers.dev"]
                                          options:@{} completionHandler:nil];
        return;
    }
    if (!_pending && [body[@"action"] isEqual:@"login"]) {
        _signIn();
        return;
    }
    if (_pending || ![body[@"action"] isEqual:@"verify"]) return;
    if (!_profile) {
        [self showStatus:@"Sign in with Discord before redeeming a key." pending:NO];
        return;
    }
    if (![body[@"key"] isKindOfClass:NSString.class]) {
        [self showStatus:@"Enter your access key." pending:NO];
        return;
    }
    NSString *key = [body[@"key"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!key.length) {
        [self showStatus:@"Enter your access key." pending:NO];
        return;
    }
    [_page endEditing:YES];
    _submit(key);
}

- (void)updatePage {
    if (!_ready) return;
    [_page callAsyncJavaScript:@"window.setPrismProfile(profile); window.setPrismStatus(message, pending)"
                     arguments:@{@"message": _status ?: @"", @"pending": @(_pending), @"profile": _profile ?: (id)NSNull.null}
                       inFrame:nil inContentWorld:WKContentWorld.pageWorld completionHandler:nil];
}

- (void)showStatus:(NSString *)message pending:(BOOL)pending {
    _status = [message copy];
    _pending = pending;
    [self updatePage];
}

- (void)showProfile:(NSDictionary *)profile {
    _profile = [profile copy];
    [self updatePage];
}

- (void)clearKey {
    if (_ready) [_page evaluateJavaScript:@"document.getElementById('key').value = ''" completionHandler:nil];
}

- (void)addHeaderDragGesture:(UIPanGestureRecognizer *)gesture {
    gesture.delegate = self;
    [self addGestureRecognizer:gesture];
    [_page.scrollView.panGestureRecognizer requireGestureRecognizerToFail:gesture];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    CGPoint point = [touch locationInView:self];
    return !_page || (CGRectContainsPoint(self.bounds, point) && point.y < 76);
}

@end
