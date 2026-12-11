#import "keyclient.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#import <AuthenticationServices/AuthenticationServices.h>

namespace {
constexpr NSTimeInterval checkInterval = 60;
constexpr NSTimeInterval requestTimeout = 10;
NSString *const backendOrigin = @"https://getprism.getprism.workers.dev";

NSDictionary *sessionQuery() {
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"PrismKeyAccountSession",
        (__bridge id)kSecAttrAccount: @"active",
    };
}

BOOL isToken(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 43) return NO;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"] invertedSet];
    return [value rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

BOOL isSessionToken(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length]) return NO;
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~+/="] invertedSet];
    return [value rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

NSDictionary *accessKeyQuery() {
    NSMutableDictionary *query = [sessionQuery() mutableCopy];
    query[(__bridge id)kSecAttrService] = @"PrismAccessKey";
    return query;
}

NSString *readCredential(NSDictionary *itemQuery) {
    NSMutableDictionary *query = [itemQuery mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    CFTypeRef result = nullptr;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess) return nil;
    NSData *data = CFBridgingRelease(result);
    NSString *token = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    return token.length ? token : nil;
}

NSString *accountSession() {
    NSString *token = readCredential(sessionQuery());
    return isSessionToken(token) ? token : nil;
}

BOOL saveCredential(NSDictionary *query, NSString *token) {
    NSData *data = [token dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *values = @{(__bridge id)kSecValueData: data};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)values);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:values];
        item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)item, nullptr);
    }
    return status == errSecSuccess;
}

BOOL saveSession(NSString *token) {
    return saveCredential(sessionQuery(), token);
}

NSString *base64url(const void *bytes, size_t length) {
    NSString *base64 = [[NSData dataWithBytes:bytes length:length] base64EncodedStringWithOptions:0];
    base64 = [base64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    base64 = [base64 stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [base64 stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

NSDictionary *responseBody(NSData *data, NSURLResponse *response) {
    if (![response isKindOfClass:NSHTTPURLResponse.class] || [(NSHTTPURLResponse *)response statusCode] != 200 ||
        !data.length || data.length > 16384) return nil;
    id body = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    return [body isKindOfClass:NSDictionary.class] ? body : nil;
}

NSDate *grantExpiry(NSData *data, NSURLResponse *response, NSError *error) {
    NSDictionary *body = error ? nil : responseBody(data, response);
    if (body[@"authorized"] != (__bridge id)kCFBooleanTrue ||
        ![body[@"expiresAt"] isKindOfClass:NSString.class]) return nil;
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *expiry = [formatter dateFromString:body[@"expiresAt"]];
    if (!expiry) {
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        expiry = [formatter dateFromString:body[@"expiresAt"]];
    }
    return expiry.timeIntervalSinceNow > 0 ? expiry : nil;
}
}

@interface PrismKeySessionDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation PrismKeySessionDelegate

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
 willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *))completion {
    completion(nil);
}

@end

@interface PrismKeyClient () <ASWebAuthenticationPresentationContextProviding> {
@package
    void (^_update)(BOOL, NSString *, BOOL);
    NSURL *_origin;
    NSURLSession *_session;
    NSString *_key;
    NSDate *_expiry;
    NSTimeInterval _expiryUptime;
    NSTimer *_checkTimer;
    NSTimer *_expiryTimer;
    BOOL _pending;
    ASWebAuthenticationSession *_login;
    __weak UIWindow *_loginWindow;
    id _activationObserver;
    NSDictionary *_profile;
    NSString *_sessionToken;
}
@end

namespace {
void postRequest(PrismKeyClient *self, NSString *path, NSDictionary *body, NSString *token,
                 void (^completion)(NSData *, NSURLResponse *, NSError *));
void beginLogin(PrismKeyClient *self, NSString *key, UIWindow *window);
void openLogin(PrismKeyClient *self, NSURL *url, NSString *state, NSString *verifier, NSString *key);
void exchangeLogin(PrismKeyClient *self, NSString *state, NSString *verifier, NSString *key);
void checkKey(PrismKeyClient *self, NSString *key, BOOL redeem, BOOL restoring = NO);
void restoreKey(PrismKeyClient *self);
void acceptKey(PrismKeyClient *self, NSString *key, NSDate *expiry);
void recheckKey(PrismKeyClient *self);
void lockAccess(PrismKeyClient *self, NSString *message);

void postRequest(PrismKeyClient *self, NSString *path, NSDictionary *body, NSString *token,
                 void (^completion)(NSData *, NSURLResponse *, NSError *)) {
    NSURL *url = [self->_origin URLByAppendingPathComponent:path];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                     timeoutInterval:requestTimeout];
    request.HTTPMethod = @"POST";
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (token) [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nullptr];
    [[self->_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(data, response, error); });
    }] resume];
}

