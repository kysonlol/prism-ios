#pragma once

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const PrismBridgeHandlerName;
FOUNDATION_EXPORT NSString * const PrismResourceScheme;
FOUNDATION_EXPORT NSString * const PrismDispatchDidReceiveActionNotification;

typedef void (^PrismDispatchCompletion)(id _Nullable result, NSString * _Nullable error);
typedef void (^PrismDispatchHandler)(id value, PrismDispatchCompletion completion);

@interface PrismDispatcher : NSObject <WKScriptMessageHandler, WKNavigationDelegate>

@property (nonatomic, weak, nullable) WKWebView *webView;
@property (nonatomic, copy, nullable) void (^closeHandler)(void);
@property (nonatomic, copy, nullable) NSURL *trustedPageURL;

+ (NSArray<NSString *> *)supportedActions;
- (instancetype)initWithWebView:(WKWebView * _Nullable)webView
                   closeHandler:(void (^ _Nullable)(void))closeHandler;
- (void)install;
- (void)uninstall;
- (void)resetFeatureStates;
- (BOOL)registerHandlerForAction:(NSString *)action handler:(PrismDispatchHandler)handler;
- (void)removeHandlerForAction:(NSString *)action;
- (void)dispatchAction:(NSString *)action
                 value:(id _Nullable)value
            completion:(PrismDispatchCompletion _Nullable)completion;
- (void)publishEvent:(NSString *)callback payload:(id _Nullable)payload;

@end

@interface PrismDispatcher (GameInfo)
- (void)getGameInfoWithCompletion:(PrismDispatchCompletion)completion;
@end

@interface PrismDispatcher (PlayerList)
- (void)getPlayerListWithCompletion:(PrismDispatchCompletion)completion;
- (void)handlePlayerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion;
- (void)refreshPlayerActions;
- (void)resetPlayerActions;
@end

@interface PrismDispatcher (Explorer)
- (void)handleExplorerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion;
@end

@interface PrismDispatcher (LocalPlayer)
- (void)handleLocalPlayerAction:(NSString *)action value:(id)value completion:(PrismDispatchCompletion)completion;
- (void)resetLocalPlayerFeatures;
@end

@interface PrismDispatcher (Fullbright)
- (void)setFullbrightEnabled:(BOOL)enabled completion:(PrismDispatchCompletion)completion;
- (void)resetFullbright;
@end

NS_ASSUME_NONNULL_END
