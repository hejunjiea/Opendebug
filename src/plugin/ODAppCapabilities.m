// ODAppCapabilities.m — 批次 2 应用管理能力
#import "ODCapability.h"
#import "ODCapabilitySupport.h"
#import "ODConsoleInternal.h"
#import "ODAppInfo.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>

#pragma clang diagnostic ignored "-Warc-performSelector-leaks"

static id ODAppWorkspace(void) {
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    if (!cls || ![cls respondsToSelector:@selector(defaultWorkspace)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(defaultWorkspace));
}

static id ODAppProxyForBundleID(NSString *bundleID) {
    Class cls = NSClassFromString(@"LSApplicationProxy");
    SEL sel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, NSString *))objc_msgSend)((id)cls, sel, bundleID);
}

static NSString *ODAppProxyString(id proxy, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!proxy || ![proxy respondsToSelector:sel]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(proxy, sel);
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

static id ODAppProxyObject(id proxy, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!proxy || ![proxy respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(proxy, sel);
}

static BOOL ODAppInvokeBool(id target, NSString *selectorName, NSArray *arguments) {
    SEL sel = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:sel]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:sel];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = sel;
    for (NSUInteger index = 0; index < arguments.count; index++) {
        id argument = arguments[index];
        [invocation setArgument:&argument atIndex:(NSInteger)index + 2];
    }
    [invocation invoke];
    if (strcmp(signature.methodReturnType, @encode(BOOL)) != 0) return YES;
    BOOL result = NO;
    [invocation getReturnValue:&result];
    return result;
}

NSDictionary<NSString *, id> *ODAppFrontmostInfo(void) {
    NSString *bundleID = tan_frontmostBundleId();
    if (bundleID.length == 0) {
        id workspace = ODAppWorkspace();
        id app = ODAppProxyObject(workspace, @"frontmostApplication");
        bundleID = ODAppProxyString(app, @"bundleIdentifier");
        if (bundleID.length == 0) bundleID = ODAppProxyString(app, @"applicationIdentifier");
    }
    if (bundleID.length == 0) bundleID = @"com.apple.springboard";
    id proxy = ODAppProxyForBundleID(bundleID);
    NSString *name = ODAppProxyString(proxy, @"localizedName");
    if (name.length == 0 && [bundleID isEqualToString:@"com.apple.springboard"]) name = @"SpringBoard";
    return @{@"bundleId": bundleID, @"name": name ?: @""};
}

static NSDictionary<NSString *, id> *ODAppSummaryForProxy(id proxy) {
    NSString *bundleID = ODAppProxyString(proxy, @"applicationIdentifier");
    if (bundleID.length == 0) bundleID = ODAppProxyString(proxy, @"bundleIdentifier");
    if (bundleID.length == 0) return nil;
    NSString *name = ODAppProxyString(proxy, @"localizedName");
    NSString *rawType = ODAppProxyString(proxy, @"applicationType");
    BOOL system = [rawType isEqualToString:@"System"] || [rawType hasPrefix:@"System"];
    if (rawType.length == 0) {
        NSURL *bundleURL = ODAppProxyObject(proxy, @"bundleURL");
        system = [[bundleURL path] hasPrefix:@"/Applications/"];
    }
    return @{
        @"bundleId": bundleID,
        @"name": name ?: @"",
        @"type": system ? @"System" : @"User",
    };
}

