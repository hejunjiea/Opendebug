#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 超过该秒数未更新即视为未知。
FOUNDATION_EXPORT const NSTimeInterval ODStatusFreshnessInterval;

typedef NS_ENUM(NSInteger, ODStatusAvailability) {
    ODStatusAvailabilityUnknown = 0,
    ODStatusAvailabilityRunning,
    ODStatusAvailabilityNotReady,
};

/// daemon 独占维护的内存状态：合并守护进程与 SpringBoard 插件的能力，
/// 并记录插件确认的最新心跳。只经 daemon 的 status.read RPC 读取；
/// 不跨进程写入偏好，也不依赖 cfprefsd。
@interface ODStatusSnapshot : NSObject

@property (nonatomic, copy, readonly, nullable) NSDate *updatedAt;
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, id> *> *capabilities;
@property (nonatomic, readonly) BOOL operatorLoaded;
@property (nonatomic, copy, readonly, nullable) NSString *version;

+ (instancetype)snapshotWithUpdatedAt:(nullable NSDate *)updatedAt
                         capabilities:(NSArray<NSDictionary<NSString *, id> *> *)capabilities
                       operatorLoaded:(BOOL)operatorLoaded
                              version:(nullable NSString *)version;

- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
+ (nullable instancetype)snapshotFromDictionary:(NSDictionary<NSString *, id> *)dictionary;

- (BOOL)isFreshAtDate:(NSDate *)now;
- (ODStatusAvailability)availabilityAtDate:(NSDate *)now;
+ (NSString *)availabilityName:(ODStatusAvailability)availability;

/// 给设置页“全部功能”使用的三态：enabled / disabled / unsupported。
/// capabilities 里的 risk 取值为 view/control/system；available=false 表示不可用。
+ (NSArray<NSDictionary<NSString *, id> *> *)capabilityStatesForCapabilities:
    (NSArray<NSDictionary<NSString *, id> *> *)capabilities
                                                                    view:(BOOL)allowView
                                                                 control:(BOOL)allowControl
                                                                  system:(BOOL)allowSystem;

@end

NS_ASSUME_NONNULL_END
