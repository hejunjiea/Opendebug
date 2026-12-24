//
//  TANDebugVCDump.m
//  实现：沿 nextResponder 链找 view 的控制器；递归输出视图树；注册 Darwin 通知触发 dump。
//

#import "TANDebugVCDump.h"
#import <sys/socket.h>
#import <netinet/in.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import "TANWindowStateEvidence.h"

static const NSUInteger TANVCMaxNodes=4096, TANVCMaxDepth=64, TANVCMaxWindows=64;
static const NSUInteger TANVCMaxBytes=512*1024;
@interface TANVCDumpBudget : NSObject
@property(nonatomic) NSUInteger nodes,windows,bytes;
@property(nonatomic) BOOL truncated;
@property(nonatomic,copy) BOOL (^isCancelled)(void);
@property(nonatomic,strong) NSMutableSet *seen;
@end
@implementation TANVCDumpBudget
@end
static TANVCDumpBudget *tan_newBudget(void) {
    TANVCDumpBudget *b=[TANVCDumpBudget new]; b.seen=[NSMutableSet set]; return b;
}
static BOOL tan_budgetStopped(TANVCDumpBudget *budget) {
    if (budget.isCancelled && budget.isCancelled()) budget.truncated=YES;
    return budget.truncated;
}
static void tan_appendBounded(NSMutableString *out,NSString *line,TANVCDumpBudget *b) {
    if (tan_budgetStopped(b)) return;
    NSUInteger size=[line lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (size>TANVCMaxBytes-64 || b.bytes>TANVCMaxBytes-64-size) { b.truncated=YES; return; }
    [out appendString:line]; b.bytes+=size;
}
static void tan_finishBudget(NSMutableString *out,TANVCDumpBudget *b) {
    if (b.truncated) [out appendString:@"[truncated: VC dump budget]\n"];
}

UIViewController *TANVCDumpViewControllerForView(UIView *view) {
    id responder = view;
    NSMutableSet *seen=[NSMutableSet set];
    for (NSUInteger step=0;responder && step<128;step++) {
        NSValue *identity=[NSValue valueWithNonretainedObject:responder];
        if ([seen containsObject:identity]) break;
        [seen addObject:identity];
        if ([responder isKindOfClass:[UIViewController class]]) return responder;
        responder = [responder nextResponder];
    }
    return nil;
}

static void tan_appendViewTree(UIView *view, NSUInteger depth, NSString *filter, NSMutableString *out,TANVCDumpBudget *budget) {
    if (!view || tan_budgetStopped(budget)) return;
    NSValue *identity=[NSValue valueWithNonretainedObject:view];
    if ([budget.seen containsObject:identity]) return;
    if (budget.nodes>=TANVCMaxNodes || depth>TANVCMaxDepth) { budget.truncated=YES; return; }
    [budget.seen addObject:identity]; budget.nodes++;
    NSString *indent = [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@"  " startingAtIndex:0];
    NSString *clsName = NSStringFromClass([view class]);
    if (filter.length == 0 || [clsName rangeOfString:filter].location != NSNotFound) {
        UIViewController *vc = TANVCDumpViewControllerForView(view);
        if (tan_budgetStopped(budget)) return;
        CGRect f = view.frame;
        NSString *line=[NSString stringWithFormat:@"%@<%@> %p frame=(%.0f,%.0f,%.0f,%.0f) -> %@ %p\n",
         indent, clsName, view, f.origin.x, f.origin.y, f.size.width, f.size.height,
         vc ? NSStringFromClass([vc class]) : @"(无控制器)", vc ? (__bridge void *)vc : NULL];
        tan_appendBounded(out,line,budget);
    }
    if (tan_budgetStopped(budget)) return;
    NSArray<UIView *> *children=[view.subviews copy];
    if (depth==TANVCMaxDepth && children.count) { budget.truncated=YES; return; }
    for (UIView *sub in children) {
        if (tan_budgetStopped(budget)) break;
        tan_appendViewTree(sub, depth + 1, filter, out,budget);
    }
}

NSString *TANVCDumpKeyWindowToStringFilteredWithCancellation(NSString *filter, BOOL (^isCancelled)(void)) {
    TANVCDumpBudget *budget=tan_newBudget();budget.isCancelled=isCancelled;
    NSMutableString *result = [NSMutableString string];
    if (tan_budgetStopped(budget)) { tan_finishBudget(result,budget);return result; }
    UIApplication *app=[UIApplication sharedApplication];
    UIWindow *keyWindow = app.keyWindow;
    if (!keyWindow) keyWindow = [[app.windows copy] firstObject];
    if (keyWindow) {
        tan_appendBounded(result,[NSString stringWithFormat:@"keyWindow: %@ %@\n", NSStringFromClass([keyWindow class]), NSStringFromCGRect(keyWindow.frame)],budget);
        budget.windows=1;
        tan_appendViewTree(keyWindow, 0, filter ?: @"", result,budget);
    } else {
        tan_appendBounded(result,@"(无 keyWindow)\n",budget);
    }
    tan_finishBudget(result,budget);
    return result;
}

NSString *TANVCDumpKeyWindowToStringFiltered(NSString *filter) {
    return TANVCDumpKeyWindowToStringFilteredWithCancellation(filter,nil);
}

NSString *TANVCDumpKeyWindowToString(void) {
    return TANVCDumpKeyWindowToStringFiltered(@"");
}

/// 遍历所有 window（含悬浮窗/overlay）；每个 window 标头 + 视图树。
/// 带 filter 时只输出含匹配 view 的 window（空 window 整段跳过，减少刷屏）
NSString *TANVCDumpAllWindowsToStringFilteredWithCancellation(NSString *filter, BOOL (^isCancelled)(void)) {
    NSMutableString *result = [NSMutableString string];
    TANVCDumpBudget *budget=tan_newBudget();budget.isCancelled=isCancelled;
    if (tan_budgetStopped(budget)) { tan_finishBudget(result,budget);return result; }
    NSArray<UIWindow *> *windows = [[UIApplication sharedApplication].windows copy];
    if (!windows.count) return @"(无 window)";
    for (UIWindow *w in windows) {
        if (tan_budgetStopped(budget)) break;
        NSValue *identity=[NSValue valueWithNonretainedObject:w];
        if ([budget.seen containsObject:identity]) continue;
        if (budget.windows>=TANVCMaxWindows) { budget.truncated=YES; break; }
        budget.windows++;
        // 先采根头部，后续即使树遍历取消也不再读取UIKit字段。
        NSString *header=[NSString stringWithFormat:@"[window] %@ %@\n", NSStringFromClass([w class]), NSStringFromCGRect(w.frame)];
        NSMutableString *sub = [NSMutableString string];
        tan_appendViewTree(w, 0, filter ?: @"", sub,budget);
        if (sub.length == 0) continue;   // 过滤模式下无匹配 → 跳过整个 window
        NSUInteger size=[header lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (budget.bytes>TANVCMaxBytes-64-size) { budget.truncated=YES; break; }
        [result appendString:header]; [result appendString:sub]; budget.bytes+=size;
    }
    tan_finishBudget(result,budget);
    return result;
}

NSString *TANVCDumpAllWindowsToStringFiltered(NSString *filter) {
    return TANVCDumpAllWindowsToStringFilteredWithCancellation(filter,nil);
}

/// 沿 presented / 容器链找最上层控制器（KVC 读 topViewController/selectedViewController 避免 performSelector warning）
static UIViewController *tan_topViewController(UIViewController *vc) {
    UIViewController *cur = vc;
    int guard = 0;
    while (cur && guard++ < 30) {
        UIViewController *next = nil;
        @try {
            if (cur.presentedViewController) {
                next = cur.presentedViewController;
            } else if ([cur respondsToSelector:@selector(topViewController)]) {          // UINavigationController
                id t = [cur valueForKey:@"topViewController"];
                if (t && t != cur) next = t;
            } else if ([cur respondsToSelector:@selector(selectedViewController)]) {      // UITabBarController
                id t = [cur valueForKey:@"selectedViewController"];
                if (t && t != cur) next = t;
            } else if ([cur respondsToSelector:@selector(childViewControllers)]) {        // 通用容器
                id ch = [cur valueForKey:@"childViewControllers"];
                if ([ch isKindOfClass:[NSArray class]] && [ch count]) next = [ch lastObject];
            }
        } @catch (NSException *e) {}
        if (!next || next == cur) break;
        cur = next;
    }
    return cur;
}

/// 只输出最上层控制器：类名 + 内存地址
NSString *TANVCDumpTopViewControllerString(void) {
    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    if (!window) window = [UIApplication sharedApplication].windows.firstObject;
    UIViewController *top = tan_topViewController(window.rootViewController);
    if (top) {
        // 类名青色 + 地址黄色（控制台终端显示用；syslog 里 ANSI 会乱码，跨进程用 Plain 版）
        return [NSString stringWithFormat:@"Top: \033[36m%@\033[0m \033[33m%p\033[0m", NSStringFromClass([top class]), top];
    }
    return @"(无 rootViewController)";
}

/// 不带颜色的最上层控制器（App 跨进程 dump 到 syslog 用，避免 ANSI 码乱码）
#ifndef TAN_VCDUMP_TESTING
static NSString *tan_topViewControllerPlainString(void) {
    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    if (!window) window = [UIApplication sharedApplication].windows.firstObject;
    UIViewController *top = tan_topViewController(window.rootViewController);
    if (top) {
        return [NSString stringWithFormat:@"Top: %@ %p", NSStringFromClass([top class]), top];
    }
    return @"(无 rootViewController)";
}

/// 是否有可见 UI（keyWindow + rootViewController 都存在）——过滤后台进程
static BOOL tan_hasVisibleUI(void) {
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    if (!w) w = [UIApplication sharedApplication].windows.firstObject;
    if (!w) return NO;
    return tan_topViewController(w.rootViewController) != nil;
}

/// 把 dump 文本回传给 odebugd(4322)（WLAN 下 Mac 没有 idevicesyslog，靠这个通道显示）
/// 异步后台发，失败静默（daemon 不在也无所谓，syslog 里仍有 NSLog 的那份）
void tan_sendVcDumpToDaemon(NSString *text) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) return;
        struct sockaddr_in a = {0};
        a.sin_family = AF_INET;
        a.sin_port = htons(4322);
        a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        struct timeval tv = {2, 0};
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, (struct sockaddr *)&a, sizeof(a)) == 0) {
            // 协议=单行 "VCDUMP <base64(文本)>"：daemon 按行解析，多行裸文本会被截断（只留第一行）
            NSData *raw = [text dataUsingEncoding:NSUTF8StringEncoding];
            NSString *msg = [NSString stringWithFormat:@"VCDUMP %@\n", [raw base64EncodedStringWithOptions:0]];
            const char *p = msg.UTF8String;
            size_t left = strlen(p);
            while (left > 0) {
                ssize_t w = write(fd, p, left);
                if (w <= 0) break;
                p += w; left -= w;
            }
        }
        close(fd);
    });
}

