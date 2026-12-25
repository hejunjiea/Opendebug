#import "ODMCP.h"
#import "ODCapability.h"
#import "ODChannel.h"
#import "ODMCPTransfer.h"

#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <netinet/in.h>
#import <pthread.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <unistd.h>

@implementation ODMCPConfiguration
@end

static const NSUInteger ODMCPMaxHeaderBytes = 32 * 1024;
static const NSUInteger ODMCPMaxBodyBytes = 4 * 1024 * 1024;
static NSString * const ODMCPLatestProtocolVersion = @"2025-11-25";
static NSString * const ODMCPInstructions =
    @"OpenDebug MCP: use screenshot and tap_screen for basic control. "
    @"If the device is locked or the screen is off, read /health and use the "
    @"device controls before mutating UI. All tools pass through OpenDebug's "
    @"permission policy, serial queue and request ledger.";

static ODMCPConfiguration *gODMCPConfiguration = nil;
static int gODMCPListenFD = -1;
static uint16_t gODMCPBoundPort = 0;
static BOOL gODMCPStarted = NO;
static pthread_mutex_t gODMCPStateLock = PTHREAD_MUTEX_INITIALIZER;

static NSError *ODMCPMakeError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:@"ODMCP"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description ?: @"MCP 错误"}];
}

static NSSet<NSString *> *ODMCPContractToolNames(void) {
    static NSSet<NSString *> *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet setWithArray:@[
            @"press_volume_up", @"press_volume_down", @"press_power", @"press_home",
            @"wake_and_home", @"toggle_mute", @"tap_screen", @"tap_element",
            @"wait_for_element", @"wait_for_disappear", @"swipe_screen", @"get_screen_info",
            @"screenshot", @"get_clipboard", @"set_clipboard", @"launch_app",
            @"kill_app", @"list_apps", @"list_running_apps", @"get_frontmost_app",
            @"get_ui_elements", @"get_element_at_point", @"ocr_screen", @"describe_screen",
            @"input_text", @"type_text", @"press_key", @"long_press",
            @"double_tap", @"drag_and_drop", @"open_url", @"get_device_info",
            @"run_command", @"get_brightness", @"set_brightness", @"get_volume",
            @"set_volume", @"install_app", @"uninstall_app", @"get_app_info",
            @"list_dir", @"read_file", @"write_file", @"get_syslog",
            @"get_crash_logs", @"read_crash_log",
        ]];
    });
    return names;
}

static NSArray<NSString *> *ODMCPSupportedProtocolVersions(void) {
    return @[@"2025-11-25", @"2025-06-18", @"2025-03-26"];
}

