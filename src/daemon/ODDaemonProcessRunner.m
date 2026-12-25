#import "ODDaemonProcessRunner.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
extern NSString *gJbroot;

static double ODProcNow(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static char **ODProcCStringArray(NSArray<NSString *> *strings) {
    NSUInteger count = strings.count;
    char **array = calloc(count + 1, sizeof(char *));
    if (!array) return NULL;
    for (NSUInteger i = 0; i < count; i++) {
        const char *utf8 = [strings[i] UTF8String];
        array[i] = strdup(utf8 ?: "");
        if (!array[i]) {
            for (NSUInteger j = 0; j < i; j++) free(array[j]);
            free(array);
            return NULL;
        }
    }
    array[count] = NULL;
    return array;
}

static void ODProcFreeCStringArray(char **array, NSUInteger count) {
    if (!array) return;
    for (NSUInteger i = 0; i < count; i++) free(array[i]);
    free(array);
}

static NSString *ODProcDecode(NSData *data) {
    if (!data.length) return @"";
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    return text ?: @"";
}

/// 读走 fd 上当前可用的全部字节；保留前 cap 字节，其余丢弃但继续读，避免子进程阻塞在写管道上。
/// 读到 EOF/错误时关闭并置 -1；遇到 EAGAIN 返回等待下一轮 poll。
static void ODProcDrain(int *fd, NSMutableData *destination, NSUInteger cap, BOOL *truncated) {
    if (*fd < 0) return;
    uint8_t buffer[16384];
    for (;;) {
        ssize_t n = read(*fd, buffer, sizeof(buffer));
        if (n > 0) {
            NSUInteger remaining = cap > destination.length ? cap - destination.length : 0;
            NSUInteger keep = MIN((NSUInteger)n, remaining);
            if (keep > 0) [destination appendBytes:buffer length:keep];
            if ((NSUInteger)n > remaining) *truncated = YES;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
        close(*fd);
        *fd = -1;
        return;
    }
}

NSString *ODResolvedJailbreakPath(NSString *path) {
    if (!path.length) return @"";
    NSString *root = gJbroot ?: @"";
    if (root.length && ![root isEqualToString:@"/"] && ![path hasPrefix:root]) {
        NSString *prefixed = [root stringByAppendingString:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:prefixed]) return prefixed;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
    if (root.length && ![root isEqualToString:@"/"] && ![path hasPrefix:root]) {
        return [root stringByAppendingString:path];
    }
    return path;
}

NSDictionary<NSString *, NSString *> *ODJailbreakEnvironment(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableOrderedSet<NSString *> *pathEntries = [NSMutableOrderedSet orderedSet];
    for (NSString *candidate in @[@"/usr/bin", @"/bin", @"/usr/sbin", @"/sbin"]) {
        NSString *resolved = ODResolvedJailbreakPath(candidate);
        BOOL isDir = NO;
        if (resolved.length && [fm fileExistsAtPath:resolved isDirectory:&isDir] && isDir) {
            [pathEntries addObject:resolved];
        }
    }
    for (NSString *candidate in @[@"/usr/bin", @"/bin", @"/usr/sbin", @"/sbin"]) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:candidate isDirectory:&isDir] && isDir) {
            [pathEntries addObject:candidate];
        }
    }
    NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionary];
    if (pathEntries.count > 0) {
        environment[@"PATH"] = [[pathEntries array] componentsJoinedByString:@":"];
    }
    NSString *libraryPath = ODResolvedJailbreakPath(@"/usr/lib");
    BOOL isDir = NO;
    if (libraryPath.length && ![libraryPath isEqualToString:@"/usr/lib"] &&
        [fm fileExistsAtPath:libraryPath isDirectory:&isDir] && isDir) {
        environment[@"DYLD_LIBRARY_PATH"] = libraryPath;
        environment[@"DYLD_FALLBACK_LIBRARY_PATH"] = libraryPath;
    }
    return environment;
}

