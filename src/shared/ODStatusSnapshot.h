#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ODStatusPreferencesDomain;
FOUNDATION_EXPORT NSString * const ODStatusSnapshotKey;
FOUNDATION_EXPORT NSString * const ODStatusHeartbeatKey;
/// 超过该秒数未更新即视为未知。
FOUNDATION_EXPORT const NSTimeInterval ODStatusFreshnessInterval;

typedef NS_ENUM(NSInteger, ODStatusAvailability) {
    ODStatusAvailabilityUnknown = 0,
    ODStatusAvailabilityRunning,
    ODStatusAvailabilityNotReady,
};

/// daemon 维护能力目录 + 心跳，经内部通道交给插件写入
/// com.tanyou.opendebug.status。设置页根据本对象判断运行中/未就绪/未知。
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

/// com.tanyou.opendebug.status 的读写。写入与清理供插件/测试使用；
/// 业务代码应通过内部通道提交快照，不要各自直接写偏好。
@interface ODStatusStore : NSObject

+ (BOOL)writeSnapshot:(ODStatusSnapshot *)snapshot toDomain:(NSString *)domain;
+ (nullable ODStatusSnapshot *)readSnapshotFromDomain:(NSString *)domain;

+ (BOOL)writeDictionary:(NSDictionary<NSString *, id> *)dictionary toDomain:(NSString *)domain;
+ (nullable NSDictionary<NSString *, id> *)readDictionaryFromDomain:(NSString *)domain;
+ (void)clearDomain:(NSString *)domain;

@end

NS_ASSUME_NONNULL_END
