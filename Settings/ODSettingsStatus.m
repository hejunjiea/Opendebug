#import "ODSettingsStatus.h"
#import "ODSettingsLocalization.h"

#import <CoreFoundation/CoreFoundation.h>
#import <math.h>

NSString * const ODSettingsPreferencesDomain = @"com.tanyou.opendebug.settings";
NSString * const ODSettingsStatusDomain = @"com.tanyou.opendebug.status";
NSString * const ODSettingsAllowViewKey = @"allowView";
NSString * const ODSettingsAllowControlKey = @"allowControl";
NSString * const ODSettingsAllowSystemKey = @"allowSystem";
NSString * const ODSettingsTokenKey = @"debugAuthToken";
NSString * const ODSettingsWLANKey = @"debugBindAll";
NSString * const ODSettingsSafeModeKey = @"safeMode";
NSString * const ODSettingsSafeModeFlagPath = @"/var/mobile/.eksafemode";
NSString * const ODSettingsSafeModeOnNotification = @"com.tanyou.opendebug.safemode.on";
NSString * const ODSettingsSafeModeOffNotification = @"com.tanyou.opendebug.safemode.off";

static NSString * const ODSettingsDefaultToken = @"opendebug";
static NSString * const ODSettingsGroupScreen = @"屏幕与界面";
static NSString * const ODSettingsGroupButtons = @"按键与输入";
static NSString * const ODSettingsGroupApps = @"应用与剪贴板";
static NSString * const ODSettingsGroupDevice = @"设备与系统";
static NSString * const ODSettingsGroupFiles = @"文件与安装";

@interface ODSettingsCapabilityInfo () {
    NSString *_rawTitle;
    NSString *_rawSummary;
    NSString *_rawGroupName;
}
@end

@implementation ODSettingsCapabilityInfo

- (instancetype)initWithName:(NSString *)name
                       title:(NSString *)title
                     summary:(NSString *)summary
                   groupName:(NSString *)groupName
                    riskName:(NSString *)riskName {
    self = [super init];
    if (self) {
        _name = [name copy];
        // 目录只构建一次；保存原文，读取属性时再按当前语言查表。
        _rawTitle = [title copy];
        _rawSummary = [summary copy];
        _rawGroupName = [groupName copy];
        _riskName = [riskName copy];
    }
    return self;
}

- (NSString *)title {
    return ODSettingsLocalized(_rawTitle);
}

- (NSString *)summary {
    return ODSettingsLocalized(_rawSummary);
}

- (NSString *)groupName {
    return ODSettingsLocalized(_rawGroupName);
}

@end

@interface ODSettingsGroupInfo () {
    NSString *_rawName;
}
@end

@implementation ODSettingsGroupInfo

- (instancetype)initWithName:(NSString *)name
                capabilities:(NSArray<ODSettingsCapabilityInfo *> *)capabilities {
    self = [super init];
    if (self) {
        _rawName = [name copy];
        _capabilities = [capabilities copy] ?: @[];
    }
    return self;
}

- (NSString *)name {
    return ODSettingsLocalized(_rawName);
}

@end

@implementation ODSettingsCapabilityStatusInfo

- (instancetype)initWithCapability:(ODSettingsCapabilityInfo *)capability
                             state:(ODSettingsCapabilityState)state {
    self = [super init];
    if (self) {
        _capability = capability;
        _state = state;
        switch (state) {
            case ODSettingsCapabilityStateEnabled:
                _stateTitle = ODSettingsLocalized(@"可用");
                break;
            case ODSettingsCapabilityStateDisabled:
                _stateTitle = ODSettingsLocalized(@"未开启");
                break;
            case ODSettingsCapabilityStateUnsupported:
            default:
                _stateTitle = ODSettingsLocalized(@"未支持");
                break;
        }
    }
    return self;
}

@end

@interface ODSettingsSummary ()
@property (nonatomic, assign, readwrite) ODStatusAvailability availability;
@property (nonatomic, copy, readwrite) NSString *availabilityTitle;
@property (nonatomic, assign, readwrite) BOOL operatorLoaded;
@property (nonatomic, copy, readwrite) NSString *operatorTitle;
@property (nonatomic, copy, readwrite) NSString *version;
@property (nonatomic, assign, readwrite) NSInteger enabledCount;
@property (nonatomic, assign, readwrite) NSInteger totalCount;
@property (nonatomic, copy, readwrite) NSString *connectionTitle;
@property (nonatomic, copy, readwrite) NSArray<ODSettingsCapabilityStatusInfo *> *states;
@end

