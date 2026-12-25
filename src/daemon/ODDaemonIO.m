#import "ODDaemonInternal.h"
#import "ODLogExport.h"
#pragma mark - 命令分发

/// 在设备上运行一条命令并捕获输出（WLAN 自给自足：!dpkg 等用）
NSString *odbgRunCapture(NSString *exe, NSArray<NSString *> *args, int timeoutSec) {
    int outfd[2];
    if (pipe(outfd) != 0) return @"❌ pipe 失败\n";
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, outfd[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&fa, outfd[1], STDERR_FILENO);
    int maxfd = getdtablesize();
    if (maxfd > 512) maxfd = 512;
    for (int i = 3; i < maxfd; i++)
        if (fcntl(i, F_GETFD) != -1 && i != outfd[0] && i != outfd[1]) posix_spawn_file_actions_addclose(&fa, i);
    const char **argv = calloc(args.count + 2, sizeof(char *));
    argv[0] = exe.UTF8String;
    for (NSUInteger i = 0; i < args.count; i++) argv[i + 1] = args[i].UTF8String;
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID);
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], &fa, &attr, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    free(argv);
    close(outfd[1]);
    if (rc != 0) {
        close(outfd[0]);
        return [NSString stringWithFormat:
            @"❌ posix_spawn(%@) rc=%d error=%d\n", exe, rc, rc];
    }
    NSMutableData *buf = [NSMutableData data];
    fcntl(outfd[0], F_SETFL, O_NONBLOCK);
    time_t deadline = time(NULL) + timeoutSec;
    while (time(NULL) < deadline) {
        char tmp[4096];
        ssize_t n = read(outfd[0], tmp, sizeof(tmp));
        if (n > 0) {
            [buf appendBytes:tmp length:(NSUInteger)n];
            if (buf.length > 400 * 1024) break;
            continue;
        }
        int st = 0; pid_t w = waitpid(pid, &st, WNOHANG);
        if (w == pid) {   // 收尾：再吸一口剩余输出
            while ((n = read(outfd[0], tmp, sizeof(tmp))) > 0) [buf appendBytes:tmp length:(NSUInteger)n];
            close(outfd[0]);
            NSString *s = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
            if (!s) s = [[NSString alloc] initWithData:buf encoding:NSISOLatin1StringEncoding];
            if (s.length > 20000) s = [[s substringToIndex:20000] stringByAppendingString:@"\n…(截断)"];
            if (WIFSIGNALED(st)) {
                return [NSString stringWithFormat:@"❌ 子进程被信号 %d 终止\n%@", WTERMSIG(st), s];
            }
            if (!WIFEXITED(st)) return @"❌ 子进程退出状态无法确认\n";
            return [NSString stringWithFormat:@"退出码=%d\n%@", WEXITSTATUS(st), s];
        }
        usleep(80 * 1000);
    }
    kill(pid, SIGKILL);
    waitpid(pid, NULL, 0);
    close(outfd[0]);
    NSString *s = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
    if (!s) s = [[NSString alloc] initWithData:buf encoding:NSISOLatin1StringEncoding];
    return [NSString stringWithFormat:@"⏱ 超时(%d 秒)已杀，已有输出：\n%@", timeoutSec, s];
}

