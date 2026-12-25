#import "ODConsoleInternal.h"
#import "ODChannel.h"
#import "ODCapability.h"
#import "ODRouter.h"
#import "ODStatusSnapshot.h"

static ODEntry ODPluginEntryFromRPCValue(id value) {
    if (![value isKindOfClass:NSString.class]) return ODEntryMCP;
    NSString *name = [(NSString *)value lowercaseString];
    if ([name isEqualToString:@"console"]) return ODEntryConsole;
    if ([name isEqualToString:@"computer"]) return ODEntryComputer;
    return ODEntryMCP;
}

static NSDictionary *ODPluginRPCFailure(NSString *requestID, ODCode code, NSString *message) {
    return ODChannelResponseWithResult(requestID, [ODResult error:code message:message ?: @""]);
}

static NSString *ODPluginSerializeRPC(NSDictionary *response) {
    return ODChannelSerializeResponse(response)
        ?: ODChannelJSONString(ODPluginRPCFailure(
               response[@"request_id"], ODCodeFailed, @"响应编码失败"), NULL) ?: @"{}";
}

NSString *ODPluginHandleRPCCommand(NSString *command) {
    if (![command hasPrefix:ODChannelRPCPrefix]) {
        return ODChannelJSONString(ODPluginRPCFailure(
            nil, ODCodeInvalidArgument, @"不是内部 RPC 请求"), NULL) ?: @"{}";
    }
    NSString *body = [command substringFromIndex:ODChannelRPCPrefix.length];
    NSError *jsonError = nil;
    id object = ODChannelJSONObjectFromString(body, &jsonError);
    if (![object isKindOfClass:NSDictionary.class]) {
        return ODChannelJSONString(ODPluginRPCFailure(
            nil, ODCodeInvalidArgument, @"内部 RPC JSON 无效"), NULL) ?: @"{}";
    }
    NSDictionary *request = object;
    NSString *requestID = [request[@"request_id"] isKindOfClass:NSString.class]
        ? request[@"request_id"] : @"";
    NSString *operation = [request[@"op"] isKindOfClass:NSString.class]
        ? request[@"op"] : @"";
    if ([operation isEqualToString:@"channel.chunk"]) {
        NSDictionary *response = ODChannelHandleChunkRequest(request)
            ?: ODPluginRPCFailure(requestID, ODCodeInvalidArgument, @"分块参数无效");
        return ODChannelJSONString(response, NULL) ?: @"{}";
    }
    if ([operation isEqualToString:@"status.publish"]) {
        // daemon 是状态与心跳的唯一维护者；插件只负责把快照写入自己
        // 用户的偏好域，并补齐只在 SpringBoard 进程里加载的插件能力。
        NSDictionary *incoming = [request[@"snapshot"] isKindOfClass:NSDictionary.class]
            ? request[@"snapshot"] : nil;
        ODStatusSnapshot *snapshot = incoming
            ? [ODStatusSnapshot snapshotFromDictionary:incoming] : nil;
        if (!snapshot) {
            return ODChannelJSONString(ODPluginRPCFailure(
                requestID, ODCodeInvalidArgument, @"状态快照无效"), NULL) ?: @"{}";
        }
        NSMutableArray<NSDictionary<NSString *, id> *> *capabilities =
            [snapshot.capabilities mutableCopy] ?: [NSMutableArray array];
        NSMutableSet<NSString *> *known = [NSMutableSet set];
        for (NSDictionary<NSString *, id> *item in capabilities) {
            if ([item isKindOfClass:NSDictionary.class] &&
                [item[@"name"] isKindOfClass:NSString.class]) {
                [known addObject:item[@"name"]];
            }
        }
        for (NSDictionary<NSString *, id> *local in [ODCapabilityRegistry capabilitiesJSON]) {
            NSString *name = local[@"name"];
            if (![name isKindOfClass:NSString.class] || [known containsObject:name]) continue;
            NSMutableDictionary<NSString *, id> *item = [local mutableCopy];
            item[@"available"] = @YES;
            [capabilities addObject:item];
            [known addObject:name];
        }
        ODStatusSnapshot *published = [ODStatusSnapshot
            snapshotWithUpdatedAt:[NSDate date]
                     capabilities:capabilities
                   operatorLoaded:YES
                          version:snapshot.version];
        BOOL wrote = [ODStatusStore writeSnapshot:published
                                        toDomain:ODStatusPreferencesDomain];
        ODResult *result = wrote
            ? [ODResult okWithPayload:@{@"capabilities": @(capabilities.count)} message:@""]
            : [ODResult error:ODCodeFailed message:@"状态快照写入偏好失败"];
        return ODPluginSerializeRPC(ODChannelResponseWithResult(requestID, result));
    }
    if ([operation isEqualToString:@"capabilities.list"]) {
        ODResult *result = [ODResult
            okWithPayload:@{@"capabilities": [ODCapabilityRegistry capabilitiesJSON]}
                   message:@""];
        return ODPluginSerializeRPC(ODChannelResponseWithResult(requestID, result));
    }
    if (![operation isEqualToString:@"capability"]) {
        return ODChannelJSONString(ODPluginRPCFailure(
            requestID, ODCodeUnsupported, @"未知内部 RPC 操作"), NULL) ?: @"{}";
    }
    NSString *capability = [request[@"capability"] isKindOfClass:NSString.class]
        ? request[@"capability"] : @"";
    NSDictionary *params = [request[@"params"] isKindOfClass:NSDictionary.class]
        ? request[@"params"] : @{};
    if (capability.length == 0) {
        return ODChannelJSONString(ODPluginRPCFailure(
            requestID, ODCodeInvalidArgument, @"缺少能力名"), NULL) ?: @"{}";
    }
    NSTimeInterval timeout = [request[@"timeout"] doubleValue];
    if (!isfinite(timeout) || timeout <= 0) timeout = 30.0;
    if (timeout > 300.0) timeout = 300.0;
    if (![ODCapabilityRegistry capabilityNamed:capability]) {
        BOOL alreadyForwarded = [request[@"forwarded"] boolValue];
        if (!alreadyForwarded) {
            NSMutableDictionary *forwarded = [request mutableCopy];
            forwarded[@"forwarded"] = @YES;
            NSError *forwardError = nil;
            NSDictionary *peerResponse = ODChannelCallLoopback(
                4322, tan_debugToken(), forwarded, timeout, &forwardError);
            if (peerResponse) return ODPluginSerializeRPC(peerResponse);
            return ODChannelJSONString(ODPluginRPCFailure(
                requestID, ODCodeUnavailable,
                [NSString stringWithFormat:@"odebugd 未响应: %@",
                 forwardError.localizedDescription ?: @"unknown"]), NULL) ?: @"{}";
        }
        return ODChannelJSONString(ODPluginRPCFailure(
            requestID, ODCodeNotFound,
            [NSString stringWithFormat:@"未知能力: %@", capability]), NULL) ?: @"{}";
    }
    ODRequest *routerRequest = [[ODRequest alloc]
        initWithCapability:capability
                     params:params
                  requestID:requestID.length ? requestID : [[NSUUID UUID] UUIDString]
                      entry:ODPluginEntryFromRPCValue(request[@"entry"])
                    timeout:timeout];
    ODResult *result = [[ODRouter sharedRouter] executeRequest:routerRequest];
    return ODPluginSerializeRPC(ODChannelResponseWithResult(requestID, result));
}

