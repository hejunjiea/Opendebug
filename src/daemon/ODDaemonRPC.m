#import "ODDaemonInternal.h"
#import "ODChannel.h"
#import "ODCapability.h"
#import "ODRouter.h"
#import "ODStatusSnapshot.h"

// The runtime snapshot belongs to the daemon, not to SpringBoard's preferences.
// Writing another process's preferences from SpringBoard blocked its RPC thread
// on device. ODDaemonStatusThread refreshes this cache in memory after a
// successful round-trip to the plugin; Settings reads it through status.read.
static pthread_mutex_t gODDaemonStatusLock = PTHREAD_MUTEX_INITIALIZER;
static NSDictionary *gODDaemonStatusSnapshot = nil;
static NSString *gODDaemonStatusLastError = nil;

static void ODDaemonCacheStatusSnapshot(NSDictionary *snapshot) {
    if (![snapshot isKindOfClass:NSDictionary.class]) return;
    NSDictionary *copy = [snapshot copy];
    pthread_mutex_lock(&gODDaemonStatusLock);
    gODDaemonStatusSnapshot = copy;
    pthread_mutex_unlock(&gODDaemonStatusLock);
}

static NSDictionary * _Nullable ODDaemonCopyCachedStatusSnapshot(void) {
    pthread_mutex_lock(&gODDaemonStatusLock);
    NSDictionary *copy = [gODDaemonStatusSnapshot copy];
    pthread_mutex_unlock(&gODDaemonStatusLock);
    return copy;
}

static void ODDaemonRememberStatusError(NSString *message) {
    NSString *copy = [message copy] ?: @"";
    pthread_mutex_lock(&gODDaemonStatusLock);
    gODDaemonStatusLastError = copy;
    pthread_mutex_unlock(&gODDaemonStatusLock);
}

/// 后台管家每 5 秒向插件确认能力目录与心跳，再把已确认的快照保存在
/// 自己的内存中。没有插件时保留旧快照，由设置页按 15 秒新鲜度阈值
/// 显示“未知”；设置页只读取 daemon 的快照，不在 SpringBoard 写偏好。
void *ODDaemonStatusThread(void *unused) {
    (void)unused;
    int lastState = -1;  // -1 未尝试，0 刷新失败，1 成功
    for (;;) {
        @autoreleasepool {
            NSMutableArray<NSDictionary<NSString *, id> *> *capabilities =
                [NSMutableArray array];
            for (NSDictionary<NSString *, id> *item in [ODCapabilityRegistry capabilitiesJSON]) {
                NSMutableDictionary<NSString *, id> *copy = [item mutableCopy];
                copy[@"available"] = @YES;
                [capabilities addObject:copy];
            }
            NSDictionary *snapshot = @{
                @"updated_at": @([[NSDate date] timeIntervalSince1970]),
                @"capabilities": capabilities,
                @"operator_loaded": @YES,
                @"version": gVersion ?: @"",
            };
            NSError *error = nil;
            NSDictionary *response = ODChannelCallLoopback(
                4321, loadToken(), @{@"op": @"status.publish", @"snapshot": snapshot},
                3.0, &error);
            BOOL ok = response && [response[@"ok"] boolValue];
            NSDictionary *payload = [response[@"payload"] isKindOfClass:NSDictionary.class]
                ? response[@"payload"] : nil;
            NSDictionary *confirmed = [payload[@"snapshot"] isKindOfClass:NSDictionary.class]
                ? payload[@"snapshot"] : nil;
            ODStatusSnapshot *published = confirmed
                ? [ODStatusSnapshot snapshotFromDictionary:confirmed] : nil;
            NSString *failure = nil;
            if (ok && published) {
                ODDaemonCacheStatusSnapshot(published.dictionaryRepresentation);
                ODDaemonRememberStatusError(nil);
            } else if (ok) {
                // The daemon and tweak ship together. Treat an acknowledgement
                // without a usable snapshot as a failed refresh rather than
                // publishing an unverified heartbeat.
                ok = NO;
                failure = @"确认响应没有可用快照";
                ODDaemonRememberStatusError(failure);
            } else {
                id responseMessage = response[@"message"];
                failure = error.localizedDescription
                    ?: ([responseMessage isKindOfClass:NSString.class] ? responseMessage : nil)
                    ?: @"插件没有返回可验证的快照";
                ODDaemonRememberStatusError(failure);
            }
            if (lastState != (ok ? 1 : 0)) {
                if (ok) {
                    applog(@"状态快照已更新（%lu 项能力）",
                           (unsigned long)published.capabilities.count);
                } else {
                    applog(@"状态快照未更新：插件未返回有效心跳（%@）",
                           failure ?: @"invalid snapshot");
                }
                lastState = ok ? 1 : 0;
            }
        }
        sleep(5);
    }
    return NULL;
}

static ODEntry ODEntryFromRPCValue(id value) {
    if (![value isKindOfClass:NSString.class]) return ODEntryMCP;
    NSString *name = [(NSString *)value lowercaseString];
    if ([name isEqualToString:@"console"]) return ODEntryConsole;
    if ([name isEqualToString:@"computer"]) return ODEntryComputer;
    return ODEntryMCP;
}

static NSDictionary *ODRPCFailure(NSString *requestID, ODCode code, NSString *message) {
    return ODChannelResponseWithResult(requestID, [ODResult error:code message:message ?: @""]);
}