/// Darwin 通知回调：把当前进程的视图树打印到 syslog（[open] 前缀，供 idevicesyslog grep）
/// 只响应前台且有 UI 的 App，避免后台进程（如 mapspushd）产生噪音。
/// 仅主线程捕获前台状态与 UIKit 树；捕获完成后再发送文本。
static void tan_dumpVCNotification(CFNotificationCenterRef c, void *observer, CFStringRef name,
                                   const void *object, CFDictionaryRef userInfo) {
    NSString *tree=TANEvidenceCaptureOnMain(^NSString *(BOOL (^isCancelled)(void)) {
        if (isCancelled() || [UIApplication sharedApplication].applicationState != UIApplicationStateActive || !tan_hasVisibleUI()) return @"";
        return TANVCDumpKeyWindowToStringFilteredWithCancellation(@"",isCancelled);
    },2.0);
    if (!tree.length || [tree hasPrefix:@"{\"status\":"]) return;
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"?";
    NSLog(@"[open] /VCDump [%@]:\n%@", bid, tree);
    tan_sendVcDumpToDaemon([NSString stringWithFormat:@"VCDump [%@]:\n%@", bid, tree]);
}

/// Darwin 通知回调：只打印最上层控制器（类名 + 内存地址），只响应前台且有 UI 的 App
static void tan_dumpVCTopNotification(CFNotificationCenterRef c, void *observer, CFStringRef name,
                                      const void *object, CFDictionaryRef userInfo) {
    NSString *s=TANEvidenceCaptureOnMain(^NSString *(BOOL (^isCancelled)(void)) {
        if (isCancelled() || [UIApplication sharedApplication].applicationState != UIApplicationStateActive || !tan_hasVisibleUI()) return @"";
        return tan_topViewControllerPlainString();
    },2.0);
    if (!s.length || [s hasPrefix:@"{\"status\":"]) return;
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"?";
    NSLog(@"[open] /VCDumpTop [%@]:\n%@", bid, s);
    tan_sendVcDumpToDaemon([NSString stringWithFormat:@"VCDumpTop [%@]:\n%@", bid, s]);
}