static BOOL ODMCPSchemaIsObject(id schema) {
    if (![schema isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dictionary = schema;
    return [dictionary[@"type"] isKindOfClass:NSString.class] &&
           [dictionary[@"type"] isEqualToString:@"object"];
}

static NSArray<NSDictionary<NSString *, id> *> *ODMCPFilterContractTools(NSArray *catalog) {
    NSSet<NSString *> *names = ODMCPContractToolNames();
    NSMutableArray<NSDictionary<NSString *, id> *> *result = [NSMutableArray array];
    for (id entry in catalog) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *item = entry;
        NSString *name = [item[@"name"] isKindOfClass:NSString.class] ? item[@"name"] : nil;
        if (!name || ![names containsObject:name]) continue;
        [result addObject:item];
    }
    return [result copy];
}

static NSArray<NSDictionary<NSString *, id> *> *ODMCPMergedToolCatalog(ODMCPConfiguration *configuration) {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *byName =
        [NSMutableDictionary dictionary];
    for (NSDictionary *item in ODMCPFilterContractTools([ODCapabilityRegistry capabilitiesJSON])) {
        NSMutableDictionary *copy = [item mutableCopy];
        copy[@"source"] = @"local";
        byName[item[@"name"]] = [copy copy];
    }
    NSArray *remote = configuration.remoteCatalogProvider
        ? configuration.remoteCatalogProvider(NO) : nil;
    if ([remote isKindOfClass:NSArray.class]) {
        for (NSDictionary *item in ODMCPFilterContractTools(remote)) {
            if (byName[item[@"name"]]) continue;
            NSMutableDictionary *copy = [item mutableCopy];
            copy[@"source"] = @"remote";
            byName[item[@"name"]] = [copy copy];
        }
    }
    NSArray<NSString *> *sorted = [[byName allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:sorted.count];
    for (NSString *name in sorted) {
        [result addObject:byName[name]];
    }
    return [result copy];
}

static NSDictionary<NSString *, id> *ODMCPRemoteDescriptor(NSArray *catalog, NSString *capability) {
    for (id entry in catalog) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *item = entry;
        if ([item[@"name"] isKindOfClass:NSString.class] &&
            [item[@"name"] isEqualToString:capability]) {
            return item;
        }
    }
    return nil;
}

static NSRange ODMCPFindHeaderTerminator(NSData *data) {
    static NSData *crlf = nil;
    static NSData *lf = nil;
    if (!crlf) {
        crlf = [NSData dataWithBytes:"\r\n\r\n" length:4];
        lf = [NSData dataWithBytes:"\n\n" length:2];
    }
    NSRange full = NSMakeRange(0, data.length);
    NSRange a = [data rangeOfData:crlf options:0 range:full];
    NSRange b = [data rangeOfData:lf options:0 range:full];
    if (a.location != NSNotFound && (b.location == NSNotFound || a.location <= b.location)) {
        return a;
    }
    return b;
}

static BOOL ODMCPReadMore(int fd, NSMutableData *buffer, NSUInteger maxBytes,
                          int *status, NSString **message) {
    uint8_t chunk[4096];
    for (;;) {
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n > 0) {
            [buffer appendBytes:chunk length:(NSUInteger)n];
            if (buffer.length > maxBytes) {
                if (status) *status = 413;
                if (message) *message = @"请求超出大小上限";
                return NO;
            }
            return YES;
        }
        if (n == 0) {
            if (status) *status = 400;
            if (message) *message = @"连接提前关闭";
            return NO;
        }
        if (errno == EINTR) continue;
        if (status) *status = (errno == EAGAIN || errno == EWOULDBLOCK) ? 408 : 400;
        if (message) {
            *message = (errno == EAGAIN || errno == EWOULDBLOCK)
                ? @"读取请求超时" : [NSString stringWithFormat:@"读取请求失败 (errno=%d)", errno];
        }
        return NO;
    }
}

