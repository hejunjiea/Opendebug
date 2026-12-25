#import "ODResult.h"

@interface ODResult ()
- (instancetype)initWithStatus:(ODResultStatus)status
                          code:(ODCode)code
                       message:(NSString *)message
                       payload:(nullable NSDictionary<NSString *, id> *)payload;
@end

@implementation ODResult

- (instancetype)initWithStatus:(ODResultStatus)status
                          code:(ODCode)code
                       message:(NSString *)message
                       payload:(nullable NSDictionary<NSString *, id> *)payload {
    self = [super init];
    if (self) {
        _status = status;
        _code = code;
        _message = [message copy] ?: @"";
        _payload = [payload copy];
    }
    return self;
}

+ (instancetype)ok {
    return [self okWithMessage:@"完成"];
}

+ (instancetype)okWithMessage:(nullable NSString *)message {
    return [self okWithPayload:nil message:message];
}

+ (instancetype)okWithPayload:(nullable NSDictionary<NSString *, id> *)payload
                      message:(nullable NSString *)message {
    return [[self alloc] initWithStatus:ODResultStatusOK
                                   code:ODCodeOK
                                message:message ?: @"完成"
                                payload:payload];
}

+ (instancetype)error:(ODCode)code message:(NSString *)message {
    return [self error:code message:message payload:nil];
}

+ (instancetype)error:(ODCode)code
              message:(NSString *)message
              payload:(nullable NSDictionary<NSString *, id> *)payload {
    return [[self alloc] initWithStatus:ODResultStatusError
                                   code:code
                                message:message ?: @"失败"
                                payload:payload];
}

+ (instancetype)unsupported:(NSString *)message {
    return [[self alloc] initWithStatus:ODResultStatusUnsupported
                                   code:ODCodeUnsupported
                                message:message ?: @"当前设备不支持"
                                payload:nil];
}

+ (instancetype)unknown:(NSString *)message {
    return [[self alloc] initWithStatus:ODResultStatusUnknown
                                   code:ODCodeUnknown
                                message:message ?: @"结果未知"
                                payload:nil];
}

- (BOOL)isSuccess {
    return self.status == ODResultStatusOK;
}

static NSString *ODResultStatusName(ODResultStatus status) {
    switch (status) {
        case ODResultStatusOK: return @"ok";
        case ODResultStatusError: return @"error";
        case ODResultStatusUnsupported: return @"unsupported";
        case ODResultStatusUnknown: return @"unknown";
    }
    return @"unknown";
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    NSMutableDictionary<NSString *, id> *result = [NSMutableDictionary dictionary];
    result[@"status"] = ODResultStatusName(self.status);
    result[@"success"] = @(self.isSuccess);
    result[@"code"] = @(self.code);
    result[@"message"] = self.message;
    if (self.payload) {
        result[@"payload"] = self.payload;
    }
    return result;
}

@end