NSDictionary<NSString *, id> * _Nullable ODRunProcess(
    NSString *executable,
    NSArray<NSString *> *arguments,
    NSDictionary<NSString *, NSString *> * _Nullable environmentOverrides,
    BOOL mergeStderr,
    NSTimeInterval timeout,
    NSUInteger maxOutputBytes,
    BOOL (^ _Nullable cancelled)(void),
    NSString * _Nullable * _Nullable error) {
    if (error) *error = nil;
    if (!executable.length) {
        if (error) *error = @"Empty launch path";
        return nil;
    }
    const char *exePath = executable.fileSystemRepresentation;
    if (!exePath || access(exePath, X_OK) != 0) {
        if (error) *error = [NSString stringWithFormat:@"Executable not found: %@", executable];
        return nil;
    }

    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    if (pipe(outPipe) != 0) {
        if (error) *error = [NSString stringWithFormat:@"pipe failed: %s", strerror(errno)];
        return nil;
    }
    if (pipe(errPipe) != 0) {
        if (error) *error = [NSString stringWithFormat:@"pipe failed: %s", strerror(errno)];
        close(outPipe[0]);
        close(outPipe[1]);
        return nil;
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, outPipe[0]);
    posix_spawn_file_actions_addclose(&actions, outPipe[1]);
    posix_spawn_file_actions_addclose(&actions, errPipe[0]);
    posix_spawn_file_actions_addclose(&actions, errPipe[1]);

    NSMutableArray<NSString *> *argvStrings = [NSMutableArray arrayWithObject:executable.lastPathComponent ?: executable];
    if (arguments.count > 0) [argvStrings addObjectsFromArray:arguments];
    char **argv = ODProcCStringArray(argvStrings);
    if (!argv) {
        close(outPipe[0]); close(outPipe[1]); close(errPipe[0]); close(errPipe[1]);
        posix_spawn_file_actions_destroy(&actions);
        if (error) *error = @"Failed to allocate argv";
        return nil;
    }

    char **envp = environ;
    NSUInteger envCount = 0;
    if (environmentOverrides.count > 0) {
        NSMutableDictionary<NSString *, NSString *> *merged = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment] ?: @{}];
        [merged addEntriesFromDictionary:environmentOverrides];
        NSMutableArray<NSString *> *envStrings = [NSMutableArray arrayWithCapacity:merged.count];
        [merged enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
            (void)stop;
            [envStrings addObject:[NSString stringWithFormat:@"%@=%@", key, value ?: @""]];
        }];
        envCount = envStrings.count;
        envp = ODProcCStringArray(envStrings);
        if (!envp) {
            ODProcFreeCStringArray(argv, argvStrings.count);
            close(outPipe[0]); close(outPipe[1]); close(errPipe[0]); close(errPipe[1]);
            posix_spawn_file_actions_destroy(&actions);
            if (error) *error = @"Failed to allocate environment";
            return nil;
        }
    }

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    {
        short flags = 0;
        if (posix_spawnattr_getflags(&attr, &flags) == 0) {
            flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
            posix_spawnattr_setflags(&attr, flags);
        }
    }
