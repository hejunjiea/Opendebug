#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 批次 6：`/upload_file`（POST 原始字节流）与 `/download_file?path=`（GET 流式下载）。
///
/// 两个端点直接处理连接上的原始字节，不经过 `/mcp` 的 JSON-RPC 与 4 MiB 请求体上限：
///   - 上传边收边写入 `<upload-dir>/<uuid>-<filename>`，完成后返回
///     `{"path": "...", "filename": "...", "size": N}`；任何失败都会删除半成品文件。
///   - 下载先写响应头再按 64 KiB 分块把文件内容写出，不把整个文件读入内存。
/// 认证由 ODMCP 在调用前统一完成；本函数只写响应，不关闭 fd。
///
/// 上传目录默认 `/var/mobile/Library/Caches/com.tanyou.opendebug/uploads`；
/// 宿主离线测试可用环境变量 `ODEBUG_MCP_UPLOAD_DIR` 重定向到临时目录。
/// 下载路径先经 ODResolvedJailbreakPath 解析（rootless/roothide 的越狱根前缀）。
/// MCP HTTP 响应写出（ODMCP.m 与本文件共用；始终带 Content-Length 与 Connection: close）。
BOOL ODMCPWriteResponse(int fd, int status, NSString *reason, NSString *contentType, NSData *body);
BOOL ODMCPReplyText(int fd, int status, NSString *reason, NSString *text);
void ODMCPReplyJSON(int fd, id object, int status);

FOUNDATION_EXPORT void ODMCPHandleTransfer(int fd,
                                           NSString *method,
                                           NSString *target,
                                           NSDictionary<NSString *, NSString *> *headers,
                                           NSData * _Nullable leftover);

NS_ASSUME_NONNULL_END
