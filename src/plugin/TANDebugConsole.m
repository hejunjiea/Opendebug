/**
 * TANDebugConsole - TCP 远程调试控制台 (端口 4321)
 *
 * 连接 localhost:4321 进行运行时调试。每条命令必须带认证令牌：`AUTH <token> <命令>`，未认证不执行。
 *   例：AUTH abc123 !plist read /var/mobile/Library/Preferences/x.plist
 * 令牌来源：读偏好设置 com.tanyou.opendebug.settings/debugAuthToken（OpenDebug 设置页可看/改）；
 *   未设置时首次启动自动生成 UUID 并打印到设备 syslog（`[TANConsole] 调试令牌:`）。
 * 支持命令：!eval / !class / !mem read|write / !icons list|hide|show / !plist read|write /
 *          !vc [ClassName] / !vcapp [bundleId] / !grep <关键词>(过滤上一条命令输出) / !ivars [关键词]
 *          !re module|classes|class|ivars|vc|selector|snapshot|evidence（复刻只读取证）
 *          !safe on|on all|off|respring|status（安全模式：写标记 /var/mobile/.eksafemode 禁用全部插件）
 * 说明：!eval 里的 sharedManager/contextHost 别名依赖主插件 Open（提供 TANFloatController/TANContextHost）。
 */

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <sys/utsname.h>
#import <errno.h>
#import <math.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <UIKit/UIKit.h>
#import "TANDebugConsole.h"
#import "TANDebugVCDump.h"
#import "TANHookConsole.h"
#import "TANReconIndex.h"
#import "TANReverseEvidence.h"
#import "TANWindowStateEvidence.h"
#import "TANSafeMode.h"
#import "ODHIDManager.h"
#import "ODScreenManager.h"
#import "ODConsoleInternal.h"
#import "ODByteLineBuffer.h"

// ---- 上一条命令输出缓存（!grep 用） ----
NSString *tan_lastCmd = nil;
NSMutableString *tan_lastCommandOutput = nil;
BOOL tan_captureCommandOutput = NO;
BOOL tan_lastCommandOutputTruncated = NO;
const NSUInteger tan_lastCommandOutputLimit = 1024 * 1024;

void tan_resetGrepCache(void) {
    tan_lastCmd = nil;
    tan_lastCommandOutput = nil;
    tan_captureCommandOutput = NO;
    tan_lastCommandOutputTruncated = NO;
}

