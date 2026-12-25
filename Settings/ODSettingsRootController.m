#import "ODSettingsRootController.h"

#import <CoreFoundation/CoreFoundation.h>
#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "ODSettingsCapabilitiesController.h"
#import "ODSettingsCells.h"
#import "ODSettingsHelpController.h"
#import "ODSettingsLocalization.h"
#import "ODSettingsLogClient.h"
#import "ODSettingsLogsController.h"
#import "ODSettingsMCPController.h"
#import "ODSettingsStatus.h"
#import "ODSettingsTokenController.h"
#import "Vendor/AltList/TANOpenDebugAltListController.h"

@interface ODSettingsRootController ()
@property (nonatomic, strong, nullable) ODStatusSnapshot *od_statusSnapshot;
@property (nonatomic, assign) NSUInteger od_statusRefreshGeneration;
@end

@implementation ODSettingsRootController

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = @"OpenDebug";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"OpenDebug";
    if (self.table && !self.table.refreshControl) {
        UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
        [refresh addTarget:self action:@selector(od_refresh)
          forControlEvents:UIControlEventValueChanged];
        self.table.refreshControl = refresh;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL flagExists = [[NSFileManager defaultManager]
        fileExistsAtPath:ODSettingsSafeModeFlagPath];
    if ([ODSettingsStatus boolValueForKey:ODSettingsSafeModeKey defaultValue:NO] != flagExists) {
        [ODSettingsStatus setBoolValue:flagExists forKey:ODSettingsSafeModeKey];
    }
    [self od_reloadSpecifiers];
    [self od_requestStatusRefresh];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self od_buildSpecifiers];
    }
    return _specifiers;
}

- (void)od_reloadSpecifiers {
    _specifiers = [self od_buildSpecifiers];
    [self reloadSpecifiers];
}

- (void)od_refresh {
    [self od_requestStatusRefresh];
}

- (void)od_requestStatusRefresh {
    self.od_statusRefreshGeneration++;
    NSUInteger generation = self.od_statusRefreshGeneration;
    NSString *token = [ODSettingsStatus currentToken];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Settings must never synchronously read the status persisted by
        // another process. The daemon answers from its own memory.
        NSDictionary *dictionary = [ODSettingsLogClient statusSnapshotWithToken:token
            port:ODSettingsLogClientDefaultPort timeout:2.0 error:nil];
        ODStatusSnapshot *snapshot = dictionary
            ? [ODStatusSnapshot snapshotFromDictionary:dictionary] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            ODSettingsRootController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.od_statusRefreshGeneration != generation) return;
            strongSelf.od_statusSnapshot = snapshot;
            [strongSelf od_reloadSpecifiers];
            [strongSelf.table.refreshControl endRefreshing];
        });
    });
}

static PSSpecifier *ODSettingsCellSpecifier(Class cellClass,
                                            NSString *identifier,
                                            CGFloat height) {
    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:@""
                                                       target:nil
                                                          set:nil
                                                          get:nil
                                                       detail:nil
                                                         cell:PSListItemCell
                                                         edit:nil];
    spec.identifier = identifier;
    [spec setProperty:cellClass forKey:@"cellClass"];
    [spec setProperty:@(height) forKey:PSTableCellHeightKey];
    return spec;
}

static PSSpecifier *ODSettingsGroup(NSString *name, NSString *footer) {
    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:ODSettingsLocalized(name ?: @"")];
    if (footer.length > 0) {
        [group setProperty:ODSettingsLocalized(footer) forKey:@"footerText"];
    }
    return group;
}

