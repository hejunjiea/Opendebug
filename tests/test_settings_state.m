#import <Foundation/Foundation.h>

#import "ODSettingsStatus.h"

static void ODCheck(BOOL condition, NSString *message) {
    if (!condition) {
        fprintf(stderr, "FAIL: %s\n", message.UTF8String);
        exit(1);
    }
}

static ODSettingsCapabilityState ODStateFor(NSArray<ODSettingsCapabilityStatusInfo *> *states,
                                            NSString *name) {
    for (ODSettingsCapabilityStatusInfo *info in states) {
        if ([info.capability.name isEqualToString:name]) {
            return info.state;
        }
    }
    return (ODSettingsCapabilityState)-1;
}

static void ODTestCatalog(void) {
    NSArray<ODSettingsCapabilityInfo *> *catalog = [ODSettingsStatus allCapabilities];
    ODCheck(catalog.count == 46, @"能力目录应覆盖 46 个合同工具");

    NSMutableSet<NSString *> *names = [NSMutableSet set];
    NSInteger viewCount = 0;
    NSInteger controlCount = 0;
    NSInteger systemCount = 0;
    for (ODSettingsCapabilityInfo *info in catalog) {
        ODCheck(info.name.length > 0, @"能力名不能为空");
        ODCheck(![names containsObject:info.name], @"能力名不能重复");
        [names addObject:info.name];
        ODCheck(info.title.length > 0 && info.summary.length > 0, @"能力标题和说明不能为空");
        ODCheck(info.groupName.length > 0, @"能力分组不能为空");
        if ([info.riskName isEqualToString:@"view"]) {
            viewCount++;
        } else if ([info.riskName isEqualToString:@"control"]) {
            controlCount++;
        } else if ([info.riskName isEqualToString:@"system"]) {
            systemCount++;
        } else {
            ODCheck(NO, @"能力风险档位必须为 view/control/system");
        }
    }
    ODCheck(viewCount > 0 && controlCount > 0 && systemCount > 0, @"三档权限都应有工具");

    NSArray<NSString *> *expectedGroups = @[
        @"屏幕与界面", @"按键与输入", @"应用与剪贴板", @"设备与系统", @"文件与安装"
    ];
    NSArray<ODSettingsGroupInfo *> *groups = [ODSettingsStatus groups];
    ODCheck(groups.count == expectedGroups.count, @"应保留五个能力分组");
    NSUInteger total = 0;
    for (NSUInteger i = 0; i < groups.count; i++) {
        ODCheck([groups[i].name isEqualToString:expectedGroups[i]], @"分组顺序应稳定");
        ODCheck(groups[i].capabilities.count > 0, @"分组不能为空");
        total += groups[i].capabilities.count;
    }
    ODCheck(total == catalog.count, @"分组应完整覆盖能力目录");

    ODSettingsCapabilityInfo *tap = [ODSettingsStatus capabilityNamed:@"tap_screen"];
    ODSettingsCapabilityInfo *shot = [ODSettingsStatus capabilityNamed:@"screenshot"];
    ODSettingsCapabilityInfo *command = [ODSettingsStatus capabilityNamed:@"run_command"];
    ODCheck(tap != nil && [tap.riskName isEqualToString:@"control"], @"tap_screen 应由操作权限控制");
    ODCheck(shot != nil && [shot.riskName isEqualToString:@"view"], @"screenshot 应由查看权限控制");
    ODCheck(command != nil && [command.riskName isEqualToString:@"system"], @"run_command 应由系统权限控制");
    ODCheck([ODSettingsStatus capabilityNamed:@""] == nil, @"空能力名应查不到");
    ODCheck([ODSettingsStatus capabilityNamed:@"missing_tool"] == nil, @"未知能力应查不到");
}

static NSArray<NSDictionary<NSString *, id> *> *ODTestCapabilities(void) {
    return @[
        @{@"name": @"tap_screen", @"risk": @"control", @"available": @YES},
        @{@"name": @"screenshot", @"risk": @"view", @"available": @YES},
        @{@"name": @"run_command", @"risk": @"system", @"available": @YES},
        @{@"name": @"get_ui_elements", @"risk": @"view", @"available": @NO},
        @{@"name": @"swipe_screen", @"risk": @"control"},
    ];
}

