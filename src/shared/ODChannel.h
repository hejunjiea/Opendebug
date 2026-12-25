#import <Foundation/Foundation.h>
#import <sys/types.h>
#import "ODResult.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ODChannelRPCPrefix;
FOUNDATION_EXPORT NSString * const ODChannelEndMarker;
FOUNDATION_EXPORT const NSUInteger ODChannelInlineLimit;
FOUNDATION_EXPORT const NSUInteger ODChannelChunkSize;

NSData * _Nullable ODChannelJSONData(id object, NSError **error);
NSString * _Nullable ODChannelJSONString(id object, NSError **error);
id _Nullable ODChannelJSONObjectFromString(NSString *string, NSError **error);

NSDictionary *ODChannelResponseWithResult(NSString * _Nullable requestID, ODResult *result);
ODResult *ODChannelResultFromResponse(NSDictionary *response);

/// 把响应编码成单行 JSON；超过内联阈值时把完整 JSON 放进临时分块账本，
/// 返回 {"chunk_handle": "...", "total_length": N}。
NSString * _Nullable ODChannelSerializeResponse(NSDictionary *response);

/// 处理 channel.chunk 请求；不是分块请求时返回 nil。
NSDictionary * _Nullable ODChannelHandleChunkRequest(NSDictionary *request);

BOOL ODChannelWriteAll(int fd, const void *bytes, size_t length);

/// 对 127.0.0.1 的一条 AUTH !__rpc 调用。自动拉取分块并还原完整 JSON。
NSDictionary * _Nullable ODChannelCallLoopback(uint16_t port,
                                               NSString *token,
                                               NSDictionary *request,
                                               NSTimeInterval timeout,
                                               NSError **error);

/// 转发旧控制台命令给持有唯一实现的另一侧，返回纯文本输出。
NSString * _Nullable ODChannelForwardLegacy(uint16_t port,
                                            NSString *token,
                                            NSString *command,
                                            NSError **error);

/// 用于插件/守护进程临时保存大输出。TTL 到期或容量上限时自动清理。
@interface ODChannelChunkStore : NSObject

+ (instancetype)sharedStore;

- (nullable NSString *)storeJSONString:(NSString *)json ttl:(NSTimeInterval)ttl;
- (nullable NSDictionary *)chunkForHandle:(NSString *)handle
                                   offset:(NSUInteger)offset
                                   length:(NSUInteger)length;
- (BOOL)removeHandle:(NSString *)handle;
- (NSUInteger)handleCount;

@end

NS_ASSUME_NONNULL_END
