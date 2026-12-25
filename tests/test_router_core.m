#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <unistd.h>

#import "ODRouter.h"
#import "ODPath.h"
#import "ODStatusSnapshot.h"

static void ODCheck(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static NSInteger gViewCount = 0;
static NSInteger gControlCount = 0;
static NSInteger gSystemCount = 0;
static NSInteger gCount = 0;
static NSInteger gSlowCount = 0;

static ODResult *ODUnitView(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    (void)request;
    gViewCount++;
    return [ODResult okWithPayload:@{@"kind": @"view"} message:nil];
}

static ODResult *ODUnitControl(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    (void)request;
    gControlCount++;
    return [ODResult okWithPayload:@{@"kind": @"control"} message:nil];
}

static ODResult *ODUnitSystem(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    (void)request;
    gSystemCount++;
    return [ODResult okWithPayload:@{@"kind": @"system"} message:nil];
}

static ODResult *ODUnitCount(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    (void)request;
    gCount++;
    return [ODResult okWithPayload:@{@"count": @(gCount)} message:nil];
}

static ODResult *ODUnitSlow(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)request;
    gSlowCount++;
    NSInteger ms = [params[@"value"] integerValue];
    if (ms > 0) {
        usleep((useconds_t)(ms * 1000));
    }
    return [ODResult okWithPayload:@{@"count": @(gSlowCount)} message:nil];
}

static ODResult *ODUnitCancel(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (!request.isCancelled && [[NSDate date] compare:deadline] == NSOrderedAscending) {
        usleep(10000);
    }
    if (request.isCancelled) {
        return [ODResult error:ODCodeCancelled message:@"已取消"];
    }
    return [ODResult error:ODCodeTimeout message:@"处理函数超时"];
}

static NSObject *ODUnitToken(void) {
    static NSObject *token = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        token = [[NSObject alloc] init];
    });
    return token;
}

static NSInteger gActive = 0;
static NSInteger gMaxActive = 0;
static NSInteger gMutateCount = 0;

static ODResult *ODUnitMutate(NSDictionary<NSString *, id> *params, ODRequest *request) {
    (void)params;
    (void)request;
    @synchronized (ODUnitToken()) {
        gActive++;
        if (gActive > gMaxActive) {
            gMaxActive = gActive;
        }
    }
    usleep(80000);
    @synchronized (ODUnitToken()) {
        gMutateCount++;
        gActive--;
    }
    return [ODResult ok];
}

