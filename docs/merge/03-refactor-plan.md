# OpenDebug 重构方案 v3——极简工程结构 + 设置页换新

> 2026-12-25 修订。状态：**提案，待确认**。本批只写方案与静态预览，不改业务代码、不编译、不装机。
> 前置：[合并方案](../OpenDebug全功能合并方案-待确认.md)、[基线](00-baseline.md)、[迁移台账](01-tool-ledger.md)、[去重矩阵](02-dedup-matrix.md)、[设置页预览](settings-mockup.html)。

## 1. 这一版解决两件事

1. **项目结构再砍一半**：上一版（v2）还有 `features/<功能>/manifest.json + plugin/ + daemon/ + README + 生成器`。v3 全部取消——**一个功能就是一个 `.m` 文件**，放在插件目录或后台目录里，文件里加一行注册宏；Makefile 自动收集，没有任何清单、生成器、生成物目录。新增功能 = 复制一个模板文件，写一个函数，加一行注册。
2. **设置页从“说明文档墙”改成真正能用的 iOS 原生页面**：状态卡 + 三个大白话开关 + 功能列表 + 连接调试 + 安全恢复 + 帮助入口；长说明全部收进“使用说明”子页；浅色/深色自适应；令牌默认打码、不改值。静态预览见 [settings-mockup.html](settings-mockup.html)。

不变的部分：一个实现只留一份（去重）；旧 4321/4322 命令、46 个 MCP 工具、8090 四个端点、动态调试与救援底座全部保留；令牌沿用你现有设置值，不读取、不重置、不改写；先离线构建测试，真机安装与副作用验收另行确认。

## 2. 项目结构（三层，一眼看完）

```
OpenDebug/
├── Makefile                  # 通配符自动收集源码，不再维护文件清单
├── build.sh                  # 只编译，不安装
├── test.sh                   # 离线测试
├── install.sh                # 单独安装（显式传设备地址）
├── src/
│   ├── shared/               # 核心 5 个文件（见 §4），插件和后台共用
│   ├── plugin/               # 插件（SpringBoard）侧：Tweak.xm、PluginMain.m、控制台入口、功能文件
│   ├── daemon/               # 后台管家侧：main.m、ODMCP.m、ODConsole.m、功能文件
│   └── rescue/               # 救援程序（原 odebug_rescue_launcher.c）
├── Settings/                 # 设置页：6 个 ODSettings 文件 + Vendor/AltList/
├── tests/
└── docs/
    ├── templates/            # plugin.m、daemon.m 两个模板
    └── guide/                # 使用说明、新增功能.md
```

相比 v2 删掉的东西：`src/features/` 多级目录、每个功能的 `manifest.json` 与 `README.md`、`plugin/`/`daemon/` 子目录、`tools/gen_registry.py`、`tools/new_feature.py`、`build/generated/`、`src/transport/`、`src/entries/`、`scripts/` 目录。留下的只有：**共享核心 5 个文件 + 两个执行侧目录 + 一个设置页目录**。

五条规则：

- 功能文件放在 `src/plugin/` 就在插件里执行，放在 `src/daemon/` 就在后台管家执行——**位置就是归属**，不用再写 owner。
- 一个功能一个 `.m`（大功能可带一个同名 `.h`）；调试老模块保持原名平铺，不拆散不埋深。
- Makefile 用 `$(wildcard src/plugin/*.m)`、`$(wildcard src/daemon/*.m)`，新文件放进去就参与编译。
- 旧命令归属同一个功能文件，薄壳调用同一个处理函数。
- 只有 `OD_CAPABILITY` 一行是“登记”；除此之外没有任何地方需要同步。

## 3. 一个功能一个文件

`src/plugin/ODTouch.m` 示例（完整可抄）：

