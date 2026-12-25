#import "ODChannel.h"
#import <arpa/inet.h>
#import <errno.h>
#import <math.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

NSString * const ODChannelRPCPrefix = @"!__rpc ";
NSString * const ODChannelEndMarker = @"__ODEBUG_END__";
const NSUInteger ODChannelInlineLimit = 256 * 1024;
const NSUInteger ODChannelChunkSize = 96 * 1024;

NSData * _Nullable ODChannelJSONData(id object, NSError **error) {
    if (![NSJSONSerialization isValidJSONObject:object]) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"对象不能序列化为 JSON"}];
        }
        return nil;
    }
    return [NSJSONSerialization dataWithJSONObject:object options:0 error:error];
}

NSString * _Nullable ODChannelJSONString(id object, NSError **error) {
    NSData *data = ODChannelJSONData(object, error);
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

id _Nullable ODChannelJSONObjectFromString(NSString *string, NSError **error) {
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"不是合法 UTF-8"}];
        }
        return nil;
    }
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
}

BOOL ODChannelWriteAll(int fd, const void *bytes, size_t length) {
    const uint8_t *cursor = bytes;
    size_t offset = 0;
    while (offset < length) {
        ssize_t written = write(fd, cursor + offset, length - offset);
        if (written <= 0) {
            if (written < 0 && errno == EINTR) continue;
            return NO;
        }
        offset += (size_t)written;
    }
    return YES;
}

NSDictionary *ODChannelResponseWithResult(NSString *requestID, ODResult *result) {
    NSDictionary *representation = [result dictionaryRepresentation] ?: @{};
    return @{
        @"ok": @([result isSuccess]),
        @"status": representation[@"status"] ?: @(0),
        @"code": representation[@"code"] ?: @(0),
        @"message": representation[@"message"] ?: @"",
        @"payload": representation[@"payload"] ?: @{},
        @"request_id": requestID ?: @"",
    };
}

ODResult *ODChannelResultFromResponse(NSDictionary *response) {
    NSInteger status = [response[@"status"] integerValue];
    NSInteger code = [response[@"code"] integerValue];
    NSString *message = [response[@"message"] isKindOfClass:NSString.class]
        ? response[@"message"] : @"";
    id rawPayload = response[@"payload"];
    NSDictionary *payload = [rawPayload isKindOfClass:NSDictionary.class] ? rawPayload : nil;
    if (status == ODResultStatusOK && [response[@"ok"] boolValue]) {
        return [ODResult okWithPayload:payload message:message];
    }
    if (status == ODResultStatusUnsupported) return [ODResult unsupported:message];
    if (status == ODResultStatusUnknown) return [ODResult unknown:message];
    return [ODResult error:(ODCode)code message:message payload:payload];
}

@interface ODChannelChunkEntry : NSObject
@property (nonatomic, strong) NSData *data;
@property (nonatomic) NSTimeInterval expiresAt;
@end
@implementation ODChannelChunkEntry
@end

@interface ODChannelChunkStore ()
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, strong) NSMutableDictionary<NSString *, ODChannelChunkEntry *> *entries;
@property (nonatomic, strong) NSMutableArray<NSString *> *order;
@end

@implementation ODChannelChunkStore

+ (instancetype)sharedStore {
    static ODChannelChunkStore *store = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        store = [[self alloc] init];
    });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _entries = [NSMutableDictionary dictionary];
        _order = [NSMutableArray array];
    }
    return self;
}

- (void)purgeLocked {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSMutableArray<NSString *> *expired = [NSMutableArray array];
    for (NSString *handle in self.entries) {
        if (self.entries[handle].expiresAt <= now) [expired addObject:handle];
    }
    // 最多保留 32 个句柄；先收回过期项，再按加入顺序淘汰。
    while (self.entries.count - expired.count >= 32 && self.order.count) {
        NSString *oldest = self.order.firstObject;
        [self.order removeObjectAtIndex:0];
        if (self.entries[oldest]) [expired addObject:oldest];
    }
    for (NSString *handle in expired) {
        [self.entries removeObjectForKey:handle];
        [self.order removeObject:handle];
    }
}

- (nullable NSString *)storeJSONString:(NSString *)json ttl:(NSTimeInterval)ttl {
    if (![json isKindOfClass:NSString.class] || json.length == 0) return nil;
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length > 8 * 1024 * 1024) return nil;
    [self.lock lock];
    [self purgeLocked];
    NSString *handle = [[NSUUID UUID] UUIDString];
    ODChannelChunkEntry *entry = [[ODChannelChunkEntry alloc] init];
    entry.data = data;
    entry.expiresAt = [NSDate timeIntervalSinceReferenceDate] + (ttl > 0 ? ttl : 60.0);
    self.entries[handle] = entry;
    [self.order addObject:handle];
    [self.lock unlock];
    return handle;
}

