#import "ODDaemonInternal.h"
#import "ODDaemonMCP.h"
#import "ODChannel.h"
#import "ODMCP.h"
#import "ODPreferences.h"
#import "ODRouter.h"

static NSLock *gMCPCatalogLock = nil;
static NSArray<NSDictionary<NSString *, id> *> *gMCPCatalog = nil;
static NSTimeInterval gMCPCatalogAt = 0;

static NSArray<NSDictionary<NSString *, id> *> *ODDaemonMCPRemoteCatalog(BOOL refresh) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gMCPCatalogLock = [[NSLock alloc] init];
    });
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    [gMCPCatalogLock lock];
    NSArray *cached = gMCPCatalog;
    NSTimeInterval age = now - gMCPCatalogAt;
    NSTimeInterval ttl = (cached.count > 0) ? 5.0 : 1.0;
    BOOL usable = (!refresh && cached != nil && age >= 0 && age < ttl);
    [gMCPCatalogLock unlock];
    if (usable) return cached ?: @[];

    NSError *error = nil;
    NSDictionary *request = @{
        @"op": @"capabilities.list",
        @"request_id": [[NSUUID UUID] UUIDString],
        @"entry": @"mcp",
    };
    NSDictionary *response = ODChannelCallLoopback(4321, loadToken(), request, 2.0, &error);
    NSArray *catalog = nil;
    if ([response isKindOfClass:NSDictionary.class] &&
        [response[@"ok"] boolValue] &&
        [response[@"payload"] isKindOfClass:NSDictionary.class]) {
        id capabilities = response[@"payload"][@"capabilities"];
        if ([capabilities isKindOfClass:NSArray.class]) {
            catalog = [capabilities copy];
        }
    }
    if (catalog == nil) {
        // 插件瞬间重启或尚未就绪时保留上一份目录；没有旧目录才返回空。
        catalog = [cached copy] ?: @[];
    }
    [gMCPCatalogLock lock];
    gMCPCatalog = catalog;
    gMCPCatalogAt = [[NSDate date] timeIntervalSince1970];
    [gMCPCatalogLock unlock];
    return catalog;
}

static ODResult *ODDaemonMCPRemoteExecute(ODRequest *request, ODRisk risk) {
    (void)risk;
    NSTimeInterval timeout = request.timeout > 0 ? request.timeout : 30.0;
    if (timeout > 0.5) timeout -= 0.25;
    if (timeout < 0.1) timeout = 0.1;
    NSString *entry = @"mcp";
    if (request.entry == ODEntryConsole) entry = @"console";
    else if (request.entry == ODEntryComputer) entry = @"computer";
    NSDictionary *payload = @{
        @"op": @"capability",
        @"capability": request.capability,
        @"params": request.params ?: @{},
        @"request_id": request.requestID ?: [[NSUUID UUID] UUIDString],
        @"entry": entry,
        @"timeout": @(timeout),
        // 已经由 daemon 路由，插件若未找到同名能力不得再回环转发到 daemon。
        @"forwarded": @YES,
    };
    NSError *error = nil;
    NSDictionary *response = ODChannelCallLoopback(4321, loadToken(), payload, timeout, &error);
    if (![response isKindOfClass:NSDictionary.class]) {
        return [ODResult error:ODCodeUnavailable
                       message:[NSString stringWithFormat:@"插件未响应: %@",
                                error.localizedDescription ?: @"unknown"]];
    }
    return ODChannelResultFromResponse(response) ?: [ODResult error:ODCodeUnknown
                                                           message:@"插件返回无法解析"];
}

/// 读取设置页写入的统一偏好域（mobile 用户偏好；rootless 先拼 jbroot 前缀）。
/// 读不到文件时返回空字典：开关默认开启、端口默认 8090，保持升级前行为。
static NSDictionary<NSString *, id> *ODDaemonMCPPreferences(void) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (gJbroot.length > 0) {
        [candidates addObject:[gJbroot stringByAppendingString:
            @"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist"]];
    }
    [candidates addObject:@"/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist"];
    for (NSString *path in candidates) {
        NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([preferences isKindOfClass:[NSDictionary class]]) return preferences;
    }
    return @{};
}

BOOL ODDaemonStartMCP(void) {
    NSDictionary<NSString *, id> *preferences = ODDaemonMCPPreferences();
    if (!ODPreferencesMCPServiceEnabled(preferences)) {
        applog(@"MCP 服务已按设置关闭（%@=NO）；重启 odebugd 后再次读取该开关",
               ODPreferencesMCPServiceEnabledKey);
        return NO;
    }
    BOOL invalidPort = NO;
    uint16_t port = ODPreferencesMCPServicePort(preferences, &invalidPort);
    if (invalidPort) {
        applog(@"⚠️ MCP 端口设置无效，已回退默认端口 %u（允许范围 %u-%u）",
               (unsigned int)port, (unsigned int)ODPreferencesMinimumMCPServicePort,
               (unsigned int)ODPreferencesMaximumMCPServicePort);
    }
    ODMCPConfiguration *configuration = [[ODMCPConfiguration alloc] init];
    configuration.port = port;
    configuration.bindAny = (gBindAny != 0);
    configuration.serverName = @"OpenDebug";
    configuration.version = gVersion ?: @"";
    configuration.tokenProvider = ^NSString * _Nullable(void) {
        return loadToken();
    };
    configuration.remoteCatalogProvider = ^NSArray<NSDictionary<NSString *, id> *> * _Nullable(BOOL refresh) {
        return ODDaemonMCPRemoteCatalog(refresh);
    };
    configuration.remoteExecutor = ^ODResult * _Nullable(ODRequest *request, ODRisk risk) {
        return ODDaemonMCPRemoteExecute(request, risk);
    };
    NSError *error = nil;
    BOOL started = ODMCPStartServer(configuration, &error);
    if (started) {
        applog(@"MCP %u 已启动（%@，46 个 MCP 工具经统一路由）", (unsigned int)port,
               gBindAny ? @"WLAN 直连" : @"仅回环");
    } else {
        applog(@"MCP %u 未启动：%@", (unsigned int)port, error.localizedDescription ?: @"unknown");
    }
    return started;
}
