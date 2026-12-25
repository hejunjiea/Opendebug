//
//  odebugd.m — ODebug 常驻调试服务（LaunchDaemon，root）
//
//  为什么需要它
//  ------------
//  安全模式的定义是「这个进程一个 tweak 都不注入」，所以跑在 SpringBoard 里的 ODebug
//  TCP 控制台（4321）在安全模式下**必然**消失 —— 没有 ODebug.dylib 就没有控制台。
//  frida 之所以在安全模式下还能用，是因为 frida-server 是 **LaunchDaemon**（root、非 tweak），
//  从进程外工作。odebugd 就是同样定位的服务：
//
//    · 保命通道：查/写/删安全模式标记、重启 SpringBoard、重启用户空间 —— 安全模式下照旧可用；
//    · root 基础调试：进程列表、文件读写、plist 读取、系统信息；
//    · 注入器（进阶）：把 ODebug.dylib 注入到指定进程，让 4321 控制台在安全模式里也回来。
//
//  协议与 SpringBoard 内控制台完全一致：连上后发 `AUTH <token> <命令>`，可连续多行。
//  默认端口 **4322**（4321 留给插件内控制台，两者可同时存在）。
//
//  安全模式下的标记路径（真机实测，勿改）
//  -------------------------------------
//    注入器检查 <jbroot>/basebin/.safe_mode（软链）并**跟随软链**；
//    ★ 真正决定生死的文件 = <jbroot>/var/mobile/.eksafemode
//    写真实 /var/mobile/.eksafemode 无效（两个不同的目录/inode）。
//

#import <Foundation/Foundation.h>
#import "ODLayoutRescue.h"
#import "ODRescueTransactions.h"
#import "ODDaemonInternal.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <dirent.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <ptrauth.h>
#include <errno.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <netinet/in.h>
#include <notify.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <unistd.h>

extern char **environ;

// iOS SDK 的 <mach/mach_vm.h> 是 #error unsupported，但 libsystem_kernel 照样导出这几个符号
// （越狱注入器的标准做法就是自己声明）。32/64 位通用，不依赖 vm_* 的旧接口。
extern kern_return_t mach_vm_allocate(vm_map_t target, mach_vm_address_t *address,
                                      mach_vm_size_t size, int flags);
extern kern_return_t mach_vm_deallocate(vm_map_t target, mach_vm_address_t address,
                                        mach_vm_size_t size);
extern kern_return_t mach_vm_protect(vm_map_t target, mach_vm_address_t address,
                                     mach_vm_size_t size, boolean_t set_max, vm_prot_t new_prot);
extern kern_return_t mach_vm_write(vm_map_t target, mach_vm_address_t address,
                                   vm_offset_t data, mach_msg_type_number_t dataCnt);
extern kern_return_t mach_vm_read_overwrite(vm_map_t target, mach_vm_address_t address,
                                            mach_vm_size_t size, mach_vm_address_t data,
                                            mach_vm_size_t *outsize);

NSString *gJbroot = nil;

/// 兜底注入用的插件路径。roothide 把 tweak 实际注入用的副本放在 <jbroot>/usr/lib/TweakInject/ODebug.dylib
/// （真机实测：用这个路径 !fd 能把镜像载进越狱进程、且目标存活），旧的 DynamicLibraries 路径留作后备。
NSString *odbgDefaultPluginPath(void) {
    NSString *inject = [gJbroot stringByAppendingString:@"/usr/lib/TweakInject/ODebug.dylib"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:inject]) return inject;
    return [gJbroot stringByAppendingString:@"/Library/MobileSubstrate/DynamicLibraries/ODebug.dylib"];
}
NSString *gLogPath = nil;
time_t gStartedAt = 0;
int gPort = 4322;
int gBindAny = 0;   // 1 = 绑 0.0.0.0（WLAN 直连模式，靠 token 鉴权），默认只绑回环
NSString *gVersion = @"1.0.203";
volatile int gAutoInject = 1;                            // 安全模式兜底：自动把 ODebug.dylib 注入 SpringBoard
pthread_mutex_t gInjLock = PTHREAD_MUTEX_INITIALIZER;    // 同一时刻只允许一个注入（客户端 vs 看门狗）
volatile time_t gExpectedSbRestart = 0;                  // odebugd 自己 respring 的时刻：看门狗据此不把「按预期重启」当崩溃循环

