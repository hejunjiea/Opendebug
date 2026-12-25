#import "ODConsoleInternal.h"

BOOL tan_cmd_vc(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!vc"] || [raw hasPrefix:@"!vc "]) {
        NSString *filter = raw.length > 3
            ? [[raw substringFromIndex:4] stringByTrimmingCharactersInSet:
               NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
        // 前台身份与完整视图树在同一次主线程采样中读取；其他命令不触碰UIKit。
        NSString *result = TANEvidenceCaptureOnMain(^NSString *(BOOL (^isCancelled)(void)) {
            if (isCancelled()) return @"FAIL: main-thread-cancelled";
            NSString *frontBid = tan_frontmostBundleId();
            NSString *hint = frontBid.length
                ? [NSString stringWithFormat:@"[SpringBoard视图树] 当前前台App: %@\n", frontBid]
                : @"[SpringBoard视图树]\n";
            if (isCancelled()) return @"FAIL: main-thread-cancelled";
            NSString *tree = [filter isEqualToString:@"top"]
                ? TANVCDumpTopViewControllerString()
                : TANVCDumpAllWindowsToStringFilteredWithCancellation(filter,isCancelled);
            return [hint stringByAppendingString:tree.length ? tree : @"(空)"];
        }, 2.0);
        tan_sendRsp(fd, result);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_front(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!front"] || [raw hasPrefix:@"!front "]) {
        NSString *frontBid = tan_frontmostBundleId();
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.tanyou.open/dumpVCTop"), NULL, NULL, YES);
        if (frontBid.length) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"已让前台 App %@ 打印最上层控制器，用 idevicesyslog | grep -A 5 VCDumpTop 查看", frontBid]);
        } else {
            tan_sendRsp(fd, @"已广播 dumpVCTop（前台 App 会响应），用 idevicesyslog | grep -A 5 VCDumpTop 查看");
        }
        return YES;
    }
    return NO;
}


BOOL tan_cmd_vcapp(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!vcapp"]) {
        NSString *bid = [[raw substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([bid isEqualToString:@"top"]) {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.tanyou.open/dumpVCTop"), NULL, NULL, YES);
            tan_sendRsp(fd, @"已广播 dumpVCTop（若目标 App 未在前台或未重启注入，请先打开它；用 idevicesyslog | grep -A 5 VCDumpTop 查看）");
            return YES;
        }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR("com.tanyou.open/dumpVC"), NULL, NULL, YES);
        if (bid.length) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"已向 %@ 发送 dumpVC（若目标 App 未在前台或未重启注入，请先打开它；用 idevicesyslog | grep -A 100 VCDump 查看）", bid]);
        } else {
            tan_sendRsp(fd, @"已广播 dumpVC（若目标 App 未在前台或未重启注入，请先打开它；用 idevicesyslog | grep -A 100 VCDump 查看）");
        }
        return YES;
    }
    return NO;
}


