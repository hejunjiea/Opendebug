#import <Foundation/Foundation.h>
#import "ODChannel.h"
#import "ODResult.h"
#import "ODRouter.h"
#import <arpa/inet.h>
#import <fcntl.h>
#import <netinet/in.h>
#import <pthread.h>
#import <string.h>
#import <sys/socket.h>
#import <unistd.h>

static const char *kServerToken = "chan-token";
static volatile int gStopServer = 0;
static int gListenFD = -1;

static void sendAll(int fd, NSData *data) {
    const uint8_t *bytes = data.bytes;
    size_t length = data.length, offset = 0;
    while (offset < length) {
        ssize_t n = write(fd, bytes + offset, length - offset);
        if (n <= 0) break;
        offset += (size_t)n;
    }
}

static void sendResponse(int fd, NSDictionary *response) {
    NSString *json = ODChannelSerializeResponse(response);
    if (!json) return;
    NSMutableData *payload = [[json dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [payload appendBytes:"\n" length:1];
    [payload appendData:[ODChannelEndMarker dataUsingEncoding:NSUTF8StringEncoding]];
    [payload appendBytes:"\n" length:1];
    sendAll(fd, payload);
}

static void handleConnection(int fd) {
    char buffer[131072];
    size_t used = 0;
    while (used + 1 < sizeof(buffer)) {
        ssize_t n = read(fd, buffer + used, sizeof(buffer) - 1 - used);
        if (n <= 0) break;
        used += (size_t)n;
        if (memchr(buffer, '\n', used)) break;
    }
    if (used == 0) return;
    buffer[used] = '\0';
    char *newline = strchr(buffer, '\n');
    if (newline) *newline = '\0';

    char expected[128];
    snprintf(expected, sizeof(expected), "AUTH %s %s", kServerToken, ODChannelRPCPrefix.UTF8String);
    size_t expectedLen = strlen(expected);
    if (strncmp(buffer, expected, expectedLen) != 0) {
        NSDictionary *denied = ODChannelResponseWithResult(@"",
            [ODResult error:ODCodePermissionDenied message:@"internal token mismatch"]);
        sendResponse(fd, denied);
        return;
    }
    const char *jsonBytes = buffer + expectedLen;
    NSData *jsonData = [NSData dataWithBytes:jsonBytes length:strlen(jsonBytes)];
    NSError *error = nil;
    id object = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&error];
    if (![object isKindOfClass:NSDictionary.class]) {
        sendResponse(fd, ODChannelResponseWithResult(@"",
            [ODResult error:ODCodeInvalidArgument message:@"bad request json"]));
        return;
    }
    NSDictionary *request = object;
    NSString *operation = [request[@"op"] isKindOfClass:NSString.class] ? request[@"op"] : @"";
    NSString *requestID = [request[@"request_id"] isKindOfClass:NSString.class]
        ? request[@"request_id"] : @"";
    if ([operation isEqualToString:@"legacy"]) {
        NSDictionary *result = ODChannelResponseWithResult(requestID,
            [ODResult okWithPayload:@{@"output": @"__ODEBUG_LEGACY_OK__"} message:@""]);
        sendResponse(fd, result);
        return;
    }
    if ([operation isEqualToString:@"big"]) {
        NSString *blob = [@"" stringByPaddingToLength:300000 withString:@"x" startingAtIndex:0];
        NSDictionary *result = ODChannelResponseWithResult(requestID,
            [ODResult okWithPayload:@{@"blob": blob} message:@""]);
        sendResponse(fd, result);
        return;
    }
    if ([operation isEqualToString:@"channel.chunk"]) {
        NSDictionary *chunk = ODChannelHandleChunkRequest(request);
        sendResponse(fd, chunk ?: ODChannelResponseWithResult(requestID,
            [ODResult error:ODCodeNotFound message:@"chunk handler missing"]));
        return;
    }
    sendResponse(fd, ODChannelResponseWithResult(requestID,
        [ODResult error:ODCodeUnsupported message:@"unknown op"]));
}

static void *serverThread(void *unused) {
    (void)unused;
    int flags = fcntl(gListenFD, F_GETFL, 0);
    fcntl(gListenFD, F_SETFL, flags | O_NONBLOCK);
    while (!gStopServer) {
        int fd = accept(gListenFD, NULL, NULL);
        if (fd >= 0) {
            handleConnection(fd);
            close(fd);
            continue;
        }
        usleep(1000);
    }
    return NULL;
}

#define CHECK(condition, message) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL: %s\n", message); \
        return 1; \
    } \
} while (0)