#pragma mark - 日志

void applog(NSString *fmt, ...) {
    // 临时日志格式化字符串在函数返回时随局部自动释放池释放。
    @autoreleasepool {
        va_list ap;
        va_start(ap, fmt);
        NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
        va_end(ap);
        NSString *line = [NSString stringWithFormat:@"%@ [%d] %@\n", [NSDate date], getpid(), body];
        if (gLogPath) {
            FILE *f = fopen(gLogPath.UTF8String, "a");
            if (f) { fputs(line.UTF8String, f); fclose(f); }
        }
        fputs(line.UTF8String, stderr);
    }
}

// ── 崩溃取证：daemon 曾经「无声无息」死掉（日志里没有任何痕迹），加信号/异常兜底把回溯写进日志 ──
void odbgCrashHandler(int sig) {
    void *bt[64];
    int n = backtrace(bt, 64);
    NSString *hdr = [NSString stringWithFormat:@"%@ [%d] 💥 收到信号 %d，回读 %d 帧回溯:\n", [NSDate date], getpid(), sig, n];
    FILE *f = gLogPath ? fopen(gLogPath.UTF8String, "a") : NULL;
    if (f) { fputs(hdr.UTF8String, f); fflush(f); backtrace_symbols_fd(bt, n, fileno(f)); fclose(f); }
    fputs(hdr.UTF8String, stderr); fflush(stderr);
    backtrace_symbols_fd(bt, n, 2);
    signal(sig, SIG_DFL);
    raise(sig);
}
void odbgUncaughtExceptionHandler(NSException *e) {
    NSString *msg = [NSString stringWithFormat:@"%@ [%d] 💥 未捕获异常 %@: %@\n%@\n", [NSDate date], getpid(),
                     e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
    FILE *f = gLogPath ? fopen(gLogPath.UTF8String, "a") : NULL;
    if (f) { fputs(msg.UTF8String, f); fclose(f); }
    fputs(msg.UTF8String, stderr);
}
void odbgInstallCrashHandlers(void) {
    // SIGTERM/SIGINT/SIGHUP/SIGSYS 默认行为也是直接死、不会留下任何痕迹 ⇒ 一并接进来（SIGKILL 接不了）
    signal(SIGTERM, odbgCrashHandler);
    signal(SIGINT,  odbgCrashHandler);
    signal(SIGHUP,  odbgCrashHandler);
    signal(SIGSYS,  odbgCrashHandler);
    int sigs[] = {SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP};
    for (unsigned i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) signal(sigs[i], odbgCrashHandler);
    NSSetUncaughtExceptionHandler(&odbgUncaughtExceptionHandler);
}

#pragma mark - 基础工具

NSString *jbrootFromPath(const char *path) {
    if (!path) return nil;
    NSString *p = @(path);
    NSRange r = [p rangeOfString:@"/.jbroot-"];
    if (r.location == NSNotFound) return nil;
    NSUInteger start = r.location;
    NSUInteger slash = [p rangeOfString:@"/" options:0
                                 range:NSMakeRange(start + 1, p.length - start - 1)].location;
    return slash == NSNotFound ? [p substringFromIndex:start] : [p substringToIndex:slash];
}

NSString *findJbroot(void) {
    // 1) 环境变量：roothide 给被 patch 的进程注入 CFFIXED_USER_HOME=<jbroot>/var/root
    for (const char **k = (const char *[]){"ODEBUG_JBROOT", "CFFIXED_USER_HOME", "HOME", NULL}; *k; k++) {
        const char *v = getenv(*k);
        NSString *j = jbrootFromPath(v);
        if (j) { fprintf(stderr, "odebugd: jbroot 来自 %s=%s\n", *k, v); return j; }
    }
    // 2) 自己的可执行文件路径：launchd 的 Program 已被 roothide 改写成绝对 jbroot 路径
    {
        char exe[PATH_MAX] = {0};
        uint32_t sz = sizeof(exe);
        if (_NSGetExecutablePath(exe, &sz) == 0) {
            NSString *j = jbrootFromPath(exe);
            if (j) { fprintf(stderr, "odebugd: jbroot 来自可执行路径 %s\n", exe); return j; }
        }
    }
    // 3) 扫目录（用 POSIX opendir，绕开 Foundation 可能的路径重映射）
    for (const char **base = (const char *[]){"/private/var/containers/Bundle/Application",
                                              "/var/containers/Bundle/Application", NULL}; *base; base++) {
        DIR *d = opendir(*base);
        if (!d) { fprintf(stderr, "odebugd: opendir(%s) 失败 errno=%d\n", *base, errno); continue; }
        struct dirent *e;
        while ((e = readdir(d))) {
            if (strncmp(e->d_name, ".jbroot-", 8) != 0) continue;
            NSString *j = [@(*base) stringByAppendingPathComponent:@(e->d_name)];
            closedir(d);
            fprintf(stderr, "odebugd: jbroot 来自目录扫描 %s\n", j.UTF8String);
            return j;
        }
        closedir(d);
        fprintf(stderr, "odebugd: %s 下没找到 .jbroot-*\n", *base);
    }
    return nil;
}

/// 注入器真正检查的标记文件（<jbroot>/var/mobile/.eksafemode）
NSString *markerPath(void) {
    return [gJbroot stringByAppendingString:@"/var/mobile/.eksafemode"];
}
/// 真实根路径下的同名文件：本机注入器**不看**它，仅用于展示与清理历史遗留
NSString *legacyMarkerPath(void) { return @"/var/mobile/.eksafemode"; }
/// postinst 建的软链（注入器检查它，并跟随到 markerPath()）
NSString *markerLinkPath(void) {
    return [gJbroot stringByAppendingString:@"/basebin/.safe_mode"];
}
NSString *earlyRescuePlistPath(void) {
    return [gJbroot stringByAppendingString:@"/basebin/LaunchDaemons/com.tanyou.odebug-rescue.plist"];
}
NSString *earlyRescueTemplatePath(void) {
    return [gJbroot stringByAppendingString:@"/usr/share/odebugd/com.tanyou.odebug-rescue.plist"];
}

/// A basebin update replaces basebin/LaunchDaemons as a directory. Keep a patched
/// copy under /usr/share and restore the early job for the next launchd start.
void restoreEarlyRescuePlist(void) {
    NSString *source = earlyRescueTemplatePath();
    NSString *target = earlyRescuePlistPath();
    NSData *sourceData = [NSData dataWithContentsOfFile:source options:0 error:NULL];
    if (!sourceData) {
        applog(@"[rescue] 模板不存在，无法检查 basebin rescue: %@", source);
        return;
    }
    NSData *targetData = [NSData dataWithContentsOfFile:target options:0 error:NULL];
    NSString *targetText = targetData ? [[NSString alloc] initWithData:targetData encoding:NSUTF8StringEncoding] : nil;
    if (targetText.length && ![targetText containsString:@"@JBROOT@"]) return;

    NSString *text = [[NSString alloc] initWithData:sourceData encoding:NSUTF8StringEncoding];
    if (!text.length) {
        applog(@"[rescue] 模板不是 UTF-8 plist: %@", source);
        return;
    }
    text = [text stringByReplacingOccurrencesOfString:@"@JBROOT@" withString:gJbroot];
    NSData *out = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSString *dir = [target stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSError *err = nil;
    if (![out writeToFile:target options:NSDataWritingAtomic error:&err]) {
        applog(@"[rescue] 恢复 basebin rescue 失败: %@", err.localizedDescription ?: @"unknown error");
        return;
    }
    chown(target.UTF8String, 0, 0);
    chmod(target.UTF8String, 0644);
    applog(@"[rescue] 已恢复 basebin 早期救援 plist；下次 launchd 启动生效");
}

/// roothide 的 dpkg maintainer 脚本运行在 jbroot 视图里，`/var/mobile` 会被映射到
/// `<jbroot>/var/mobile`。LaunchDaemon 运行在真实根视图里，因此由 root daemon 自己把
/// rescue helper 再写到真实的 `/var/mobile/Library/Logs/`。该目录稳定存在，且不依赖 jbroot 随机名。
void installStableRescueHelper(void) {
    NSString *source = [gJbroot stringByAppendingString:@"/usr/libexec/odebug_rescue_launcher"];
    NSString *target = @"/var/mobile/Library/Logs/odebug-rescue";
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:source options:0 error:&readError];
    if (!data) {
        applog(@"[rescue] 读取 helper 失败 %@: %@", source, readError.localizedDescription ?: @"unknown");
        return;
    }
    NSData *current = [NSData dataWithContentsOfFile:target options:0 error:NULL];
    if ([current isEqualToData:data]) {
        chmod(target.UTF8String, 0755);
        return;
    }
    NSError *writeError = nil;
    if (![data writeToFile:target options:NSDataWritingAtomic error:&writeError]) {
        applog(@"[rescue] 写入稳定 helper 失败 %@: %@", target, writeError.localizedDescription ?: @"unknown");
        return;
    }
    chmod(target.UTF8String, 0755);
    applog(@"[rescue] 稳定 helper 已更新: %@ (%lu bytes)", target, (unsigned long)data.length);
}

NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *stringFromFile(NSString *path, NSUInteger cap) {
    // 只读取调用者需要的文件前缀。旧实现先把整个日志映射进 NSData 再截断，
    // 日志增长后会让 odebugd 超过 Jetsam 的单进程上限；这里保证内存随 cap 封顶。
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    NSData *d = nil;
    @try {
        d = [handle readDataOfLength:cap] ?: [NSData data];
    } @catch (NSException *exception) {
        return nil;
    } @finally {
        [handle closeFile];
    }
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
    return s;
}

// Read only the requested suffix. The daemon log grows continuously, so
// reading its first cap bytes eventually misses every recent diagnostic line.
NSString *tailFileFromEnd(NSString *path, NSUInteger cap) {
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    NSError *error = nil;
    NSData *data = nil;
    @try {
        unsigned long long size = [handle seekToEndOfFile];
        unsigned long long offset = size > cap ? size - cap : 0;
        [handle seekToFileOffset:offset];
        data = [handle readDataToEndOfFileAndReturnError:&error];
    } @catch (NSException *exception) {
        error = [NSError errorWithDomain:@"ODebug"
                                    code:1
                                userInfo:@{NSLocalizedDescriptionKey:
                                    exception.reason ?: exception.name}];
    } @finally {
        [handle closeFile];
    }
    if (!data) return nil;
    NSString *text = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
    if (!text) {
        text = [[NSString alloc] initWithData:data
                                      encoding:NSISOLatin1StringEncoding];
    }
    return text;
}

NSString *describePath(NSString *path) {
    struct stat st;
    if (lstat(path.UTF8String, &st) != 0) {
        return [NSString stringWithFormat:@"%@  (不存在, errno=%d)", path, errno];
    }
    char mode[16];
    snprintf(mode, sizeof(mode), "%s", (S_ISLNK(st.st_mode) ? "link" :
                                        S_ISDIR(st.st_mode) ? "dir" : "file"));
    NSString *extra = @"";
    if (S_ISLNK(st.st_mode)) {
        char buf[1024] = {0};
        ssize_t n = readlink(path.UTF8String, buf, sizeof(buf) - 1);
        if (n > 0) extra = [NSString stringWithFormat:@" -> %s", buf];
    }
    return [NSString stringWithFormat:@"%@  [%s %o %lldB %d:%d]%@",
            path, mode, st.st_mode & 07777, (long long)st.st_size, st.st_uid, st.st_gid, extra];
}

pid_t pidOfName(const char *name) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return 0;
    struct kinfo_proc *procs = malloc(len);
    if (!procs) return 0;
    if (sysctl(mib, 4, procs, &len, NULL, 0) != 0) { free(procs); return 0; }
    pid_t found = 0;
    size_t n = len / sizeof(struct kinfo_proc);
    for (size_t i = 0; i < n; i++) {
        if (strcmp(procs[i].kp_proc.p_comm, name) == 0) { found = procs[i].kp_proc.p_pid; break; }
    }
    free(procs);
    return found;
}