/// dump 单个类的完整结构（继承/协议/属性/实例方法/类方法）
static NSString *tan_classDumpString(Class cls) {
    NSMutableString *r = [NSMutableString string];
    [r appendFormat:@"\n#pragma mark - %@\n", NSStringFromClass(cls)];
    NSMutableArray *chain = [NSMutableArray array];
    Class c = cls;
    while (c) { [chain addObject:NSStringFromClass(c)]; c = [c superclass]; }
    [r appendFormat:@"继承: %@\n", [chain componentsJoinedByString:@" → "]];
    unsigned int n = 0;
    Protocol *__unsafe_unretained *protos = class_copyProtocolList(cls, &n);
    if (n > 0) {
        [r appendString:@"协议: "];
        for (unsigned int i = 0; i < n; i++) [r appendFormat:@"%@ ", NSStringFromProtocol(protos[i])];
        [r appendString:@"\n"];
    }
    free(protos);
    objc_property_t *props = class_copyPropertyList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        [r appendFormat:@"@property (%@) %@;\n",
            [NSString stringWithUTF8String:property_getAttributes(props[i])],
            [NSString stringWithUTF8String:property_getName(props[i])]];
    }
    free(props);
    Method *methods = class_copyMethodList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        [r appendFormat:@"- %@\n", NSStringFromSelector(method_getName(methods[i]))];
    }
    free(methods);
    Method *cm = class_copyMethodList(object_getClass(cls), &n);
    for (unsigned int i = 0; i < n; i++) {
        [r appendFormat:@"+ %@\n", NSStringFromSelector(method_getName(cm[i]))];
    }
    free(cm);
    return r;
}