// Wire-only writer shared with the internal RPC path. RPC replies are control
// traffic, not console history: the five-second status heartbeat must not
// append a full capability snapshot to syslog/grep on every round trip.
static void tan_writeResponseFrame(int fd, NSString *msg) {
    if (!msg) return;
    NSData *frame = [[msg stringByAppendingString:@"\n__ODEBUG_END__\n"]
        dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    const uint8_t *cursor = frame.bytes;
    NSUInteger remaining = frame.length;
    while (remaining > 0) {
        ssize_t written = send(fd, cursor, remaining, 0);
        if (written > 0) {
            cursor += written;
            remaining -= (NSUInteger)written;
            continue;
        }
        if (written < 0 && errno == EINTR) continue;
        break;
    }
}

void tan_sendRsp(int fd, NSString *msg) {
    if (!msg) return;
    NSLog(@"[TANConsole] >> %@", msg);
    TANREAppendOutput(msg);
    if (tan_captureCommandOutput && tan_lastCommandOutput &&
        !tan_lastCommandOutputTruncated) {
        [tan_lastCommandOutput appendFormat:@"%@\n", msg];
        if (tan_lastCommandOutput.length > tan_lastCommandOutputLimit) {
            [tan_lastCommandOutput deleteCharactersInRange:
                NSMakeRange(tan_lastCommandOutputLimit,
                            tan_lastCommandOutput.length - tan_lastCommandOutputLimit)];
            [tan_lastCommandOutput appendString:
                @"… (grep 缓存达到 UTF-16 上限，后续输出未缓存)\n"];
            tan_lastCommandOutputTruncated = YES;
        }
    }
    tan_writeResponseFrame(fd, msg);
}

NSString *tan_helpText(void) {
    return @"===== ODebug 调试控制台 =====\n"
    @"【页面/视图】\n"
    @"  !vc                    查看当前页面(SpringBoard)视图树\n"
    @"  !vc top                只看最上层控制器+内存地址\n"
    @"  !vc 类名               只看类名含关键字的视图（如 !vc UIButton）\n"
    @"【跨进程看App】(需在设置→ODebug 选注入目标并重启该App)\n"
    @"  !front                 看当前前台App的最上层控制器+地址\n"
    @"  !vcapp [bundleId]      让注入App打印视图树到syslog（如 !vcapp tv.danmaku.bilianime）\n"
    @"  !vcapp top             让注入App打印最上层控制器+地址\n"
    @"【类/对象】\n"
    @"  !class 类名             查看类的方法和属性（如 !class UIViewController）\n"
    @"  !inheritance 类名       查看类的继承链（如 !inheritance UIViewController）\n"
    @"  !ivars 地址 [all] [关键词] 查看对象实例变量（默认只显示插件自定义类，加 all 含系统类，再加关键词按名字过滤）\n"
    @"【内存】\n"
    @"  !mem read 地址 [长度]   读内存（如 !mem read 0x1234 16）\n"
    @"  !mem write|patch 地址 字节 写入并记录旧值\n"
    @"  !mem patches / undo 编号|all 查看或恢复补丁\n"
    @"【文件】\n"
    @"  !ls 路径                列出目录内容（如 !ls /var/mobile）\n"
    @"  !cat 路径               读文本文件（如 !cat /var/mobile/xx.txt）\n"
    @"  !plist read 路径        读plist（如 !plist read /var/mobile/xx.plist）\n"
    @"  !plist write 路径 键 值  写plist\n"
    @"【桌面图标】\n"
    @"  !icons list             列出所有图标\n"
    @"  !icons hide bundleId    隐藏图标（如 !icons hide com.taobao.fleamarket）\n"
    @"  !icons show             恢复图标\n"
    @"【环境】\n"
    @"  !process                当前进程信息(pid/bundle/参数)\n"
    @"  !ps [过滤]              进程列表(pid/uid/名字，只读)\n"
    @"  !notify watch <名称>    观察 Darwin 通知；log/clear/list\n"
    @"  !sys                    设备/系统信息(型号/版本/内存/CPU)\n"
    @"  !screen                 固定坐标空间、方向、locked/screen_on\n"
    @"  !shot [绝对路径]        截图到设备文件，默认 /tmp/ODebugShot.jpg\n"
    @"  !open <bundleId|URL> [waitMs] 打开 App 或提交 URL（waitMs 0..10000，默认 3000；URL 含空白须百分号编码）\n"
    @"  !hid status            只读检查触摸屏 SenderID、回退状态和最近一次提交\n"
    @"  !tap x y               单指点击（屏幕点坐标）\n"
    @"  !swipe x1 y1 x2 y2 [ms] [steps] 单指滑动\n"
    @"  !long x y [ms]         单指长按\n"
    @"  !drag x1 y1 x2 y2 [holdMs] [moveMs] [steps] 单指拖拽\n"
    @"  !text <文本>            向当前焦点输入文本（!type 为别名；不自动回车）\n"
    @"  !key <按键名>           发送特殊按键（如 home、enter、delete、volumeUp）\n"
    @"  !apps                   列出所有已安装App(emoji+颜色区分系统/用户)\n"
    @"  !bundle bundleId        查看App的Info.plist(路径/版本/权限)\n"
    @"  !icon bundleId          显示App真实图标(需iTerm2)\n"
    @"【Dump类结构】\n"
    @"  !dump bundleId          dump App所有类(每类一文件,自动拉取到电脑)\n"
    @"  !dump 插件.dylib路径    dump插件dylib的类(如 !dump /var/jb/.../Open.dylib)\n"
    @"【调用方法】\n"
    @"  [类名/0x地址 方法]      调用方法（如 [TOJBClass001 TOJBMETHOD353] / [0x1068a2400 dataContainerURL]）\n"
    @"  !eval [类名/0x地址 方法] 链式/强制调用（如 !eval [[TOJBClass001 m] m2]）\n"
    @"                          后台禁止构造/访问 UIKit、UIScene 与 CALayer；只读视图请用 !re ui\n"
    @"【动态观察】(log-only hook，日志写 /var/jb/tmp/ODebugHook.log)\n"
    @"  !hook 类名 方法名         动态 hook 并记录调用（如 !hook FBScene setForeground:）\n"
    @"  !hook list               列出当前活跃 hooks\n"
    @"  !unhook 类名 方法名       恢复原实现\n"
    @"  !hook clear              恢复全部活跃 hooks\n"
    @"  !hook log [行数]         读取 hook 调用日志\n"
    @"【复刻取证 !re】(4321 只读当前已注入进程)\n"
    @"  !re module [过滤]         模块路径、ASLR slide 和类来源核对\n"
    @"  !re classes [过滤]        枚举 Objective-C 类\n"
    @"  !re class <类名>          方法/property 证据\n"
    @"  !re ivars <对象地址>      对象 ivar、偏移和值\n"
    @"  !re vc [类名|top]         视图层级、frame 和控制器证据\n"
    @"  !re selector <对象|类> <sel> 只读 owner/IMP/type，不调用方法\n"
    @"  !re snapshot <对象> <ivar> 只读单个 ivar 的原始字节\n"
    @"  !re addr <模块> <地址|+偏移> 运行时地址与 IDA 偏移互算\n"
    @"  !re ui [过滤] [--depth/--max/--compact/--no-constraints]\n"
    @"  !re windowstate tojb     主线程固定字段快照，无私有 ivar/业务调用\n"
    @"  !re frida <模块> <偏移> <sel> 生成 Frida Interceptor 模板\n"
    @"  !re hook|intercept <类> <sel> 安装 log-only hook（高风险）\n"
    @"  !re trace add|list|log|remove|clear 短时调用跟踪，可加 --ttl 秒\n"
    @"  !re mem read|patch|patches|undo 经边界检查的可逆内存补丁\n"
    @"  !re evidence begin|input|status|end|stat|read|crash 记录/读取/关联崩溃\n"
    @"【复刻索引 !idx】(原版头文件 + selector 映射 + 基线)\n"
    @"  !idx load [路径]          载入索引 JSON\n"
    @"  !idx find <selector>      查类/声明签名/RVA/是否已复刻\n"
    @"  !idx class <类名>         列该类方法与复刻状态\n"
    @"  !idx check <类> <sel>     运行时签名 vs 头文件声明，提示能否 trace\n"
    @"  !idx base load <路径> / !idx base check  用已存原生基线对照，避免切原版\n"
    @"【安全模式】(禁用全部插件；标记 /var/mobile/.eksafemode)\n"
    @"  !safe on               写标记 + respring（只清 SpringBoard）\n"
    @"  !safe on all           写标记 + 重启用户空间（所有进程都干净，约30-60秒，会杀光App）\n"
    @"  !safe off              删标记（配 !safe respring 生效）\n"
    @"  !safe respring         只重启 SpringBoard\n"
    @"  !safe status           查看安全模式状态 + 退出办法\n"
    @"【其他】\n"
    @"  !grep 关键词             过滤上一条命令的已缓存输出，不重新执行命令\n"
    @"  help / ?                显示本菜单\n"
    @"  clear                   清屏(odebug.sh)\n"
    @"  注: odebug.sh 里非!开头的输入作为Mac本地命令执行(可 cat/ls/grep)\n"
    @"============================";
}

#ifndef TAN_NO_CONSOLE
NSString *tan_debugToken(void) {
    CFStringRef domain = CFSTR("com.tanyou.opendebug.settings");
    // 1.0.144：去掉 dispatch_once 缓存 + 每次先 AppSynchronize 跟 cfprefsd 对齐——
    // `!token <新令牌>`（或设置页）改完后新连接立即用新令牌，无需 respring。
    // 注意：沙箱进程读不了 /var/mobile/.../settings.plist 原文件（!cat 实测无法读取），
    // 唯一合法通道就是 cfprefsd。
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("debugAuthToken"), domain);
    if (v && [(__bridge id)v isKindOfClass:[NSString class]] && [(__bridge NSString *)v length] > 0) {
        return (__bridge_transfer NSString *)v;
    }
    NSString *token = @"opendebug";
    CFPreferencesSetAppValue(CFSTR("debugAuthToken"), (__bridge CFPropertyListRef)token, domain);
    CFPreferencesAppSynchronize(domain);
    NSLog(@"[TANConsole] 无调试令牌，已写入默认令牌 opendebug");
    return token;
}
NSString *tan_authParse(NSString *raw) {
    if (![raw hasPrefix:@"AUTH "]) return nil;
    NSString *rest = [raw substringFromIndex:5];
    NSRange sp = [rest rangeOfString:@" "];
    if (sp.location == NSNotFound) return nil;
    if (![[rest substringToIndex:sp.location] isEqualToString:tan_debugToken()]) return nil;
    return [rest substringFromIndex:sp.location + 1];
}
#endif