@implementation ODSettingsSummary

+ (NSString *)titleForAvailability:(ODStatusAvailability)availability {
    switch (availability) {
        case ODStatusAvailabilityRunning: return ODSettingsLocalized(@"运行中");
        case ODStatusAvailabilityNotReady: return ODSettingsLocalized(@"未就绪");
        case ODStatusAvailabilityUnknown: return ODSettingsLocalized(@"未知");
    }
    return ODSettingsLocalized(@"未知");
}

@end

static NSArray<ODSettingsCapabilityInfo *> *ODSettingsBuildCatalog(void) {
    NSArray<NSArray<NSString *> *> *rows = @[
        @[@"tap_screen", @"点击屏幕", @"按坐标点击屏幕", ODSettingsGroupScreen, @"control"],
        @[@"tap_element", @"点击元素", @"按文本或选择器点击界面元素", ODSettingsGroupScreen, @"control"],
        @[@"wait_for_element", @"等待元素出现", @"等待指定界面元素出现", ODSettingsGroupScreen, @"view"],
        @[@"wait_for_disappear", @"等待元素消失", @"等待指定界面元素消失", ODSettingsGroupScreen, @"view"],
        @[@"swipe_screen", @"滑动屏幕", @"按坐标滑动屏幕", ODSettingsGroupScreen, @"control"],
        @[@"get_screen_info", @"屏幕信息", @"读取屏幕方向、尺寸与锁定状态", ODSettingsGroupScreen, @"view"],
        @[@"screenshot", @"截图", @"截取当前屏幕并返回图片", ODSettingsGroupScreen, @"view"],
        @[@"get_ui_elements", @"界面元素", @"获取当前界面的可访问性元素", ODSettingsGroupScreen, @"view"],
        @[@"get_element_at_point", @"点选元素", @"获取指定坐标下的界面元素", ODSettingsGroupScreen, @"view"],
        @[@"ocr_screen", @"屏幕识字", @"识别屏幕中的文字", ODSettingsGroupScreen, @"view"],
        @[@"describe_screen", @"描述屏幕", @"组合界面元素与识字结果描述屏幕", ODSettingsGroupScreen, @"view"],
        @[@"long_press", @"长按", @"长按屏幕坐标", ODSettingsGroupScreen, @"control"],
        @[@"double_tap", @"双击", @"双击屏幕坐标", ODSettingsGroupScreen, @"control"],
        @[@"drag_and_drop", @"拖拽", @"从一个点拖拽到另一个点", ODSettingsGroupScreen, @"control"],

        @[@"press_volume_up", @"音量加键", @"按下物理音量加键", ODSettingsGroupButtons, @"control"],
        @[@"press_volume_down", @"音量减键", @"按下物理音量减键", ODSettingsGroupButtons, @"control"],
        @[@"press_power", @"电源键", @"按下物理电源键", ODSettingsGroupButtons, @"control"],
        @[@"press_home", @"主屏幕键", @"回到主屏幕", ODSettingsGroupButtons, @"control"],
        @[@"wake_and_home", @"唤醒并回主屏", @"唤醒设备并回到主屏幕", ODSettingsGroupButtons, @"control"],
        @[@"toggle_mute", @"切换静音", @"切换设备静音状态", ODSettingsGroupButtons, @"control"],
        @[@"input_text", @"输入文字", @"向当前输入焦点输入文字", ODSettingsGroupButtons, @"control"],
        @[@"type_text", @"键入文字", @"输入文字并支持换行", ODSettingsGroupButtons, @"control"],
        @[@"press_key", @"按键", @"发送回车、退格或组合按键", ODSettingsGroupButtons, @"control"],

        @[@"get_clipboard", @"读取剪贴板", @"读取当前剪贴板内容", ODSettingsGroupApps, @"view"],
        @[@"set_clipboard", @"写入剪贴板", @"设置剪贴板内容", ODSettingsGroupApps, @"control"],
        @[@"launch_app", @"启动 App", @"按 Bundle ID 启动 App", ODSettingsGroupApps, @"control"],
        @[@"kill_app", @"关闭 App", @"终止指定 App 的进程", ODSettingsGroupApps, @"control"],
        @[@"list_apps", @"列出 App", @"列出已安装的 App", ODSettingsGroupApps, @"view"],
        @[@"list_running_apps", @"运行中的 App", @"列出当前运行的 App", ODSettingsGroupApps, @"view"],
        @[@"get_frontmost_app", @"前台 App", @"读取当前前台 App", ODSettingsGroupApps, @"view"],
        @[@"open_url", @"打开链接", @"打开网址或 URL Scheme", ODSettingsGroupApps, @"control"],
        @[@"get_app_info", @"App 信息", @"读取 App 路径、版本与权限", ODSettingsGroupApps, @"view"],

        @[@"get_device_info", @"设备信息", @"读取型号、系统版本与内存信息", ODSettingsGroupDevice, @"view"],
        @[@"run_command", @"执行命令", @"在设备上运行命令并捕获输出", ODSettingsGroupDevice, @"system"],
        @[@"get_brightness", @"读取亮度", @"读取当前屏幕亮度", ODSettingsGroupDevice, @"view"],
        @[@"set_brightness", @"设置亮度", @"设置屏幕亮度", ODSettingsGroupDevice, @"system"],
        @[@"get_volume", @"读取音量", @"读取当前系统音量", ODSettingsGroupDevice, @"view"],
        @[@"set_volume", @"设置音量", @"设置系统音量", ODSettingsGroupDevice, @"system"],

        @[@"install_app", @"安装 App", @"通过统一安装通道安装测试包", ODSettingsGroupFiles, @"system"],
        @[@"uninstall_app", @"卸载 App", @"卸载指定 App", ODSettingsGroupFiles, @"system"],
        @[@"list_dir", @"列出目录", @"读取设备目录内容", ODSettingsGroupFiles, @"system"],
        @[@"read_file", @"读取文件", @"读取设备文件内容", ODSettingsGroupFiles, @"system"],
        @[@"write_file", @"写入文件", @"向设备写入文件内容", ODSettingsGroupFiles, @"system"],
        @[@"get_syslog", @"系统日志", @"读取设备系统日志", ODSettingsGroupFiles, @"system"],
        @[@"get_crash_logs", @"崩溃日志列表", @"列出设备崩溃日志", ODSettingsGroupFiles, @"system"],
        @[@"read_crash_log", @"读取崩溃日志", @"读取指定崩溃日志内容", ODSettingsGroupFiles, @"system"],
    ];
    NSMutableArray<ODSettingsCapabilityInfo *> *catalog = [NSMutableArray array];
    for (NSArray<NSString *> *row in rows) {
        [catalog addObject:[[ODSettingsCapabilityInfo alloc] initWithName:row[0]
                                                                   title:row[1]
                                                                 summary:row[2]
                                                               groupName:row[3]
                                                                riskName:row[4]]];
    }
    return [catalog copy];
}

