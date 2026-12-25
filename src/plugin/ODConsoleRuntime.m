#import "ODConsoleInternal.h"


// 给消息包一层颜色
NSString *tan_clr(NSString *color, NSString *msg) {
    return [NSString stringWithFormat:@"%@%@%@", color, msg, CLR_RESET];
}

/// 判断指针是否落在进程已映射的可读内存区。
/// 用途：!ivars / !mem read 在 dereference 前先校验，防止读悬垂指针 → SIGSEGV → 安全模式。
/// @try/@catch 挡不住 SIGSEGV（信号异常不是 NSException），必须靠这个前置检查。
BOOL tan_isReadableAddress(const void *ptr) {
    if (!ptr) return NO;
    vm_address_t addr = (vm_address_t)(uintptr_t)ptr;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objName;
    kern_return_t kr = vm_region_64(mach_task_self(), &addr, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &objName);
    if (kr != KERN_SUCCESS) return NO;
    return (info.protection & VM_PROT_READ) != 0;
}

/// 判断 [ptr, ptr+len) 是否落在进程已映射的内存区内。
/// 用途：!mem write 在写入前先确认目标已映射——往未映射地址写会直接 SIGSEGV 打死 SpringBoard。
/// 注意：只读页不在这里拒绝，交给调用方用 vm_protect 提权，提权失败再拒。
BOOL tan_isMappedRange(const void *ptr, size_t len) {
    if (!ptr || len == 0) return NO;
    vm_address_t addr = (vm_address_t)(uintptr_t)ptr;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objName;
    kern_return_t kr = vm_region_64(mach_task_self(), &addr, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &objName);
    if (kr != KERN_SUCCESS) return NO;
    // vm_region_64 会把 addr 改写成区域起始地址，所以用改写后的起点 + 区域长度判断整段是否越界
    uintptr_t start = (uintptr_t)addr, want = (uintptr_t)ptr;
    if (want + len < want) return NO;            // 地址回绕
    return want + len <= start + size;
}

/// 判断类是否来自系统框架（镜像路径在 /System/ 或 /usr/lib/）。
/// 用途：!ivars 默认跳过系统类，只显示插件自定义类的 ivar，避免 UIView 几百个系统 ivar 刷屏。
/// KVO 包装类（NSKVONotifying_*）动态生成、image 可能为 nil，返回 NO 让上层继续收集。
BOOL tan_isSystemFrameworkClass(Class cls) {
    const char *img = class_getImageName(cls);
    if (!img) return NO;
    NSString *path = [NSString stringWithUTF8String:img];
    return [path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/lib/"];
}


NSString *tan_frontmostBundleId(void) {
    NSString *bid = nil;
    @try {
        id workspace = [NSClassFromString(@"LSApplicationWorkspace") valueForKey:@"defaultWorkspace"];
        if (workspace) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            id front = [workspace performSelector:@selector(frontmostApplication)];
#pragma clang diagnostic pop
            if (front) {
                id v = [front valueForKey:@"applicationIdentifier"];
                if (!v) v = [front valueForKey:@"bundleIdentifier"];
                bid = v;
            }
        }
    } @catch (NSException *e) {}
    if (!bid.length) {   // 兜底：UIApplication 私有方法
        @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            id app = [[UIApplication sharedApplication] performSelector:@selector(_accessibilityFrontMostApplication)];
#pragma clang diagnostic pop
            if (app) bid = [app valueForKey:@"bundleIdentifier"];
        } @catch (NSException *e) {}
    }
    if (!bid.length) NSLog(@"[TANConsole] 前台App识别失败");
    return bid;
}

