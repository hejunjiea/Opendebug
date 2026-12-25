#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 日志服务：统一日志实时采集（经独立辅助进程 odebug-logreader）与崩溃报告扫描/读取。
@interface ODDaemonLogService : NSObject

/// 崩溃报告目录（逻辑路径，调用时再按越狱根解析）。默认：
/// /var/mobile/Library/Logs/CrashReporter、其 Retired 子目录、/Library/Logs/CrashReporter。
@property (nonatomic, copy) NSArray<NSString *> *crashDirectories;

/// 辅助进程路径；nil 时每次调用动态解析 /usr/bin/odebug-logreader。
@property (nonatomic, copy, nullable) NSString *logReaderPath;

/// 可选的进程执行器注入（测试用）。签名：返回与 ODRunProcess 相同结构的字典，
/// 启动失败返回 nil 并写 error。nil 时使用 ODRunProcess（合并 stderr，越狱环境）。
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> * _Nullable (^processRunner)(
    NSString *executable, NSArray<NSString *> *arguments, NSTimeInterval timeout,
    NSUInteger maxBytes, NSString * _Nullable * _Nullable error);

+ (instancetype)sharedService;

/// 采集 lastSeconds 秒的实时统一日志（不是历史日志）。
/// lastSeconds<=0→5，>60→60；maxLines<=0→500，>5000→5000。
/// 辅助进程输出 NDJSON：普通事件、{"_summary":true,"count":N,"truncated":bool}、
/// 或 {"_error":"..."}。返回 @{entries, count, capture_seconds, process, mode:"live_stream", truncated}。
- (nullable NSDictionary<NSString *, id> *)syslogWithProcess:(nullable NSString *)process
                                                       level:(nullable NSString *)level
                                                 lastSeconds:(NSInteger)lastSeconds
                                                    maxLines:(NSInteger)maxLines
                                                       error:(NSString * _Nullable * _Nullable)error;

/// 扫描崩溃目录（含 Retired）。仅 .ips/.crash 常规文件；bundleId 非空时要求文件名以其为前缀。
/// 同一 (st_dev, st_ino) 只计一次；按 mtime 降序；limit<=0→30。
/// 返回 @{reports, count, scanned_dirs, directory_status, total_matched, truncated, partial, file_errors}。
- (nullable NSDictionary<NSString *, id> *)crashLogsForBundleId:(nullable NSString *)bundleId
                                                           limit:(NSInteger)limit
                                                           error:(NSString * _Nullable * _Nullable)error;

/// 按列表返回的实际路径直接读取崩溃报告（UTF-8）。返回 @{path, content}。
- (nullable NSDictionary<NSString *, id> *)crashLogContentAtPath:(NSString *)path
                                                            error:(NSString * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