NSString *allProcs(NSString *filter) {
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0) return @"sysctl 失败";
    struct kinfo_proc *procs = malloc(len);
    if (!procs) return @"malloc 失败";
    if (sysctl(mib, 4, procs, &len, NULL, 0) != 0) { free(procs); return @"sysctl 失败"; }
    NSMutableString *out = [NSMutableString string];
    size_t n = len / sizeof(struct kinfo_proc);
    int shown = 0;
    for (size_t i = 0; i < n; i++) {
        NSString *comm = @(procs[i].kp_proc.p_comm);
        NSString *line = [NSString stringWithFormat:@"%-6d 用户ID=%-5d %@\n",
                          procs[i].kp_proc.p_pid, procs[i].kp_eproc.e_ucred.cr_uid, comm];
        if (filter.length && ![comm.lowercaseString containsString:filter.lowercaseString]) continue;
        [out appendString:line];
        shown++;
        if (shown >= 400) { [out appendString:@"… (截断)\n"]; break; }
    }
    free(procs);
    [out appendFormat:@"共 %d 条\n", shown];
    return out;
}

NSString *listDir(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *err = nil;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:path error:&err];
    if (!entries) return [NSString stringWithFormat:@"读取失败: %@", err.localizedDescription ?: @"unknown"];
    entries = [entries sortedArrayUsingSelector:@selector(compare:)];
    NSMutableString *out = [NSMutableString string];
    for (NSString *e in entries) {
        [out appendFormat:@"%@\n", describePath([path stringByAppendingPathComponent:e])];
    }
    [out appendFormat:@"共 %lu 项\n", (unsigned long)entries.count];
    return out;
}