/// !run <路径> [参数...] —— 前台执行并捕获 stdout/stderr/退出码
NSString *cmdRunCapture(NSString *arg) {
    NSArray<NSString *> *parts = [[trim(arg) componentsSeparatedByString:@" "]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (parts.count == 0) {
        return @"用法: !run <路径> [参数...] 或 !run --timeout <秒> <路径> [参数...]\n";
    }
    int timeoutSec = 20;
    NSUInteger first = 0;
    if (parts.count >= 3 && [parts[0] isEqualToString:@"--timeout"]) {
        timeoutSec = atoi(parts[1].UTF8String);
        if (timeoutSec < 1) timeoutSec = 1;
        if (timeoutSec > 120) timeoutSec = 120;
        first = 2;
    }
    if (first >= parts.count) {
        return @"用法: !run <路径> [参数...] 或 !run --timeout <秒> <路径> [参数...]\n";
    }
    NSString *exe = parts[first];
    NSArray<NSString *> *arguments = first + 1 < parts.count
        ? [parts subarrayWithRange:NSMakeRange(first + 1, parts.count - first - 1)]
        : @[];
    return odbgRunCapture(exe, arguments, timeoutSec);
}

/// !notify <name> —— 发送一次 Darwin 通知。
/// 只发送普通通知名，不拼接 shell、不执行命令；用于可靠触发插件测试入口。
NSString *cmdNotify(NSString *arg) {
    NSString *name = trim(arg);
    if (!name.length) return @"用法: !notify <Darwin通知名>\n";
    if (name.length > 255) return @"❌ Darwin 通知名超过 255 字节\n";
    NSCharacterSet *forbidden = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if ([name rangeOfCharacterFromSet:forbidden].location != NSNotFound)
        return @"❌ Darwin 通知名不能包含空白或换行\n";
    uint32_t status = notify_post(name.UTF8String);
    applog(@"[notify] %@ status=%u", name, status);
    return status == NOTIFY_STATUS_OK
        ? [NSString stringWithFormat:@"✅ Darwin 通知已发送: %@\n", name]
        : [NSString stringWithFormat:@"❌ Darwin 通知失败: %@ status=%u\n", name, status];
}

/// !putb <路径> <base64> —— 追加写一段二进制（WLAN 上传文件用，配 !pute 收尾）
NSString *cmdPutBegin(NSString *arg) {
    NSRange sp = [arg rangeOfString:@" "];
    if (sp.location == NSNotFound) return @"用法: !putb <路径> <base64 段>\n";
    NSString *path = trim([arg substringToIndex:sp.location]);
    NSString *b64 = trim([arg substringFromIndex:sp.location + 1]);
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d) return @"❌ base64 解不开\n";
    FILE *f = fopen(path.UTF8String, "ab");
    if (!f) return [NSString stringWithFormat:@"❌ 打不开 %@（errno=%d，目录不存在或没权限）\n", path, errno];
    size_t w = d.length ? fwrite(d.bytes, 1, d.length, f) : 0;
    fclose(f);
    NSDictionary *at = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    unsigned long long sz = [at fileSize];
    return [NSString stringWithFormat:@"已追加 %zu 字节，累计 %llu 字节\n", w, sz];
}

/// !pute <路径> —— 上传收尾（chmod + 报大小）
NSString *cmdPutEnd(NSString *arg) {
    NSString *path = trim(arg);
    if (!path.length) return @"用法: !pute <路径>\n";
    NSDictionary *at = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (!at) return @"❌ 文件不存在\n";
    chmod(path.UTF8String, 0755);
    return [NSString stringWithFormat:@"✅ %@ 就绪，%llu 字节（0755）\n", path, [at fileSize]];
}

/// !get <路径> [最大字节] —— 只读读取普通文件并返回 base64（默认 1MiB，上限 4MiB）。
/// 先看文件大小再限量读取，避免大文件整块进内存触发 odebugd 的 Jetsam 限制。
NSString *cmdGetBase64(NSString *arg) {
    NSArray<NSString *> *parts = [trim(arg) componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet whitespaceCharacterSet]];
    parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (parts.count < 1 || parts.count > 2) {
        return @"用法: !get <路径> [最大字节]（默认 1048576，上限 4194304）\n";
    }
    NSString *path = parts[0];
    unsigned long long limit = 1024 * 1024;
    if (parts.count == 2) {
        char *end = NULL;
        errno = 0;
        unsigned long long requested = strtoull(parts[1].UTF8String, &end, 10);
        if (errno || !end || *end || requested < 1 || requested > 4 * 1024 * 1024) {
            return @"❌ 最大字节必须是 1..4194304 的十进制整数\n";
        }
        limit = requested;
    }
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) {
        return [NSString stringWithFormat:@"❌ 打不开 %@ (errno=%d)\n", path, errno];
    }
    if (!S_ISREG(st.st_mode)) {
        return [NSString stringWithFormat:@"❌ 不是普通文件: %@\n", path];
    }
    if ((unsigned long long)st.st_size > limit) {
        return [NSString stringWithFormat:
                @"❌ 文件 %llu 字节超过上限 %llu；可显式传更大的 [最大字节]（上限 4194304）\n",
                (unsigned long long)st.st_size, limit];
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return [NSString stringWithFormat:@"❌ 打不开 %@ (errno=%d)\n", path, errno];
    NSData *data = nil;
    @try {
        data = [handle readDataOfLength:(NSUInteger)limit + 1];
    } @catch (NSException *exception) {
        data = nil;
    } @finally {
        [handle closeFile];
    }
    if (!data) return [NSString stringWithFormat:@"❌ 读取失败: %@\n", path];
    if ((unsigned long long)data.length > limit) {
        return [NSString stringWithFormat:@"❌ 文件在读取期间超过上限 %llu 字节\n", limit];
    }
    NSString *base64 = [data base64EncodedStringWithOptions:NSDataBase64Encoding64CharacterLineLength];
    return [NSString stringWithFormat:
            @"OK: file=%@ bytes=%lu\n-----BEGIN BASE64-----\n%@\n-----END BASE64-----\n",
            path, (unsigned long)data.length, base64];
}

