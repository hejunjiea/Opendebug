#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 文件读写服务（odebugd 以 root 运行，直接访问设备文件系统）。
/// 路径先按越狱根前缀解析（见 ODResolvedJailbreakPath），返回结果里同时给出
/// 调用方传入的 path 与实际落盘的 resolved_path。
@interface ODDaemonFileService : NSObject

+ (instancetype)sharedService;

/// 列出目录（不递归）。条目按 localizedStandardCompare 排序，每项含：
/// name、type(directory/file/symlink/fifo/socket/char_device/block_device/unknown)、
/// size、mode（如 "755"）、mtime（epoch 秒）、symlink_target（仅符号链接）。
/// 返回 @{path, resolved_path, entries}。
- (nullable NSDictionary<NSString *, id> *)listDirectoryAtPath:(NSString *)path
                                                          error:(NSString * _Nullable * _Nullable)error;

/// 读取文件。maxBytes<=0 用默认 512 KiB，硬上限 4 MiB（超出被夹到 4 MiB）。
/// 最多读 maxBytes+1 字节以检测截断。非 binary 且内容为合法 UTF-8 时 encoding=utf8，
/// 否则退回 base64。返回 @{path, resolved_path, size, encoding, content, truncated, hint}。
- (nullable NSDictionary<NSString *, id> *)readFileAtPath:(NSString *)path
                                                 maxBytes:(NSUInteger)maxBytes
                                                   binary:(BOOL)binary
                                                    error:(NSString * _Nullable * _Nullable)error;

/// 写入文件（原子替换）。encoding 为空/utf8 时按 UTF-8 编码；base64 时忽略空白后解码；
/// 其它取值报错。返回 @{path, resolved_path, bytes_written}。
- (nullable NSDictionary<NSString *, id> *)writeFileAtPath:(NSString *)path
                                                   content:(NSString *)content
                                                  encoding:(nullable NSString *)encoding
                                                     error:(NSString * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
