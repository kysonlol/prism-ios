#import "server.h"
#import <UIKit/UIKit.h>
#include "../memory/memory.h"

#include <algorithm>
#include <cmath>

namespace {
    struct ServerContext {
        memory::Address model = 0;
        std::uint64_t placeId = 0;
        std::string jobId;
    };

    bool readServerContext(ServerContext& context, NSString **error) {
        context.model = memory::dataModel();
        if (!context.model || !memory::read(context.model, offsets::DataModel::PlaceId, context.placeId)) {
            if (error) *error = @"Could not read the current game";
            return false;
        }
        if (!context.placeId) {
            if (error) *error = @"Join a Roblox game first";
            return false;
        }
        std::string job;
        if (memory::readString(memory::addOffset(context.model, offsets::DataModel::JobId), job, 36) && job.size() == 36) {
            NSString *text = [[NSString alloc] initWithBytes:job.data() length:job.size() encoding:NSUTF8StringEncoding];
            if (text && [[NSUUID alloc] initWithUUIDString:text]) context.jobId = job;
        }
        return true;
    }

    NSString *placeText(const ServerContext& context) {
        return [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(context.placeId)];
    }

    NSString *jobText(const ServerContext& context) {
        return context.jobId.empty() ? nil : [[NSString alloc] initWithBytes:context.jobId.data()
                                                                   length:context.jobId.size() encoding:NSUTF8StringEncoding];
    }

    bool serverContextMatches(const ServerContext& context) {
        ServerContext current;
        return readServerContext(current, nullptr) && current.model == context.model && current.placeId == context.placeId &&
            (context.jobId.empty() || current.jobId == context.jobId);
    }

    bool serverNumber(id value, double minimum, double maximum) {
        if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return false;
        double number = [value doubleValue];
        return std::isfinite(number) && number >= minimum && number <= maximum;
    }