/// !dpkg <deb路径> —— 用 jbroot 里的 dpkg 装包（装完 !restart 换新 daemon）
NSString *cmdDpkgInstall(NSString *arg) {
    NSString *deb = trim(arg);
    if (!deb.length) return @"用法: !dpkg <deb 路径>（先用 !putb/!pute 传上来）\n";
    NSString *dpkg = [gJbroot stringByAppendingString:@"/usr/bin/dpkg"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:dpkg]) dpkg = @"/usr/bin/dpkg";
    return odbgRunCapture(dpkg, @[ @"-i", deb ], 120);
}

/// !restart —— 自杀让 launchd 拉起新进程（升级 odebugd 后用）
NSString *cmdRestart(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        applog(@"收到 !restart ⇒ SIGTERM 自杀，launchd 会拉起新进程");
        kill(getpid(), SIGTERM);
    });
    return @"0.4 秒后自杀重启（KeepAlive 会拉起），稍等 2 秒再重连\n";
}

NSString *helpText(void) {
    return [NSString stringWithFormat:
        @"ODebug 常驻调试服务 odebugd %@（进程ID %d）\n"
        @"  —— 系统守护进程，安全模式下照旧运行（插件内控制台 4321 在安全模式下不可用）\n"
        @"安全模式:\n"
        @"  !safe status        查看标记/软链/SpringBoard\n"
        @"  !safe on            写标记 + SIGKILL SpringBoard（只有 SpringBoard 干净）\n"
        @"  !safe on all        写标记 + 重启用户空间（全部进程干净，约 20-30 秒）\n"
        @"  !safe off           先删标记、再强制结束 SpringBoard（退出安全模式）\n"
        @"  !safe off all       先删标记，确认删除成功后重启用户空间\n"
        @"  !safe respring      只重启 SpringBoard（不动标记）\n"
        @"用户空间:\n"
        @"  !ureboot confirm    重启用户空间（不修改安全模式标记，不重启整机）\n"
        @"SpringBoard 布局救援:\n"
        @"  !layout status      定位真实 RecentAppLayouts 等缓存\n"
        @"  !layout clean       时间戳可逆改名后重启用户空间（不删除）\n"
        @"调试:\n"
        @"  !ps [过滤]          进程列表（pid/uid/名字）\n"
        @"  !ls <路径>          列目录（含属主/权限/大小/软链目标）\n"
        @"  !cat <路径>         读文件（最多 512KB）\n"
        @"  !get <路径> [字节]  读普通文件并返回 base64（默认1MiB，上限4MiB）\n"
        @"  !plist read <路径>  读 plist\n"
        @"注入（安全模式下把 ODebug 塞回进程）:\n"
        @"  !auto status|on|off|run  自动注入（安全模式期间暂停）\n"
        @"  !inject springboard 注入 ODebug.dylib 到 SpringBoard（自动先补 libellekit）\n"
        @"  !inject <pid>       注入到指定 pid\n"
        @"  !exec <pid>         远端 shellcode 执行探针（只写一个 flag，不加载任何库）\n"
        @"  !fd <pid|springboard> <dylib>  frida 式注入（新线程 + R+X 代码页），不会退回劫持法\n"
        @"  !dld <pid|springboard> <dylib> 新线程直接把 PC 设成目标的 dlopen（不写代码页），不回退\n"
        @"  !call <pid|springboard> <镜像> <符号> [x0|str:文本] [x1]  新线程直调目标符号（诊断用）\n"
        @"  !rx <pid|springboard> [self|target|payload|addimm|fdbug]  代码页取指试验（canary 自旋，判能不能执行匿名/remap 页）\n"
        @"  !pth <pid|springboard> <dylib>  裸线程借目标的 pthread_create 让正规 pthread 去 dlopen（不写代码页）\n"
        @"  !win <pid|springboard> [秒]  只读采样：目标有没有「用户态运行窗口」（注入的前提）\n"
        @"  !hj <pid> write [文本]  劫持目标线程调 write(1,文本,n)，验证「劫持能不能生效」\n"
        @"  !hj <pid> open <路径>   劫持目标线程调 dlopen(路径,3)，验证「能不能把库装进去」\n"
        @"  !imgs <pid> [过滤]  列目标进程已加载的镜像（找依赖库用）\n"
        @"  !re module <进程ID|springboard> [过滤]  复刻取证：跨进程模块路径和加载地址\n"
        @"  !rescue diagnose    救机诊断/崩溃相关性 JSON\n"
        @"  !rescue plan <layout|quarantine|rollback|safe>  创建一次性救援计划\n"
        @"  !rescue apply <id>  执行计划并重启用户空间\n"
        @"  !replica status|begin|finish|quarantine|rollback  复刻安装快照与回滚\n"
        @"  !tp <pid>           task_for_pid / 远程 VM / 远程线程可行性探针\n"
        @"  !spawn <路径> [参数] 起一个一次性进程（注入试验靶子）\n"
        @"  !run <路径> [参数] 前台执行并捕获 stdout/stderr/退出码（默认20秒）\n"
        @"  !run --timeout <秒> <路径> [参数] 自定义捕获超时\n"
        @"  !notify <name>      发送一次 Darwin 通知（用于插件安全测试入口）\n"
        @"  !putb <路径> <b64> WLAN 上传：追加一段 base64（配 !pute）\n"
        @"  !pute <路径>        WLAN 上传收尾（chmod 0755 + 报大小）\n"
        @"  !dpkg <deb路径>     用 jbroot 的 dpkg 装包（装完 !restart 生效）\n"
        @"  !restart            结束自身并重启 odebugd（由 launchd 自动拉起）\n"
        @"  !sys                系统与服务信息\n"
        @"  !net                网络状态：绑定模式 + 手机各网卡 IP（WLAN 直连用）\n"
        @"  !vclog [秒]        读系统日志里的 VCDump（WLAN 下看目标 App 视图树，默认 20 秒）\n"
        @"  !log [n]            看 odebugd 自己的日志（默认 40 行）\n"
        @"  !log export         导出末尾日志（每个文件最多 512KiB）\n"
        @"  !log clear          清空 odebugd 自己管理的三个日志文件\n"
        @"  !exit               断开本连接\n", gVersion, getpid()];
}