static NSData *ODMCPDecodeChunkedBody(int fd, NSMutableData *raw,
                                      NSUInteger limit, int *status, NSString **message) {
    static NSData *crlf = nil;
    if (!crlf) crlf = [NSData dataWithBytes:"\r\n" length:2];
    NSMutableData *decoded = [NSMutableData data];
    for (;;) {
        NSRange line = [raw rangeOfData:crlf options:0 range:NSMakeRange(0, raw.length)];
        while (line.location == NSNotFound) {
            if (!ODMCPReadMore(fd, raw, limit + 64 * 1024, status, message)) return nil;
            line = [raw rangeOfData:crlf options:0 range:NSMakeRange(0, raw.length)];
        }
        NSString *lineText = [[NSString alloc] initWithData:[raw subdataWithRange:
            NSMakeRange(0, line.location)] encoding:NSUTF8StringEncoding];
        NSString *sizeText = [[lineText componentsSeparatedByString:@";"] firstObject] ?: @"";
        sizeText = [sizeText stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        const char *hex = sizeText.UTF8String;
        char *end = NULL;
        unsigned long long chunkSize = hex ? strtoull(hex, &end, 16) : 0;
        if (!hex || end == hex || (end && *end != '\0') || chunkSize > limit) {
            if (status) *status = 400;
            if (message) *message = @"分块编码无效";
            return nil;
        }
        [raw replaceBytesInRange:NSMakeRange(0, line.location + line.length)
                       withBytes:NULL length:0];
        if (chunkSize == 0) {
            // 结束块之后可能还有 trailer，直到空行为止。
            for (;;) {
                NSRange trailer = [raw rangeOfData:crlf options:0
                                             range:NSMakeRange(0, raw.length)];
                while (trailer.location == NSNotFound) {
                    if (!ODMCPReadMore(fd, raw, limit + 64 * 1024, status, message)) return nil;
                    trailer = [raw rangeOfData:crlf options:0 range:NSMakeRange(0, raw.length)];
                }
                [raw replaceBytesInRange:NSMakeRange(0, trailer.location + trailer.length)
                               withBytes:NULL length:0];
                if (trailer.location == 0) break;
            }
            return [decoded copy];
        }
        if (decoded.length + chunkSize > limit) {
            if (status) *status = 413;
            if (message) *message = @"请求超出大小上限";
            return nil;
        }
        NSUInteger needed = (NSUInteger)chunkSize + crlf.length;
        while (raw.length < needed) {
            if (!ODMCPReadMore(fd, raw, limit + 64 * 1024, status, message)) return nil;
        }
        [decoded appendBytes:raw.bytes length:(NSUInteger)chunkSize];
        [raw replaceBytesInRange:NSMakeRange(0, needed) withBytes:NULL length:0];
    }
}

static BOOL ODMCPReadRequest(int fd, NSString **outMethod, NSString **outPath,
                             NSDictionary **outHeaders, NSData **outBody, NSData **outLeftover,
                             int *status, NSString **message) {
    NSMutableData *raw = [NSMutableData data];
    NSRange term = NSMakeRange(NSNotFound, 0);
    for (;;) {
        term = ODMCPFindHeaderTerminator(raw);
        if (term.location != NSNotFound) break;
        if (raw.length > ODMCPMaxHeaderBytes) {
            *status = 431;
            *message = @"请求头过大";
            return NO;
        }
        if (!ODMCPReadMore(fd, raw, ODMCPMaxHeaderBytes, status, message)) return NO;
    }
    NSData *headerData = [raw subdataWithRange:NSMakeRange(0, term.location)];
    [raw replaceBytesInRange:NSMakeRange(0, term.location + term.length)
                   withBytes:NULL length:0];
    NSString *headerText = [[NSString alloc] initWithData:headerData
                                                  encoding:NSUTF8StringEncoding];
    if (headerText.length == 0) {
        *status = 400;
        *message = @"请求为空";
        return NO;
    }
    NSArray<NSString *> *lines = [headerText componentsSeparatedByString:@"\n"];
    NSArray<NSString *> *requestLine = [[lines firstObject] componentsSeparatedByString:@" "];
    if (requestLine.count < 2) {
        *status = 400;
        *message = @"请求行无效";
        return NO;
    }
    NSString *method = [requestLine[0] uppercaseString];
    NSString *target = requestLine[1];
    NSString *path = [[target componentsSeparatedByString:@"?"] firstObject] ?: @"/";
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = [lines[i] stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"\r"]];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *key = [[line substringToIndex:colon.location] lowercaseString];
        NSString *value = [[line substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (key.length > 0) headers[key] = value ?: @"";
    }
    // 大文件上传：头读完即交给流式处理器，已多读的字节作为 leftover 一并交出。
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/upload_file"]) {
        *outMethod = method;
        *outPath = target;
        *outHeaders = [headers copy];
        *outBody = [NSData data];
        if (outLeftover) *outLeftover = raw;
        return YES;
    }
    NSData *body = [NSData data];
    NSString *transferEncoding = headers[@"transfer-encoding"];
    if (transferEncoding && [[transferEncoding lowercaseString] containsString:@"chunked"]) {
        body = ODMCPDecodeChunkedBody(fd, raw, ODMCPMaxBodyBytes, status, message);
        if (!body) return NO;
    } else if (headers[@"content-length"]) {
        NSString *lengthText = [[headers[@"content-length"]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] copy];
        const char *utf8 = lengthText.UTF8String;
        char *end = NULL;
        unsigned long long length = utf8 ? strtoull(utf8, &end, 10) : 0;
        if (!utf8 || end == utf8 || (end && *end != '\0')) {
            *status = 400;
            *message = @"Content-Length 无效";
            return NO;
        }
        if (length > ODMCPMaxBodyBytes) {
            *status = 413;
            *message = @"请求体超出 4 MiB 上限";
            return NO;
        }
        while (raw.length < (NSUInteger)length) {
            if (!ODMCPReadMore(fd, raw, ODMCPMaxBodyBytes + 64 * 1024, status, message)) return NO;
        }
        body = [raw subdataWithRange:NSMakeRange(0, (NSUInteger)length)];
    }
    *outMethod = method;
    *outPath = target;
    *outHeaders = [headers copy];
    *outBody = body ?: [NSData data];
    if (outLeftover) *outLeftover = nil;
    return YES;
}

