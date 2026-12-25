// ODConsoleCapabilities.m — 插件内旧控制台能力登记（1b：薄壳，不改变旧命令路径）
#import "ODCapability.h"
#import "ODConsoleInternal.h"
#import <Foundation/Foundation.h>
#import <objc/message.h>

extern void TANDebugConsoleEvaluateCommand(int fd, NSString *raw);

/// 旧命令参数统一转文本；nil 变空串，避免 %@ 打印 (null)。
static NSString *ODCapArg(NSDictionary<NSString *, id> *p, NSString *key) {
    id v = p[key];
    if (!v) return @"";
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    return [v description];
}

/// 调用现有插件控制台并把文本输出包装成 ODResult；这里复用旧实现，不复制逻辑。
static ODResult *ODPluginCommand(NSString *raw) {
    if (raw.length == 0) return [ODResult error:ODCodeInvalidArgument message:@"缺少命令"];
    TANDebugConsoleEvaluateCommand(-1, raw);
    NSString *out = tan_lastCommandOutput ?: @"";
    NSString *trimmed = [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return [ODResult okWithPayload:@{@"output": @""} message:@"命令已执行，文本输出为空"];
    }
    BOOL failed = [trimmed hasPrefix:@"用法:"] || [trimmed hasPrefix:@"❌"] ||
                  [trimmed hasPrefix:@"FAIL"] || [trimmed hasPrefix:@"错误"];
    if (failed) {
        return [ODResult error:ODCodeFailed message:trimmed payload:@{@"output": out}];
    }
    return [ODResult okWithPayload:@{@"output": out} message:trimmed];
}

/// 旧文本接口薄壳：args 约定为分词后的完整命令（args[0] 是命令名）；返回旧控制台文本。
static NSString *ODPluginLegacyParser(NSArray<NSString *> *args, ODRequest *req) {
    (void)req;
    NSString *raw = args.count == 1 ? args.firstObject : [args componentsJoinedByString:@" "];
    TANDebugConsoleEvaluateCommand(-1, raw);
    return tan_lastCommandOutput ?: @"";
}