    void fetchServerPage(NSString *place, NSString *cursor, NSString *sortOrder, BOOL excludeFull,
                         void (^completion)(NSDictionary *)) {
        NSURLComponents *url = [NSURLComponents componentsWithString:
            [NSString stringWithFormat:@"https://games.roblox.com/v1/games/%@/servers/Public", place]];
        NSMutableArray<NSURLQueryItem *> *query = [NSMutableArray arrayWithArray:@[
            [NSURLQueryItem queryItemWithName:@"sortOrder" value:[sortOrder isEqual:@"desc"] ? @"Desc" : @"Asc"],
            [NSURLQueryItem queryItemWithName:@"excludeFullGames" value:excludeFull ? @"true" : @"false"],
            [NSURLQueryItem queryItemWithName:@"limit" value:@"100"]
        ]];
        if (cursor.length) [query addObject:[NSURLQueryItem queryItemWithName:@"cursor" value:cursor]];
        url.queryItems = query;
        url.percentEncodedQuery = [url.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
        NSURLRequest *request = [NSURLRequest requestWithURL:url.URL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                           timeoutInterval:12.0];
        [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            NSInteger status = http.statusCode;
            NSMutableDictionary *result = [@{@"placeId": place, @"statusCode": @(status)} mutableCopy];
            if (error) {
                result[@"error"] = error.localizedDescription ?: @"Could not load Roblox servers";
            } else if (!http || status < 200 || status >= 300) {
                if (status == 429) {
                    double retry = [[http valueForHTTPHeaderField:@"Retry-After"] doubleValue];
                    if (!std::isfinite(retry) || retry <= 0) retry = 30;
                    retry = std::min(300.0, std::ceil(retry));
                    result[@"retryAfter"] = @(retry);
                    result[@"error"] = [NSString stringWithFormat:@"Roblox rate limited server requests. Try again in %.0f seconds.", retry];
                } else {
                    result[@"error"] = [NSString stringWithFormat:@"Roblox server request failed (HTTP %ld)", (long)status];
                }
            } else if (!data.length || data.length > 4 * 1024 * 1024) {
                result[@"error"] = @"Roblox returned an invalid server response";
            } else {
                id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSArray *entries = [json isKindOfClass:NSDictionary.class] && [json[@"data"] isKindOfClass:NSArray.class] ? json[@"data"] : nil;
                id next = [json isKindOfClass:NSDictionary.class] ? json[@"nextPageCursor"] : nil;
                if (!entries || entries.count > 100 || (next && next != NSNull.null &&
                    (![next isKindOfClass:NSString.class] || [next length] > 2048))) {
                    result[@"error"] = @"Roblox returned an invalid server list";
                } else {
                    NSMutableArray<NSDictionary *> *servers = [NSMutableArray arrayWithCapacity:entries.count];
                    for (id entry in entries) {
                        if (![entry isKindOfClass:NSDictionary.class]) continue;
                        NSString *job = [entry[@"id"] isKindOfClass:NSString.class] ? entry[@"id"] : nil;
                        id playing = entry[@"playing"];
                        id maximum = entry[@"maxPlayers"];
                        if (job.length != 36 || ![[NSUUID alloc] initWithUUIDString:job] ||
                            !serverNumber(playing, 0, 10000) || !serverNumber(maximum, 1, 10000) ||
                            std::floor([playing doubleValue]) != [playing doubleValue] ||
                            std::floor([maximum doubleValue]) != [maximum doubleValue]) continue;
                        [servers addObject:@{
                            @"id": job,
                            @"playing": playing,
                            @"maxPlayers": maximum,
                            @"ping": serverNumber(entry[@"ping"], 0, 1000000) ? entry[@"ping"] : NSNull.null,
                            @"fps": serverNumber(entry[@"fps"], 0, 1000000) ? entry[@"fps"] : NSNull.null
                        }];
                    }
                    result[@"servers"] = servers;
                    result[@"nextCursor"] = [next isKindOfClass:NSString.class] && [next length] ? next : NSNull.null;
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
        }] resume];
    }

    void joinServer(NSString *place, NSString *job, PrismDispatchCompletion completion) {
        NSString *link = [@"roblox://placeId=" stringByAppendingString:place];
        if (job.length) link = [link stringByAppendingFormat:@"&gameInstanceId=%@", job];
        NSURL *url = [NSURL URLWithString:link];
        if (!url) {
            completion(nil, @"Could not construct the Roblox join URL");
            return;
        }
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
            completion(success ? @"ok" : nil, success ? nil : @"Roblox could not open the join request");
        }];
    }

    void findServer(NSString *action, ServerContext context, NSInteger population, NSString *cursor,
                    NSMutableSet<NSString *> *visited, NSTimeInterval deadline, PrismDispatchCompletion completion) {
        if (!serverContextMatches(context)) { completion(nil, @"The current game changed during the server search"); return; }
        if (NSDate.date.timeIntervalSince1970 >= deadline || visited.count >= 64) {
            completion(nil, @"Server search timed out. Try again.");
            return;
        }
        BOOL higher = [action isEqual:@"joinHigherPopServer"];
        BOOL lower = [action isEqual:@"joinLowerPopServer"];
        fetchServerPage(placeText(context), cursor, higher ? @"desc" : @"asc", YES, ^(NSDictionary *page) {
            if (!serverContextMatches(context)) { completion(nil, @"The current game changed during the server search"); return; }
            if (NSDate.date.timeIntervalSince1970 >= deadline) { completion(nil, @"Server search timed out. Try again."); return; }
            if (page[@"error"]) { completion(nil, page[@"error"]); return; }
            NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
            for (NSDictionary *server in page[@"servers"]) {
                NSInteger playing = [server[@"playing"] integerValue];
                if ([server[@"id"] caseInsensitiveCompare:jobText(context)] == NSOrderedSame ||
                    playing >= [server[@"maxPlayers"] integerValue] ||
                    (higher && playing <= population) || (lower && playing >= population)) continue;
                [candidates addObject:server];
            }
            if (candidates.count) {
                NSDictionary *selected = candidates[arc4random_uniform((uint32_t)candidates.count)];
                if (higher || lower) {
                    for (NSDictionary *candidate in candidates) {
                        NSInteger playing = [candidate[@"playing"] integerValue];
                        NSInteger selectedPlaying = [selected[@"playing"] integerValue];
                        if ((higher && playing > selectedPlaying) || (lower && playing < selectedPlaying)) selected = candidate;
                    }
                }
                joinServer(placeText(context), selected[@"id"], completion);
                return;
            }
            NSString *next = [page[@"nextCursor"] isKindOfClass:NSString.class] ? page[@"nextCursor"] : nil;
            NSDictionary *last = [page[@"servers"] lastObject];
            BOOL pastPopulation = last && ((higher && [last[@"playing"] integerValue] <= population) ||
                                          (lower && [last[@"playing"] integerValue] >= population));
            if (!next.length || pastPopulation) {
                completion(nil, higher ? @"No available public server has more players than your current server" :
                               lower ? @"No available public server has fewer players than your current server" :
                                       @"No other available public server was found");
                return;
            }
            if ([visited containsObject:next]) { completion(nil, @"Roblox returned a repeated server cursor"); return; }
            [visited addObject:next];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                findServer(action, context, population, next, visited, deadline, completion);
            });
        });
    }
}