static BOOL ODPluginShouldForwardCommand(NSString *raw) {
    NSString *command = [raw stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([command isEqualToString:@"!ps"] || [command hasPrefix:@"!ps "] ||
        [command isEqualToString:@"!ls"] || [command hasPrefix:@"!ls "] ||
        [command hasPrefix:@"!cat "] ||
        [command isEqualToString:@"!sys"] || [command hasPrefix:@"!sys "] ||
        [command hasPrefix:@"!plist "] || [command hasPrefix:@"!safe"]) {
        return YES;
    }
    // !notify 的发送归 odebugd；watch/list/log/clear 是进程内观察器，留在这里。
    if ([command hasPrefix:@"!notify "]) {
        NSString *argument = [[command substringFromIndex:8]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *subcommand = [[argument componentsSeparatedByString:@" "].firstObject lowercaseString];
        return !([subcommand isEqualToString:@"watch"] ||
                 [subcommand isEqualToString:@"list"] ||
                 [subcommand isEqualToString:@"log"] ||
                 [subcommand isEqualToString:@"clear"]);
    }
    return NO;
}

BOOL ODPluginForwardCanonicalCommand(int fd, NSString *raw) {
    if (!ODPluginShouldForwardCommand(raw)) return NO;
    NSError *error = nil;
    NSString *output = ODChannelForwardLegacy(4322, tan_debugToken(), raw, &error);
    if (output) {
        tan_sendRsp(fd, output);
    } else {
        tan_sendRsp(fd, [NSString stringWithFormat:
            @"❌ 后台服务 odebugd 未响应，命令未执行：%@\n",
            error.localizedDescription ?: @"unknown"]);
    }
    return YES;
}
