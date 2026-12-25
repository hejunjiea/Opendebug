#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// OpenDebug 统一偏好域（设置页、插件、守护进程共用）。
FOUNDATION_EXPORT NSString * const ODPreferencesDomain;

/// MCP 服务开关：缺失或无法识别时默认开启（保持升级前的行为）。
FOUNDATION_EXPORT NSString * const ODPreferencesMCPServiceEnabledKey;   // mcpEnabled
/// MCP 服务监听端口：缺失时默认 8090；非法值不会导致进程崩溃或随机端口。
FOUNDATION_EXPORT NSString * const ODPreferencesMCPServicePortKey;      // mcpPort
/// 既有键：令牌（默认 opendebug，本模块不读取也不改写其值）与 WLAN 直连开关。
FOUNDATION_EXPORT NSString * const ODPreferencesAuthTokenKey;           // debugAuthToken
FOUNDATION_EXPORT NSString * const ODPreferencesBindAllKey;             // debugBindAll（等价于旧 localOnly 取反）

FOUNDATION_EXPORT const uint16_t ODPreferencesDefaultMCPServicePort;    // 8090
FOUNDATION_EXPORT const uint16_t ODPreferencesMinimumMCPServicePort;    // 1024
FOUNDATION_EXPORT const uint16_t ODPreferencesMaximumMCPServicePort;    // 65535

/// 端口必须是 1024..65535 的整数。
FOUNDATION_EXPORT BOOL ODPreferencesPortIsValid(NSInteger port);

/// 读取 MCP 开关。支持 NSNumber 与 "YES/NO/true/false/1/0/on/off" 字符串；
/// 缺失或无法识别一律视为开启。
FOUNDATION_EXPORT BOOL ODPreferencesMCPServiceEnabled(NSDictionary<NSString *, id> * _Nullable preferences);

/// 读取 MCP 端口。NSNumber 必须是整值；NSString 必须是纯十进制数字（允许首尾空白）。
/// 缺失返回默认 8090 且不置 invalidValue；存在但非法时置 invalidValue=YES 并回退 8090。
FOUNDATION_EXPORT uint16_t ODPreferencesMCPServicePort(NSDictionary<NSString *, id> * _Nullable preferences,
                                                       BOOL * _Nullable invalidValue);

NS_ASSUME_NONNULL_END