#pragma mark - SpringBoard 布局缓存救援

/// 只执行用户空间重启。布局救援模块负责“先全部改名并校验成功”，
/// 这个函数只在 ODLayoutClean 成功移动全部目标后被调用。
int spawnUserspaceReboot(NSString **detail) {
    NSArray<NSString *> *candidates = @[
        [gJbroot stringByAppendingString:@"/basebin/launchctl"],
        [gJbroot stringByAppendingString:@"/usr/bin/launchctl"],
        @"/var/jb/bin/launchctl",
        @"/bin/launchctl",
        @"/usr/bin/launchctl",
    ];
    NSString *launchctl = nil;
    for (NSString *candidate in candidates) {
        if (candidate.length && access(candidate.UTF8String, X_OK) == 0) {
            launchctl = candidate;
            break;
        }
    }
    if (!launchctl) {
        if (detail) *detail = @"❌ 找不到可执行的 launchctl；布局备份已保留，未重启用户空间";
        return ENOENT;
    }

    const char *argv[] = {launchctl.UTF8String, "reboot", "userspace", NULL};
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, NULL, (char *const *)argv, environ);
    if (detail) {
        *detail = [NSString stringWithFormat:@"%@ %@ 重启用户空间（返回码=%d，进程ID=%d）",
                   rc == 0 ? @"已启动" : @"启动失败", launchctl, rc, pid];
    }
    return rc;
}

