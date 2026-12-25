#import "ODConsoleInternal.h"

static NSRange _findBracket(NSString *s, NSUInteger start);

static id tan_callClassSelector(NSString *className, NSString *selName) {
    Class cls = NSClassFromString(className);
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(selName);
    if (![cls respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [cls performSelector:sel];
#pragma clang diagnostic pop
}

/// 解析 [Target method] 里的 Target：类名 / sharedManager / contextHost 别名 / 0x实例地址
/// 地址形式解析为对象并做可读性校验（防悬垂指针崩溃），返回 nil 表示无法解析
static id tan_resolveTarget(NSString *name) {
    if ([name isEqualToString:@"sharedManager"]) return tan_callClassSelector(@"TANFloatController", @"sharedManager");
    if ([name isEqualToString:@"contextHost"]) return tan_callClassSelector(@"TANContextHost", @"sharedInstance");
    if ([name hasPrefix:@"0x"] || [name hasPrefix:@"0X"]) {
        unsigned long long addr = 0;
        NSScanner *sc = [NSScanner scannerWithString:name];
        if (![sc scanHexLongLong:&addr] || addr == 0) return nil;
        id obj = (__bridge id)(void *)(uintptr_t)addr;
        if (!tan_isReadableAddress((__bridge const void *)obj)) return nil;  // 悬垂指针拒绝
        return obj;
    }
    return NSClassFromString(name);
}

/// 跳过一段类型编码（支持 @ 对象 / {结构体} / (联合) / [数组] / ^指针 / 单字符），返回下一段位置
static const char *tan_skipType(const char *t) {
    if (!t || !*t) return NULL;
    char c = t[0];
    if (c == '{' || c == '(' || c == '[') {
        char open = c;
        char close = (open == '{') ? '}' : (open == '(') ? ')' : ']';
        int depth = 0; const char *p = t;
        while (*p) {
            if (*p == open) depth++;
            else if (*p == close) { depth--; if (depth == 0) { p++; break; } }
            p++;
        }
        return p;
    }
    if (c == '@') {                       // 对象，可能带 "类名"
        const char *p = t + 1;
        if (*p == '"') { p++; while (*p && *p != '"') p++; if (*p == '"') p++; }
        return p;
    }
    if (c == '^') return tan_skipType(t + 1);
    return t + 1;                         // 单字符类型（v/B/c/Q/:/#/*/f/d…）
}

/// 跳类型 + 后面的偏移数字（编码形如 @28@0:8Q16：返回类型带总大小、每参数带偏移）
static const char *tan_skipTypeAndOffset(const char *t) {
    t = tan_skipType(t);
    if (!t) return NULL;
    while (*t >= '0' && *t <= '9') t++;
    return t;
}

/// 判断 selector 第一个参数是否为对象(@)。返回 NO 表示标量（NSUInteger/BOOL 等）。
/// 用于 !eval 参数分发：标量参数若传 NSNumber 指针会被 objc_msgSend 当数值 → objectAtIndex: 越界崩。
static BOOL tan_firstArgIsObject(id target, SEL s) {
    Method m = class_getInstanceMethod(object_getClass(target), s);
    if (!m) return NO;
    const char *t = method_getTypeEncoding(m);
    if (!t) return NO;
    t = tan_skipTypeAndOffset(t);   // 返回类型 + size
    t = tan_skipTypeAndOffset(t);   // self @0
    t = tan_skipTypeAndOffset(t);   // _cmd :8
    return (t && t[0] == '@');
}

/// 安全调用 selector，并按真实返回 ABI 输出。
/// 旧实现把所有返回值都强转为 id；BOOLEAN/整数返回值 1 随后被
/// objc_retain 解引用，曾导致 SpringBoard 在 0x1 崩溃。
static id tan_invokeResult(id target, SEL s, BOOL hasArgument,
                           id objectArgument, uintptr_t scalarArgument) {
    Method method = class_getInstanceMethod(object_getClass(target), s);
    if (!method) return @"(无此方法)";

    char returnTypeEncoding[256] = {0};
    method_getReturnType(
        method, returnTypeEncoding, sizeof(returnTypeEncoding)
    );
    char returnType = returnTypeEncoding[0];

    if (returnType == 'd') {
        double value = hasArgument
            ? (tan_firstArgIsObject(target, s)
                ? ((double (*)(id, SEL, id))objc_msgSend)(target, s, objectArgument)
                : ((double (*)(id, SEL, uintptr_t))objc_msgSend)(target, s, scalarArgument))
            : ((double (*)(id, SEL))objc_msgSend)(target, s);
        return [NSString stringWithFormat:@"%g", value];
    }
    if (returnType == 'f') {
        float value = hasArgument
            ? (tan_firstArgIsObject(target, s)
                ? ((float (*)(id, SEL, id))objc_msgSend)(target, s, objectArgument)
                : ((float (*)(id, SEL, uintptr_t))objc_msgSend)(target, s, scalarArgument))
            : ((float (*)(id, SEL))objc_msgSend)(target, s);
        return [NSString stringWithFormat:@"%g", value];
    }
    if (returnType == 'v') {
        if (hasArgument) {
            if (tan_firstArgIsObject(target, s))
                ((void (*)(id, SEL, id))objc_msgSend)(target, s, objectArgument);
            else
                ((void (*)(id, SEL, uintptr_t))objc_msgSend)(target, s, scalarArgument);
        } else {
            ((void (*)(id, SEL))objc_msgSend)(target, s);
        }
        return @"(void)";
    }
    if (returnType == '{' || returnType == '(' || returnType == '[') {
        return [NSString stringWithFormat:@"(unsupported aggregate return %c)", returnType];
    }

    uintptr_t raw = hasArgument
        ? (tan_firstArgIsObject(target, s)
            ? (uintptr_t)((id (*)(id, SEL, id))objc_msgSend)(
                target, s, objectArgument)
            : ((uintptr_t (*)(id, SEL, uintptr_t))objc_msgSend)(
                target, s, scalarArgument))
        : ((uintptr_t (*)(id, SEL))objc_msgSend)(target, s);

    switch (returnType) {
        case '@':
        case '#':
            return (__bridge id)(void *)raw;
        case 'B':
            return @((BOOL)raw);
        case 'c':
            return @((char)raw);
        case 'C':
            return @((unsigned char)raw);
        case 's':
            return @((short)raw);
        case 'S':
            return @((unsigned short)raw);
        case 'i':
            return @((int)raw);
        case 'I':
            return @((unsigned int)raw);
        case 'l':
            return @((long)raw);
        case 'L':
            return @((unsigned long)raw);
        case 'q':
            return @((long long)raw);
        case 'Q':
            return @((unsigned long long)raw);
        case '^':
            return [NSString stringWithFormat:@"0x%llx", (unsigned long long)raw];
        case ':':
            return raw
                ? [NSString stringWithUTF8String:sel_getName((SEL)raw)]
                : @"(null SEL)";
        case '*':
            return raw
                ? [NSString stringWithFormat:@"0x%llx", (unsigned long long)raw]
                : @"(null char *)";
        default:
            return [NSString stringWithFormat:
                @"(unsupported return type %c: 0x%llx)",
                returnType, (unsigned long long)raw];
    }
}

/// 判断表达式是否触及只能在主线程处理的 UIKit/CoreAnimation 状态。
///
/// 4321 的控制台命令在 dispatch 后台队列执行。`!eval` 原先直接调用任意
/// Objective-C 方法，`[[SomeView alloc] init]` 会在后台创建隐式
/// CoreAnimation 事务，iOS 17 会以 CA_ASSERT_MAIN_THREAD_TRANSACTIONS abort
/// SpringBoard。这里失败关闭危险表达式，只读视图检查应使用 `!re ui` /
/// `!re ivars` / `!re snapshot`。本函数只做类层级和 selector 词法检查，
/// 不调用目标方法，供主机回归直接验证。
__attribute__((visibility("hidden")))
BOOL TANDebugConsoleEvalExpressionRequiresMainThread(NSString *expression) {
    if (![expression isKindOfClass:[NSString class]] || expression.length == 0) {
        return NO;
    }

    static Class sensitiveClasses[13];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sensitiveClasses[0] = objc_getClass("UIResponder");
        sensitiveClasses[1] = objc_getClass("UIView");
        sensitiveClasses[2] = objc_getClass("UIViewController");
        sensitiveClasses[3] = objc_getClass("UIWindow");
        sensitiveClasses[4] = objc_getClass("UIScene");
        sensitiveClasses[5] = objc_getClass("UIWindowScene");
        sensitiveClasses[6] = objc_getClass("UIApplication");
        sensitiveClasses[7] = objc_getClass("UIGestureRecognizer");
        sensitiveClasses[8] = objc_getClass("UIScreen");
        sensitiveClasses[9] = objc_getClass("CALayer");
        sensitiveClasses[10] = objc_getClass("CAAnimation");
        sensitiveClasses[11] = objc_getClass("UIMenu");
        sensitiveClasses[12] = objc_getClass("NSUserDefaults");
    });

    NSSet<NSString *> *mainThreadSelectors = [NSSet setWithObjects:
        @"alloc", @"allocWithZone:", @"new", @"init",
        @"window", @"windows", @"keyWindow", @"scene", @"connectedScenes",
        @"view", @"viewIfLoaded", @"rootViewController", @"viewController",
        @"mainScreen", @"displayIdentity", @"layer", @"superview", @"subviews",
        @"frame", @"bounds", @"hidden", @"alpha", @"transform",
        @"gestureRecognizers", @"addGestureRecognizer:",
        @"removeGestureRecognizer:", @"addSubview:", @"removeFromSuperview",
        @"layoutIfNeeded", @"setNeedsLayout",
        @"persistentDomainForName:", @"setPersistentDomain:forName:",
        @"CFPreferencesCopyAppValue", @"CFPreferencesSetAppValue",
        @"CFPreferencesAppSynchronize",
        @"presentViewController:animated:completion:",
        @"dismissViewControllerAnimated:completion:", nil];

    NSUInteger index = 0;
    while (index < expression.length) {
        unichar character = [expression characterAtIndex:index];
        BOOL identifierStart =
            (character >= 'A' && character <= 'Z') ||
            (character >= 'a' && character <= 'z') ||
            character == '_' || character == '$';
        if (!identifierStart) {
            index++;
            continue;
        }

        NSUInteger start = index;
        index++;
        while (index < expression.length) {
            character = [expression characterAtIndex:index];
            BOOL identifierPart =
                (character >= 'A' && character <= 'Z') ||
                (character >= 'a' && character <= 'z') ||
                (character >= '0' && character <= '9') ||
                character == '_' || character == '$';
            if (!identifierPart) break;
            index++;
        }

        NSString *token =
            [expression substringWithRange:NSMakeRange(start, index - start)];
        if ([mainThreadSelectors containsObject:token]) {
            return YES;
        }

        Class namedClass = objc_getClass(token.UTF8String);
        for (NSUInteger classIndex = 0;
             namedClass != Nil && classIndex < 13;
             classIndex++) {
            Class current = namedClass;
            while (current != Nil) {
                if (sensitiveClasses[classIndex] != Nil &&
                    current == sensitiveClasses[classIndex]) {
                    return YES;
                }
                current = class_getSuperclass(current);
            }
        }
    }
    return NO;
}