static ODResult *ODCap_list_apps(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *type = ODSupportString(p, @"type").lowercaseString ?: @"user";
    if (![type isEqualToString:@"user"] &&
        ![type isEqualToString:@"system"] &&
        ![type isEqualToString:@"all"]) {
        return [ODResult error:ODCodeInvalidArgument
                       message:@"Invalid type: expected user, system, or all"];
    }
    id workspace = ODAppWorkspace();
    NSArray *installed = ODAppProxyObject(workspace, @"allInstalledApplications");
    if (![installed isKindOfClass:[NSArray class]]) {
        return [ODResult error:ODCodeUnavailable message:@"LSApplicationWorkspace unavailable"];
    }
    NSMutableArray<NSDictionary *> *apps = [NSMutableArray array];
    for (id proxy in installed) {
        NSDictionary *summary = ODAppSummaryForProxy(proxy);
        if (!summary) continue;
        BOOL isSystem = [summary[@"type"] isEqualToString:@"System"];
        if ([type isEqualToString:@"user"] && isSystem) continue;
        if ([type isEqualToString:@"system"] && !isSystem) continue;
        [apps addObject:summary];
    }
    [apps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    NSDictionary *payload = @{@"apps": apps, @"type": type};
    return [ODResult okWithPayload:payload message:ODSupportJSONText(payload)];
}

static ODResult *ODCap_list_running_apps(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)p; (void)req;
    __block NSArray<NSDictionary *> *result = @[];
    dispatch_block_t work = ^{
        Class cls = NSClassFromString(@"SBApplicationController");
        id controller = cls ? ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(sharedInstance)) : nil;
        NSArray *running = ODAppProxyObject(controller, @"runningApplications");
        if (![running isKindOfClass:[NSArray class]]) {
            NSArray *all = ODAppProxyObject(controller, @"allApplications");
            NSMutableArray *filtered = [NSMutableArray array];
            for (id app in all) {
                if (ODAppInvokeBool(app, @"isRunning", @[])) [filtered addObject:app];
            }
            running = filtered;
        }
        NSMutableArray *apps = [NSMutableArray array];
        for (id app in running) {
            NSString *bundleID = ODAppProxyString(app, @"bundleIdentifier");
            if (bundleID.length == 0) continue;
            [apps addObject:@{@"bundleId": bundleID,
                              @"name": ODAppProxyString(app, @"displayName") ?: @""}];
        }
        result = [apps copy];
    };
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
    NSDictionary *payload = @{@"apps": result};
    return [ODResult okWithPayload:payload message:ODSupportJSONText(payload)];
}

static ODResult *ODCap_get_frontmost_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    BOOL debug = NO;
    NSString *error = nil;
    if (!ODSupportBool(p, @"debug", NO, &debug, &error)) {
        return [ODResult error:ODCodeInvalidArgument message:error ?: @"debug 参数无效"];
    }
    NSMutableDictionary *info = [ODAppFrontmostInfo() mutableCopy];
    if (debug) {
        info[@"source"] = @"tan_frontmostBundleId";
        info[@"debug"] = @YES;
    }
    return [ODResult okWithPayload:info message:ODSupportJSONText(info)];
}

static ODResult *ODCap_launch_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *bundleID = ODSupportString(p, @"bundle_id");
    if (bundleID.length == 0) {
        return [ODResult error:ODCodeInvalidArgument message:@"Empty bundle ID"];
    }
    id workspace = ODAppWorkspace();
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (!workspace || ![workspace respondsToSelector:openSel]) {
        return [ODResult error:ODCodeUnavailable message:@"LSApplicationWorkspace openApplicationWithBundleID: is unavailable"];
    }
    BOOL opened = ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(workspace, openSel, bundleID);
    if (!opened) {
        return [ODResult error:ODCodeFailed
                       message:@"LSApplicationWorkspace openApplicationWithBundleID: returned NO"];
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    NSString *frontmost = @"";
    do {
        frontmost = ODAppFrontmostInfo()[@"bundleId"] ?: @"";
        if ([frontmost isEqualToString:bundleID]) {
            return [ODResult okWithMessage:[NSString stringWithFormat:
                @"Launched %@ and confirmed it is frontmost", bundleID]];
        }
        usleep(200 * 1000);
    } while ([deadline timeIntervalSinceNow] > 0);
    return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:
        @"Launch request sent for %@, but frontmost app is still %@", bundleID, frontmost]];
}

