// AX 会话与纯数据查询层；可注入后端在宿主验证，不依赖 UIKit。
#import <Foundation/Foundation.h>
#import "ODAXRuntime.h"
#import "ODRouter.h"

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSArray<NSDictionary *> *ODAXCompactElements(NSArray<NSDictionary *> *nodes, NSDictionary *bounds);
FOUNDATION_EXPORT NSArray<NSDictionary *> *ODAXMatchingElements(NSArray<NSDictionary *> *elements, NSDictionary *params);
FOUNDATION_EXPORT NSDictionary *ODAXElementSummary(NSDictionary *element);
FOUNDATION_EXPORT NSString *ODAXClassifyElementType(id _Nullable value);
FOUNDATION_EXPORT BOOL ODAXElementTypeIsClickable(NSString * _Nullable type);

@interface ODAXSession : NSObject
+ (instancetype)sharedSession;
- (instancetype)initWithBackend:(id<ODAXBackend>)backend idleTimeout:(NSTimeInterval)seconds;
/// 整个等待持有一次 lease，避免每轮启停 AX。所有 acquire 均必须在 finally 中 release。
- (BOOL)acquire:(NSString * _Nullable * _Nullable)error;
- (void)releaseLease;
- (nullable NSArray<NSDictionary *> *)queryForRequest:(nullable ODRequest *)request
                                              error:(NSString * _Nullable * _Nullable)error;
- (NSDictionary *)diagnostics;
/// 同步恢复，仅在没有 lease 时生效；用于停机与离线测试。
- (void)restoreIfIdle;
@end
NS_ASSUME_NONNULL_END
