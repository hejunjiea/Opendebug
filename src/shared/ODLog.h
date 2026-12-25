#import <Foundation/Foundation.h>
#import "ODResult.h"

NS_ASSUME_NONNULL_BEGIN

/// 一次能力调用的审计记录。只记录请求编号、能力名、结果和耗时，
/// 不记录参数原文，避免把令牌或文件内容写进日志。
@interface ODLogEntry : NSObject

@property (nonatomic, copy, readonly) NSDate *timestamp;
@property (nonatomic, copy, readonly, nullable) NSString *requestID;
@property (nonatomic, copy, readonly) NSString *capability;
@property (nonatomic, readonly) ODResultStatus status;
@property (nonatomic, readonly) ODCode code;
@property (nonatomic, readonly) NSTimeInterval durationMs;
@property (nonatomic, copy, readonly) NSString *message;

- (NSDictionary<NSString *, id> *)dictionaryRepresentation;

@end

@interface ODLog : NSObject

+ (instancetype)sharedLog;

/// 默认 YES。测试或调试时可直接关闭。
@property (nonatomic) BOOL consoleEnabled;

/// 内存中保留的最近记录条数，默认 500，最大 5000。
@property (nonatomic) NSUInteger maxEntries;

- (void)logRequestID:(nullable NSString *)requestID
          capability:(NSString *)capability
              result:(nullable ODResult *)result
          durationMs:(NSTimeInterval)durationMs;

/// 最近记录，按时间从旧到新。
- (NSArray<ODLogEntry *> *)entries;
- (void)clear;

/// 供单测与排错使用的单行格式。
+ (NSString *)formattedLineForEntry:(ODLogEntry *)entry;

@end

NS_ASSUME_NONNULL_END