/// dump 单个类的完整结构（继承/协议/属性/实例方法/类方法）——用于 dylib dump
NSString *tan_classDumpString(Class cls) {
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

/// 解析并执行调试命令。
/// 独立符号供主机回归编译同一条路由；不扩大头文件公开接口。

static NSMutableArray<NSString *> *tan_notifyWatchNames = nil;
static NSMutableArray<NSString *> *tan_notifyEvents = nil;

static NSString *tan_notifyTimestamp(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm local;
    localtime_r(&tv.tv_sec, &local);
    char buffer[64];
    snprintf(buffer, sizeof(buffer), "%04d-%02d-%02d %02d:%02d:%02d.%06d",
             local.tm_year + 1900, local.tm_mon + 1, local.tm_mday,
             local.tm_hour, local.tm_min, local.tm_sec, (int)tv.tv_usec);
    return @(buffer);
}

/// Darwin 通知只读观察。用途：F01 在同一 SpringBoard PID 内确认 Preferences
/// 发出的 updated/respring 名称是否真正到达，而不是从 selector 或写入文件推断。
static void tan_notifyCallback(
    CFNotificationCenterRef center,
    void *observer,
    CFNotificationName name,
    const void *object,
    CFDictionaryRef userInfo
) {
    (void)center;
    (void)observer;
    (void)object;
    (void)userInfo;
    @autoreleasepool {
        NSString *notificationName = (__bridge NSString *)name;
        if (!notificationName.length) return;
        @synchronized (tan_notifyEvents) {
            if (!tan_notifyEvents) tan_notifyEvents = [NSMutableArray array];
            [tan_notifyEvents addObject:[NSString stringWithFormat:@"%@ %@",
                                        tan_notifyTimestamp(), notificationName]];
            if (tan_notifyEvents.count > 500) {
                [tan_notifyEvents removeObjectAtIndex:0];
            }
        }
    }
}

NSString *tan_notifyCommand(NSString *argument) {
    NSString *trimmed = [argument stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<NSString *> *parts = [[trimmed componentsSeparatedByString:@" "]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (parts.count == 0 || [parts[0] isEqualToString:@"list"]) {
        @synchronized (tan_notifyWatchNames) {
            return tan_notifyWatchNames.count
                ? [tan_notifyWatchNames componentsJoinedByString:@"\n"]
                : @"(未观察 Darwin 通知)";
        }
    }
    if ([parts[0] isEqualToString:@"watch"] && parts.count == 2 &&
        parts[1].length <= 255) {
        NSString *name = parts[1];
        @synchronized (tan_notifyWatchNames) {
            if (!tan_notifyWatchNames) tan_notifyWatchNames = [NSMutableArray array];
            if ([tan_notifyWatchNames containsObject:name]) {
                return [NSString stringWithFormat:@"已观察 %@", name];
            }
            [tan_notifyWatchNames addObject:name];
        }
        // 注册失败在当前公开 API 没有可靠错误返回值；先记录启动事件，后续 log
        // 是否存在实际投递仍由回调证据决定。
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            tan_notifyCallback,
            (__bridge CFStringRef)name,
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        @synchronized (tan_notifyEvents) {
            if (!tan_notifyEvents) tan_notifyEvents = [NSMutableArray array];
            [tan_notifyEvents addObject:[NSString stringWithFormat:
                @"%@ WATCH-START %@", tan_notifyTimestamp(), name]];
        }
        return [NSString stringWithFormat:@"OK: 观察 Darwin 通知 %@", name];
    }
    if ([parts[0] isEqualToString:@"log"]) {
        NSInteger lines = -1;
        if (parts.count > 1) lines = MAX(0, parts[1].integerValue);
        @synchronized (tan_notifyEvents) {
            if (!tan_notifyEvents.count) return @"(无 Darwin 通知事件)";
            NSArray<NSString *> *values = tan_notifyEvents;
            NSUInteger sessionStart = 0;
            for (NSUInteger index = values.count; index > 0; index--) {
                if ([values[index - 1] containsString:@" WATCH-START "]) {
                    sessionStart = index - 1;
                    break;
                }
            }
            if (sessionStart > 0) {
                values = [values subarrayWithRange:
                    NSMakeRange(sessionStart, values.count - sessionStart)];
            }
            if (lines > 0 && values.count > (NSUInteger)lines) {
                values = [values subarrayWithRange:
                    NSMakeRange(values.count - (NSUInteger)lines, (NSUInteger)lines)];
            }
            return [values componentsJoinedByString:@"\n"];
        }
    }
    if ([parts[0] isEqualToString:@"clear"]) {
        NSArray<NSString *> *names = nil;
        @synchronized (tan_notifyWatchNames) {
            names = [tan_notifyWatchNames copy] ?: @[];
            [tan_notifyWatchNames removeAllObjects];
        }
        CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
        for (NSString *name in names) {
            CFNotificationCenterRemoveObserver(
                center, NULL, (__bridge CFStringRef)name, NULL);
        }
        @synchronized (tan_notifyEvents) {
            [tan_notifyEvents removeAllObjects];
        }
        return [NSString stringWithFormat:@"OK: 已清除 %lu 个 Darwin 观察",
                (unsigned long)names.count];
    }
    return @"用法: !notify watch <Darwin名称> | list | log [行数] | clear";
}
