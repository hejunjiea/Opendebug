#import <Foundation/Foundation.h>
#import "ODCapability.h"
#import "ODLog.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ODSettingsPreferencesDomain;
FOUNDATION_EXPORT NSString * const ODSettingAllowViewKey;
FOUNDATION_EXPORT NSString * const ODSettingAllowControlKey;
FOUNDATION_EXPORT NSString * const ODSettingAllowSystemKey;

/// 请求从哪个入口进入。旧控制台按令牌信任，不受三档开关影响。
typedef NS_ENUM(NSInteger, ODEntry) {
    ODEntryConsole = 0,
    ODEntryMCP,
    ODEntryComputer,
};

/// 远端（另一进程）能力目录：返回 name/risk/summary/schema；未找到返回 nil。
/// 只负责提供描述，权限校验、参数校验、排队与账本仍由 ODRouter 统一处理。
typedef NSDictionary<NSString *, id> * _Nullable (^ODRemoteDescriptorProvider)(NSString *capability);

/// 远端执行器：负责把已经过 ODRouter 校验与排队的请求交给插件。
typedef ODResult * _Nullable (^ODRemoteCapabilityExecutor)(ODRequest *request, ODRisk risk);

/// 请求上下文。解析旧命令的薄壳与能力处理函数都接收同一个对象。
@interface ODRequest : NSObject

@property (nonatomic, copy, readonly) NSString *capability;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *params;
@property (nonatomic, copy, readonly) NSString *requestID;
@property (nonatomic, readonly) ODEntry entry;
@property (nonatomic, readonly) NSTimeInterval timeout;
@property (nonatomic, readonly, getter=isCancelled) BOOL cancelled;

- (instancetype)initWithCapability:(NSString *)capability
                            params:(NSDictionary<NSString *, id> *)params
                         requestID:(NSString *)requestID
                             entry:(ODEntry)entry
                           timeout:(NSTimeInterval)timeout NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// 协作式取消；处理函数可检查 isCancelled 并尽早返回 ODCodeCancelled。
- (void)cancel;

@end

/// 三档权限策略。默认“查看/操作开、系统管理关”。
@interface ODPermissionPolicy : NSObject

@property (nonatomic) BOOL allowView;
@property (nonatomic) BOOL allowControl;
@property (nonatomic) BOOL allowSystem;

+ (instancetype)policyWithAllowView:(BOOL)allowView
                       allowControl:(BOOL)allowControl
                        allowSystem:(BOOL)allowSystem;

/// 从 com.tanyou.opendebug.settings 读取 allowView / allowControl / allowSystem。
+ (instancetype)policyFromPreferences;

- (BOOL)allowsRisk:(ODRisk)risk entry:(ODEntry)entry;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;

@end

/// 唯一的流程入口：权限 → 串行/并发队列 → 请求编号账本（同号同参复用，
/// 同号异参拒绝，超时不重放）→ 处理函数 → 统一日志。
@interface ODRouter : NSObject

+ (instancetype)sharedRouter;

- (instancetype)initWithPermissionPolicy:(ODPermissionPolicy *)policy
                                  logger:(ODLog *)logger NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, strong) ODPermissionPolicy *permissionPolicy;
@property (nonatomic, strong, readonly) ODLog *logger;

/// 可选：当本进程没有登记某能力时，从远端目录解析描述并执行。
/// 远端能力仍经过同一套权限检查、参数校验、串行队列和幂等账本。
@property (nonatomic, copy, nullable) ODRemoteDescriptorProvider remoteDescriptorProvider;
@property (nonatomic, copy, nullable) ODRemoteCapabilityExecutor remoteCapabilityExecutor;

/// 解析请求并同步等待结果。调用线程不应是主线程；耗时上限由 request.timeout 控制。
- (ODResult *)executeRequest:(ODRequest *)request;

- (ODResult *)executeCapability:(NSString *)capability
                         params:(NSDictionary<NSString *, id> *)params
                      requestID:(nullable NSString *)requestID
                          entry:(ODEntry)entry
                        timeout:(NSTimeInterval)timeout;

/// 仅标记请求为取消；不强制终止正在执行的 handler。
- (void)cancelRequestID:(NSString *)requestID;

/// 清空内存账本（测试/重启用）。
- (void)resetLedger;

/// 账本的只读快照，按加入顺序。
- (NSArray<NSDictionary<NSString *, id> *> *)ledgerSnapshot;

@end

NS_ASSUME_NONNULL_END