static void ODTestStatesAndSummary(void) {
    NSDate *now = [NSDate date];
    NSArray<NSDictionary<NSString *, id> *> *capabilities = ODTestCapabilities();
    ODStatusSnapshot *snapshot = [ODStatusSnapshot snapshotWithUpdatedAt:now
                                                             capabilities:capabilities
                                                           operatorLoaded:YES
                                                                  version:@"1.0.203"];

    NSArray<ODSettingsCapabilityStatusInfo *> *states =
        [ODSettingsStatus statesForSnapshot:snapshot
                                       view:YES
                                    control:NO
                                     system:NO
                                        now:now];
    ODCheck(states.count == 46, @"状态列表应覆盖全部合同工具");
    ODCheck(ODStateFor(states, @"screenshot") == ODSettingsCapabilityStateEnabled,
            @"查看权限打开时截图应可用");
    ODCheck(ODStateFor(states, @"tap_screen") == ODSettingsCapabilityStateDisabled,
            @"操作权限关闭时点击应显示未开启");
    ODCheck(ODStateFor(states, @"run_command") == ODSettingsCapabilityStateDisabled,
            @"系统权限关闭时命令应显示未开启");
    ODCheck(ODStateFor(states, @"get_ui_elements") == ODSettingsCapabilityStateUnsupported,
            @"快照标记不可用的工具应显示未支持");
    ODCheck(ODStateFor(states, @"swipe_screen") == ODSettingsCapabilityStateDisabled,
            @"未显式提供 available 时按可用工具处理但仍受权限控制");

    NSArray<ODSettingsCapabilityStatusInfo *> *onlySystem =
        [ODSettingsStatus statesForSnapshot:snapshot
                                       view:NO
                                    control:NO
                                     system:YES
                                        now:now];
    ODCheck(ODStateFor(onlySystem, @"tap_screen") == ODSettingsCapabilityStateDisabled,
            @"操作权限关闭时即使系统权限打开也不能点击");
    ODCheck(ODStateFor(onlySystem, @"screenshot") == ODSettingsCapabilityStateDisabled,
            @"查看权限关闭时不能截图");
    ODCheck(ODStateFor(onlySystem, @"run_command") == ODSettingsCapabilityStateEnabled,
            @"系统权限打开时命令应可用");

    NSArray<ODSettingsCapabilityStatusInfo *> *none =
        [ODSettingsStatus statesForSnapshot:snapshot view:NO control:NO system:NO now:now];
    NSInteger noneEnabled = 0;
    for (ODSettingsCapabilityStatusInfo *info in none) {
        if (info.state == ODSettingsCapabilityStateEnabled) {
            noneEnabled++;
        }
    }
    ODCheck(noneEnabled == 0, @"三档权限全关时不能有可用工具");

    ODSettingsSummary *running = [ODSettingsStatus summaryForSnapshot:snapshot
                                                                  now:now
                                                                 view:YES
                                                              control:NO
                                                               system:NO
                                                              bindAll:NO];
    ODCheck(running.availability == ODStatusAvailabilityRunning, @"新鲜状态应为运行中");
    ODCheck([running.availabilityTitle isEqualToString:@"运行中"], @"运行中标题应稳定");
    ODCheck(running.operatorLoaded && [running.operatorTitle isEqualToString:@"已加载"],
            @"操作员加载状态应正确");
    ODCheck([running.version isEqualToString:@"1.0.203"], @"版本应来自快照");
    ODCheck([running.connectionTitle isEqualToString:@"本机"], @"默认连接方式应为本机");
    ODCheck(running.enabledCount == 1 && running.totalCount == 46,
            @"可用数量应按当前权限与能力计算");

    ODSettingsSummary *wlan = [ODSettingsStatus summaryForSnapshot:snapshot
                                                               now:now
                                                              view:YES
                                                           control:NO
                                                            system:NO
                                                           bindAll:YES];
    ODCheck([wlan.connectionTitle isEqualToString:@"WLAN"], @"WLAN 开关应反映在连接方式上");

    ODStatusSnapshot *notReady = [ODStatusSnapshot snapshotWithUpdatedAt:now
                                                             capabilities:capabilities
                                                           operatorLoaded:NO
                                                                  version:nil];
    ODSettingsSummary *notReadySummary =
        [ODSettingsStatus summaryForSnapshot:notReady
                                         now:now
                                        view:YES
                                     control:YES
                                      system:NO
                                     bindAll:NO];
    ODCheck(notReadySummary.availability == ODStatusAvailabilityNotReady,
            @"未加载操作员时状态应为未就绪");
    ODCheck([notReadySummary.availabilityTitle isEqualToString:@"未就绪"],
            @"未就绪标题应稳定");
    ODCheck(!notReadySummary.operatorLoaded &&
            [notReadySummary.operatorTitle isEqualToString:@"未加载"],
            @"未就绪时操作员应显示未加载");

    ODStatusSnapshot *stale = [ODStatusSnapshot snapshotWithUpdatedAt:
        [now dateByAddingTimeInterval:-20.0]
                                                          capabilities:capabilities
                                                        operatorLoaded:YES
                                                               version:@"1.0.203"];
    ODSettingsSummary *staleSummary =
        [ODSettingsStatus summaryForSnapshot:stale now:now view:YES control:YES system:YES bindAll:NO];
    ODCheck(staleSummary.availability == ODStatusAvailabilityUnknown,
            @"过期快照状态应为未知");
    ODCheck([staleSummary.availabilityTitle isEqualToString:@"未知"], @"未知标题应稳定");
    ODCheck([staleSummary.operatorTitle isEqualToString:@"未知"],
            @"过期快照的操作员状态应为未知");
    ODCheck(staleSummary.enabledCount == 0 && staleSummary.totalCount == 46,
            @"过期快照不能继续显示旧的能力为可用");

    ODSettingsSummary *empty = [ODSettingsStatus summaryForSnapshot:nil
                                                               now:now
                                                              view:YES
                                                           control:YES
                                                            system:YES
                                                           bindAll:NO];
    ODCheck(empty.availability == ODStatusAvailabilityUnknown &&
            empty.enabledCount == 0 && empty.totalCount == 46,
            @"没有状态快照时应为未知且无可用工具");
}

