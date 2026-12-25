#import <Foundation/Foundation.h>
#import "ODSettingsLogClient.h"

#include <arpa/inet.h>
#include <errno.h>
#include <float.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct {
    pid_t pid;
    int reportFD;
} ODLServer;

static void ODCheck(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static size_t ODWriteALL(int fd, const void *bytes, size_t length) {
    const char *cursor = bytes;
    size_t sent = 0;
    while (sent < length) {
        ssize_t n = write(fd, cursor + sent, length - sent);
        if (n > 0) {
            sent += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    return sent;
}

static ODLServer ODStartServer(uint16_t *port, const char *expected,
                               const void *reply, size_t replyLength,
                               size_t fragment, unsigned delayMilliseconds) {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    ODCheck(listener >= 0, @"create fixture listener");
    int one = 1;
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in address = {0};
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    ODCheck(bind(listener, (const struct sockaddr *)&address, sizeof(address)) == 0,
            @"bind loopback fixture listener");
    socklen_t addressLength = sizeof(address);
    ODCheck(getsockname(listener, (struct sockaddr *)&address, &addressLength) == 0 &&
            listen(listener, 1) == 0, @"listen on ephemeral loopback port");
    *port = ntohs(address.sin_port);
    int report[2];
    ODCheck(pipe(report) == 0, @"create fixture report pipe");
    pid_t pid = fork();
    ODCheck(pid >= 0, @"fork loopback fixture server");
    if (pid == 0) {
        close(report[0]);
        struct pollfd waiting = {.fd = listener, .events = POLLIN, .revents = 0};
        int ready = poll(&waiting, 1, 3000);
        if (ready <= 0) {
            char status = 'T';
            ODWriteALL(report[1], &status, 1);
            close(report[1]);
            close(listener);
            _exit(0);
        }
        int client = accept(listener, NULL, NULL);
        if (client < 0) {
            char status = 'A';
            ODWriteALL(report[1], &status, 1);
            close(report[1]);
            close(listener);
            _exit(0);
        }
        close(listener);
        char request[2048] = {0};
        size_t length = 0;
        struct pollfd readable = {.fd = client, .events = POLLIN, .revents = 0};
        while (length + 1 < sizeof(request)) {
            if (poll(&readable, 1, 1000) <= 0) break;
            ssize_t n = read(client, request + length, sizeof(request) - 1 - length);
            if (n > 0) {
                length += (size_t)n;
                request[length] = '\0';
                if (memchr(request, '\n', length) != NULL) break;
                continue;
            }
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        char status = expected && strcmp(request, expected) == 0 ? 'O' : 'M';
        ODWriteALL(report[1], &status, 1);
        ODWriteALL(report[1], request, length);
        close(report[1]);
        if (delayMilliseconds > 0) usleep(delayMilliseconds * 1000U);
        if (reply && replyLength > 0) {
            const char *bytes = reply;
            size_t sent = 0;
            while (sent < replyLength) {
                size_t amount = replyLength - sent;
                if (fragment > 0 && amount > fragment) amount = fragment;
                ssize_t n = write(client, bytes + sent, amount);
                if (n > 0) {
                    sent += (size_t)n;
                    continue;
                }
                if (n < 0 && errno == EINTR) continue;
                break;
            }
        }
        close(client);
        _exit(0);
    }
    close(report[1]);
    close(listener);
    return (ODLServer){.pid = pid, .reportFD = report[0]};
}

static void ODFinishServer(ODLServer server, const char *expected) {
    char report[2048] = {0};
    size_t length = 0;
    while (length + 1 < sizeof(report)) {
        ssize_t n = read(server.reportFD, report + length, sizeof(report) - 1 - length);
        if (n > 0) {
            length += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        break;
    }
    close(server.reportFD);
    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(server.pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    ODCheck(waited == server.pid && WIFEXITED(status) && WEXITSTATUS(status) == 0,
            @"fixture server exited cleanly");
    ODCheck(length > 0 && report[0] == 'O' && strcmp(report + 1, expected) == 0,
            ([NSString stringWithFormat:@"exact authenticated wire request (status=%c, got=%s)",
                length > 0 ? report[0] : '?', length > 0 ? report + 1 : ""]));
}

static NSString *ODBanner(void) {
    return @"ODebug 常驻调试服务 odebugd test（进程ID 7，超级用户，端口 4322）— 安全模式下也可用\n"
            "输入 help 看命令菜单（可连续输入多条）\n";
}

static NSData *ODFrame(NSString *payload) {
    NSMutableData *frame = [ODBanner() dataUsingEncoding:NSUTF8StringEncoding].mutableCopy;
    [frame appendData:[payload dataUsingEncoding:NSUTF8StringEncoding]];
    [frame appendData:[@"__ODEBUG_END__\n" dataUsingEncoding:NSUTF8StringEncoding]];
    return frame;
}

static uint16_t ODUnusedPort(void) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    ODCheck(fd >= 0, @"create unused-port probe");
    struct sockaddr_in address = {0};
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    ODCheck(bind(fd, (const struct sockaddr *)&address, sizeof(address)) == 0,
            @"bind unused-port probe");
    socklen_t length = sizeof(address);
    ODCheck(getsockname(fd, (struct sockaddr *)&address, &length) == 0,
            @"read unused-port probe");
    uint16_t port = ntohs(address.sin_port);
    close(fd);
    return port;
}

static void ODExpectInvalid(NSString *token, uint16_t port, NSTimeInterval timeout, NSString *label) {
    NSError *error = nil;
    NSString *result = [ODSettingsLogClient exportLogsWithToken:token port:port timeout:timeout error:&error];
    ODCheck(result == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
            error.code == ODSettingsLogClientErrorInvalidArgument, label);
    error = nil;
    result = [ODSettingsLogClient clearLogsWithToken:token port:port timeout:timeout error:&error];
    ODCheck(result == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
            error.code == ODSettingsLogClientErrorInvalidArgument, label);
    error = nil;
    NSDictionary<NSString *, id> *snapshot =
        [ODSettingsLogClient statusSnapshotWithToken:token port:port timeout:timeout error:&error];
    ODCheck(snapshot == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
            error.code == ODSettingsLogClientErrorInvalidArgument, label);
}

int main(void) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        const char *exportRequest = "AUTH fixture-token !log export\n";
        const char *clearRequest = "AUTH fixture-token !log clear\n";
        uint16_t port = 0;
        NSError *error = nil;

        NSString *exportPayload =
            @"OpenDebug log export\n"
             "generated_at_utc: 2026-12-26T00:00:00Z\n"
             "per_file_limit_bytes: 524288\n"
             "scope: odebugd-managed logs only; each file keeps its tail\n"
             "\n===== odebugd.log =====\n第一行\n"
             "line two __NOT_THE_MARKER__\n";
        NSData *exportFrame = ODFrame(exportPayload);
        ODLServer server = ODStartServer(&port, exportRequest, exportFrame.bytes, exportFrame.length, 5, 0);
        error = nil;
        NSString *result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(error == nil && [result isEqualToString:exportPayload],
                @"export removes only the two banner lines and end marker; fragmented UTF-8 is intact");
        ODFinishServer(server, exportRequest);

        server = ODStartServer(&port, exportRequest, exportFrame.bytes, exportFrame.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:DBL_MAX error:&error];
        ODCheck(error == nil && [result isEqualToString:exportPayload],
                @"a large finite timeout is accepted without an out-of-range poll conversion");
        ODFinishServer(server, exportRequest);

        NSString *clearPayload = @"OK: 已清理 3 个日志文件，释放 8192 字节\n";
        NSData *clearFrame = ODFrame(clearPayload);
        server = ODStartServer(&port, clearRequest, clearFrame.bytes, clearFrame.length, 3, 0);
        error = nil;
        result = [ODSettingsLogClient clearLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(error == nil && [result isEqualToString:clearPayload], @"clear returns daemon OK payload");
        ODFinishServer(server, clearRequest);

        NSString *rejection = @"❌ 未认证: 测试拒绝\n";
        NSData *rejectedFrame = ODFrame(rejection);
        server = ODStartServer(&port, exportRequest, rejectedFrame.bytes, rejectedFrame.length, 7, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
                error.code == ODSettingsLogClientErrorRejected &&
                [error.userInfo[ODSettingsLogClientResponseKey] isEqualToString:rejection],
                @"daemon error response is preserved for the localized UI prefix");
        ODFinishServer(server, exportRequest);

        NSData *wrongExport = ODFrame(@"OK: not an export\n");
        server = ODStartServer(&port, exportRequest, wrongExport.bytes, wrongExport.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && error.code == ODSettingsLogClientErrorInvalidResponse,
                @"export validates its response header");
        ODFinishServer(server, exportRequest);

        NSData *wrongClear = ODFrame(@"OpenDebug log export\n");
        server = ODStartServer(&port, clearRequest, wrongClear.bytes, wrongClear.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient clearLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && error.code == ODSettingsLogClientErrorInvalidResponse,
                @"clear validates its OK response prefix");
        ODFinishServer(server, clearRequest);

        NSString *malformed = @"only one banner line\n__ODEBUG_END__\n";
        NSData *malformedFrame = [malformed dataUsingEncoding:NSUTF8StringEncoding];
        server = ODStartServer(&port, exportRequest, malformedFrame.bytes, malformedFrame.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && error.code == ODSettingsLogClientErrorInvalidResponse,
                @"one banner line is not accepted as a valid frame");
        ODFinishServer(server, exportRequest);

        NSData *prematureClose = [ODBanner() dataUsingEncoding:NSUTF8StringEncoding];
        server = ODStartServer(&port, exportRequest, prematureClose.bytes, prematureClose.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && error.code == ODSettingsLogClientErrorReceiveFailed,
                @"connection closed without end marker is a receive failure");
        ODFinishServer(server, exportRequest);

        NSData *slowFrame = ODFrame(exportPayload);
        server = ODStartServer(&port, exportRequest, slowFrame.bytes, slowFrame.length, 0, 250);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:0.07 error:&error];
        ODCheck(result == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
                error.code == ODSettingsLogClientErrorTimeout, @"deadline includes a silent daemon response");
        ODFinishServer(server, exportRequest);

        NSMutableData *hugeFrame = [NSMutableData dataWithCapacity:8U * 1024U * 1024U + 256U];
        [hugeFrame appendData:[ODBanner() dataUsingEncoding:NSUTF8StringEncoding]];
        [hugeFrame increaseLengthBy:8U * 1024U * 1024U];
        memset((uint8_t *)hugeFrame.mutableBytes + hugeFrame.length - 8U * 1024U * 1024U, 'A', 8U * 1024U * 1024U);
        [hugeFrame appendData:[@"__ODEBUG_END__\n" dataUsingEncoding:NSUTF8StringEncoding]];
        server = ODStartServer(&port, exportRequest, hugeFrame.bytes, hugeFrame.length, 0, 0);
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(result == nil && error.code == ODSettingsLogClientErrorInvalidResponse,
                @"response larger than the eight MiB ceiling is rejected");
        ODFinishServer(server, exportRequest);

        const char *statusRequest =
            "AUTH fixture-token !__rpc {\"op\":\"status.read\",\"request_id\":\"settings-status\"}\n";
        NSString *statusPayload =
            @"{\"status\":\"ok\",\"ok\":true,\"request_id\":\"settings-status\",\"payload\":{"
             "\"snapshot\":{\"updated_at\":1798234000.25,\"operator_loaded\":true,"
             "\"version\":\"1.0.203\",\"capabilities\":[{\"name\":\"tap_screen\",\"risk\":\"control\",\"available\":true}]}}}\n";
        NSData *statusFrame = ODFrame(statusPayload);
        server = ODStartServer(&port, statusRequest, statusFrame.bytes, statusFrame.length, 11, 0);
        error = nil;
        NSDictionary<NSString *, id> *snapshot =
            [ODSettingsLogClient statusSnapshotWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(error == nil && snapshot.count == 4 &&
                [snapshot[@"version"] isEqualToString:@"1.0.203"] &&
                [snapshot[@"operator_loaded"] boolValue] &&
                [snapshot[@"updated_at"] doubleValue] == 1798234000.25 &&
                [snapshot[@"capabilities"] count] == 1,
                @"status.read returns only its authenticated, correlated snapshot through fragmented frames");
        ODFinishServer(server, statusRequest);

        NSString *rejectedStatus =
            @"{\"status\":\"error\",\"code\":7,\"ok\":false,\"message\":\"状态快照尚未就绪\","
             "\"request_id\":\"settings-status\"}\n";
        NSData *rejectedStatusFrame = ODFrame(rejectedStatus);
        server = ODStartServer(&port, statusRequest, rejectedStatusFrame.bytes, rejectedStatusFrame.length, 0, 0);
        error = nil;
        snapshot = [ODSettingsLogClient statusSnapshotWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
        ODCheck(snapshot == nil && error.code == ODSettingsLogClientErrorRejected &&
                [error.userInfo[ODSettingsLogClientResponseKey] isEqualToString:rejectedStatus],
                @"status.read keeps a daemon rejection as a distinct error");
        ODFinishServer(server, statusRequest);

        NSArray<NSString *> *invalidStatusPayloads = @[
            @"{\"ok\":true,\"request_id\":\"different\",\"payload\":{\"snapshot\":{}}}",
            @"{\"ok\":true,\"request_id\":\"settings-status\",\"payload\":{}}",
            @"{\"ok\":true,\"request_id\":\"settings-status\",\"payload\":{\"snapshot\":[]}}",
            @"{\"ok\":\"true\",\"request_id\":\"settings-status\",\"payload\":{\"snapshot\":{}}}",
            @"not json",
        ];
        for (NSString *payload in invalidStatusPayloads) {
            NSString *framed = [payload stringByAppendingString:@"\n"];
            NSData *invalidStatusFrame = ODFrame(framed);
            server = ODStartServer(&port, statusRequest, invalidStatusFrame.bytes, invalidStatusFrame.length, 0, 0);
            error = nil;
            snapshot = [ODSettingsLogClient statusSnapshotWithToken:@"fixture-token" port:port timeout:2.0 error:&error];
            ODCheck(snapshot == nil && error.code == ODSettingsLogClientErrorInvalidResponse,
                    @"status.read validates correlation, snapshot shape and JSON success type");
            ODFinishServer(server, statusRequest);
        }

        uint16_t unused = ODUnusedPort();
        error = nil;
        result = [ODSettingsLogClient exportLogsWithToken:@"fixture-token" port:unused timeout:0.5 error:&error];
        ODCheck(result == nil && [error.domain isEqualToString:ODSettingsLogClientErrorDomain] &&
                error.code == ODSettingsLogClientErrorConnectFailed, @"closed loopback port reports connect failure");

        ODExpectInvalid(@"", unused, 1.0, @"empty token rejected before dialing");
        ODExpectInvalid(nil, unused, 1.0, @"nil token rejected before dialing");
        ODExpectInvalid(@"bad token", unused, 1.0, @"space in token rejected before dialing");
        ODExpectInvalid(@"bad\ttoken", unused, 1.0, @"tab in token rejected before dialing");
        ODExpectInvalid(@"bad\ntoken", unused, 1.0, @"newline in token rejected before dialing");
        ODExpectInvalid(@"bad\x01token", unused, 1.0, @"control character in token rejected before dialing");
        ODExpectInvalid(@"fixture-token", 0, 1.0, @"zero port rejected before dialing");
        ODExpectInvalid(@"fixture-token", unused, 0.0, @"zero timeout rejected before dialing");
        ODExpectInvalid(@"fixture-token", unused, -1.0, @"negative timeout rejected before dialing");
        ODExpectInvalid(@"fixture-token", unused, NAN, @"NaN timeout rejected before dialing");
        ODExpectInvalid(@"fixture-token", unused, INFINITY, @"infinite timeout rejected before dialing");
        printf("SETTINGS_LOG_CLIENT_OK\n");
    }
    return 0;
}
