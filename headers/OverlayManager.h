#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import "../backend/dispatch/PrismDispatcher.h"

@interface DraggableButton : UIButton
@end

@interface PassthroughWindow : UIWindow
@end

@interface PrismWebView : WKWebView
@end

@interface OverlayManager : NSObject
+ (instancetype)shared;
- (void)setup;
- (void)showPanel;
- (void)hidePanel;
- (void)togglePanel;
@end
