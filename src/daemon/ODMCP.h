#import <Foundation/Foundation.h>
#import "ODRouter.h"

NS_ASSUME_NONNULL_BEGIN

/// MCP HTTP 适配器的配置。适配器只做 HTTP/JSON-RPC 翻译；
/// 权限、参数校验、排队、幂等账本和审计日志全部由 ODRouter 负责。
@interface ODMCPConfiguration : NSObject
@property (nonatomic) uint16_t port;
@property (nonatomic) BOOL bindAny;
@property (nonatomic, copy) NSString *serverName;
@property (nonatomic, copy) NSString *version;
/// 返回当前令牌；非空时所有 HTTP 端点要求 Authorization: Bearer <token>。
@property (nonatomic, copy, nullable) NSString * _Nullable (^tokenProvider)(void);
/// 远端（插件）能力目录；refresh 表示跳过缓存重新拉取。
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> * _Nullable (^remoteCatalogProvider)(BOOL refresh);
/// 把已通过 ODRouter 的远端请求交给插件执行。
@property (nonatomic, copy, nullable) ODResult * _Nullable (^remoteExecutor)(ODRequest *request, ODRisk risk);
@end

/// 在后台线程启动 8090 适配器。端口被占用时返回 NO，不会换端口或并行第二套服务。
FOUNDATION_EXPORT BOOL ODMCPStartServer(ODMCPConfiguration *configuration,
                                        NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
