#import "ODMCPTransfer.h"
#import "ODChannel.h"

#import <errno.h>
#import <fcntl.h>
#import <netinet/in.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <unistd.h>

/// 批次 6：MCP HTTP 大文件传输端点。
///
/// 与旧 ios-mcp 的 `POST /upload_file`、`GET /download_file?path=` 保持同一线协议；
/// 与旧实现相比这里全程流式：上传用 64 KiB 栈外缓冲边收边写盘，下载边读文件边写 socket，
/// 请求体与响应体都不再经过 ODMCP 的 4 MiB 内存缓冲。

static const unsigned long long ODMCPMaxUploadBytes = 500ULL * 1024 * 1024;
static const size_t ODMCPTransferChunkBytes = 64 * 1024;
static NSString * const ODMCPDefaultUploadDirectory =
    @"/var/mobile/Library/Caches/com.tanyou.opendebug/uploads";

/// 由 odebugd 的 ODDaemonCore.m 定义；宿主测试提供同名全局变量。
extern NSString *gJbroot;

#pragma mark - 基础工具

static BOOL ODTransferWriteAll(int fd, const void *bytes, size_t length) {
    const uint8_t *cursor = (const uint8_t *)bytes;
    size_t remaining = length;
    while (remaining > 0) {
        ssize_t written = write(fd, cursor, remaining);
        if (written < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (written == 0) return NO;
        cursor += (size_t)written;
        remaining -= (size_t)written;
    }
    return YES;
}

BOOL ODMCPWriteResponse(int fd, int status, NSString *reason,
                               NSString *contentType, NSData *body) {
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 %d %@\r\n"
         "Content-Type: %@\r\n"
         "Content-Length: %lu\r\n"
         "Connection: close\r\n"
         "Cache-Control: no-store\r\n"
         "%@"
         "\r\n",
        status, reason ?: @"OK", contentType ?: @"text/plain; charset=utf-8",
        (unsigned long)(body ? body.length : 0),
        status == 401 ? @"WWW-Authenticate: Bearer\r\n" : @""];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (!ODChannelWriteAll(fd, headData.bytes, headData.length)) return NO;
    if (body.length > 0 && !ODChannelWriteAll(fd, body.bytes, body.length)) return NO;
    return YES;
}