void beginLogin(PrismKeyClient *self, NSString *key, UIWindow *window) {
    unsigned char random[32];
    if (!window || SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random) != errSecSuccess) {
        lockAccess(self, @"Could not start Discord sign-in.");
        return;
    }
    NSString *verifier = base64url(random, sizeof(random));
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(verifier.UTF8String, static_cast<CC_LONG>(verifier.length), digest);
    self->_pending = YES;
    self->_loginWindow = window;
    self->_update(NO, @"Sign in with Discord to verify your key.", YES);

    __weak PrismKeyClient *weakSelf = self;
    postRequest(self, @"v1/login/start", @{@"challenge": base64url(digest, sizeof(digest))}, nil,
      ^(NSData *data, NSURLResponse *response, NSError *error) {
        PrismKeyClient *client = weakSelf;
        if (!client) return;
        NSDictionary *body = error ? nil : responseBody(data, response);
        id loginURL = body[@"url"];
        NSURL *url = [loginURL isKindOfClass:NSString.class] ? [NSURL URLWithString:loginURL] : nil;
        NSString *state = body[@"state"];
        if (![url.scheme isEqualToString:@"https"] || ![url.host isEqualToString:@"discord.com"] ||
            ![url.path isEqualToString:@"/oauth2/authorize"] || url.port || url.user || url.password || !isToken(state)) {
            client->_pending = NO;
            lockAccess(client, @"Could not start Discord sign-in.");
            return;
        }
        openLogin(client, url, state, verifier, key);
    });
}

void openLogin(PrismKeyClient *self, NSURL *url, NSString *state, NSString *verifier, NSString *key) {
    __weak PrismKeyClient *weakSelf = self;
    self->_login = [[ASWebAuthenticationSession alloc] initWithURL:url callbackURLScheme:@"prism-key-login"
                                          completionHandler:^(NSURL *callback, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PrismKeyClient *client = weakSelf;
            if (!client) return;
            client->_login = nil;
            NSURLComponents *parts = callback ? [NSURLComponents componentsWithURL:callback resolvingAgainstBaseURL:NO] : nil;
            NSArray<NSURLQueryItem *> *query = parts.queryItems;
            if (error || ![parts.scheme isEqualToString:@"prism-key-login"] ||
                ![parts.host isEqualToString:@"complete"] || query.count != 1 ||
                ![query.firstObject.name isEqualToString:@"state"] || ![query.firstObject.value isEqualToString:state]) {
                client->_pending = NO;
                lockAccess(client, @"Discord sign-in did not complete.");
                return;
            }
            exchangeLogin(client, query.firstObject.value, verifier, key);
        });
    }];
    self->_login.presentationContextProvider = self;
    if (![self->_login start]) {
        self->_login = nil;
        self->_pending = NO;
        lockAccess(self, @"Could not open Discord sign-in.");
    }
}

NSDictionary *validatedProfile(id value) {
    if (![value isKindOfClass:NSDictionary.class] ||
        ![value[@"username"] isKindOfClass:NSString.class] || ![value[@"username"] length]) return nil;
    NSMutableDictionary *profile = [@{@"username": value[@"username"]} mutableCopy];
    id avatarURL = value[@"avatarUrl"];
    NSURL *avatar = [avatarURL isKindOfClass:NSString.class] ? [NSURL URLWithString:avatarURL] : nil;
    if ([avatar.scheme isEqual:@"https"] && [avatar.host isEqual:@"cdn.discordapp.com"] &&
        !avatar.user && !avatar.password && !avatar.port) {
        profile[@"avatarUrl"] = avatar.absoluteString;
    }
    return [profile copy];
}

void publishProfile(PrismKeyClient *self, NSDictionary *profile) {
    self->_profile = profile;
    if (self.profileUpdate) self.profileUpdate(self->_profile);
}