- (PSSpecifier *)od_switchSpecifierWithTitle:(NSString *)title
                                    subtitle:(NSString *)subtitle
                                        icon:(NSString *)icon
                                       color:(UIColor *)color
                                         key:(NSString *)key
                                defaultValue:(BOOL)defaultValue
                                   destructive:(BOOL)destructive {
    // Two-line localized subtitles need 42 points of label height below the
    // title. Keep the row tall enough so English descriptions are not clipped.
    PSSpecifier *spec = ODSettingsCellSpecifier([ODSettingsSwitchCell class], key, 76.0);
    [spec setProperty:title forKey:@"odTitle"];
    [spec setProperty:subtitle forKey:@"odSubtitle"];
    [spec setProperty:icon forKey:@"odIcon"];
    [spec setProperty:color forKey:@"odIconColor"];
    [spec setProperty:@(destructive) forKey:@"odDestructive"];
    __weak typeof(self) weakSelf = self;
    [spec setProperty:[^BOOL{
        return [ODSettingsStatus boolValueForKey:key defaultValue:defaultValue];
    } copy] forKey:@"odValue"];
    [spec setProperty:[^(BOOL on){
        [weakSelf od_switchChangedForKey:key on:on];
    } copy] forKey:@"odOnToggle"];
    return spec;
}

- (PSSpecifier *)od_linkSpecifierWithTitle:(NSString *)title
                                  subtitle:(NSString *)subtitle
                                      icon:(NSString *)icon
                                     color:(UIColor *)color
                                      value:(NSString *)value
                               detailClass:(Class)detailClass {
    // Link rows share the two-line subtitle treatment with switch rows.
    PSSpecifier *spec = ODSettingsCellSpecifier([ODSettingsLinkCell class], title, 76.0);
    // PSListController only routes a detail row when its specifier has a target.
    // Keep the root controller as that owner so every link opens its detail class.
    spec.target = self;
    spec.cellType = PSLinkCell;
    [spec setProperty:title forKey:@"odTitle"];
    [spec setProperty:subtitle forKey:@"odSubtitle"];
    [spec setProperty:icon forKey:@"odIcon"];
    [spec setProperty:color forKey:@"odIconColor"];
    [spec setProperty:value ?: @"" forKey:@"odValue"];
    [spec setProperty:@(detailClass != nil) forKey:@"odDisclosure"];
    if (detailClass) {
        spec.detailControllerClass = detailClass;
    }
    return spec;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = [self specifierAtIndex:[self indexForIndexPath:indexPath]];
    Class detailClass = spec.detailControllerClass;
    if (!detailClass) {
        [super tableView:tableView didSelectRowAtIndexPath:indexPath];
        return;
    }
    UIViewController *controller = [[detailClass alloc] init];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (controller) {
        [self.navigationController pushViewController:controller animated:YES];
    }
}