static NSDictionary<NSString *, id> *ODMCPJSONRPCError(id requestID,
                                                        NSInteger code,
                                                        NSString *message) {
    return @{
        @"jsonrpc": @"2.0",
        @"id": requestID ?: [NSNull null],
        @"error": @{@"code": @(code), @"message": message ?: @""},
    };
}

static NSDictionary<NSString *, id> *ODMCPJSONRPCResult(id requestID, id result) {
    return @{
        @"jsonrpc": @"2.0",
        @"id": requestID ?: [NSNull null],
        @"result": result ?: @{},
    };
}

static NSString *ODMCPTrimHeader(NSDictionary<NSString *, NSString *> *headers, NSString *key) {
    id value = headers[key];
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [(NSString *)value
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

static BOOL ODMCPAuthorized(ODMCPConfiguration *configuration,
                            NSDictionary<NSString *, NSString *> *headers) {
    NSString *token = configuration.tokenProvider ? configuration.tokenProvider() : nil;
    if (token.length == 0) return YES;
    NSString *authorization = headers[@"authorization"];
    if (authorization.length == 0) return NO;
    NSRange space = [authorization rangeOfString:@" "];
    if (space.location == NSNotFound) return NO;
    NSString *scheme = [authorization substringToIndex:space.location];
    NSString *given = [[authorization substringFromIndex:space.location + 1]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [[scheme lowercaseString] isEqualToString:@"bearer"] &&
           [given isEqualToString:token];
}

static NSDictionary<NSString *, id> *ODMCPHealth(ODMCPConfiguration *configuration) {
    NSArray *local = ODMCPFilterContractTools([ODCapabilityRegistry capabilitiesJSON]);
    NSArray *remote = configuration.remoteCatalogProvider
        ? ODMCPFilterContractTools(configuration.remoteCatalogProvider(NO)) : @[];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSDictionary *item in local) {
        if ([item[@"name"] isKindOfClass:NSString.class]) [names addObject:item[@"name"]];
    }
    for (NSDictionary *item in remote) {
        if ([item[@"name"] isKindOfClass:NSString.class]) [names addObject:item[@"name"]];
    }
    NSUInteger total = [ODMCPContractToolNames() count];
    return @{
        @"status": @"ok",
        @"server": configuration.serverName ?: @"OpenDebug",
        @"version": configuration.version ?: @"",
        @"port": @(gODMCPBoundPort ?: configuration.port),
        @"transport": @"http",
        @"protocolVersion": ODMCPLatestProtocolVersion,
        @"supportedProtocolVersions": ODMCPSupportedProtocolVersions(),
        @"authRequired": @((configuration.tokenProvider ? configuration.tokenProvider() : @"").length > 0),
        @"capabilities": @{
            @"mcpTools": @(names.count),
            @"total": @(total),
            @"local": @(local.count),
            @"remote": @(remote.count),
        },
    };
}

static NSDictionary<NSString *, id> *ODMCPToolErrorText(NSString *text) {
    return @{
        @"content": @[@{@"type": @"text", @"text": text ?: @"工具执行失败"}],
        @"isError": @YES,
    };
}

static NSDictionary<NSString *, id> *ODMCPToolSuccessText(NSString *text) {
    return @{@"content": @[@{@"type": @"text", @"text": text ?: @""}]};
}

static NSString *ODMCPResultText(ODResult *result) {
    if (result.message.length > 0) return result.message;
    id output = result.payload[@"output"];
    if ([output isKindOfClass:NSString.class] && [(NSString *)output length] > 0) {
        return output;
    }
    if (result.payload.count > 0) {
        NSError *error = nil;
        NSString *json = ODChannelJSONString(result.payload, &error);
        if (json.length > 0) return json;
    }
    return result.isSuccess ? @"OK" : @"工具执行失败";
}

// 批次5：与旧 ios-mcp 对齐的 structuredContent 工具集合。install_app / uninstall_app
// 保持纯文本结果；其余七个系统工具在支持 structuredContent 的协议版本下同时给出
// JSON 文本镜像与结构化对象。
static NSSet<NSString *> *ODMCPStructuredToolNames(void) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[@"run_command", @"list_dir", @"read_file", @"write_file",
                                      @"get_syslog", @"get_crash_logs", @"read_crash_log"]];
    });
    return names;
}