static NSArray<NSString *> *ODSettingsGroupOrder(void) {
    return @[ODSettingsGroupScreen, ODSettingsGroupButtons, ODSettingsGroupApps,
             ODSettingsGroupDevice, ODSettingsGroupFiles];
}

@implementation ODSettingsStatus

+ (NSArray<ODSettingsCapabilityInfo *> *)allCapabilities {
    static NSArray<ODSettingsCapabilityInfo *> *catalog = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        catalog = ODSettingsBuildCatalog();
    });
    return catalog;
}

+ (NSArray<ODSettingsGroupInfo *> *)groups {
    NSMutableArray<ODSettingsGroupInfo *> *groups = [NSMutableArray array];
    NSArray<ODSettingsCapabilityInfo *> *catalog = [self allCapabilities];
    for (NSString *groupName in ODSettingsGroupOrder()) {
        NSMutableArray<ODSettingsCapabilityInfo *> *items = [NSMutableArray array];
        for (ODSettingsCapabilityInfo *info in catalog) {
            if ([info.groupName isEqualToString:ODSettingsLocalized(groupName)]) {
                [items addObject:info];
            }
        }
        [groups addObject:[[ODSettingsGroupInfo alloc] initWithName:groupName
                                                       capabilities:items]];
    }
    return [groups copy];
}

+ (nullable ODSettingsCapabilityInfo *)capabilityNamed:(NSString *)name {
    if (name.length == 0) {
        return nil;
    }
    for (ODSettingsCapabilityInfo *info in [self allCapabilities]) {
        if ([info.name isEqualToString:name]) {
            return info;
        }
    }
    return nil;
}

+ (NSArray<ODSettingsCapabilityStatusInfo *> *)statesForSnapshot:
    (nullable ODStatusSnapshot *)snapshot
                                                           view:(BOOL)allowView
                                                        control:(BOOL)allowControl
                                                         system:(BOOL)allowSystem {
    return [self statesForSnapshot:snapshot
                              view:allowView
                           control:allowControl
                            system:allowSystem
                               now:[NSDate date]];
}