NSString *layoutCacheTimestamp(void) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [formatter stringFromDate:[NSDate date]];
}

NSString *bootSessionIdentifier(void) {
    size_t size = 0;
    if (sysctlbyname("kern.bootsessionuuid", NULL, &size, NULL, 0) != 0 ||
        size < 2 || size > 256) {
        return @"不可用";
    }
    char value[257] = {0};
    if (sysctlbyname("kern.bootsessionuuid", value, &size, NULL, 0) != 0) {
        return @"不可用";
    }
    value[MIN(size, sizeof(value) - 1)] = '\0';
    return [NSString stringWithUTF8String:value] ?: @"不可用";
}

NSString *layoutFileTypeLabel(NSString *type) {
    if ([type isEqualToString:NSFileTypeRegular]) return @"普通文件";
    if ([type isEqualToString:NSFileTypeSymbolicLink]) return @"符号链接";
    if ([type isEqualToString:NSFileTypeDirectory]) return @"目录";
    return type ?: @"未知";
}

BOOL safeModeMarkersAbsent(void) {
    return access(markerPath().UTF8String, F_OK) != 0 &&
           access(legacyMarkerPath().UTF8String, F_OK) != 0;
}

NSString *cmdUserspaceReboot(NSString *arg) {
    NSString *a = trim(arg).lowercaseString;
    if (![a isEqualToString:@"confirm"]) {
        return @"⚠️ 用户空间重启会结束所有 App 和用户级进程，但不会重启整机。\n"
               @"确认执行请发送: !ureboot confirm\n";
    }
    NSString *before = bootSessionIdentifier();
    NSString *detail = nil;
    int rc = spawnUserspaceReboot(&detail);
    if (rc != 0) {
        return [NSString stringWithFormat:
            @"❌ 用户空间重启启动失败（返回码=%d）\n%@\nBootSessionID: %@\n",
            rc, detail ?: @"launchctl 未返回详细信息", before];
    }
    return [NSString stringWithFormat:
        @"✅ 已请求重启用户空间\n%@\n"
        @"重启前 BootSessionID: %@\n"
        @"约 20-30 秒后重新连接；BootSessionID 应保持不变，改变则表示发生了整机重启。\n",
        detail, before];
}