/// structuredContent 自 2025-06-18 起进入 MCP 规范；旧客户端（2025-03-26 及更早）只读取文本。
static BOOL ODMCPClientSupportsStructuredContent(NSDictionary<NSString *, NSString *> *headers) {
    NSString *version = ODMCPTrimHeader(headers, @"mcp-protocol-version");
    return !(version.length > 0 && [version isEqualToString:@"2025-03-26"]);
}

/// 大响应（>16 KiB）不再重复发送完整 JSON 文本镜像，只保留指向 structuredContent 的提示。
static NSDictionary<NSString *, id> *ODMCPStructuredToolResult(NSDictionary<NSString *, id> *payload, BOOL isError, NSDictionary<NSString *, NSString *> *headers) {
    NSError *error = nil;
    NSString *json = ODChannelJSONString(payload ?: @{}, &error);
    if (json.length == 0) json = @"{}";
    if (!ODMCPClientSupportsStructuredContent(headers)) return isError ? ODMCPToolErrorText(json) : ODMCPToolSuccessText(json);
    NSString *mirror = json.length > 16u * 1024u
        ? [NSString stringWithFormat:@"[structured result: %lu bytes in structuredContent; text mirror omitted]", (unsigned long)json.length]
        : json;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"content"] = @[@{@"type": @"text", @"text": mirror}];
    out[@"structuredContent"] = payload ?: @{};
    if (isError) out[@"isError"] = @YES;
    return out;
}

static NSString *ODMCPRequestIDForCall(NSDictionary<NSString *, NSString *> *headers,
                                        NSDictionary<NSString *, id> *arguments) {
    NSString *headerID = ODMCPTrimHeader(headers, @"x-request-id");
    if (headerID.length > 0 && headerID.length <= 256) return headerID;
    id supplied = arguments[@"_request_id"];
    if ([supplied isKindOfClass:NSString.class] &&
        [(NSString *)supplied length] > 0 && [(NSString *)supplied length] <= 256) {
        return supplied;
    }
    return [[NSUUID UUID] UUIDString];
}

static NSTimeInterval ODMCPTimeoutForHeaders(NSDictionary<NSString *, NSString *> *headers) {
    NSString *text = ODMCPTrimHeader(headers, @"x-timeout-ms");
    if (text.length == 0) return 30.0;
    long long milliseconds = [text longLongValue];
    if (milliseconds < 100) milliseconds = 100;
    if (milliseconds > 300000) milliseconds = 300000;
    return (NSTimeInterval)milliseconds / 1000.0;
}