- (nullable NSDictionary *)chunkForHandle:(NSString *)handle
                                   offset:(NSUInteger)offset
                                   length:(NSUInteger)length {
    if (![handle isKindOfClass:NSString.class] || handle.length == 0) return nil;
    [self.lock lock];
    [self purgeLocked];
    ODChannelChunkEntry *entry = self.entries[handle];
    if (!entry) {
        [self.lock unlock];
        return nil;
    }
    NSUInteger total = entry.data.length;
    if (offset > total) offset = total;
    NSUInteger wanted = length > 0 ? length : ODChannelChunkSize;
    if (wanted > ODChannelChunkSize) wanted = ODChannelChunkSize;
    if (wanted > total - offset) wanted = total - offset;
    NSData *chunk = [entry.data subdataWithRange:NSMakeRange(offset, wanted)];
    [self.lock unlock];
    return @{
        @"data": [chunk base64EncodedStringWithOptions:0] ?: @"",
        @"offset": @(offset),
        @"length": @(wanted),
        @"total_length": @(total),
    };
}

- (BOOL)removeHandle:(NSString *)handle {
    if (![handle isKindOfClass:NSString.class]) return NO;
    [self.lock lock];
    BOOL existed = self.entries[handle] != nil;
    [self.entries removeObjectForKey:handle];
    [self.order removeObject:handle];
    [self.lock unlock];
    return existed;
}

- (NSUInteger)handleCount {
    [self.lock lock];
    [self purgeLocked];
    NSUInteger count = self.entries.count;
    [self.lock unlock];
    return count;
}

@end

NSString * _Nullable ODChannelSerializeResponse(NSDictionary *response) {
    NSError *error = nil;
    NSString *json = ODChannelJSONString(response, &error);
    if (!json) return nil;
    if (json.length <= ODChannelInlineLimit) return json;
    NSString *handle = [[ODChannelChunkStore sharedStore] storeJSONString:json ttl:60.0];
    if (!handle) return nil;
    return ODChannelJSONString(@{@"chunk_handle": handle,
                                 @"total_length": @([json lengthOfBytesUsingEncoding:NSUTF8StringEncoding])},
                               &error);
}

NSDictionary * _Nullable ODChannelHandleChunkRequest(NSDictionary *request) {
    if (![request[@"op"] isEqual:@"channel.chunk"]) return nil;
    NSString *handle = [request[@"handle"] isKindOfClass:NSString.class] ? request[@"handle"] : @"";
    NSInteger offset = [request[@"offset"] integerValue];
    NSInteger length = [request[@"length"] integerValue];
    if (offset < 0 || length <= 0) {
        ODResult *bad = [ODResult error:ODCodeInvalidArgument message:@"分块参数无效"];
        return ODChannelResponseWithResult(request[@"request_id"], bad);
    }
    NSDictionary *chunk = [[ODChannelChunkStore sharedStore] chunkForHandle:handle
                                                                     offset:(NSUInteger)offset
                                                                     length:(NSUInteger)length];
    if (!chunk) {
        ODResult *missing = [ODResult error:ODCodeNotFound
                                    message:@"输出句柄不存在或已过期"];
        return ODChannelResponseWithResult(request[@"request_id"], missing);
    }
    ODResult *ok = [ODResult okWithPayload:chunk message:@""];
    return ODChannelResponseWithResult(request[@"request_id"], ok);
}

