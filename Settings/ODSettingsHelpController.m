#import "ODSettingsHelpController.h"

#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>

#import "ODSettingsCells.h"
#import "ODSettingsLocalization.h"

static CGFloat ODSettingsHelpTextHeight(NSString *text, UIFont *font, CGFloat width) {
    if (text.length == 0) {
        return 0.0;
    }
    CGRect rect = [text boundingRectWithSize:CGSizeMake(width, CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin |
                                             NSStringDrawingUsesFontLeading
                                  attributes:@{NSFontAttributeName: font}
                                     context:nil];
    return ceil(rect.size.height);
}

static void ODSettingsAddHelpRow(NSMutableArray *specs,
                                 NSUInteger *index,
                                 NSString *title,
                                 NSString *body,
                                 BOOL monospace,
                                 CGFloat width) {
    title = ODSettingsLocalized(title ?: @"");
    body = ODSettingsLocalized(body ?: @"");
    UIFont *font = monospace
        ? [UIFont monospacedSystemFontOfSize:14.0 weight:UIFontWeightRegular]
        : [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    CGFloat bodyHeight = ODSettingsHelpTextHeight(body, font, width);
    CGFloat height = title.length > 0 ? 36.0 + bodyHeight + 10.0 : bodyHeight + 24.0;
    PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:@""
                                                        target:nil
                                                           set:nil
                                                           get:nil
                                                        detail:nil
                                                          cell:PSListItemCell
                                                          edit:nil];
    spec.identifier = [NSString stringWithFormat:@"od-help-%lu", (unsigned long)(*index)++];
    [spec setProperty:[ODSettingsHelpCell class] forKey:@"cellClass"];
    [spec setProperty:@(MAX(height, 48.0)) forKey:PSTableCellHeightKey];
    [spec setProperty:title ?: @"" forKey:@"odTitle"];
    [spec setProperty:body ?: @"" forKey:@"odBody"];
    [spec setProperty:@(monospace) forKey:@"odMonospace"];
    [specs addObject:spec];
}

@implementation ODSettingsHelpController

- (instancetype)init {
    self = [super init];
    if (self) {
        self.title = ODSettingsLocalized(@"使用说明");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = ODSettingsLocalized(@"使用说明");
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self od_buildSpecifiers];
    }
    return _specifiers;
}

