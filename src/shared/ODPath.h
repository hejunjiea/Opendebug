#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ODPathErrorDomain;

typedef NS_ENUM(NSInteger, ODPathErrorCode) {
    ODPathErrorInvalidRoot = 1,
    ODPathErrorInvalidGuestPath,
    ODPathErrorTraversal,
};

/// 所有路径拼接的唯一入口。
///
/// 调用者必须显式提供根：设备根由调用者决定（例如 @"/" 或 App 容器目录），
/// 越狱根也由调用者决定（例如 @"/var/jb"）。本类只负责校验与拼接，
/// 不探测文件系统、不猜测路径是否属于 rootless/roothide。
///
/// guestPath 始终视为相对于根的绝对路径（以 "/" 开头）；
/// 最终路径 = 根 + guestPath。为避免双重前缀，要求调用者传入“根内路径”：
///   jailbreakPathForGuestPath:@"/usr/bin/foo"  ->  @"/var/jb/usr/bin/foo"
///   devicePathForGuestPath:@"/tmp/a"           ->  设备根 + "/tmp/a"
@interface ODPath : NSObject

@property (nonatomic, copy, readonly) NSString *deviceRoot;
@property (nonatomic, copy, readonly) NSString *jailbreakRoot;

+ (nullable instancetype)pathWithDeviceRoot:(NSString *)deviceRoot
                               jailbreakRoot:(NSString *)jailbreakRoot
                                       error:(NSError * _Nullable * _Nullable)error;

/// 设备侧路径（根通常是 @"/" 或 App 数据容器）。
- (nullable NSString *)devicePathForGuestPath:(NSString *)guestPath
                                        error:(NSError * _Nullable * _Nullable)error;

/// 越狱侧路径（根通常是 @"/var/jb"；无越狱前缀时传 @"/"）。
- (nullable NSString *)jailbreakPathForGuestPath:(NSString *)guestPath
                                           error:(NSError * _Nullable * _Nullable)error;

/// 规范化绝对 guest 路径：拒绝相对路径、NUL、`..` 越界段。
+ (nullable NSString *)normalizedGuestPath:(NSString *)guestPath
                                      error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