static NSDictionary *ODChannelCallRaw(uint16_t port,
                                      NSString *token,
                                      NSDictionary *request,
                                      NSTimeInterval timeout,
                                      NSError **error) {
    if (token.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"缺少内部通道令牌"}];
        }
        return nil;
    }
    NSError *jsonError = nil;
    NSString *json = ODChannelJSONString(request, &jsonError);
    if (!json) {
        if (error) *error = jsonError;
        return nil;
    }
    NSString *line = [NSString stringWithFormat:@"AUTH %@ %@%@\n",
                      token, ODChannelRPCPrefix, json];
    NSData *payload = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!payload || payload.length > 60000) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:4
                                     userInfo:@{NSLocalizedDescriptionKey: @"内部请求超过单行上限"}];
        }
        return nil;
    }
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:errno
                                     userInfo:@{NSLocalizedDescriptionKey: @"无法创建内部通道连接"}];
        }
        return nil;
    }
    struct timeval tv;
    tv.tv_sec = (time_t)MAX(1, (long)ceil(timeout > 0 ? timeout : 10.0));
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
        int saved = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"内部通道连接失败（端口 %u，errno=%d）", port, saved]}];
        }
        return nil;
    }
    if (!ODChannelWriteAll(fd, payload.bytes, payload.length)) {
        int saved = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: @"内部请求写入失败"}];
        }
        return nil;
    }
    NSMutableData *buffer = [NSMutableData data];
    char temp[16384];
    NSData *marker = [ODChannelEndMarker dataUsingEncoding:NSUTF8StringEncoding];
    while (1) {
        NSRange found = [buffer rangeOfData:marker
                                    options:0
                                      range:NSMakeRange(0, buffer.length)];
        if (found.location != NSNotFound) break;
        ssize_t n = read(fd, temp, sizeof(temp));
        if (n <= 0) break;
        [buffer appendBytes:temp length:(NSUInteger)n];
        if (buffer.length > 2 * 1024 * 1024) break;
    }
    close(fd);
    NSRange found = [buffer rangeOfData:marker
                                options:0
                                  range:NSMakeRange(0, buffer.length)];
    if (found.location == NSNotFound) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:5
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"内部响应缺少结束标记（已收 %lu 字节）",
                                          (unsigned long)buffer.length]}];
        }
        return nil;
    }
    NSData *body = [buffer subdataWithRange:NSMakeRange(0, found.location)];
    NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    NSRange start = [text rangeOfString:@"{"];
    if (start.location == NSNotFound) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:6
                                     userInfo:@{NSLocalizedDescriptionKey: @"内部响应不是 JSON"}];
        }
        return nil;
    }
    NSString *jsonPart = [text substringFromIndex:start.location];
    id object = ODChannelJSONObjectFromString(jsonPart, error);
    if (![object isKindOfClass:NSDictionary.class]) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:7
                                     userInfo:@{NSLocalizedDescriptionKey: @"内部响应 JSON 解析失败"}];
        }
        return nil;
    }
    return object;
}

NSDictionary * _Nullable ODChannelCallLoopback(uint16_t port,
                                               NSString *token,
                                               NSDictionary *request,
                                               NSTimeInterval timeout,
                                               NSError **error) {
    NSDictionary *response = ODChannelCallRaw(port, token, request, timeout, error);
    if (!response) return nil;
    NSString *handle = [response[@"chunk_handle"] isKindOfClass:NSString.class]
        ? response[@"chunk_handle"] : nil;
    if (!handle) return response;
    NSUInteger total = [response[@"total_length"] unsignedIntegerValue];
    if (total == 0 || total > 16 * 1024 * 1024) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:8
                                     userInfo:@{NSLocalizedDescriptionKey: @"分块输出长度异常"}];
        }
        return nil;
    }
    NSMutableData *assembled = [NSMutableData data];
    while (assembled.length < total) {
        NSUInteger wanted = MIN(ODChannelChunkSize, total - assembled.length);
        NSDictionary *chunkRequest = @{
            @"op": @"channel.chunk",
            @"handle": handle,
            @"offset": @(assembled.length),
            @"length": @(wanted),
        };
        NSDictionary *chunkResponse = ODChannelCallRaw(port, token, chunkRequest,
                                                       timeout, error);
        if (!chunkResponse) return nil;
        if (![chunkResponse[@"ok"] boolValue]) {
            if (error) {
                *error = [NSError errorWithDomain:@"ODChannel"
                                             code:[chunkResponse[@"code"] integerValue]
                                         userInfo:@{NSLocalizedDescriptionKey:
                                             chunkResponse[@"message"] ?: @"分块拉取失败"}];
            }
            return nil;
        }
        NSDictionary *payload = chunkResponse[@"payload"];
        NSString *base64 = [payload[@"data"] isKindOfClass:NSString.class]
            ? payload[@"data"] : @"";
        NSData *chunk = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
        if (!chunk || chunk.length != wanted) {
            if (error) {
                *error = [NSError errorWithDomain:@"ODChannel"
                                             code:9
                                         userInfo:@{NSLocalizedDescriptionKey: @"分块数据不完整"}];
            }
            return nil;
        }
        [assembled appendData:chunk];
    }
    id object = [NSJSONSerialization JSONObjectWithData:assembled options:0 error:error];
    if (![object isKindOfClass:NSDictionary.class]) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:10
                                     userInfo:@{NSLocalizedDescriptionKey: @"重组后的输出 JSON 无效"}];
        }
        return nil;
    }
    return object;
}

NSString * _Nullable ODChannelForwardLegacy(uint16_t port,
                                            NSString *token,
                                            NSString *command,
                                            NSError **error) {
    NSDictionary *response = ODChannelCallLoopback(port, token,
        @{@"op": @"legacy", @"command": command ?: @""}, 10.0, error);
    if (!response) return nil;
    if (![response[@"ok"] boolValue]) {
        if (error) {
            *error = [NSError errorWithDomain:@"ODChannel"
                                         code:[response[@"code"] integerValue]
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         response[@"message"] ?: @"远端命令失败"}];
        }
        return nil;
    }
    NSDictionary *payload = response[@"payload"];
    return [payload isKindOfClass:NSDictionary.class] && [payload[@"output"] isKindOfClass:NSString.class]
        ? payload[@"output"] : @"";
}