```objc
#import "ODCapability.h"

// 处理函数：权限、排队、账本、超时都由 ODRouter 管，这里只做事和返回结果
static ODResult *ODTap(NSDictionary *params, ODRequest *req) {
    CGPoint p = CGPointMake([params[@"x"] doubleValue], [params[@"y"] doubleValue]);
    return [ODHIDManager.sharedInstance tapAtPoint:p error:NULL]
        ? [ODResult ok] : [ODResult error:ODCodeUnavailable message:@"触控不可用"];
}

// 旧文本命令（可选）：只做参数解析和原来的中文打印，动作仍调用 ODTap
static NSString *ODTapText(NSArray<NSString *> *args, ODRequest *req) {
    if (args.count < 2) return @"用法：!tap x y";
    NSDictionary *p = @{@"x": @([args[0] doubleValue]), @"y": @([args[1] doubleValue])};
    return ODTap(p, req).message;
}

OD_CAPABILITY(@"tap_screen", OD_RISK_CONTROL, @"在屏幕坐标点击一次",
              OD_SCHEMA(@"{ \"type\": \"object\", \"properties\": { \"x\": { \"type\": \"number\" }, \"y\": { \"type\": \"number\" } }, \"required\": [\"x\", \"y\"] }"),
              ODTap)
OD_LEGACY(@"!tap", ODTapText)
```

`OD_CAPABILITY(工具名, 权限, 中文说明, 参数结构, 处理函数)` 在加载时写入运行时注册表；`OD_LEGACY(旧命令, 解析函数)` 可选。注册表同时驱动：MCP `tools/list`、电脑工具能力表、`/health`、设置页功能列表与帮助——**全部运行时生成，零生成器**。

**新增功能两步**：

1. `cp docs/templates/plugin.m src/plugin/ODPinch.m`（后台功能用 `daemon.m` 模板），改函数名与实现，改工具名/说明/参数结构。
2. `./test.sh && ./build.sh`。通过后功能自动出现在所有入口；Makefile 不用改，清单不存在所以没有“忘了登记”的问题。

防错放在测试里：扫描源码中所有 `OD_CAPABILITY` / `OD_LEGACY`，工具名重复、旧命令重复、说明为空、参数结构不是合法 JSON、处理函数找不到，测试直接失败并指出文件与行号。

## 4. 核心只有 5 个文件

| 文件 | 职责 | 边界 |
|---|---|---|
| `ODCapability.h/m` | 注册宏 + 运行时注册表 + 参数结构校验 + 能力 JSON | 不碰业务 |
| `ODResult.h/m` | 统一结果与错误码（成功/失败/未支持/未知 + 细分原因） | 不碰业务 |
| `ODRouter.h/m` | 权限判定、变更类串行排队、请求编号幂等账本、超时与取消 | 唯一做流程的地方 |
| `ODPath.h/m` | 设备根 / 越狱根路径解析，显式传根不猜 | 唯一拼路径的地方 |
| `ODLog.h/m` | 统一日志：时间、请求编号、能力、结果摘要 | 唯一写日志的地方 |

协议入口只有 3 个薄文件（每个 ≤200 行，只翻译不干活）：`daemon/ODMCP.m`（8090 适配）、`daemon/ODConsole.m` 与 `plugin/ODConsoleServer.m`（旧控制台）。核心不碰具体功能，功能里不写权限/排队/日志格式。

## 5. 设置页改版

### 5.1 信息结构（主页从上到下）

1. **状态卡**：App 图标、名称、副标题“动态调试 · 操控手机”、状态胶囊（● 运行中 / ● 未就绪 / ● 未知，心跳过期显示灰色）。三个小指标：可用功能 41/46、手机操作员 已加载、连接方式 本机/WLAN。支持下拉刷新，回到前台自动刷新。
2. **AI 与电脑工具**：三个开关，每行一个图标、一句人话副标题：
   - 查看手机——截图、界面元素、设备与应用信息（默认开）
   - 操作手机——点击、滑动、输入、打开或关闭 App（默认开）
   - 系统管理——文件读写、安装卸载、命令执行（默认关，打开时弹确认框）
   - 脚注一句：只控制 AI 与电脑工具；手动输入的控制台命令不受影响（保持旧行为）。
3. **功能**：一行“全部功能 41 项可用 ›”，进入子页。
4. **连接与调试**：WLAN 直连（开关，打开时确认框说明仅可信网络）、调试令牌（打码 → 子页）、调试目标应用（沿用 AltList 选择器）。
5. **安全与恢复**：进入安全模式（红色行 + 风险图标 → 确认弹窗；保持原来“写偏好 + 发 Darwin 通知”的机制与文案要点）。
6. **帮助**：使用说明（子页）、关于 OpenDebug（版本、构建号）。

原来 `Root.plist` 里五段大段说明文字全部从主页删除，按主题收进“使用说明”子页：怎么连接（USB / WLAN / 电脑脚本）、旧控制台命令速查（按功能分组）、排错（状态灰色时怎么办、端口占用、安全模式恢复命令）。