NSString *cmdLayout(NSString *arg) {
    NSString *action = trim(arg).lowercaseString;
    if (action.length == 0) action = @"status";
    if (![action isEqualToString:@"status"] && ![action isEqualToString:@"clean"]) {
        return @"用法: !layout status | !layout clean\n"
               @"clean 只把已知布局缓存同目录改名为 .rescue-backup-时间戳，逐项校验成功后才重启用户空间。\n";
    }

    NSArray<NSString *> *directories = ODLayoutCacheDirectories(gJbroot);
    NSArray<NSString *> *names = ODLayoutCacheFileNames();
    if ([action isEqualToString:@"status"]) {
        NSDictionary *result = ODLayoutStatus(directories, names);
        NSMutableString *out = [NSMutableString stringWithString:@"===== SpringBoard 布局缓存 =====\n"];
        [out appendFormat:@"BootSessionID: %@\n", bootSessionIdentifier()];
        for (NSDictionary *entry in result[@"entries"]) {
            [out appendFormat:@"%@  [%@ %lluB]\n", entry[@"path"],
                layoutFileTypeLabel(entry[@"type"]),
                [entry[@"size"] unsignedLongLongValue]];
        }
        for (NSString *error in result[@"errors"]) [out appendFormat:@"❌ %@\n", error];
        if ([result[@"entries"] count] == 0) {
            [out appendString:@"未找到已知布局缓存文件\n"];
        }
        [out appendString:@"清理: !layout clean（同目录时间戳备份 + 重启用户空间）\n"];
        return out;
    }

    NSDictionary *result = ODLayoutClean(directories, names, layoutCacheTimestamp(), spawnUserspaceReboot);
    NSMutableString *out = [NSMutableString stringWithString:@"===== SpringBoard 布局缓存可逆清理 =====\n"];
    NSString *bootSessionID = bootSessionIdentifier();
    [out appendFormat:@"BootSessionID(清理前): %@\n", bootSessionID];
    for (NSDictionary *move in result[@"moves"]) {
        [out appendFormat:@"✅ %@ → %@\n", move[@"source"], move[@"backup"]];
        applog(@"[layout] moved %@ to %@", move[@"source"], move[@"backup"]);
    }
    for (NSString *error in result[@"errors"]) [out appendFormat:@"❌ %@\n", error];
    for (NSString *error in result[@"rollbackErrors"]) [out appendFormat:@"⚠️ %@\n", error];

    if ([result[@"noFiles"] boolValue]) {
        [out appendString:@"未找到可清理的 SpringBoard 布局缓存；未重启用户空间。\n"];
        return out;
    }
    if ([result[@"errors"] count]) {
        if ([result[@"rolledBack"] boolValue]) {
            [out appendString:@"移动/校验失败；已回滚本次已移动文件，未重启用户空间。\n"];
        } else {
            [out appendString:@"移动/校验失败；未重启用户空间。请按上面的备份路径人工核对。\n"];
        }
        return out;
    }
    if (![result[@"rebootAttempted"] boolValue]) {
        [out appendString:@"未执行用户空间重启。\n"];
        return out;
    }

    int rc = [result[@"rebootRC"] intValue];
    [out appendFormat:@"%@\n", result[@"rebootDetail"] ?: @"launchctl reboot userspace"];
    if (rc == 0) {
        [out appendFormat:
            @"约 20-30 秒后设备回来；备份保留，可随时改名恢复。\n"
            @"用户空间重启用后，!sys 里的 BootSessionID 应仍为 %@；若发生变化说明发生了整机重启。\n",
            bootSessionID];
    } else {
        [out appendString:@"重启用户空间失败；布局缓存备份仍然保留。\n"];
    }
    return out;
}

#pragma mark - 安全模式

NSString *markerStatusLine(NSString *path, NSString *label) {
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path];
    NSString *content = exists ? stringFromFile(path, 300) : nil;
    return [NSString stringWithFormat:@"%@: %@%@\n", label,
            exists ? @"存在 ⇒ 安全模式(新进程不注入 tweak)" : @"不存在 ⇒ 正常注入",
            content.length ? [NSString stringWithFormat:@"\n    内容: %@", content] : @""];
}

