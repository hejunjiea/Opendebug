#import "ODSettingsLogClient.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

NSErrorDomain const ODSettingsLogClientErrorDomain = @"com.tanyou.opendebug.settings-log-client";
NSString * const ODSettingsLogClientResponseKey = @"ODSettingsLogClientResponse";
uint16_t const ODSettingsLogClientDefaultPort = 4322;

static const NSUInteger ODSettingsLogMaxResponseBytes = 8U * 1024U * 1024U;

static NSError *ODSettingsLogError(ODSettingsLogClientError code, int posixCode, NSString *response) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"posixCode"] = @(posixCode);
    if (response) info[ODSettingsLogClientResponseKey] = response;
    return [NSError errorWithDomain:ODSettingsLogClientErrorDomain code:code userInfo:info];
}

static NSTimeInterval ODSettingsLogNow(void) {
    return [NSDate timeIntervalSinceReferenceDate];
}

/// Returns 1 when ready, 0 at the deadline, and -1 for a poll error.
static int ODSettingsLogWait(int fd, short events, NSTimeInterval deadline) {
    for (;;) {
        NSTimeInterval remaining = deadline - ODSettingsLogNow();
        if (remaining <= 0.0) return 0;
        // A valid finite timeout can still exceed poll(2)'s int millisecond
        // range. Wait in bounded chunks instead of converting an out-of-range
        // floating-point value to int.
        NSTimeInterval milliseconds = ceil(remaining * 1000.0);
        int millis = milliseconds >= (NSTimeInterval)INT_MAX ? INT_MAX : (int)milliseconds;
        if (millis < 1) millis = 1;
        struct pollfd item = { .fd = fd, .events = events, .revents = 0 };
        int rc = poll(&item, 1, millis);
        if (rc > 0) return 1;
        if (rc == 0) {
            // A clamped poll is only one wait slice, not proof that the
            // caller's finite deadline has elapsed.
            if (ODSettingsLogNow() >= deadline) return 0;
            continue;
        }
        if (errno == EINTR) continue;
        return -1;
    }
}

static BOOL ODSettingsLogTokenIsSafe(NSString *token) {
    if (![token isKindOfClass:NSString.class] || token.length == 0) return NO;
    if ([token rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    if ([token rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) return NO;
    return YES;
}

static NSString * _Nullable ODSettingsLogPerform(NSString *command, NSString *token, uint16_t port,
                                                 NSTimeInterval timeout, NSError **error) {
    if (command.length == 0 || !ODSettingsLogTokenIsSafe(token) || port == 0 ||
        !isfinite(timeout) || timeout <= 0.0) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidArgument, 0, nil);
        return nil;
    }
    NSTimeInterval deadline = ODSettingsLogNow() + timeout;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorConnectFailed, errno, nil);
        return nil;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) {
        int saved = errno;
        close(fd);
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorConnectFailed, saved, nil);
        return nil;
    }
    struct sockaddr_in address = {0};
    address.sin_len = sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int rc = connect(fd, (const struct sockaddr *)&address, sizeof(address));
    if (rc != 0 && errno != EINPROGRESS) {
        int saved = errno;
        close(fd);
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorConnectFailed, saved, nil);
        return nil;
    }
    if (rc != 0) {
        int ready = ODSettingsLogWait(fd, POLLOUT, deadline);
        if (ready <= 0) {
            close(fd);
            if (error) *error = ODSettingsLogError(ready == 0 ? ODSettingsLogClientErrorTimeout
                                                              : ODSettingsLogClientErrorConnectFailed, errno, nil);
            return nil;
        }
        int socketError = 0;
        socklen_t length = sizeof(socketError);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) != 0 || socketError != 0) {
            close(fd);
            if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorConnectFailed, socketError, nil);
            return nil;
        }
    }

    NSData *request = [[NSString stringWithFormat:@"AUTH %@ %@\n", token, command]
        dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *cursor = request.bytes;
    NSUInteger remaining = request.length;
    while (remaining > 0) {
        ssize_t sent = send(fd, cursor, remaining, 0);
        if (sent > 0) {
            cursor += sent;
            remaining -= (NSUInteger)sent;
            continue;
        }
        if (sent < 0 && errno == EINTR) continue;
        if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            int ready = ODSettingsLogWait(fd, POLLOUT, deadline);
            if (ready <= 0) {
                int saved = errno;
                close(fd);
                if (error) *error = ODSettingsLogError(ready == 0 ? ODSettingsLogClientErrorTimeout
                                                                  : ODSettingsLogClientErrorSendFailed, saved, nil);
                return nil;
            }
            continue;
        }
        int saved = errno;
        close(fd);
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorSendFailed, saved, nil);
        return nil;
    }

    NSMutableData *received = [NSMutableData data];
    NSData *endMarker = [@"__ODEBUG_END__\n" dataUsingEncoding:NSUTF8StringEncoding];
    for (;;) {
        int ready = ODSettingsLogWait(fd, POLLIN, deadline);
        if (ready <= 0) {
            int saved = errno;
            close(fd);
            if (error) *error = ODSettingsLogError(ready == 0 ? ODSettingsLogClientErrorTimeout
                                                              : ODSettingsLogClientErrorReceiveFailed, saved, nil);
            return nil;
        }
        uint8_t buffer[16384];
        ssize_t got = recv(fd, buffer, sizeof(buffer), 0);
        if (got > 0) {
            if (received.length + (NSUInteger)got > ODSettingsLogMaxResponseBytes) {
                close(fd);
                if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, nil);
                return nil;
            }
            [received appendBytes:buffer length:(NSUInteger)got];
            if ([received rangeOfData:endMarker options:0 range:NSMakeRange(0, received.length)].location != NSNotFound) break;
            continue;
        }
        if (got < 0 && errno == EINTR) continue;
        int saved = got < 0 ? errno : 0;
        close(fd);
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorReceiveFailed, saved, nil);
        return nil;
    }
    close(fd);

    NSRange marker = [received rangeOfData:endMarker options:0 range:NSMakeRange(0, received.length)];
    if (marker.location == NSNotFound) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, nil);
        return nil;
    }
    NSData *frame = [received subdataWithRange:NSMakeRange(0, marker.location)];
    NSData *newline = [@"\n" dataUsingEncoding:NSUTF8StringEncoding];
    NSRange first = [frame rangeOfData:newline options:0 range:NSMakeRange(0, frame.length)];
    if (first.location == NSNotFound || NSMaxRange(first) > frame.length) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, nil);
        return nil;
    }
    NSRange secondSearch = NSMakeRange(NSMaxRange(first), frame.length - NSMaxRange(first));
    NSRange second = secondSearch.length > 0 ? [frame rangeOfData:newline options:0 range:secondSearch]
                                             : NSMakeRange(NSNotFound, 0);
    if (second.location == NSNotFound) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, nil);
        return nil;
    }
    NSData *payload = [frame subdataWithRange:NSMakeRange(NSMaxRange(second),
                                                           frame.length - NSMaxRange(second))];
    NSString *text = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
    if (!text) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, nil);
        return nil;
    }
    if ([text hasPrefix:@"❌"]) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorRejected, 0, text);
        return nil;
    }
    return text;
}