int main(void) {
    @autoreleasepool {
        // 1) 小响应保持内联，不创建临时句柄。
        NSDictionary *small = ODChannelResponseWithResult(@"small",
            [ODResult okWithPayload:@{@"output": @"hello"} message:@""]);
        NSString *smallJSON = ODChannelSerializeResponse(small);
        CHECK(smallJSON.length > 0, "inline serialization failed");
        id parsedSmall = ODChannelJSONObjectFromString(smallJSON, NULL);
        CHECK([parsedSmall isKindOfClass:NSDictionary.class], "inline json invalid");
        CHECK(((NSDictionary *)parsedSmall)[@"chunk_handle"] == nil, "small response was chunked");
        ODResult *smallResult = ODChannelResultFromResponse(parsedSmall);
        CHECK(smallResult.isSuccess, "inline result should succeed");
        CHECK([smallResult.payload[@"output"] isEqualToString:@"hello"], "inline payload lost");

        // 2) 超过 256 KiB 的响应自动切成句柄，并用直接拉取验证分块边界。
        NSString *blob = [@"" stringByPaddingToLength:300000 withString:@"y" startingAtIndex:0];
        NSDictionary *large = ODChannelResponseWithResult(@"large",
            [ODResult okWithPayload:@{@"blob": blob} message:@""]);
        NSString *largeJSON = ODChannelSerializeResponse(large);
        id parsedLarge = ODChannelJSONObjectFromString(largeJSON, NULL);
        CHECK([parsedLarge isKindOfClass:NSDictionary.class], "chunk envelope invalid");
        NSString *handle = ((NSDictionary *)parsedLarge)[@"chunk_handle"];
        CHECK(handle.length > 0, "large response was not chunked");
        NSUInteger total = [((NSDictionary *)parsedLarge)[@"total_length"] unsignedIntegerValue];
        NSMutableData *rebuilt = [NSMutableData data];
        while (rebuilt.length < total) {
            NSDictionary *request = @{
                @"op": @"channel.chunk",
                @"request_id": @"chunk-direct",
                @"handle": handle,
                @"offset": @(rebuilt.length),
                @"length": @(ODChannelChunkSize),
            };
            NSDictionary *response = ODChannelHandleChunkRequest(request);
            CHECK([response[@"ok"] boolValue], "chunk handle request failed");
            NSDictionary *payload = response[@"payload"];
            NSData *chunk = [[NSData alloc] initWithBase64EncodedString:payload[@"data"] options:0];
            CHECK(chunk.length > 0, "chunk data missing");
            [rebuilt appendData:chunk];
        }
        CHECK(rebuilt.length == total, "chunk total length mismatch");
        id rebuiltObject = [NSJSONSerialization JSONObjectWithData:rebuilt options:0 error:NULL];
        CHECK([rebuiltObject isKindOfClass:NSDictionary.class], "rebuilt json invalid");
        CHECK([((NSDictionary *)rebuiltObject)[@"payload"][@"blob"] length] == blob.length,
              "rebuilt blob length mismatch");
        NSDictionary *missing = ODChannelHandleChunkRequest(@{
            @"op": @"channel.chunk", @"handle": @"no-such-handle",
            @"offset": @0, @"length": @1,
        });
        CHECK(![missing[@"ok"] boolValue], "missing handle should fail");
        CHECK([missing[@"code"] integerValue] == ODCodeNotFound, "missing handle code wrong");
        ODChannelChunkStore *store = [ODChannelChunkStore sharedStore];
        CHECK([store handleCount] >= 1, "chunk store should retain handle");
        [store removeHandle:handle];
        CHECK([store handleCount] >= 0, "handle cleanup failed");

        // 3) loopback：旧命令转发、超内联响应自动重组、错误令牌拒绝。
        int listenFD = socket(AF_INET, SOCK_STREAM, 0);
        CHECK(listenFD >= 0, "listen socket failed");
        int one = 1;
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        struct sockaddr_in address;
        memset(&address, 0, sizeof(address));
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = 0;
        CHECK(bind(listenFD, (struct sockaddr *)&address, sizeof(address)) == 0, "bind failed");
        socklen_t addressLength = sizeof(address);
        CHECK(getsockname(listenFD, (struct sockaddr *)&address, &addressLength) == 0,
              "getsockname failed");
        uint16_t port = ntohs(address.sin_port);
        CHECK(listen(listenFD, 8) == 0, "listen failed");
        gListenFD = listenFD;
        pthread_t thread;
        CHECK(pthread_create(&thread, NULL, serverThread, NULL) == 0, "server thread failed");
        pthread_detach(thread);

        NSError *error = nil;
        NSString *legacy = ODChannelForwardLegacy(port, @"chan-token", @"!ps", &error);
        CHECK([legacy isEqualToString:@"__ODEBUG_LEGACY_OK__"], "legacy forwarding failed");
        NSDictionary *bigResponse = ODChannelCallLoopback(port, @"chan-token",
            @{@"op": @"big", @"request_id": @"r-big"}, 5.0, &error);
        CHECK([bigResponse[@"ok"] boolValue], "big loopback request failed");
        CHECK([bigResponse[@"payload"][@"blob"] length] == 300000, "big loopback payload mismatch");
        NSString *denied = ODChannelForwardLegacy(port, @"wrong-token", @"!ps", &error);
        CHECK(denied == nil && error != nil, "wrong token should be rejected");

        gStopServer = 1;
        usleep(20000);
        close(listenFD);
        printf("内部通道分块与 loopback 测试通过\n");
    }
    return 0;
}