#pragma mark - 命令调度

void TANDebugConsoleEvaluateCommand(int fd, NSString *raw) {
    raw = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (raw.length == 0) {
        tan_captureCommandOutput = NO;
        tan_sendRsp(fd, tan_helpText());
        return;
    }
    if ([raw isEqualToString:@"help"] || [raw isEqualToString:@"?"]
        || [raw isEqualToString:@"h"] || [raw isEqualToString:@"help / ?"] || [raw isEqualToString:@"/?"]
        || [raw isEqualToString:@"菜单"] || [raw isEqualToString:@"命令"]) {
        tan_lastCmd = raw;
        tan_lastCommandOutput = [NSMutableString string];
        tan_lastCommandOutputTruncated = NO;
        tan_captureCommandOutput = YES;
        tan_sendRsp(fd, tan_helpText());
        return;
    }

    // !grep <关键词> - 只过滤缓存，不重新执行上一条命令。
    if ([raw hasPrefix:@"!grep"]) {
        tan_captureCommandOutput = NO;
        NSString *pat = [[raw substringFromIndex:5] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (pat.length == 0) { tan_sendRsp(fd, @"用法: !grep <关键词>，过滤上一条命令输出（如先 !ivars 0x... 再 !grep shortcutItems）"); return; }
        if (tan_lastCmd.length == 0 || tan_lastCommandOutput.length == 0) {
            tan_sendRsp(fd, @"还没有可过滤的上一条命令输出");
            return;
        }
        NSString *all = tan_lastCommandOutput;
        if (all.length == 0) { tan_sendRsp(fd, @"(上一条命令无输出)"); return; }
        NSArray *lines = [all componentsSeparatedByString:@"\n"];
        NSMutableArray *hits = [NSMutableArray array];
        if (tan_lastCommandOutputTruncated) {
            [hits addObject:
                @"⚠ 上一条输出达到缓存上限，只有前段内容可被过滤"];
        }
        for (NSString *line in lines) {
            if ([line localizedCaseInsensitiveContainsString:pat]) [hits addObject:line];
        }
        if (hits.count == 0) tan_sendRsp(fd, [NSString stringWithFormat:@"(无匹配 \"%@\")", pat]);
        else tan_sendRsp(fd, [hits componentsJoinedByString:@"\n"]);
        return;
    }
    // 每条新命令开始新的输出缓存；!grep 本身不替换上一条命令。
    tan_lastCmd = raw;
    tan_lastCommandOutput = [NSMutableString string];
    tan_lastCommandOutputTruncated = NO;
    tan_captureCommandOutput = YES;
    TANREBeginCommand(raw);

    NSString *reResponse = nil;
    NSString *reRewritten = nil;
    TANREResult reResult = TANREHandleCommand(raw, &reResponse, &reRewritten);
    if (reResult == TANREResultHandled) {
        tan_sendRsp(fd, reResponse ?: @"(空)");
        return;
    }
    if (reResult == TANREResultRewrite) {
        raw = reRewritten ?: raw;
    }
    // !idx - 复刻索引：按类/selector 查原版声明签名、RVA 与是否已复刻，并做 ABI 比对。
    if ([raw hasPrefix:@"!idx"]) {
        NSString *response = TANIdxHandleCommand(raw);
        tan_sendRsp(fd, response.length ? response : @"(空)");
        return;
    }

    // !hook / !unhook 直接命令与 !re trace 等重写命令都先经过证据记录入口，
    // 再由 TANHookConsole 写响应；否则 evidence 活动时输出没有 pending record 可落盘。
    if (([raw hasPrefix:@"!hook"] || [raw hasPrefix:@"!unhook"]) &&
        TANHookHandleCommand(fd, raw)) {
        return;
    }
    if ([raw hasPrefix:@"!token"]) {
        NSString *arg = [[raw substringFromIndex:6] stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (arg.length == 0) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"当前调试令牌: %@\n用法: !token <新令牌>（立即生效，全部控制台同步）", tan_debugToken()]);
            return;
        }
        if (arg.length < 1 || [arg rangeOfString:@" "].location != NSNotFound) {
            tan_sendRsp(fd, @"❌ 令牌不能含空格"); return;
        }
        CFPreferencesSetAppValue(CFSTR("debugAuthToken"), (__bridge CFPropertyListRef)arg,
                                 CFSTR("com.tanyou.opendebug.settings"));
        CFPreferencesAppSynchronize(CFSTR("com.tanyou.opendebug.settings"));
        tan_sendRsp(fd, [NSString stringWithFormat:@"✅ 调试令牌已改为 \"%@\"（立即生效，全部控制台同步）", arg]);
        return;
    }

    // 内部 RPC：插件承接控制面转发的进程内能力；不写 syslog、不进旧命令输出缓存。
    if ([raw hasPrefix:ODChannelRPCPrefix]) {
        NSString *response = ODPluginHandleRPCCommand(raw);
        tan_writeResponseFrame(fd, response.length ? response : @"{}");
        return;
    }

    // 相同功能收敛到 odebugd：旧命令文本原样转发，插件只保留上下文相关命令。
    if (ODPluginForwardCanonicalCommand(fd, raw)) return;

    if (tan_cmd_open(fd, raw)) return;
    if (tan_cmd_screen(fd, raw)) return;
    if (tan_cmd_shot(fd, raw)) return;
    if (tan_cmd_hid(fd, raw)) return;
    if (tan_cmd_touch(fd, raw)) return;
    if (tan_cmd_text(fd, raw)) return;
    if (tan_cmd_key(fd, raw)) return;
    if (tan_cmd_notify(fd, raw)) return;
    if (tan_cmd_mem(fd, raw)) return;
    if (tan_cmd_vc(fd, raw)) return;
    if (tan_cmd_front(fd, raw)) return;
    if (tan_cmd_vcapp(fd, raw)) return;
    if (tan_cmd_icons(fd, raw)) return;
    if (tan_cmd_class(fd, raw)) return;
    if (tan_cmd_inheritance(fd, raw)) return;
    if (tan_cmd_ivars(fd, raw)) return;
    if (tan_cmd_process(fd, raw)) return;
    if (tan_cmd_apps(fd, raw)) return;
    if (tan_cmd_bundle(fd, raw)) return;
    if (tan_cmd_icon(fd, raw)) return;
    if (tan_cmd_dump(fd, raw)) return;
    if (tan_cmd_eval(fd, raw)) return;
    if (tan_cmd_shorthand(fd, raw)) return;
    tan_sendRsp(fd, @"未知命令");
}


