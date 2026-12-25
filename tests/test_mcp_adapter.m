#import <Foundation/Foundation.h>
#import "ODCapability.h"
#import "ODMCP.h"
#import "ODRouter.h"
#import <arpa/inet.h>
#import <errno.h>
#import <math.h>
#import <netinet/in.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

NSString *gJbroot = nil;

static NSArray<NSDictionary<NSString *, id> *> *gRemoteCatalog = nil;
static int gTapCalls = 0;
static int gShotCalls = 0;
static int gInfoCalls = 0;
static BOOL gFailTap = NO;
static BOOL gFailShot = NO;
static NSString *gLastTapRequestID = nil;
static NSString *gLastShotPath = nil;
static double gLastTapX = 0;
static double gLastTapY = 0;
static ODEntry gLastTapEntry = ODEntryComputer;

static void require(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static uint16_t pickPort(void) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    require(fd >= 0, @"socket");
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    require(bind(fd, (struct sockaddr *)&address, sizeof(address)) == 0, @"bind ephemeral");
    socklen_t length = sizeof(address);
    require(getsockname(fd, (struct sockaddr *)&address, &length) == 0, @"getsockname");
    uint16_t port = ntohs(address.sin_port);
    close(fd);
    return port;
}

static int listenOn(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    require(fd >= 0, @"blocker socket");
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    require(bind(fd, (struct sockaddr *)&address, sizeof(address)) == 0, @"blocker bind");
    require(listen(fd, 1) == 0, @"blocker listen");
    return fd;
}

static void writeAll(int fd, const void *bytes, size_t length) {
    const uint8_t *data = bytes;
    size_t offset = 0;
    while (offset < length) {
        ssize_t n = send(fd, data + offset, length - offset, 0);
        if (n < 0 && errno == EINTR) continue;
        require(n > 0, @"send");
        offset += (size_t)n;
    }
}

static NSDictionary *httpRequest(uint16_t port, NSString *method, NSString *path,
                                 NSData *body, NSString *token,
                                 NSDictionary<NSString *, NSString *> *extraHeaders,
                                 int *statusOut, NSData **bodyOut) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    struct timeval timeout = {.tv_sec = 8, .tv_usec = 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
        close(fd);
        return nil;
    }
    NSMutableString *head = [NSMutableString stringWithFormat:
        @"%@ %@ HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Length: %lu\r\n",
        method, path, (unsigned long)(body ? body.length : 0)];
    if (body.length > 0) [head appendString:@"Content-Type: application/json\r\n"];
    if (token.length > 0) [head appendFormat:@"Authorization: Bearer %@\r\n", token];
    for (NSString *key in extraHeaders) {
        [head appendFormat:@"%@: %@\r\n", key, extraHeaders[key]];
    }
    [head appendString:@"\r\n"];
    NSMutableData *request = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (body.length > 0) [request appendData:body];
    writeAll(fd, request.bytes, request.length);
    NSMutableData *response = [NSMutableData data];
    uint8_t buffer[8192];
    for (;;) {
        ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        [response appendBytes:buffer length:(NSUInteger)n];
    }
    close(fd);
    if (response.length == 0) return nil;
    NSString *text = [[NSString alloc] initWithData:response encoding:NSISOLatin1StringEncoding];
    NSRange separator = [text rangeOfString:@"\r\n\r\n"];
    if (separator.location == NSNotFound) return nil;
    NSString *headText = [text substringToIndex:separator.location];
    NSString *statusLine = [[headText componentsSeparatedByString:@"\r\n"] firstObject]
        ?: [[headText componentsSeparatedByString:@"\n"] firstObject];
    NSArray<NSString *> *statusParts = [statusLine componentsSeparatedByString:@" "];
    int status = statusParts.count > 1 ? [statusParts[1] intValue] : 0;
    if (statusOut) *statusOut = status;
    NSData *responseBody = [response subdataWithRange:
        NSMakeRange(separator.location + separator.length,
                    response.length - separator.location - separator.length)];
    if (bodyOut) *bodyOut = responseBody;
    if (responseBody.length == 0) return @{};
    id object = [NSJSONSerialization JSONObjectWithData:responseBody options:0 error:NULL];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSDictionary *rpc(uint16_t port, NSString *token, id object,
                         NSDictionary<NSString *, NSString *> *headers,
                         int *statusOut) {
    NSData *body = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return httpRequest(port, @"POST", @"/mcp", body, token, headers, statusOut, NULL);
}