static ODResult *ODCap_kill_app(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *bundleID = ODSupportString(p, @"bundle_id");
    if (bundleID.length == 0) {
        return [ODResult error:ODCodeInvalidArgument message:@"Empty bundle ID"];
    }
    if ([bundleID isEqualToString:@"com.apple.springboard"]) {
        return [ODResult error:ODCodeInvalidArgument message:@"Refusing to terminate SpringBoard"];
    }
    __block BOOL ok = NO;
    __block NSString *error = nil;
    dispatch_block_t work = ^{
        Class cls = NSClassFromString(@"FBSSystemService");
        id service = cls ? ((id (*)(id, SEL))objc_msgSend)((id)cls, @selector(sharedService)) : nil;
        SEL sel = NSSelectorFromString(@"terminateApplication:forReason:andReport:withDescription:");
        if (!service || ![service respondsToSelector:sel]) {
            error = @"FBSSystemService terminateApplication selector unavailable";
            return;
        }
        NSMethodSignature *signature = [service methodSignatureForSelector:sel];
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
        invocation.target = service;
        invocation.selector = sel;
        NSString *bid = bundleID;
        int reason = 1;
        BOOL report = NO;
        NSString *description = @"Terminated via OpenDebug";
        [invocation setArgument:&bid atIndex:2];
        [invocation setArgument:&reason atIndex:3];
        [invocation setArgument:&report atIndex:4];
        [invocation setArgument:&description atIndex:5];
        [invocation invoke];
        ok = YES;
    };
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
    if (!ok) {
        return [ODResult error:ODCodeFailed message:error ?: @"Failed to terminate app"];
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Killed %@", bundleID]];
}

static ODResult *ODCap_get_app_info(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *bundleID = ODSupportString(p, @"bundle_id");
    if (bundleID.length == 0) {
        return [ODResult error:ODCodeInvalidArgument message:@"缺少 bundle_id"];
    }
    id proxy = ODAppProxyForBundleID(bundleID);
    if (!proxy) {
        return [ODResult error:ODCodeNotFound
                       message:[NSString stringWithFormat:@"App not found: %@", bundleID]];
    }
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"bundleId"] = bundleID;
    NSDictionary *summary = ODAppSummaryForProxy(proxy);
    if (summary[@"name"]) info[@"name"] = summary[@"name"];
    if (summary[@"type"]) info[@"type"] = summary[@"type"];
    NSArray<NSString *> *keys = @[@"shortVersionString", @"bundleVersion",
                                  @"minimumOSVersion", @"sdkVersion"];
    for (NSString *key in keys) {
        NSString *value = ODAppProxyString(proxy, key);
        if (value.length > 0) info[key] = value;
    }
    NSURL *bundleURL = ODAppProxyObject(proxy, @"bundleURL");
    NSURL *executableURL = ODAppProxyObject(proxy, @"executableURL");
    NSURL *dataURL = ODAppProxyObject(proxy, @"dataContainerURL");
    if (!dataURL) dataURL = ODAppProxyObject(proxy, @"containerURL");
    if (bundleURL.path.length > 0) info[@"bundlePath"] = bundleURL.path;
    if (executableURL.path.length > 0) info[@"executablePath"] = executableURL.path;
    if (dataURL.path.length > 0) info[@"dataContainer"] = dataURL.path;
    NSDictionary *groups = ODAppProxyObject(proxy, @"groupContainerURLs");
    if ([groups isKindOfClass:[NSDictionary class]] && groups.count > 0) {
        NSMutableDictionary *paths = [NSMutableDictionary dictionary];
        for (id key in groups) {
            NSURL *url = groups[key];
            if ([url isKindOfClass:[NSURL class]]) paths[key] = url.path;
        }
        if (paths.count > 0) info[@"appGroupContainers"] = paths;
    }
    NSDictionary *entitlements = ODAppProxyObject(proxy, @"entitlements");
    if ([entitlements isKindOfClass:[NSDictionary class]] && entitlements.count > 0) {
        info[@"entitlements"] = entitlements;
    }
    return [ODResult okWithPayload:info message:ODSupportJSONText(info)];
}