/// 视图树回传环形缓冲：App 侧 ODebug.dylib 连 4322 发 "VCDUMP <文本>"，!vclog 读这里
/// （iOS 17 无 /usr/bin/log，os_log 无法命令行读；idevicesyslog 又依赖 USB）
pthread_mutex_t gVcLock = PTHREAD_MUTEX_INITIALIZER;
NSMutableString *gVcDump = nil;
void odbgVcDumpAppend(NSString *s) {
    pthread_mutex_lock(&gVcLock);
    if (!gVcDump) gVcDump = [NSMutableString string];
    [gVcDump appendFormat:@"\n--- %@ ---\n%@\n",
        [NSDateFormatter localizedStringFromDate:[NSDate date]
                                      dateStyle:NSDateFormatterShortStyle
                                      timeStyle:NSDateFormatterMediumStyle], s];
    // 上限 256KB，超过砍头
    if (gVcDump.length > 262144) {
        [gVcDump deleteCharactersInRange:NSMakeRange(0, gVcDump.length - 262144)];
    }
    pthread_mutex_unlock(&gVcLock);
}

/// !vclog：返回收集到的视图树回传（WLAN 下 Mac 没有 idevicesyslog，mobile ssh 读
/// os_log 又被权限挡 ⇒ App 侧直接回传到 4322，daemon 落在环形缓冲里）
NSString *cmdVcLog(NSString *arg) {
    (void)arg;
    pthread_mutex_lock(&gVcLock);
    NSString *r = gVcDump ?: @"";
    pthread_mutex_unlock(&gVcLock);
    if (!r.length) return @"（还没有任何回传。先在前台打开目标 App，再发 !front / !vcapp top，然后 !vclog）";
    return [NSString stringWithFormat:@"%@", r];
}