static ODResult *ODCap_tap_screen(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!tap %@ %@", ODCapArg(p, @"x"), ODCapArg(p, @"y")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_get_screen_info(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)p; (void)req;
    ODScreenSnapshot screen = ODScreenSnapshotRead();
    __block CGFloat scale = 0, nativeScale = 0;
    dispatch_block_t scaleBlock = ^{
        Class screenClass = NSClassFromString(@"UIScreen");
        if (!screenClass || ![screenClass respondsToSelector:@selector(mainScreen)]) return;
        id display = ((id (*)(id, SEL))objc_msgSend)((id)screenClass, @selector(mainScreen));
        scale = [[display valueForKey:@"scale"] doubleValue];
        double native = [[display valueForKey:@"nativeScale"] doubleValue];
        nativeScale = native > 0 ? native : scale;
    };
    if ([NSThread isMainThread]) scaleBlock();
    else dispatch_sync(dispatch_get_main_queue(), scaleBlock);
    NSString *reason = nil;
    BOOL allowed = ODScreenSnapshotInteractionAllowed(screen, &reason);
    NSMutableDictionary *deviceState = [NSMutableDictionary dictionary];
    if (screen.lockedKnown) deviceState[@"locked"] = @(screen.locked);
    else deviceState[@"locked"] = [NSNull null];
    deviceState[@"locked_known"] = @(screen.lockedKnown);
    if (screen.screenOnKnown) deviceState[@"screen_on"] = @(screen.screenOn);
    else deviceState[@"screen_on"] = [NSNull null];
    deviceState[@"screen_on_known"] = @(screen.screenOnKnown);
    deviceState[@"lock_screen_visible_known"] = @(screen.lockScreenVisibleKnown);
    if (screen.lockScreenVisibleKnown) deviceState[@"lock_screen_visible"] = @(screen.lockScreenVisible);
    deviceState[@"state_conflict"] = @(screen.stateConflict);
    NSMutableDictionary *info = [@{
        @"width": @(screen.fixedBounds.size.width),
        @"height": @(screen.fixedBounds.size.height),
        @"scale": @(scale),
        @"native_scale": @(nativeScale),
        @"pixel_width": @(round(screen.fixedBounds.size.width * nativeScale)),
        @"pixel_height": @(round(screen.fixedBounds.size.height * nativeScale)),
        @"orientation": ODScreenOrientationName(screen.orientation),
        @"coordinate_space": @"fixed",
        @"device_state": deviceState,
        @"interaction_allowed": @(allowed),
        @"reason": reason ?: @"none",
    } mutableCopy];
    if (screen.lockedKnown) info[@"locked"] = @(screen.locked);
    if (screen.screenOnKnown) info[@"screen_on"] = @(screen.screenOn);
    NSData *data = [NSJSONSerialization dataWithJSONObject:info options:0 error:nil];
    NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
    return [ODResult okWithPayload:info message:json];
}
static ODResult *ODCap_screenshot(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!shot"];
    if (p[@"path"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"path")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_hid(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!hid"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_grep(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!grep %@", ODCapArg(p, @"pattern")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_token(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!token"];
    if (p[@"new_token"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"new_token")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_vc(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!vc"];
    if (p[@"filter"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"filter")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_front_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!front"];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_vcapp(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!vcapp"];
    if (p[@"target"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"target")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_icons(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!icons %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_class(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!class %@", ODCapArg(p, @"class_name")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_inheritance(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!inheritance %@", ODCapArg(p, @"class_name")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_ivars(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!ivars %@", ODCapArg(p, @"target")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_process(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!process"];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_dump(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!dump %@", ODCapArg(p, @"target")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_eval(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!eval %@", ODCapArg(p, @"expression")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_call_expr(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"%@", ODCapArg(p, @"expression")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_mem(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!mem %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_idx(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!idx %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_re_local(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSMutableString *raw = [NSMutableString stringWithString:@"!re"];
    if (p[@"args"] != nil) [raw appendFormat:@" %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_hook(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!hook %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
static ODResult *ODCap_debug_unhook(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *raw = [NSString stringWithFormat:@"!unhook %@", ODCapArg(p, @"args")];
    return ODPluginCommand(raw);
}
OD_CAPABILITY(@"tap_screen", OD_RISK_CONTROL, @"在屏幕坐标点击一次", @"{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"}},\"required\":[\"x\",\"y\"]}", ODCap_tap_screen)
OD_CAPABILITY(@"get_screen_info", OD_RISK_VIEW, @"读取屏幕尺寸、方向和锁定状态", @"{\"type\":\"object\"}", ODCap_get_screen_info)
OD_CAPABILITY(@"screenshot", OD_RISK_VIEW, @"把当前屏幕截图为 JPEG 文件", @"{\"type\":\"object\",\"properties\":{\"debug\":{\"type\":\"boolean\"}}}", ODCap_screenshot)
OD_CAPABILITY(@"debug_hid", OD_RISK_CONTROL, @"HID 注入状态与硬件按键旧入口", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_hid)
OD_CAPABILITY(@"debug_grep", OD_RISK_VIEW, @"过滤上一条控制台命令的缓存输出", @"{\"type\":\"object\",\"properties\":{\"pattern\":{\"type\":\"string\"}},\"required\":[\"pattern\"]}", ODCap_debug_grep)
OD_CAPABILITY(@"debug_token", OD_RISK_SYSTEM, @"查看或修改本机调试令牌", @"{\"type\":\"object\",\"properties\":{\"new_token\":{\"type\":\"string\"}}}", ODCap_debug_token)
OD_CAPABILITY(@"debug_vc", OD_RISK_VIEW, @"查看当前 SpringBoard 页面视图树", @"{\"type\":\"object\",\"properties\":{\"filter\":{\"type\":\"string\"}}}", ODCap_debug_vc)
OD_CAPABILITY(@"debug_front_app", OD_RISK_VIEW, @"查看当前前台 App 的最上层控制器", @"{\"type\":\"object\"}", ODCap_debug_front_app)
OD_CAPABILITY(@"debug_vcapp", OD_RISK_CONTROL, @"让目标 App 回传视图树到日志", @"{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"}}}", ODCap_debug_vcapp)
OD_CAPABILITY(@"debug_icons", OD_RISK_SYSTEM, @"列出、隐藏或恢复桌面图标", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_icons)
OD_CAPABILITY(@"debug_class", OD_RISK_VIEW, @"查看类的方法和属性", @"{\"type\":\"object\",\"properties\":{\"class_name\":{\"type\":\"string\"}},\"required\":[\"class_name\"]}", ODCap_debug_class)
OD_CAPABILITY(@"debug_inheritance", OD_RISK_VIEW, @"查看类继承链", @"{\"type\":\"object\",\"properties\":{\"class_name\":{\"type\":\"string\"}},\"required\":[\"class_name\"]}", ODCap_debug_inheritance)
OD_CAPABILITY(@"debug_ivars", OD_RISK_VIEW, @"查看对象或类的成员变量", @"{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"}},\"required\":[\"target\"]}", ODCap_debug_ivars)
OD_CAPABILITY(@"debug_process", OD_RISK_VIEW, @"查看当前插件进程信息", @"{\"type\":\"object\"}", ODCap_debug_process)
OD_CAPABILITY(@"debug_dump", OD_RISK_CONTROL, @"导出 App 或 dylib 的类结构", @"{\"type\":\"object\",\"properties\":{\"target\":{\"type\":\"string\"}},\"required\":[\"target\"]}", ODCap_debug_dump)
OD_CAPABILITY(@"debug_eval", OD_RISK_CONTROL, @"执行受控的运行时表达式调用", @"{\"type\":\"object\",\"properties\":{\"expression\":{\"type\":\"string\"}},\"required\":[\"expression\"]}", ODCap_debug_eval)
OD_CAPABILITY(@"debug_call_expr", OD_RISK_CONTROL, @"执行方括号方法调用表达式", @"{\"type\":\"object\",\"properties\":{\"expression\":{\"type\":\"string\"}},\"required\":[\"expression\"]}", ODCap_debug_call_expr)
OD_CAPABILITY(@"debug_mem", OD_RISK_SYSTEM, @"内存补丁与恢复账本", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_mem)
OD_CAPABILITY(@"debug_idx", OD_RISK_VIEW, @"复刻索引查询与 ABI 比对", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_idx)
OD_CAPABILITY(@"debug_re_local", OD_RISK_SYSTEM, @"插件进程内动态逆向证据命令", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}}}", ODCap_debug_re_local)
OD_CAPABILITY(@"debug_hook", OD_RISK_CONTROL, @"对运行时方法安装日志 Hook", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_hook)
OD_CAPABILITY(@"debug_unhook", OD_RISK_CONTROL, @"移除运行时方法 Hook", @"{\"type\":\"object\",\"properties\":{\"args\":{\"type\":\"string\"}},\"required\":[\"args\"]}", ODCap_debug_unhook)

OD_LEGACY(@"!tap", ODPluginLegacyParser)
OD_LEGACY(@"!swipe", ODPluginLegacyParser)
OD_LEGACY(@"!long", ODPluginLegacyParser)
OD_LEGACY(@"!drag", ODPluginLegacyParser)
OD_LEGACY(@"!text", ODPluginLegacyParser)
OD_LEGACY(@"!type", ODPluginLegacyParser)
OD_LEGACY(@"!key", ODPluginLegacyParser)
OD_LEGACY(@"!screen", ODPluginLegacyParser)
OD_LEGACY(@"!shot", ODPluginLegacyParser)
OD_LEGACY(@"!open", ODPluginLegacyParser)
OD_LEGACY(@"!apps", ODPluginLegacyParser)
OD_LEGACY(@"!bundle", ODPluginLegacyParser)
OD_LEGACY(@"!hid", ODPluginLegacyParser)
OD_LEGACY(@"!grep", ODPluginLegacyParser)
OD_LEGACY(@"!token", ODPluginLegacyParser)
OD_LEGACY(@"!vc", ODPluginLegacyParser)
OD_LEGACY(@"!front", ODPluginLegacyParser)
OD_LEGACY(@"!vcapp", ODPluginLegacyParser)
OD_LEGACY(@"!icons", ODPluginLegacyParser)
OD_LEGACY(@"!class", ODPluginLegacyParser)
OD_LEGACY(@"!inheritance", ODPluginLegacyParser)
OD_LEGACY(@"!ivars", ODPluginLegacyParser)
OD_LEGACY(@"!process", ODPluginLegacyParser)
OD_LEGACY(@"!dump", ODPluginLegacyParser)
OD_LEGACY(@"!eval", ODPluginLegacyParser)
OD_LEGACY(@"[", ODPluginLegacyParser)
OD_LEGACY(@"!mem", ODPluginLegacyParser)
OD_LEGACY(@"!idx", ODPluginLegacyParser)
OD_LEGACY(@"!hook", ODPluginLegacyParser)
OD_LEGACY(@"!unhook", ODPluginLegacyParser)
