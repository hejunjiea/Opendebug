#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 启动 daemon 侧 MCP 8090 适配器，并把插件能力经内部 RPC 接入 ODRouter。
/// 端口被占用时返回 NO 并记录日志；调用方保持原 4322 服务继续运行。
FOUNDATION_EXPORT BOOL ODDaemonStartMCP(void);

NS_ASSUME_NONNULL_END