BOOL writeMarker(NSString *tag, NSString **err) {
    NSString *path = markerPath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *body = [NSString stringWithFormat:
        @"[%@] odebugd 安全模式标记 (%@)\n"
        @"删除本文件（或用 odebug.sh 的 m → off / odebugd 的 !safe off）再 respring 即可退出安全模式。\n",
        [NSDate date], tag];
    NSError *e = nil;
    if (![body writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&e]) {
        if (err) *err = [NSString stringWithFormat:@"写入失败: %@ (%@)", e.localizedDescription, path];
        return NO;
    }
    return YES;
}

NSString *cmdSafe(NSString *arg) {
    NSString *a = trim(arg).lowercaseString;
    if (a.length == 0 || [a isEqualToString:@"status"]) {
        pid_t sb = pidOfName("SpringBoard");
        BOOL linkDangling = (access(markerPath().UTF8String, F_OK) != 0);
        return [NSString stringWithFormat:
            @"===== ODebug 安全模式（odebugd，超级用户视角）=====\n"
            @"jbroot: %@\n"
            @"标记文件(★注入器真正检查): %@\n"
            @"%@"
            @"注入软链: %@%@\n"
            @"真实路径(注入器不看，仅清理): %@\n"
            @"SpringBoard 进程ID: %d\n"
            @"odebugd: 进程ID %d，用户ID %d，端口 %d\n"
            @"说明: 本服务是系统守护进程 ⇒ 安全模式下照旧应答；插件内控制台(4321)则不可用。\n"
            @"命令: !safe on | on all | off | off all | respring | status\n",
            gJbroot, markerPath(),
            markerStatusLine(markerPath(), @"  当前"),
            markerLinkPath(), linkDangling ? @"  (悬空 ⇒ 等于没标记)" : @"  (指向标记文件)",
            legacyMarkerPath(), sb, getpid(), getuid(), gPort];
    }
    if ([a isEqualToString:@"on"] || [a isEqualToString:@"enter"]) {
        NSString *err = nil;
        if (!writeMarker(@"!safe on", &err)) return [NSString stringWithFormat:@"❌ %@\n", err];
        pid_t sb = pidOfName("SpringBoard");
        NSString *killed = @"SpringBoard 未找到（标记已写入，进程重启后生效）";
        if (sb > 0) {
            killed = [NSString stringWithFormat:@"已强制结束 SpringBoard（进程ID %d）⇒ 新进程启动后进入安全模式", sb];
            gExpectedSbRestart = time(NULL);   // 我们自己杀 SB ⇒ 告诉看门狗这是按预期重启，不是崩溃循环
            kill(sb, SIGKILL);
        }
        return [NSString stringWithFormat:@"✅ 标记已写入 %@\n%@\n", markerPath(), killed];
    }
    if ([a isEqualToString:@"on all"] || [a isEqualToString:@"all"]) {
        NSString *err = nil;
        if (!writeMarker(@"!safe on all", &err)) return [NSString stringWithFormat:@"❌ %@\n", err];
        NSString *rebootDetail = nil;
        int rc = spawnUserspaceReboot(&rebootDetail);
        NSString *tail = rc == 0
            ? @"约 20-30 秒后设备回来（所有 App 被杀，标记保留 ⇒ 全用户空间干净）。"
            : @"用户空间重启启动失败；安全模式标记仍已写入。";
        return [NSString stringWithFormat:@"✅ 标记已写入 %@\n%@\n%@\n",
                markerPath(), rebootDetail, tail];
    }
    if ([a isEqualToString:@"off all"] || [a isEqualToString:@"exit all"]) {
        int r1 = unlink(markerPath().UTF8String);
        int r2 = unlink(legacyMarkerPath().UTF8String);
        if (!safeModeMarkersAbsent()) {
            return [NSString stringWithFormat:
                @"❌ 安全模式标记删除失败，未重启用户空间。\n"
                @"主标记删除返回码=%d，旧路径删除返回码=%d。\n",
                r1, r2];
        }
        NSString *detail = nil;
        int rc = spawnUserspaceReboot(&detail);
        if (rc != 0) {
            return [NSString stringWithFormat:
                @"✅ 安全模式标记已删除\n"
                @"❌ 用户空间重启启动失败（返回码=%d）\n%@\n",
                rc, detail ?: @"launchctl 未返回详细信息"];
        }
        return [NSString stringWithFormat:
            @"✅ 安全模式标记已删除（主标记返回码=%d，旧路径返回码=%d）\n"
            @"%@\n"
            @"约 20-30 秒后重新连接；App 与用户级进程会全部重新启动，整机未重启。\n",
            r1, r2, detail];
    }
    if ([a isEqualToString:@"off"] || [a isEqualToString:@"exit"]) {
        int r1 = unlink(markerPath().UTF8String);
        int r2 = unlink(legacyMarkerPath().UTF8String);
        pid_t sb = pidOfName("SpringBoard");
        NSString *killed = @"SpringBoard 未找到";
        if (sb > 0) {
            killed = [NSString stringWithFormat:@"已强制结束 SpringBoard（进程ID %d）", sb];
            gExpectedSbRestart = time(NULL);   // 同上：主动 respring 不计入崩溃循环
            kill(sb, SIGKILL);
        }
        return [NSString stringWithFormat:
            @"✅ 已先删除标记（jbroot 路径返回码=%d，真实路径返回码=%d），再重启 SpringBoard（规则 25 的顺序）\n%@\n",
            r1, r2, killed];
    }
    if ([a isEqualToString:@"respring"]) {
        pid_t sb = pidOfName("SpringBoard");
        if (sb <= 0) return @"SpringBoard 未找到\n";
        gExpectedSbRestart = time(NULL);       // 同上：主动 respring 不计入崩溃循环
        kill(sb, SIGKILL);
        return [NSString stringWithFormat:@"已强制结束 SpringBoard（进程ID %d），安全模式标记未修改\n", sb];
    }
    return [NSString stringWithFormat:@"未知命令: !safe %@（可用 on / on all / off / off all / respring / status）\n", arg];
}