@implementation ODSettingsLogClient

+ (NSString *)exportLogsWithToken:(NSString *)token port:(uint16_t)port
                           timeout:(NSTimeInterval)timeout error:(NSError **)error {
    NSString *text = ODSettingsLogPerform(@"!log export", token, port, timeout, error);
    if (text && ![text hasPrefix:@"OpenDebug log export\n"]) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, text);
        return nil;
    }
    return text;
}

+ (NSString *)clearLogsWithToken:(NSString *)token port:(uint16_t)port
                          timeout:(NSTimeInterval)timeout error:(NSError **)error {
    NSString *text = ODSettingsLogPerform(@"!log clear", token, port, timeout, error);
    if (text && ![text hasPrefix:@"OK:"]) {
        if (error) *error = ODSettingsLogError(ODSettingsLogClientErrorInvalidResponse, 0, text);
        return nil;
    }
    return text;
}

+ (NSDictionary<NSString *, id> *)statusSnapshotWithToken:(NSString *)token port:(uint16_t)port
                                                   timeout:(NSTimeInterval)timeout error:(NSError **)error {
    NSString *text = ODSettingsLogPerform(
        @"!__rpc {\"op\":\"status.read\",\"request_id\":\"settings-status\"}",
        token, port, timeout, error);
    if (!text) return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id object = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSDictionary *response = [object isKindOfClass:NSDictionary.class] ? object : nil;
    NSNumber *ok = [response[@"ok"] isKindOfClass:NSNumber.class] ? response[@"ok"] : nil;
    NSString *requestID = [response[@"request_id"] isKindOfClass:NSString.class]
        ? response[@"request_id"] : nil;
    NSDictionary *payload = [response[@"payload"] isKindOfClass:NSDictionary.class]
        ? response[@"payload"] : nil;
    NSDictionary *snapshot = [payload[@"snapshot"] isKindOfClass:NSDictionary.class]
        ? payload[@"snapshot"] : nil;
    if (!snapshot || !ok || !ok.boolValue || ![requestID isEqualToString:@"settings-status"]) {
        if (error) *error = ODSettingsLogError(
            (ok && !ok.boolValue) ? ODSettingsLogClientErrorRejected
                                  : ODSettingsLogClientErrorInvalidResponse, 0, text);
        return nil;
    }
    return snapshot;
}

@end