**子页**：

- **全部功能**：按 功能分组 列出每项（中文名 + 一句说明 + 状态胶囊：可用 / 未开启 / 未支持），带搜索框；状态由“能力清单 + 当前三个开关”算出，不写死。
- **调试令牌**：默认打码显示，点眼睛才显示；只有用户主动编辑保存才写入现有键 `debugAuthToken`，进页面不碰值；保存后按现有流程生效。
- **使用说明 / 关于**：纯文本排版，小标题 + 短段落 + 等宽命令块，深色浅色都读得清。

### 5.2 视觉规范（原生、干净、不花哨）

| 项目 | 规范 |
|---|---|
| 风格 | iOS 原生分组卡片（inset grouped），不画自定义渐变背景、不加悬浮装饰；用系统圆角与分隔线 |
| 字号 | 大标题 34 Bold；行标题 17；副标题 13 次级色；区块头 13 次级色；状态胶囊 12 Semibold |
| 图标 | SF Symbols，29×29 圆角 7 的色块底 + 白色图形：查看蓝、操作绿、系统管理橙、功能紫、令牌橙、调试目标靛蓝、安全模式红、帮助灰 |
| 颜色 | 全部用系统语义色（systemBlue/Green/Orange/Red/Purple、系统背景与标签色），深色模式零额外适配 |
| 行规格 | 最小高度 44pt；分隔线从文字左缘起（带图标行缩进 57pt）；开关用系统样式 |
| 状态胶囊 | 浅色底 + 深色字：绿=运行中/可用，橙=未开启/未就绪，灰=未知/未支持，红=失败 |
| 动效与触感 | 只用原生 push、开关与下拉刷新；开关切换给轻触感；不做自定义复杂动画 |
| 无障碍 | 动态字体（preferredFontForTextStyle）、VoiceOver 标签（开关说出“操作手机，已开启”）、足够对比度 |

静态预览：[settings-mockup.html](settings-mockup.html)（浅色/深色两屏并排，浏览器打开即可看）。

### 5.3 状态从哪来（不猜、不伪造）

- 后台管家维护一份能力目录快照（每个工具的 名称、分组、权限类别、是否可用、三项开关下的状态）和心跳。
- 快照经内部通道交给插件，由插件写入偏好域 `com.tanyou.opendebug.status`（与设置页同一用户，`cfprefsd` 直接可读，不走跨用户文件也不要求设置页联网）。
- 5 秒心跳，有变化立即更新；设置页进入、回前台、下拉刷新时读取。**心跳超过 15 秒未更新 → 状态显示“未知”**（灰色），说明要么手机操作员没加载、要么后台管家没运行，副标题引导去“使用说明 → 排错”。
- 权限开关写现有偏好域 `com.tanyou.opendebug.settings` 的三个新键（查看/操作默认开、系统管理默认关），后台管家每次请求实时读取，立即生效；旧键（令牌、WLAN、安全模式、注入目标应用）名字与语义不变。

### 5.4 Settings 目录（自己的代码 6 个文件）

```
Settings/
├── Makefile
├── Resources/OpenDebugSettings.plist     # PreferenceLoader 入口（保留，detail 指向新根控制器）
├── ODSettingsRootController.{h,m}        # 主页：状态卡、三开关、入口行
├── ODSettingsCapabilitiesController.{h,m}# 全部功能：分组 + 三态 + 搜索
├── ODSettingsTokenController.{h,m}       # 调试令牌子页（打码/显示/保存）
├── ODSettingsHelpController.{h,m}        # 使用说明 + 关于
├── ODSettingsCells.{h,m}                 # 状态卡、图标行、开关行、状态胶囊
├── ODSettingsStatus.{h,m}                # 读快照、心跳超时判定、分组与三态计算
└── Vendor/AltList/                       # 现有 27 个选择器文件原样收拢，不改
```

旧 `Root.plist` 与 `TANOpenDebugRootController.m` 退役（行为保留进新控制器）；`TANOpenDebugAltListController` 等归入 `Vendor/AltList/`，调试目标应用的选择与写入逻辑不变。设置页继续是 Preferences bundle，在系统设置里打开（不做独立 App）。

## 6. 两种执行面与一条请求路径

