#import "ODOCRWorkerClient.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static const uint32_t kODOCRMaxRequestBytes = 32u * 1024u * 1024u;
static const uint32_t kODOCRMaxResponseBytes = 1024u * 1024u;
static const NSUInteger kODOCRMaxStderrBytes = 4096;

typedef NS_ENUM(NSInteger, ODOCRTransferResult) {
    ODOCRTransferOK = 0,
    ODOCRTransferTimeout,
    ODOCRTransferCancelled,
    ODOCRTransferEOF,
    ODOCRTransferError,
};

static double ODOCRNow(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

@implementation ODOCRWorkerClient {
    NSLock *_lock;
    pid_t _pid;
    int _fd;
    int _errfd;
    NSMutableData *_stderrData;
}

- (instancetype)initWithWorkerPath:(NSString *)workerPath resources:(NSString *)resourcesDirectory {
    self = [super init];
    if (self) {
        _workerPath = [workerPath copy] ?: @"";
        _resourcesDirectory = [resourcesDirectory copy] ?: @"";
        _lock = [[NSLock alloc] init];
        _pid = 0;
        _fd = -1;
        _errfd = -1;
        _stderrData = [NSMutableData data];
    }
    return self;
}

- (pid_t)workerPID {
    [_lock lock];
    pid_t p = _pid;
    [_lock unlock];
    return p;
}

- (void)drainStderr {
    if (_errfd < 0) return;
    uint8_t buf[1024];
    for (;;) {
        ssize_t n = read(_errfd, buf, sizeof(buf));
        if (n <= 0) break;
        [_stderrData appendBytes:buf length:(NSUInteger)n];
        if (_stderrData.length > kODOCRMaxStderrBytes) {
            [_stderrData replaceBytesInRange:NSMakeRange(0, _stderrData.length - kODOCRMaxStderrBytes) withBytes:NULL length:0];
        }
    }
}

- (NSString *)stderrTail {
    [self drainStderr];
    if (!_stderrData.length) return @"";
    NSString *text = [[NSString alloc] initWithData:_stderrData encoding:NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:_stderrData encoding:NSISOLatin1StringEncoding];
    return [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

/// Closes descriptors and reaps the worker if it has already exited. Returns YES when the
/// previous worker is gone (and cleaned up).
- (BOOL)reapIfExited {
    if (_pid <= 0) return YES;
    int status = 0;
    pid_t r;
    do { r = waitpid(_pid, &status, WNOHANG); } while (r < 0 && errno == EINTR);
    if (r != _pid) return NO;
    _pid = 0;
    if (_fd >= 0) { close(_fd); _fd = -1; }
    if (_errfd >= 0) { close(_errfd); _errfd = -1; }
    return YES;
}

- (void)stopWorker {
    [self drainStderr];
    if (_fd >= 0) { close(_fd); _fd = -1; }
    if (_errfd >= 0) { close(_errfd); _errfd = -1; }
    if (_pid > 0) {
        pid_t pid = _pid;
        _pid = 0;
        if (kill(pid, SIGKILL) != 0 && errno != ESRCH) {
            // The process may have exited between the liveness check and kill; waitpid below
            // still reaps it when it is our child.
        }
        int status = 0;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    }
}

- (void)shutdown {
    [_lock lock];
    [self stopWorker];
    [_lock unlock];
}

- (BOOL)startWorker:(NSString **)error {
    if (_pid > 0) {
        if (![self reapIfExited]) return YES;
    }
    const char *path = _workerPath.fileSystemRepresentation;
    if (!_workerPath.length || access(path, X_OK) != 0) {
        if (error) *error = [NSString stringWithFormat:@"OCR worker is not installed or not executable: %@", _workerPath];
        return NO;
    }
    if (!_resourcesDirectory.length || access(_resourcesDirectory.fileSystemRepresentation, R_OK) != 0) {
        if (error) *error = [NSString stringWithFormat:@"OCR model resources are missing: %@", _resourcesDirectory];
        return NO;
    }

    int sv[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0) {
        if (error) *error = [NSString stringWithFormat:@"OCR worker socketpair failed: %s", strerror(errno)];
        return NO;
    }
    int errpipe[2] = {-1, -1};
    if (pipe(errpipe) != 0) {
        int saved = errno;
        close(sv[0]); close(sv[1]);
        if (error) *error = [NSString stringWithFormat:@"OCR worker pipe failed: %s", strerror(saved)];
        return NO;
    }
    // Keep child descriptors above stdio and make sure the parent ends never land on 0..2.
    while (sv[1] <= STDERR_FILENO) { int d = dup(sv[1]); if (d < 0) break; close(sv[1]); sv[1] = d; }
    while (errpipe[1] <= STDERR_FILENO) { int d = dup(errpipe[1]); if (d < 0) break; close(errpipe[1]); errpipe[1] = d; }
    while (sv[0] <= STDERR_FILENO) { int d = dup(sv[0]); if (d < 0) break; close(sv[0]); sv[0] = d; }
    while (errpipe[0] <= STDERR_FILENO) { int d = dup(errpipe[0]); if (d < 0) break; close(errpipe[0]); errpipe[0] = d; }
    fcntl(sv[0], F_SETNOSIGPIPE, 1);
    fcntl(sv[0], F_SETFL, O_NONBLOCK);
    fcntl(sv[0], F_SETFD, FD_CLOEXEC);
    fcntl(errpipe[0], F_SETFL, O_NONBLOCK);
    fcntl(errpipe[0], F_SETFD, FD_CLOEXEC);

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attr);
    posix_spawn_file_actions_adddup2(&actions, sv[1], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&actions, sv[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, errpipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, sv[0]);
    posix_spawn_file_actions_addclose(&actions, errpipe[0]);
    if (sv[1] > STDERR_FILENO) posix_spawn_file_actions_addclose(&actions, sv[1]);
    if (errpipe[1] > STDERR_FILENO) posix_spawn_file_actions_addclose(&actions, errpipe[1]);
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
#endif
    char *argv[] = {(char *)path, (char *)"--resources", (char *)_resourcesDirectory.fileSystemRepresentation, NULL};
    pid_t pid = 0;
    int rc = posix_spawn(&pid, path, &actions, &attr, argv, environ);
    int savedErrno = errno;
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    close(sv[1]);
    close(errpipe[1]);
    if (rc != 0) {
        close(sv[0]);
        close(errpipe[0]);
        if (error) *error = [NSString stringWithFormat:@"OCR worker could not start: %s", strerror(savedErrno)];
        return NO;
    }
    _pid = pid;
    _fd = sv[0];
    _errfd = errpipe[0];
    [_stderrData setLength:0];
    return YES;
}

- (ODOCRTransferResult)transferBytes:(uint8_t *)bytes
                              length:(size_t)length
                             writing:(BOOL)writing
                            deadline:(double)deadline
                           cancelled:(BOOL (^)(void))cancelled {
    size_t done = 0;
    while (done < length) {
        [self drainStderr];
        if (cancelled && cancelled()) return ODOCRTransferCancelled;
        double remaining = deadline - ODOCRNow();
        if (remaining <= 0) return ODOCRTransferTimeout;
        int waitMs = (int)ceil(MIN(remaining, 0.1) * 1000.0);
        if (waitMs < 1) waitMs = 1;
        struct pollfd f = {_fd, (short)(writing ? POLLOUT : POLLIN), 0};
        int ready = poll(&f, 1, waitMs);
        if (ready < 0) { if (errno == EINTR) continue; return ODOCRTransferError; }
        if (ready == 0) continue;
        if (f.revents & (POLLERR | POLLNVAL)) return ODOCRTransferError;
        ssize_t n = writing ? send(_fd, bytes + done, length - done, 0)
                            : recv(_fd, bytes + done, length - done, 0);
        if (n > 0) { done += (size_t)n; continue; }
        if (n == 0) return ODOCRTransferEOF;
        if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
            if (f.revents & POLLHUP) return ODOCRTransferEOF;
            continue;
        }
        return ODOCRTransferError;
    }
    return ODOCRTransferOK;
}

- (nullable NSDictionary<NSString *, id> *)sendRequest:(NSDictionary<NSString *, id> *)request
                                                timeout:(NSTimeInterval)timeout
                                              cancelled:(BOOL (^)(void))cancelled
                                                  error:(NSString * _Nullable * _Nullable)error {
    if (error) *error = nil;
    if (![request isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:request]) {
        if (error) *error = @"OCR worker request must be a JSON object";
        return nil;
    }
    if (![_lock tryLock]) {
        if (error) *error = @"OCR worker is busy with another request";
        return nil;
    }
    NSDictionary *result = nil;
    @try {
        if (cancelled && cancelled()) {
            if (error) *error = @"cancelled";
            return nil;
        }
        NSTimeInterval limit = MAX(0.05, MIN(120.0, timeout));
        double deadline = ODOCRNow() + limit;
        NSString *startError = nil;
        if (![self startWorker:&startError]) {
            if (error) *error = startError;
            return nil;
        }
        NSData *payload = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
        if (!payload.length || payload.length > kODOCRMaxRequestBytes) {
            if (error) *error = @"OCR worker request is too large";
            return nil;
        }
        uint32_t length = htonl((uint32_t)payload.length);
        ODOCRTransferResult r = [self transferBytes:(uint8_t *)&length length:sizeof(length) writing:YES deadline:deadline cancelled:cancelled];
        if (r == ODOCRTransferOK) {
            r = [self transferBytes:(uint8_t *)payload.bytes length:payload.length writing:YES deadline:deadline cancelled:cancelled];
        }
        NSString *failure = nil;
        if (r == ODOCRTransferOK) {
            r = [self transferBytes:(uint8_t *)&length length:sizeof(length) writing:NO deadline:deadline cancelled:cancelled];
            length = ntohl(length);
            if (r == ODOCRTransferOK && (!length || length > kODOCRMaxResponseBytes)) {
                failure = [NSString stringWithFormat:@"OCR worker sent an invalid response length (%u bytes)", length];
                r = ODOCRTransferError;
            }
        }
        NSMutableData *responseData = nil;
        if (r == ODOCRTransferOK) {
            responseData = [NSMutableData dataWithLength:length];
            r = [self transferBytes:(uint8_t *)responseData.mutableBytes length:length writing:NO deadline:deadline cancelled:cancelled];
        }
        if (r != ODOCRTransferOK) {
            NSString *tail = [self stderrTail];
            if (r == ODOCRTransferCancelled) failure = @"cancelled";
            else if (r == ODOCRTransferTimeout) failure = [NSString stringWithFormat:@"OCR worker timed out after %.1f seconds", limit];
            else if (!failure) failure = [NSString stringWithFormat:@"OCR worker exited unexpectedly (%@)", tail.length ? tail : @"no diagnostics"];
            if (tail.length && ![failure containsString:tail]) failure = [failure stringByAppendingFormat:@" [%@]", tail];
            [self stopWorker];
            if (error) *error = failure;
            return nil;
        }
        id decoded = [NSJSONSerialization JSONObjectWithData:responseData options:0 error:nil];
        if (![decoded isKindOfClass:NSDictionary.class]) {
            NSString *tail = [self stderrTail];
            [self stopWorker];
            if (error) *error = tail.length ? [@"OCR worker returned malformed JSON [" stringByAppendingFormat:@"%@]", tail]
                                            : @"OCR worker returned malformed JSON";
            return nil;
        }
        NSDictionary *dict = decoded;
        id appError = dict[@"error"];
        if (appError) {
            if (error) *error = [appError isKindOfClass:NSString.class] ? appError : @"OCR worker reported an error";
            return nil;
        }
        result = dict;
    } @finally {
        [_lock unlock];
    }
    return result;
}

- (void)dealloc {
    [self stopWorker];
}

@end
