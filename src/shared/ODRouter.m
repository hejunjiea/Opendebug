#import "ODRouter.h"

#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>

NSString * const ODSettingsPreferencesDomain = @"com.tanyou.opendebug.settings";
NSString * const ODSettingAllowViewKey = @"allowView";
NSString * const ODSettingAllowControlKey = @"allowControl";
NSString * const ODSettingAllowSystemKey = @"allowSystem";

typedef NS_ENUM(NSInteger, ODLedgerState) {
    ODLedgerStateRunning = 0,
    ODLedgerStateCompleted,
    ODLedgerStateTimedOut,
    ODLedgerStateCancelled,
};

@interface ODLedgerRecord : NSObject
@property (nonatomic, copy) NSString *requestID;
@property (nonatomic, copy) NSString *capability;
@property (nonatomic, copy) NSString *fingerprint;
@property (nonatomic, assign) ODLedgerState state;
@property (nonatomic, strong, nullable) ODResult *result;
@property (nonatomic, strong, nullable) ODRequest *request;
@end

@implementation ODLedgerRecord
@end

@implementation ODRequest {
    BOOL _cancelled;
}

- (instancetype)initWithCapability:(NSString *)capability
                            params:(NSDictionary<NSString *, id> *)params
                         requestID:(NSString *)requestID
                             entry:(ODEntry)entry
                           timeout:(NSTimeInterval)timeout {
    self = [super init];
    if (self) {
        _capability = [capability copy];
        _params = [params copy];
        _requestID = [requestID copy];
        _entry = entry;
        _timeout = timeout;
        _cancelled = NO;
    }
    return self;
}

- (BOOL)isCancelled {
    @synchronized (self) {
        return _cancelled;
    }
}

- (void)cancel {
    @synchronized (self) {
        _cancelled = YES;
    }
}

@end

@implementation ODPermissionPolicy

- (instancetype)init {
    self = [super init];
    if (self) {
        _allowView = YES;
        _allowControl = YES;
        _allowSystem = NO;
    }
    return self;
}

+ (instancetype)policyWithAllowView:(BOOL)allowView
                       allowControl:(BOOL)allowControl
                        allowSystem:(BOOL)allowSystem {
    ODPermissionPolicy *policy = [[self alloc] init];
    policy.allowView = allowView;
    policy.allowControl = allowControl;
    policy.allowSystem = allowSystem;
    return policy;
}

static BOOL ODReadBooleanPreference(NSString *key, BOOL defaultValue) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)ODSettingsPreferencesDomain);
    id object = value ? (__bridge_transfer id)value : nil;
    if (!object) {
        // odebugd 以 root 运行时，CFPreferences 的当前用户域不是 mobile；
        // 直接读取设置页写入的 plist，避免 AI 的系统开关始终按默认值处理。
        NSString *filename = [ODSettingsPreferencesDomain stringByAppendingPathExtension:@"plist"];
        NSArray<NSString *> *paths = @[
            [@"/var/mobile/Library/Preferences" stringByAppendingPathComponent:filename],
            [@"/var/root/Library/Preferences" stringByAppendingPathComponent:filename],
        ];
        for (NSString *path in paths) {
            NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:path];
            id candidate = preferences[key];
            if (candidate) {
                object = candidate;
                break;
            }
        }
    }
    if (!object) return defaultValue;
    if ([object respondsToSelector:@selector(boolValue)]) {
        return [object boolValue];
    }
    return defaultValue;
}

+ (instancetype)policyFromPreferences {
    return [self policyWithAllowView:ODReadBooleanPreference(ODSettingAllowViewKey, YES)
                         allowControl:ODReadBooleanPreference(ODSettingAllowControlKey, YES)
                          allowSystem:ODReadBooleanPreference(ODSettingAllowSystemKey, NO)];
}

- (BOOL)allowsRisk:(ODRisk)risk entry:(ODEntry)entry {
    if (entry == ODEntryConsole) {
        return YES;
    }
    switch (risk) {
        case ODRiskView:
            return self.allowView;
        case ODRiskControl:
            return self.allowControl;
        case ODRiskSystem:
            return self.allowSystem;
    }
    return NO;
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    return @{
        ODSettingAllowViewKey: @(self.allowView),
        ODSettingAllowControlKey: @(self.allowControl),
        ODSettingAllowSystemKey: @(self.allowSystem),
    };
}