static void ODTestLabelsAndDefaults(void) {
    ODSettingsCapabilityInfo *info = [ODSettingsStatus capabilityNamed:@"screenshot"];
    ODSettingsCapabilityStatusInfo *enabled =
        [[ODSettingsCapabilityStatusInfo alloc] initWithCapability:info
                                                             state:ODSettingsCapabilityStateEnabled];
    ODSettingsCapabilityStatusInfo *disabled =
        [[ODSettingsCapabilityStatusInfo alloc] initWithCapability:info
                                                             state:ODSettingsCapabilityStateDisabled];
    ODSettingsCapabilityStatusInfo *unsupported =
        [[ODSettingsCapabilityStatusInfo alloc] initWithCapability:info
                                                             state:ODSettingsCapabilityStateUnsupported];
    ODCheck([enabled.stateTitle isEqualToString:@"可用"], @"启用状态标题应为可用");
    ODCheck([disabled.stateTitle isEqualToString:@"未开启"], @"关闭状态标题应为未开启");
    ODCheck([unsupported.stateTitle isEqualToString:@"未支持"], @"不可用状态标题应为未支持");

    ODCheck([[ODSettingsStatus maskedToken:@"secret"] isEqualToString:@"••••••••"],
            @"令牌应始终打码");
    ODCheck([[ODSettingsStatus maskedToken:@""] isEqualToString:@"未设置"],
            @"空令牌应提示未设置");
    ODCheck(![ODSettingsStatus saveToken:@""], @"空令牌不能保存");
    ODCheck(![ODSettingsStatus saveToken:@"   \n"], @"空白令牌不能保存");
    ODCheck([ODSettingsStatus boolValueForKey:@"" defaultValue:YES], @"空键应返回默认值");

    ODCheck([ODSettingsPreferencesDomain isEqualToString:@"com.tanyou.opendebug.settings"],
            @"偏好域必须与现有插件一致");
    ODCheck([ODSettingsStatusDomain isEqualToString:@"com.tanyou.opendebug.status"],
            @"状态域必须与现有插件一致");
    ODCheck([ODSettingsTokenKey isEqualToString:@"debugAuthToken"], @"令牌键不能改变");
    ODCheck([ODSettingsSafeModeKey isEqualToString:@"safeMode"], @"安全模式键不能改变");
    ODCheck([ODSettingsSafeModeFlagPath isEqualToString:@"/var/mobile/.eksafemode"],
            @"安全模式标记路径不能改变");
    ODCheck([ODSettingsSafeModeOnNotification isEqualToString:@"com.tanyou.opendebug.safemode.on"],
            @"安全模式开启通知不能改变");
    ODCheck([ODSettingsSafeModeOffNotification isEqualToString:@"com.tanyou.opendebug.safemode.off"],
            @"安全模式关闭通知不能改变");
}

int main(void) {
    @autoreleasepool {
        ODTestCatalog();
        ODTestStatesAndSummary();
        ODTestLabelsAndDefaults();
        printf("设置页状态/目录/三态测试通过\n");
    }
    return 0;
}
