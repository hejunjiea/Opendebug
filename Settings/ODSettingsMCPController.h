#import <Preferences/PSListController.h>

NS_ASSUME_NONNULL_BEGIN

/// MCP 服务：开关与监听端口。写入统一偏好域，odebugd 重启后读取。
@interface ODSettingsMCPController : PSListController
@end

NS_ASSUME_NONNULL_END
