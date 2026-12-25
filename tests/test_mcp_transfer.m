#import <Foundation/Foundation.h>
#import "ODMCP.h"
#import "ODRouter.h"
#import <arpa/inet.h>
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

/// 批次 6 宿主离线测试：直接对真实 ODMCP HTTP 服务发起原始 socket 请求，
/// 覆盖 /upload_file 与 /download_file 的流式收发、校验、错误路径与路径解析。

NSString *gJbroot = nil;
static NSString *gToken = @"mcp-transfer-token";
static NSString *gTempRoot = nil;
static NSString *gUploadDir = nil;
static NSString *gDownloadDir = nil;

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

static int connectTo(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    require(fd >= 0, @"client socket");
    struct timeval timeout = {.tv_sec = 20, .tv_usec = 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    require(connect(fd, (struct sockaddr *)&address, sizeof(address)) == 0, @"connect");
    return fd;
}

static NSData *readAll(int fd) {
    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[65536];
    for (;;) {
        ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        [data appendBytes:buffer length:(NSUInteger)n];
    }
    return data;
}

/// 解析完整 HTTP 响应（服务端总是 Connection: close，读到 EOF 即完整）。
static NSDictionary *parseResponse(NSData *raw) {
    NSString *text = [[NSString alloc] initWithData:raw encoding:NSISOLatin1StringEncoding];
    NSRange separator = [text rangeOfString:@"\r\n\r\n"];
    require(separator.location != NSNotFound, @"response has header terminator");
    NSString *headText = [text substringToIndex:separator.location];
    NSArray<NSString *> *lines = [headText componentsSeparatedByString:@"\r\n"];
    NSArray<NSString *> *statusParts = [lines.firstObject componentsSeparatedByString:@" "];
    require(statusParts.count > 1, @"status line");
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *key = [[line substringToIndex:colon.location] lowercaseString];
        NSString *value = [[line substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        require(headers[key] == nil, [NSString stringWithFormat:@"duplicate header %@", key]);
        headers[key] = value ?: @"";
    }
    NSUInteger bodyStart = separator.location + separator.length;
    NSData *body = [raw subdataWithRange:NSMakeRange(bodyStart, raw.length - bodyStart)];
    return @{
        @"status": @([statusParts[1] intValue]),
        @"headers": [headers copy],
        @"body": body,
    };
}

static NSString *headerLines(NSDictionary<NSString *, NSString *> *headers) {
    NSMutableString *lines = [NSMutableString string];
    for (NSString *key in headers) {
        [lines appendFormat:@"%@: %@\r\n", key, headers[key]];
    }
    return lines;
}

/// 发送请求并返回解析后的响应；body 非 nil 且调用方未显式给 Content-Length 时自动补上。
static NSDictionary *httpCall(uint16_t port, NSString *method, NSString *target,
                          NSDictionary<NSString *, NSString *> *headers, NSData *body,
                          NSString *token) {
    int fd = connectTo(port);
    NSMutableDictionary<NSString *, NSString *> *all = [NSMutableDictionary dictionary];
    if (headers) [all addEntriesFromDictionary:headers];
    if (token.length > 0) all[@"Authorization"] = [@"Bearer " stringByAppendingString:token];
    if (body && all[@"Content-Length"] == nil && all[@"Transfer-Encoding"] == nil) {
        all[@"Content-Length"] = [NSString stringWithFormat:@"%lu", (unsigned long)body.length];
    }
    NSString *head = [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n%@\r\n",
                      method, target, headerLines(all)];
    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    writeAll(fd, headData.bytes, headData.length);
    if (body.length > 0) writeAll(fd, body.bytes, body.length);
    NSData *raw = readAll(fd);
    close(fd);
    return parseResponse(raw);
}

static NSString *bodyText(NSDictionary *response) {
    NSData *body = response[@"body"];
    return [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
}

static NSDictionary *bodyJSON(NSDictionary *response) {
    id object = [NSJSONSerialization JSONObjectWithData:response[@"body"] options:0 error:NULL];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static int statusOf(NSDictionary *response) {
    return [response[@"status"] intValue];
}

static NSString *encodeComponent(NSString *text) {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/"];
    return [text stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: text;
}

static NSData *randomData(NSUInteger length, uint32_t seed) {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    uint32_t x = seed ? seed : 1;
    for (NSUInteger i = 0; i < length; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        bytes[i] = (uint8_t)(x & 0xff);
    }
    return data;
}

static NSArray<NSString *> *uploadDirectoryEntries(void) {
    NSArray<NSString *> *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:gUploadDir error:NULL];
    return [entries sortedArrayUsingSelector:@selector(compare:)] ?: @[];
}

static NSString *tempFile(NSString *directory, NSString *name, NSData *content) {
    NSString *path = [directory stringByAppendingPathComponent:name];
    NSError *error = nil;
    BOOL ok = [content writeToFile:path options:NSDataWritingAtomic error:&error];
    require(ok, [NSString stringWithFormat:@"write fixture %@: %@", name, error.localizedDescription]);
    return path;
}

static NSString *downloadTarget(NSString *path) {
    return [@"/download_file?path=" stringByAppendingString:encodeComponent(path)];
}

static void expectTextError(uint16_t port, NSString *method, NSString *target,
                            NSDictionary<NSString *, NSString *> *headers, NSData *body,
                            int expectedStatus, NSString *expectedText, NSString *label) {
    NSDictionary *response = httpCall(port, method, target, headers, body, gToken);
    require(statusOf(response) == expectedStatus,
            [NSString stringWithFormat:@"%@: status %d (got %d, body %@)", label, expectedStatus,
             statusOf(response), bodyText(response)]);
    if (expectedText) {
        require([bodyText(response) isEqualToString:expectedText],
                [NSString stringWithFormat:@"%@: body '%@' (got '%@')", label, expectedText, bodyText(response)]);
    }
}

static void testAuthAndMethods(uint16_t port) {
    NSData *payload = [@"hello" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *response = httpCall(port, @"POST", @"/upload_file",
                                  @{@"X-Filename": @"auth.bin"}, payload, nil);
    require(statusOf(response) == 401, @"upload without token is 401");
    require([response[@"headers"][@"www-authenticate"] isEqualToString:@"Bearer"], @"401 Bearer challenge");
    response = httpCall(port, @"POST", @"/upload_file", @{@"X-Filename": @"auth.bin"}, payload, @"wrong-token");
    require(statusOf(response) == 401, @"upload with wrong token is 401");
    response = httpCall(port, @"GET", downloadTarget(@"/etc/hosts"), nil, nil, nil);
    require(statusOf(response) == 401, @"download without token is 401");
    require(uploadDirectoryEntries().count == 0, @"unauthorized uploads leave no file");

    response = httpCall(port, @"GET", @"/upload_file", nil, nil, gToken);
    require(statusOf(response) == 405, @"GET upload is 405");
    require([response[@"headers"][@"allow"] isEqualToString:@"POST"], @"GET upload Allow: POST");
    require([bodyText(response) isEqualToString:@"Method Not Allowed"], @"405 body text");
    response = httpCall(port, @"POST", @"/download_file", nil, [NSData data], gToken);
    require(statusOf(response) == 405, @"POST download is 405");
    require([response[@"headers"][@"allow"] isEqualToString:@"GET"], @"POST download Allow: GET");
}

static void testUploadValidation(uint16_t port) {
    NSData *four = [@"data" dataUsingEncoding:NSUTF8StringEncoding];
    expectTextError(port, @"POST", @"/upload_file",
                    @{@"Content-Type": @"multipart/form-data; boundary=x"}, four, 415,
                    @"multipart/form-data is not supported; upload raw file bytes with curl --data-binary @file",
                    @"multipart rejected");
    expectTextError(port, @"POST", @"/upload_file", @{@"Transfer-Encoding": @"chunked"}, nil, 400,
                    @"Chunked transfer encoding is not supported for file upload", @"chunked rejected");
    // 缺 Content-Length：直接写原始请求头，绕开 helper 的自动补齐。
    {
        int fd = connectTo(port);
        NSString *head = [NSString stringWithFormat:
            @"POST /upload_file HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer %@\r\nX-Filename: x.bin\r\n\r\n", gToken];
        NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
        writeAll(fd, headData.bytes, headData.length);
        NSDictionary *response = parseResponse(readAll(fd));
        close(fd);
        require(statusOf(response) == 411, @"missing Content-Length is 411");
        require([bodyText(response) isEqualToString:@"Content-Length is required for file upload"],
                @"411 body text");
    }
    expectTextError(port, @"POST", @"/upload_file", nil, [NSData data], 411,
                    @"Content-Length is required for file upload", @"zero Content-Length is 411");
    expectTextError(port, @"POST", @"/upload_file", @{@"Content-Length": @"abc"}, nil, 400,
                    @"Invalid Content-Length", @"non-numeric Content-Length");
    expectTextError(port, @"POST", @"/upload_file", @{@"Content-Length": @"-5"}, nil, 400,
                    @"Invalid Content-Length", @"negative Content-Length");
    expectTextError(port, @"POST", @"/upload_file", @{@"Content-Length": @"12x"}, nil, 400,
                    @"Invalid Content-Length", @"trailing garbage Content-Length");
    expectTextError(port, @"POST", @"/upload_file",
                    @{@"Content-Length": @"524288001", @"X-Filename": @"huge.bin"}, nil, 413,
                    @"File upload is too large", @"over 500 MiB rejected before reading body");
    require(uploadDirectoryEntries().count == 0, @"failed validations leave no file");
}

static void testUploadSuccess(uint16_t port) {
    // 1. 头部文件名 + 单字节含 NUL 内容。
    NSData *one = [NSData dataWithBytes:"\0" length:1];
    NSDictionary *response = httpCall(port, @"POST", @"/upload_file",
                                  @{@"X-Filename": @"app.ipa", @"Content-Type": @"application/octet-stream"},
                                  one, gToken);
    require(statusOf(response) == 200, [NSString stringWithFormat:@"small upload status: %@", bodyText(response)]);
    require([response[@"headers"][@"content-type"] hasPrefix:@"application/json"], @"upload JSON content type");
    NSDictionary *json = bodyJSON(response);
    require(json != nil, @"upload response JSON");
    NSString *path = json[@"path"];
    require([path hasPrefix:[gUploadDir stringByAppendingString:@"/"]], @"upload path under upload dir");
    require([json[@"filename"] isEqualToString:@"app.ipa"], @"upload filename from X-Filename");
    require([json[@"size"] unsignedLongLongValue] == 1, @"upload size 1");
    NSString *last = path.lastPathComponent;
    require([last hasSuffix:@"-app.ipa"] && last.length > 9, @"upload stored as <uuid>-app.ipa");
    require([[NSData dataWithContentsOfFile:path] isEqualToData:one], @"single NUL byte preserved");

    // 2. 查询参数文件名（带编码斜杠与空格），无 X-Filename。
    NSData *hello = [@"hello world" dataUsingEncoding:NSUTF8StringEncoding];
    response = httpCall(port, @"POST", @"/upload_file?filename=docs%2Freport%20final.pdf", nil, hello, gToken);
    require(statusOf(response) == 200, @"query filename upload status");
    json = bodyJSON(response);
    require([json[@"filename"] isEqualToString:@"report final.pdf"], @"filename from query parameter");
    require([json[@"size"] unsignedLongLongValue] == 11, @"query upload size");
    require([[NSData dataWithContentsOfFile:json[@"path"]] isEqualToData:hello], @"query upload bytes");

    // 3. X-Filename 优先于查询参数。
    response = httpCall(port, @"POST", @"/upload_file?filename=query.bin",
                    @{@"X-Filename": @"header.bin"}, [@"abc" dataUsingEncoding:NSUTF8StringEncoding], gToken);
    json = bodyJSON(response);
    require(statusOf(response) == 200 && [json[@"filename"] isEqualToString:@"header.bin"],
            @"X-Filename takes precedence over query");

    // 4. 无文件名 / 危险文件名归一化。
    response = httpCall(port, @"POST", @"/upload_file", nil, [@"raw" dataUsingEncoding:NSUTF8StringEncoding], gToken);
    json = bodyJSON(response);
    require([json[@"filename"] isEqualToString:@"upload.bin"], @"missing filename falls back to upload.bin");
    response = httpCall(port, @"POST", @"/upload_file", @{@"X-Filename": @".."},
                    [@"raw" dataUsingEncoding:NSUTF8StringEncoding], gToken);
    json = bodyJSON(response);
    require([json[@"filename"] isEqualToString:@"upload.bin"], @"dot-dot filename falls back");
    response = httpCall(port, @"POST", @"/upload_file", @{@"X-Filename": @"../../evil"},
                    [@"raw" dataUsingEncoding:NSUTF8StringEncoding], gToken);
    json = bodyJSON(response);
    require([json[@"filename"] isEqualToString:@"evil"], @"traversal filename keeps only last component");
    require([json[@"path"] hasPrefix:[gUploadDir stringByAppendingString:@"/"]], @"traversal cannot escape upload dir");

    // 5. 5 MiB+123：超过 ODMCP 4 MiB 请求体上限，验证流式写盘与逐字节一致。
    NSData *big = randomData(5 * 1024 * 1024 + 123, 0x1234567);
    response = httpCall(port, @"POST", @"/upload_file", @{@"X-Filename": @"big-upload.bin"}, big, gToken);
    require(statusOf(response) == 200, [NSString stringWithFormat:@"5 MiB upload: %@", bodyText(response)]);
    json = bodyJSON(response);
    require([json[@"size"] unsignedLongLongValue] == big.length, @"5 MiB upload size echoed");
    NSData *stored = [NSData dataWithContentsOfFile:json[@"path"]];
    require(stored.length == big.length && memcmp(stored.bytes, big.bytes, big.length) == 0,
            @"5 MiB uploaded file byte-identical");

    // 6. 请求头与 1 MiB 请求体一次写出：覆盖“头读取时已多读字节作为 leftover 交给上传”的路径。
    NSData *together = randomData(1024 * 1024, 0x7654321);
    {
        int fd = connectTo(port);
        NSString *head = [NSString stringWithFormat:
            @"POST /upload_file HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer %@\r\n"
             "X-Filename: together.bin\r\nContent-Length: %lu\r\n\r\n",
            gToken, (unsigned long)together.length];
        NSMutableData *raw = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        [raw appendData:together];
        writeAll(fd, raw.bytes, raw.length);
        NSDictionary *togetherResponse = parseResponse(readAll(fd));
        close(fd);
        require(statusOf(togetherResponse) == 200, @"single-write upload status");
        NSDictionary *togetherJSON = bodyJSON(togetherResponse);
        require([togetherJSON[@"size"] unsignedLongLongValue] == together.length, @"single-write upload size");
        NSData *storedTogether = [NSData dataWithContentsOfFile:togetherJSON[@"path"]];
        require(storedTogether.length == together.length &&
                memcmp(storedTogether.bytes, together.bytes, together.length) == 0,
                @"single-write upload byte-identical");
    }

    // 7. Expect: 100-continue 握手后再发正文。
    {
        int fd = connectTo(port);
        NSData *body = randomData(70000, 0x99);
        NSString *head = [NSString stringWithFormat:
            @"POST /upload_file HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer %@\r\n"
             "X-Filename: continue.bin\r\nContent-Length: %lu\r\nExpect: 100-continue\r\n\r\n",
            gToken, (unsigned long)body.length];
        NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
        writeAll(fd, headData.bytes, headData.length);
        NSMutableData *first = [NSMutableData data];
        uint8_t buffer[512];
        NSData *marker = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding];
        while ([first rangeOfData:marker options:0 range:NSMakeRange(0, first.length)].location == NSNotFound) {
            ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
            require(n > 0, @"100-continue response read");
            [first appendBytes:buffer length:(NSUInteger)n];
        }
        NSString *firstText = [[NSString alloc] initWithData:first encoding:NSISOLatin1StringEncoding];
        require([firstText hasPrefix:@"HTTP/1.1 100 Continue\r\n\r\n"], @"server sends 100 Continue first");
        writeAll(fd, body.bytes, body.length);
        NSData *rest = readAll(fd);
        close(fd);
        NSDictionary *finalResponse = parseResponse(rest);
        require(statusOf(finalResponse) == 200, @"upload after 100-continue succeeds");
        NSDictionary *continueJSON = bodyJSON(finalResponse);
        NSData *storedContinue = [NSData dataWithContentsOfFile:continueJSON[@"path"]];
        require(storedContinue.length == body.length &&
                memcmp(storedContinue.bytes, body.bytes, body.length) == 0,
                @"100-continue upload byte-identical");
    }

    // 8. 声明 4096 字节只发 100 字节并半关闭：400，半成品文件被删除。
    NSArray<NSString *> *before = uploadDirectoryEntries();
    {
        int fd = connectTo(port);
        NSString *head = [NSString stringWithFormat:
            @"POST /upload_file HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer %@\r\n"
             "X-Filename: partial.bin\r\nContent-Length: 4096\r\n\r\n", gToken];
        NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
        writeAll(fd, headData.bytes, headData.length);
        NSData *partial = randomData(100, 0x42);
        writeAll(fd, partial.bytes, partial.length);
        shutdown(fd, SHUT_WR);
        NSDictionary *response = parseResponse(readAll(fd));
        close(fd);
        require(statusOf(response) == 400, @"incomplete upload is 400");
        require([bodyText(response) isEqualToString:@"Incomplete file upload"], @"incomplete upload text");
    }
    require([uploadDirectoryEntries() isEqualToArray:before], @"incomplete upload leaves no partial file");
}

static void testDownload(uint16_t port) {
    // 1. 2 MiB 二进制下载与响应头。
    NSData *medium = randomData(2 * 1024 * 1024 + 321, 0xABCDEF);
    NSString *mediumPath = tempFile(gDownloadDir, @"medium.bin", medium);
    NSDictionary *response = httpCall(port, @"GET", downloadTarget(mediumPath), nil, nil, gToken);
    require(statusOf(response) == 200, [NSString stringWithFormat:@"download status: %@", bodyText(response)]);
    NSDictionary *headers = response[@"headers"];
    require([headers[@"content-type"] isEqualToString:@"application/octet-stream"], @"download content type");
    require([headers[@"content-length"] longLongValue] == (long long)medium.length, @"download Content-Length");
    require([headers[@"content-disposition"] isEqualToString:@"attachment; filename=\"medium.bin\""],
            @"download Content-Disposition");
    require([headers[@"connection"] isEqualToString:@"close"], @"download Connection: close");
    require([headers[@"cache-control"] isEqualToString:@"no-store"], @"download Cache-Control");
    NSData *body = response[@"body"];
    require(body.length == medium.length && memcmp(body.bytes, medium.bytes, medium.length) == 0,
            @"2 MiB download byte-identical");

    // 2. 6 MiB+7：远超 4 MiB，验证分块流式写出完整。
    NSData *large = randomData(6 * 1024 * 1024 + 7, 0x0BADF00D);
    NSString *largePath = tempFile(gDownloadDir, @"large.bin", large);
    response = httpCall(port, @"GET", downloadTarget(largePath), nil, nil, gToken);
    require(statusOf(response) == 200, @"large download status");
    body = response[@"body"];
    require(body.length == large.length && memcmp(body.bytes, large.bytes, large.length) == 0,
            @"6 MiB download byte-identical");

    // 3. 查询解码：+ 视为空格，%2B 为加号，UTF-8 百分号编码；额外参数不影响；path 不必是第一个参数。
    NSData *named = [@"named content" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *namedName = @"a b+中文.bin";
    tempFile(gDownloadDir, namedName, named);
    NSString *target = [NSString stringWithFormat:@"/download_file?foo=bar&path=%@/a+b%%2B%%E4%%B8%%AD%%E6%%96%%87.bin&x=1",
                        encodeComponent(gDownloadDir)];
    response = httpCall(port, @"GET", target, nil, nil, gToken);
    require(statusOf(response) == 200, [NSString stringWithFormat:@"encoded name download: %@", bodyText(response)]);
    // 响应头按 ISO-Latin1 逐字节解析；Content-Disposition 里的 UTF-8 文件名需还原后再比较。
    NSString *disposition = response[@"headers"][@"content-disposition"];
    NSData *dispositionBytes = [disposition dataUsingEncoding:NSISOLatin1StringEncoding];
    NSString *dispositionUTF8 = [[NSString alloc] initWithData:dispositionBytes encoding:NSUTF8StringEncoding];
    require([dispositionUTF8 isEqualToString:@"attachment; filename=\"a b+中文.bin\""],
            @"decoded UTF-8 filename in Content-Disposition");
    require([response[@"body"] isEqualToData:named], @"encoded name download bytes");

    // 4. 参数与路径校验。
    expectTextError(port, @"GET", @"/download_file", nil, nil, 400,
                    @"Missing required query parameter: path", @"missing path parameter");
    expectTextError(port, @"GET", @"/download_file?path=", nil, nil, 400,
                    @"Missing required query parameter: path", @"empty path parameter");
    expectTextError(port, @"GET", @"/download_file?path=relative.txt", nil, nil, 400,
                    @"path must be an absolute path", @"relative path rejected");
    expectTextError(port, @"GET", downloadTarget([gDownloadDir stringByAppendingPathComponent:@"nope.bin"]),
                    nil, nil, 404, @"File not found", @"missing file is 404");
    expectTextError(port, @"GET", downloadTarget(gDownloadDir), nil, nil, 404,
                    @"path is a directory", @"directory rejected");
    NSString *fifoPath = [gDownloadDir stringByAppendingPathComponent:@"named.fifo"];
    require(mkfifo(fifoPath.fileSystemRepresentation, 0600) == 0, @"mkfifo fixture");
    expectTextError(port, @"GET", downloadTarget(fifoPath), nil, nil, 404,
                    @"path is not a regular file", @"FIFO rejected without blocking");
    if (geteuid() != 0) {
        NSString *lockedPath = tempFile(gDownloadDir, @"locked.bin", [@"secret" dataUsingEncoding:NSUTF8StringEncoding]);
        require(chmod(lockedPath.fileSystemRepresentation, 0000) == 0, @"chmod 000 fixture");
        expectTextError(port, @"GET", downloadTarget(lockedPath), nil, nil, 404,
                        @"File is not readable", @"unreadable file is 404");
        require(chmod(lockedPath.fileSystemRepresentation, 0644) == 0, @"restore fixture mode");
    }

    // 5. Content-Disposition 头注入防护：文件名中的引号、CR、LF、反斜杠被替换为下划线。
    NSString *evilName = @"evil\"\r\nX-Injected: yes\\name.txt";
    NSString *evilPath = tempFile(gDownloadDir, evilName, [@"safe" dataUsingEncoding:NSUTF8StringEncoding]);
    response = httpCall(port, @"GET", downloadTarget(evilPath), nil, nil, gToken);
    require(statusOf(response) == 200, @"injection-name file still downloadable");
    require(response[@"headers"][@"x-injected"] == nil, @"no injected response header");
    require([response[@"headers"][@"content-disposition"] isEqualToString:
             @"attachment; filename=\"evil___X-Injected: yes_name.txt\""],
            [NSString stringWithFormat:@"sanitized filename header: %@", response[@"headers"][@"content-disposition"]]);
    require([response[@"body"] isEqualToData:[@"safe" dataUsingEncoding:NSUTF8StringEncoding]], @"sanitized name body");

    // 6. 越狱根解析：gJbroot 前缀存在时优先读取前缀下文件；清除后回落真实路径。
    NSString *jbroot = [gTempRoot stringByAppendingPathComponent:@"jbroot"];
    NSString *virtualDir = @"/usr/share/od-transfer-fixture";
    NSString *jbDir = [[jbroot stringByAppendingString:virtualDir] stringByStandardizingPath];
    [[NSFileManager defaultManager] createDirectoryAtPath:jbDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *jbData = [@"rootless payload" dataUsingEncoding:NSUTF8StringEncoding];
    tempFile(jbDir, @"payload.bin", jbData);
    NSString *virtualPath = [virtualDir stringByAppendingPathComponent:@"payload.bin"];
    gJbroot = jbroot;
    response = httpCall(port, @"GET", downloadTarget(virtualPath), nil, nil, gToken);
    require(statusOf(response) == 200, [NSString stringWithFormat:@"jbroot download: %@", bodyText(response)]);
    require([response[@"body"] isEqualToData:jbData], @"jbroot-prefixed file content");
    gJbroot = nil;
    response = httpCall(port, @"GET", downloadTarget(virtualPath), nil, nil, gToken);
    require(statusOf(response) == 404, @"without jbroot prefix the virtual path is absent on host");
}

int main(void) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        gTempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"odmcp-transfer-%@", [[NSUUID UUID] UUIDString]]];
        gUploadDir = [gTempRoot stringByAppendingPathComponent:@"uploads"];
        gDownloadDir = [gTempRoot stringByAppendingPathComponent:@"downloads"];
        [fm createDirectoryAtPath:gDownloadDir withIntermediateDirectories:YES attributes:nil error:NULL];
        setenv("ODEBUG_MCP_UPLOAD_DIR", gUploadDir.fileSystemRepresentation, 1);

        [ODRouter sharedRouter].permissionPolicy =
            [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:NO];
        uint16_t port = pickPort();
        ODMCPConfiguration *configuration = [[ODMCPConfiguration alloc] init];
        configuration.port = port;
        configuration.bindAny = NO;
        configuration.serverName = @"OpenDebug";
        configuration.version = @"1.0-transfer-test";
        configuration.tokenProvider = ^NSString * _Nullable(void) {
            return gToken;
        };
        configuration.remoteCatalogProvider = ^NSArray<NSDictionary<NSString *, id> *> * _Nullable(BOOL refresh) {
            (void)refresh;
            return @[];
        };
        configuration.remoteExecutor = ^ODResult * _Nullable(ODRequest *request, ODRisk risk) {
            (void)request;
            (void)risk;
            return [ODResult error:ODCodeNotFound message:@"transfer test has no capabilities"];
        };
        NSError *error = nil;
        BOOL started = ODMCPStartServer(configuration, &error);
        require(started, [NSString stringWithFormat:@"server start: %@", error.localizedDescription ?: @"unknown"]);

        testAuthAndMethods(port);
        testUploadValidation(port);
        testUploadSuccess(port);
        testDownload(port);

        printf("MCP_TRANSFER_OK\n");
        [fm removeItemAtPath:gTempRoot error:NULL];
    }
    return 0;
}