```
AI/电脑工具 → 8090 ODMCP → ODRouter（权限/排队/账本）→ 本侧执行 或 内部通道交给插件 → 处理函数 → ODResult
旧控制台(手动) → 4321/4322 ODConsole → 按旧命令表找到薄壳 → 同一个处理函数
```

- 插件侧负责：触控、截图、界面元素、App 操作等 SpringBoard 上下文内的动作；后台侧负责：文件、设备/进程、安装、日志、系统设置；OCR 独立进程；救援程序独立。
- 内部通道复用 4321 监听与现有校验，新增结构化 JSON 行命令；截图等大结果走“插件临时句柄 + 分块拉取”，不依赖两边文件路径一致。
- 系统管理类能力在 AI/电脑工具入口需“系统管理”开关打开；旧控制台按原行为（令牌即信任），在设置页脚注里写明。

## 7. 旧文件归位

| 现在 | 去向 |
|---|---|
| `src/odebugd.m`（3475 行） | `daemon/main.m`、`daemon/ODConsole.m`、`daemon/ODMCP.m`；业务按 `#pragma mark` 段拆成功能文件：`files`（!ls/!cat/!get/!put*/plist）、`system`（!ps/!sys/!run/亮度音量/!net/!spawn）、`install`（!dpkg）、`rescue`（!safe/!rescue/!notify/看门狗）、`debug`（!re/注入器/!mem/!hook）、`logging` |
| `src/TANDebugConsole.m`（2205 行） | `plugin/PluginMain.m`、`plugin/ODConsoleServer.m`、`plugin/ODConsole.m`；UI 命令拆进 `ODScreen.m`、`ODTouch.m`、`ODApps.m`、`ODKeyboard.m`、`ODAccessibility.m`、`ODOCR.m`；调试命令进 `ODDebug.m` 及既有 `TAN*` 文件；`!ls/!cat/!ps/!sys` 重复实现删除并转发后台 |
| `ODHIDManager` / `ODScreenManager` | 原样留在 `src/plugin/`（调试功能文件平铺，不拆散） |
| `TANDebugVCDump` / `TANHookConsole` / `TANFunctionTrace` / `TANReverseEvidence` / `TANReconIndex` / `TANSafeMode` / `TANWindowStateEvidence` / `TANSettingsImageEvidence` / `ODLayoutRescue` / `ODRescueTransactions` | 平铺进 `src/plugin/` 或 `src/daemon/`（按当前所属目标），不改名不改逻辑 |
| `src/odebug_rescue_launcher.c` | `src/rescue/` |
| 设置页 | 见 §5.4 |

对外不变：4321/4322 命令、46 个 MCP 工具名与参数、8090 四个端点、偏好键与包名、roothide + iOS 15+ + arm64/arm64e。

## 8. 分步实施（每步可单独构建、单独回退）

| 步骤 | 内容 | 通过标准 | 回退点 |
|---|---|---|---|
| 0 | 基线、台账、去重矩阵（已完成） | 文档与快照齐 | 基线包 |
| 1a 极简骨架 | 建 v3 目录；`ODCapability`/`ODResult` 注册表与宏；Makefile 通配；`build.sh/test.sh/install.sh`；模板；旧调试/救援文件先平铺搬入 `src/plugin`/`src/daemon`/`src/rescue`（大文件暂整文件） | 构建通过、离线测试通过、行为不变；重复注册测试能报错 | 基线包 |
| 1b 拆成单功能文件 | 拆 `odebugd.m`、`TANDebugConsole.m` 进 `plugin/*.m`、`daemon/*.m`，逐个加 `OD_CAPABILITY`（旧命令加 `OD_LEGACY` 薄壳）；`ODHIDManager`/`ODScreenManager` 保留 | 同 1a；旧命令输出一致；单文件 ≤800 行 | 1a 快照 |
| 1c 核心与去重 | `ODRouter`（权限/排队/幂等账本/超时）+ `ODPath` + `ODLog`；内部通道；10 处重复命令收敛（其余名字留作别名）；状态快照与心跳写入 `com.tanyou.opendebug.status` | 离线单测（账本、权限、注册表一致、旧命令一致、快照超时判定） | 1b 快照 |
| 1d MCP 试点 | 8090 经 `ODMCP` → `ODRouter`：`/health`、`tools/list`、`screenshot`、`tap` 走通 | 离线 mock 测试 + 构建；台账这四项更新 | 1c 快照 |
| 1e 设置页换新 | `ODSettingsRoot/Capabilities/Token/Help/Cells/Status` 六个文件；退役 `Root.plist`；AltList 收进 `Vendor/`；三开关、状态卡、三态功能列表、帮助子页 | 离线：状态逻辑/三态计算/分组覆盖 46 工具/开关写偏好/令牌默认不变；构建通过；真机浅色深色截图留作验收证据（另行确认） | 1d 快照 |
| 2 基础操作 | 按键、双击、文字、剪贴板、关闭 App、亮度音量；复用项接 MCP | 批次 2 的 30 项逐项对账 | 1e 快照 |
| 3 界面元素 | 迁入 AX（按需激活、空闲恢复），元素查询/等待/点击 | 5 项对账；性能与恢复证据 | 批次 2 |
| 4 识字 | OCR 独立进程、Vision/Paddle、`describe_screen` | 2 项对账；进程隔离证据 | 批次 3 |
| 5 系统管理 | 文件、日志、崩溃、安装卸载、`run_command` 对齐 | 9 项对账；大文件与日志证据 | 批次 4 |
| 6 统一产品 | MCP 全量兼容、电脑工具、中文帮助与文档、一键证据导出 | 46 项逐项对账；不依赖旧 ios-mcp 运行 | 批次 5 |
| 7 回归与真机验收 | 动态调试回归、性能对比、安装/升级/回退、设置页浅色深色与设备尺寸适配 | 候选包、SHA-256、通过/受限/未验证清单 | 批次 6 |