void exchangeLogin(PrismKeyClient *self, NSString *state, NSString *verifier, NSString *key) {
    __weak PrismKeyClient *weakSelf = self;
    postRequest(self, @"v1/login/exchange", @{@"state": state, @"verifier": verifier}, nil,
      ^(NSData *data, NSURLResponse *response, NSError *error) {
        PrismKeyClient *client = weakSelf;
        if (!client) return;
        NSDictionary *body = error ? nil : responseBody(data, response);
        id token = body[@"token"];
        NSDictionary *profile = validatedProfile(body[@"user"]);
        client->_pending = NO;
        if (!isSessionToken(token) || !profile) {
            lockAccess(client, error ? @"Could not reach the Discord sign-in service. Try again."
                                     : @"The sign-in service did not return a usable Discord session. Try again.");
            return;
        }
        BOOL saved = saveSession(token);
        client->_sessionToken = [token copy];
        publishProfile(client, profile);
        client->_update(NO, saved ? nil : @"Signed in for this app launch. Keychain could not save your session.", NO);
        restoreKey(client);
    });
}

void restoreKey(PrismKeyClient *self) {
    NSString *key = readCredential(accessKeyQuery());
    if (key.length) checkKey(self, key, NO, YES);
}

void checkKey(PrismKeyClient *self, NSString *key, BOOL redeem, BOOL restoring) {
    if (self->_pending) return;
    NSString *token = self->_sessionToken;
    if (!token) {
        lockAccess(self, @"Verify your key again to sign in.");
        return;
    }
    self->_pending = YES;
    if (redeem || restoring) self->_update(NO, restoring ? @"Restoring your access key…" : @"Checking your access key…", YES);

    __weak PrismKeyClient *weakSelf = self;
    postRequest(self, redeem ? @"v1/keys/redeem" : @"v1/keys/verify", @{@"key": key}, token,
      ^(NSData *data, NSURLResponse *response, NSError *error) {
        PrismKeyClient *client = weakSelf;
        if (!client) return;
        client->_pending = NO;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? [(NSHTTPURLResponse *)response statusCode] : 0;
        if (status == 401) {
            if ([accountSession() isEqualToString:token]) {
                SecItemDelete((__bridge CFDictionaryRef)sessionQuery());
            }
            client->_sessionToken = nil;
            publishProfile(client, nil);
            lockAccess(client, @"Your session expired. Sign in with Discord again.");
            return;
        }
        NSDate *expiry = grantExpiry(data, response, error);
        if (expiry.timeIntervalSinceNow > 0 && (redeem || restoring || client.isAuthorized)) {
            acceptKey(client, key, expiry);
        } else {
            NSString *message = @"This key did not grant access. Check that it’s active and try again.";
            if (error) message = @"Could not reach the key service. Try again.";
            else if (status == 400) message = @"The key format was rejected. Check the key and try again.";
            else if (status == 409) message = @"This key could not be used with your Discord account.";
            else if (status == 429) message = @"Too many attempts. Wait a moment and try again.";
            else if (status == 200 && !responseBody(data, response)) message = @"The key service returned an invalid response. Try again.";
            else if (status != 200) message = @"The key service is unavailable. Try again.";
            lockAccess(client, message);
        }
    });
}

void acceptKey(PrismKeyClient *self, NSString *key, NSDate *expiry) {
    const NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval deadline = uptime + expiry.timeIntervalSinceNow;

    if (self->_expiry && [expiry compare:self->_expiry] != NSOrderedDescending) {
        deadline = MIN(deadline, self->_expiryUptime);
    }
    if (deadline <= uptime) {
        lockAccess(self, @"Your key has expired.");
        return;
    }
    BOOL saved = [self->_key isEqualToString:key] || saveCredential(accessKeyQuery(), key);
    self->_key = [key copy];
    self->_expiry = expiry;
    self->_expiryUptime = deadline;
    [self->_expiryTimer invalidate];
    [self->_checkTimer invalidate];
    __weak PrismKeyClient *weakSelf = self;
    self->_expiryTimer = [NSTimer timerWithTimeInterval:deadline - uptime repeats:NO block:^(NSTimer *timer) {
        if (PrismKeyClient *client = weakSelf) lockAccess(client, @"Your key has expired.");
    }];
    self->_checkTimer = [NSTimer timerWithTimeInterval:checkInterval repeats:NO block:^(NSTimer *timer) {
        if (PrismKeyClient *client = weakSelf) recheckKey(client);
    }];
    [NSRunLoop.mainRunLoop addTimer:self->_expiryTimer forMode:NSRunLoopCommonModes];
    [NSRunLoop.mainRunLoop addTimer:self->_checkTimer forMode:NSRunLoopCommonModes];
    self->_update(YES, saved ? nil : @"Key verified for this launch. Keychain could not save your key.", NO);
}