#endif
    pid_t pid = 0;
    int spawnStatus = posix_spawn(&pid, exePath, &actions, &attr, argv, envp);
    posix_spawnattr_destroy(&attr);
    ODProcFreeCStringArray(argv, argvStrings.count);
    if (environmentOverrides.count > 0) ODProcFreeCStringArray(envp, envCount);
    posix_spawn_file_actions_destroy(&actions);
    close(outPipe[1]);
    close(errPipe[1]);

    if (spawnStatus != 0) {
        close(outPipe[0]);
        close(errPipe[0]);
        if (error) *error = [NSString stringWithFormat:@"posix_spawn failed for %@: %s", executable, strerror(spawnStatus)];
        return nil;
    }

    int outFd = outPipe[0];
    int errFd = errPipe[0];
    fcntl(outFd, F_SETFL, fcntl(outFd, F_GETFL, 0) | O_NONBLOCK);
    fcntl(errFd, F_SETFL, fcntl(errFd, F_GETFL, 0) | O_NONBLOCK);

    NSMutableData *outData = [NSMutableData data];
    NSMutableData *errData = [NSMutableData data];
    BOOL outTruncated = NO;
    BOOL errTruncated = NO;
    const NSUInteger stderrCap = MIN(maxOutputBytes, (NSUInteger)(256u * 1024u));

    double start = ODProcNow();
    BOOL hasDeadline = timeout > 0;
    double deadline = start + (hasDeadline ? timeout : 0);
    BOOL timedOut = NO;
    BOOL wasCancelled = NO;
    BOOL terminated = NO;
    BOOL reaped = NO;
    int status = 0;
    BOOL graceActive = NO;
    double graceDeadline = 0;

    while (!(reaped && outFd < 0 && errFd < 0)) {
        if (!reaped && !terminated) {
            if (cancelled && cancelled()) {
                wasCancelled = YES;
                terminated = YES;
                kill(pid, SIGKILL);
            } else if (hasDeadline && ODProcNow() >= deadline) {
                timedOut = YES;
                terminated = YES;
                kill(pid, SIGKILL);
            }
        }
        if (reaped && graceActive && ODProcNow() >= graceDeadline) {
            // 子进程已回收，但仍有其他进程持有管道写端；停止等待并关闭读端。
            if (outFd >= 0) { close(outFd); outFd = -1; }
            if (errFd >= 0) { close(errFd); errFd = -1; }
            break;
        }

        struct pollfd pfds[2];
        int map[2];
        nfds_t nfds = 0;
        if (outFd >= 0) { pfds[nfds].fd = outFd; pfds[nfds].events = POLLIN; pfds[nfds].revents = 0; map[nfds] = 0; nfds++; }
        if (errFd >= 0) { pfds[nfds].fd = errFd; pfds[nfds].events = POLLIN; pfds[nfds].revents = 0; map[nfds] = 1; nfds++; }

        if (nfds > 0) {
            int pollMs = 50;
            double now = ODProcNow();
            if (!reaped && hasDeadline && !terminated) {
                double remaining = (deadline - now) * 1000.0;
                if (remaining < pollMs) pollMs = remaining > 0 ? (int)remaining + 1 : 0;
            }
            if (reaped && graceActive) {
                double remaining = (graceDeadline - now) * 1000.0;
                if (remaining < pollMs) pollMs = remaining > 0 ? (int)remaining + 1 : 0;
            }
            int pr = poll(pfds, nfds, pollMs);
            if (pr > 0) {
                for (nfds_t i = 0; i < nfds; i++) {
                    if (!(pfds[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
                    if (map[i] == 0) {
                        ODProcDrain(&outFd, outData, maxOutputBytes, &outTruncated);
                    } else if (mergeStderr) {
                        ODProcDrain(&errFd, outData, maxOutputBytes, &outTruncated);
                    } else {
                        ODProcDrain(&errFd, errData, stderrCap, &errTruncated);
                    }
                }
            }
        } else {
            usleep(5000);
        }

        if (!reaped) {
            int st = 0;
            pid_t r;
            do { r = waitpid(pid, &st, WNOHANG); } while (r < 0 && errno == EINTR);
            if (r == pid) {
                reaped = YES;
                status = st;
                graceActive = YES;
                graceDeadline = ODProcNow() + 0.2;
            } else if (r < 0 && errno == ECHILD) {
                reaped = YES;
                graceActive = YES;
                graceDeadline = ODProcNow() + 0.2;
            }
        }
    }

    if (outFd >= 0) close(outFd);
    if (errFd >= 0) close(errFd);

    int exitCode = -1;
    int termSignal = 0;
    if (reaped) {
        if (WIFEXITED(status)) exitCode = WEXITSTATUS(status);
        else if (WIFSIGNALED(status)) termSignal = WTERMSIG(status);
    }

    double elapsedMs = (ODProcNow() - start) * 1000.0;
    BOOL truncated = outTruncated || (!mergeStderr && errTruncated);
    return @{
        @"exit_code": @(exitCode),
        @"signal": @(termSignal),
        @"timed_out": @(timedOut),
        @"cancelled": @(wasCancelled),
        @"truncated": @(truncated),
        @"duration_ms": @(round(elapsedMs * 1000.0) / 1000.0),
        @"output": ODProcDecode(outData),
        @"stderr": mergeStderr ? @"" : ODProcDecode(errData),
    };
}