#pragma mark - 注入器可行性探针（task_for_pid / 远程 VM / 远程线程）

NSString *cmdTaskProbe(NSString *arg) {
    pid_t pid = (pid_t)strtol(trim(arg).UTF8String, NULL, 10);
    if (pid <= 0) return @"用法: !tp <pid>\n";
    NSMutableString *out = [NSMutableString string];
    task_t task = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), pid, &task);
    [out appendFormat:@"task_for_pid(%d) => %s(%d)\n", pid, mach_error_string(kr), kr];
    if (kr != KERN_SUCCESS) {
        [out appendString:@"⇒ 当前二进制没有 task_for_pid 权限（需要 platform-application / task_for_pid-allow 等 entitlement）\n"];
        return out;
    }
    mach_vm_address_t addr = 0;
    kr = mach_vm_allocate(task, &addr, 0x4000, VM_FLAGS_ANYWHERE);
    [out appendFormat:@"mach_vm_allocate(0x4000) => %s(%d) addr=0x%llx\n", mach_error_string(kr), kr, addr];
    if (kr == KERN_SUCCESS) {
        kern_return_t kr2 = mach_vm_protect(task, addr, 0x4000, FALSE,
                                            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
        [out appendFormat:@"mach_vm_protect(RWX) => %s(%d)  ⟵ 注入 shellcode 的前提\n",
                          mach_error_string(kr2), kr2];
        char probe[] = "odebugd-probe";
        mach_vm_size_t wrote = 0;
        kern_return_t kr3 = mach_vm_write(task, addr, (vm_offset_t)probe, sizeof(probe));
        [out appendFormat:@"mach_vm_write => %s(%d)\n", mach_error_string(kr3), kr3];
        (void)wrote;
        mach_vm_deallocate(task, addr, 0x4000);
    }
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t nthreads = 0;
    kr = task_threads(task, &threads, &nthreads);
    [out appendFormat:@"task_threads => %s(%d), 线程数=%u\n", mach_error_string(kr), kr, nthreads];
    if (kr == KERN_SUCCESS && threads) {
        for (mach_msg_type_number_t i = 0; i < nthreads; i++) mach_port_deallocate(mach_task_self(), threads[i]);
        vm_deallocate(mach_task_self(), (vm_address_t)threads, sizeof(thread_t) * nthreads);
    }
    mach_port_deallocate(mach_task_self(), task);
    return out;
}