void recheckKey(PrismKeyClient *self) {
    if (!self->_key) return;
    if (self.isAuthorized) checkKey(self, self->_key, NO);
    else lockAccess(self, @"Your key has expired.");
}

void lockAccess(PrismKeyClient *self, NSString *message) {
    [self->_expiryTimer invalidate];
    [self->_checkTimer invalidate];
    self->_key = nil;
    self->_expiry = nil;
    self->_expiryUptime = 0;
    self->_update(NO, message, NO);
}

}

@implementation PrismKeyClient

- (instancetype)initWithUpdate:(void (^)(BOOL, NSString *, BOOL))update {
    if (!(self = [super init])) return nil;
    _update = [update copy];
    _origin = [NSURL URLWithString:backendOrigin];
    if (_origin) {
        PrismKeySessionDelegate *delegate = [PrismKeySessionDelegate new];
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.URLCache = nil;
        config.HTTPCookieStorage = nil;
        config.URLCredentialStorage = nil;
        config.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv12;
        config.timeoutIntervalForRequest = requestTimeout;
        config.timeoutIntervalForResource = requestTimeout;
        _session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    }
    __weak PrismKeyClient *weakSelf = self;
    _activationObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *notification) {
            if (PrismKeyClient *client = weakSelf) recheckKey(client);
        }];
    return self;
}

- (void)dealloc {
    if (_activationObserver) [NSNotificationCenter.defaultCenter removeObserver:_activationObserver];
    [_expiryTimer invalidate];
    [_checkTimer invalidate];
    [_login cancel];
    [_session invalidateAndCancel];
}

- (BOOL)isAuthorized {
    return _sessionToken.length > 0 && _key.length > 0 && _expiry.timeIntervalSinceNow > 0 &&
        NSProcessInfo.processInfo.systemUptime < _expiryUptime;
}

- (NSDate *)keyExpiresAt {
    return self.isAuthorized ? _expiry : nil;
}

- (void)authenticateKey:(NSString *)key window:(UIWindow *)window {
    if (_pending || self.isAuthorized) return;
    if (!_session) {
        lockAccess(self, @"The account backend could not be initialized.");
    } else if (!_sessionToken || !_profile) {
        lockAccess(self, @"Sign in with Discord before redeeming a key.");
    } else {
        checkKey(self, key, YES);
    }
}

- (void)restoreSavedAccessWithWindow:(UIWindow *)window {

    if (accountSession()) [self signInWithWindow:window];
}

- (void)signInWithWindow:(UIWindow *)window {
    if (_pending || self.isAuthorized) return;
    if (!_session) {
        [self authenticateKey:@"" window:window];
        return;
    }
    NSString *token = accountSession();
    if (!token) {
        beginLogin(self, nil, window);
        return;
    }
    _pending = YES;
    _update(NO, @"Restoring Discord session…", YES);
    __weak PrismKeyClient *weakSelf = self;
    postRequest(self, @"v1/account", @{}, token, ^(NSData *data, NSURLResponse *response, NSError *error) {
        PrismKeyClient *client = weakSelf;
        if (!client) return;
        client->_pending = NO;
        NSDictionary *body = error ? nil : responseBody(data, response);
        NSDictionary *profile = validatedProfile(body[@"user"]);
        if (profile) {
            client->_sessionToken = token;
            publishProfile(client, profile);
            client->_update(NO, nil, NO);
            restoreKey(client);
        } else {
            if ([response isKindOfClass:NSHTTPURLResponse.class] && [(NSHTTPURLResponse *)response statusCode] == 401) {
                SecItemDelete((__bridge CFDictionaryRef)sessionQuery());
                beginLogin(client, nil, window);
            } else {
                lockAccess(client, @"Could not restore Discord sign-in. Try again.");
            }
        }
    });
}

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return _loginWindow;
}

@end
