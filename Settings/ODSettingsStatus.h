#import <Foundation/Foundation.h>
#import "ODStatusSnapshot.h"
#import "ODPreferences.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ODSettingsPreferencesDomain;
FOUNDATION_EXPORT NSString * const ODSettingsAllowViewKey;
FOUNDATION_EXPORT NSString * const ODSettingsAllowControlKey;
FOUNDATION_EXPORT NSString * const ODSettingsAllowSystemKey;
FOUNDATION_EXPORT NSString * const ODSettingsTokenKey;
FOUNDATION_EXPORT NSString * const ODSettingsWLANKey;
/// MCP 服务偏好键与守护进程共用 src/shared/ODPreferences.h 中的同一份定义。
#define ODSettingsMCPServiceKey ODPreferencesMCPServiceEnabledKey
#define ODSettingsMCPPortKey ODPreferencesMCPServicePortKey
FOUNDATION_EXPORT NSString * const ODSettingsSafeModeKey;
FOUNDATION_EXPORT NSString * const ODSettingsSafeModeFlagPath;
FOUNDATION_EXPORT NSString * const ODSettingsSafeModeOnNotification;
FOUNDATION_EXPORT NSString * const ODSettingsSafeModeOffNotification;

typedef NS_ENUM(NSInteger, ODSettingsCapabilityState) {
    ODSettingsCapabilityStateUnsupported = 0,
    ODSettingsCapabilityStateDisabled,
    ODSettingsCapabilityStateEnabled,
};

@interface ODSettingsCapabilityInfo : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *summary;
@property (nonatomic, copy, readonly) NSString *groupName;
@property (nonatomic, copy, readonly) NSString *riskName;
- (instancetype)initWithName:(NSString *)name
                       title:(NSString *)title
                     summary:(NSString *)summary
                   groupName:(NSString *)groupName
                    riskName:(NSString *)riskName;
@end

@interface ODSettingsGroupInfo : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSArray<ODSettingsCapabilityInfo *> *capabilities;
- (instancetype)initWithName:(NSString *)name
                capabilities:(NSArray<ODSettingsCapabilityInfo *> *)capabilities;
@end

@interface ODSettingsCapabilityStatusInfo : NSObject
@property (nonatomic, strong, readonly) ODSettingsCapabilityInfo *capability;
@property (nonatomic, assign, readonly) ODSettingsCapabilityState state;
@property (nonatomic, copy, readonly) NSString *stateTitle;
- (instancetype)initWithCapability:(ODSettingsCapabilityInfo *)capability
                             state:(ODSettingsCapabilityState)state;
@end

@interface ODSettingsSummary : NSObject
@property (nonatomic, assign, readonly) ODStatusAvailability availability;
@property (nonatomic, copy, readonly) NSString *availabilityTitle;
@property (nonatomic, assign, readonly) BOOL operatorLoaded;
@property (nonatomic, copy, readonly) NSString *operatorTitle;
@property (nonatomic, copy, readonly) NSString *version;
@property (nonatomic, assign, readonly) NSInteger enabledCount;
@property (nonatomic, assign, readonly) NSInteger totalCount;
@property (nonatomic, copy, readonly) NSString *connectionTitle;
@property (nonatomic, copy, readonly) NSArray<ODSettingsCapabilityStatusInfo *> *states;
@end

/// 设置页唯一的数据入口：能力目录、三态计算、状态快照与偏好键都集中在这里。
@interface ODSettingsStatus : NSObject

+ (NSArray<ODSettingsCapabilityInfo *> *)allCapabilities;
+ (NSArray<ODSettingsGroupInfo *> *)groups;
+ (nullable ODSettingsCapabilityInfo *)capabilityNamed:(NSString *)name;

+ (NSArray<ODSettingsCapabilityStatusInfo *> *)statesForSnapshot:
    (nullable ODStatusSnapshot *)snapshot
                                                           view:(BOOL)allowView
                                                        control:(BOOL)allowControl
                                                         system:(BOOL)allowSystem;
+ (NSArray<ODSettingsCapabilityStatusInfo *> *)statesForSnapshot:
    (nullable ODStatusSnapshot *)snapshot
                                                           view:(BOOL)allowView
                                                        control:(BOOL)allowControl
                                                         system:(BOOL)allowSystem
                                                            now:(NSDate *)now;
+ (ODSettingsSummary *)summaryForSnapshot:(nullable ODStatusSnapshot *)snapshot
                                      now:(NSDate *)now
                                     view:(BOOL)allowView
                                  control:(BOOL)allowControl
                                   system:(BOOL)allowSystem
                                   bindAll:(BOOL)bindAll;
/// Builds a summary from a snapshot already fetched by the Settings process.
/// The runtime status never comes from another process's preferences domain.
+ (ODSettingsSummary *)summaryForSnapshotAtDate:(nullable ODStatusSnapshot *)snapshot
                                            now:(NSDate *)now;

+ (BOOL)boolValueForKey:(NSString *)key defaultValue:(BOOL)defaultValue;
+ (BOOL)setBoolValue:(BOOL)value forKey:(NSString *)key;
+ (NSInteger)integerValueForKey:(NSString *)key defaultValue:(NSInteger)defaultValue;
+ (BOOL)setIntegerValue:(NSInteger)value forKey:(NSString *)key;
/// 连接与调试页的 MCP 摘要："已关闭" 或 "开启 · 8090"（端口非法时回落默认 8090）。
+ (NSString *)mcpServiceSummary;
+ (NSInteger)mcpPort;
+ (NSString *)currentToken;
+ (BOOL)saveToken:(NSString *)token;
+ (NSString *)maskedToken:(NSString *)token;
+ (NSString *)injectedAppsSummary;

@end

NS_ASSUME_NONNULL_END
