#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface PrismKeyClient : NSObject
@property (nonatomic, readonly, getter=isAuthorized) BOOL authorized;
@property (nonatomic, readonly, nullable) NSDate *keyExpiresAt;
@property (nonatomic, copy, nullable) void (^profileUpdate)(NSDictionary * _Nullable profile);
- (void)restoreSavedAccessWithWindow:(UIWindow *)window;
- (void)signInWithWindow:(UIWindow *)window;
- (instancetype)initWithUpdate:(void (^)(BOOL authorized, NSString * _Nullable message, BOOL pending))update;
- (void)authenticateKey:(NSString *)key window:(UIWindow *)window;
@end

NS_ASSUME_NONNULL_END
