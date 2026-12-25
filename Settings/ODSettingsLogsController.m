#import "ODSettingsLogsController.h"

#import "ODSettingsLocalization.h"
#import "ODSettingsLogClient.h"
#import "ODSettingsStatus.h"

@interface ODSettingsLogsController ()
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIButton *clearButton;
@property (nonatomic, strong) UIBarButtonItem *exportButton;
@property (nonatomic, copy, nullable) NSString *loadedText;
@property (nonatomic, assign) BOOL busy;
@end

@implementation ODSettingsLogsController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) self.title = ODSettingsLocalized(@"运行日志");
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.title = ODSettingsLocalized(@"运行日志");
    self.exportButton = [[UIBarButtonItem alloc]
        initWithTitle:ODSettingsLocalized(@"导出")
                style:UIBarButtonItemStylePlain target:self action:@selector(od_exportTapped)];
    self.exportButton.accessibilityLabel = ODSettingsLocalized(@"导出日志文件");
    self.exportButton.enabled = NO;
    self.navigationItem.rightBarButtonItem = self.exportButton;

    self.logView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    self.logView.editable = NO;
    self.logView.selectable = YES;
    self.logView.alwaysBounceVertical = YES;
    self.logView.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    self.logView.textColor = UIColor.labelColor;
    self.logView.font = [UIFont monospacedSystemFontOfSize:12.0 weight:UIFontWeightRegular];
    self.logView.adjustsFontForContentSizeCategory = YES;
    self.logView.textContainerInset = UIEdgeInsetsMake(12.0, 10.0, 12.0, 10.0);
    self.logView.layer.cornerRadius = 10.0;
    self.logView.clipsToBounds = YES;
    self.logView.accessibilityLabel = ODSettingsLocalized(@"运行日志");
    self.logView.text = ODSettingsLocalized(@"正在读取运行日志…");
    [self.view addSubview:self.logView];

    self.clearButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.clearButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.clearButton setTitle:ODSettingsLocalized(@"清理日志") forState:UIControlStateNormal];
    [self.clearButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    [self.clearButton setTitleColor:UIColor.tertiaryLabelColor forState:UIControlStateDisabled];
    self.clearButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    self.clearButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    self.clearButton.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    self.clearButton.layer.cornerRadius = 10.0;
    self.clearButton.accessibilityLabel = ODSettingsLocalized(@"清理日志");
    self.clearButton.enabled = NO;
    [self.clearButton addTarget:self action:@selector(od_clearTapped)
               forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.clearButton];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.logView.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12.0],
        [self.logView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [self.logView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [self.clearButton.topAnchor constraintEqualToAnchor:self.logView.bottomAnchor constant:12.0],
        [self.clearButton.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [self.clearButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [self.clearButton.heightAnchor constraintGreaterThanOrEqualToConstant:48.0],
        [self.clearButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12.0],
    ]];
    [self od_loadLogs];
}

- (void)od_setBusy:(BOOL)busy {
    self.busy = busy;
    self.exportButton.enabled = !busy && self.loadedText.length > 0;
    self.clearButton.enabled = !busy;
    [self od_scrollToTop];
}

- (void)od_scrollToTop {
    if (self.logView.text.length > 0) {
        [self.logView scrollRangeToVisible:NSMakeRange(0, 0)];
    }
}

- (NSString *)od_errorMessage:(NSError *)error {
    if (![error.domain isEqualToString:ODSettingsLogClientErrorDomain]) {
        return ODSettingsLocalized(@"odebugd 返回了无效响应。");
    }
    switch (error.code) {
        case ODSettingsLogClientErrorInvalidArgument:
            return ODSettingsLocalized(@"认证失败或令牌无效。请在“调试令牌”中确认后重试。");
        case ODSettingsLogClientErrorConnectFailed:
            return ODSettingsLocalized(@"未连接到 odebugd。请确认守护进程正在运行后重试。");
        case ODSettingsLogClientErrorTimeout:
            return ODSettingsLocalized(@"等待 odebugd 响应超时，请稍后重试。");
        case ODSettingsLogClientErrorRejected: {
            NSString *reply = error.userInfo[ODSettingsLogClientResponseKey];
            NSString *prefix = ODSettingsLocalized(@"odebugd 拒绝了请求");
            return reply.length > 0 ? [prefix stringByAppendingFormat:@"\n%@", reply] : prefix;
        }
        default:
            return ODSettingsLocalized(@"odebugd 返回了无效响应。");
    }
}

- (void)od_showMessage:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"好")
                                              style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)od_applyExportText:(NSString *)text error:(NSError *)error {
    if (text.length > 0) {
        self.loadedText = text;
        self.logView.text = text;
        self.logView.accessibilityValue = text;
    } else {
        self.loadedText = nil;
        NSString *message = error ? [self od_errorMessage:error]
                                  : ODSettingsLocalized(@"odebugd 返回了无效响应。");
        self.logView.text = message;
        self.logView.accessibilityValue = message;
    }
    [self od_scrollToTop];
}