+ (NSArray<ODSettingsCapabilityStatusInfo *> *)statesForSnapshot:
    (nullable ODStatusSnapshot *)snapshot
                                                           view:(BOOL)allowView
                                                        control:(BOOL)allowControl
                                                         system:(BOOL)allowSystem
                                                            now:(NSDate *)now {
    NSMutableArray<ODSettingsCapabilityStatusInfo *> *unsupported =
        [NSMutableArray arrayWithCapacity:[self allCapabilities].count];
    if (!snapshot || [snapshot availabilityAtDate:now] == ODStatusAvailabilityUnknown) {
        for (ODSettingsCapabilityInfo *info in [self allCapabilities]) {
            [unsupported addObject:[[ODSettingsCapabilityStatusInfo alloc]
                initWithCapability:info state:ODSettingsCapabilityStateUnsupported]];
        }
        return [unsupported copy];
    }
    NSArray<NSDictionary<NSString *, id> *> *computed =
        [ODStatusSnapshot capabilityStatesForCapabilities:snapshot.capabilities ?: @[]
                                                      view:allowView
                                                   control:allowControl
                                                    system:allowSystem];
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *byName =
        [NSMutableDictionary dictionary];
    for (NSDictionary<NSString *, id> *item in computed) {
        NSString *name = item[@"name"];
        if ([name isKindOfClass:[NSString class]] && name.length > 0) {
            byName[name] = item;
        }
    }
    NSMutableArray<ODSettingsCapabilityStatusInfo *> *result = [NSMutableArray array];
    for (ODSettingsCapabilityInfo *info in [self allCapabilities]) {
        NSDictionary<NSString *, id> *item = byName[info.name];
        ODSettingsCapabilityState state = ODSettingsCapabilityStateUnsupported;
        NSString *stateName = item[@"state"];
        if ([stateName isEqualToString:@"enabled"]) {
            state = ODSettingsCapabilityStateEnabled;
        } else if ([stateName isEqualToString:@"disabled"]) {
            state = ODSettingsCapabilityStateDisabled;
        }
        [result addObject:[[ODSettingsCapabilityStatusInfo alloc] initWithCapability:info
                                                                               state:state]];
    }
    return [result copy];
}

+ (ODSettingsSummary *)summaryForSnapshot:(nullable ODStatusSnapshot *)snapshot
                                      now:(NSDate *)now
                                     view:(BOOL)allowView
                                  control:(BOOL)allowControl
                                   system:(BOOL)allowSystem
                                 bindAll:(BOOL)bindAll {
    ODSettingsSummary *summary = [[ODSettingsSummary alloc] init];
    ODStatusAvailability availability = snapshot
        ? [snapshot availabilityAtDate:now] : ODStatusAvailabilityUnknown;
    summary.availability = availability;
    summary.availabilityTitle = availability == ODStatusAvailabilityRunning
        ? ODSettingsLocalized(@"运行中")
        : (availability == ODStatusAvailabilityNotReady ? ODSettingsLocalized(@"未就绪")
                                                        : ODSettingsLocalized(@"未知"));
    summary.operatorLoaded = availability != ODStatusAvailabilityUnknown &&
        snapshot.operatorLoaded;
    if (availability == ODStatusAvailabilityUnknown) {
        summary.operatorTitle = ODSettingsLocalized(@"未知");
    } else {
        summary.operatorTitle = snapshot.operatorLoaded ? ODSettingsLocalized(@"已加载")
                                                        : ODSettingsLocalized(@"未加载");
    }
    summary.version = snapshot.version ?: @"";
    summary.connectionTitle = bindAll ? ODSettingsLocalized(@"WLAN") : ODSettingsLocalized(@"本机");
    summary.states = [self statesForSnapshot:snapshot
                                       view:allowView
                                    control:allowControl
                                     system:allowSystem
                                        now:now];
    NSInteger enabled = 0;
    for (ODSettingsCapabilityStatusInfo *info in summary.states) {
        if (info.state == ODSettingsCapabilityStateEnabled) enabled++;
    }
    summary.enabledCount = enabled;
    summary.totalCount = (NSInteger)summary.states.count;
    return summary;
}

+ (nullable ODStatusSnapshot *)currentSnapshot {
    return [ODStatusStore readSnapshotFromDomain:ODSettingsStatusDomain];
}

