#import "ODPath.h"

NSString * const ODPathErrorDomain = @"com.tanyou.opendebug.path";

static NSError *ODPathMakeError(ODPathErrorCode code, NSString *message) {
    return [NSError errorWithDomain:ODPathErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL ODPathSetError(NSError * _Nullable * _Nullable error, ODPathErrorCode code, NSString *message) {
    if (error) {
        *error = ODPathMakeError(code, message);
    }
    return NO;
}

@interface ODPath ()
- (instancetype)initWithDeviceRoot:(NSString *)deviceRoot jailbreakRoot:(NSString *)jailbreakRoot;
- (nullable NSString *)pathByJoiningRoot:(NSString *)root
                              guestPath:(NSString *)guestPath
                                  error:(NSError * _Nullable * _Nullable)error;
@end

@implementation ODPath

+ (nullable NSString *)normalizedGuestPath:(NSString *)guestPath
                                      error:(NSError * _Nullable * _Nullable)error {
    if (![guestPath isKindOfClass:[NSString class]] || guestPath.length == 0) {
        ODPathSetError(error, ODPathErrorInvalidGuestPath, @"路径为空");
        return nil;
    }
    if ([guestPath characterAtIndex:0] != '/') {
        ODPathSetError(error, ODPathErrorInvalidGuestPath, @"路径必须是以 / 开头的绝对路径");
        return nil;
    }
    for (NSUInteger i = 0; i < guestPath.length; i++) {
        if ([guestPath characterAtIndex:i] == 0) {
            ODPathSetError(error, ODPathErrorInvalidGuestPath, @"路径包含 NUL 字符");
            return nil;
        }
    }

    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in [guestPath componentsSeparatedByString:@"/"]) {
        if (component.length == 0 || [component isEqualToString:@"."]) {
            continue;
        }
        if ([component isEqualToString:@".."]) {
            ODPathSetError(error, ODPathErrorTraversal, @"路径包含 .. 越界段");
            return nil;
        }
        [components addObject:component];
    }
    if (components.count == 0) {
        return @"/";
    }
    return [@"/" stringByAppendingString:[components componentsJoinedByString:@"/"]];
}

+ (nullable instancetype)pathWithDeviceRoot:(NSString *)deviceRoot
                               jailbreakRoot:(NSString *)jailbreakRoot
                                       error:(NSError * _Nullable * _Nullable)error {
    NSString *device = [self normalizedGuestPath:deviceRoot error:error];
    if (!device) {
        return nil;
    }
    NSString *jailbreak = [self normalizedGuestPath:jailbreakRoot error:error];
    if (!jailbreak) {
        return nil;
    }
    return [[self alloc] initWithDeviceRoot:device jailbreakRoot:jailbreak];
}

- (instancetype)initWithDeviceRoot:(NSString *)deviceRoot jailbreakRoot:(NSString *)jailbreakRoot {
    self = [super init];
    if (self) {
        _deviceRoot = [deviceRoot copy];
        _jailbreakRoot = [jailbreakRoot copy];
    }
    return self;
}

- (nullable NSString *)pathByJoiningRoot:(NSString *)root
                              guestPath:(NSString *)guestPath
                                  error:(NSError * _Nullable * _Nullable)error {
    NSString *guest = [[self class] normalizedGuestPath:guestPath error:error];
    if (!guest) {
        return nil;
    }
    if ([guest isEqualToString:@"/"]) {
        return root;
    }
    if ([root isEqualToString:@"/"]) {
        return guest;
    }
    return [root stringByAppendingString:guest];
}

- (nullable NSString *)devicePathForGuestPath:(NSString *)guestPath
                                        error:(NSError * _Nullable * _Nullable)error {
    return [self pathByJoiningRoot:self.deviceRoot guestPath:guestPath error:error];
}

- (nullable NSString *)jailbreakPathForGuestPath:(NSString *)guestPath
                                           error:(NSError * _Nullable * _Nullable)error {
    return [self pathByJoiningRoot:self.jailbreakRoot guestPath:guestPath error:error];
}

@end