BOOL tan_cmd_class(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!class"] || [raw hasPrefix:@"!class "]) {
        NSString *cn = [raw hasPrefix:@"!class "] ? [[raw substringFromIndex:7] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
        if (cn.length == 0) { tan_sendRsp(fd, @"用法: !class <类名>，如 !class UIViewController"); return YES; }
        Class cls = NSClassFromString(cn);
        if (!cls) { tan_sendRsp(fd, [NSString stringWithFormat:@"类 \"%@\" 不存在（Swift 类需带完整命名空间，如 BBPegasusSwift.BBPegasusViewController）", cn]); return YES; }
        NSMutableString *r = [NSMutableString string];
        [r appendFormat:@"\033[34m#pragma mark - %@\033[0m\n\n", cn];

        unsigned int pc = 0;
        objc_property_t *props = class_copyPropertyList(cls, &pc);
        [r appendFormat:@"// %d 个属性\n", pc];
        for (unsigned int i = 0; i < pc; i++) {
            NSString *n = [NSString stringWithUTF8String:property_getName(props[i])];
            NSString *a = [NSString stringWithUTF8String:property_getAttributes(props[i])];
            [r appendFormat:@"@property (%@) %@;\n", a, n];
        }
        free(props);

        unsigned int mc = 0;
        Method *methods = class_copyMethodList(cls, &mc);
        [r appendFormat:@"\n// %d 个实例方法\n", mc];
        for (unsigned int i = 0; i < mc; i++) {
            [r appendFormat:@"- %@\n", NSStringFromSelector(method_getName(methods[i]))];
        }
        free(methods);

        unsigned int cmc = 0;
        Method *cMethods = class_copyMethodList(objc_getMetaClass(cn.UTF8String), &cmc);
        [r appendFormat:@"\n// %d 个类方法\n", cmc];
        for (unsigned int i = 0; i < cmc; i++) {
            [r appendFormat:@"+ %@\n", NSStringFromSelector(method_getName(cMethods[i]))];
        }
        free(cMethods);

        tan_sendRsp(fd, r);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_inheritance(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!inheritance"] || [raw hasPrefix:@"!inheritance "]) {
        NSString *cn = [raw hasPrefix:@"!inheritance "] ? [[raw substringFromIndex:13] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
        if (cn.length == 0) { tan_sendRsp(fd, @"用法: !inheritance <类名>，如 !inheritance UIViewController"); return YES; }
        Class cls = NSClassFromString(cn);
        if (!cls) { tan_sendRsp(fd, [NSString stringWithFormat:@"类 \"%@\" 不存在", cn]); return YES; }
        NSMutableArray *chain = [NSMutableArray array];
        while (cls) { [chain addObject:NSStringFromClass(cls)]; cls = [cls superclass]; }
        tan_sendRsp(fd, tan_clr(CLR_CYAN, [chain componentsJoinedByString:@"  →  "]));
        return YES;
    }
    return NO;
}


BOOL tan_cmd_ivars(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!ivars "]) {
        NSArray *parts = [[raw substringFromIndex:7] componentsSeparatedByString:@" "];
        parts = [parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        BOOL showAll = (parts.count >= 2 && [parts[1] isEqualToString:@"all"]);
        NSString *filter = nil;                       // 可选：只显示名字含关键词的 ivar
        BOOL showDesc = NO;                           // 可选：额外调用对象 description（有风险）
        NSMutableArray *rest = [NSMutableArray arrayWithArray:parts];
        if (rest.count > 1 && [rest[1] isEqualToString:@"all"]) [rest removeObjectAtIndex:1];
        if (rest.count > 1 && [rest[1] isEqualToString:@"desc"]) { showDesc = YES; [rest removeObjectAtIndex:1]; }
        if (rest.count > 1 && [rest[1] isEqualToString:@"all"]) [rest removeObjectAtIndex:1]; // all desc / desc all
        if (rest.count >= 2) filter = rest[1];
        unsigned long long addr = 0;
        NSScanner *sc = [NSScanner scannerWithString:parts[0]]; [sc scanHexLongLong:&addr];
        if (addr == 0) { tan_sendRsp(fd, @"用法: !ivars <对象地址> [all] [desc] [关键词]，如 !ivars 0x10a3d2c00 或 !ivars 0x10a3d2c00 all shortcutItems 或 !ivars 0x10a3d2c00 all desc（desc 会调用对象 description，悬垂对象有崩溃风险）"); return YES; }
        id obj = (__bridge id)(void *)(uintptr_t)addr;
        // 前置校验：悬垂指针/越界地址直接拒绝，绝不 dereference（SIGSEGV 挡不住）
        if (!tan_isReadableAddress((__bridge const void *)obj)) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"地址不可读（悬垂指针，对象可能已释放）: %#llx\n提示: 用当次会话 !vc top 现取的地址，跨会话/重启后旧地址会失效", addr]);
            return YES;
        }
        NSMutableString *r = [NSMutableString stringWithFormat:@"%@ %p 的 ivars%@:\n", NSStringFromClass(object_getClass(obj)), obj, showAll ? @"(全部)" : @"(自定义类)"];
        NSMutableSet *seen = [NSMutableSet set];
        Class cls = object_getClass(obj);
        while (cls) {                                   // 从当前类沿 superclass 链向上收集
            if (!showAll && tan_isSystemFrameworkClass(cls)) break;  // 默认到系统类就停
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(cls, &count);
            for (unsigned int i = 0; i < count; i++) {
                const char *name = ivar_getName(ivars[i]);
                NSString *n = [NSString stringWithUTF8String:name];
                if ([seen containsObject:n]) continue;  // 去重（子类同名覆盖）
                [seen addObject:n];
                if (filter.length > 0 && ![n localizedCaseInsensitiveContainsString:filter]) continue;  // 关键词过滤
                const char *type = ivar_getTypeEncoding(ivars[i]);
                NSString *valStr = @"?";
                @try {
                    // 只用 object_getIvar（按偏移直接读内存，不走 KVC，避免触发私有 getter 崩溃）
                    if (type && type[0] == '@') {
                        id val = object_getIvar(obj, ivars[i]);
                        if (val && !tan_isReadableAddress((__bridge const void *)val)) {
                            valStr = @"(悬垂指针)";     // ivar 里的对象已释放，任何 msgSend 都会崩
                        } else if (!val) {
                            valStr = @"nil";
                        } else {
                            // 地址+类名（安全，只读 isa 不发消息）；description/集合 count 仅 showDesc 时
                            // 注：%p 本身带 0x 前缀，不要再加 0x，否则显示成 0x0x... 会被误抄
                            Class vc = object_getClass(val);   // 纯读 isa，无 msgSend
                            NSString *cn = vc ? NSStringFromClass(vc) : @"?";
                            if (showDesc) {
                                @try {
                                    if ([val isKindOfClass:[NSArray class]] || [val isKindOfClass:[NSDictionary class]] || [val isKindOfClass:[NSSet class]]) {
                                        valStr = [NSString stringWithFormat:@"%p %@ (count=%lu)", val, cn, (unsigned long)[val count]];
                                    } else {
                                        NSString *desc = [NSString stringWithFormat:@"%@", val];
                                        if (desc.length > 150) desc = [[desc substringToIndex:150] stringByAppendingString:@"…(截断)"];
                                        valStr = [NSString stringWithFormat:@"%p %@ = %@", val, cn, desc];
                                    }
                                } @catch (NSException *e2) {
                                    valStr = [NSString stringWithFormat:@"%p %@ (desc 不可读)", val, cn];
                                }
                            } else {
                                valStr = [NSString stringWithFormat:@"%p %@", val, cn];
                            }
                        }
                    } else {
                        valStr = @"(非对象)";
                    }
                } @catch (NSException *e) { valStr = @"(不可读)"; }
                [r appendFormat:@"  %s (%s) = %@\n", name, type, valStr];
            }
            free(ivars);
            cls = class_getSuperclass(cls);
        }
        tan_sendRsp(fd, r);
        return YES;
    }
    return NO;
}


BOOL tan_cmd_process(int fd, NSString *raw) {
    if ([raw isEqualToString:@"!process"] || [raw hasPrefix:@"!process "]) {
        NSProcessInfo *pi = [NSProcessInfo processInfo];
        NSMutableString *r = [NSMutableString string];
        [r appendFormat:@"进程: %@ (pid %d)\n", pi.processName, pi.processIdentifier];
        [r appendFormat:@"bundleId: %@\n", [NSBundle mainBundle].bundleIdentifier ?: @"?"];
        [r appendFormat:@"可执行文件: %@\n", [NSBundle mainBundle].executablePath ?: @"?"];
        [r appendFormat:@"启动参数: %@\n", [pi.arguments componentsJoinedByString:@" "]];
        [r appendFormat:@"系统版本: %@\n", pi.operatingSystemVersionString];
        [r appendFormat:@"运行时长: %.0f 秒\n", pi.systemUptime];
        tan_sendRsp(fd, r);
        return YES;
    }
    return NO;
}
