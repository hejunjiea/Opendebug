#import "ODSettingsMCPController.h"

#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "ODSettingsCells.h"
#import "ODSettingsLocalization.h"
#import "ODSettingsStatus.h"

@interface ODSettingsMCPController ()
@property (nonatomic, copy) NSString *pendingPort;
@end

@implementation ODSettingsMCPController

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = ODSettingsLocalized(@"MCP 服务");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = ODSettingsLocalized(@"MCP 服务");
    self.pendingPort = [NSString stringWithFormat:@"%ld", (long)[ODSettingsStatus mcpPort]];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:ODSettingsLocalized(@"保存")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(od_save)];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self od_buildSpecifiers];
    }
    return _specifiers;
}

- (NSMutableArray *)od_buildSpecifiers {
    NSMutableArray *specs = [NSMutableArray array];

    PSSpecifier *serviceGroup = [PSSpecifier emptyGroupSpecifier];
    [serviceGroup setProperty:
        ODSettingsLocalized(
        @"MCP 是 AI 客户端连接手机的统一入口（默认端口 8090，路径 /mcp）。\n"
        @"关闭后 AI 与电脑工具不可用；手动控制台 4321/4322 不受影响。\n"
        @"修改开关或端口后，需重启 odebugd 生效。")
        forKey:@"footerText"];
    [specs addObject:serviceGroup];

    PSSpecifier *enable = [PSSpecifier preferenceSpecifierNamed:@""
                                                         target:nil
                                                            set:nil
                                                            get:nil
                                                         detail:nil
                                                           cell:PSListItemCell
                                                           edit:nil];
    enable.identifier = @"od-mcp-enabled";
    [enable setProperty:[ODSettingsSwitchCell class] forKey:@"cellClass"];
    [enable setProperty:@(66.0) forKey:PSTableCellHeightKey];
    [enable setProperty:ODSettingsLocalized(@"启用 MCP 服务") forKey:@"odTitle"];
    [enable setProperty:ODSettingsLocalized(@"AI 通过 MCP 连接手机；默认开启") forKey:@"odSubtitle"];
    [enable setProperty:@"network" forKey:@"odIcon"];
    [enable setProperty:[UIColor systemBlueColor] forKey:@"odIconColor"];
    [enable setProperty:@(NO) forKey:@"odDestructive"];
    __weak typeof(self) weakSelf = self;
    [enable setProperty:[^BOOL{
        return [ODSettingsStatus boolValueForKey:ODSettingsMCPServiceKey defaultValue:YES];
    } copy] forKey:@"odValue"];
    [enable setProperty:[^(BOOL on){
        [ODSettingsStatus setBoolValue:on forKey:ODSettingsMCPServiceKey];
        [weakSelf reloadSpecifiers];
    } copy] forKey:@"odOnToggle"];
    [specs addObject:enable];

    PSSpecifier *portGroup = [PSSpecifier emptyGroupSpecifier];
    [portGroup setProperty:
        ODSettingsLocalized(
        @"端口范围 1024–65535，默认 8090。\n"
        @"端口被占用时 MCP 不会启动，原因写入 odebugd 日志。\n"
        @"修改端口不影响 4321 插件控制台与 4322 守护进程。")
        forKey:@"footerText"];
    [specs addObject:portGroup];

    PSSpecifier *port = [PSSpecifier preferenceSpecifierNamed:@""
                                                       target:nil
                                                          set:nil
                                                          get:nil
                                                       detail:nil
                                                         cell:PSListItemCell
                                                         edit:nil];
    port.identifier = @"od-mcp-port";
    [port setProperty:[ODSettingsPortCell class] forKey:@"cellClass"];
    [port setProperty:@(48.0) forKey:PSTableCellHeightKey];
    [port setProperty:self.pendingPort forKey:@"odText"];
    [port setProperty:@"8090" forKey:@"odPlaceholder"];
    [port setProperty:[^(NSString *text){
        weakSelf.pendingPort = text ?: @"";
    } copy] forKey:@"odTextChanged"];
    [specs addObject:port];

    return specs;
}

- (void)od_save {
    [self.view endEditing:YES];
    NSString *trimmed = [self.pendingPort stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    BOOL digitsOnly = trimmed.length > 0 && trimmed.length <= 5 &&
        [trimmed rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
    NSInteger port = digitsOnly ? (NSInteger)[trimmed integerValue] : 0;
    if (!digitsOnly || !ODPreferencesPortIsValid(port)) {
        [self od_presentMessageWithTitle:ODSettingsLocalized(@"端口无效")
                                 message:ODSettingsLocalized(@"请输入 1024–65535 之间的整数。当前设置未改动。")];
        return;
    }
    if (![ODSettingsStatus setIntegerValue:port forKey:ODSettingsMCPPortKey]) {
        [self od_presentMessageWithTitle:ODSettingsLocalized(@"保存失败")
                                 message:ODSettingsLocalized(@"写入偏好后同步未确认，请稍后重试。")];
        return;
    }
    self.pendingPort = trimmed;
    [self reloadSpecifiers];
    [self od_presentMessageWithTitle:ODSettingsLocalized(@"已保存")
                             message:ODSettingsLocalized(@"重启 odebugd 后 MCP 将使用新端口。")];
}

- (void)od_presentMessageWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"好")
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