BOOL ODMCPReplyText(int fd, int status, NSString *reason, NSString *text) {
    NSData *data = [(text ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    return ODMCPWriteResponse(fd, status, reason, @"text/plain; charset=utf-8", data);
}

void ODMCPReplyJSON(int fd, id object, int status) {
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:&error];
    if (!data) {
        ODMCPReplyText(fd, 500, @"Internal Server Error", @"JSON 编码失败");
        return;
    }
    ODMCPWriteResponse(fd, status, status == 202 ? @"Accepted" : @"OK",
                       @"application/json; charset=utf-8", data);
}

static void ODTransferMethodNotAllowed(int fd, NSString *allow) {
    NSData *body = [@"Method Not Allowed" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 405 Method Not Allowed\r\nContent-Type: text/plain; charset=utf-8\r\n"
         "Content-Length: %lu\r\nAllow: %@\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
        (unsigned long)body.length, allow];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (ODTransferWriteAll(fd, headData.bytes, headData.length)) {
        ODTransferWriteAll(fd, body.bytes, body.length);
    }
}

static void ODTransferSetSocketTimeout(int fd, int option, time_t seconds) {
    struct timeval timeout = {.tv_sec = seconds, .tv_usec = 0};
    setsockopt(fd, SOL_SOCKET, option, &timeout, sizeof(timeout));
}

/// 越狱根解析，语义与 ODResolvedJailbreakPath 一致：
/// 先试 `<gJbroot><path>`，再试原路径，都不存在时返回带根前缀的路径。
static NSString *ODTransferResolvedPath(NSString *path) {
    NSString *root = gJbroot ?: @"";
    BOOL hasRoot = root.length > 0 && ![root isEqualToString:@"/"] && ![path hasPrefix:root];
    if (hasRoot) {
        NSString *prefixed = [root stringByAppendingString:path];
        if ([[NSFileManager defaultManager] fileExistsAtPath:prefixed]) return prefixed;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) return path;
    if (hasRoot) return [root stringByAppendingString:path];
    return path;
}

/// 从 HTTP 请求目标（可含 `?query`）中取查询参数；`+` 视为空格，再做百分号解码。
static NSString *ODTransferQueryParameter(NSString *target, NSString *key) {
    NSRange mark = [target rangeOfString:@"?"];
    if (mark.location == NSNotFound) return nil;
    NSString *query = [target substringFromIndex:mark.location + 1];
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange equals = [pair rangeOfString:@"="];
        if (equals.location == NSNotFound) continue;
        if (![[pair substringToIndex:equals.location] isEqualToString:key]) continue;
        NSString *value = [pair substringFromIndex:equals.location + 1];
        value = [value stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        return [value stringByRemovingPercentEncoding] ?: value;
    }
    return nil;
}

/// 严格十进制 Content-Length：只允许 ASCII 数字（忽略首尾空白），溢出返回 NO。
static BOOL ODTransferParseContentLength(NSString *text, unsigned long long *outLength) {
    if (text.length == 0) return NO;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if (trimmed.length == 0) return NO;
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    errno = 0;
    char *end = NULL;
    unsigned long long value = strtoull(trimmed.UTF8String, &end, 10);
    if (errno == ERANGE || !end || *end != '\0') return NO;
    *outLength = value;
    return YES;
}

/// 上传目录：默认缓存目录；宿主离线测试通过 ODEBUG_MCP_UPLOAD_DIR 重定向。
static NSString *ODTransferUploadDirectory(void) {
    const char *override = getenv("ODEBUG_MCP_UPLOAD_DIR");
    if (override && override[0] != '\0') {
        NSString *path = [NSString stringWithUTF8String:override];
        if (path.length > 0) return path;
    }
    return ODMCPDefaultUploadDirectory;
}

/// 上传文件名：优先 X-Filename 头，其次 `?filename=`；只保留最后一段路径分量。
static NSString *ODTransferUploadFileName(NSString *target,
                                          NSDictionary<NSString *, NSString *> *headers) {
    NSString *candidate = headers[@"x-filename"];
    if (candidate.length == 0) candidate = ODTransferQueryParameter(target, @"filename");
    NSString *safeName = candidate.lastPathComponent;
    if (safeName.length == 0 || [safeName isEqualToString:@"."] || [safeName isEqualToString:@".."]) {
        safeName = @"upload.bin";
    }
    return safeName;
}

/// Content-Disposition 文件名：控制字符、双引号、反斜杠替换为下划线，避免头注入。
static NSString *ODTransferHeaderSafeFileName(NSString *name) {
    NSMutableString *safe = [NSMutableString stringWithCapacity:name.length];
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (c < 0x20 || c == 0x7f || c == '"' || c == '\\') {
            [safe appendString:@"_"];
        } else {
            [safe appendFormat:@"%C", c];
        }
    }
    return safe.length > 0 ? [safe copy] : @"file";
}

#pragma mark - 上传