static NSDictionary<NSString *, id> *ODMCPToolCall(ODMCPConfiguration *configuration,
                                                    id requestID,
                                                    NSDictionary *params,
                                                    NSDictionary<NSString *, NSString *> *headers) {
    NSString *name = [params[@"name"] isKindOfClass:NSString.class] ? params[@"name"] : nil;
    if (name.length == 0) {
        return ODMCPJSONRPCError(requestID, -32602, @"tools/call 缺少工具名");
    }
    if (![ODMCPContractToolNames() containsObject:name]) {
        return ODMCPJSONRPCError(requestID, -32602,
                                 [NSString stringWithFormat:@"Unknown tool: %@", name]);
    }
    NSMutableDictionary *arguments = [NSMutableDictionary dictionary];
    if ([params[@"arguments"] isKindOfClass:NSDictionary.class]) {
        [arguments addEntriesFromDictionary:params[@"arguments"]];
    }
    NSString *suppliedRequestID = [params[@"_request_id"] isKindOfClass:NSString.class]
        ? params[@"_request_id"] : nil;
    if (suppliedRequestID.length > 0 && !arguments[@"_request_id"]) {
        arguments[@"_request_id"] = suppliedRequestID;
    }
    NSString *requestIDString = ODMCPRequestIDForCall(headers, arguments);
    [arguments removeObjectForKey:@"_request_id"];
    NSTimeInterval timeout = ODMCPTimeoutForHeaders(headers);

    if ([name isEqualToString:@"screenshot"]) {
        NSString *path = [NSString stringWithFormat:@"/tmp/odmcp-shot-%@.jpg",
                          [[NSUUID UUID] UUIDString]];
        arguments[@"path"] = path;
        // 返回体是图片本身；每次调用都重新截图，不把路径结果放进幂等缓存。
        ODResult *result = [[ODRouter sharedRouter]
            executeCapability:@"screenshot"
                       params:[arguments copy]
                    requestID:[[NSUUID UUID] UUIDString]
                        entry:ODEntryMCP
                      timeout:timeout];
        if (!result.isSuccess) {
            return ODMCPToolErrorText([NSString stringWithFormat:@"Screenshot failed: %@",
                                       ODMCPResultText(result)]);
        }
        struct stat info;
        BOOL regular = (lstat(path.UTF8String, &info) == 0 && S_ISREG(info.st_mode));
        NSData *jpeg = regular ? [NSData dataWithContentsOfFile:path] : nil;
        unlink(path.UTF8String);
        if (jpeg.length == 0 || jpeg.length > 16 * 1024 * 1024) {
            return ODMCPToolErrorText(@"Screenshot failed: 图片文件为空或无法读取");
        }
        return @{
            @"content": @[@{@"type": @"image",
                            @"data": [jpeg base64EncodedStringWithOptions:0],
                            @"mimeType": @"image/jpeg"}],
        };
    }

    ODResult *result = [[ODRouter sharedRouter]
        executeCapability:name
                   params:[arguments copy]
                requestID:requestIDString
                    entry:ODEntryMCP
                  timeout:timeout];
    if (result.code == ODCodeNotFound) {
        return ODMCPToolErrorText([NSString stringWithFormat:@"工具未就绪：%@", name]);
    }
    if ([ODMCPStructuredToolNames() containsObject:name]) {
        NSDictionary *payload = [result.payload isKindOfClass:NSDictionary.class] ? result.payload : nil;
        if (payload.count > 0) {
            return ODMCPStructuredToolResult(payload, !result.isSuccess, headers);
        }
        if (!result.isSuccess) return ODMCPToolErrorText(ODMCPResultText(result));
        return ODMCPToolSuccessText(ODMCPResultText(result));
    }
    if ([name isEqualToString:@"tap_screen"]) {
        if (result.isSuccess) {
            double x = [arguments[@"x"] doubleValue];
            double y = [arguments[@"y"] doubleValue];
            return ODMCPToolSuccessText([NSString stringWithFormat:@"Tapped at (%.1f, %.1f)", x, y]);
        }
        NSString *message = ODMCPResultText(result);
        if ([message hasPrefix:@"FAIL:"]) message = [message substringFromIndex:5];
        return ODMCPToolErrorText([NSString stringWithFormat:@"Tap failed: %@",
                                   message.length ? message : @"unknown"]);
    }
    if (!result.isSuccess) {
        return ODMCPToolErrorText(ODMCPResultText(result));
    }
    return ODMCPToolSuccessText(ODMCPResultText(result));
}

