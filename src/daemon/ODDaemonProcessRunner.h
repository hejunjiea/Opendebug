#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 在独立子进程中执行可执行文件，有界收集输出。子进程的 stdin 固定为 /dev/null。
///
/// 返回字典（成功启动时非 nil；仅启动失败返回 nil 并写入 error）：
///   exit_code    NSNumber(int)    正常退出时为退出码；被信号终止或未正常退出为 -1
///   signal       NSNumber(int)    终止信号，0 表示没有
///   timed_out    NSNumber(BOOL)   超过 timeout 被终止
///   cancelled    NSNumber(BOOL)   取消检查返回 YES 后被终止
///   truncated    NSNumber(BOOL)   输出超过 maxOutputBytes 被截断（超出部分继续读走丢弃）
///   duration_ms  NSNumber(double) 从启动到回收子进程的墙钟毫秒数
///   output       NSString         stdout（mergeStderr=YES 时为 stdout+stderr 交错流）
///   stderr       NSString         stderr（mergeStderr=YES 时为空串）
///
/// 输出按 UTF-8 解码，失败时退回 Latin-1，不会因坏字节丢数据。
/// timeout <= 0 表示不设超时；maxOutputBytes == 0 表示不保留任何输出字节。
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable ODRunProcess(
    NSString *executable,
    NSArray<NSString *> *arguments,
    NSDictionary<NSString *, NSString *> * _Nullable environmentOverrides,
    BOOL mergeStderr,
    NSTimeInterval timeout,
    NSUInteger maxOutputBytes,
    BOOL (^ _Nullable cancelled)(void),
    NSString * _Nullable * _Nullable error);

/// 解析越狱根前缀：依次尝试 gJbroot+path（存在则用）、原 path（存在则用），
/// 否则返回前缀路径（无前缀时返回原 path）。不解析符号链接。
FOUNDATION_EXPORT NSString *ODResolvedJailbreakPath(NSString *path);

/// 面向子进程的越狱环境：PATH 由实际存在且已解析的 /usr/bin /bin /usr/sbin /sbin
/// 组成；若越狱 /usr/lib 存在且不同于 /usr/lib，则同时设置 DYLD_LIBRARY_PATH 与
/// DYLD_FALLBACK_LIBRARY_PATH。
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *ODJailbreakEnvironment(void);

NS_ASSUME_NONNULL_END