+ (ODSettingsSummary *)currentSummaryAtDate:(NSDate *)now {
    return [self summaryForSnapshot:[self currentSnapshot]
                                now:now
                               view:[self boolValueForKey:ODSettingsAllowViewKey defaultValue:YES]
                            control:[self boolValueForKey:ODSettingsAllowControlKey defaultValue:YES]
                             system:[self boolValueForKey:ODSettingsAllowSystemKey defaultValue:NO]
                           bindAll:[self boolValueForKey:ODSettingsWLANKey defaultValue:NO]];
}

+ (BOOL)boolValueForKey:(NSString *)key defaultValue:(BOOL)defaultValue {
    if (key.length == 0) {
        return defaultValue;
    }
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)key, (__bridge CFStringRef)ODSettingsPreferencesDomain);
    if (!value) {
        return defaultValue;
    }
    id object = (__bridge_transfer id)value;
    if (![object isKindOfClass:[NSNumber class]]) {
        return defaultValue;
    }
    return [(NSNumber *)object boolValue];
}

+ (BOOL)setBoolValue:(BOOL)value forKey:(NSString *)key {
    if (key.length == 0) {
        return NO;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             value ? kCFBooleanTrue : kCFBooleanFalse,
                             (__bridge CFStringRef)ODSettingsPreferencesDomain);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)ODSettingsPreferencesDomain);
}

+ (NSInteger)integerValueForKey:(NSString *)key defaultValue:(NSInteger)defaultValue {
    if (key.length == 0) {
        return defaultValue;
    }
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)key, (__bridge CFStringRef)ODSettingsPreferencesDomain);
    if (!value) {
        return defaultValue;
    }
    id object = (__bridge_transfer id)value;
    if ([object isKindOfClass:[NSNumber class]]) {
        double raw = [(NSNumber *)object doubleValue];
        if (isfinite(raw) && floor(raw) == raw &&
            raw >= (double)NSIntegerMin && raw <= (double)NSIntegerMax) {
            return [(NSNumber *)object integerValue];
        }
        return defaultValue;
    }
    if ([object isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)object stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
        if (text.length > 0 && text.length <= 9 &&
            [text rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
            return (NSInteger)[text longLongValue];
        }
    }
    return defaultValue;
}

+ (BOOL)setIntegerValue:(NSInteger)value forKey:(NSString *)key {
    if (key.length == 0) {
        return NO;
    }
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberNSIntegerType, &value);
    if (!number) {
        return NO;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key, number,
                             (__bridge CFStringRef)ODSettingsPreferencesDomain);
    CFRelease(number);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)ODSettingsPreferencesDomain);
}

+ (NSInteger)mcpPort {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)ODPreferencesMCPServicePortKey,
        (__bridge CFStringRef)ODSettingsPreferencesDomain);
    id object = value ? (__bridge_transfer id)value : nil;
    NSDictionary *preferences = object
        ? @{ODPreferencesMCPServicePortKey: object} : @{};
    return (NSInteger)ODPreferencesMCPServicePort(preferences, NULL);
}

+ (NSString *)mcpServiceSummary {
    if (![self boolValueForKey:ODSettingsMCPServiceKey defaultValue:YES]) {
        return ODSettingsLocalized(@"已关闭");
    }
    return ODSettingsLocalizedFormat(@"开启 · %ld", (long)[self mcpPort]);
}

+ (NSString *)currentToken {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)ODSettingsTokenKey,
        (__bridge CFStringRef)ODSettingsPreferencesDomain);
    id object = value ? (__bridge_transfer id)value : nil;
    if ([object isKindOfClass:[NSString class]] && [(NSString *)object length] > 0) {
        return (NSString *)object;
    }
    return ODSettingsDefaultToken;
}

+ (BOOL)saveToken:(NSString *)token {
    NSString *trimmed = [token stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return NO;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)ODSettingsTokenKey,
                             (__bridge CFPropertyListRef)trimmed,
                             (__bridge CFStringRef)ODSettingsPreferencesDomain);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)ODSettingsPreferencesDomain);
}

+ (NSString *)maskedToken:(NSString *)token {
    return token.length > 0 ? @"••••••••" : ODSettingsLocalized(@"未设置");
}

+ (NSString *)injectedAppsSummary {
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("debugInjectedApps"),
        (__bridge CFStringRef)ODSettingsPreferencesDomain);
    id object = value ? (__bridge_transfer id)value : nil;
    if (![object isKindOfClass:[NSArray class]] || [(NSArray *)object count] == 0) {
        return ODSettingsLocalized(@"仅系统 App");
    }
    return ODSettingsLocalizedFormat(@"%lu 个 App", (unsigned long)[(NSArray *)object count]);
}

@end