- (void)od_loadLogs {
    if (self.busy) return;
    [self od_setBusy:YES];
    self.loadedText = nil;
    self.logView.text = ODSettingsLocalized(@"正在读取运行日志…");
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSString *text = [ODSettingsLogClient
            exportLogsWithToken:ODSettingsStatus.currentToken
                           port:ODSettingsLogClientDefaultPort
                        timeout:3.0
                          error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strong = weakSelf;
            if (!strong) return;
            [strong od_applyExportText:text error:error];
            [strong od_setBusy:NO];
        });
    });
}

- (void)od_exportTapped {
    if (self.busy || self.loadedText.length == 0) return;
    NSString *directory = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"OpenDebugLogExports"];
    NSError *error = nil;
    BOOL ok = [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil error:&error];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"OpenDebug-logs-%@-%@.txt",
        [formatter stringFromDate:[NSDate date]],
        [[NSUUID UUID].UUIDString substringToIndex:8]];
    NSString *path = ok ? [directory stringByAppendingPathComponent:name] : nil;
    if (ok) {
        ok = [self.loadedText writeToFile:path atomically:YES
                                 encoding:NSUTF8StringEncoding error:&error];
    }
    if (!ok) {
        [self od_showMessage:ODSettingsLocalized(@"导出失败")
                      message:ODSettingsLocalized(@"无法写入临时日志文件，请稍后重试。")];
        return;
    }
    UIActivityViewController *activity = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    UIPopoverPresentationController *popover = activity.popoverPresentationController;
    if (popover) {
        popover.barButtonItem = self.exportButton;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

- (void)od_clearTapped {
    if (self.busy) return;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:ODSettingsLocalized(@"清理运行日志？")
                         message:ODSettingsLocalized(@"仅清理 odebugd 生成的日志；操作不可撤销。当前清理请求会记入新的日志。")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"取消")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:ODSettingsLocalized(@"清理")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [weakSelf od_performClear];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)od_performClear {
    if (self.busy) return;
    [self od_setBusy:YES];
    self.logView.text = ODSettingsLocalized(@"正在清理运行日志…");
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *clearError = nil;
        NSString *response = [ODSettingsLogClient
            clearLogsWithToken:ODSettingsStatus.currentToken
                           port:ODSettingsLogClientDefaultPort
                        timeout:3.0
                          error:&clearError];
        NSString *text = nil;
        NSError *loadError = nil;
        if (response.length > 0) {
            text = [ODSettingsLogClient
                exportLogsWithToken:ODSettingsStatus.currentToken
                               port:ODSettingsLogClientDefaultPort
                            timeout:3.0
                              error:&loadError];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strong = weakSelf;
            if (!strong) return;
            if (response.length == 0) {
                [strong od_applyExportText:nil error:clearError];
                [strong od_setBusy:NO];
                [strong od_showMessage:ODSettingsLocalized(@"清理失败")
                                  message:[strong od_errorMessage:clearError]];
                return;
            }
            [strong od_applyExportText:text.length > 0 ? text : nil error:loadError];
            [strong od_setBusy:NO];
            [strong od_showMessage:ODSettingsLocalized(@"日志已清理") message:nil];
        });
    });
}

@end