static NSDictionary<NSString *, id> *ODMCPHandleRPC(ODMCPConfiguration *configuration,
                                                     id object,
                                                     NSDictionary<NSString *, NSString *> *headers) {
    if (![object isKindOfClass:NSDictionary.class]) {
        return ODMCPJSONRPCError(nil, -32600, @"Invalid Request");
    }
    NSDictionary *message = object;
    id requestID = message[@"id"];
    NSString *jsonrpc = [message[@"jsonrpc"] isKindOfClass:NSString.class]
        ? message[@"jsonrpc"] : nil;
    NSString *method = [message[@"method"] isKindOfClass:NSString.class]
        ? message[@"method"] : nil;
    if (![jsonrpc isEqualToString:@"2.0"] || method.length == 0) {
        return ODMCPJSONRPCError(requestID, -32600, @"Invalid Request");
    }
    BOOL isNotification = (requestID == nil);
    if (isNotification && [method hasPrefix:@"notifications/"]) return nil;
    NSDictionary *params = [message[@"params"] isKindOfClass:NSDictionary.class]
        ? message[@"params"] : @{};

    if ([method isEqualToString:@"initialize"]) {
        if (isNotification) return nil;
        NSString *requested = [params[@"protocolVersion"] isKindOfClass:NSString.class]
            ? params[@"protocolVersion"] : nil;
        NSString *selected = [ODMCPSupportedProtocolVersions() containsObject:requested ?: @""]
            ? requested : ODMCPLatestProtocolVersion;
        NSDictionary *result = @{
            @"protocolVersion": selected,
            @"capabilities": @{@"tools": @{@"listChanged": @NO}},
            @"serverInfo": @{
                @"name": configuration.serverName ?: @"OpenDebug",
                @"version": configuration.version ?: @"",
            },
            @"_meta": @{
                @"protocolCompatibility": @{
                    @"selected": selected,
                    @"supported": ODMCPSupportedProtocolVersions(),
                },
            },
            @"instructions": ODMCPInstructions,
        };
        return ODMCPJSONRPCResult(requestID, result);
    }
    if ([method isEqualToString:@"ping"]) {
        return isNotification ? nil : ODMCPJSONRPCResult(requestID, @{});
    }
    if ([method isEqualToString:@"tools/list"]) {
        if (isNotification) return nil;
        NSMutableArray *tools = [NSMutableArray array];
        for (NSDictionary *item in ODMCPMergedToolCatalog(configuration)) {
            id schema = ODMCPSchemaIsObject(item[@"schema"]) ? item[@"schema"] : @{@"type": @"object"};
            NSString *summary = [item[@"summary"] isKindOfClass:NSString.class]
                ? item[@"summary"] : @"";
            [tools addObject:@{
                @"name": item[@"name"],
                @"description": summary.length ? summary : item[@"name"],
                @"inputSchema": schema,
            }];
        }
        return ODMCPJSONRPCResult(requestID, @{@"tools": tools});
    }
    if ([method isEqualToString:@"tools/call"]) {
        if (isNotification) return nil;
        NSDictionary *toolResult = ODMCPToolCall(configuration, requestID, params, headers);
        NSDictionary *response = [toolResult[@"jsonrpc"] isEqualToString:@"2.0"]
            ? toolResult
            : ODMCPJSONRPCResult(requestID, toolResult);
        return isNotification ? nil : response;
    }
    return ODMCPJSONRPCError(requestID, -32601,
                             [NSString stringWithFormat:@"Method not found: %@", method]);
}

static void ODMCPHandleConnection(ODMCPConfiguration *configuration, int fd) {
    int status = 400;
    NSString *message = @"Bad Request";
    NSString *method = nil;
    NSString *path = nil;
    NSDictionary *headers = nil;
    NSData *body = nil;
    NSData *leftover = nil;
    if (!ODMCPReadRequest(fd, &method, &path, &headers, &body, &leftover, &status, &message)) {
        ODMCPReplyText(fd, status, @"Bad Request", message);
        return;
    }
    if (!ODMCPAuthorized(configuration, headers)) {
        ODMCPReplyText(fd, 401, @"Unauthorized", @"需要 Authorization: Bearer <token>");
        return;
    }
    NSString *target = path;
    path = [[target componentsSeparatedByString:@"?"] firstObject] ?: @"/";
    if ([path isEqualToString:@"/upload_file"] || [path isEqualToString:@"/download_file"]) {
        ODMCPHandleTransfer(fd, method, target, headers, leftover);
        return;
    }
    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) {
        ODMCPReplyJSON(fd, ODMCPHealth(configuration), 200);
        return;
    }
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/mcp"]) {
        NSError *error = nil;
        id object = body.length > 0
            ? [NSJSONSerialization JSONObjectWithData:body options:0 error:&error] : nil;
        if (!object) {
            ODMCPReplyJSON(fd, ODMCPJSONRPCError(nil, -32700, @"Parse error"), 200);
            return;
        }
        id response = ODMCPHandleRPC(configuration, object, headers);
        if (!response) {
            ODMCPWriteResponse(fd, 202, @"Accepted", @"application/json; charset=utf-8",
                               [NSData data]);
        } else {
            ODMCPReplyJSON(fd, response, 200);
        }
        return;
    }
    ODMCPReplyText(fd, 404, @"Not Found", @"未知端点");
}