@implementation PrismDispatcher (Server)

- (void)getServerStatusWithCompletion:(PrismDispatchCompletion)completion {
    ServerContext context;
    if (!readServerContext(context, nullptr)) {
        completion(@{@"placeId": @"0", @"jobId": NSNull.null}, nil);
        return;
    }
    completion(@{@"placeId": placeText(context), @"jobId": jobText(context) ?: NSNull.null}, nil);
}

- (void)getServerPage:(NSDictionary *)value completion:(PrismDispatchCompletion)completion {
    ServerContext context;
    if (!readServerContext(context, nullptr)) { completion(@{@"noPlace": @YES}, nil); return; }
    if (![placeText(context) isEqual:value[@"placeId"]]) {
        completion(@{@"placeChanged": @YES, @"placeId": placeText(context)}, nil);
        return;
    }
    fetchServerPage(placeText(context), value[@"cursor"], value[@"sortOrder"], NO, ^(NSDictionary *page) {
        if (!serverContextMatches(context)) {
            ServerContext current;
            completion(@{@"placeChanged": @YES, @"placeId": readServerContext(current, nullptr) ? placeText(current) : @"0"}, nil);
            return;
        }
        completion(page, nil);
    });
}

- (void)handleServerAction:(NSString *)action value:(NSDictionary *)value completion:(PrismDispatchCompletion)completion {
    if ([action isEqual:@"joinPlaceId"] || [action isEqual:@"joinJobId"]) {
        joinServer(value[@"placeId"], [action isEqual:@"joinJobId"] ? value[@"jobId"] : nil, completion);
        return;
    }
    ServerContext context;
    NSString *error = nil;
    if (!readServerContext(context, &error)) { completion(nil, error); return; }
    NSString *job = jobText(context);
    if (!job.length) { completion(nil, @"The current server's Job ID is unavailable"); return; }
    if (![placeText(context) isEqual:value[@"placeId"]] ||
        ([value[@"jobId"] length] && [job caseInsensitiveCompare:value[@"jobId"]] != NSOrderedSame)) {
        completion(nil, @"The current game changed. Refresh the game information and try again.");
        return;
    }
    if ([action isEqual:@"rejoinServer"]) { joinServer(placeText(context), job, completion); return; }
    NSInteger population = 0;
    if ([action isEqual:@"joinHigherPopServer"] || [action isEqual:@"joinLowerPopServer"]) {
        memory::Address players = memory::findChild(context.model, "Players");
        std::vector<memory::Address> children;
        if (!players || !memory::children(players, children)) { completion(nil, @"Could not read the current player count"); return; }
        for (memory::Address child : children) {
            std::int64_t userId = 0;
            std::string className;
            if (memory::className(child, className) && className == "Player" &&
                memory::read(child, offsets::Player::UserId, userId) && userId > 0) ++population;
        }
        if (!population) { completion(nil, @"The current player count is unavailable"); return; }
    }
    findServer(action, context, population, nil, [NSMutableSet set], NSDate.date.timeIntervalSince1970 + 25.0, completion);
}

@end