static void ODTransferHandleUpload(int fd, NSString *target,
                                   NSDictionary<NSString *, NSString *> *headers,
                                   NSData *leftover) {
    NSString *contentType = [headers[@"content-type"] lowercaseString] ?: @"";
    if ([contentType hasPrefix:@"multipart/form-data"]) {
        ODMCPReplyText(fd, 415, @"Unsupported Media Type",
            @"multipart/form-data is not supported; upload raw file bytes with curl --data-binary @file");
        return;
    }
    NSString *transferEncoding = [headers[@"transfer-encoding"] lowercaseString] ?: @"";
    if ([transferEncoding containsString:@"chunked"]) {
        ODMCPReplyText(fd, 400, @"Bad Request",
                            @"Chunked transfer encoding is not supported for file upload");
        return;
    }
    NSString *lengthHeader = headers[@"content-length"];
    if (lengthHeader.length == 0) {
        ODMCPReplyText(fd, 411, @"Length Required",
                            @"Content-Length is required for file upload");
        return;
    }
    unsigned long long contentLength = 0;
    if (!ODTransferParseContentLength(lengthHeader, &contentLength)) {
        ODMCPReplyText(fd, 400, @"Bad Request", @"Invalid Content-Length");
        return;
    }
    if (contentLength == 0) {
        ODMCPReplyText(fd, 411, @"Length Required",
                            @"Content-Length is required for file upload");
        return;
    }
    if (contentLength > ODMCPMaxUploadBytes) {
        ODMCPReplyText(fd, 413, @"Payload Too Large", @"File upload is too large");
        return;
    }
    // 大文件上传可能持续较久：连接线程默认 10 秒超时，这里放宽到 120 秒。
    ODTransferSetSocketTimeout(fd, SO_RCVTIMEO, 120);
    NSString *expect = [headers[@"expect"] lowercaseString] ?: @"";
    if ([expect containsString:@"100-continue"]) {
        static const char continueLine[] = "HTTP/1.1 100 Continue\r\n\r\n";
        if (!ODTransferWriteAll(fd, continueLine, sizeof(continueLine) - 1)) return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *directory = ODTransferUploadDirectory();
    NSError *directoryError = nil;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES
                        attributes:@{NSFilePosixPermissions: @0777}
                             error:&directoryError]) {
        NSString *reason = directoryError.localizedDescription ?: @"unknown error";
        ODMCPReplyText(fd, 500, @"Internal Server Error",
                            [NSString stringWithFormat:@"Failed to create upload directory: %@", reason]);
        return;
    }
    NSString *safeName = ODTransferUploadFileName(target, headers);
    NSString *uploadID = [[NSUUID UUID] UUIDString];
    NSString *fileName = [NSString stringWithFormat:@"%@-%@", uploadID, safeName];
    NSString *destination = [directory stringByAppendingPathComponent:fileName];
    int outFD = open(destination.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY, 0644);
    if (outFD < 0) {
        ODMCPReplyText(fd, 500, @"Internal Server Error",
                            [NSString stringWithFormat:@"Failed to open upload file: %s", strerror(errno)]);
        return;
    }

    BOOL ok = YES;
    BOOL writeFailed = NO;
    unsigned long long bytesWritten = 0;
    unsigned long long remaining = contentLength;
    if (leftover.length > 0) {
        size_t first = leftover.length < remaining ? leftover.length : (size_t)remaining;
        if (!ODTransferWriteAll(outFD, leftover.bytes, first)) {
            ok = NO;
            writeFailed = YES;
        } else {
            bytesWritten += first;
            remaining -= first;
        }
    }
    NSMutableData *chunk = ok ? [NSMutableData dataWithLength:ODMCPTransferChunkBytes] : nil;
    while (ok && remaining > 0) {
        size_t want = remaining < ODMCPTransferChunkBytes ? (size_t)remaining : ODMCPTransferChunkBytes;
        ssize_t received = recv(fd, chunk.mutableBytes, want, 0);
        if (received < 0 && errno == EINTR) continue;
        if (received <= 0) { ok = NO; break; }
        if (!ODTransferWriteAll(outFD, chunk.bytes, (size_t)received)) {
            ok = NO;
            writeFailed = YES;
            break;
        }
        bytesWritten += (unsigned long long)received;
        remaining -= (unsigned long long)received;
    }
    close(outFD);

    if (!ok || remaining != 0) {
        [fm removeItemAtPath:destination error:nil];
        if (writeFailed) {
            ODMCPReplyText(fd, 500, @"Internal Server Error", @"Failed to write uploaded file");
        } else {
            ODMCPReplyText(fd, 400, @"Bad Request", @"Incomplete file upload");
        }
        return;
    }
    ODMCPReplyJSON(fd, @{
        @"path": destination,
        @"filename": safeName,
        @"size": @(bytesWritten),
    }, 200);
}

#pragma mark - 下载