static NSArray<NSDictionary<NSString *, id> *> *buildCatalog(void) {
    return @[
        @{
            @"name": @"screenshot",
            @"risk": @"view",
            @"summary": @"Mock screenshot capture",
            @"schema": @{
                @"type": @"object",
                @"properties": @{@"path": @{@"type": @"string"}},
                @"additionalProperties": @NO,
            },
        },
        @{
            @"name": @"tap_screen",
            @"risk": @"control",
            @"summary": @"Mock tap",
            @"schema": @{
                @"type": @"object",
                @"properties": @{
                    @"x": @{@"type": @"number"},
                    @"y": @{@"type": @"number"},
                },
                @"required": @[@"x", @"y"],
                @"additionalProperties": @NO,
            },
        },
        @{
            @"name": @"get_screen_info",
            @"risk": @"view",
            @"summary": @"Mock screen info",
            @"schema": @{@"type": @"object", @"additionalProperties": @NO},
        },
        @{
            @"name": @"debug_eval",
            @"risk": @"system",
            @"summary": @"Must be filtered from MCP",
            @"schema": @{@"type": @"object"},
        },
    ];
}

int main(void) {
    @autoreleasepool {
        gRemoteCatalog = buildCatalog();
        [ODRouter sharedRouter].permissionPolicy =
            [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:NO];
        uint16_t port = pickPort();

        ODMCPConfiguration *configuration = [[ODMCPConfiguration alloc] init];
        configuration.port = port;
        configuration.bindAny = NO;
        configuration.serverName = @"OpenDebug";
        configuration.version = @"1.0-test";
        configuration.tokenProvider = ^NSString * _Nullable(void) {
            return @"mcp-test-token";
        };
        configuration.remoteCatalogProvider = ^NSArray<NSDictionary<NSString *, id> *> * _Nullable(BOOL refresh) {
            (void)refresh;
            return gRemoteCatalog;
        };
        configuration.remoteExecutor = ^ODResult * _Nullable(ODRequest *request, ODRisk risk) {
            (void)risk;
            if ([request.capability isEqualToString:@"screenshot"]) {
                gShotCalls++;
                gLastShotPath = request.params[@"path"];
                if (gFailShot) {
                    return [ODResult error:ODCodeFailed message:@"capture failed"];
                }
                NSData *jpeg = [NSData dataWithBytes:"\377\330\377\331" length:4];
                if (!gLastShotPath.length || ![jpeg writeToFile:gLastShotPath atomically:YES]) {
                    return [ODResult error:ODCodeFailed message:@"mock write failed"];
                }
                return [ODResult okWithMessage:@""];
            }
            if ([request.capability isEqualToString:@"tap_screen"]) {
                gTapCalls++;
                gLastTapX = [request.params[@"x"] doubleValue];
                gLastTapY = [request.params[@"y"] doubleValue];
                gLastTapRequestID = request.requestID;
                gLastTapEntry = request.entry;
                if (gFailTap) {
                    return [ODResult error:ODCodeFailed message:@"touch failed"];
                }
                return [ODResult okWithMessage:@"mock tap accepted"];
            }
            if ([request.capability isEqualToString:@"get_screen_info"]) {
                gInfoCalls++;
                return [ODResult okWithPayload:@{@"output": @"mock screen 390x844"} message:@""];
            }
            return [ODResult error:ODCodeNotFound message:@"no mock handler"];
        };

        int blocker = listenOn(port);
        NSError *error = nil;
        BOOL started = ODMCPStartServer(configuration, &error);
        require(!started, @"occupied port must fail");
        require([error.localizedDescription containsString:@"已被占用"], @"port conflict reason");
        require([error.localizedDescription containsString:@"旧 ios-mcp"], @"port conflict mentions old service");
        close(blocker);

        error = nil;
        started = ODMCPStartServer(configuration, &error);
        require(started, [NSString stringWithFormat:@"server start: %@",
                          error.localizedDescription ?: @"unknown"]);

        int status = 0;
        NSDictionary *health = httpRequest(port, @"GET", @"/health", nil, nil, nil, &status, NULL);
        require(status == 401, @"health without token should be 401");
        health = httpRequest(port, @"GET", @"/health", nil, @"wrong", nil, &status, NULL);
        require(status == 401, @"health with wrong token should be 401");
        health = httpRequest(port, @"GET", @"/health", nil, @"mcp-test-token", nil, &status, NULL);
        require(status == 200, @"health status");
        require([health[@"status"] isEqualToString:@"ok"], @"health status field");
        require([health[@"server"] isEqualToString:@"OpenDebug"], @"health server");
        require([health[@"version"] isEqualToString:@"1.0-test"], @"health version");
        require([health[@"port"] intValue] == port, @"health port");
        require([health[@"authRequired"] boolValue], @"health authRequired");
        require([health[@"capabilities"][@"mcpTools"] intValue] == 3, @"health contract count");
        require([health[@"capabilities"][@"total"] intValue] == 46, @"health total tools");
        require([health[@"capabilities"][@"remote"] intValue] == 3, @"health remote count");

        NSDictionary *response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @1, @"method": @"initialize",
            @"params": @{@"protocolVersion": @"2025-06-18"},
        }, nil, &status);
        require(status == 200, @"initialize HTTP");
        require([response[@"result"][@"protocolVersion"] isEqualToString:@"2025-06-18"],
                @"initialize protocol negotiation");
        require([response[@"result"][@"serverInfo"][@"name"] isEqualToString:@"OpenDebug"],
                @"initialize serverInfo");
        require([response[@"result"][@"capabilities"][@"tools"][@"listChanged"] isEqual:@NO],
                @"initialize listChanged false");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @2, @"method": @"tools/list", @"params": @{},
        }, nil, &status);
        NSArray *tools = response[@"result"][@"tools"];
        require(tools.count == 3, @"tools/list count");
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *tool in tools) {
            [names addObject:tool[@"name"]];
            require([tool[@"inputSchema"][@"type"] isEqualToString:@"object"], @"tool schema type");
        }
        require([names containsObject:@"screenshot"] && [names containsObject:@"tap_screen"] &&
                [names containsObject:@"get_screen_info"], @"tools/list names");
        require(![names containsObject:@"debug_eval"], @"non-contract tool filtered");
        NSDictionary *screenshotTool = [tools filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"name == 'screenshot'"]].firstObject;
        require([screenshotTool[@"inputSchema"][@"properties"][@"path"][@"type"]
                 isEqualToString:@"string"], @"screenshot input schema preserved");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @3, @"method": @"ping", @"params": @{},
        }, nil, &status);
        require([response[@"result"] isKindOfClass:NSDictionary.class] &&
                [response[@"result"] count] == 0, @"ping result empty");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @4, @"method": @"tools/call",
            @"params": @{@"name": @"screenshot", @"arguments": @{}},
        }, nil, &status);
        require(gShotCalls == 1, @"screenshot executor calls");
        require([gLastShotPath hasPrefix:@"/tmp/odmcp-shot-"], @"screenshot temp path");
        require(![[NSFileManager defaultManager] fileExistsAtPath:gLastShotPath],
                @"screenshot temp file removed");
        NSDictionary *image = [response[@"result"][@"content"] firstObject];
        require([image[@"type"] isEqualToString:@"image"], @"screenshot content type");
        require([image[@"mimeType"] isEqualToString:@"image/jpeg"], @"screenshot mime");
        NSData *decoded = [[NSData alloc] initWithBase64EncodedString:image[@"data"] options:0];
        require(decoded.length == 4 && memcmp(decoded.bytes, "\377\330\377\331", 4) == 0,
                @"screenshot JPEG bytes");

        NSDictionary *tapHeaders = @{@"X-Request-Id": @"mcp-tap-1"};
        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @5, @"method": @"tools/call",
            @"params": @{@"name": @"tap_screen", @"arguments": @{@"x": @12.5, @"y": @34.5}},
        }, tapHeaders, &status);
        NSString *tapText = response[@"result"][@"content"][0][@"text"];
        require([tapText isEqualToString:@"Tapped at (12.5, 34.5)"], @"tap success text");
        require(gTapCalls == 1 && fabs(gLastTapX - 12.5) < 0.001 && fabs(gLastTapY - 34.5) < 0.001,
                @"tap forwarded params");
        require([gLastTapRequestID isEqualToString:@"mcp-tap-1"], @"tap request id");
        require(gLastTapEntry == ODEntryMCP, @"tap entry MCP");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @6, @"method": @"tools/call",
            @"params": @{@"name": @"tap_screen", @"arguments": @{@"x": @12.5, @"y": @34.5}},
        }, tapHeaders, &status);
        require(gTapCalls == 1, @"same id same params must reuse ledger result");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @7, @"method": @"tools/call",
            @"params": @{@"name": @"tap_screen", @"arguments": @{@"x": @1, @"y": @2}},
        }, tapHeaders, &status);
        require([response[@"result"][@"isError"] boolValue], @"same id different params must conflict");
        require([response[@"result"][@"content"][0][@"text"] hasPrefix:@"Tap failed:"],
                @"tap conflict text");

        gFailTap = YES;
        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @8, @"method": @"tools/call",
            @"params": @{@"name": @"tap_screen", @"arguments": @{@"x": @3, @"y": @4}},
        }, @{@"X-Request-Id": @"mcp-tap-fail"}, &status);
        require([response[@"result"][@"isError"] boolValue], @"tap failure isError");
        require([response[@"result"][@"content"][0][@"text"] isEqualToString:@"Tap failed: touch failed"],
                @"tap failure text");
        gFailTap = NO;

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @9, @"method": @"tools/call",
            @"params": @{@"name": @"tap_screen", @"arguments": @{@"x": @3}},
        }, @{@"X-Request-Id": @"mcp-tap-invalid"}, &status);
        require([response[@"result"][@"isError"] boolValue], @"tap schema validation error");
        require([response[@"result"][@"content"][0][@"text"] hasPrefix:@"Tap failed:"],
                @"tap schema error text");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @10, @"method": @"tools/call",
            @"params": @{@"name": @"get_screen_info", @"arguments": @{}},
        }, nil, &status);
        require([response[@"result"][@"content"][0][@"text"] isEqualToString:@"mock screen 390x844"],
                @"payload output text");
        require(gInfoCalls == 1, @"get_screen_info forwarded");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @11, @"method": @"tools/call",
            @"params": @{@"name": @"not_a_tool", @"arguments": @{}},
        }, nil, &status);
        require([response[@"error"][@"code"] intValue] == -32602, @"unknown tool code");
        require([response[@"error"][@"message"] containsString:@"Unknown tool"], @"unknown tool text");

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @12, @"method": @"tools/call",
            @"params": @{@"name": @"get_brightness", @"arguments": @{}},
        }, nil, &status);
        require([response[@"result"][@"isError"] boolValue], @"unimplemented known tool isError");
        require([response[@"result"][@"content"][0][@"text"] isEqualToString:@"工具未就绪：get_brightness"],
                @"known tool not ready text");

        gFailShot = YES;
        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @13, @"method": @"tools/call",
            @"params": @{@"name": @"screenshot", @"arguments": @{}},
        }, nil, &status);
        require([response[@"result"][@"isError"] boolValue], @"screenshot failure isError");
        require([response[@"result"][@"content"][0][@"text"] isEqualToString:@"Screenshot failed: capture failed"],
                @"screenshot failure text");
        gFailShot = NO;

        response = rpc(port, @"mcp-test-token", @{
            @"jsonrpc": @"2.0", @"id": @14, @"method": @"initialize",
            @"params": @{@"protocolVersion": @"1999-01-01"},
        }, nil, &status);
        require([response[@"result"][@"protocolVersion"] isEqualToString:@"2025-11-25"],
                @"latest protocol fallback");

        NSData *badBody = [@"{" dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *parseError = httpRequest(port, @"POST", @"/mcp", badBody,
                                               @"mcp-test-token", nil, &status, NULL);
        require([parseError[@"error"][@"code"] intValue] == -32700, @"parse error code");

        printf("MCP_ADAPTER_OK\n");
    }
    return 0;
}