每步结束打源码快照到 `docs/merge/snapshots/`。**每批先离线构建与测试；真机安装、重启、截图采集与副作用验收另行确认。**

## 9. 测试与构建

- 入口：`./build.sh`（编译 + 离线检查，不安装）、`./test.sh`、`./install.sh`（显式设备）；Makefile 只保留构建与通配合。删除硬编码设备 IP、删除安装后自动 `killall SpringBoard`；README 与实际目标（roothide、iOS 15+、arm64/arm64e）一致。
- 新代码只用 Foundation + POSIX socket；OCR 相关二进制只进独立助手。
- 离线测试清单：
  1. 注册表：扫描 `OD_CAPABILITY`/`OD_LEGACY` 查重、查参数 JSON 合法、查说明非空；分组覆盖全部工具。
  2. 核心：权限矩阵（三类开关 × 能力类别 × 入口）、幂等与同号异参拒绝、超时不重放、串行排队、取消。
  3. 内部通道与 MCP 合同：mock 插件验证 `/mcp`、`/health`、上传下载、大结果分块。
  4. 旧命令：薄壳与基线输出一致；收敛后的别名转发。
  5. 状态与设置：快照超时判定、三态计算、开关写偏好键名正确、设置页只读打开不修改令牌、安全模式仍走原确认与通知。
  6. 旧测试迁移后的离线部分全量回归。
- 真机验收（另行确认后）：每批最小场景 + 证据；设置页补浅色/深色/大字体三类截图；副作用项只在测试 App 与测试包上做并留恢复证据。

## 10. 风险与对策

| 风险 | 对策 |
|---|---|
| 拆 3475 行后台管家出隐性回归 | 按段落机械搬，不改逻辑；每步构建；旧命令输出对照；每步快照 |
| 编译期自动注册被链接裁剪 | 功能文件由通配直接编入目标，注册用静态构造器；测试核对注册数量与 46 工具清单 |
| 一个功能两边跑路径不一致 | `ODPath` 显式根；大结果走句柄分块；功能里不自己拼路径 |
| 设置页状态读不到或过时 | 快照由插件写入同用户偏好域；15 秒心跳过期即显示未知；进页/回前台/下拉刷新都重读 |
| 三个开关与旧命令冲突 | 开关只控制 AI/电脑工具入口；旧控制台按令牌信任保持原行为，并在页面上写明 |
| 8090 被旧 ios-mcp 占用 | 启动失败明说“旧服务在线”，不换端口、不并行两个操控服务 |
| SpringBoard 不在时 UI 功能误报 | 路由层跟踪插件在线状态；不在即返回不可用；系统功能照常 |
| 设置页变花哨或难维护 | 只用系统原生控件与语义色；自己的代码 6 个文件；AltList 隔离在 Vendor |
| 令牌/认证被误改 | 只复用现有读取与校验路径，设置页只读打开不改值；保留未认证拒绝测试 |