static NSString *ODSerializeRPCDictionary(NSDictionary *response) {
    NSString *json = ODChannelSerializeResponse(response);
    return json ?: ODChannelJSONString(ODRPCFailure(
        response[@"request_id"], ODCodeFailed, @"响应编码失败"), NULL) ?: @"{}";
}

NSString *ODDaemonHandleRPCCommand(NSString *command) {
    if (![command hasPrefix:ODChannelRPCPrefix]) {
        return ODChannelJSONString(ODRPCFailure(nil, ODCodeInvalidArgument,
                                                @"不是内部 RPC 请求"), NULL) ?: @"{}";
    }
    NSString *body = [command substringFromIndex:ODChannelRPCPrefix.length];
    NSError *jsonError = nil;
    id object = ODChannelJSONObjectFromString(body, &jsonError);
    if (![object isKindOfClass:NSDictionary.class]) {
        return ODChannelJSONString(ODRPCFailure(nil, ODCodeInvalidArgument,
                                                @"内部 RPC JSON 无效"), NULL) ?: @"{}";
    }
    NSDictionary *request = object;
    NSString *requestID = [request[@"request_id"] isKindOfClass:NSString.class]
        ? request[@"request_id"] : @"";
    NSString *operation = [request[@"op"] isKindOfClass:NSString.class]
        ? request[@"op"] : @"";

    if ([operation isEqualToString:@"channel.chunk"]) {
        NSDictionary *response = ODChannelHandleChunkRequest(request)
            ?: ODRPCFailure(requestID, ODCodeInvalidArgument, @"分块参数无效");
        return ODChannelJSONString(response, NULL) ?: @"{}";
    }

    if ([operation isEqualToString:@"status.read"]) {
        NSDictionary *snapshot = ODDaemonCopyCachedStatusSnapshot();
        ODResult *result = nil;
        if (snapshot) {
            result = [ODResult okWithPayload:@{@"snapshot": snapshot} message:@""];
        } else {
            pthread_mutex_lock(&gODDaemonStatusLock);
            NSString *lastError = [gODDaemonStatusLastError copy];
            pthread_mutex_unlock(&gODDaemonStatusLock);
            NSString *message = lastError.length
                ? [NSString stringWithFormat:@"状态快照尚未就绪（%@）", lastError]
                : @"状态快照尚未就绪";
            result = [ODResult error:ODCodeUnavailable message:message];
        }
        return ODSerializeRPCDictionary(ODChannelResponseWithResult(requestID, result));
    }

    if ([operation isEqualToString:@"legacy"]) {
        NSString *legacy = [request[@"command"] isKindOfClass:NSString.class]
            ? request[@"command"] : @"";
        if (legacy.length == 0) {
            return ODChannelJSONString(ODRPCFailure(requestID, ODCodeInvalidArgument,
                                                    @"缺少旧命令"), NULL) ?: @"{}";
        }
        NSString *output = dispatchCommand(legacy) ?: @"";
        ODResult *result = [ODResult okWithPayload:@{@"output": output} message:@""];
        return ODSerializeRPCDictionary(ODChannelResponseWithResult(requestID, result));
    }

    if (![operation isEqualToString:@"capability"]) {
        return ODChannelJSONString(ODRPCFailure(requestID, ODCodeUnsupported,
                                                @"未知内部 RPC 操作"), NULL) ?: @"{}";
    }

    NSString *capability = [request[@"capability"] isKindOfClass:NSString.class]
        ? request[@"capability"] : @"";
    NSDictionary *params = [request[@"params"] isKindOfClass:NSDictionary.class]
        ? request[@"params"] : @{};
    if (capability.length == 0) {
        return ODChannelJSONString(ODRPCFailure(requestID, ODCodeInvalidArgument,
                                                @"缺少能力名"), NULL) ?: @"{}";
    }
    NSTimeInterval timeout = [request[@"timeout"] doubleValue];
    if (!isfinite(timeout) || timeout <= 0) timeout = 30.0;
    if (timeout > 300.0) timeout = 300.0;

    // 能力只在唯一 owner 进程执行：不在本进程则经内部通道交给插件， 插件再按
    // 同一合同执行；forwarded 标记保证任何情况下都不会形成回环。
    if (![ODCapabilityRegistry capabilityNamed:capability]) {
        BOOL alreadyForwarded = [request[@"forwarded"] boolValue];
        if (!alreadyForwarded) {
            NSMutableDictionary *forwarded = [request mutableCopy];
            forwarded[@"forwarded"] = @YES;
            NSError *forwardError = nil;
            NSDictionary *peerResponse = ODChannelCallLoopback(
                4321, loadToken(), forwarded, timeout, &forwardError);
            if (peerResponse) return ODSerializeRPCDictionary(peerResponse);
            return ODChannelJSONString(ODRPCFailure(
                requestID, ODCodeUnavailable,
                [NSString stringWithFormat:@"插件未响应: %@",
                 forwardError.localizedDescription ?: @"unknown"]), NULL) ?: @"{}";
        }
        return ODChannelJSONString(ODRPCFailure(
            requestID, ODCodeNotFound,
            [NSString stringWithFormat:@"未知能力: %@", capability]), NULL) ?: @"{}";
    }

    ODRequest *routerRequest = [[ODRequest alloc]
        initWithCapability:capability
                     params:params
                  requestID:requestID.length ? requestID : [[NSUUID UUID] UUIDString]
                      entry:ODEntryFromRPCValue(request[@"entry"])
                    timeout:timeout];
    ODResult *result = [[ODRouter sharedRouter] executeRequest:routerRequest];
    return ODSerializeRPCDictionary(ODChannelResponseWithResult(requestID, result));
}