@end

@interface ODRouter () {
    NSLock *_ledgerLock;
    NSMutableDictionary<NSString *, ODLedgerRecord *> *_ledger;
    NSMutableArray<NSString *> *_ledgerOrder;
    dispatch_queue_t _viewQueue;
    dispatch_queue_t _mutationQueue;
}
- (void)logRequestID:(NSString *)requestID
          capability:(NSString *)capability
              result:(ODResult *)result
             started:(NSTimeInterval)started;
@end

@implementation ODRouter

static BOOL ODRouterRiskFromName(id value, ODRisk *risk) {
    if (![value isKindOfClass:NSString.class]) {
        return NO;
    }
    NSString *name = [(NSString *)value lowercaseString];
    if ([name isEqualToString:@"view"]) {
        if (risk) *risk = ODRiskView;
        return YES;
    }
    if ([name isEqualToString:@"control"]) {
        if (risk) *risk = ODRiskControl;
        return YES;
    }
    if ([name isEqualToString:@"system"]) {
        if (risk) *risk = ODRiskSystem;
        return YES;
    }
    return NO;
}

+ (instancetype)sharedRouter {
    static ODRouter *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[self alloc] initWithPermissionPolicy:[ODPermissionPolicy policyFromPreferences]
                                                 logger:[ODLog sharedLog]];
    });
    return shared;
}