static void *ODMCPClientThread(void *argument) {
    int fd = (int)(intptr_t)argument;
    @autoreleasepool {
        struct timeval timeout = {.tv_sec = 10, .tv_usec = 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
#ifdef SO_NOSIGPIPE
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
        ODMCPHandleConnection(gODMCPConfiguration, fd);
        // 响应写完后半关闭写端并短暂丢弃客户端尚未发送完的请求体：
        // 带着未读数据 close 会让内核发 RST，客户端可能因此丢失已发出的错误响应体。
        shutdown(fd, SHUT_WR);
        struct timeval linger = {.tv_sec = 0, .tv_usec = 200 * 1000};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &linger, sizeof(linger));
        uint8_t sink[4096];
        size_t drained = 0;
        while (drained < 1024 * 1024) {
            ssize_t n = recv(fd, sink, sizeof(sink), 0);
            if (n > 0) { drained += (size_t)n; continue; }
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        close(fd);
    }
    return NULL;
}

static void *ODMCPAcceptThread(void *unused) {
    (void)unused;
    for (;;) {
        int fd = accept(gODMCPListenFD, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR) continue;
            usleep(100 * 1000);
            continue;
        }
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        pthread_t thread;
        if (pthread_create(&thread, NULL, ODMCPClientThread, (void *)(intptr_t)fd) == 0) {
            pthread_detach(thread);
        } else {
            close(fd);
        }
    }
    return NULL;
}

BOOL ODMCPStartServer(ODMCPConfiguration *configuration, NSError **error) {
    if (!configuration || configuration.port == 0) {
        if (error) *error = ODMCPMakeError(1, @"MCP 端口无效");
        return NO;
    }
    pthread_mutex_lock(&gODMCPStateLock);
    if (gODMCPStarted) {
        pthread_mutex_unlock(&gODMCPStateLock);
        if (error) *error = ODMCPMakeError(2, @"MCP 服务已经启动");
        return NO;
    }
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        pthread_mutex_unlock(&gODMCPStateLock);
        if (error) *error = ODMCPMakeError(3, [NSString stringWithFormat:@"创建 socket 失败 (errno=%d)", errno]);
        return NO;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons(configuration.port);
    address.sin_addr.s_addr = htonl(configuration.bindAny ? INADDR_ANY : INADDR_LOOPBACK);
    if (bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        listen(fd, 16) != 0) {
        int saved = errno;
        close(fd);
        pthread_mutex_unlock(&gODMCPStateLock);
        if (error) {
            NSString *reason = saved == EADDRINUSE
                ? [NSString stringWithFormat:@"端口 %u 已被占用（旧 ios-mcp 可能在线），未并行启动第二套服务", configuration.port]
                : [NSString stringWithFormat:@"绑定端口 %u 失败 (errno=%d)", configuration.port, saved];
            *error = ODMCPMakeError(saved, reason);
        }
        return NO;
    }
    struct sockaddr_in boundAddress;
    socklen_t boundLength = sizeof(boundAddress);
    if (getsockname(fd, (struct sockaddr *)&boundAddress, &boundLength) == 0) {
        gODMCPBoundPort = ntohs(boundAddress.sin_port);
    } else {
        gODMCPBoundPort = configuration.port;
    }
    gODMCPListenFD = fd;
    gODMCPConfiguration = configuration;
    gODMCPStarted = YES;
    ODRouter *router = [ODRouter sharedRouter];
    router.remoteDescriptorProvider = ^NSDictionary<NSString *, id> *(NSString *capability) {
        NSArray *catalog = configuration.remoteCatalogProvider
            ? configuration.remoteCatalogProvider(NO) : nil;
        return ODMCPRemoteDescriptor(catalog, capability);
    };
    router.remoteCapabilityExecutor = configuration.remoteExecutor;
    pthread_t thread;
    if (pthread_create(&thread, NULL, ODMCPAcceptThread, NULL) != 0) {
        close(fd);
        gODMCPListenFD = -1;
        gODMCPStarted = NO;
        gODMCPConfiguration = nil;
        pthread_mutex_unlock(&gODMCPStateLock);
        if (error) *error = ODMCPMakeError(4, @"启动 MCP 监听线程失败");
        return NO;
    }
    pthread_detach(thread);
    pthread_mutex_unlock(&gODMCPStateLock);
    return YES;
}
