#import "ODDaemonInternal.h"
#import "ODDaemonMCP.h"
NSString *dispatchCommand(NSString *cmd) {
    cmd = trim(cmd);
    if (cmd.length == 0) return @"";
    if ([cmd isEqualToString:@"help"] || [cmd isEqualToString:@"?"] || [cmd isEqualToString:@"h"]) return helpText();
    if ([cmd isEqualToString:@"!exit"] || [cmd isEqualToString:@"exit"] || [cmd isEqualToString:@"quit"]) return @"__BYE__";
    if ([cmd hasPrefix:@"!safe"]) return cmdSafe([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!layout"]) return cmdLayout([cmd substringFromIndex:7]);
    if ([cmd hasPrefix:@"!ureboot"]) return cmdUserspaceReboot([cmd substringFromIndex:8]);
    if ([cmd hasPrefix:@"!ps"]) return allProcs(trim([cmd substringFromIndex:3]));
    if ([cmd isEqualToString:@"!ls"] || [cmd hasPrefix:@"!ls "]) {
        NSString *path = [cmd hasPrefix:@"!ls "] ? trim([cmd substringFromIndex:4]) : @"/";
        return listDir(path.length ? path : @"/");
    }
    if ([cmd hasPrefix:@"!cat "]) {
        NSString *path = trim([cmd substringFromIndex:5]);
        NSString *s = stringFromFile(path, 512 * 1024);
        return s ? [NSString stringWithFormat:@"===== %@ =====\n%@\n", path, s]
                 : [NSString stringWithFormat:@"❌ 读不到 %@ (errno=%d)\n", path, errno];
    }
    if ([cmd hasPrefix:@"!plist read "]) {
        NSString *path = trim([cmd substringFromIndex:12]);
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if (!d) {
            NSArray *a = [NSArray arrayWithContentsOfFile:path];
            return a ? [NSString stringWithFormat:@"===== %@ =====\n%@\n", path, a]
                     : [NSString stringWithFormat:@"❌ 解析失败 %@ (errno=%d)\n", path, errno];
        }
        return [NSString stringWithFormat:@"===== %@ =====\n%@\n", path, d];
    }
    if ([cmd hasPrefix:@"!plist write "]) {
        NSArray<NSString *> *parts = [[trim([cmd substringFromIndex:13])
            componentsSeparatedByString:@" "]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count < 3) return @"用法: !plist write <path> <key> <value>";
        NSString *path = parts[0];
        NSMutableDictionary *dictionary = [NSMutableDictionary dictionaryWithContentsOfFile:path];
        if (!dictionary) dictionary = [NSMutableDictionary dictionary];
        dictionary[parts[1]] = [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)]
            componentsJoinedByString:@" "];
        return [dictionary writeToFile:path atomically:YES] ? @"已写入" : @"写入失败";
    }
    if ([cmd hasPrefix:@"!auto"]) return cmdAuto([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!inject"]) return cmdInject([cmd substringFromIndex:7]);
    if ([cmd hasPrefix:@"!exec "]) return cmdExecProbe([cmd substringFromIndex:6]);
    if ([cmd hasPrefix:@"!win"]) return cmdWindowProbe([cmd substringFromIndex:4]);
    if ([cmd hasPrefix:@"!hj "]) return cmdHijack([cmd substringFromIndex:4]);
    if ([cmd hasPrefix:@"!fd "]) return cmdFridaDlopen([cmd substringFromIndex:4]);
    if ([cmd hasPrefix:@"!dld "]) return cmdDirectDlopen([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!call "]) return cmdCall([cmd substringFromIndex:6]);
    if ([cmd hasPrefix:@"!pth "]) return cmdPthreadDlopen([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!rx "]) return cmdRxTest([cmd substringFromIndex:4]);
    if ([cmd hasPrefix:@"!spawn "]) return cmdSpawn([cmd substringFromIndex:7]);
    if ([cmd hasPrefix:@"!run "]) return cmdRunCapture([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!notify "]) return cmdNotify([cmd substringFromIndex:8]);
    if ([cmd hasPrefix:@"!putb "]) return cmdPutBegin([cmd substringFromIndex:6]);
    if ([cmd hasPrefix:@"!get "]) return cmdGetBase64([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!pute "]) return cmdPutEnd([cmd substringFromIndex:6]);
    if ([cmd hasPrefix:@"!pute"]) return cmdPutEnd(trim([cmd substringFromIndex:5]));
    if ([cmd hasPrefix:@"!dpkg "]) return cmdDpkgInstall([cmd substringFromIndex:6]);
    if ([cmd hasPrefix:@"!restart"]) return cmdRestart();
    if ([cmd hasPrefix:@"!imgs"]) return cmdImages([cmd substringFromIndex:5]);
    if ([cmd isEqualToString:@"!re"] || [cmd hasPrefix:@"!re "]) return cmdRE([cmd substringFromIndex:3]);
    if ([cmd isEqualToString:@"!rescue"] || [cmd hasPrefix:@"!rescue "]) return cmdRescue([cmd substringFromIndex:7]);
    if ([cmd isEqualToString:@"!replica"] || [cmd hasPrefix:@"!replica "]) return cmdReplica([cmd substringFromIndex:8]);
    if ([cmd hasPrefix:@"!sym "]) return cmdSym([cmd substringFromIndex:5]);
    if ([cmd hasPrefix:@"!tp "]) return cmdTaskProbe([cmd substringFromIndex:4]);
    if ([cmd isEqualToString:@"!sys"] || [cmd hasPrefix:@"!sys "]) return systemInfo();
    if ([cmd isEqualToString:@"!net"]) return netInfo();
    if ([cmd hasPrefix:@"!vccl"]) {
        return cmdVcClear(nil);
    }
    if ([cmd hasPrefix:@"!vclog"]) {
        NSString *a = [cmd length] > 6 ? [cmd substringFromIndex:7] : @"";
        return cmdVcLog(a);
    }
    if ([cmd hasPrefix:@"!log"]) return tailLog([cmd substringFromIndex:4]);
    if ([cmd isEqualToString:@"!token"]) return @"";
    return [NSString stringWithFormat:@"未知命令: %@（发 help 看菜单）\n", cmd];
}

#pragma mark - 令牌 / 连接

/// 1.0.144：NSNetService 发布结果打日志（之前静默失败没法排查）
@interface OdbgBonjourLogger : NSObject <NSNetServiceDelegate>
@end
@implementation OdbgBonjourLogger
- (void)netServiceDidPublish:(NSNetService *)sender { applog(@"Bonjour 发布成功: %@%@:%d", sender.name, sender.type, sender.port); }
- (void)netService:(NSNetService *)sender didNotPublish:(NSDictionary *)errorDict {
    applog(@"⚠️ Bonjour 发布失败: %@（走 UDP 信标兜底）", errorDict);
}
@end

/// 1.0.144：UDP 广播信标——不依赖 mDNSResponder/组播：每 5 秒向 255.255.255.255:4323
/// 发一行 `ODEBUGD_BEACON <port> <版本>`，电脑端 odebug.sh 监听一次即可拿到手机 IP。
void *beaconThread(void *unused) {
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) return NULL;
    int bc = 1;
    setsockopt(s, SOL_SOCKET, SO_BROADCAST, &bc, sizeof(bc));
    for (;;) {
        // 信标里带上本机 IP（优选 WiFi en*，跳过蜂窝 pdp*/回环 lo*/隧道 utun*/awdl*）
        char ipbuf[64] = "?";
        struct ifaddrs *ifa = NULL;
        if (getifaddrs(&ifa) == 0) {
            char any[64] = "";
            for (struct ifaddrs *f = ifa; f; f = f->ifa_next) {
                if (!(f->ifa_addr && f->ifa_addr->sa_family == AF_INET)) continue;
                const char *n = f->ifa_name ? f->ifa_name : "";
                if (strncmp(n, "lo", 2) == 0 || strncmp(n, "pdp", 3) == 0 ||
                    strncmp(n, "utun", 4) == 0 || strncmp(n, "awdl", 4) == 0 ||
                    strncmp(n, "bridge", 6) == 0) continue;
                char b[INET_ADDRSTRLEN] = {0};
                inet_ntop(AF_INET, &((struct sockaddr_in *)f->ifa_addr)->sin_addr, b, sizeof(b));
                if (strcmp(b, "127.0.0.1") == 0) continue;
                if (strncmp(n, "en", 2) == 0) { strncpy(ipbuf, b, sizeof(ipbuf) - 1); break; }
                if (!any[0]) strncpy(any, b, sizeof(any) - 1);
            }
            if (!ipbuf[0] && any[0]) {} // en 缺失时退回 any
            if (strcmp(ipbuf, "?") == 0 && any[0]) strncpy(ipbuf, any, sizeof(ipbuf) - 1);
            freeifaddrs(ifa);
        }
        char host[256] = "iPhone";
        size_t hostLen = sizeof(host);
        if (sysctlbyname("kern.hostname", host, &hostLen, NULL, 0) != 0 || !host[0])
            strlcpy(host, "iPhone", sizeof(host));
        for (char *c = host; *c; c++) if (*c == ' ' || *c == '\t') *c = '_';
        char msg[384];
        snprintf(msg, sizeof(msg), "ODEBUGD_BEACON %s %d %s %s", ipbuf, gPort, gVersion.UTF8String, host);
        struct sockaddr_in a = {0};
        a.sin_len = sizeof(a);
        a.sin_family = AF_INET;
        a.sin_port = htons(4323);
        a.sin_addr.s_addr = INADDR_BROADCAST;
        sendto(s, msg, (int)strlen(msg), 0, (struct sockaddr *)&a, sizeof(a));
        sleep(5);
    }
    return NULL;
}

/// 1.0.144：Bonjour(mDNS) 广播线程——WLAN 模式下宣告 _odebugd._tcp.，
/// 电脑端（odebug.sh）用 dns-sd 解析出手机 IP 直连，免手动输地址。
void *bonjourThread(void *unused) {
    @autoreleasepool {
        static OdbgBonjourLogger *lg;
        char host[256] = "iPhone";
        size_t hostLen = sizeof(host);
        if (sysctlbyname("kern.hostname", host, &hostLen, NULL, 0) != 0 || !host[0]) strlcpy(host, "iPhone", sizeof(host));
        NSNetService *svc = [[NSNetService alloc] initWithDomain:@"" type:@"_odebugd._tcp."
                                                             name:@(host) port:gPort];
        lg = [[OdbgBonjourLogger alloc] init];
        svc.delegate = lg;
        [svc setTXTRecordData:[@"path=/" dataUsingEncoding:NSUTF8StringEncoding]];
        [svc scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSRunLoopCommonModes];
        [svc publish];
        applog(@"Bonjour 广播 _odebugd._tcp. 开始发布（结果见下一条日志）");
        [[NSRunLoop currentRunLoop] run];
    }
    return NULL;
}

NSString *loadToken(void) {
    NSArray<NSString *> *cands = @[
        [gJbroot stringByAppendingString:@"/Library/MobileSubstrate/DynamicLibraries/ODebug.plist"],
        [gJbroot stringByAppendingString:@"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist"],
        @"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist",
    ];
    for (NSString *p in cands) {
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:p];
        id t = d[@"debugAuthToken"];
        if ([t isKindOfClass:[NSString class]] && [t length]) return t;
    }
    const char *env = getenv("ODEBUG_TOKEN");
    if (env && env[0]) return @(env);
    return @"opendebug";   // 1.0.144：首装默认令牌（与插件 4321 侧一致，改偏好即热生效）
}

/// 记录本进程的 RSS、phys_footprint 与端口名数量；各项采集失败时明确标为 unavailable。
void odbgLogFootprint(const char *tag) {
    @autoreleasepool {
    struct task_basic_info_64 bi;
    mach_msg_type_number_t bc = TASK_BASIC_INFO_64_COUNT;
    kern_return_t rssResult = task_info(mach_task_self(), TASK_BASIC_INFO_64,
                                        (task_info_t)&bi, &bc);
    BOOL hasRSS = rssResult == KERN_SUCCESS && bc >= TASK_BASIC_INFO_64_COUNT;
    unsigned long long rss = hasRSS
        ? (unsigned long long)bi.resident_size : 0;

    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t vmCount = TASK_VM_INFO_REV1_COUNT;
    kern_return_t vmResult = task_info(mach_task_self(), TASK_VM_INFO,
                                       (task_info_t)&vmInfo, &vmCount);
    BOOL hasFootprint = vmResult == KERN_SUCCESS &&
                        vmCount >= TASK_VM_INFO_REV1_COUNT;

    mach_port_name_array_t names = NULL;
    mach_port_type_array_t types = NULL;
    mach_msg_type_number_t nn = 0, tn = 0;
    kern_return_t portResult = mach_port_names(mach_task_self(), &names, &nn,
                                                &types, &tn);
    if (portResult == KERN_SUCCESS) {
        vm_deallocate(mach_task_self(), (vm_address_t)names, nn * sizeof(mach_port_name_t));
        vm_deallocate(mach_task_self(), (vm_address_t)types, tn * sizeof(mach_port_type_t));
    }
    NSString *rssText = hasRSS
        ? [NSString stringWithFormat:@"%.1f MB", rss / 1048576.0] : @"unavailable";
    NSString *footprintText = hasFootprint
        ? [NSString stringWithFormat:@"%.1f MB", (unsigned long long)vmInfo.phys_footprint / 1048576.0]
        : @"unavailable";
    NSString *portsText = portResult == KERN_SUCCESS
        ? [NSString stringWithFormat:@"%u", (unsigned int)nn] : @"unavailable";
    applog(@"[%s] pid=%d rss=%@ phys_footprint=%@ 端口名=%@",
           tag, getpid(), rssText, footprintText, portsText);
    }
}

/// 判断该连接是否来自本机回环（VCDUMP 免 token 通道只对本机 App 开放）
BOOL odbgPeerIsLoopback(int fd) {
    struct sockaddr_in peer;
    socklen_t len = sizeof(peer);
    if (getpeername(fd, (struct sockaddr *)&peer, &len) != 0) return NO;
    if (peer.sin_family != AF_INET) return NO;
    return ntohl(peer.sin_addr.s_addr) == INADDR_LOOPBACK;
}

const char kODebugResponseEnd[] = "__ODEBUG_END__\n";

void odbgWriteAll(int fd, const char *text, size_t length) {
    while (length > 0) {
        ssize_t written = write(fd, text, length);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return;
        text += written;
        length -= (size_t)written;
    }
}

// Keep command audit logs useful without duplicating upload payloads or
// retaining large protocol lines in the unified log.
NSString *odbgCommandLogSummary(NSString *command) {
    if ([command hasPrefix:@"!putb "]) return @"!putb <redacted>";
    if (command.length <= 240) return command;
    return [[command substringToIndex:240]
        stringByAppendingString:@"…<truncated>"];
}

void clientLoop(int fd) {
    NSString *banner = [NSString stringWithFormat:
        @"ODebug 常驻调试服务 odebugd %@（进程ID %d，超级用户，端口 %d）— 安全模式下也可用\n"
        @"输入 help 看命令菜单（可连续输入多条）\n", gVersion, getpid(), gPort];
    write(fd, banner.UTF8String, strlen(banner.UTF8String));
    applog(@"+conn fd=%d", fd);
    odbgLogFootprint("conn+");

    BOOL fromLoopback = odbgPeerIsLoopback(fd);
    NSString *connToken = loadToken();   // 每条连接读一次；!token 改完重连即生效

    char buf[4096];
    NSMutableString *pending = [NSMutableString string];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        // 单行缓冲上限 64KB：防止客户端一直发不带换行的数据把内存撑爆
        if (pending.length > 65536) {
            [pending setString:@""];
            NSString *no = @"❌ 输入过长（>64KB 无换行），已丢弃该段\n";
            write(fd, no.UTF8String, strlen(no.UTF8String));
            continue;
        }
        [pending appendString:[[NSString alloc] initWithBytes:buf length:n encoding:NSUTF8StringEncoding] ?: @""];
        NSRange nl;
        while ((nl = [pending rangeOfString:@"\n"]).location != NSNotFound) {
            // A single client connection can carry large repeated uploads.
            // Drain Foundation temporaries after every command so a long-lived
            // connection cannot accumulate decoded chunks until launchd kills it.
            @autoreleasepool {
                NSString *line = [pending substringToIndex:nl.location];
                [pending deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
                line = trim(line);
                if (line.length == 0) continue;
                NSString *cmd = line;
                if ([[line uppercaseString] hasPrefix:@"VCDUMP "]) {
                    // 注入到目标 App 的 ODebug.dylib 回传视图树（免 token，但只收本机回环来源：
                    // App 就在本机走 127.0.0.1；WLAN 模式下拒绝外部伪造/污染日志）
                    if (!fromLoopback) {
                        NSString *no = @"❌ VCDUMP 仅接受本机回环连接\n";
                        write(fd, no.UTF8String, strlen(no.UTF8String));
                        continue;
                    }
                    // App 侧发的是单行 base64（多行裸文本会被本循环按行截断）；兼容旧明文
                    NSString *body = [line substringFromIndex:7];
                    NSData *dec = [[NSData alloc] initWithBase64EncodedString:body options:0];
                    NSString *txt = dec ? [[NSString alloc] initWithData:dec encoding:NSUTF8StringEncoding] : body;
                    odbgVcDumpAppend(txt ?: body);
                    write(fd, "ok\n", 3);
                    continue;
                } else if ([[line uppercaseString] hasPrefix:@"AUTH "]) {
                    NSArray *parts = [line componentsSeparatedByString:@" "];
                    if (parts.count < 3) continue;
                    NSString *token = parts[1];
                    NSRange rest = [line rangeOfString:parts[2]];
                    cmd = rest.location == NSNotFound ? @"" : [line substringFromIndex:rest.location];
                    if (!connToken.length || ![token isEqualToString:connToken]) {
                        NSString *no = @"❌ 未认证: 请发送 AUTH <token> <命令>（令牌见 ODebug 设置页 / ODebug.plist 的 debugAuthToken）\n";
                        write(fd, no.UTF8String, strlen(no.UTF8String));
                        continue;
                    }
                } else {
                    // ★ 安全红线：没有 AUTH 前缀的命令一律不执行。
                    //   此前这里会把整行当命令直接跑，等于 4322 上的免密 root 后门（!spawn/!dpkg/!cat 全可用）。
                    NSString *no = @"❌ 未认证: 命令必须以 AUTH <token> <命令> 开头（令牌见 ODebug 设置页）\n";
                    write(fd, no.UTF8String, strlen(no.UTF8String));
                    continue;
                }
                if ([cmd hasPrefix:ODChannelRPCPrefix]) {
                    NSString *rpcResponse = ODDaemonHandleRPCCommand(cmd);
                    if (rpcResponse.length) {
                        odbgWriteAll(fd, rpcResponse.UTF8String,
                                     [rpcResponse lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
                    }
                    odbgWriteAll(fd, kODebugResponseEnd, sizeof(kODebugResponseEnd) - 1);
                    continue;
                }
                NSString *logCommand = odbgCommandLogSummary(cmd);
                applog(@"cmd: %@", logCommand);
                NSString *rsp = dispatchCommand(cmd);
                applog(@"[ok] %@ 完成", logCommand);
                odbgLogFootprint("cmd-");
                if ([rsp isEqualToString:@"__BYE__"]) {
                    NSString *bye = @"再见\n";
                    write(fd, bye.UTF8String, strlen(bye.UTF8String));
                    close(fd);
                    return;
                }
                if (rsp.length) {
                    odbgWriteAll(fd, rsp.UTF8String,
                                 [rsp lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
                }
                // Explicit response boundary: the shell client can return as soon
                // as the command is complete instead of waiting for a fixed idle
                // timeout. Old clients that do not know this line simply see an
                // extra line and keep their previous behavior.
                odbgWriteAll(fd, kODebugResponseEnd, sizeof(kODebugResponseEnd) - 1);
            }
        }
    }
    applog(@"-conn fd=%d", fd);
    close(fd);
}

void *clientThread(void *arg) {
    @autoreleasepool {
        int fd = (int)(intptr_t)arg;
        clientLoop(fd);
    }
    return NULL;
}

#pragma mark - main

int main(int argc, char **argv) {
    @autoreleasepool {
        gStartedAt = time(NULL);
        signal(SIGPIPE, SIG_IGN);
        gJbroot = findJbroot();
        if (!gJbroot) {
            fprintf(stderr, "odebugd: 找不到 jbroot（/private/var/containers/Bundle/Application/.jbroot-*）\n");
            return 1;
        }
        NSString *logDir = [gJbroot stringByAppendingString:@"/var/log"];
        [[NSFileManager defaultManager] createDirectoryAtPath:logDir withIntermediateDirectories:YES attributes:nil error:NULL];
        gLogPath = [logDir stringByAppendingPathComponent:@"odebugd.log"];
        restoreEarlyRescuePlist();
        installStableRescueHelper();
        odbgInstallCrashHandlers();

        const char *pe = getenv("ODEBUGD_PORT");
        if (pe) gPort = atoi(pe);
        const char *pb = getenv("ODEBUGD_BIND");   // "0.0.0.0"/"lan"/"any" ⇒ 监听所有网卡（WLAN 直连）
        int bindExplicit = 0;
        if (pb) { gBindAny = (strcasecmp(pb, "0.0.0.0") == 0 || strcasecmp(pb, "lan") == 0 || strcasecmp(pb, "any") == 0); bindExplicit = 1; }
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) gPort = atoi(argv[++i]);
            if (strcmp(argv[i], "--bind") == 0 && i + 1 < argc) {
                const char *b = argv[++i];
                gBindAny = (strcmp(b, "0.0.0.0") == 0 || strcasecmp(b, "lan") == 0 || strcasecmp(b, "any") == 0);
                bindExplicit = 1;
            }
            if (strcmp(argv[i], "--foreground") == 0) { /* launchd 下默认即前台 */ }
        }
        // 没有显式 --bind/ODEBUGD_BIND 时，跟随设置页的「WLAN 直连」开关（debugBindAll）
        if (!bindExplicit) {
            for (NSString *p in @[
                [gJbroot stringByAppendingString:@"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist"],
                @"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist",
            ]) {
                NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:p];
                id v = d[@"debugBindAll"];
                if ([v respondsToSelector:@selector(boolValue)]) { gBindAny = [v boolValue]; break; }
            }
        }

        // ★ 安全：WLAN 直连（绑 0.0.0.0）不允许继续用出厂默认令牌，
        //   否则同网段任何人都能凭 "opendebug" 拿到 root 调试通道。降级为仅回环并留日志。
        if (gBindAny && [loadToken() isEqualToString:@"opendebug"]) {
            applog(@"⚠️ 拒绝 WLAN 直连：仍在使用默认令牌 opendebug，已降级为仅回环监听。请先在 ODebug 设置页改成自定义令牌");
            gBindAny = 0;
        }

        applog(@"==== odebugd %@ 启动 (jbroot=%@, port=%d, uid=%d) ====", gVersion, gJbroot, gPort, getuid());

        int srv = socket(AF_INET, SOCK_STREAM, 0);
        if (srv < 0) { applog(@"socket 失败 errno=%d", errno); return 1; }
        int one = 1;
        setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        struct sockaddr_in sa;
        memset(&sa, 0, sizeof(sa));
        sa.sin_family = AF_INET;
        sa.sin_port = htons((uint16_t)gPort);
        sa.sin_addr.s_addr = gBindAny ? htonl(INADDR_ANY) : htonl(INADDR_LOOPBACK);   // WLAN 直连模式绑 0.0.0.0（token 鉴权），默认仅回环
        if (bind(srv, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
            applog(@"bind %@:%d 失败 errno=%d", gBindAny ? @"0.0.0.0" : @"127.0.0.1", gPort, errno);
            return 1;
        }
        if (listen(srv, 16) != 0) { applog(@"listen 失败 errno=%d", errno); return 1; }
        fcntl(srv, F_SETFD, FD_CLOEXEC);   // ★ 绝不能被 posix_spawn 出来的子进程继承：否则子进程会一直占着这个监听端口
        applog(@"监听 %@:%d 就绪%@", gBindAny ? @"0.0.0.0" : @"127.0.0.1", gPort, gBindAny ? @"（WLAN 直连已开启：同网段电脑可直接连手机 IP，凭 token 鉴权）" : @"");

        // 1.0.144：WLAN 模式下广播自动发现（Bonjour + UDP 信标双通道），电脑端免手动输 IP
        if (gBindAny) {
            pthread_t bn, bc2;
            if (pthread_create(&bn, NULL, bonjourThread, NULL) == 0) pthread_detach(bn);
            if (pthread_create(&bc2, NULL, beaconThread, NULL) == 0) pthread_detach(bc2);
        }

        pthread_t wd;
        if (pthread_create(&wd, NULL, autoInjectThread, NULL) == 0) pthread_detach(wd);
        applog(@"注入看门狗已启动（安全模式暂停自动注入；!auto status 查看）");
        pthread_t st;
        if (pthread_create(&st, NULL, ODDaemonStatusThread, NULL) == 0) pthread_detach(st);
        ODDaemonStartMCP();

        for (;;) {
            int fd = accept(srv, NULL, NULL);
            if (fd < 0) { usleep(100 * 1000); continue; }
            fcntl(fd, F_SETFD, FD_CLOEXEC);
            pthread_t th;
            if (pthread_create(&th, NULL, clientThread, (void *)(intptr_t)fd) == 0) {
                pthread_detach(th);
            } else {
                close(fd);
            }
        }
    }
    return 0;
}