static void ODTransferHandleDownload(int fd, NSString *target) {
    NSString *filePath = ODTransferQueryParameter(target, @"path");
    if (filePath.length == 0) {
        ODMCPReplyText(fd, 400, @"Bad Request", @"Missing required query parameter: path");
        return;
    }
    if (![filePath hasPrefix:@"/"]) {
        ODMCPReplyText(fd, 400, @"Bad Request", @"path must be an absolute path");
        return;
    }
    unichar zero = 0;
    if ([filePath rangeOfString:[NSString stringWithCharacters:&zero length:1]].location != NSNotFound) {
        ODMCPReplyText(fd, 400, @"Bad Request", @"path contains an embedded NUL");
        return;
    }
    NSString *resolved = ODTransferResolvedPath(filePath);
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:resolved isDirectory:&isDirectory]) {
        ODMCPReplyText(fd, 404, @"Not Found", @"File not found");
        return;
    }
    if (isDirectory) {
        ODMCPReplyText(fd, 404, @"Not Found", @"path is a directory");
        return;
    }
    if (![fm isReadableFileAtPath:resolved]) {
        ODMCPReplyText(fd, 404, @"Not Found", @"File is not readable");
        return;
    }
    // 先 stat 再打开：FIFO/设备/套接字等非普通文件直接拒绝，避免 open 阻塞或触发设备副作用。
    struct stat precheck;
    if (stat(resolved.fileSystemRepresentation, &precheck) != 0) {
        ODMCPReplyText(fd, 404, @"Not Found", @"File not found");
        return;
    }
    if (!S_ISREG(precheck.st_mode)) {
        ODMCPReplyText(fd, 404, @"Not Found", @"path is not a regular file");
        return;
    }
    int inFD = open(resolved.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
    if (inFD < 0) {
        ODMCPReplyText(fd, 500, @"Internal Server Error",
                            [NSString stringWithFormat:@"Failed to open file: %s", strerror(errno)]);
        return;
    }
    struct stat info;
    if (fstat(inFD, &info) < 0 || info.st_size < 0) {
        int saved = errno;
        close(inFD);
        ODMCPReplyText(fd, 500, @"Internal Server Error",
                            [NSString stringWithFormat:@"Failed to inspect file: %s", strerror(saved)]);
        return;
    }
    if (!S_ISREG(info.st_mode)) {
        close(inFD);
        ODMCPReplyText(fd, 404, @"Not Found", @"path is not a regular file");
        return;
    }

    long long fileSize = (long long)info.st_size;
    NSString *downloadName = ODTransferHeaderSafeFileName(filePath.lastPathComponent ?: @"file");
    NSString *head = [NSString stringWithFormat:
        @"HTTP/1.1 200 OK\r\n"
         "Content-Type: application/octet-stream\r\n"
         "Content-Length: %lld\r\n"
         "Content-Disposition: attachment; filename=\"%@\"\r\n"
         "Connection: close\r\n"
         "Cache-Control: no-store\r\n"
         "\r\n",
        fileSize, downloadName];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    ODTransferSetSocketTimeout(fd, SO_SNDTIMEO, 120);
    if (!ODTransferWriteAll(fd, headData.bytes, headData.length)) {
        close(inFD);
        return;
    }

    NSMutableData *buffer = [NSMutableData dataWithLength:ODMCPTransferChunkBytes];
    long long remaining = fileSize;
    BOOL sendOK = YES;
    while (remaining > 0 && sendOK) {
        size_t want = remaining < (long long)ODMCPTransferChunkBytes
            ? (size_t)remaining : ODMCPTransferChunkBytes;
        ssize_t got = read(inFD, buffer.mutableBytes, want);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        sendOK = ODTransferWriteAll(fd, buffer.bytes, (size_t)got);
        remaining -= (long long)got;
    }
    close(inFD);
    // 文件在传输期间被截断或 socket 写失败时直接关闭连接；客户端凭 Content-Length 识别不完整。
}

#pragma mark - 入口

void ODMCPHandleTransfer(int fd, NSString *method, NSString *target,
                         NSDictionary<NSString *, NSString *> *headers, NSData *leftover) {
    NSString *path = [[target componentsSeparatedByString:@"?"] firstObject] ?: @"/";
    if ([path isEqualToString:@"/upload_file"]) {
        if ([method isEqualToString:@"POST"]) {
            ODTransferHandleUpload(fd, target, headers, leftover ?: [NSData data]);
        } else {
            ODTransferMethodNotAllowed(fd, @"POST");
        }
        return;
    }
    if ([path isEqualToString:@"/download_file"]) {
        if ([method isEqualToString:@"GET"]) {
            ODTransferHandleDownload(fd, target);
        } else {
            ODTransferMethodNotAllowed(fd, @"GET");
        }
        return;
    }
    ODMCPReplyText(fd, 404, @"Not Found", @"未知端点");
}