OD_CAPABILITY(@"unit_view", OD_RISK_VIEW, @"单测查看能力", OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"), ODUnitView);
OD_CAPABILITY(@"unit_control", OD_RISK_CONTROL, @"单测操作能力", OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"), ODUnitControl);
OD_CAPABILITY(@"unit_system", OD_RISK_SYSTEM, @"单测系统管理能力", OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"), ODUnitSystem);
OD_CAPABILITY(@"unit_count", OD_RISK_VIEW, @"单测计数能力", OD_SCHEMA(@"{\"type\":\"object\",\"required\":[\"value\"],\"properties\":{\"value\":{\"type\":\"integer\"}},\"additionalProperties\":false}"), ODUnitCount);
OD_CAPABILITY(@"unit_slow", OD_RISK_VIEW, @"单测超时能力", OD_SCHEMA(@"{\"type\":\"object\",\"required\":[\"value\"],\"properties\":{\"value\":{\"type\":\"integer\"}},\"additionalProperties\":false}"), ODUnitSlow);
OD_CAPABILITY(@"unit_cancel", OD_RISK_VIEW, @"单测取消能力", OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"), ODUnitCancel);
OD_CAPABILITY(@"unit_mutate", OD_RISK_CONTROL, @"单测串行能力", OD_SCHEMA(@"{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}"), ODUnitMutate);

static ODRouter *ODMakeRouter(ODPermissionPolicy *policy) {
    ODLog *log = [[ODLog alloc] init];
    log.consoleEnabled = NO;
    return [[ODRouter alloc] initWithPermissionPolicy:policy logger:log];
}

static void ODTestPermissions(void) {
    ODPermissionPolicy *policy = [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:NO];
    ODRouter *router = ODMakeRouter(policy);

    ODResult *result = [router executeCapability:@"unit_view" params:@{} requestID:@"perm-view" entry:ODEntryMCP timeout:1];
    ODCheck(result.isSuccess, @"查看能力应允许");
    result = [router executeCapability:@"unit_control" params:@{} requestID:@"perm-control" entry:ODEntryComputer timeout:1];
    ODCheck(result.isSuccess, @"操作能力应允许");
    result = [router executeCapability:@"unit_system" params:@{} requestID:@"perm-system" entry:ODEntryMCP timeout:1];
    ODCheck(result.code == ODCodePermissionDenied, @"系统管理默认应被拒绝");
    result = [router executeCapability:@"unit_system" params:@{} requestID:@"perm-console" entry:ODEntryConsole timeout:1];
    ODCheck(result.isSuccess, @"旧控制台应按令牌信任并允许");
    ODCheck(gViewCount == 1 && gControlCount == 1 && gSystemCount == 1, @"权限拒绝时处理函数不应执行");

    policy.allowSystem = YES;
    result = [router executeCapability:@"unit_system" params:@{} requestID:@"perm-system-open" entry:ODEntryMCP timeout:1];
    ODCheck(result.isSuccess, @"打开系统管理后应允许");
}

static void ODTestValidationAndLedger(void) {
    ODPermissionPolicy *policy = [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:YES];
    ODRouter *router = ODMakeRouter(policy);

    ODResult *result = [router executeCapability:@"unit_count" params:@{} requestID:@"bad-empty" entry:ODEntryMCP timeout:1];
    ODCheck(result.code == ODCodeInvalidArgument, @"缺少必填参数应拒绝");
    ODCheck(gCount == 0, @"参数校验失败时处理函数不应执行");
    result = [router executeCapability:@"unit_count" params:@{@"value": @1, @"extra": @1} requestID:@"bad-extra" entry:ODEntryMCP timeout:1];
    ODCheck(result.code == ODCodeInvalidArgument, @"额外参数应拒绝");
    result = [router executeCapability:@"unit_count" params:@{@"value": @1} requestID:@"bad-type" entry:ODEntryMCP timeout:1];
    ODCheck(result.isSuccess, @"合法参数应执行");
    result = [router executeCapability:@"unit_count" params:@{@"value": @2} requestID:@"bad-type" entry:ODEntryMCP timeout:1];
    ODCheck(result.code == ODCodeConflict, @"同号异参应拒绝");
    ODCheck(gCount == 1, @"同号异参不应重新执行");

    result = [router executeCapability:@"unit_count" params:@{@"value": @2} requestID:@"same-params" entry:ODEntryMCP timeout:1];
    ODCheck(result.isSuccess && gCount == 2, @"首次请求应执行");
    result = [router executeCapability:@"unit_count" params:@{@"value": @2} requestID:@"same-params" entry:ODEntryMCP timeout:1];
    ODCheck(result.isSuccess && gCount == 2, @"同号同参应复用结果");

    result = [router executeCapability:@"unknown_tool" params:@{} requestID:@"unknown" entry:ODEntryMCP timeout:1];
    ODCheck(result.code == ODCodeNotFound, @"未知能力应返回 NotFound");
    ODCheck(router.logger.entries.count > 0, @"每次请求应写入审计日志");
    ODCheck(router.ledgerSnapshot.count >= 2, @"账本应保留已完成请求");
}

static void ODTestTimeoutAndNoReplay(void) {
    ODPermissionPolicy *policy = [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:YES];
    ODRouter *router = ODMakeRouter(policy);
    ODResult *result = [router executeCapability:@"unit_slow"
                                           params:@{@"value": @150}
                                        requestID:@"slow-1"
                                            entry:ODEntryMCP
                                          timeout:0.05];
    ODCheck(result.code == ODCodeTimeout, @"超时应返回 Timeout");
    usleep(250000);
    ODCheck(gSlowCount == 1, @"处理函数只应执行一次");
    result = [router executeCapability:@"unit_slow"
                                 params:@{@"value": @150}
                              requestID:@"slow-1"
                                  entry:ODEntryMCP
                                timeout:0.05];
    ODCheck(result.code == ODCodeTimeout, @"同号同参重试应返回缓存超时结果");
    ODCheck(gSlowCount == 1, @"超时请求不得重放");
    BOOL foundTimedOut = NO;
    for (NSDictionary<NSString *, id> *entry in router.ledgerSnapshot) {
        if ([entry[@"request_id"] isEqualToString:@"slow-1"]) {
            foundTimedOut = [entry[@"state"] isEqualToString:@"timed_out"];
        }
    }
    ODCheck(foundTimedOut, @"账本应记录 timed_out");
}

static void ODTestCancellation(void) {
    ODPermissionPolicy *policy = [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:YES];
    ODRouter *router = ODMakeRouter(policy);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block ODResult *cancelResult = nil;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        cancelResult = [router executeCapability:@"unit_cancel"
                                           params:@{}
                                        requestID:@"cancel-1"
                                            entry:ODEntryMCP
                                          timeout:2];
        dispatch_semaphore_signal(done);
    });
    usleep(50000);
    [router cancelRequestID:@"cancel-1"];
    long wait = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    ODCheck(wait == 0 && cancelResult.code == ODCodeCancelled, @"取消应返回 Cancelled");
    BOOL foundCancelled = NO;
    for (NSDictionary<NSString *, id> *entry in router.ledgerSnapshot) {
        if ([entry[@"request_id"] isEqualToString:@"cancel-1"]) {
            foundCancelled = [entry[@"state"] isEqualToString:@"cancelled"];
        }
    }
    ODCheck(foundCancelled, @"账本应记录 cancelled");
}

static void ODTestSerialMutationQueue(void) {
    ODPermissionPolicy *policy = [ODPermissionPolicy policyWithAllowView:YES allowControl:YES allowSystem:YES];
    ODRouter *router = ODMakeRouter(policy);
    dispatch_semaphore_t done1 = dispatch_semaphore_create(0);
    dispatch_semaphore_t done2 = dispatch_semaphore_create(0);
    __block ODResult *result1 = nil;
    __block ODResult *result2 = nil;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        result1 = [router executeCapability:@"unit_mutate" params:@{} requestID:@"mut-1" entry:ODEntryMCP timeout:2];
        dispatch_semaphore_signal(done1);
    });
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        result2 = [router executeCapability:@"unit_mutate" params:@{} requestID:@"mut-2" entry:ODEntryMCP timeout:2];
        dispatch_semaphore_signal(done2);
    });
    long wait1 = dispatch_semaphore_wait(done1, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    long wait2 = dispatch_semaphore_wait(done2, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    ODCheck(wait1 == 0 && wait2 == 0 && result1.isSuccess && result2.isSuccess, @"两个操作请求应成功");
    ODCheck(gMaxActive == 1, @"操作类请求必须串行执行");
    ODCheck(gMutateCount == 2, @"两个操作请求都应执行");
}

static void ODTestPath(void) {
    NSError *error = nil;
    ODPath *path = [ODPath pathWithDeviceRoot:@"/" jailbreakRoot:@"/var/jb/" error:&error];
    ODCheck(path != nil, @"正常根应初始化成功");
    ODCheck([[path jailbreakPathForGuestPath:@"/usr/bin/foo" error:&error] isEqualToString:@"/var/jb/usr/bin/foo"], @"越狱路径拼接应正确");
    ODCheck([[path devicePathForGuestPath:@"/tmp/a" error:&error] isEqualToString:@"/tmp/a"], @"设备路径拼接应正确");
    ODCheck([[path jailbreakPathForGuestPath:@"/" error:&error] isEqualToString:@"/var/jb"], @"根路径应等于越狱根");
    ODPath *container = [ODPath pathWithDeviceRoot:@"/private/var/mobile/Containers/Data/Application/UUID" jailbreakRoot:@"/" error:&error];
    ODCheck([[container devicePathForGuestPath:@"/Documents/x" error:&error]
             isEqualToString:@"/private/var/mobile/Containers/Data/Application/UUID/Documents/x"], @"容器路径拼接应正确");

    error = nil;
    ODCheck([path jailbreakPathForGuestPath:@"relative" error:&error] == nil, @"相对路径应拒绝");
    ODCheck(error.code == ODPathErrorInvalidGuestPath, @"相对路径错误码应正确");
    error = nil;
    ODCheck([path jailbreakPathForGuestPath:@"/usr/../../etc" error:&error] == nil, @"越界路径应拒绝");
    ODCheck(error.code == ODPathErrorTraversal, @"越界错误码应正确");
    error = nil;
    ODCheck([ODPath pathWithDeviceRoot:@"relative" jailbreakRoot:@"/" error:&error] == nil, @"相对根应拒绝");
    ODCheck(error.code == ODPathErrorInvalidGuestPath, @"根错误码应正确");
}

static void ODTestStatus(void) {
    NSDate *now = [NSDate date];
    NSArray<NSDictionary<NSString *, id> *> *capabilities = @[
        @{@"name": @"tap_screen", @"risk": @"control"},
        @{@"name": @"get_device_info", @"risk": @"view"},
        @{@"name": @"install_deb", @"risk": @"system"},
        @{@"name": @"missing", @"risk": @"view", @"available": @NO},
    ];
    ODStatusSnapshot *snapshot = [ODStatusSnapshot snapshotWithUpdatedAt:now
                                                            capabilities:capabilities
                                                          operatorLoaded:YES
                                                                 version:@"1.0.203"];
    ODCheck([snapshot availabilityAtDate:now] == ODStatusAvailabilityRunning, @"新鲜快照且操作员加载应为运行中");
    ODCheck([snapshot availabilityAtDate:[now dateByAddingTimeInterval:15.0]] == ODStatusAvailabilityRunning, @"恰好 15 秒仍应新鲜");
    ODCheck([snapshot availabilityAtDate:[now dateByAddingTimeInterval:15.01]] == ODStatusAvailabilityUnknown, @"超过 15 秒应为未知");
    ODStatusSnapshot *notReady = [ODStatusSnapshot snapshotWithUpdatedAt:now
                                                           capabilities:@[]
                                                         operatorLoaded:NO
                                                                version:nil];
    ODCheck([notReady availabilityAtDate:now] == ODStatusAvailabilityNotReady, @"未加载操作员应为未就绪");
    ODStatusSnapshot *stale = [ODStatusSnapshot snapshotWithUpdatedAt:[now dateByAddingTimeInterval:-20]
                                                        capabilities:@[]
                                                      operatorLoaded:YES
                                                             version:nil];
    ODCheck([stale availabilityAtDate:now] == ODStatusAvailabilityUnknown, @"过期快照应为未知");
    ODCheck([[ODStatusSnapshot availabilityName:ODStatusAvailabilityRunning] isEqualToString:@"running"], @"状态名称应稳定");

    ODStatusSnapshot *roundTrip = [ODStatusSnapshot snapshotFromDictionary:snapshot.dictionaryRepresentation];
    ODCheck(roundTrip != nil && [roundTrip.version isEqualToString:@"1.0.203"], @"快照字典应可往返");
    ODCheck(roundTrip.capabilities.count == 4 && roundTrip.operatorLoaded, @"快照字段应保留");

    NSArray<NSDictionary<NSString *, id> *> *states =
        [ODStatusSnapshot capabilityStatesForCapabilities:capabilities view:YES control:YES system:NO];
    ODCheck(states.count == 4, @"应输出全部能力状态");
    ODCheck([states[0][@"state"] isEqualToString:@"enabled"], @"操作能力应启用");
    ODCheck([states[1][@"state"] isEqualToString:@"enabled"], @"查看能力应启用");
    ODCheck([states[2][@"state"] isEqualToString:@"disabled"], @"系统能力应关闭");
    ODCheck([states[3][@"state"] isEqualToString:@"unsupported"], @"不可用能力应为 unsupported");

    NSString *domain = [NSString stringWithFormat:@"com.tanyou.opendebug.status.tests.%@",
                        [[NSUUID UUID] UUIDString]];
    // CFPreferences 在宿主机沙箱里会卡在 cfprefsd；真实写入交给插件侧集成测试，
    // 这里只验证字典往返与新鲜度判定。
    (void)domain;
}

int main(void) {
    @autoreleasepool {
        ODTestPermissions();
        ODTestValidationAndLedger();
        ODTestTimeoutAndNoReplay();
        ODTestCancellation();
        ODTestSerialMutationQueue();
        ODTestPath();
        ODTestStatus();
        printf("路由器/路径/状态快照测试通过\n");
    }
    return 0;
}