- (NSMutableArray *)od_buildSpecifiers {
    NSMutableArray *specs = [NSMutableArray array];
    ODSettingsSummary *summary = [ODSettingsStatus summaryForSnapshotAtDate:self.od_statusSnapshot
                                                                        now:[NSDate date]];

    [specs addObject:[PSSpecifier emptyGroupSpecifier]];
    PSSpecifier *statusSpec = ODSettingsCellSpecifier([ODSettingsStatusCell class],
                                                      @"od-status", 132.0);
    [statusSpec setProperty:summary forKey:@"odSummary"];
    [specs addObject:statusSpec];

    [specs addObject:ODSettingsGroup(@"AI 与电脑工具",
        @"只控制 AI 与电脑工具；手动输入到控制台的命令不受这三个开关影响。")];
    [specs addObject:[self od_switchSpecifierWithTitle:@"查看手机"
        subtitle:@"截图、界面元素、设备与应用信息"
            icon:@"eye.fill"
           color:[UIColor systemBlueColor]
             key:ODSettingsAllowViewKey
    defaultValue:YES
     destructive:NO]];
    [specs addObject:[self od_switchSpecifierWithTitle:@"操作手机"
        subtitle:@"点击、滑动、输入、打开或关闭 App"
            icon:@"hand.tap.fill"
           color:[UIColor systemGreenColor]
             key:ODSettingsAllowControlKey
    defaultValue:YES
     destructive:NO]];
    [specs addObject:[self od_switchSpecifierWithTitle:@"系统管理"
        subtitle:@"文件读写、安装卸载、命令执行"
            icon:@"gearshape.2.fill"
           color:[UIColor systemOrangeColor]
             key:ODSettingsAllowSystemKey
    defaultValue:NO
     destructive:NO]];

    [specs addObject:ODSettingsGroup(@"功能", nil)];
    [specs addObject:[self od_linkSpecifierWithTitle:@"全部功能"
        subtitle:@"查看 46 个 AI 与电脑工具的三态"
            icon:@"square.grid.2x2.fill"
           color:[UIColor systemPurpleColor]
           value:[NSString stringWithFormat:@"%ld/%ld",
                  (long)summary.enabledCount, (long)summary.totalCount]
     detailClass:[ODSettingsCapabilitiesController class]]];

    [specs addObject:ODSettingsGroup(@"连接与调试", nil)];
    [specs addObject:[self od_linkSpecifierWithTitle:@"MCP 服务"
        subtitle:@"AI 连接手机的开关与监听端口"
            icon:@"network"
           color:[UIColor systemBlueColor]
           value:[ODSettingsStatus mcpServiceSummary]
     detailClass:[ODSettingsMCPController class]]];
    [specs addObject:[self od_linkSpecifierWithTitle:@"运行日志"
        subtitle:@"查看、导出或清理 odebugd 日志"
            icon:@"doc.text.fill"
           color:[UIColor systemGrayColor]
           value:@""
     detailClass:[ODSettingsLogsController class]]];
    [specs addObject:[self od_switchSpecifierWithTitle:@"WLAN 直连"
        subtitle:@"4321/4322/8090 监听局域网，访问都需要令牌"
            icon:@"wifi"
           color:[UIColor systemBlueColor]
             key:ODSettingsWLANKey
    defaultValue:NO
     destructive:NO]];
    NSString *maskedToken = [ODSettingsStatus maskedToken:[ODSettingsStatus currentToken]];
    [specs addObject:[self od_linkSpecifierWithTitle:@"调试令牌"
        subtitle:@"修改后按现有流程生效"
            icon:@"key.fill"
           color:[UIColor systemOrangeColor]
           value:maskedToken
     detailClass:[ODSettingsTokenController class]]];
    [specs addObject:[self od_linkSpecifierWithTitle:@"调试目标应用"
        subtitle:@"选择需要注入 OpenDebug 的 App"
            icon:@"app.badge.fill"
           color:[UIColor colorWithRed:0.35 green:0.34 blue:0.84 alpha:1.0]
           value:[ODSettingsStatus injectedAppsSummary]
     detailClass:[TANOpenDebugAltListController class]]];

    [specs addObject:ODSettingsGroup(@"安全与恢复", nil)];
    [specs addObject:[self od_switchSpecifierWithTitle:@"安全模式"
        subtitle:@"禁用全部插件并重启 SpringBoard，可随时退出"
            icon:@"exclamationmark.triangle.fill"
           color:[UIColor systemRedColor]
             key:ODSettingsSafeModeKey
    defaultValue:NO
     destructive:YES]];

    NSString *version = [[NSBundle bundleForClass:[self class]]
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    [specs addObject:ODSettingsGroup(@"帮助与关于", nil)];
    [specs addObject:[self od_linkSpecifierWithTitle:@"使用说明"
        subtitle:@"连接、命令速查、排错与安全须知"
            icon:@"questionmark.circle.fill"
           color:[UIColor systemGrayColor]
           value:version.length > 0 ? [NSString stringWithFormat:@"v%@", version] : @""
     detailClass:[ODSettingsHelpController class]]];

    return specs;
}

- (void)od_switchChangedForKey:(NSString *)key on:(BOOL)on {
    if ([key isEqualToString:ODSettingsSafeModeKey]) {
        [self od_handleSafeModeSwitchOn:on];
        return;
    }
    if ([key isEqualToString:ODSettingsAllowSystemKey] && on) {
        [self od_presentConfirmWithTitle:@"开启系统管理？"
                                 message:@"将允许 AI 与电脑工具读写文件、安装卸载应用并执行命令。仅需要时开启。"
                            confirmTitle:@"开启"
                             destructive:YES
                              completion:^(BOOL confirmed) {
            if (confirmed) {
                [ODSettingsStatus setBoolValue:YES forKey:key];
            }
            [self od_reloadSpecifiers];
        }];
        return;
    }
    if ([key isEqualToString:ODSettingsWLANKey] && on) {
        NSString *message = ODSettingsLocalized(@"4321/4322/8090 将监听局域网；任何拿到令牌的人都能访问。请只在可信网络开启。");
        if ([[ODSettingsStatus currentToken] isEqualToString:@"opendebug"]) {
            message = [message stringByAppendingString:
                ODSettingsLocalized(@"\n\n当前仍是默认令牌 opendebug：WLAN 直连不会生效（已自动降级为仅本机）。请先改成自定义令牌。")];
        }
        [self od_presentConfirmWithTitle:@"开启 WLAN 直连？"
                                 message:message
                            confirmTitle:@"开启"
                             destructive:NO
                              completion:^(BOOL confirmed) {
            if (confirmed) {
                [ODSettingsStatus setBoolValue:YES forKey:key];
            }
            [self od_reloadSpecifiers];
        }];
        return;
    }
    [ODSettingsStatus setBoolValue:on forKey:key];
    [self od_reloadSpecifiers];
}

- (void)od_handleSafeModeSwitchOn:(BOOL)on {
    // Settings App 是 mobile 进程，写不了容器外标记；保留原有流程：
    // 这里只写偏好并通知 SpringBoard 里的插件，由插件写/删标记并重启。
    [ODSettingsStatus setBoolValue:on forKey:ODSettingsSafeModeKey];
    NSString *title = on ? @"进入安全模式？" : @"退出安全模式？";
    NSString *message = on
        ? @"将写入 /var/mobile/.eksafemode 并重启 SpringBoard，所有越狱插件停止注入。\n\n退出办法（安全模式下设置页可能打不开）：打开 Filza 或 DFTerminal，执行\nrm -f /var/mobile/.eksafemode && sbreload"
        : @"将删除 /var/mobile/.eksafemode 并重启 SpringBoard，恢复插件注入。";
    [self od_presentConfirmWithTitle:title
                             message:message
                        confirmTitle:on ? @"进入" : @"退出"
                         destructive:on
                          completion:^(BOOL confirmed) {
        if (confirmed) {
            CFStringRef notification = (__bridge CFStringRef)(on
                ? ODSettingsSafeModeOnNotification : ODSettingsSafeModeOffNotification);
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                                 notification, NULL, NULL, YES);
            [self od_reloadSpecifiers];
        } else {
            BOOL actual = [[NSFileManager defaultManager]
                fileExistsAtPath:ODSettingsSafeModeFlagPath];
            [ODSettingsStatus setBoolValue:actual forKey:ODSettingsSafeModeKey];
            [self od_reloadSpecifiers];
        }
    }];
}

- (void)od_presentConfirmWithTitle:(NSString *)title
                           message:(NSString *)message
                      confirmTitle:(NSString *)confirmTitle
                       destructive:(BOOL)destructive
                        completion:(void (^)(BOOL confirmed))completion {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:ODSettingsLocalized(title ?: @"")
                         message:ODSettingsLocalized(message ?: @"")
                 preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) {
        if (completion) completion(NO);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(confirmTitle ?: @"")
                                              style:destructive ? UIAlertActionStyleDestructive
                                                                : UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        if (completion) completion(YES);
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)od_presentMessageWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:ODSettingsLocalized(title ?: @"")
                         message:ODSettingsLocalized(message ?: @"")
                 preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"好")
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