## 11. 完成标准

1. 4321/4322 旧命令可用，行为与基线一致（收敛别名除外）。
2. 8090 提供 46 个工具与 4 个端点，名称/参数/返回兼容 ios-mcp。
3. 18 项复用、28 项迁入逐项对账；10 处重复命令只剩一个实现。
4. `src/` 只有 `shared`（5 文件）+ `plugin` + `daemon` + `rescue`；手机操作能力每题一个 `.m` 并带一行注册；没有清单、生成器、生成物目录。
5. 设置页：状态卡 + 三开关 + 功能列表 + 连接调试 + 安全恢复 + 帮助；浅色深色与动态字体正常；令牌默认打码且不被改值；长说明只在“使用说明”。
6. 离线测试全绿；真机验收项附证据，未验证项明确列出。
7. 可安装候选包、SHA-256、回退快照、中文使用说明齐备。

## 12. 后续可选扩展：FLEX 应用内调试面板（评估）

- 结论：接入成本低，属于“可选扩展包”，不影响 v3 主干。与 ios-mcp 不同，FLEX 没有独立服务、协议和 46 个工具要迁移：它是纯 Objective-C 的进程内 UI 库，入口是 `FLEXManager`（`[[FLEXManager sharedManager] showExplorer]` / `hideExplorer`）。当前 podspec 版本 5.22.10，要求 iOS 9+、ARC；本项目 iOS 15+ 满足。
- 放置：`src/plugin/Vendor/FLEX/`（`Classes/`、`LICENSE`、版本记录，原样保留，不改源码）；适配层 `src/plugin/ODFLEX.m`（≤150 行）；设置页“全部功能 → 调试”新增一行可选开关“FLEX 高级调试面板”。FLEX 子目录不在 `$(wildcard src/plugin/*.m)` 的自动收集范围内，由 Makefile 单独收集 `Classes/**/*.{m,mm}` 编译到独立对象目录。
- 构建：仅编入插件 dylib，不编入 daemon 和 rescue。依赖 `Foundation UIKit CoreGraphics ImageIO QuartzCore WebKit Security SceneKit` 与 `z sqlite3 stdc++ -std=gnu++11`，`-fobjc-arc`，提示抑制 `-Wno-unsupported-availability-guard -Wno-deprecated-declarations`。体积敏感时可改为预编静态库 `libFLEX.a`。
- 激活与范围：默认关闭；打开后仅在被注入且列入调试目标白名单的应用内可用。触发建议用稀有手势（三指长按 1.5 秒）或设置页发 Darwin 通知，仅 `UIApplicationStateActive` 的前台注入进程响应；默认不在 SpringBoard 加载或弹出。展示在主线程执行。FLEX 跑在目标 app 进程里，崩溃只影响目标 app；需在真机测试 app 上验证后再对常用目标打开。
- 与 OpenDebug 的关系：FLEX 是交互式面板（视图/对象/堆/网络历史/文件/SQLite/NSUserDefaults 等），OpenDebug 的动态调试是结构化、可远程、能写证据的链路。重叠的视图/对象浏览不再自制第二套；现有控制台保留，因为 FLEX 没有 MCP、没有救援通道、没有结构化 API。FLEX 默认不新增 MCP 工具，最多预留 `flex_show` / `flex_hide`。
- 冲突点：默认不启用 FLEXNetworkObserver（其 swizzle 可能与 OpenDebug 的抓包/跟踪叠加）；FLEX 面板窗口会进入 OpenDebug 截图与坐标，脚本执行期间需隐藏；堆扫描会短暂停顿。设置页显示“可用 / 未加载 / 未知”，与能力目录同一心跳机制。
- 许可证：仓库 `LICENSE` 为 BSD 风格许可，并含“不得将该工程用于提交至 App Store 的应用”条款。打包时保留 `LICENSE` 与版权声明，在“关于”标注来源与版本。
- 排期建议：不插进第 1 批。等 1a 骨架与 1e 设置页完成后，作为独立小批次 F1 实施（依赖目录 + 适配文件 + 1 个设置开关 + 构建脚本改动），离线构建测试通过后，真机验证开关与关闭恢复。

---

**你确认 v3 后，从 1a（极简骨架 + 一行注册 + 构建脚本）开始；先离线构建测试，不触达手机。**