/// !vccl：清空回传缓冲（odebug.sh 触发前先清一次，!vclog 拉到的就只有本次新回传）
NSString *cmdVcClear(NSString *arg) {
    (void)arg;
    pthread_mutex_lock(&gVcLock);
    [gVcDump setString:@""];
    pthread_mutex_unlock(&gVcLock);
    return @"✅ 回传缓冲已清空";
}

/// !net：网络状态——当前绑定模式 + 各网卡 IP（WLAN 直连要连哪个地址一目了然）
NSString *netInfo(void) {    NSMutableString *r = [NSMutableString stringWithFormat:
        @"odebugd 端口 %d，绑定 %@%@\n",
        gPort, gBindAny ? @"0.0.0.0（WLAN 直连开启）" : @"127.0.0.1（仅本机）",
        gBindAny ? @"：同网段电脑直连 手机IP:4322，凭 token 鉴权" : @"：设置页开「WLAN 直连」或 !bind 后 !restart"];
    struct ifaddrs *ifa = NULL;
    if (getifaddrs(&ifa) == 0) {
        char buf[INET_ADDRSTRLEN] = {0};
        for (struct ifaddrs *p = ifa; p; p = p->ifa_next) {
            if (p->ifa_addr && p->ifa_addr->sa_family == AF_INET) {
                struct sockaddr_in *sa = (struct sockaddr_in *)p->ifa_addr;
                if (inet_ntop(AF_INET, &sa->sin_addr, buf, sizeof(buf)) && strcmp(buf, "127.0.0.1") != 0)
                    [r appendFormat:@"  %@: %s\n", @(p->ifa_name), buf];
            }
        }
        freeifaddrs(ifa);
    }
    [r appendString:@"4321（插件控制台）跟随各自进程的 debugBindAll 设置（改后需 respring）"];
    return r;
}

NSString *systemInfo(void) {
    struct utsname u;
    uname(&u);
    struct timeval boot = {0};
    size_t sz = sizeof(boot);
    int mib[2] = {CTL_KERN, KERN_BOOTTIME};
    sysctl(mib, 2, &boot, &sz, NULL, 0);
    double up = [NSDate date].timeIntervalSince1970 - boot.tv_sec;
    return [NSString stringWithFormat:
        @"odebugd %@  进程ID=%d  用户ID=%d  有效用户ID=%d  监听=%s:%d  启动时间戳=%lld\n"
        @"jbroot: %@\n"
        @"系统内核: %s %s %s (%s)\n"
        @"BootSessionID: %@\n"
        @"设备启动于 %.2f 小时前\n"
        @"日志: %@\n",
        gVersion, getpid(), getuid(), geteuid(), gBindAny ? "0.0.0.0" : "127.0.0.1", gPort, (long long)gStartedAt, gJbroot,
        u.sysname, u.release, u.version, u.machine, bootSessionIdentifier(), up / 3600.0, gLogPath];
}

