#import "../dispatch/PrismDispatcher.h"
#include "../memory/memory.h"

@implementation PrismDispatcher (GameInfo)

- (void)getGameInfoWithCompletion:(PrismDispatchCompletion)completion {
    const memory::DataModel model(memory::dataModel());
    if (model.address() == 0) {
        completion(nil, @"DataModel is not available");
        return;
    }

    std::uint64_t placeId = 0;
    std::uint64_t gameId = 0;
    std::uint64_t creatorId = 0;
    if (!model.read(offsets::DataModel::PlaceId, placeId) ||
        !model.read(offsets::DataModel::GameId, gameId) ||
        !model.read(offsets::DataModel::CreatorId, creatorId)) {
        completion(nil, @"Could not read game IDs");
        return;
    }
    if (placeId == 0) {
        completion(nil, @"Not in a game");
        return;
    }

    std::string job;
    NSString *jobId = nil;
    const bool hasJob = memory::readString(memory::addOffset(model.address(), offsets::DataModel::JobId), job, 36);
    if (hasJob) {
        NSString *candidate = [[NSString alloc] initWithBytes:job.data() length:job.size() encoding:NSUTF8StringEncoding];
        if (candidate.length == 36 && [[NSUUID alloc] initWithUUIDString:candidate]) jobId = candidate;
    }

    NSString *place = [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(placeId)];
    NSMutableDictionary *info = [@{
        @"placeId": place,
        @"gameId": [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(gameId)],
        @"creatorId": [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(creatorId)],
        @"jobId": jobId ?: NSNull.null,
        @"name": NSNull.null,
        @"gameLink": [@"https://www.roblox.com/games/" stringByAppendingString:place]
    } mutableCopy];

    static NSCache<NSNumber *, NSString *> *names;
    static NSCache<NSNumber *, NSDate *> *retryAfter;
    static NSMutableSet<NSNumber *> *pending;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSCache new];
        names.countLimit = 128;
        retryAfter = [NSCache new];
        retryAfter.countLimit = 128;
        pending = [NSMutableSet set];
    });
    NSString *cachedName = [names objectForKey:@(gameId)];
    if (cachedName) info[@"name"] = cachedName;
    NSNumber *key = @(gameId);
    const BOOL lookupName = !cachedName && gameId != 0 && ![pending containsObject:key] &&
        [retryAfter objectForKey:key].timeIntervalSinceNow <= 0;
    if (lookupName) [pending addObject:key];

    completion(info, nil);
    if (!lookupName) return;

    NSString *endpoint = [NSString stringWithFormat:@"https://games.roblox.com/v1/games?universeIds=%llu",
                          static_cast<unsigned long long>(gameId)];
    NSURL *url = [NSURL URLWithString:endpoint];
    if (!url) {
        [pending removeObject:key];
        return;
    }
    NSURLRequest *request = [NSURLRequest requestWithURL:url
                                           cachePolicy:NSURLRequestUseProtocolCachePolicy
                                       timeoutInterval:6.0];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSString *name = nil;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (data && !error && status >= 200 && status < 300) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *entries = [json isKindOfClass:NSDictionary.class] && [json[@"data"] isKindOfClass:NSArray.class] ? json[@"data"] : nil;
            id entry = entries.firstObject;
            if ([entry isKindOfClass:NSDictionary.class] && [entry[@"name"] isKindOfClass:NSString.class]) {
                name = entry[@"name"];
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [pending removeObject:key];
            if (name.length > 0 && name.length <= 512) [names setObject:name forKey:key];
            else [retryAfter setObject:[NSDate dateWithTimeIntervalSinceNow:30] forKey:key];
        });
    }] resume];
}

@end
