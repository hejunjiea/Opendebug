#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 统一的返回状态：成功、失败、未支持、未知。
typedef NS_ENUM(NSInteger, ODResultStatus) {
    ODResultStatusOK = 0,
    ODResultStatusError,
    ODResultStatusUnsupported,
    ODResultStatusUnknown,
};

/// 细分原因。前四个由 ODRouter 统一产生，其余由功能实现选用。
typedef NS_ENUM(NSInteger, ODCode) {
    ODCodeOK = 0,
    ODCodeInvalidArgument = 1000,
    ODCodePermissionDenied,
    ODCodeUnavailable,
    ODCodeTimeout,
    ODCodeCancelled,
    ODCodeNotFound,
    ODCodeUnsupported,
    ODCodeConflict,
    ODCodeFailed,
    ODCodeUnknown,
};

/// 所有能力的统一返回对象。message 是可直接展示给用户的一句话，
/// payload 只放结构化数据；不要把日志格式塞进这里。
@interface ODResult : NSObject

@property (nonatomic, readonly) ODResultStatus status;
@property (nonatomic, readonly) ODCode code;
@property (nonatomic, copy, readonly) NSString *message;
@property (nonatomic, copy, readonly, nullable) NSDictionary<NSString *, id> *payload;

+ (instancetype)ok;
+ (instancetype)okWithMessage:(nullable NSString *)message;
+ (instancetype)okWithPayload:(nullable NSDictionary<NSString *, id> *)payload
                      message:(nullable NSString *)message;
+ (instancetype)error:(ODCode)code message:(NSString *)message;
+ (instancetype)error:(ODCode)code
              message:(NSString *)message
              payload:(nullable NSDictionary<NSString *, id> *)payload;
+ (instancetype)unsupported:(NSString *)message;
+ (instancetype)unknown:(NSString *)message;

- (BOOL)isSuccess;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;

@end

NS_ASSUME_NONNULL_END