NSString *tailLog(NSString *arg) {
    NSString *mode = trim(arg);
    if ([mode isEqualToString:@"clear"]) {
        NSUInteger cleared = 0;
        unsigned long long released = 0;
        NSError *error = nil;
        NSString *directory = gLogPath.stringByDeletingLastPathComponent;
        if (!ODLogExportClear(directory, &cleared, &released, &error)) {
            return [NSString stringWithFormat:@"❌ 清理日志失败（已清理 %lu 个文件，%llu 字节）：%@\n",
                (unsigned long)cleared, released, error.localizedDescription ?: @"未知错误"];
        }
        return [NSString stringWithFormat:@"OK: 已清理 %lu 个日志文件，释放 %llu 字节\n",
            (unsigned long)cleared, released];
    }
    if ([mode isEqualToString:@"export"]) {
        NSError *error = nil;
        NSString *report = ODLogExportText(gLogPath.stringByDeletingLastPathComponent,
                                           ODLogExportDefaultMaxBytes, [NSDate date], &error);
        if (!report) {
            return [NSString stringWithFormat:@"❌ 导出日志失败：%@\n",
                error.localizedDescription ?: @"未知错误"];
        }
        return report;
    }
    int n = atoi(mode.UTF8String);
    if (n <= 0) n = 40;
    NSString *content = tailFileFromEnd(gLogPath, 512 * 1024);
    if (!content) return @"(暂无日志)";
    NSArray<NSString *> *lines = [content componentsSeparatedByString:@"\n"];
    NSUInteger start = lines.count > (NSUInteger)n ? lines.count - (NSUInteger)n : 0;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = start; i < lines.count; i++) {
        if (lines[i].length) [out appendFormat:@"%@\n", lines[i]];
    }
    return out;
}

/// 目标进程的镜像表里有没有某个库（roothide 会把 ODebug.dylib 落到 <jbroot>/usr/lib/TweakInject/，
/// 所以按 leaf 名子串匹配，不按完整路径）。
BOOL odbgHasImage(pid_t pid, const char *needle) {
    if (pid <= 0) return NO;
    task_t task = MACH_PORT_NULL;
    if (task_for_pid(mach_task_self(), pid, &task) != KERN_SUCCESS) return NO;
    odbg_image_t *imgs = NULL;
    int n = remoteImages(task, &imgs);
    BOOL found = NO;
    for (int i = 0; i < n && imgs; i++) {
        if (strstr(imgs[i].path, needle)) { found = YES; break; }
    }
    if (imgs) free(imgs);
    mach_port_deallocate(mach_task_self(), task);
    return found;
}

/// 注入命令的互斥包装：看门狗和客户端连接共用一把锁，避免两次注入同时去挄 SpringBoard 的线程。
NSString *cmdInject(NSString *arg) {
    if (pthread_mutex_trylock(&gInjLock) != 0) {
        return @"❌ 另一个注入正在进行（自动兜底或其它连接），稍等再试\n";
    }
    NSString *r = cmdInjectImpl(arg);
    pthread_mutex_unlock(&gInjLock);
    return r;
}

// Fail closed for either active jbroot marker. A dangling symlink alone is not active.
BOOL odbgSafeModeActive(void) {
    // 标记路径字符串在函数返回时随局部自动释放池释放。
    @autoreleasepool {
        if (access(markerPath().fileSystemRepresentation, F_OK) == 0) return YES;
        struct stat st;
        if (lstat(markerLinkPath().fileSystemRepresentation, &st) == 0 && !S_ISLNK(st.st_mode)) return YES;
        return access(markerLinkPath().fileSystemRepresentation, F_OK) == 0;
    }
}

