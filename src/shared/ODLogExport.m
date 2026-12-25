#import "ODLogExport.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSErrorDomain const ODLogExportErrorDomain = @"com.tanyou.opendebug.log-export";
NSString * const ODLogExportResponseKey = @"ODLogExportResponse";
NSUInteger const ODLogExportDefaultMaxBytes = 512U * 1024U;

NSArray<NSString *> *ODLogExportManagedNames(void) {
    return @[@"odebugd.log", @"odebugd.out", @"odebugd.err"];
}

static void ODLSetError(NSError **error, ODLogExportError code, NSString *detail, int posixCode) {
    if (!error) return;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = detail ?: @"日志文件操作失败";
    if (posixCode != 0) {
        info[NSUnderlyingErrorKey] = [NSError errorWithDomain:NSPOSIXErrorDomain code:posixCode userInfo:nil];
    }
    *error = [NSError errorWithDomain:ODLogExportErrorDomain code:code userInfo:info];
}

static NSData * _Nullable ODLReadTail(NSString *path, NSUInteger cap, unsigned long long *sizeOut,
                                      BOOL *missing, BOOL *truncated, NSError **error) {
    const char *name = path.fileSystemRepresentation;
    struct stat before;
    if (lstat(name, &before) != 0) {
        if (errno == ENOENT || errno == ENOTDIR) {
            *missing = YES;
            *sizeOut = 0;
            return NSData.data;
        }
        int saved = errno;
        ODLSetError(error, ODLogExportErrorOpenFailed, @"无法检查日志文件", saved);
        return nil;
    }
    if (!S_ISREG(before.st_mode)) {
        ODLSetError(error, ODLogExportErrorNotRegularFile, @"日志路径不是普通文件，已拒绝操作", 0);
        return nil;
    }
    if (before.st_nlink != 1) {
        ODLSetError(error, ODLogExportErrorLinkedFile, @"日志路径存在硬链接，已拒绝操作", 0);
        return nil;
    }
    int fd = open(name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        int saved = errno;
        ODLSetError(error, ODLogExportErrorOpenFailed, @"无法打开日志文件", saved);
        return nil;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_dev != before.st_dev || st.st_ino != before.st_ino) {
        int saved = errno;
        close(fd);
        ODLSetError(error, ODLogExportErrorNotRegularFile, @"日志文件在读取前发生了变化，已拒绝操作", saved);
        return nil;
    }
    if (st.st_nlink != 1) {
        close(fd);
        ODLSetError(error, ODLogExportErrorLinkedFile, @"日志文件在读取前出现了硬链接，已拒绝操作", 0);
        return nil;
    }
    *sizeOut = st.st_size > 0 ? (unsigned long long)st.st_size : 0;
    *truncated = st.st_size > 0 && (unsigned long long)st.st_size > cap;
    off_t offset = *truncated ? st.st_size - (off_t)cap : 0;
    if (lseek(fd, offset, SEEK_SET) < 0) {
        int saved = errno;
        close(fd);
        ODLSetError(error, ODLogExportErrorReadFailed, @"无法定位日志尾部", saved);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithCapacity:MIN((unsigned long long)cap, *sizeOut)];
    NSUInteger remaining = (NSUInteger)MIN((unsigned long long)cap, *sizeOut);
    while (remaining > 0) {
        uint8_t buffer[16384];
        ssize_t n = read(fd, buffer, MIN(sizeof(buffer), remaining));
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) {
            int saved = errno;
            close(fd);
            ODLSetError(error, ODLogExportErrorReadFailed, @"读取日志文件失败", saved);
            return nil;
        }
        if (n == 0) break;
        [data appendBytes:buffer length:(NSUInteger)n];
        remaining -= (NSUInteger)n;
    }
    close(fd);
    return data;
}

static NSError * _Nullable ODLDecodeFailure(NSString *path, NSError *error) {
    if (!error) return nil;
    NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
    info[NSFilePathErrorKey] = path ?: @"";
    return [NSError errorWithDomain:error.domain code:error.code userInfo:info];
}

