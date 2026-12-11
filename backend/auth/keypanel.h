#import <UIKit/UIKit.h>

@interface PrismKeyPanel : UIView
- (instancetype)initWithHTML:(NSString *)html bundle:(NSBundle *)bundle submit:(void (^)(NSString *key))submit signIn:(void (^)(void))signIn;
- (void)showStatus:(NSString *)message pending:(BOOL)pending;
- (void)clearKey;
- (void)showProfile:(NSDictionary *)profile;
- (void)addHeaderDragGesture:(UIPanGestureRecognizer *)gesture;
@end