static ODResult *ODCap_open_url(NSDictionary<NSString *, id> *p, ODRequest *req) {
    (void)req;
    NSString *string = ODSupportString(p, @"url");
    NSURL *url = string.length > 0 ? [NSURL URLWithString:string] : nil;
    if (!url) {
        return [ODResult error:ODCodeInvalidArgument
                       message:[NSString stringWithFormat:@"Invalid URL: %@", string ?: @""]];
    }
    __block BOOL ok = NO;
    __block NSString *failure = nil;
    dispatch_block_t work = ^{
        UIApplication *app = [UIApplication sharedApplication];
        if ([app respondsToSelector:@selector(openURL:options:completionHandler:)]) {
            dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
            [app openURL:url options:@{} completionHandler:^(BOOL success) {
                ok = success;
                dispatch_semaphore_signal(semaphore);
            }];
            if (dispatch_semaphore_wait(semaphore,
                    dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) != 0) {
                failure = @"openURL completion timed out";
            }
            if (ok) return;
        }
        if ([app respondsToSelector:@selector(openURL:)]) {
            ok = ((BOOL (*)(id, SEL, NSURL *))objc_msgSend)(app, @selector(openURL:), url);
            if (ok) return;
        }
        id workspace = ODAppWorkspace();
        SEL sel = NSSelectorFromString(@"openURL:");
        if (workspace && [workspace respondsToSelector:sel]) {
            ok = ((BOOL (*)(id, SEL, NSURL *))objc_msgSend)(workspace, sel, url);
            if (!ok) failure = @"openURL returned NO";
        } else if (!failure) {
            failure = @"openURL is unavailable";
        }
    };
    if ([NSThread isMainThread]) work();
    else dispatch_sync(dispatch_get_main_queue(), work);
    if (!ok) {
        return [ODResult error:ODCodeFailed message:[NSString stringWithFormat:
            @"Failed to open URL: %@", failure ?: @"unknown"]];
    }
    return [ODResult okWithMessage:[NSString stringWithFormat:@"Opened URL: %@", string]];
}

OD_CAPABILITY(@"launch_app", OD_RISK_CONTROL, @"按 bundle id 打开 App 并确认前台",
    @"{\"type\":\"object\",\"properties\":{\"bundle_id\":{\"type\":\"string\"}},\"required\":[\"bundle_id\"]}", ODCap_launch_app)
OD_CAPABILITY(@"kill_app", OD_RISK_CONTROL, @"按 bundle id 结束 App",
    @"{\"type\":\"object\",\"properties\":{\"bundle_id\":{\"type\":\"string\"}},\"required\":[\"bundle_id\"]}", ODCap_kill_app)
OD_CAPABILITY(@"list_apps", OD_RISK_VIEW, @"列出已安装 App，可按 user/system/all 筛选",
    @"{\"type\":\"object\",\"properties\":{\"type\":{\"type\":\"string\",\"enum\":[\"user\",\"system\",\"all\"]}}}", ODCap_list_apps)
OD_CAPABILITY(@"list_running_apps", OD_RISK_VIEW, @"列出正在运行的 App",
    @"{\"type\":\"object\"}", ODCap_list_running_apps)
OD_CAPABILITY(@"get_frontmost_app", OD_RISK_VIEW, @"读取当前前台 App",
    @"{\"type\":\"object\",\"properties\":{\"debug\":{\"type\":\"boolean\"}}}", ODCap_get_frontmost_app)
OD_CAPABILITY(@"get_app_info", OD_RISK_VIEW, @"查看指定 App 的路径、容器与 entitlements",
    @"{\"type\":\"object\",\"properties\":{\"bundle_id\":{\"type\":\"string\"}},\"required\":[\"bundle_id\"]}", ODCap_get_app_info)
OD_CAPABILITY(@"open_url", OD_RISK_CONTROL, @"按 URL 打开页面或提交 scheme",
    @"{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"}},\"required\":[\"url\"]}", ODCap_open_url)
