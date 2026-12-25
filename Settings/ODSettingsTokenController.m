#import "ODSettingsTokenController.h"

#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "ODSettingsCells.h"
#import "ODSettingsLocalization.h"
#import "ODSettingsStatus.h"

@interface ODSettingsTokenController ()
@property (nonatomic, copy) NSString *pendingToken;
@end

@implementation ODSettingsTokenController

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = ODSettingsLocalized(@"调试令牌");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = ODSettingsLocalized(@"调试令牌");
    self.pendingToken = [ODSettingsStatus currentToken];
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
    PSSpecifier *group = [PSSpecifier emptyGroupSpecifier];
    [group setProperty:
        ODSettingsLocalized(
        @"令牌用于 4321 插件控制台、4322 odebugd 与 8090 MCP。\n"
        @"修改后需重启 SpringBoard，odebugd 也要重启才读取新令牌；留空不会保存。")
        forKey:@"footerText"];
    [specs addObject:group];

    PSSpecifier *token = [PSSpecifier preferenceSpecifierNamed:@""
                                                        target:nil
                                                           set:nil
                                                           get:nil
                                                        detail:nil
                                                          cell:PSListItemCell
                                                          edit:nil];
    token.identifier = @"od-token";
    [token setProperty:[ODSettingsTokenCell class] forKey:@"cellClass"];
    [token setProperty:@(48.0) forKey:PSTableCellHeightKey];
    [token setProperty:[ODSettingsStatus currentToken] forKey:@"odText"];
    [token setProperty:@YES forKey:@"odSecure"];
    [token setProperty:ODSettingsLocalized(@"调试令牌") forKey:@"odPlaceholder"];
    __weak typeof(self) weakSelf = self;
    [token setProperty:[^(NSString *text){
        weakSelf.pendingToken = text ?: @"";
    } copy] forKey:@"odTextChanged"];
    [specs addObject:token];
    return specs;
}

- (void)od_save {
    [self.view endEditing:YES];
    NSString *trimmed = [self.pendingToken stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        [self od_presentMessageWithTitle:ODSettingsLocalized(@"令牌不能为空")
                                 message:ODSettingsLocalized(@"请输入非空令牌后再保存。当前令牌未改动。")];
        return;
    }
    if (![ODSettingsStatus saveToken:trimmed]) {
        [self od_presentMessageWithTitle:ODSettingsLocalized(@"保存失败")
                                 message:ODSettingsLocalized(@"写入偏好后同步未确认，请稍后重试。")];
        return;
    }
    self.pendingToken = trimmed;
    [self od_presentMessageWithTitle:ODSettingsLocalized(@"已保存")
                             message:ODSettingsLocalized(@"重启 SpringBoard 和 odebugd 后新令牌生效。")];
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