- (instancetype)initWithPermissionPolicy:(ODPermissionPolicy *)policy
                                  logger:(ODLog *)logger {
    self = [super init];
    if (self) {
        _permissionPolicy = policy;
        _logger = logger;
        _ledgerLock = [[NSLock alloc] init];
        _ledger = [NSMutableDictionary dictionary];
        _ledgerOrder = [NSMutableArray array];
        _viewQueue = dispatch_queue_create("com.tanyou.opendebug.router.view",
                                           DISPATCH_QUEUE_CONCURRENT);
        _mutationQueue = dispatch_queue_create("com.tanyou.opendebug.router.mutate",
                                               DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (NSString *)fingerprintForCapability:(NSString *)capability
                                   params:(NSDictionary<NSString *, id> *)params {
    NSDictionary *request = @{@"capability": capability ?: @"", @"params": params ?: @{}};
    NSData *data = [NSJSONSerialization dataWithJSONObject:request
                                                   options:NSJSONWritingSortedKeys
                                                     error:NULL];
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (nullable ODLedgerRecord *)recordForRequestID:(NSString *)requestID {
    [_ledgerLock lock];
    ODLedgerRecord *record = _ledger[requestID];
    [_ledgerLock unlock];
    return record;
}

- (void)addRecord:(ODLedgerRecord *)record {
    [_ledgerLock lock];
    _ledger[record.requestID] = record;
    [_ledgerOrder addObject:record.requestID];
    while (_ledger.count > 256) {
        BOOL removed = NO;
        for (NSString *requestID in [_ledgerOrder copy]) {
            ODLedgerRecord *candidate = _ledger[requestID];
            if (candidate && candidate.state != ODLedgerStateRunning) {
                [_ledger removeObjectForKey:requestID];
                [_ledgerOrder removeObject:requestID];
                removed = YES;
                break;
            }
        }
        if (!removed) {
            break;
        }
    }
    [_ledgerLock unlock];
}

- (void)finishRecord:(ODLedgerRecord *)record
               state:(ODLedgerState)state
              result:(ODResult *)result {
    [_ledgerLock lock];
    if (_ledger[record.requestID] == record && record.state == ODLedgerStateRunning) {
        record.state = state;
        record.result = result;
    }
    [_ledgerLock unlock];
}

- (void)logRequestID:(NSString *)requestID
          capability:(NSString *)capability
              result:(ODResult *)result
             started:(NSTimeInterval)started {
    NSTimeInterval durationMs = ([NSDate timeIntervalSinceReferenceDate] - started) * 1000.0;
    [self.logger logRequestID:requestID
                   capability:capability ?: @""
                       result:result
                   durationMs:durationMs];
}

- (ODResult *)executeRequest:(ODRequest *)request {
    NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];
    if (![request isKindOfClass:[ODRequest class]]) {
        return [ODResult error:ODCodeInvalidArgument message:@"请求对象无效"];
    }
    NSString *requestID = request.requestID.length > 0
        ? request.requestID
        : [[NSUUID UUID] UUIDString];
    NSString *capability = request.capability ?: @"";

    ODCapabilityDescriptor *descriptor = [ODCapabilityRegistry capabilityNamed:capability];
    NSDictionary<NSString *, id> *schema = descriptor.schema;
    ODRisk risk = descriptor.risk;
    BOOL remote = NO;
    if (!descriptor) {
        NSDictionary<NSString *, id> *remoteDescriptor =
            self.remoteDescriptorProvider ? self.remoteDescriptorProvider(capability) : nil;
        if (![remoteDescriptor isKindOfClass:NSDictionary.class]) {
            ODResult *failure = [ODResult error:ODCodeNotFound
                                        message:[NSString stringWithFormat:@"未知能力: %@", capability]];
            [self logRequestID:requestID capability:capability result:failure started:started];
            return failure;
        }
        if (!ODRouterRiskFromName(remoteDescriptor[@"risk"], &risk) ||
            ![remoteDescriptor[@"schema"] isKindOfClass:NSDictionary.class]) {
            ODResult *failure = [ODResult error:ODCodeUnknown message:@"远端能力描述无效"];
            [self logRequestID:requestID capability:capability result:failure started:started];
            return failure;
        }
        schema = remoteDescriptor[@"schema"];
        remote = YES;
    }

    NSString *validationError = nil;
    if (![ODCapabilityRegistry validateParams:request.params
                                againstSchema:schema
                                        error:&validationError]) {
        ODResult *failure = [ODResult error:ODCodeInvalidArgument
                                    message:validationError ?: @"参数不合法"];
        [self logRequestID:requestID capability:capability result:failure started:started];
        return failure;
    }

    NSString *fingerprint = [self fingerprintForCapability:capability params:request.params];
    if (!fingerprint) {
        ODResult *failure = [ODResult error:ODCodeInvalidArgument message:@"参数无法序列化"];
        [self logRequestID:requestID capability:capability result:failure started:started];
        return failure;
    }

    ODLedgerRecord *existing = [self recordForRequestID:requestID];
    if (existing) {
        if (![existing.fingerprint isEqualToString:fingerprint]) {
            ODResult *failure = [ODResult error:ODCodeConflict
                                        message:@"请求编号已用于不同参数"];
            [self logRequestID:requestID capability:capability result:failure started:started];
            return failure;
        }
        if (existing.state == ODLedgerStateRunning) {
            ODResult *failure = [ODResult error:ODCodeConflict message:@"相同请求正在处理"];
            [self logRequestID:requestID capability:capability result:failure started:started];
            return failure;
        }
        ODResult *cached = existing.result ?: [ODResult unknown:@"请求结果未知"];
        [self logRequestID:requestID capability:capability result:cached started:started];
        return cached;
    }

    if (![self.permissionPolicy allowsRisk:risk entry:request.entry]) {
        ODResult *failure = [ODResult error:ODCodePermissionDenied
                                    message:@"当前权限开关不允许此操作"];
        [self logRequestID:requestID capability:capability result:failure started:started];
        return failure;
    }

    ODLedgerRecord *record = [[ODLedgerRecord alloc] init];
    record.requestID = requestID;
    record.capability = capability;
    record.fingerprint = fingerprint;
    record.state = ODLedgerStateRunning;
    record.request = request;
    [self addRecord:record];

    if (request.isCancelled) {
        ODResult *cancelled = [ODResult error:ODCodeCancelled message:@"请求已取消"];
        [self finishRecord:record state:ODLedgerStateCancelled result:cancelled];
        [self logRequestID:requestID capability:capability result:cancelled started:started];
        return cancelled;
    }

    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block ODResult *handlerResult = nil;
    dispatch_queue_t queue = risk == ODRiskView ? _viewQueue : _mutationQueue;
    dispatch_async(queue, ^{
        if (request.isCancelled) {
            handlerResult = [ODResult error:ODCodeCancelled message:@"请求已取消"];
            dispatch_semaphore_signal(semaphore);
            return;
        }
        ODResult *result = nil;
        if (remote) {
            result = self.remoteCapabilityExecutor
                ? self.remoteCapabilityExecutor(request, risk)
                : [ODResult error:ODCodeUnavailable message:@"远端能力执行器未配置"];
        } else {
            result = descriptor.handler(request.params, request);
        }
        handlerResult = result ?: [ODResult error:ODCodeUnknown message:@"处理函数没有返回"];
        dispatch_semaphore_signal(semaphore);
    });

    NSTimeInterval timeout = request.timeout;
    if (!isfinite(timeout) || timeout <= 0) {
        timeout = 30.0;
    } else if (timeout > 86400.0) {
        timeout = 86400.0;
    }
    int64_t timeoutNanoseconds = (int64_t)(timeout * (double)NSEC_PER_SEC);
    long waitResult = dispatch_semaphore_wait(
        semaphore, dispatch_time(DISPATCH_TIME_NOW, timeoutNanoseconds));
    if (waitResult != 0) {
        [request cancel];
        ODResult *timeoutResult = [ODResult error:ODCodeTimeout message:@"请求超时"];
        [self finishRecord:record state:ODLedgerStateTimedOut result:timeoutResult];
        [self logRequestID:requestID capability:capability result:timeoutResult started:started];
        return timeoutResult;
    }

    ODResult *result = handlerResult ?: [ODResult error:ODCodeUnknown message:@"处理函数没有返回"];
    ODLedgerState state = (result.code == ODCodeCancelled && request.isCancelled)
        ? ODLedgerStateCancelled
        : ODLedgerStateCompleted;
    [self finishRecord:record state:state result:result];
    [self logRequestID:requestID capability:capability result:result started:started];
    return result;
}

- (ODResult *)executeCapability:(NSString *)capability
                         params:(NSDictionary<NSString *, id> *)params
                      requestID:(nullable NSString *)requestID
                          entry:(ODEntry)entry
                        timeout:(NSTimeInterval)timeout {
    ODRequest *request = [[ODRequest alloc] initWithCapability:capability
                                                       params:params ?: @{}
                                                    requestID:requestID ?: @""
                                                        entry:entry
                                                      timeout:timeout];
    return [self executeRequest:request];
}

- (void)cancelRequestID:(NSString *)requestID {
    if (requestID.length == 0) {
        return;
    }
    ODLedgerRecord *record = [self recordForRequestID:requestID];
    [record.request cancel];
}

- (void)resetLedger {
    [_ledgerLock lock];
    [_ledger removeAllObjects];
    [_ledgerOrder removeAllObjects];
    [_ledgerLock unlock];
}

- (NSArray<NSDictionary<NSString *, id> *> *)ledgerSnapshot {
    [_ledgerLock lock];
    NSMutableArray<NSDictionary<NSString *, id> *> *snapshot = [NSMutableArray array];
    for (NSString *requestID in _ledgerOrder) {
        ODLedgerRecord *record = _ledger[requestID];
        if (!record) {
            continue;
        }
        NSString *state = @"running";
        switch (record.state) {
            case ODLedgerStateRunning: state = @"running"; break;
            case ODLedgerStateCompleted: state = @"completed"; break;
            case ODLedgerStateTimedOut: state = @"timed_out"; break;
            case ODLedgerStateCancelled: state = @"cancelled"; break;
        }
        [snapshot addObject:@{
            @"request_id": record.requestID ?: @"",
            @"capability": record.capability ?: @"",
            @"state": state,
            @"result": record.result ? record.result.dictionaryRepresentation : [NSNull null],
        }];
    }
    NSArray<NSDictionary<NSString *, id> *> *copy = [snapshot copy];
    [_ledgerLock unlock];
    return copy;
}

@end