/// 递归求值: !eval [[[Target m1] m2] m3]
static id tan_evalExpr(NSString *expr) {
    expr = [expr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([expr hasPrefix:@"["] && [expr hasSuffix:@"]"])
        expr = [expr substringWithRange:NSMakeRange(1, expr.length - 2)];

    id target = nil;
    NSInteger pos = 0;

    if ([expr characterAtIndex:0] == '[') {
        NSRange br = _findBracket(expr, 0);
        if (br.location == NSNotFound) return nil;
        NSString *nested = [expr substringWithRange:NSMakeRange(br.location - 1, br.length + 2)];
        target = tan_evalExpr(nested);
        pos = br.location + br.length;
    } else {
        NSRange sr = [expr rangeOfString:@" "];
        if (sr.location == NSNotFound) return nil;
        NSString *cname = [expr substringToIndex:sr.location];
        target = tan_resolveTarget(cname);   // 支持类名 / 别名 / 0x实例地址
        pos = sr.location;
    }
    if (!target) return nil;

    NSString *sel = [[expr substringFromIndex:pos + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (sel.length == 0) return nil;
    if ([sel hasSuffix:@"]"]) sel = [sel substringToIndex:sel.length - 1];   // 嵌套外层方法去掉尾部 ']'（如 'class]' → 'class'）
    NSRange lc = [sel rangeOfString:@":" options:NSBackwardsSearch];
    if (lc.location != NSNotFound && lc.location < sel.length - 1) {
        NSString *sn = [sel substringToIndex:lc.location + 1];
        NSString *as = [[sel substringFromIndex:lc.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        SEL s = NSSelectorFromString(sn);
        if (![target respondsToSelector:s]) return (id)@"(无此方法)";   // 防 unrecognized selector 崩溃
        if (tan_firstArgIsObject(target, s)) {   // 对象参数：按原样传
            id arg = nil;
            if ([as hasPrefix:@"@\""] && [as hasSuffix:@"\""])
                arg = [as substringWithRange:NSMakeRange(2, as.length - 3)];
            else if ([as isEqualToString:@"nil"]) arg = nil;
            else if ([as isEqualToString:@"YES"]) arg = @YES;
            else if ([as isEqualToString:@"NO"]) arg = @NO;
            else arg = @([as integerValue]);
            return tan_invokeResult(target, s, YES, arg, (uintptr_t)arg);
        } else {                                 // 标量参数：传真实标量（防 NSNumber 指针当索引越界崩）
            uintptr_t scalar = 0;
            if ([as isEqualToString:@"YES"]) scalar = 1;
            else if ([as isEqualToString:@"NO"]) scalar = 0;
            else scalar = (uintptr_t)[as integerValue];
            return tan_invokeResult(target, s, YES, nil, scalar);
        }
    }
    SEL s = NSSelectorFromString(sel);
    if (![target respondsToSelector:s]) return (id)@"(无此方法)";       // 防 unrecognized selector 崩溃
    return tan_invokeResult(target, s, NO, nil, 0);
}

/// 找匹配括号，返回括号内内容范围
static NSRange _findBracket(NSString *s, NSUInteger start) {
    if (start >= s.length || [s characterAtIndex:start] != '[') return NSMakeRange(NSNotFound, 0);
    NSInteger depth = 1;
    for (NSUInteger i = start + 1; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '[') depth++;
        else if (c == ']') { depth--; if (depth == 0) return NSMakeRange(start + 1, i - start - 1); }
    }
    return NSMakeRange(NSNotFound, 0);
}

/// 傻瓜式命令菜单（全部命令 + 用法）

BOOL tan_cmd_eval(int fd, NSString *raw) {
    if ([raw hasPrefix:@"!eval "]) {
        NSString *expr = [[raw substringFromIndex:6] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![expr hasPrefix:@"["]) { tan_sendRsp(fd, @"格式: !eval [Target method]"); return YES; }
        if (![NSThread isMainThread] &&
            TANDebugConsoleEvalExpressionRequiresMainThread(expr)) {
            tan_sendRsp(fd,
                @"❌ 拒绝在后台执行 UIKit/CoreAnimation 表达式："
                @"偏好和系统状态分别由 SpringBoard 主线程与 cfprefsd 管理。\n"
                @"只读视图请用 !re ui / !re ivars / !re snapshot；"
                @"偏好使用受控测试工具或设置页。");
            return YES;
        }
        id result = nil;
        @try {   // 兜底：任何异常（NSRangeException/NSInvalidArgument…）只打印，绝不崩 SpringBoard
            result = tan_evalExpr(expr);
        } @catch (NSException *e) {
            tan_sendRsp(fd, [NSString stringWithFormat:@"(已拦截异常 %@: %@，不会崩)", e.name, e.reason]);
            return YES;
        }
        tan_sendRsp(fd, result ? [NSString stringWithFormat:@"%@", result] : @"(nil)");
        return YES;
    }
    return NO;
}


// 简写格式: [Target method] 或 [Target method:arg]
BOOL tan_cmd_shorthand(int fd, NSString *raw) {
    if (![raw hasPrefix:@"["] || ![raw hasSuffix:@"]"]) { tan_sendRsp(fd, @"格式错"); return YES; }
    if (![NSThread isMainThread] &&
        TANDebugConsoleEvalExpressionRequiresMainThread(raw)) {
        tan_sendRsp(fd,
            @"❌ 拒绝在后台执行 UIKit/CoreAnimation 表达式："
                @"偏好和系统状态分别由 SpringBoard 主线程与 cfprefsd 管理。\n"
                @"只读视图请用 !re ui / !re ivars / !re snapshot；"
                @"偏好使用受控测试工具或设置页。");
        return YES;
    }
    NSString *body = [raw substringWithRange:NSMakeRange(1, raw.length-2)];
    NSInteger sp = -1;
    for (NSInteger i = 0; i < (NSInteger)body.length; i++) {
        if ([body characterAtIndex:i] == ' ') { sp = i; break; }
    }
    if (sp < 0) { tan_sendRsp(fd, @"缺方法"); return YES; }
    NSString *tn = [body substringToIndex:sp];
    NSString *sel = [[body substringFromIndex:sp+1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    id target = tan_resolveTarget(tn);   // 支持类名 / 别名 / 0x实例地址
    if (!target) { tan_sendRsp(fd, [NSString stringWithFormat:@"?%@（支持 类名 / sharedManager / contextHost / 0x地址）", tn]); return YES; }
    SEL s = NSSelectorFromString(sel);
    if ([target respondsToSelector:s]) {
        id r = tan_invokeResult(target, s, NO, nil, 0);
        tan_sendRsp(fd, r ? [NSString stringWithFormat:@"%@", r] : @"(nil)");
        return YES;
    }
    NSRange cr = [sel rangeOfString:@":" options:NSBackwardsSearch];
    if (cr.location != NSNotFound && cr.location < sel.length-1) {
        NSString *sn = [sel substringToIndex:cr.location+1];
        NSString *as = [[sel substringFromIndex:cr.location+1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        id arg = nil;
        if ([as isEqualToString:@"nil"]) arg = nil;
        else if ([as isEqualToString:@"YES"]) arg = @YES;
        else if ([as isEqualToString:@"NO"]) arg = @NO;
        else arg = @([as integerValue]);
        SEL s2 = NSSelectorFromString(sn);
        if ([target respondsToSelector:s2]) {
            id r = tan_invokeResult(target, s2, YES, arg, (uintptr_t)arg);
            tan_sendRsp(fd, r ? [NSString stringWithFormat:@"%@", r] : @"(nil)");
            return YES;
        }
    }
    return YES;
}