- (NSMutableArray *)od_buildSpecifiers {
    NSMutableArray *specs = [NSMutableArray array];
    NSUInteger index = 0;
    CGFloat tableWidth = self.table ? self.table.bounds.size.width
                                    : [UIScreen mainScreen].bounds.size.width;
    if (tableWidth <= 0.0) {
        tableWidth = 375.0;
    }
    CGFloat textWidth = MAX(220.0, tableWidth - 72.0);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"怎么连接")]];
    ODSettingsAddHelpRow(specs, &index, @"USB 连接",
        @"电脑执行 iproxy 4321 4321（或 iproxy 4322 4322），然后用 telnet/nc 连接 127.0.0.1。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"WLAN 直连",
        @"先在本页打开 WLAN 直连，再让同一 Wi-Fi 下的电脑访问 手机IP:4321 或 :4322。手机 IP 可在 4322 控制台发 !net 查看。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"脚本与 MCP",
        @"分析脚本 analysis/tools/odebug_console.py --port 4321/4322 --token <令牌>。MCP 服务默认 8090，可在 设置 → OpenDebug → MCP 服务 修改端口或关闭（1024–65535，重启 odebugd 后生效），经统一路由调用 46 个 AI 与电脑工具。",
        NO, textWidth);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"三个端口")]];
    ODSettingsAddHelpRow(specs, &index, @"4321 · 插件控制台",
        @"ODebug.dylib 注入到哪个进程，就连到哪个进程体内工作：视图树、类信息、内存与沙箱文件。进程没有被注入时不可用。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"4322 · odebugd",
        @"root 常驻服务，开机自启、安全模式下也不失联。负责任意进程注入、看门狗自动兜底和 root 启动进程。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"8090 · MCP",
        @"AI 与电脑工具的 JSON-RPC 入口，默认 8090，端口与开关见「MCP 服务」页。默认只监听本机；WLAN 直连开启且已改成自定义令牌后才监听局域网，访问需要令牌。",
        NO, textWidth);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"AI 与电脑工具")]];
    ODSettingsAddHelpRow(specs, &index, @"状态卡怎么看",
        @"运行中表示后台与插件心跳正常；未就绪表示后台在线但手机操作员尚未加载；未知表示心跳超过 15 秒未更新或设置页还未读到状态。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"三个权限开关",
        @"查看手机：截图、界面元素、设备与应用信息。操作手机：点击、滑动、输入、打开或关闭 App。系统管理：文件读写、安装卸载、命令执行。手动输入控制台的命令不受它们影响。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"全部功能",
        @"列出 46 个工具。可用、未开启、未支持三态由当前能力清单和三个开关实时计算；关闭的权限不会因工具存在而放行。",
        NO, textWidth);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"旧控制台命令速查")]];
    ODSettingsAddHelpRow(specs, &index, @"4321（进程内）",
        @"!vc top              最上层控制器\n"
        @"!vc                  视图树\n"
        @"!class 类名          查类\n"
        @"!ivars 地址          实例变量\n"
        @"!dump 包名           导出全部类\n"
        @"!eval 调用方法\n"
        @"!mem read/write      读写内存\n"
        @"!ls !cat !plist      沙箱文件\n"
        @"!front !sys !process !apps\n"
        @"!icons               隐藏/显示图标\n"
        @"!grep                过滤上一条\n"
        @"!token               刷新令牌\n"
        @"!safe on|off         安全模式",
        YES, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"4322（系统级）",
        @"!fd pid 路径         注入 dylib\n"
        @"!imgs pid 过滤       查镜像\n"
        @"!spawn 路径 参数     root 起进程\n"
        @"!auto status         看门狗状态\n"
        @"!net                 查网络\n"
        @"!dpkg / !restart     更新 / 重启\n"
        @"!safe on|off         安全模式",
        YES, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"令牌与信任",
        @"两个旧控制台按令牌信任，不走 MCP 的三个权限开关。AI 调用需要同时满足入口权限与单次请求权限。",
        NO, textWidth);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"排错")]];
    ODSettingsAddHelpRow(specs, &index, @"状态显示未知",
        @"先确认 odebugd 正在运行；可在 4322 控制台发 !restart 重启后台，然后返回本页下拉刷新。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"8090 提示端口被占用",
        @"说明旧 ios-mcp、其他服务或其他进程占用了配置的 MCP 端口。先停止占用方，或在「MCP 服务」页换一个 1024–65535 的端口，再重启 odebugd；本插件不会自行换端口或并行启动第二套服务。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"插件卡死",
        @"4322 通常仍可用，发 !safe off 退出安全模式，或等待看门狗自动恢复。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"设置页打不开时的安全模式恢复",
        @"在 Filza 或 DFTerminal 执行：\n"
        @"rm -f /var/mobile/.eksafemode && sbreload\n"
        @"也可以从电脑连接 4322 发 !safe off。",
        YES, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"工具显示未支持",
        @"工具名存在于 46 个合同中，但当前没有注册实现。等待对应能力补齐，或改用旧控制台命令。",
        NO, textWidth);

    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"安全须知")]];
    ODSettingsAddHelpRow(specs, &index, @"令牌是唯一防线",
        @"不要使用弱令牌。WLAN 直连只在可信网络开启；任何拿到令牌的人都能读写内存、执行代码。",
        NO, textWidth);
    ODSettingsAddHelpRow(specs, &index, @"安全模式只是救援",
        @"进入后会禁用全部插件并重启 SpringBoard。恢复后请确认令牌与 WLAN 设置仍符合预期。",
        NO, textWidth);

    NSString *version = [[NSBundle bundleForClass:[self class]]
        objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *build = [[NSBundle bundleForClass:[self class]]
        objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *versionText = version.length > 0 ? version : @"1.0.203";
    if (build.length > 0) {
        versionText = ODSettingsLocalizedFormat(@"%@（构建 %@）", versionText, build);
    }
    [specs addObject:[PSSpecifier groupSpecifierWithName:ODSettingsLocalized(@"关于")]];
    ODSettingsAddHelpRow(specs, &index, @"OpenDebug",
        ODSettingsLocalizedFormat(
            @"%@ · 动态调试与手机操作插件。设置页只负责显示和写偏好，手机操作统一走路由。",
            versionText),
        NO, textWidth);
    return specs;
}

@end