NSString * _Nullable ODLogExportText(NSString *directory, NSUInteger maxBytes, NSDate *stamp, NSError **error) {
    if (![directory isKindOfClass:NSString.class] || directory.length == 0 ||
        maxBytes == 0 || maxBytes > 4U * 1024U * 1024U) {
        ODLSetError(error, ODLogExportErrorInvalidArgument, @"日志导出参数无效", 0);
        return nil;
    }
    NSDate *when = stamp ?: NSDate.date;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
    NSMutableString *report = [NSMutableString stringWithFormat:
        @"OpenDebug log export\n"
         "generated_at_utc: %@\n"
         "per_file_limit_bytes: %lu\n"
         "scope: odebugd-managed logs only; each file keeps its tail\n",
        [formatter stringFromDate:when], (unsigned long)maxBytes];
    for (NSString *logName in ODLogExportManagedNames()) {
        NSString *path = [directory stringByAppendingPathComponent:logName];
        unsigned long long size = 0;
        BOOL missing = NO;
        BOOL truncated = NO;
        NSError *readError = nil;
        NSData *data = ODLReadTail(path, maxBytes, &size, &missing, &truncated, &readError);
        if (!data) {
            if (error) *error = ODLDecodeFailure(path, readError);
            return nil;
        }
        if (missing) {
            [report appendFormat:@"\n===== %@ =====\n[not created]\n", logName];
            continue;
        }
        // A tail offset can land halfway through a line. Discard that first
        // incomplete line when possible so exported records are readable.
        NSData *body = data;
        if (truncated) {
            NSRange newline = [data rangeOfData:[NSData dataWithBytes:"\n" length:1]
                                         options:0 range:NSMakeRange(0, data.length)];
            if (newline.location != NSNotFound && NSMaxRange(newline) <= data.length) {
                body = [data subdataWithRange:NSMakeRange(NSMaxRange(newline), data.length - NSMaxRange(newline))];
            }
        }
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
        if (!text) text = [[NSString alloc] initWithData:body encoding:NSISOLatin1StringEncoding];
        [report appendFormat:@"\n===== %@ (bytes=%llu, truncated=%@) =====\n",
            logName, size, truncated ? @"yes" : @"no"];
        if (text.length > 0) {
            [report appendString:text];
            if (![text hasSuffix:@"\n"]) [report appendString:@"\n"];
        }
    }
    if (![report canBeConvertedToEncoding:NSUTF8StringEncoding]) {
        ODLSetError(error, ODLogExportErrorReadFailed, @"日志内容无法编码为 UTF-8", 0);
        return nil;
    }
    return report;
}

BOOL ODLogExportClear(NSString *directory, NSUInteger *cleared, unsigned long long *released, NSError **error) {
    if (cleared) *cleared = 0;
    if (released) *released = 0;
    if (![directory isKindOfClass:NSString.class] || directory.length == 0) {
        ODLSetError(error, ODLogExportErrorInvalidArgument, @"日志目录无效", 0);
        return NO;
    }
    // Refuse the whole request before truncating anything when one managed
    // path is not a regular file. The open/fstat identity check below still
    // protects each truncation against a concurrent replacement.
    for (NSString *logName in ODLogExportManagedNames()) {
        NSString *path = [directory stringByAppendingPathComponent:logName];
        struct stat before;
        if (lstat(path.fileSystemRepresentation, &before) != 0) {
            if (errno == ENOENT || errno == ENOTDIR) continue;
            ODLSetError(error, ODLogExportErrorOpenFailed, @"无法检查日志文件", errno);
            return NO;
        }
        if (!S_ISREG(before.st_mode)) {
            ODLSetError(error, ODLogExportErrorNotRegularFile, @"日志路径不是普通文件，已拒绝清理", 0);
            return NO;
        }
        if (before.st_nlink != 1) {
            ODLSetError(error, ODLogExportErrorLinkedFile, @"日志路径存在硬链接，已拒绝清理", 0);
            return NO;
        }
    }
    NSUInteger count = 0;
    unsigned long long bytes = 0;
    for (NSString *logName in ODLogExportManagedNames()) {
        NSString *path = [directory stringByAppendingPathComponent:logName];
        const char *name = path.fileSystemRepresentation;
        struct stat before;
        if (lstat(name, &before) != 0) {
            if (errno == ENOENT || errno == ENOTDIR) continue;
            int saved = errno;
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorOpenFailed, @"无法检查日志文件", saved);
            return NO;
        }
        if (!S_ISREG(before.st_mode)) {
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorNotRegularFile, @"日志路径不是普通文件，已拒绝清理", 0);
            return NO;
        }
        if (before.st_nlink != 1) {
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorLinkedFile, @"日志路径存在硬链接，已拒绝清理", 0);
            return NO;
        }
        int fd = open(name, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) {
            int saved = errno;
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorOpenFailed, @"无法打开日志文件进行清理", saved);
            return NO;
        }
        struct stat st;
        if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_dev != before.st_dev || st.st_ino != before.st_ino) {
            int saved = errno;
            close(fd);
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorNotRegularFile, @"日志文件在清理前发生了变化，已拒绝操作", saved);
            return NO;
        }
        if (st.st_nlink != 1) {
            close(fd);
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorLinkedFile, @"日志文件在清理前出现了硬链接，已拒绝操作", 0);
            return NO;
        }
        if (ftruncate(fd, 0) != 0 || fsync(fd) != 0) {
            int saved = errno;
            close(fd);
            if (cleared) *cleared = count;
            if (released) *released = bytes;
            ODLSetError(error, ODLogExportErrorWriteFailed, @"清空日志文件失败", saved);
            return NO;
        }
        close(fd);
        count += 1;
        bytes += st.st_size > 0 ? (unsigned long long)st.st_size : 0;
    }
    if (cleared) *cleared = count;
    if (released) *released = bytes;
    return YES;
}
