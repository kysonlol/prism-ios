#pragma once

#import "../dispatch/PrismDispatcher.h"

NS_ASSUME_NONNULL_BEGIN

@interface PrismDispatcher (Server)
- (void)getServerStatusWithCompletion:(PrismDispatchCompletion)completion;
- (void)getServerPage:(NSDictionary *)value completion:(PrismDispatchCompletion)completion;
- (void)handleServerAction:(NSString *)action value:(NSDictionary *)value completion:(PrismDispatchCompletion)completion;
@end

NS_ASSUME_NONNULL_END