/// 在当前进程 dump 属于自己的类到 tmp 文件（由注入目标 App 收到通知后调用）
static void tan_dumpOwnClassesToFile(void) {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"?";
    // 用 bundlePath 前缀匹配类镜像（镜像路径 = bundlePath/可执行文件），比 hasSuffix 可靠
    NSString *bundlePath = [NSBundle mainBundle].bundlePath;
    if (!bundlePath.length) { NSLog(@"[open] /ClassDump [%@]: 无法确定 bundle 路径", bid); return; }

    // 写目录 classdump_<bid>/，每个类一个文件（方便电脑上按类名查看）
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"classdump_%@", bid]];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dir error:nil];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSInteger clsCount = 0;
    unsigned int total = 0;
    Class *classes = objc_copyClassList(&total);
    if (classes) {
        for (unsigned int i = 0; i < total; i++) {
            @try {
                const char *img = class_getImageName(classes[i]);
                if (img) {
                    NSString *imgStr = [NSString stringWithUTF8String:img];
                    // 只 dump App 主二进制（在 bundle 内且不在 Frameworks 子目录），避免 5 万+ 框架类
                    if ([imgStr hasPrefix:bundlePath] && [imgStr rangeOfString:@"/Frameworks/"].location == NSNotFound) {
                        NSString *clsName = NSStringFromClass(classes[i]);
                        NSString *file = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.txt", clsName]];
                        [tan_classDumpString(classes[i]) writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
                        clsCount++;
                    }
                }
            } @catch (NSException *e) {}
        }
        free(classes);
    }
    NSLog(@"[open] /ClassDump [%@]: 已 dump %ld 个类 → %@/", bid, (long)clsCount, dir);
}

/// Darwin 通知回调：App 在自己进程里 dump 自己的类到文件（跨进程，由 !dump 触发）
static void tan_dumpClassesNotification(CFNotificationCenterRef c, void *observer, CFStringRef name,
                                        const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        tan_dumpOwnClassesToFile();
    });
}

void TANVCDumpRegisterDarwinListener(void) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        tan_dumpVCNotification, CFSTR("com.tanyou.open/dumpVC"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        tan_dumpVCTopNotification, CFSTR("com.tanyou.open/dumpVCTop"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
        tan_dumpClassesNotification, CFSTR("com.tanyou.open/dumpClasses"), NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
#endif