/// 正常模式下注入兜底；安全模式存在时暂停自动注入，独立守护进程仍可提供控制台。
/// 注入本身只能在目标「有用户态线程」的瞬间做（实测 SB 空闲时窗口率约 2%），所以会等 1~3 分钟。
void *autoInjectThread(void *arg) {
    (void)arg;
    time_t lastInject = 0;
    pid_t  lastSb = 0;
    pid_t  announced = 0;
    int    repeats = 0;
    for (;;) {
        sleep(5);
        if (!gAutoInject) continue;
        if (odbgSafeModeActive()) {
            if (announced != -1) applog(@"[watchdog] 安全模式标记存在，暂停自动注入；守护进程继续运行");
            announced = -1;
            continue;
        }
        if (announced == -1) announced = 0;
        pid_t sb = pidOfName("SpringBoard");
        if (sb <= 0) continue;
        if (lastSb && sb != lastSb) {   // SB 换 pid 了：是「按预期重启」还是「我们刚注入它就死」？
            if (gExpectedSbRestart && time(NULL) - gExpectedSbRestart < 180) {
                // odebugd 自己发起的 respring（!safe on/off/respring）——真机踩过：这会被误判成
                // 「注入后 SB 立刻重启」，两次就把自动兜底停掉了。按预期重启不计数。
                applog(@"[watchdog] SB 按预期重启（odebugd 自己 respring 的）⇒ 不计入崩溃循环");
                gExpectedSbRestart = 0;
                repeats = 0;
            } else if (lastInject && time(NULL) - lastInject < 90) {
                repeats++;
                applog(@"[watchdog] ⚠️ 注入后 %ld 秒内 SB 就换了新 pid（第 %d 次）", (long)(time(NULL) - lastInject), repeats);
                if (repeats >= 2) {
                    gAutoInject = 0;
                    applog(@"[watchdog] ⛔ 连续 %d 次「注入后 SB 立刻重启」⇒ 自动兜底停用（!auto on 可再开）", repeats);
                }
            } else {
                repeats = 0;
            }
        }
        lastSb = sb;
        if (odbgHasImage(sb, "ODebug.dylib")) { announced = 0; continue; }   // 已经在里面了（正常模式或之前注入过）
        if (gAutoInject == 0) continue;
        if (announced != sb) {
            applog(@"[watchdog] SpringBoard(%d) 里没有 ODebug.dylib ⇒ 自动兜底注入", sb);
            announced = sb;
        }
        NSString *dylib = odbgDefaultPluginPath();
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dylib]) { applog(@"[watchdog] ❌ 找不到 %@，跳过", dylib); continue; }
        NSString *r = cmdInject([NSString stringWithFormat:@"%d %@", sb, dylib]);
        r = [r stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([r hasPrefix:@"❌ 另一个注入"]) continue;      // 客户端在注入，下一轮再看
        lastInject = time(NULL);
        if (r.length > 4000) r = [r substringToIndex:4000];
        applog(@"[watchdog] 注入结果:\n%@", r);
        if ([r containsString:@"注入成功"]) {
            applog(@"[watchdog] ✅ ODebug.dylib 已进入 SpringBoard(%d)，插件内 4321 控制台应该回来了（无需 respring）", sb);
        }
    }
    return NULL;
}

NSString *cmdAuto(NSString *arg) {
    NSString *a = trim(arg).lowercaseString;
    pid_t sb = pidOfName("SpringBoard");
    BOOL has = (sb > 0) ? odbgHasImage(sb, "ODebug.dylib") : NO;
    if (a.length == 0 || [a hasPrefix:@"status"]) {
        return [NSString stringWithFormat:
            @"自动兜底注入: %@；安全模式: %@\n"
            @"  SpringBoard pid=%d，ODebug.dylib %@\n"
            @"  机制: 每 5 秒查一次；发现 SB 里没有 ODebug 就注入（等「用户态窗口」，可能等 1~3 分钟）\n"
            @"  安全模式期间暂停自动注入，!auto run 不执行注入\n"
            @"  !auto on | !auto off | !auto run（立刻试一次）\n",
            gAutoInject ? @"已开启 ✅" : @"已停用 ⛔", odbgSafeModeActive() ? @"活动（自动注入暂停）" : @"未检测到标记", sb,
            sb > 0 ? (has ? @"已在镜像表里 ✅" : @"不在镜像表里 ❌") : @"（找不到 SB）"];
    }
    if ([a hasPrefix:@"on"])  { gAutoInject = 1; applog(@"[auto] 开启自动兜底"); return odbgSafeModeActive() ? @"自动兜底已开启；安全模式期间暂停注入\n" : @"自动兜底注入已开启 ✅\n"; }
    if ([a hasPrefix:@"off"]) { gAutoInject = 0; applog(@"[auto] 停用自动兜底"); return @"自动兜底注入已停用 ⛔（!auto on 可再开）\n"; }
    if ([a hasPrefix:@"run"]) {
        if (sb <= 0) return @"❌ 找不到 SpringBoard\n";
        if (odbgSafeModeActive()) return @"❌ 安全模式期间禁止 !auto run 注入；请先退出安全模式\n";
        NSString *dylib = odbgDefaultPluginPath();
        return [NSString stringWithFormat:@"⚙️ 手动按兜底路径注入 SB(%d)…\n%@", sb,
                cmdInject([NSString stringWithFormat:@"%d %@", sb, dylib])];
    }
    return @"用法: !auto status | on | off | run\n";
}