#ifndef TAN_NO_CONSOLE
__attribute__((constructor)) void TANDebugConsoleStart(void) {
    // Darwin 通知监听必须在**所有被注入进程**注册（!front/!vcapp 靠它让目标 App 打印视图树）。
    // 注意：必须在下面的 SpringBoard 早退之前——否则 App 进程一个监听器都注册不上
    // （1.0.148 之前的 bug：注册调用漏了，WLAN 下视图树回传一直没触发过）。
    TANVCDumpRegisterDarwinListener();
    // 探针：每个被注入进程加载时向 odebugd(4322) 报到一次，验证 App→daemon 通道
    {
        NSString *bid = [NSBundle mainBundle].bundleIdentifier
                        ?: [NSProcessInfo processInfo].processName;
        tan_sendVcDumpToDaemon([NSString stringWithFormat:
            @"[ctor] %@ 已加载 ODebug.dylib (pid=%@)", bid,
            [NSString stringWithFormat:@"%d", getpid()]]);
    }
    // 只在 SpringBoard 进程启动 TCP 服务（插件为全进程注入，其他进程不应绑 4321）
    if (![[[NSProcessInfo processInfo] processName] isEqualToString:@"SpringBoard"]) return;
    NSLog(@"[TANConsole] 启动...");
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        int s = socket(AF_INET, SOCK_STREAM, 0);
        if (s < 0) { NSLog(@"[TANConsole] socket失败"); return; }
        int opt = 1;
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));
        struct sockaddr_in a = {0};
        a.sin_len = sizeof(a);
        a.sin_family = AF_INET;
        BOOL bindAll = NO;   // 偏好 debugBindAll=1 ⇒ 4321 也监听所有网卡（WLAN 直连，token 鉴权）
        {
            CFStringRef domain = CFSTR("com.tanyou.opendebug.settings");
            CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("debugBindAll"), domain);
            if (v && [(__bridge id)v isKindOfClass:[NSNumber class]]) bindAll = [(__bridge NSNumber *)v boolValue];
            if (v) CFRelease(v);
        }
        // 与 odebugd 同一道边界：默认令牌 opendebug 绝不对外监听。设置页/守护进程已拒绝 WLAN 时，
        // 插件侧 4321 也必须降级回回环，否则同网段仍可用出厂令牌驱动 SpringBoard。
        if (bindAll && [tan_debugToken() isEqualToString:@"opendebug"]) {
            bindAll = NO;
            NSLog(@"[TANConsole] ⚠️ 拒绝 WLAN 直连：仍在使用默认令牌 opendebug，4321 已降级为仅回环。请先在 ODebug 设置页改成自定义令牌");
        }
        a.sin_addr.s_addr = bindAll ? htonl(INADDR_ANY) : inet_addr("127.0.0.1");
        a.sin_port = htons(4321);
        if (bind(s, (struct sockaddr *)&a, sizeof(a)) < 0) {
            NSLog(@"[TANConsole] bind失败"); close(s); return;
        }
        if (listen(s, 5) < 0) { NSLog(@"[TANConsole] listen失败"); close(s); return; }
        NSLog(@"[TANConsole] ✅ 已启动 (端口4321)");
        while (1) {
            struct sockaddr_in ca; socklen_t cl = sizeof(ca);
            int c = accept(s, (struct sockaddr *)&ca, &cl);
            if (c < 0) continue;
            int one = 1;
            // A console peer may disappear while a large reply is in flight.
            // Never let that write raise SIGPIPE in SpringBoard.
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            tan_resetGrepCache();
            // 傻瓜式欢迎提示（不关闭连接，客户端先看到再输入）
            const char *welcome = "\033[34mODebug 调试控制台\033[0m: 输入 help 看命令菜单（可连续输入多条）\n";
            write(c, welcome, strlen(welcome));

            // 交互式会话：保留原始字节直到 LF 才解码。TCP 可在任意位置拆包，
            // 包括中文字或 JSON 注释里的多字节 UTF-8 序列中间；按每个 read
            // 单独解码会把两块都丢掉，连换行也永远到不了命令分发层。
            ODByteLineBuffer *inbox = [[ODByteLineBuffer alloc]
                initWithMaxLineBytes:65536];
            char tmp[4096];
            // 空闲 30 分钟自动断开：本控制台是单线程串行服务，防止一个客户端永久占住 4321
            struct timeval tv = { .tv_sec = 1800, .tv_usec = 0 };
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            while (1) {
                ssize_t n = read(c, tmp, sizeof(tmp));
                if (n < 0 && errno == EINTR) continue;
                if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                    tan_captureCommandOutput = NO;
                    tan_sendRsp(c, @"会话空闲超时（30 分钟无输入），已断开");
                    break;
                }
                if (n <= 0) break;                    // 客户端关闭/出错 → 结束会话
                NSUInteger discardedBefore = inbox.discardedLineCount;
                NSArray<NSData *> *lines =
                    [inbox appendBytes:(const uint8_t *)tmp length:(NSUInteger)n];
                if (inbox.discardedLineCount != discardedBefore) {
                    tan_captureCommandOutput = NO;
                    tan_sendRsp(c, @"输入过长（>64KB 无换行），已丢弃该段");
                }
                for (NSData *frame in lines) {
                    NSString *line = [[NSString alloc] initWithData:frame
                                                           encoding:NSUTF8StringEncoding];
                    if (!line) {
                        tan_captureCommandOutput = NO;
                        tan_sendRsp(c, @"输入不是有效的 UTF-8，已丢弃该行（命令未执行）");
                        continue;
                    }
                    line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (line.length == 0) continue;
                    NSString *cmd = tan_authParse(line);
                    if (cmd.length == 0) {
                        tan_captureCommandOutput = NO;
                        tan_sendRsp(c, @"未认证: 请发送 AUTH <token> <命令>；输入 help 看菜单");
                        continue;
                    }
                    NSLog(@"[TANConsole] << %@", cmd);
                    // 兜底：命令实现里漏掉的 NSException 不能把 SpringBoard 带走（SIGSEGV 挡不住，靠各命令自查）
                    @try {
                        TANDebugConsoleEvaluateCommand(c, cmd);
                    } @catch (NSException *e) {
                        NSLog(@"[TANConsole] 命令异常: %@", e);
                        tan_captureCommandOutput = NO;
                        tan_sendRsp(c, [NSString stringWithFormat:@"命令执行异常: %@", e.reason ?: e.name]);
                    }
                }
            }
            tan_resetGrepCache();
            close(c);
        }
    });
}
#endif
