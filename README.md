# ODebug — 独立 TCP 调试控制台 + 跨进程视图树 dump 插件

> 原项目名 **OpenDebug**，因 roothide loader 对旧名字有过加载异常，改名 **ODebug**（包 ID `com.tanyou.odebug`）。
> 完全独立于主插件 Open，不依赖主插件任何代码。
> 当前文档对应 **1.0.203**（2026-12-25）；手机操作命令与主机客户端见下文“快速上手”和“使用说明 → 5”。

## 安装

1. 从 [Releases](https://github.com/hejunjiea/Opendebug/releases/latest) 下载 `com.tanyou.odebug_<版本>_iphoneos-arm64e.deb`；
2. 用 Sileo / Filza 打开安装，或在设备上 `dpkg -i`，然后 respring。

支持 **roothide**（`THEOS_PACKAGE_SCHEME=roothide`）与 rootless 环境。装上后两条调试通道同时可用：

| 通道 | 位置 | 端口 | 特点 |
|------|------|------|------|
| 插件内控制台 | SpringBoard 进程内（tweak） | **4321** | 跟随 tweak 生命周期；安全模式下会被一起禁掉 |
| 常驻服务 `odebugd` | LaunchDaemon（root，进程外） | **4322** | **安全模式下也不失联**，能自动把 4321 控制台救回来（注入器） |

## 功能

- **TCP 调试控制台**：在 SpringBoard 进程内启动 TCP 服务（端口 4321），通过命令行执行运行时调试。
- **跨进程视图树 dump**：在设置里选中任意 App，即可通过控制台发命令，让该 App 把自己的
  keyWindow 视图树（view → controller 映射）打印到 syslog，用于分析任意页面的控制器结构。
- **只查最上层控制器**：`!vc top` / `!vcapp top` 只输出当前页面最上层控制器的**类名 + 内存地址**，
  拿到地址后可配合 `!mem read` 读内存、`!class` 看方法。
- **完全独立**：自带设置包（调试令牌 + AltList 应用选择列表），独立偏好域 `com.tanyou.opendebug.settings`。
- **手机操作**：`!open` 打开 App 或提交 URL、`!screen` 查询屏幕状态与坐标空间、`!shot` 截图、
  `!tap` / `!swipe` / `!long` / `!drag` 注入触摸。
- **文件取回**：4322 的 `!get <路径> [最大字节]` 以 base64 返回普通文件（默认 1 MiB、上限 4 MiB），
  可与 `!shot` 配合取回设备截图。
- **主机侧操作客户端**：`tools/odebug_mobile.py` 把 4321/4322 的 AUTH、打开 App、截图取回解码、
  HID 手势、`!hid status` 和前后截图 SHA-256 对比封装成一条命令，减少手工两步操作。

## 快速上手（先看这里）

### 1) 连接

- **4321**：SpringBoard 进程内的控制台，只监听设备回环 `127.0.0.1:4321`。电脑端先 `./odebug-iproxy.sh`（或 `iproxy 4321 4321`），再 `nc 127.0.0.1 4321`；也可以直接在设备 SSH 里连。
- **4322**：`odebugd` 常驻服务（root）。开启设置页“WLAN 直连”后可直接连 `<手机IP>:4322`；也可走 SSH 隧道或设备本机连接。`!get`、`!run`、`!dpkg` 等设备侧命令在这里执行。
- 在 **设置 → ODebug** 复制调试令牌；命令统一格式为 `AUTH <令牌> <命令>`。不确定命令时先发 `AUTH <令牌> help`（4322 发 `help`，不加感叹号）。
- 安装新版 tweak 后要重载 SpringBoard，新代码才会进入 4321：先 `AUTH <令牌> !safe status` 确认当前**不是安全模式**，再执行 `AUTH <令牌> !safe respring`。安全模式下如何退出见后文“安全模式”章节。

### 2) 常用操作流程

1. **打开 App / 页面**（4321）：`AUTH <令牌> !open com.apple.Preferences [等待毫秒]` 或 `!open prefs:root=WIFI`。bundleId 会等待并返回 `OK`（已确认前台）/`ACCEPTED`（系统接受但未确认）/`PENDING`/`FAIL`；URL 只确认系统接受请求，页面落地用 `!shot` 核对。
2. **看屏幕状态并截图**（4321）：先 `!screen`，确认 `interactionAllowed=YES` 并读取 `fixed=(...)` 坐标空间；再 `!shot /tmp/ODebugShot.jpg`。触摸坐标使用 `fixed`，不是截图图片的像素尺寸。
3. **取回截图**（4322）：`AUTH <令牌> !get /tmp/ODebugShot.jpg`。把响应中 `-----BEGIN BASE64-----` 与 `-----END BASE64-----` 之间的内容存为 `/tmp/shot.b64` 后解码：
   ```bash
   base64 -D < /tmp/shot.b64 > /tmp/ODebugShot.jpg   # macOS；GNU base64 用 -d
   ```
   默认上限 1 MiB，可用 `!get <路径> <字节数>` 调高，最大 4 MiB。
4. **触摸操作**（4321）：先 `!hid status` 看 SenderID 来源（dynamic/fallback），再执行 `!tap x y`、`!swipe ...`、`!long ...`、`!drag ...`。`OK: HID 事件已提交` 不是成功终点，必须重新 `!shot` 做前后对比确认页面确实变化。
5. **收尾**：当前 4321 把截图写到根文件系统的 `/tmp`，4322 的 `!run` 子进程在 roothide 下会把自己的 `/tmp` 解析到 jbroot，所以 `rm /tmp/ODebugShot.jpg` **不会**删除该截图（实测 `!ls /tmp` 仍可见）。ODebug 目前没有内建删除命令；该文件位于易失目录，下次设备重启会自动清除。上传到 Media 的 jbroot 文件可用 `!run <jbroot>/usr/bin/rm -f <jbroot绝对路径>` 清理；不要用这个方法清理根文件系统 `/tmp`。

> 触摸 SenderID 从 1.0.202-3 起改为动态读取当前内置触摸屏服务；1.0.203 起可用 `!hid status` 确认是否回退到固定值。完整参数、返回值和边界见“使用说明 → 5”。

**主机客户端一键调用**（在 macOS 上；token 可通过环境变量提供，也可用全局 `--token`，建议只在交互会话里用）：

```bash
export ODEBUG_HOST=172.20.10.1 ODEBUG_TOKEN=<令牌>
python3 tools/odebug_mobile.py smoke
python3 tools/odebug_mobile.py open com.apple.Preferences
python3 tools/odebug_mobile.py shot --out before.jpg
python3 tools/odebug_mobile.py tap 180 277 --verify
python3 tools/odebug_mobile.py get /tmp/ODebugShot.jpg --out shot.jpg
```

`--host` 默认读取 `ODEBUG_HOST`（再退回 `127.0.0.1`）；端口默认 4321/4322，可分别用 `--console-port`、`--daemon-port` 覆盖。详细子命令见“使用说明 → 5.6”。

---

## 目录结构

```
OpenDebug/
├── Makefile / control           # Theos 构建入口与包信息
├── ODebug.plist                 # 安装后会被 postinst 替换成软链 → 偏好域 plist
├── build_all.sh                 # 构建/打包脚本；默认不安装、不 respring
├── odebug.sh / odebug-iproxy.sh / iphone_xr.sh  # 交互、转发与一键安装脚本
├── README.md                    # 主使用说明
├── src/                         # 核心原生源码（tweak + daemon + 主机端 launcher）
│   ├── Tweak.xm                 # 主入口 %ctor：SpringBoard 起控制台 / 注入目标 App 注册 dump 监听
│   ├── TANDebugConsole.m/.h     # TCP 调试控制台（会话、命令解析、认证、socket 服务）
│   ├── TANDebugVCDump.m/.h      # view→controller dump 工具（nextResponder 链 + 顶层控制器）
│   ├── TANHookConsole.m/.h      # App 内键盘钩子/自动恢复入口
│   ├── TANReverseEvidence.*     # 动态证据、hook 与内存补丁命名空间
│   ├── TANFunctionTrace.*       # 函数追踪与低频 trace 探针
│   ├── TANReconIndex.*          # 复刻索引与基线对照
│   ├── TANWindowStateEvidence.* / TANSettingsImageEvidence.*  # 窗口状态、设置图像证据
│   ├── ODHIDManager.* / ODScreenManager.* / ODIOHIDPrivate.h  # HID 注入与屏幕状态
│   ├── ODLayoutRescue.* / ODRescueTransactions.*              # 布局救援与复刻安装事务
│   ├── TANSafeMode.*            # 安全模式开关（标记文件/软链）
│   ├── odebugd.m                # ★ 常驻调试服务（LaunchDaemon、root、4322、自动兜底注入）
│   └── odebug_rescue_launcher.c # 原生救援 launcher
├── tests/                       # Python/unittest 与 shell/ObjC 主机测试（见 tests/README.md）
├── tools/                       # 主机客户端、IDA/复刻/取证/打包工具（见 tools/README.md）
├── docs/                        # 分类文档（见 docs/README.md）
│   ├── guides/                  # IDA、trace、三库校验等指南
│   ├── reviews/                 # 技术评审与问题复盘
│   ├── evidence/                # 历史离线原始记录
│   ├── logs/                    # 历史日志与故障排查输出
│   └── history/                 # 较早操作记录
├── evidence/                    # 小型离线证据包（见 evidence/README.md）
├── layout/
│   ├── DEBIAN/postinst          # 安装后脚本：把 ODebug.plist 变成软链 + 重签并加载 odebugd（关键机制，见下）
│   ├── DEBIAN/postrm            # 卸载脚本：仅在 remove/purge 时清标记（升级不碰安全模式）
│   ├── Library/LaunchDaemons/com.tanyou.odebugd.plist   # odebugd 的 LaunchDaemon（RunAtLoad/KeepAlive）
│   └── usr/share/odebugd/odebugd.ent                    # odebugd 的最小 entitlements（沙盒外 + task_for_pid）
└── Settings/                    # 自带设置包（OpenDebugSettings.bundle）
    ├── Makefile
    ├── Resources/               # PreferenceLoader plist 与 en / zh-Hans / zh-Hant.lproj 本地化资源
    ├── TANOpenDebugRootController.m    # 设置主控制器（加载 Root.plist）
    ├── TANOpenDebugAltListController.m # AltList 应用多选控制器（选注入目标 App + 写 Filter）
    └── ATL* / AltList.h / ...   # 复制的 AltList 库源码（应用选择列表 UI）
```

### 关键文件说明

| 文件 | 作用 |
|------|------|
| `src/Tweak.xm` | 进程门控：SpringBoard → 由 TANDebugConsole 的 constructor 启动控制台；非 SpringBoard 进程 → 注册 dump 监听 |
| `src/TANDebugConsole.m` | TCP 服务 + `AUTH <token> <命令>` 认证 + 命令解析 |
| `src/TANDebugVCDump.m` | `TANVCDumpKeyWindowToString` 遍历 keyWindow 视图树；`TANVCDumpRegisterDarwinListener` 注册 Darwin 通知监听 |
| `layout/DEBIAN/postinst` | **核心机制**：把 `ODebug.plist` 变成软链 → `/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist` |
| `Settings/TANOpenDebugAltListController.m` | 保存时用 CFPreferences 写 `Filter` + `debugInjectedApps` 到偏好域（cfprefsd 写真实文件） |

---

## 构建与安装

```bash
cd OpenDebug
make package install        # 构建 + 安装 + 自动重启 SpringBoard
```

- 依赖：`mobilesubstrate`（roothide 由 ElleKit 提供）。
- 构建产物：`com.tanyou.odebug_*.deb`。
- 安装后 `postinst` 会自动把 `ODebug.plist` 变成软链（见工作原理）。

---

## 使用说明

### 1. 设置配置（设置 App → ODebug）

| 项 | 说明 |
|----|------|
| **调试令牌** | TCP 控制台认证令牌，默认自动生成 UUID，也可手动改 |
| **注入调试目标应用** | 勾选要查看视图树的 App，保存后写入 Filter，**重启目标 App 生效** |

> ⚠️ 令牌在**设置里改后需 `killall -9 SpringBoard`**（控制台在 SpringBoard 进程，读取令牌有缓存）。

### Settings 多语言

设置包随附 `en / zh-Hans / zh-Hant` 三套 `Localizable.strings`，安装到
`OpenDebugSettings.bundle/<语言>.lproj/`。英文、简体中文、繁体中文覆盖状态卡片、开关与链接、
46 项能力目录、帮助长文、运行日志页、输入与提示框以及 VoiceOver 标签；每套表含相同的 243 个键
（批次11 的 224 项，加上批次12 运行日志导出与清理的 19 项）。
协议命令名、能力名、端口与令牌值不翻译，定位与改偏好仍走原有控制系统。

| 语言 | 资源 | 当前系统语言示例 | 说明 |
|------|------|------------------|------|
| `en` | `en.lproj/Localizable.strings` | `en`、`en-US` | 英文界面；未识别的首选语言最终回退到英文 |
| `zh-Hans` | `zh-Hans.lproj/Localizable.strings` | `zh-Hans`、`zh-CN`、`zh-SG`、无地区的中文 | 简体中文原文 |
| `zh-Hant` | `zh-Hant.lproj/Localizable.strings` | `zh-Hant`、`zh-TW`、`zh-HK`、`zh-MO` | 繁体中文；台湾／香港常见界面术语 |

- **语言决定**：`ODSettingsLocalization` 先看首选语言（也兼容 `zh_CN` 等下划线写法）；
  只要首选链能解析出受支持语言就采用它，否则回退 `en`。`zh-Hant` 的显式脚本或台湾、香港、
  澳门地区映射到繁体表，其余 `zh` 映射到简体表。
- **文案读取**：`ODSettingsLocalized(key)` 与 `ODSettingsLocalizedFormat(format, ...)`
  是 Settings 共用的 Objective-C API。表从设置包资源目录加载并缓存，切换语言或资源路径时重新加载。
  缺资源、缺键或空键时原样返回 key，因此测试宿主没有 `.lproj` 时既有中文断言保持兼容；
  译文保留原格式串的占位符。状态摘要、能力标题／摘要／组名在读取属性时按当前语言查表，帮助行按
  译文实际高度排版。
- **测试覆盖**：`ODEBUG_SETTINGS_LANG` 可覆盖语言，`ODEBUG_SETTINGS_RESOURCES` 可把加载目录指向
  `Settings/Resources`；进程内改环境后调用 `[ODSettingsLocalization reset]` 清缓存。这两个变量
  是离线测试及诊断入口，正常安装直接使用系统语言和随包资源。
- **验收范围**：本批未连接真机、未安装或重载；原生加载、三表一致性、回退和动态状态已由宿主编译测试
  覆盖，iOS 设置页在浅深色、不同字号与系统语言切换下的最终外观留待真机验收。

### 运行日志

设置 App → ODebug → **运行日志** 可查看、导出或清理 `odebugd` 管理的三个日志文件：
`odebugd.log`、`odebugd.out` 与 `odebugd.err`。页面在设备内通过已认证的 `127.0.0.1:4322`
连接读取，不需要开启 WLAN 直连，也不经由电脑旁路记录日志。

- **查看**：进入页面后在后台读取，不改写日志。daemon 对每个文件最多返回末尾 512 KiB，
  响应中保留原始文本和截断说明；加载失败时页面显示三语可本地化的原因，不把旧内容冒充新日志。
- **导出**：只导出页面当前已加载的 UTF-8 文本，写入 App 临时目录的 `OpenDebugLogExports`
  后打开系统分享面板；导出前可再次确认内容，不会额外读取设备文件，也不包含崩溃报告或证据目录。
- **清理日志**：只针对 `odebugd.log`、`odebugd.out`、`odebugd.err` 三个受管名称，点击后需二次确认。
  daemon 先检查全部受管路径均为普通文件，再逐项清空并同步到存储；目录项保留，当前清理请求可能
  写入清理后的新日志。页面忙时禁用导出与重复清理，成功后重新读取尾部。
- **边界与验收**：`odebugd-managed` 日志与系统 `syslog`、崩溃日志及调试证据分开；离线测试覆盖
  512 KiB 截断、非 UTF-8 回退、超限、符号链接／FIFO／硬链接边界、整单预检查、回环协议分片、
  超时与拒绝响应。2026-12-26 首轮真机验收发现并修复了 Settings 链接不跳转与原生链接近藏导致
  双箭头的问题：链接行显式把 `detailControllerClass` 推入导航栈，自定义链接单元刷新时移除原生
  accessory。随后又定位并修复根页长期显示 `0/46` 的真实原因：控制台按网络分片直接解码 UTF-8
  会丢失跨片命令；状态发布也不应在 SpringBoard 监听线程同步写偏好。现在守护进程只在收到插件
  确认后更新受锁保护的内存快照，Settings 在后台经认证内环查询并回主线程刷新，不再依赖状态偏好。
  真机上已实际验证简体中文根页的运行中／已加载、当前 40/46 与三档开关相符、等待后的再次刷新、能力
  列表逐项状态，以及功能／MCP／运行日志入口、日志加载、系统分享
  面板，以及取消保留日志、确认清空后自动刷新；清理前后受管文件实测由约 392 MB 降至数 KB。
  简体／英文／繁体默认根页外观均已真机查看，英文长说明截断也已修复并复验；深色与动态字号、
  VoiceOver、其余配置写入和 46 项工具逐项真机验收仍在继续。首轮实际安装备份回滚包曾发现旧守护
  不会自动恢复；现已修复包内工具可执行权限并在真机完成修正回滚包与最终候选的连续往返，
  自动恢复、载荷哈希、健康接口和最终服务均已核验；不把回滚通过当作其余矩阵全部完成。
  AX 真机续验还修复了 iOS 17 原始类名被误降为普通 `element` 的问题：现在设置单元格、开关、
  输入框、滑块等可被识别为可操作控件，`clickable_only`、按 `role` 等待与点击可在同一条
  元素命中链上工作。真机只读样本返回 28 个可点击控件，已实际完成设置根页到插件列表的
  按角色点击并恢复；冷启动后首次查询的标签预热延迟仍作为已知边界记录。
  MCP 交互续验还实测了滑动、拖拽、双击、长按、按键、粘贴、应用启停、URL 深链与等待正反例。
  Vision OCR 最初在分配 `420f` 缓冲区时报 `-6662`；设备日志进一步定位到 worker 缺少
  `IOSurfaceRootUserClient`、`AGXDeviceUserClient`、`AppleJPEGDriverUserClient` 的明确
  IOKit 授权。修复采用三项 allowlist，并改为显式 BGRA 像素缓冲；最终设备上 fast、accurate、
  PaddleOCR 和 AX+OCR 屏幕描述均实际返回结果。增量打包现会跟踪授权文件哈希并重签 worker，
  防止源码已更新却继续携带旧权限。其余字号、VoiceOver、配置写入与全工具矩阵仍在继续。
  [批次13真机验收记录](docs/merge/13-device-acceptance.md)

### 2. 连接 TCP 控制台

控制台只绑定**设备本机回环** `127.0.0.1:4321`，电脑不能直接连设备 IP。

**方式 A（设备 SSH，最可靠）**：
```bash
nc 127.0.0.1 4321
```
> 若设备没装 `nc`，可用 bash 的 `/dev/tcp`（不依赖 nc）：
> ```bash
> bash -c 'exec 3<>/dev/tcp/127.0.0.1/4321; printf "AUTH <令牌> !vc top\n" >&3; cat <&3'
> ```

**方式 B（电脑 + USB 转发）**——用本目录的 `odebug-iproxy.sh` 一键转发：
```bash
./odebug-iproxy.sh          # 把设备 4321 转发到电脑 127.0.0.1:4321
# 或手动: iproxy 4321 4321
nc 127.0.0.1 4321
```

### 3. 傻瓜式脚本（推荐）

`odebug.sh` 在**电脑上**运行（也可拷到设备）：自动读调试令牌 + 交互式菜单 + 数字快捷键 + 方向键历史，不用记命令。

**前置**：
- 电脑需开 `iproxy`（`./iproxy.sh`）转发设备 4321
- 方向键历史建议装 Homebrew bash + rlwrap（脚本自动检测使用）：
  ```bash
  brew install bash rlwrap
  ```

```bash
cd OpenDebug && ./odebug.sh
```

**功能**：
- 自动读调试令牌（设备 plist / 本地缓存 / 命令行参数）
- **分组菜单 + 数字/字母快捷键**（视图/控制器、类/对象、内存/文件、App/系统、高级）：
  - `1` `!vc`（视图树，可带类名过滤） · `2` `!vc top`（最上层控制器）
  - `3` `!class` · `4` `!inheritance` · `i` `!ivars [all] [关键词]`
  - `5` `!front` · `6` `!vcapp top` · `u` `!vcapp <bundleId>`（完整视图树）
  - `7` `!mem read` · `w` `!mem write` · `8` `!ls` · `9` `!cat`
  - `r` `!plist read` · `y` `!plist write`
  - `p` `!process` · `s` `!sys` · `a` `!apps` · `b` `!bundle` · `e` `!icon`
  - `d` `!dump` · `c` `!icons list/hide/show`
  - `v` `!eval [方法]`（调用方法） · `g` `!grep <关键词>`（过滤上一条输出） · `m` `!safe`（安全模式：禁用全部插件）
  - `h` 帮助 · `0` 退出
- **方向键 ↑/↓** 翻阅历史命令、**Ctrl+L** 清屏（rlwrap 提供）
- **直接输 Mac 本地命令**（非 `!` 开头，如 `cat`/`ls`/`grep` 可查看拉取的 dump）
- **`!dump` 自动 scp 拉取** dump 目录到电脑当前目录
- **彩色提示符** + 控制台彩色输出（iTerm2）

### 4. 命令列表（认证后）

```
AUTH <令牌> <命令>
```

| 命令 | 作用 |
|------|------|
| `!vc` | 遍历**所有 window**（含悬浮窗/overlay）的 view→controller 树，每个 view 带地址 |
| `!vc <ClassName>` | 只打印类名包含 `<ClassName>` 的 view（无匹配的 window 整段跳过） |
| `!vc top` | **只打印最上层控制器的类名 + 内存地址** |
| `!front` | **看当前前台 App 的最上层控制器 + 地址**（跨进程，傻瓜式一键） |
| `!vcapp [bundleId]` | 广播 Darwin 通知，让**注入目标 App** 把完整视图树打印到 syslog |
| `!vcapp top` | 让注入目标 App 打印它的**最上层控制器 + 内存地址**（syslog 前缀 `VCDumpTop`） |
| `!class <ClassName>` | 列出类的属性 / 实例方法 / 类方法 |
| `!inheritance <ClassName>` | 打印类的**继承链**（superclass 链，看类设计） |
| `!ivars <地址> [all] [关键词]` | 列出对象的**实例变量**（沿 superclass 链收集，KVO 包装类也能看到真实 ivar；默认只显示插件自定义类，加 `all` 含系统类；对象值显示**地址+类名**、集合类只显示数量避免刷屏；再加 `关键词` 只显示名字匹配的 ivar） |
| `!ls <path>` | 列出目录内容（目录会标 `/`） |
| `!cat <path>` | 读文本文件内容 |
| `!plist read <path>` | 读 plist 文件 |
| `!plist write <path> <key> <value>` | 写 plist 文件 |
| `!mem read <addr> [len]` | 读内存（地址来自 `%p` 输出，如 `0x10a3d2c00`） |
| `!mem write <addr> <byte>` | 写内存 |
| `!process` | 当前进程信息（pid / bundleId / 可执行文件 / 启动参数） |
| `!sys` | 设备/系统信息（型号 / iOS 版本 / 内存 / CPU） |
| `!apps` | 列出所有已安装 App（emoji + 颜色区分系统/用户） |
| `!bundle <bundleId>` | 查看某个 App 的 Info.plist（可执行路径 / 版本 / 权限） |
| `!icon <bundleId>` | 显示 App 真实图标（iTerm2 imgcat） |
| `!dump <bundleId>` | 跨进程 dump App 所有 ObjC 类（每类一个文件，自动拉取到电脑） |
| `!dump <插件.dylib路径>` | dump 越狱插件 dylib 的类（如 `!dump /var/jb/.../Open.dylib`） |
| `!icons list` | 列出桌面图标 bundle ID + 显示名 |
| `!icons hide <bundleId>` / `!icons show` | 隐藏 / 恢复桌面图标 |
| `[Target method]` | 调用方法（Target 支持 **类名 / `sharedManager` / `contextHost` 别名 / `0x`实例地址**，如 `[0x1068a2400 dataContainerURL]`；地址带可读性校验，悬垂指针拒绝执行） |
| `!eval [Target method]` | 链式 / 强制调用（如 `!eval [[TOJBClass001 m] m2]`）；对不存在的 selector 返回 `(无此方法)`，不崩进安全模式 |
| `!grep <关键词>` | 只过滤**上一条命令已缓存的输出**，不会重新执行 `!shot`、HID、hook、trace 或任意 UI 查询 |
| `!ps [过滤]` | 只读列出当前进程（PID / 用户 ID / 进程名）；按名称片段过滤，最多 400 条；用于核对 Preferences 等进程是否已启动 |
| `!open <bundleId\|URL> [waitMs]` | 由 SpringBoard 打开 App 或提交 URL；后台线程调用，等待窗默认 3000ms（0..10000）；bundleId 会复核真实前台，返回 `OK`（已确认）/`ACCEPTED`（已接受未确认前台）/`PENDING`/`FAIL`；URL 只能确认系统接受请求 |
| `!hid status` | 只读自检：当前触摸屏 SenderID、`source=dynamic/fallback`、屏幕状态门、最近一次 HID 提交的 SenderID/时间/次数，以及 `lastRequest`；不注入 |
| `!screen` | 查看 `fixed` / `interface` 坐标空间、方向、锁屏/亮屏状态与 `interactionAllowed`；HID 坐标以 `fixed` 为准 |
| `!shot [绝对路径]` | 把当前屏幕保存为 JPEG（仅接受一个绝对路径）；默认 `/tmp/ODebugShot.jpg`，用 4322 `!get` 取回 |
| `!tap x y` | 单指点击 `fixed` 坐标；`OK: HID 事件已提交` 后用 `!shot` 复核页面是否变化，或使用主机客户端 `tap x y --verify` |
| `!swipe x1 y1 x2 y2 [ms] [steps]` | 单指滑动；默认 300ms / 20 步，ms 范围 1..30000，steps 范围 1..500 |
| `!long x y [ms]` | 单指长按；默认 500ms，范围 1..30000 |
| `!drag x1 y1 x2 y2 [holdMs] [moveMs] [steps]` | 按住后拖拽；默认按住 500ms / 移动 300ms / 20 步；hold、move 范围 0..30000，steps 范围 2..500 |
| `!text <文本>` | 向当前焦点输入文本，经统一路由调用 `input_text` 能力（64 字符分块）；`!type` 为别名；不自动回车，文本须单行 |
| `!key <按键名>` | 发送特殊按键，经统一路由调用 `press_key` 能力（如 `home`、`enter`、`delete`、`volumeUp`） |
| `!safe on` | **进入安全模式（禁用全部插件）**：写标记 `<jbroot>/var/mobile/.eksafemode` + respring（只清 SpringBoard） |
| `!safe on all` | 写标记 + `jbctl reboot_userspace`：**所有进程**都不再注入 tweak（约 30-60 秒，会杀光 App） |
| `!safe off` | 先删掉安全模式标记，再强制结束 SpringBoard（退出安全模式） |
| `!safe off all` | 先确认安全模式标记删除成功，再重启整个用户空间 |
| `!safe respring` | 只重启 SpringBoard |
| `!safe status` | 查安全模式状态（标记 / 软链 / 退出办法） |
| `!ureboot confirm` | 重启用户空间；不修改安全模式标记，也不重启整机 |
| `help` / `?` | 显示完整命令菜单 |

`!hook list`、`!re trace list/log` 等直接写 socket 的专用输出不进入
`!grep` 缓存；缓存按客户端连接隔离，并在连接关闭时清除。

4322 守护进程菜单中，`o` 会进入安全模式并重启用户空间；`m` 会打开安全模式向导：

```text
1  进入安全模式（只重启 SpringBoard）
2  进入安全模式并重启整个用户空间
3  退出安全模式（只重启 SpringBoard）
4  退出安全模式并重启整个用户空间
5  只重启 SpringBoard（不修改安全模式标记）
s  查看状态
```

4322 主菜单按 `b` 也可以直接重启 SpringBoard，执行前会再次确认；该操作不会修改安全模式标记，也不会重启整机或用户空间。

> **`!vc top` 实战**：拿到地址后可继续 `!class <控制器类名>` 看它的属性/方法，
> 或 `!mem read <地址> 64` 读控制器对象内存。切到 App 任意页面再发 `!vcapp top` 即可看该页面顶层控制器。

> **地址安全**：地址要**当次会话现取现用**（`!vc` / `!vc top` / `!vcapp top` 输出里直接带）。
> 重启/respring 后旧地址作废；`!ivars` / `!mem read` 对悬垂地址会自动拒绝并提示，不会崩进安全模式。

> **文本颜色**（iTerm2）：
> - 控制台直接响应（`!vc top`、`!class` 等）→ **彩色**（类名青、地址黄、标题蓝、错误红、成功绿）
> - 跨进程 syslog 抓取（`!front`、`!vcapp`）→ 无色（syslog 渲染不了 ANSI）

### 4.1 复刻索引 `!idx`：头文件 + selector 映射 + 基线对照

`!idx` 把原版 class-dump 头文件、`selector-map.md`（复刻源码里的 `// 原 selector：` 注释）和复刻源码引用
编成一份 JSON，放进设备后即可在**一个会话**里回答三件事：

1. 这个 `类 + selector` 在原版声明里是什么签名（例如 `v@:BB`、`{CGSize=dd}@:d`）；
2. 它是否已经有复刻实现/被复刻源码引用（避免重复复刻），以及原版 RVA；
3. 运行时签名和声明是否一致、`!hook` 模板是否支持（避免无谓试错）。

索引由主机生成后推到设备（上传目录与 SpringBoard 同视图，`!idx load` 会自动找最新一份）：

```sh
python3 -B tools/odbg_recon_index.py \
  --headers <原版头文件目录> \
  --selector-map <项目 docs/reference/selector-map.md> \
  --sources <项目 Sources 目录> \
  --out /tmp/odbg-recon-index.json
```

| 命令 | 作用 |
|---|---|
| `!idx load [路径]` | 载入索引（默认找 Preferences 或 ios-mcp 上传目录里最新的 `*odbg-recon-index.json`） |
| `!idx status` | 索引统计（类/方法/可映射签名/已复刻） |
| `!idx find <selector>` | 按 selector 命中类、声明签名、RVA、是否已复刻、复刻源码引用 |
| `!idx class <类名>` | 列该类全部方法及状态 |
| `!idx check <类名> <selector>` | 运行时签名 vs 头文件声明签名；提示能否 trace |
| `!idx base load <路径>` / `!idx base check` | 用已存的原版取值基线逐条对照当前 trace 日志 |

**基线对照解决“来回切原版/复刻”**：原版取值只需采一次并固化成 JSON，之后副本在同一个会话里挂 trace，
`!idx base check` 直接给出 PASS/DIFF/MISSING，不必再切回原版复测。

```json
{"entries": [
  {"selector": "TOJBMETHOD031:", "expect": "size=(266.6000,577.8400)", "note": "建窗尺寸"}
]}
```

`!hook` 成功后会自动追加一行 `[!idx]` 提示：该 selector 的声明签名、是否已复刻、复刻源码里哪些文件引用过。
索引缺失时该提示不出现，其余功能不受影响。

### 5. 手机操作：打开 App、截图、触摸与取回文件

本节对应 1.0.203 的 4321 命令 `!open`、`!screen`、`!shot`、`!hid status`、`!tap`、`!swipe`、`!long`、`!drag`，以及 4322 的 `!get` 和主机客户端 `tools/odebug_mobile.py`。所有裸命令都带认证前缀 `AUTH <令牌> <命令>`；主机客户端会自动加 AUTH。安装新版 tweak 后先重载 SpringBoard，再使用本节命令。

#### 5.1 `!open <bundleId|URL> [waitMs]`：打开 App 或提交 URL

| 输入 | 行为 |
|------|------|
| `!open com.apple.Preferences` | 按 bundleId 调 `openApplicationWithBundleID:` |
| `!open prefs:root=WIFI` | 参数含 `:`，按 URL 调 `openSensitiveURL:withOptions:` |
| `!open com.apple.nonexistent.app` | 系统拒绝时返回 `FAIL: 系统拒绝打开 ...` |
| `!open prefs:root=Repair%20NFC` | 只提交 URL；是否进入某个设置子页由系统决定，须截图确认 |

- 参数不得含空白；URL 中的空格先做百分号编码（如 `%20`）。
- 可选 `waitMs` 是调用与前台确认的总等待窗，范围 **0..10000**，默认 **3000**；0 表示不等后台调用、通常立即返回 `PENDING`。
- 调用仍在后台队列执行，不阻塞 SpringBoard 主线程。
- bundleId 结果：
  - `OK: 已确认前台=<bundleId>（系统接受打开请求并完成前台切换）`：已确认前台切换。
  - `ACCEPTED: 系统已接受打开请求，但 <waitMs>ms 内未确认前台（当前=<bundleId|UNKNOWN>）`：系统接受但等待窗内未确认；用 `!shot` / `!ps` 复核。
- URL 结果：`OK: 系统已接受 URL <URL>；当前前台=<bundleId|UNKNOWN>（URL 落地页面无法按 bundleId 校验；用 !shot 核对）`。URL 的 `OK` 仍只证明系统接受请求，不保证某个设置子页或网页已显示。
- `PENDING: 打开请求在 <waitMs>ms 等待窗内未返回...`：后台调用仍在处理；稍后用 `!shot` / `!ps` 查看。
- `FAIL: ...`：参数解析失败、系统拒绝、selector 不可用或抛出异常。

#### 5.2 `!screen` 与 `!shot`

`!screen` 只读，输出两类坐标空间和当前交互状态：

```text
fixed=(x,y 宽x高) interface=(x,y 宽x高)
orientation=<方向> locked=<YES|NO|UNKNOWN> lockedKnown=<YES|NO> screenOn=<YES|NO|UNKNOWN> screenOnKnown=<YES|NO>
lockScreenVisible=<YES|NO|UNKNOWN> lockScreenVisibleKnown=<YES|NO> conflict=<YES|NO>
interactionAllowed=<YES|NO> reason=<拒绝原因或 none>
```

- `!tap` / `!swipe` / `!long` / `!drag` 使用 **`fixed`** 坐标空间，并校验坐标在其范围内；不要把截图文件像素尺寸直接当作坐标。
- `interactionAllowed=NO` 时 HID 命令返回 `BLOCKED: HID 屏幕状态门拒绝: ...`，此时先解锁屏幕、关闭冲突的锁屏/覆盖状态。
- `!shot [绝对路径]` 把当前屏幕保存为 JPEG；只接受一个绝对路径，默认 `/tmp/ODebugShot.jpg`。成功返回 `OK: screenshot 已保存 <路径>`。
- 文件保存在设备上，不在命令响应里；用 4322 `!get` 取回，取回方式见 5.4。
- 截图不改变屏幕内容。截图后的 OCR 或文本识别由电脑侧工具完成，ODebug 内置命令不包含 OCR。

#### 5.3 `!tap`、`!swipe`、`!long`、`!drag`：触摸注入

| 命令 | 参数与默认值 | 范围 / 说明 |
|------|--------------|-------------|
| `!tap x y` | 单个屏幕点 | 必须在 `fixed` 范围内 |
| `!swipe x1 y1 x2 y2 [ms] [steps]` | 默认 `ms=300`、`steps=20` | `ms` 1..30000；`steps` 1..500；起点和终点都要在范围内 |
| `!long x y [ms]` | 默认 `ms=500` | `ms` 1..30000；生成终点 `(x+0.5, y+0.5)` 也要在范围内 |
| `!drag x1 y1 x2 y2 [holdMs] [moveMs] [steps]` | 默认 `holdMs=500`、`moveMs=300`、`steps=20` | `holdMs`、`moveMs` 0..30000；`steps` 2..500；起点和终点都要在范围内 |

- 命令在 HID 串行队列执行；参数不是有限数字、参数个数不符时返回 `FAIL: ...`，越界或屏幕状态不允许时返回 `BLOCKED: ...`。
- `OK: HID 事件已提交` 只说明事件已交给系统，**不能证明页面已变化**。随后用 `!shot` 做前后对比，或用 `!front` / `!ps` 验证前台变化。
- 每次手势注入前会重新解析当前内置触摸屏服务的 SenderID；该服务不可用时回退旧固定值。出现“已提交但页面不动”时先用 `!screen`、`!hid status` 检查状态，再重载 SpringBoard 后复测。

注入前可执行只读自检（不构造事件、不调用 dispatch）：

```text
AUTH <令牌> !hid status
```

输出包含 `touchscreenService=<ID|UNKNOWN>`、`senderID=<当前使用值>`、`source=dynamic|fallback`、`fixed=(...)`、`interactionAllowed=YES|NO`，以及最近一次提交的 `senderID/source/at/count` 和 `lastRequest=...`。`last=尚未提交过 HID 事件` 表示本进程还未注入过；`submitted` 仍不是系统消费或页面变化的证据。

主机客户端的 HID 子命令默认只发送手势；加 `--verify` 会先截图、执行手势、等待 `--settle`（默认 0.8 秒）再截图，并比较前后 SHA-256：

```bash
python3 tools/odebug_mobile.py tap 180 277 --verify
python3 tools/odebug_mobile.py swipe 215 800 215 220 300 20 --verify
```

`verify: screen changed=YES` 只说明前后截图字节不同，仍可能由时钟、动画等引起；需要语义确认时查看保存的截图或另做 OCR。

示例：

```text
AUTH <令牌> !screen
AUTH <令牌> !swipe 215 800 215 220 300 20
AUTH <令牌> !shot /tmp/ODebugShot.jpg
```

#### 5.4 `!get <路径> [最大字节]`：从 4322 取回文件

```text
AUTH <令牌> !get /tmp/ODebugShot.jpg
```

- 只读；只接受普通文件，目录、指向非普通文件的符号链接和不存在路径会明确报错。
- 默认最大 **1048576 字节（1 MiB）**；第二个参数可显式提高上限，范围 1..4194304（4 MiB）。文件大小超过上限时拒绝读取。
- 成功响应格式：

```text
OK: file=/tmp/ODebugShot.jpg bytes=72612
-----BEGIN BASE64-----
<base64，每行 64 字符>
-----END BASE64-----
```

- 在电脑端保存两个标记之间的内容为 `/tmp/shot.b64`，再解码：

```bash
base64 -D < /tmp/shot.b64 > /tmp/ODebugShot.jpg   # macOS；GNU base64 用 -d -i
file /tmp/ODebugShot.jpg                           # 期望显示 JPEG image data
```

主机客户端可直接完成截图→取回→base64 解码，或读取任意普通文件；`shot` 默认保存到本地 `ODebugShot.jpg`：

```bash
python3 tools/odebug_mobile.py shot --out /tmp/ODebugShot.jpg
python3 tools/odebug_mobile.py get /tmp/ODebugShot.jpg --out copy.jpg
python3 tools/odebug_mobile.py get /tmp/ODebugShot.jpg --max-bytes 2097152 --out shot.jpg
```

#### 5.5 完整闭环示例

在 4321 上准备页面、读取坐标、触摸并再次截图：

```text
AUTH <令牌> !screen
AUTH <令牌> !open com.apple.Preferences 3000
AUTH <令牌> !hid status
AUTH <令牌> !ps Preferences
AUTH <令牌> !shot /tmp/ODebugShot-before.jpg
AUTH <令牌> !tap <x> <y>
AUTH <令牌> !shot /tmp/ODebugShot-after.jpg
```

在 4322 上取回图片：

```text
AUTH <令牌> !get /tmp/ODebugShot-after.jpg
```

当前版本没有删除根文件系统 `/tmp` 截图的内建命令；`!run <jbroot>/usr/bin/rm -f /tmp/...` 只会作用于 jbroot 的 `/tmp`（roothide 下 `/tmp` 会被重定向），无法清理 4321 写出的截图；这些截图会在设备下次重启后自动清除。`<jbroot>` 可用 `AUTH <令牌> !safe status` 输出中的真实 jbroot 路径替换；`!run` 直接按参数启动可执行文件，不经 shell，因此不要使用管道、重定向或 `&&`。

同一流程用主机客户端：

```bash
python3 tools/odebug_mobile.py smoke
python3 tools/odebug_mobile.py open com.apple.Preferences
python3 tools/odebug_mobile.py shot --out before.jpg
python3 tools/odebug_mobile.py tap <x> <y> --verify
python3 tools/odebug_mobile.py get /tmp/ODebugShot.jpg --out after.jpg
```

#### 5.6 主机客户端 `tools/odebug_mobile.py`

只用 Python 3 标准库，负责 AUTH、4321/4322 端口选择、去掉控制台欢迎行、按 `__ODEBUG_END__` 收包、base64 解码和截图落盘。默认连接参数：

- `--host`：默认 `ODEBUG_HOST`，未设置时 `127.0.0.1`；设备 WLAN 直连时可设为手机 IP。
- `--console-port` / `--daemon-port`：默认 4321 / 4322。
- `--token`：默认 `ODEBUG_TOKEN`（兼容 `ODEBUG_WIRE_TOKEN`）；不要把令牌写进命令历史或提交到仓库。
- 全局选项（`--host`、`--token`、`--timeout` 等）要放在子命令之前；子命令自己的选项（如 `shot --out`、`tap --verify`）放在子命令之后。

常用子命令：

| 子命令 | 作用 | 示例 |
|--------|------|------|
| `raw-console <命令...>` | 原样发一条 4321 命令 | `raw-console !screen` |
| `raw-daemon <命令...>` | 原样发一条 4322 命令 | `raw-daemon !ps odebugd` |
| `open <bundleId\|URL> [waitMs]` | 打开 App/URL，返回 OK/ACCEPTED/PENDING/FAIL | `open com.apple.Preferences 3000` |
| `screen` | 读取坐标空间与状态门 | `screen` |
| `hid-status` | 读取 SenderID 自检信息 | `hid-status` |
| `shot [--out 文件]` | 截图→4322 `!get`→base64 解码保存 | `shot --out before.jpg` |
| `get <设备路径> [--out 文件] [--max-bytes N]` | 取回普通文件 | `get /tmp/a.txt --out a.txt` |
| `tap/swipe/long/drag ... [--verify]` | 发送 HID 手势；`--verify` 比较前后截图 SHA-256 | `tap 180 277 --verify` |
| `text <文本>` | 4321 `!text`：向当前焦点输入文本（不自动回车，可含空格与中文，不能含换行） | `text "你好 world"` |
| `key <按键名>` | 4321 `!key`：发送特殊按键（按键名不能含空白） | `key enter` |
| `doctor` | 只读连接检查：4321 `!screen`、`!hid status` 与 4322 `!ps odebugd`，输出中文通过/失败结论 | `doctor` |
| `smoke` | 只读检查 4321 `!screen`、`!hid status`、4322 `!ps odebugd` | `smoke` |

`--verify` 遇到非 `OK: HID 事件已提交` 的响应会跳过对比并返回非零；截图字节变化不是语义变化的证明。客户端不会自动删除设备上的 `/tmp/ODebugShot.jpg`：roothide 下 4322 `!run` 子进程的 `/tmp` 是 jbroot 的 `/tmp`，删不到 4321 写到根文件系统的截图；该截图位于易失目录，设备下次重启后自动清除。

**中文帮助与连接检查**：`python3 tools/odebug_mobile.py --help`、`python3 tools/odebug_mobile.py doctor --help` 等输出均为中文；子命令名称与 `--verify`、`before:`/`after:`/`verify: screen changed=` 等输出格式保持不变，旧脚本可以继续解析。

```bash
# 1) 只读检查：端口转发、令牌、插件、HID 与守护进程是否就绪
python3 tools/odebug_mobile.py --token <令牌> doctor
# 2) 先截一张图，再点击并对比前后画面
python3 tools/odebug_mobile.py --token <令牌> shot --out before.jpg
python3 tools/odebug_mobile.py --token <令牌> tap 180 277 --verify
```

**分组证据导出**：全局选项 `--evidence-dir <目录>` 会把本轮操作写入固定分组，目录必须是新目录或空目录（已有内容时直接报错且不改写已有文件）；`--evidence-zip <文件.zip>` 在本轮结束时再打包成单个压缩包（需同时给出 `--evidence-dir`）：

| 分组 | 位置 | 内容 |
|------|------|------|
| 身份 | `manifest.json` 的 `groups.identity` | 目标主机、4321/4322 端口、`!screen` 契约行、`!hid status` 行、守护进程是否在线 |
| 结果 | `results/results.json`、`results/commands.jsonl` | 退出码、每条命令的通道/耗时/是否成功、`doctor`/`smoke`/`--verify` 的检查项 |
| 日志 | `logs/console.log`、`logs/daemon.log` | 经脱敏的 4321/4322 命令与响应记录 |
| 截图 | `screenshots/NNN-<标签>.jpg` | `shot` 截图，以及 `--verify` 的 `before`/`after` 两张截图与 SHA-256 |
| 完整性 | `integrity/checksums.json` | 上述受管证据文件的字节数与 SHA-256；`manifest.json` 的 `groups.integrity` 再登记清单自身的 SHA-256 与条目数 |

证据目录与压缩包只使用 Python 标准库写入；令牌只从 `--token` 或 `ODEBUG_TOKEN` 读取，`AUTH <令牌>` 前缀与独立的令牌串在写入前统一替换为 `***`，`manifest.json` 中 `token_included` 恒为 `false`。不要把令牌本身写进命令历史、脚本或证据目录里的自定义文件名。`doctor` 为只读命令，不会点击、注入或修改手机状态。

**封存与校验**：一轮结束时 `finalize` 先计算 `results/`、`logs/`、`screenshots/` 的清单，再以原子替换写入 `manifest.json`，之后记录器拒绝继续追加或重复封存。`--evidence-zip` 会先校验源目录，再写入同目录临时文件并校验压缩包内每个受管条目的字节数与 SHA-256，全部通过后才原子替换目标文件；源目录被改动、自检失败或磁盘写入失败时命令返回非零，已有旧压缩包不受影响。缺少文件、多出未登记的受管文件、符号链接、大小或内容变化、清单被改动都会使校验失败。事后可单独校验目录或压缩包：

```bash
python3 tools/odebug_evidence.py verify /path/to/evidence-run
python3 tools/odebug_evidence.py verify /path/to/evidence-run.zip
```

校验通过输出“证据完整性校验通过”并返回 0；发现问题逐条列出并以非零退出。校验用于发现目录封存后的改动，不是数字签名，也不替代对截图内容和脱敏范围的检查。

### 6. 查看任意 App 的视图树 / 最上层控制器（跨进程）

**前置**：在 设置 → ODebug → 注入调试目标应用 里勾选目标 App，**重启该 App**。

**看完整视图树**：
```bash
# 1) 控制台发通知（设备 SSH 或 iproxy）
nc 127.0.0.1 4321
AUTH <令牌> !vcapp tv.danmaku.bilianime
# 2) 电脑上查看目标 App 打印的视图树
idevicesyslog | grep -A 100 "VCDump"
```

输出示例：
```
[open] /VCDump [tv.danmaku.bilianime]:
keyWindow: BiliWindow {{0, 0}, {430, 932}}
<UILayoutContainerView> frame=(0,0,430,932) -> BFCNavigationController
  <UIView> frame=(0,0,430,932) -> BBListHome.HomeViewController   ← 当前页面的控制器
```

**只查最上层控制器 + 内存地址**：
```bash
AUTH <令牌> !vcapp top
idevicesyslog | grep -A 5 "VCDumpTop"
```
输出示例：
```
[open] /VCDumpTop [tv.danmaku.bilianime]:
Top: BBPegasusSwift.BBPegasusViewController 0xf1e070c00
```
切到任意页面再发 `!vcapp top`，即可拿到该页面的顶层控制器和地址。

---

## 工作原理（架构）

### 数据流：设置里选 App → 查看它的视图树

```
① 设置里勾选 App → TANOpenDebugAltListController 保存
   ├─ CFPreferences 写 debugInjectedApps（注入目标数组）到 com.tanyou.opendebug.settings
   └─ CFPreferences 写 Filter（Bundles = springboard + 选中 App）到同一域
② cfprefsd 把该域写盘为真实文件 /var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist
③ ODebug.plist（软链）→ 指向该 plist 文件
   └─ roothide loader 启动进程时读 ODebug.plist，跟随软链读到 Filter
④ Filter 命中的 App 启动 → ODebug 被注入 → %ctor 运行
   └─ 非 SpringBoard 进程（isTarget = !isSB）→ 注册 Darwin 监听
      com.tanyou.open/dumpVC（完整树）与 com.tanyou.open/dumpVCTop（仅最上层控制器）
⑤ 控制台发 `!vcapp <bundleId>` / `!vcapp top` → 广播对应 Darwin 通知
⑥ 目标 App 收到通知 → dump 完整视图树 或 沿 presented/容器链找最上层控制器 → 打印到 syslog
⑦ idevicesyslog | grep VCDump / VCDumpTop 查看
```

**`!vc top` 找最上层控制器的算法**：从 `keyWindow.rootViewController` 出发，沿
`presentedViewController` → `topViewController`(导航栈) / `selectedViewController`(tab) /
`childViewControllers.lastObject`(通用容器) 走到最顶层，输出 `类名 + %p 地址`。

### 为什么用"软链 + CFPreferences"？

调试过程中踩过的坑：

| 方案 | 结果 |
|------|------|
| Settings 直接写 `/var/jb/.../ODebug.plist`（NSFileManager） | ❌ 沙盒容器虚拟化，写不到真实路径 |
| SpringBoard 侧写（mobile） | ❌ 同样写不了 `/var/jb`（容器访问控制 EPERM） |
| LaunchDaemon（root + no-sandbox） | ❌ 能写 /tmp，但 jbroot 容器路径仍 EPERM（容器级限制） |
| `ODebug.plist` 软链 → `/var/mobile/Library/Preferences/...`（NSFileManager 写） | ❌ Settings 写的还是容器路径 |
| **CFPreferences 写 Filter + 软链指向该域 plist** | ✅ **cfprefsd 写真实文件，loader 跟软链读到** |

**核心认知**：iOS 上唯一能让 App（Settings）写"真实共享文件"的途径是 CFPreferences（经 cfprefsd），
而 loader 读取的 `DynamicLibraries/*.plist` 是容器内路径、不可写。用**软链**把两者桥接。

### 为什么注入目标判断用 `!isSB` 而非读偏好？

被注入的非 SpringBoard 进程**本身就证明它被选中了**（loader 是根据 Filter 注入的）。
运行时再读 `debugInjectedApps` 会失败：CFPreferences 跨 App 读不到别的域，
沙盒也挡直接读 plist 文件。所以 ctor 里 `isTarget = !isSB` 即可。

---

## 开发者指南：如何添加新命令

所有命令都在 `src/TANDebugConsole.m` 的 `TANDebugConsoleEvaluateCommand()` 函数里，每个命令是一个 `if` 分支。
按这 5 步添加：

**1. 在 `TANDebugConsoleEvaluateCommand()` 加分支**（放在同类命令附近，如类相关→`!class` 后）：

```objc
// !hello [名字] - 示例命令
if ([raw isEqualToString:@"!hello"] || [raw hasPrefix:@"!hello "]) {
    NSString *arg = [raw hasPrefix:@"!hello "]
        ? [[raw substringFromIndex:7] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]
        : @"";
    if (arg.length == 0) { tan_sendRsp(fd, @"用法: !hello <名字>，如 !hello 世界"); return; }
    NSString *result = [NSString stringWithFormat:@"你好，%@！", arg];
    tan_sendRsp(fd, result);
    return;
}
```

**2. `tan_helpText()` 菜单加一行**（用户 `help` 能看到）。

**3.（可选）`odebug.sh` 菜单和 case 加快捷键。**

**4. README 命令表加一行。**

**5. 构建 + 同步镜像。**

### 规范要点

| 项 | 规范 |
|----|------|
| 命令格式 | `!命令名 [参数]`，统一 `!` 前缀、小写 |
| 参数截取 | `substringFromIndex:` = `!`+命令名+空格。如 `!hello` 是 6 字符 → `:7` |
| 缺参提示 | `用法: !命令 <参数>，如 !命令 示例` |
| 私有 API | 用 `valueForKey:`（KVC）访问，避免编译期依赖私有头 |
| 崩溃保护 | 私有对象访问用 `@try/@catch` 包住 |
| 响应 | 统一 `tan_sendRsp(fd, 结果)` 后 `return` |
| 认证 | 客户端发 `AUTH <token> <命令>`，`tan_authParse` 去前缀，`TANDebugConsoleEvaluateCommand` 收纯命令 |
| 编译 | 控制台代码在 `#ifdef DEBUG` 块内 |

### 关键细节

- `performSelector` 有 ARC 警告：用 `#pragma clang diagnostic ignored "-Warc-performSelector-leaks"` 或 KVC。
- 大输出 `tan_sendRsp` 已循环写完整，不怕长结果。
- 现有命令实现是最好参考：`!class`（参数解析）、`!inheritance`（KVC 链）、`!bundle`（私有类+performSelector）。

## 安全模式（禁用全部插件）

`!safe` 与设置页「进入安全模式」开关做的是同一件事：往 mobile 可写的位置写一个标记文件，再重启相关进程。
机制与取舍（2026-10-06 真机单变量对照实测）：

| 环节 | 做法 | 说明 |
| --- | --- | --- |
| 注入器检查的路径 | `<jbroot>/basebin/.safe_mode` | `postinst` 把它做成软链；实测注入器**跟随软链**（悬空软链 ⇒ 不算存在，仍正常注入）；该目录 `root:wheel 0755`，mobile **写不了** |
| ★ 真正决定生死的文件 | **`<jbroot>/var/mobile/.eksafemode`** | 注入器解析软链时用的是 **jbroot 侧** 的 `/var/mobile` ⇒ 实际路径 = `/private/var/mobile/Containers/Shared/AppGroup/.jbroot-XXXX/var/mobile/.eksafemode` |
| 为什么不能写真实 `/var/mobile/.eksafemode` | 写了**无效** | 实测写它 + respring ⇒ 新 SpringBoard 仍 47 个 tweak（`<jbroot>/var/mobile` 与真实 `/var/mobile` 是不同 inode 的两个目录） |
| 谁写标记 | SpringBoard（mobile 501）`fopen(...,"w")` / `unlink` | `<jbroot>/var/mobile` 是 `mobile:mobile 0755` ⇒ 控制台命令与设置页开关跑在 SpringBoard 里即可，**不需要 root 组件** |
| 生效时机 | 进程**启动时**判断一次 | 已在运行的进程不受影响 ⇒ 必须重启才生效 |
| 生效范围 | 只影响新启动的进程 | 只 respring ⇒ 只有 SpringBoard 干净；`!safe on all`（`jbctl reboot_userspace`）⇒ 整个用户空间干净 |
| 进入方式 | `kill(SpringBoard, SIGKILL)` | **不能用 SIGTERM / sbreload**：安全模式处理器会接住正常退出信号并删掉标记 |

真机对照（探针统计新进程里的 `TweakInject/*.dylib` 数量）：

| 标记状态 | 新进程 tweakinject | 结论 |
| --- | --- | --- |
| 不存在 | 2（Choicy、Crane） | 正常注入 |
| 普通文件 | 0 | 安全模式生效 |
| 悬空软链 | 2 | 检查跟随软链，悬空不算存在 |
| 软链 + 目标文件（由 SpringBoard 创建） | 0 | mobile 一人即可开关 |
| 目标文件被 SpringBoard 删除 | 2 | 恢复注入 |
| 标记写在**真实** `/var/mobile/.eksafemode` | 47 | **无效**：注入器不看这个文件（`!safe on` 早期版本踩过的坑） |
| 标记写在 **`<jbroot>/var/mobile/.eksafemode`** | **0** | ★ 端到端验证通过（插件自己写 + respring ⇒ 新 SpringBoard 0 个 tweak） |

端到端实测（2026-10-06，本机 roothide 真机）：

- `!safe on`（控制台，令牌 = 自己在设置里设的那个）⇒ 标记由 SpringBoard 自己写入（内容 `[…] ODebug 安全模式标记`），SpringBoard 31678 → 31739，`tweakCount 47 → 0`；删标记 + respring ⇒ `tweakCount 47` 恢复。
- `!safe on all` ⇒ 标记 + `launchctl reboot userspace`，**19 秒**后设备回来且标记保留；新建进程 `TweakInject = []`，守护进程 `locationd / runningboardd / gpsd` 全部 `[]` ⇒ **整个用户空间干净**；exit 后 SpringBoard 恢复 47 个 tweak（已在跑的守护进程要等各自 respawn 才恢复注入）。

⚠️ 安全模式下本插件（tweak）也不注入，TCP 控制台（4321）**直接不可用** —— 这是安全模式的**定义**（所有 tweak 都不注入）：没有 `ODebug.dylib` 就没有 4321 控制台。
`frida` 在安全模式里之所以能用，是因为 `frida-server` 是 **LaunchDaemon**（root、非 tweak），从进程外注入。

> ★ **2026-10-07 更新：这个限制已经被 `odebugd` 从根上解掉了**（见下节）。
>   `odebugd` 同样是 LaunchDaemon（安全模式照旧运行），它会把 `ODebug.dylib` 从**进程外**
>   注入正在运行的 SpringBoard ⇒ **不需要 respring，4321 控制台自己就回来了**。
>   电脑侧脚本走 frida 通道（上表的通道 B）仍然保留，用来处理「连 odebugd 都不在」的极端情况。

`odebug.sh` 的 `m` 做了**双通道自动切换**（`safemode_do` / `console_alive`）：

| 通道 | 何时用 | 实际动作 |
| --- | --- | --- |
| A 插件控制台 | 控制台还在应答（正常模式） | `!safe on` / `on all` / `off` / `respring` / `status` |
| B 电脑侧 frida | 控制台不可达（已在安全模式 / SpringBoard 刚崩） | `tools/safemode_frida.py enter` / `enter-ureboot` / `exit` / `status` |

- 进入：`m` → `on`（回车也行）⇒ 写标记 + SIGKILL SpringBoard，约 15 秒后新 SB `tweakCount 0`；
- 退出：`m` → `off` ⇒ 控制台已死 ⇒ 自动 `frida exit`：**先删标记、再** SIGTERM SpringBoard ⇒ `tweakCount 47` 恢复；
- frida 解释器查找顺序：`$ODEBUG_FRIDA_PY` → `~/.frida-env/bin/python3` → `python3`；工具路径可用 `$ODEBUG_SAFEMODE_TOOL` 覆盖；
- 另一个常见坑：有些终端启动器会把子进程 **stderr 丢给 /dev/null**，而 bash 的 `read -p` 提示符正是写 stderr 的 ⇒ 看起来「卡住、没有提示」。本脚本已把提示改为 `printf`（stdout）+ `exec 2>&1`。

其它退出通道（不依赖电脑，都是非 tweak 通道）：

1. 设备内 SSH：`iproxy 2222 22` 后 `ssh -p 2222 root@127.0.0.1`（`com.openssh.sshd` 是 LaunchDaemon，安全模式照旧活着）；
2. Filza / DFTerminal：删掉 `<jbroot>/var/mobile/.eksafemode`（Filza 里通常显示为 `/var/mobile/Containers/Shared/AppGroup/.jbroot-XXXX/var/mobile/.eksafemode`）后 `sbreload`；
3. 正常模式下取消：设置页关掉「进入安全模式」开关（安全模式里设置页打不开）。

安全模式下的端到端实测（2026-10-06 真机，就用 `odebug.sh` 自己走两个通道）：

- `m` → `on` ⇒ `✅ 标记已写入 …/var/mobile/.eksafemode` ⇒ 复查 SpringBoard `32575`：`TweakInject {'n': 0, 'hasODebug': False}`；
- 安全模式里 `m` → `off` ⇒ `ℹ️ 控制台不可达 → 用 frida 通道删标记并重启 SpringBoard` ⇒ `unlinked_flag: 0`、`killed: 15` ⇒ SpringBoard `32603`：`{'n': 47, 'hasODebug': True}` ✅

卸载行为：`layout/DEBIAN/postrm` 会删掉软链与标记文件，避免卸载后设备仍停在安全模式。

---

## odebugd：常驻调试服务（安全模式下也不失联）

`odebugd` 是**独立于 tweak 的 LaunchDaemon**（`/usr/bin/odebugd`，root）。
安全模式只拦 tweak，拦不住 LaunchDaemon ⇒ **安全模式下 4321 死了、4322 还活着**，
于是它既是应急调试通道，又是把 4321 救回来的注入器。

### WLAN 直连模式（1.0.142 起，1.0.143 收进设置页）

- **设置页「WLAN 直连」开关（1.0.143）**：一个开关统管 4321+4322（偏好 `debugBindAll`）。4321 改后需 respring；4322 重启后生效（`!restart` 或重启手机）。打开 ⇒ 同网段电脑**免数据线直连 `手机IP:4321/:4322`**，token 鉴权照旧；`!net` 随时查当前绑定与手机各网卡 IP。
- 显式覆盖（优先于设置页）：`ODEBUGD_BIND` 环境变量 / `--bind` 参数（`0.0.0.0`/`lan`/`any` 开，`127.0.0.1` 关）。
- 自给自足命令：`!putb <路径> <base64>`（分段上传）+ `!pute <路径>`（收尾 chmod）、`!dpkg <deb>`（用 jbroot 的 dpkg 装包）、`!restart`（自杀，launchd 拉起新版）⇒ **纯 Wi-Fi 即可传包/升级自己**。1.0.182 起，主机上传器先从 `!safe status` 读取当前 jbroot，写到 `<jbroot>/var/tmp`，每段读取到 `__ODEBUG_END__` 后继续，最后要求 `!ls` 能看到完整文件；这避免 `/var/mobile/Media` 或 `/tmp` 映射导致 `!pute` 成功而 `!dpkg` 报 ENOENT。
  - ⚠️ roothide 路径戏法：daemon 视角的 `/tmp` 实际落在真实 `/rootfs/private/var/tmp` ⇒ `!dpkg` 要用 `/rootfs/private/var/tmp/xxx.deb` 这个 dpkg 子进程视角的路径（真机踩过：daemon 视角路径 dpkg 报 ENOENT）。
- Mac 侧：`odebug_console.py --host <手机IP> --port 4322 --token ty '<命令>'`（`--host` 时不起 iproxy）。
- 备选通道：SSH（如有）`ssh -L 4322:127.0.0.1:4322` 隧道照样可用。
- 🔐 安全提示：开 LAN 监听后凭 token 一层鉴权，仅建议在**可信家庭网段**开启；改回 `127.0.0.1` 后 `!restart` 即恢复仅本机。


| 文件 | 作用 |
|------|------|
| `src/odebugd.m` | 服务本体：命令解析 + 进程外注入器（约 1500 行，单文件） |
| `layout/Library/LaunchDaemons/com.tanyou.odebugd.plist` | LaunchDaemon（`RunAtLoad` + `KeepAlive`、`UserName root`、`ExecuteAllowed`） |
| `layout/usr/share/odebugd/odebugd.ent` | 权限文件：从真机 `/usr/sbin/frida-server.ent` 里挑的最小集合（`platform-application`、`task_for_pid-allow`、`dynamic-codesigning`、`run-unsigned-code`、`com.apple.private.cs.debugger` 等，缺了它 daemon 会被沙盒关住 ⇒ `sysctl` 失败、`task_for_pid` 全挂） |
| `layout/DEBIAN/postinst` | 装完用**设备自带** `<jbroot>/usr/bin/ldid -S<x>.ent` 重签 `odebugd`，再 `launchctl load -w` |
| `layout/DEBIAN/postrm` | `launchctl unload -w` + 删安全模式标记（避免卸载后设备停在安全模式） |

令牌复用插件那套：依次读 `<jbroot>/Library/MobileSubstrate/DynamicLibraries/ODebug.plist` →
`com.tanyou.opendebug.settings.plist` 的 `debugAuthToken`（部署时在设置里自己设），最后兜底环境变量 `ODEBUG_TOKEN`。

电脑侧连接（仓库自带 `odebug.sh` 傻瓜脚本，或手动转发端口后直接对话）：

```bash
./odebug-iproxy.sh                       # 等价于 iproxy 4321 4321（4322 是 odebugd 的端口）
python3 -c "import socket;s=socket.create_connection(('127.0.0.1',4321));print(s.recv(200))"
# 或用 netcat： nc 127.0.0.1 4321
# 注入类命令耗时长（等用户态窗口可能要几分钟），客户端读超时务必开大
```

### 命令

| 命令 | 作用 |
|------|------|
| `!auto status \| on \| off \| run` | **安全模式自动兜底**（默认开）：把 `ODebug.dylib` 自动注入 SpringBoard |
| `!inject <pid\|springboard> [dylib]` | 手动注入（默认 `ODebug.dylib`；会先探依赖，必要时先注 `libellekit`） |
| `!safe status \| on \| on all \| off \| off all \| respring` | 安全模式开关；`off all` 先删标记、确认成功后重启用户空间 |
| `!ureboot confirm` | 只执行 `launchctl reboot userspace`；所有 App 和用户级进程会结束，但 BootSessionID 应保持不变 |
| `!layout status` | 定位 SpringBoard 实际使用的 `RecentAppLayouts.pb.lzfse`、`RecentAppLayouts.pb`、`SBRecentAppLayouts.plist` |
| `!layout clean` | 把找到的布局缓存逐项改名为同目录 `.rescue-backup-yyyyMMdd-HHmmss`；全部移动和校验成功后，仅执行 `launchctl reboot userspace` |
| `!re module [pid\|springboard] [过滤]` | 复刻模块取证；4321 查当前已注入进程，4322 可跨进程检查 SpringBoard/App |
| `!re classes [过滤]` / `!re class <类名>` | 当前进程 Objective-C 类和类结构 |
| `!re ivars <地址> [all]` / `!re vc [top]` | 对象 ivar 与进程内视图层级 |
| `!re selector [-|+] <对象\|类> <selector>` | 只读 selector 的 owner、IMP、类型编码，不调用方法；类名目标默认实例优先再回退类方法，`-` 强制实例方法、`+` 强制类方法，并输出 `requestedKind` / `methodKind` |
| `!re invoke0 <对象\|类> <selector>` | 调用无参数 BOOL getter，并明确输出 `boolValue=0/1`；其他返回类型拒绝调用 |
| `!re snapshot <对象> <ivar>` | 只读单 ivar 的类型、偏移、原始字节和对象值 |
| `!re addr <模块> <0x地址\|+0x偏移>` | strip PAC 后换算模块基址、运行时地址和 IDA 偏移 |
| `!re cache-symbol <cacheUUID> <offset>` | 4321源码只读：先核当前进程缓存UUID/真实范围，再查询已加载库/符号；offset默认十进制，`0x`为十六进制，UUID可含连字符；不匹配、越界或无符号明确拒绝/未解析 |
| `!re ui [过滤] [--depth N] [--max N] [--compact] [--no-constraints]` | 输出可限制深度、节点数和约束的结构化 UIKit JSON；合并 scene windows 与 `UIApplication.windows`，按对象身份去重以纳入独立 overlay 窗口 |
| `!re frida <模块> <偏移> <selector>` | 按 IDA 偏移生成待审阅的 Frida Interceptor 脚本 |
| `!re hook\|intercept <类> <selector>` | 通过 `MSHookMessageEx` 安装签名白名单内的 log-only hook |
| `!re trace add\|list\|log\|remove\|clear` | 管理调用跟踪；`--ttl` 的绝对过期时间会跨 SpringBoard/用户空间重启保存。1.0.183 起，首个 hook 安装时记录日志偏移，`trace log` 只返回本会话追加内容并显示 `sessionOffset=`，不会混入历史菜单或其他 trace。1.0.184 起，4321 和直接 hook 响应也发送 `__ODEBUG_END__`，场景不再为每条命令等待 1.5 秒静默超时 |
| `!re mem read\|patch\|patches\|undo` | 带映射检查的读取、可逆单字节补丁和旧值账本 |
| `!re evidence begin\|input\|status\|end\|stat\|read` | 记录场景，并支持分块读取超过 512 KB 的 JSON |
| `!re evidence crash [数量]` | 关联最近 SpringBoard/Jetsam/backboardd 崩溃及布局、TweakInject 特征 |

`!eval` 在 4321 的后台命令队列执行。表达式若构造 UIView/UIViewController/
UIScene/CALayer，或调用 `alloc`、`init`、`window`、`view`、`layer` 等
主线程限定 selector，必须在调用前 fail-closed；只读视图检查改用
`!re ui`、`!re ivars`、`!re snapshot` 与 `!re vc`。这防止 UIKit 在后台
创建隐式 CoreAnimation 事务而终止 SpringBoard。

`!re snapshot` 对对象头使用 `vm_read_overwrite` 读取 isa 和 ivar 原始字节，
不再直接解引用地址。isa 与 runtime 类表两侧都剥离 PAC 后仍无法匹配时，
对象按已释放或生命周期不稳定处理并拒绝读取。命令仍要求调用者传入当前
PID 下、同一采样时室内取得的活动对象地址。
| `!replica status\|begin\|quarantine\|rollback` | 复刻文件快照、可逆隔离和恢复 |
| `!rescue diagnose\|plan\|apply` | 白屏/白苹果诊断、一次性计划和用户空间救援 |
| `!ps [过滤]` / `!ls <路径>` / `!cat <路径>` / `!plist read <路径>` | `4322` 进程与文件命令；1.0.182 起，`4321` 也提供同一只读 `!ps [过滤]`，便于同一控制台场景同时核对 SpringBoard 与 Preferences PID（`/bin/ps` 在设备上不可用） |
| `!get <路径> [最大字节]` | `4322` 只读下载普通文件，返回带 `BEGIN/END BASE64` 边界的 base64；默认 1 MiB、上限 4 MiB，目录/非普通文件/超限文件明确拒绝，和 `!shot` 配合可取回截图 |
| `!notify watch <名称>` / `!notify log [n]` / `!notify clear` | `4321` 的 Darwin 通知只读观察。1.0.186 起 `log` 从最新 `WATCH-START` 开始返回；用于确认 Preferences 写回通知是否真实到达 SpringBoard，不发送通知也不改偏好 |
| `!imgs <pid> [过滤]` / `!sym <pid> <镜像> <符号>` | 列目标进程镜像 / 调 `dlsym` 解析远端符号 |
| `!tp <pid>` | 可行性探针：`task_for_pid` + 远端 `mach_vm_allocate/protect/write` + `task_threads` |
| `!win <pid\|springboard> [秒]` | 只读采样目标有没有「用户态运行窗口」（注入的前提），给窗口率 |
| `!hj <pid> write [文本]` / `!hj <pid> open <路径>` | 单步验证：劫持一个线程调 `write` / `dlopen` |
| `!exec <pid> [code\|nop\|clone\|raw\|lib]` | 远端线程状态实验台（验证 PAC 约定、匿名页取指等） |
| `!spawn <路径> [参数]` | 起一次性进程（注入靶子） |
| `!run [--timeout <秒>] <路径> [参数]` | 前台执行并捕获 stdout、stderr 与退出码（默认 20 秒，上限 120 秒） |
| `!sys` / `!log [n]` / `!exit` | 系统信息 / 自己的日志 / 断开 |

`!layout clean` 不会删除布局文件，也不会改 `IconState.plist` 或安全模式标记。它先排除 `/var`、`/private/var`、`/rootfs` 与当前 jbroot 路径视图指向的同一 inode，再尝试时间戳改名；已有同名备份时自动追加 `-2`、`-3`。只要任一目标移动或校验失败，本次已经移动的文件会按相反顺序回滚，并且不会重启用户空间。所有文件都成功备份后才调用 `launchctl reboot userspace`，绝不调用整机 `reboot`、`shutdown` 或结束 SpringBoard。4322 菜单中按 `z` 可直接进入该功能，选择 `clean` 时需要再次确认。`!layout status`、`!layout clean` 和 `!sys` 都会显示 `BootSessionID`；正常重启用户空间后该值保持不变，如果变化则说明整机启动链发生了变化。

`!re` 的基础取证命令在目标进程内直接读取 Objective-C runtime、dyld 和视图树；4322 的 `!re module` 通过 `task_for_pid` 只读取远端镜像表。`selector` 和 `snapshot` 不会调用 selector、修改内存或安装 hook。证据会话最多保留 4 MiB，单条记录最多 1 MiB，超出后会明确标记截断。

`!re hook`、`!re intercept`、`!re trace` 和 `!re mem patch` 会改变目标进程状态，属于高风险操作。hook 沿用 `TANHookConsole` 的 ARM64 ABI 签名白名单和纯 C 日志路径，不认识的签名会拒绝安装。白名单包含 `B@:@@`，可直接观察 `gestureRecognizer:shouldReceiveTouch:` 这类返回 BOOL 的双对象 delegate 判定，适合核对 ARC、边缘和悬停条的触摸命中。调用日志包含全局 `seq`、线程标识、参数、double 和返回值。`!re mem patch` 只写一个字节，并且先检查地址是否映射、只读页能否 `vm_protect`；每次写入都会保存旧值到进程内账本。

当前未发布源码的通用trace元数据另含`receiver=%p`，便于在同一PID和采样窗口关联
同一个实际对象；不解引用该地址，也不能跨对象释放或PID变化追读。
`v@:`与`v@:@`正常调用原IMP并返回后，另记`[TANHookReturn]`及同一receiver、
seq、线程；缺原IMP或抛异常不伪报返回。返回事件不重读参数/对象、不调用getter，
旧`[TANHook]`调用计数不变。该事件只证明方法正常返回，不证明整项业务通过。
正常返回的元数据不新增对象保留；原有ARC异常清理边界不由此修复或代签。
其它签名没有新增完成事件；`@@:`仍未支持，C trace的ABI门继续关闭。
此改动已有主机、双片编译和隔离候选包；acd7a2f7…ffc7c65候选已装机，
四实际组件UUID/text及新标记匹配。原版单Notes的063/064两场景已各采同receiver
三nil setter正常返回、270与231返回的10事件序列，并核清理为空、同PID稳定。
这不代签副本或完整资源生命周期。版本仍1.0.197，须按SHA/UUID区分，不能仅凭
版本号认定能力在载。此轮详细回执在TrollOpenJB的唯一台账所链trace-receiver-live证据。

地址换算示例：

```text
!re addr TrollOpenRe.dylib 0x10449a204
!re addr TrollOpenRe.dylib +0x9a204
```

输出同时包含 `loadAddress`、`canonicalImplementation`、`runtimeAddress` 和 `idaOffset`。`!re selector` 现在也会自动附带 IMP 对应的 `loadAddress` 与 `idaOffset`。同名 selector 同时存在于实例和类方法面时，可显式查询：

```text
!re selector -NSObject description
!re selector +NSObject description
```

结构化 UI 示例：

```text
!re ui
!re ui RBDynamicIsland
!re ui RBDynamicIsland --depth 12 --max 400 --compact --no-constraints
```

输出为 `odebug-re-ui-v1` JSON，包含 UIView 类、地址、frame、bounds、hidden、alpha、背景色、layer 圆角/边框、label 字体和颜色、image 尺寸、view controller、subviews 顺序以及 Auto Layout constraints。

过滤模式会包含匹配节点及其完整子树。`--compact` 去除缩进、对象地址和冗余默认字段；`--no-constraints` 移除约束数组；`--depth` 和 `--max` 分别限制深度与输出节点数。JSON 同时返回 `visitedCount` 和 `truncated`，用于判断结果是否完整。

Frida 模板生成示例：

```text
!re frida TrollOpenRe.dylib 0x9a204 -[TOJBClass001 method:]
```

生成的脚本只作为文件内容返回，不会自动执行。它使用 `Module.getBaseAddress` 和 `Interceptor.attach`，并附带 enter/leave 及全局 sequence。

### 原版/复刻版差分采集

原版和复刻版必须分别加载、分别采集，第一次不要同时启用，避免两套 hook 相互覆盖。每次使用相同的场景名、输入和命令顺序：

```text
!re evidence begin notification-card
!re evidence input title=Message
!re evidence input message=Body
!re evidence input icon=AppIcon
!re evidence input appName=Demo
!re module TrollOpen
!re vc top
!re selector 0x对象地址 preferredEdgeOutsetsForLayoutMode:
!re snapshot 0x对象地址 layoutMode
!re evidence end
```

`end` 会返回类似 `/var/mobile/Library/Preferences/ODebugRE/20261121-...-notification-card.json` 的证据文件。用 `!cat <路径>` 取出 JSON，分别保存为 `original.json` 和 `replica.json`。

大型 evidence 使用分块读取：

```text
!re evidence stat
!re evidence read 0x0 262144
!re evidence read 0x40000 262144
```

`read` 返回一行 JSON，`data` 为 base64，并包含 `offset`、`length`、`size` 和 `eof`。场景执行器会自动使用此协议，失败时才回退到 `!cat`。

宿主机使用差分工具：

```sh
./tools/odebug_re_compare.py original.json replica.json \
  --scenario tools/odebug_re_scenario.template.json \
  --out diff-report.json
```

工具会忽略 PID、时间戳、BootSessionID、ASLR slide、IMP 和对象地址等易变内容，按原来的命令顺序比较输入、类、selector、尺寸、状态和视图输出。场景可用 `ignored_inputs` 排除每轮自然变化的输入元数据（如 `runId`、`stage`）；这些键仍可列在 `required_inputs` 中，缺失时仍会报告 pending。退出码：

- `0`：归一化后的证据一致。
- `1`：存在已确认差异。
- `3`：缺少必需输入/命令或证据被截断，结果标为“待证实”。

默认不使用数值容差放行。尺寸或约束不一致会进入 `differences`；无法形成完整证据的项目会进入 `pending`，发布验收时不能把 `pending` 当作通过。

调用顺序的采集示例：

```text
!re evidence begin notification-card-trace
!re evidence input title=Message
!re trace add RBDynamicIslandNotificationLayoutProvider152 preferredEdgeOutsetsForLayoutMode: --ttl 60
触发一次通知卡展示
!re trace log 200
!re trace remove RBDynamicIslandNotificationLayoutProvider152 preferredEdgeOutsetsForLayoutMode:
!re evidence end
```

紧急恢复全部 hook：

```text
!re trace clear
```

它等价于 `!hook clear`，会遍历所有活跃槽位并使用 hook 前保存的原始 IMP 恢复，同时清除持久化 hook 列表。

内存补丁示例：

```text
!re mem read 0x地址 32
!re mem patch 0x地址 0x01
!re mem patches
!re mem undo 1
!re mem undo all
```

补丁编号只在当前进程内有效，进程退出或 SpringBoard 重启后账本清空，不能跨进程恢复。

### 自动化与差分工具

连接已运行的 IDA MCP GUI 实例：

```sh
python3 tools/ida_mcp_http.py decompile \
  '{"addr":"0x5F598","include_addresses":false}' \
  --port 13337 \
  --timeout 30
```

工具会完成 initialize、保存并复用 `Mcp-Session-Id`，支持 JSON 与 SSE 响应，再执行 `tools/call`。本机已对 IDA 13337 的 `TrollOpenJB.dylib` 做了真实反编译回归。

枚举实例可用工具：

```sh
python3 tools/ida_mcp_http.py --port 13337 --list-tools
```

13337、13338、13339、13342 当前均返回 66 个工具。

并行查询多个 IDA 实例中的函数地址：

```sh
python3 tools/ida_mcp_http.py \
  --config analysis/ida-instances.json \
  --workers 4 \
  --out analysis/ida-functions.json
```

配置中的每个实例必须有唯一 `label`，并指定 `endpoint` 或本机 `port`。每个实例可声明
自己的 `functions`、`timeout` 和 `retries`，顶层同名字段作为默认值。工具只并发调用
`lookup_funcs`，按配置顺序输出结构化结果，并保留每个响应实际匹配的请求 ID。
`--dry-run` 只校验配置和生成计划，不连接 IDA。配置格式、输出字段和退出码见
`docs/guides/ida-function-batch.md`。

审计复刻项目写入的 IDA 名称和中文函数注释：

```sh
python3 tools/odebug_ida_name_audit.py \
  /absolute/path/to/renames.json \
  --port 13337 \
  --json
```

该工具保持只读，只调用 `lookup_funcs`、`search_text` 和 `entity_query`，检查函数名称、函数级中文注释、可选全局量和保存记录。缺少注释字段会失败，函数名不能代替注释证据。详细规则见 `docs/guides/ida-name-audit.md`。

`!re trace add` 的 ABI 模板包含 `B@:@@`、`B@:@`、`v@:{CGPoint=dd}`，以及命中测试链 `@@:{CGPoint=dd}@`（对象返回）、`B@:{CGPoint=dd}@`（BOOL 返回）和单 CGPoint 取对象 `@@:{CGPoint=dd}`；CGPoint 按 double HFA 走 d0/d1，event/返回值仍按各自寄存器转发。BOOLEAN 委托与 CGPoint 方法只在低频事件探针中使用，挂载前核对 selector 签名，完成后执行 `!re trace clear`。`--ttl <秒>` 可让 hook 到点自动恢复。

#### 单 selector 一次性 trace

`tools/odebug_trace_probe.py` 封装“已有 hook 拒绝 → selector 身份核对 →
单次 TTL add → 外部动作窗口 → trace log → active list → remove → clear →
final list”的闭环。它在 `NO_CALLS` 时不伪造调用成功，cleanup 任一步失败即
返回 `BLOCKED`。示例：

```sh
./tools/odebug_trace_probe.py \
  --host <OpenDebug主机> --port 4321 \
  --token-file /private/path/odebug-token \
  --class-name TOJBClass004 --selector TOJBMETHOD214: \
  --ttl 30 --observe-seconds 20 \
  --out-dir analysis/tojb-highlight-trace
```

该工具只负责 OpenDebug 命令和证据；外部手势仍由同一主 agent 在 observation
窗口内执行。selector 命中本身不等于业务动作或 UI 行为通过。

#### F03 手势命中低风险场景

OpenDebug 1.0.181-2 已安装验证的动态 trace 模板能力由自动化回归覆盖。F03 仅登记以下三个 `TOJBClass041` 方法，TTL 均为 20 秒：

```sh
python3 tools/odebug_re_run.py tools/scenarios/F03-gesture-hit-test.json \\
  --host <OpenDebug主机> --port 4321 --token-file <令牌文件> \\
  --out-dir analysis/F03-gesture-hit-test
```

场景不触发手势、不修改布局；执行器只开启调用记录并在结束时读取证据，hook 到期后自动恢复。模板和精确命令序列由 `tests/test_f03_scenario.py` 锁定。

场景执行器：

```sh
./tools/odebug_re_run.py scenario.json \
  --host 192.168.46.224 \
  --port 4321 \
  --token-file /private/path/odebug-token \
  --out-dir analysis/replica-notification-card
```

它会按顺序执行 `!re evidence begin`、场景输入、观测命令和 `!re evidence end`，保存 `transcript.json` 与 `evidence.json`。先用 `--dry-run` 可以只检查命令计划。

#### 真机诊断包的主机预检

临时单宿主探针先在 Mac 上验包，再进入设备部署。同一批次先核对包内权限、唯一过滤目标和包身份，避免安装后才发现 Preferences 无法读取过滤文件。

```sh
python3 tools/ios_package_preflight.py \
  --deb /private/path/probe.deb --out /private/path/probe-preflight.json \
  --expect-id com.tanyou.tojb-f01-image-probe --expect-arch iphoneos-arm64e \
  --expect-probe-bundle com.apple.Preferences
```

该模式要求包内只有一对匹配的 dylib 与过滤 plist、过滤文件权限为 `0644`、代码权限为 `0755`，并拒绝附带安装、卸载脚本或触发器的包。报告的 `mcpWritePlan` 给出 32,000 原始字节分段大小和段数。大包按此分段传输，合并后用报告中的 `packageSha256` 核对整包。诊断包和候选包在第一轮行为前一次性暂存并核验；各轮仅安装该轮需要的组件。分段失败可先处理传输，避免重做已经通过的手机操作。

真机回合复用已建立的 MCP 会话。分别保留每轮必要的冷启动、PID 和同回合映像凭证。页面加载期间只读等待目标出现。遇到证据或传输错误时先回滚，再用同一份记录定位原因，明确区分重试读取和重做设备动作。 `odebug_replica_guard.py` 等待完整安装回执，只有第一行明确返回 `退出码=0` 才进入后续步骤。断线、超时或进程被信号终止会保存失败报告，需先核对设备现状再决定是否续跑。 DEB 和可选验证标记复用同一批次的 `jbroot` 查询结果，两个文件分别保留可见性校验。 守护观察遇到缺 PID 或安全模式状态的回执会保存失败报告并中止，避免在未知状态下执行救援。救援成功以守护进程确认同一计划已执行为准。`odebug_re_run.py` 读到完整的 `__ODEBUG_END__` 即返回，服务端继续保持连接时也无需等待空闲超时。

只读核对设备时，可直接使用守护脚本的状态入口。它通过一个 `!safe status` 回执返回 `jbroot`、SpringBoard PID 和安全模式状态，支持 `--out` 保存 JSON。

```sh
python3 tools/odebug_replica_guard.py --status-only \
  --host 127.0.0.1 --daemon-port 14322 --token-file "$HOME/.odebug_token"
```

上例使用已打开的配对 USB 转发。该入口拒绝与安装、重载或救援参数混用；字段缺失时返回失败。 后续观测可传入 `--expect-springboard-pid <首次读到的 PID>`。回执中的观测值与预期不一致时，仍输出 JSON，并返回非零状态供调用脚本中止。 也可用 `--expect-status /private/path/baseline.json` 对照先前的 `--status-only --out` 快照，一次检查 PID、jbroot 和安全模式。回执中的 `expectedStatus` 仅保留这三个预期字段，并在顶层记录实测字段及差异列表。观察结果应保存到另一文件。

设置键接线审计：

```sh
./tools/odebug_re_settings_audit.py \
  ReplicaProject/Resources/AnimationSettings.plist \
  --source producer=ReplicaProject/Prefs \
  --source reader=ReplicaProject/Sources \
  --expect-domain com.example.replica.originals \
  --expect-notification com.example.replica-updated \
  --out analysis/settings-audit.json
```

工具递归提取 plist 中带 `key` 的设置项，再以 `producer`/`reader` 角色扫描
`.h/.m/.mm/.xm`。输出把声明键分为 `WIRED`、`UNWIRED`、`UI_ONLY` 和 `RUNTIME_ONLY`，
同时核对显式传入的偏好域与 Darwin 通知是否同时出现在设置端和运行端。对
`<base>.mass`、`<base>.stiffness`、`<base>.damping` 这类由
`SpringPreset`/`SpringParam` 动态拼接的键，会根据 reader 中的 base 字符串
建立派生引用。注释里的键名、域和通知名会被忽略。

只有已由原版二进制或调用链证明“仅用于设置页过滤、占位或生成运行时值”的键，
才通过可重复的 `--ui-only-key <key>` 显式标记为 `UI_ONLY`。未被 plist 声明的
`UI_ONLY` 键会让工具失败，避免把拼错或真实漏接线的配置键隐藏掉。

同一个项目可把 plist、producer/reader、通道和 UI-only 证据保存到 profile：

```sh
./tools/odebug_re_settings_audit.py \
  --profile /path/to/project/tools/settings-audit-profile.json \
  --out analysis/settings-audit.json
```

Profile 内分路径相对 profile 文件所在目录解析。格式为：

```json
{
  "schema": "odebug-re-settings-profile-v1",
  "plists": ["../Prefs/Root.plist"],
  "sources": {
    "producer": ["../Prefs"],
    "reader": ["../Sources"]
  },
  "expectedDomains": ["com.example.replica.originals"],
  "expectedNotifications": ["com.example.replica-updated"],
  "uiOnlyKeys": {
    "placeholderKey": "original UI-only evidence"
  }
}
```

退出码：`0` 表示没有未接线键或通道不一致；`1` 表示需要处理。扫描单个设置页
时，其他页面消费者的键会出现在 `RUNTIME_ONLY` 中作为信息展示，不会单独导致
失败。该工具是静态证据：动态计算出的键仍应使用 `!re trace` 在目标进程做一次
针对性确认，不能把静态 `WIRED` 当成运行时效果已经被真机验证。

截图差分：

```sh
./tools/odebug_re_image_diff.py original.png replica.png \
  --crop 20,80,360,120 \
  --threshold 0 \
  --out image-diff.json \
  --overlay image-diff.bmp
```

工具通过 macOS `sips` 读取 PNG/JPEG，输出变化像素数、比例、平均绝对误差和变化区域；退出码 `0` 表示一致，`1` 表示存在像素差异。

覆盖率报告：

```sh
idat64 -A -S"tools/ida_re_export.py --out analysis/ida-selectors.json" \
  TrollOpenRe.dylib.i64

./tools/odebug_re_coverage.py \
  --original original.json \
  --replica replica.json \
  --implemented implemented-selectors.json \
  --ida analysis/ida-selectors.json \
  --out coverage.json \
  --csv coverage.csv
```

状态包括 `verified`、`implemented-not-tested`、`missing-in-replica`、`unimplemented` 和 `pending`。只有原版与复刻版都实际观察到、并且实现清单中存在对应 selector 时，才会标记为 `verified`。

### 复刻安装事务和救机计划

安装复刻文件前记录原文件快照：

```text
!replica begin TrollOpenRe \
  /var/jb/Library/MobileSubstrate/DynamicLibraries/TrollOpenRe.dylib \
  /var/jb/Library/MobileSubstrate/DynamicLibraries/TrollOpenRe.plist
!replica status
```

安装完成后标记本次 replica 进入 active：

```text
!replica finish
```

安装后出现崩溃循环时可以先隔离：

```text
!replica quarantine
```

需要恢复安装前的原文件：

```text
!replica rollback
```

所有操作都保留原文件、隔离文件和 rollback preimage，不直接删除。

救机流程采用两阶段一次性计划：

```text
!rescue diagnose
!rescue plan quarantine
!rescue apply <plan-id>
```

可用 action：

- `layout`：可逆备份 SpringBoard 布局缓存。
- `quarantine`：隔离 replica manifest 中的复刻文件。
- `rollback`：恢复安装前快照。
- `safe`：写入安全标记。

计划 300 秒过期、只能消费一次，并记录创建时的 BootSessionID 和诊断结果。apply 成功后才触发 `launchctl reboot userspace`。

宿主机安装守护器：

```sh
./tools/odebug_replica_guard.py \
  --host 192.168.46.168 \
  --name TrollOpenRe \
  --path /var/jb/Library/MobileSubstrate/DynamicLibraries/TrollOpenRe.dylib \
  --path /var/jb/Library/MobileSubstrate/DynamicLibraries/TrollOpenRe.plist \
  --deb package.deb \
  --watch-seconds 180 \
  --auto-rescue \
  --token-file /private/path/odebug-token
```

守护器监控 SpringBoard PID、4321、4322 和 MCP 8099；超过 PID 变化阈值或插件端口离线超过 grace period 时，自动创建并执行 `quarantine` 救援计划。先加 `--dry-run` 可查看计划。

### IDA-first 复刻工作区

只使用电脑 IDA 时，可以完成静态接口、调用图、常量和复刻覆盖率，不依赖手机在线。

导出增强版 IDA evidence：

```sh
idat64 -A \
  -S"tools/ida_re_export.py --include-strings \
      --out analysis/ida-evidence.json" \
  -Lanalysis/ida-export.log \
  analysis/original-plugin.i64
```

导出内容包含类、selector、地址、IDA offset、prototype、callers/callees、引用字符串、立即数、hook API xref 和字符串。对 `MSHookMessageEx`、`class_replaceMethod` 等固定 class/selector 参数，导出器会沿 ARM64 寄存器赋值恢复 `targetClass`、`targetSelector` 和 `targetKind`；运行期传入动态 `Method` 的 exchange 无法静态确定目标类时会保留为空，不以猜测补全。`__imp__` 导入桩不会计为真实 hook 调用。

布局候选会记录 `CGRectMake`、`CGPointMake`、`CGSizeMake`、`UIEdgeInsetsMake`、字体、圆角和 constraint API，以及方法内立即数。

扫描复刻源码：

```sh
./tools/odebug_source_scan.py ReplicaProject \
  --out analysis/source-evidence.json
```

如果复刻类为避免冲突使用 `Replica` 后缀：

```sh
./tools/odebug_source_scan.py ReplicaProject \
  --strip-suffix Replica \
  --out analysis/source-evidence.json
```

也可多次使用 `--map OriginalClass=ReplicaClass` 做显式映射。默认仅扫描 `.m/.mm/.xm`，并排除 `Evidence`、`Package`、`ReferencePackage`、`Tests`、`.theos` 和构建目录。
批量映射可写成 `{"maps":{"OriginalClass":"ReplicaClass"}}` 并通过
`--map-file` 传入。生成计划时可加
`--built-dependencies-dir .theos/obj/debug/arm64e`：只有出现在编译器
`.Td` 依赖中的源码/头文件才算 `built`，存在但未编入产物的方法会标记为
`source-not-built`。
扫描实现时还会合并跨行 Objective-C selector，并从已实现类的头文件记录
`@property` 自动合成的 getter/setter；category 中的 property 不会被误算为
自动合成。纯内存管理访问器会与真实布局/业务方法区分，避免把 ivar offset
误报成待补代码。

合并 IDA 与源码，生成可执行工作队列：

```sh
./tools/odebug_replication_plan.py \
  --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --out analysis/replication-plan.json \
  --markdown analysis/replication-plan.md
```

Markdown 报告只列出按类聚合的缺口和前 100 个工作项；完整工作队列保留在 JSON。

生成只含 selector、类型注释和 IDA evidence 的 ObjC 骨架：

```sh
./tools/odebug_skeleton.py \
  --ida analysis/ida-evidence.json \
  --out analysis/generated-skeleton
```

比较两版 IDA evidence 的 selector 和调用边：

```sh
./tools/odebug_ida_diff.py \
  --original analysis/original-ida.json \
  --replica analysis/replica-ida.json \
  --out analysis/ida-diff.json
```

检查复刻源码是否保留了有效证据标签：

```sh
./tools/odebug_evidence_lint.py \
  --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --out analysis/evidence-lint.json
```

只想检查 IDA 中原版方法的证据标签时：

```sh
./tools/odebug_evidence_lint.py \
  --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --ignore-not-in-ida \
  --out analysis/evidence-lint-focused.json
```

发现缺失、未知 offset 或 IDA 中不存在的方法时返回退出码 `1`。

根据 IDA evidence 自动生成注释补丁，默认只写 `.patch` 文件：

```sh
./tools/odebug_evidence_patch.py \
  --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --patch analysis/evidence.patch \
  --report analysis/evidence-patch-report.json \
  --only-required
```

确认补丁后加 `--apply` 才会修改源码。
默认 diff 以 `source-evidence.json` 的 `sourceRoot` 为基准生成 `a/...`、
`b/...` 相对路径，可直接从目标仓库根目录执行 `git apply --check`；源码根不在
evidence 中时可用 `--patch-root` 明确指定。

提取复刻源码的 Objective-C message callgraph：

```sh
./tools/odebug_source_callgraph.py \
  --source analysis/source-evidence.json \
  --out analysis/source-callgraph.json
```

把 ODebug 运行时 evidence 注释回 IDA：

```sh
idat64 -A \
  -S"tools/ida_odebug_import.py \
      --evidence analysis/runtime-evidence.json \
      --report analysis/ida-import.json" \
  -Lanalysis/ida-import.log \
  analysis/replica.i64
```

工具按 `imageBase + idaOffset` 定位函数，追加 repeatable comment，并尽可能设置颜色。不会自动重命名函数。

批量导出指定类的 Hex-Rays 伪代码：

```sh
./tools/odebug_ida.py pseudocode \
  --db analysis/original-plugin.i64 \
  --evidence analysis/ida-evidence.json \
  --class TOJBClass012 \
  --class DIMiniElement \
  --out analysis/pseudocode-priority
```

每个方法会生成独立 `.c` 文件，文件开头保留 IDA offset 和
`Class selector` 证据标签；`manifest.json` 记录类、selector、运行时地址、
IDA offset、成功状态、失败原因，以及输入二进制和 evidence 的 SHA256。
提供 `--evidence` 时只导出其中匹配的方法，适合按
`replication-plan.json` 的缺口类分批处理。默认排除 `.cxx_*`、
`__deallocating__`、`__destroy_helper_block_` 和
`__copy_helper_block_` 等编译器生成符号；只有确需检查这些符号时才加
`--include-compiler-generated`。伪代码是待核对的静态证据，不能仅凭文本相似
就判定原版与复刻版行为一致。

统一入口：

```sh
./tools/odebug_ida.py export \
  --db analysis/original-plugin.i64 \
  --out analysis/ida-evidence.json \
  --include-strings

./tools/odebug_ida.py import-runtime \
  --db analysis/replica.i64 \
  --evidence analysis/runtime-evidence.json \
  --report analysis/ida-import.json

./tools/odebug_ida.py pseudocode \
  --db analysis/original-plugin.i64 \
  --evidence analysis/ida-evidence.json \
  --class TOJBClass012 \
  --out analysis/pseudocode-priority
./tools/odebug_ida.py scan ReplicaProject --out analysis/source-evidence.json
./tools/odebug_ida.py scan ReplicaProject --strip-suffix Replica \
  --out analysis/source-evidence.json
./tools/odebug_ida.py plan --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --out analysis/replication-plan.json
./tools/odebug_ida.py skeleton --ida analysis/ida-evidence.json \
  --out analysis/generated-skeleton
./tools/odebug_ida.py diff --original original.json --replica replica.json \
  --out analysis/ida-diff.json
./tools/odebug_ida.py lint --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --ignore-not-in-ida \
  --out analysis/evidence-lint.json
./tools/odebug_ida.py patch-evidence --ida analysis/ida-evidence.json \
  --source analysis/source-evidence.json \
  --patch analysis/evidence.patch \
  --report analysis/evidence-patch-report.json \
  --only-required
./tools/odebug_ida.py callgraph --source analysis/source-evidence.json \
  --out analysis/source-callgraph.json
./tools/odebug_ida.py coverage --ida analysis/ida-evidence.json \
  --implemented analysis/source-evidence.json \
  --out analysis/coverage.json
```

没有设备 evidence 时，静态结果只能达到 `implemented`、`implemented-not-tested`、`missing` 和 `pending`。`verified` 仍要求原版与复刻版的运行时证据。

安装前的 deb 静态验收：

```sh
./tools/ios_package_preflight.py \
  --deb packages/com.example.package.deb \
  --expect-id com.example.package \
  --expect-version 1.2.3-4 \
  --expect-arch iphoneos-arm64e \
  --require-rpath @loader_path/.jbroot/Library/Frameworks \
  --require-rpath @loader_path/.jbroot/usr/lib \
  --require-string notificationIslandEnabled \
  --out analysis/package-preflight.json
```

工具会检查 Debian 归档成员、control、解包结果、动态库和 Preferences
bundle 的 arm64e 架构、CodeDirectory、`ldid` 可读性、rpath、Tweak
filter plist 以及指定的关键字符串。它不会安装或运行包。

Mach-O 包与设备组件比对：

```sh
./tools/odebug_component_verify.py \
  --deb packages/com.example.package.deb \
  --device-dir /mounted/device/DynamicLibraries

./tools/odebug_component_verify.py \
  --deb packages/com.example.package.deb \
  --jbroot /mounted/device/.jbroot-XXXXXXXX

./tools/odebug_component_verify.py \
  --deb packages/com.example.package.deb \
  --http-config analysis/device-files.json \
  --out analysis/component-verify.json
```

`device-dir` 可指向完整组件树，也可指向只含若干组件的目录。HTTP 配置支持
`baseUrl`、`remoteRoot`、`headers`、`componentUrls`、`urlTemplate` 和
`timeout`，只发送 GET 请求。工具按每个 Mach-O slice 输出原始哈希、归一化
哈希、架构、运行期标记位置和 CodeSignature 范围；比较结果同时给出 `exact`
与 `normalized`。normalized 会清除 roothide 写入 `__TEXT,__text` section
header 的 8 字节运行期标记，并排除 `LC_CODE_SIGNATURE` 数据及随签名长度变化的
`__LINKEDIT filesize`。只有所有组件的 normalized 都一致时才返回 0。

### 自动兜底是怎么工作的

SpringBoard 若在**安全模式开启时**启动，tweak 加载器就没跑 ⇒ `ODebug.dylib` 不在 SB 里 ⇒
4321 控制台是死的，而且它**没法自救**（自己根本没被加载）。这正是 odebugd 要补的洞：

```
① 看门狗线程每 5 秒：取 SpringBoard pid → 读它的镜像表，有没有 ODebug.dylib？
② 没有 ⇒ 走注入路径（与 !inject springboard 同一份代码，互斥锁串行化）
③ 注入成功 ⇒ SB 里出现 ODebug.dylib ⇒ 插件 constructor 跑起来 ⇒ 4321 当场复活
④ 兜底保护：若「注入后 90 秒内 SB 又换了新 pid」连续发生 2 次 ⇒ 自动兜底自我停用
   （避免 ODebug 本身把 SB 搞崩时反复把 SB 拖回崩溃循环），`!auto on` 可重新开启
```

真机实测（2026-10-07，`!safe on` 触发场景）：

```
18:52:13 [watchdog] SpringBoard(42032) 里没有 ODebug.dylib（多半是安全模式启动的）⇒ 自动兜底注入
18:52:13 ★ 第 0 轮抓到用户态线程 0/18
18:52:13 等待轮数=0，注入成功 ✅
18:52:13 [watchdog] ✅ ODebug.dylib 已进入 SpringBoard(42032)，插件内 4321 控制台应该回来了（无需 respring）
```

- 新 SB 刚起来时**用户态线程多**，窗口第 0 轮就抓到 ⇒ 注入几乎瞬时；
- SB 完全空闲时窗口率只有约 2%（`!win` 实测：5 秒 50 次采样只抓到 1 次）⇒ 那时手动 `!inject` 可能要等 70~180 秒；
- **只把 ODebug 注回去，其它 tweak 仍然不注入** —— 安全模式的语义不变，救回来的只有调试控制台。

### 「所有插件禁止注入」时还能用吗 —— 能，已实测

安全模式（标记 `<jbroot>/var/mobile/.eksafemode` 存在）本身就是「**所有插件禁止注入**」：
新起的进程里一个 tweak 都不加载。这个状态对 odebugd 毫无影响，而且正是它存在的意义。

| 状态 | SpringBoard 镜像数 | 里面的 tweak | 4321 控制台 |
|------|------------------|-------------|------------|
| 正常模式 | 1376 | 47 个（含 ODebug） | ✅ |
| 安全模式（不干预） | 1266 | **0 个** | ❌ 死 |
| 安全模式 + 自动兜底 | 1267 | **只有 ODebug** | ✅ 当场复活 |

关键是注入器**从进程外往 SpringBoard 里造一条正规 pthread，再让这条线程去 `dlopen`**
（走 Apple 私有 SPI `pthread_create_from_mach_thread`，链路见下面「frida 式注入器」一节）⇒
它绕过了加载器那层封锁：只放行你指定的那一个 dylib，其它插件依旧一个都不注入
（标记还在 ⇒ 安全模式语义不变）。所以「所有插件禁止注入」不但能用，还可以长期这么跑：
odebugd + ODebug 控制台照常，其它插件全灭。

> **1.0.141 真机端到端实测（2026-10-05）**：`!safe on` ⇒ 标记写入 + SpringBoard 被 SIGKILL ⇒ 新 SpringBoard
> 进安全模式（`!safe status` 报 `当前: 存在 ⇒ 安全模式(新进程不注入 tweak)`，里面一个 tweak 都没有）。
> 5 秒内看门狗自动兜底 ⇒ `!auto status`：`SpringBoard pid=47670，ODebug.dylib 已在镜像表里 ✅`；
> **`iproxy 4321 4321` 当场就连上并收到 `ODebug 调试控制台` 横幅**（无需 respring、无需人工干预）。
> 随后 `!safe off` ⇒ 标记移除、SpringBoard(47730) 由越狱自己注入 ODebug ⇒ 一切照旧。

> 4321 的 `!safe status` 会照实说明这一点（早期版本拿「我能应答 ⇒ 不是安全模式」反推，会误报）：
> ```
>   当前: 存在 ⇒ 新进程进入安全模式
>   说明: 标记**存在**，本控制台却活着 ⇒ 本进程是被 odebugd 注入器强行注入回来的
>         （安全模式仍然生效：其它插件一律不注入。要真正退出：!safe off + !safe respring）
> ```

⚠️ 唯一做不到的情况：**重启后还没启用越狱**（roothide 环境未加载）——那时 launchd 是原生的，
jbroot 里的 odebugd 根本不会启动。只要能 `dpkg`/ssh 操作到 jbroot，它就在。

### 重启用户空间（ureboot）也照样用 —— 已实测

`!safe on all` 走的是 `launchctl reboot userspace`：**launchd 连同所有 LaunchDaemon 一起重启**，
所以 odebugd 自己也会死一次，然后由 jbroot 的 launchd 拉起来（新 pid），起来后看门狗照旧干活。

```
19:16:04 !safe on all ⇒ 已启动 launchctl reboot userspace (rc=0, pid=43407)，标记保留
19:16:27 [43506] [watchdog] SpringBoard(43421) 里没有 ODebug.dylib（多半是安全模式启动的）⇒ 自动兜底注入
19:16:27 [43506] [watchdog] ✅ ODebug.dylib 已进入 SpringBoard(43421)，插件内 4321 控制台应该回来了（无需 respring）
```

实测（2026-10-05）：ureboot 后 odebugd pid `43059 → 43506`（launchd 自动拉起）、标记仍在、
SpringBoard 1225 个镜像里**只有 ODebug 一个 tweak**、4321 控制台照常应答。
整个 ureboot 期间不需要任何人工干预，也不需要 respring。

> 1.0.120 顺手修掉一个会「把人弹出安全模式」的坑：`postrm` 以前没判断 dpkg 参数，
> 而 dpkg 升级时会先调用**旧包**的 `postrm upgrade` ⇒ 每次装新版都顺手删掉安全模式标记。
> 现在只在 `remove|purge|disappear` 时清理。

### frida 式注入器（1.0.121 起，1.0.141 定型）

对照 frida-core 的 `frida-helper-backend-glue.m` 逐行复刻，链路是：

1. 在目标里各分配一页：**代码页**（写完再 `mach_vm_protect(R\|X)`）与**数据页**（路径字符串 + 各槽位）；
2. `thread_create` + `thread_set_state`（PC=代码页入口、LR=`pause`、SP=自己分配的一页栈）起一条**裸 mach 线程**；
   PC/LR 必须按「签名形态」交给内核（见下表 PAC 那条）；
3. 裸线程第一件事写 canary（`0x0DB60001` 写进数据页）⇒ 用它区分「代码页压根没执行」与「dlopen 失败」；
   接着 `pthread_create_from_mach_thread(&slot, NULL, paciza(routine), data)`，然后自己在 `pause()` 里死循环停车；
4. routine（跑在**正规 pthread** 上）`dlopen(path, RTLD_NOW|RTLD_GLOBAL)` ⇒ 返回值 + 完成标记 `0xC0FFEE` 写回数据页 ⇒ `pthread_exit`；
5. daemon 轮询数据页与目标镜像表：canary ✓ 且镜像出现 ⇒ 成功（`!fd` 还会把 `dlopen` 句柄读回来给人看）。

> **为什么不能图省事直接在裸线程上 `pthread_create`**：真机实测那样会把**整个目标进程**搞死
> （`pthread_t` 槽一直是 0、进程 1 秒内从进程表消失）。frida 同样优先用 `pthread_create_from_mach_thread`
> （Apple 私有 SPI，能从裸线程安全地建 pthread），`pthread_create` 只是它的退路。
> 另外注意 frida 的参数约定是 4 个：`x0=&slot`、`x1=NULL`、`x2=paciza(routine)`、`x3=arg`。

### 进程外注入器的硬约束（都是真机踩出来的）

| 约束 | 现象 / 做法 |
|------|------|
| **PAC：PC/SP/LR 必须按「签名形态」交给内核** | 只能用 SDK 访问器 `__darwin_arm_thread_state64_set_pc_fptr()` / `_set_lr_fptr()`（内部 `ptrauth_auth_and_resign` 并清 `KERNEL_SIGNED_PC`）。把 `thread_get_state` 读回来的原始 `__opaque_pc` 再喂给 `ptrauth_sign_unauthenticated` ⇒ 鉴别符不匹配 ⇒ 命中 **auth 陷阱 `brk #0xc470`（SIGBUS）把 odebugd 自己打死** |
| **剥离 PAC 用 47 位掩码** | `v & 0x00007FFFFFFFFFFF`；掩 48 位会把用户态最高位 VA 当成保留位，解析出垃圾地址 |
| **匿名 R\|X 页取指没问题（旧结论已推翻）** | 1.0.125 用 `!rx <pid> target` 实测：目标里 `mach_vm_allocate` + 写码 + `mach_vm_protect(R\|X)`，裸线程一跑 **100 ms 内 canary 就出现、目标存活** ⇒ 匿名可执行页可以取指。早期「一取指就被杀」的真因是 stub 里那个 `pthread_create`，以及「spawn 完立刻注入撞上 dyld 镜像表还没就绪」 |
| **阻塞在 syscall 里的线程改 PC 无效** | 内核按 syscall 返回路径走、忽略 pcb 里的 PC；`thread_abort` 也救不了 ⇒ 旧劫持法**必须等「用户态窗口」**（`TH_STATE_RUNNING` 且 PC 不在 `libsystem_kernel` 的 syscall 桩附近）。frida 式的**新建线程**不走这条：它的 PC 是我们自己设定的，随时能起 |
| **被劫持线程要「停车」而不是返回** | LR 设成远端 `pause`：线程跑完 `dlopen` 停在那里不返回原处（返回会破坏原调用栈），宿主读 x0 拿返回值后再把原状态写回 |
| **不能在注入线程上调 `dlerror()`** | 1.0.137/1.0.139 两次真机教训：canary 已写、目标 5 秒内换 pid ⇒ `dlerror` 依赖 dyld 自己的**每线程**错误状态，而这条线程不是 dyld 初始化出来的（地址校验是通过的，所以不是偏移问题）⇒ 注入流程彻底不碰 `dlerror`，失败只看 `dlopen` 返回值 + 镜像表 |
| **dylib 路径要用越狱真正注入用的那条** | roothide 实际注入的是 `<jbroot>/usr/lib/TweakInject/ODebug.dylib`（真机 `!fd` 用这个路径把镜像载进了越狱进程且目标存活）⇒ 兜底路径优先取它，旧的 `<jbroot>/Library/MobileSubstrate/DynamicLibraries/ODebug.dylib` 作后备 |
| **spawn 完要等约 2 秒再注入** | 目标刚 resume 时 dyld 镜像表可能还没就绪 ⇒ `remoteImages` 返回 0 张 ⇒ 符号全解析成 0 ⇒ stub 里 `blr 0` 当场把目标打死（这是早期 `fdbug`/`payload` 模式「秒死」的真正原因，不是布局问题） |
| **daemon 侧读「带 PAC 的指针」必须走 `vmRead`** | 1.0.138 的字节校验直接 `memcpy` 解引用 `dlsym` 返回的指针 ⇒ arm64e 上带签名位 ⇒ daemon **SIGSEGV 每 5 秒崩溃重启循环**（日志回溯直指 `odbgSymbolBytesMatch`）⇒ 改成 `vmRead(mach_task_self(), stripPAC(addr), …)` 两侧都走 `vmRead` |
| **不要对目标里我们新建的线程调 `thread_terminate`** | 真机实测：`thread_terminate` 会让 **odebugd 自己被内核当场杀掉**（多半 EXC_GUARD）⇒ 线程就让它停在目标的 `pause` 里，随目标进程消失 |
| **依赖符号** | `ODebug.dylib` 只需要 `MSHookMessageEx`；roothide 每个进程（含安全模式下的 SB）都带 `basebin/fallback/CydiaSubstrate` ⇒ 通常无需预加载，探不到才先注 `libellekit` |

### 构建与安装（开发循环）

```bash
cd OpenDebug
THEOS=/opt/theos gmake package FINALPACKAGE=0 DEBUG=1     # 调试包：packages/com.tanyou.odebug_<版本>-N+debug_iphoneos-arm64e.deb
THEOS=/opt/theos gmake package FINALPACKAGE=1             # 正式包：packages/com.tanyou.odebug_<版本>_iphoneos-arm64e.deb
```

装到设备（任选）：

```bash
# 1) 传统方式：把 deb 拷进设备再 dpkg
scp -P 2222 <deb> mobile@127.0.0.1:/tmp/install.deb
ssh -p 2222 mobile@127.0.0.1 'sudo dpkg -i /tmp/install.deb'
# 2) 直接用 Sileo / Filza 打开 deb 安装
```

> 设备日志在 `<jbroot>/var/log/odebugd.log`，`odebugd.out` / `odebugd.err` 是同目录下的 stdout/stderr。
> `applog` 每次 `fopen/fputs/fclose`、不缓冲 ⇒ 崩溃时日志最后一行就是崩溃点。
> `postinst` 会用设备自带的 `<jbroot>/usr/bin/ldid` 按 `odebugd.ent` 重签 daemon。

### 注入与安全模式已知限制

1. **1.0.141 起不再依赖「用户态窗口」**（frida 式新建线程，PC 由我们设定）⇒ 屏幕熄灭、SpringBoard 全空闲也能注入；实测安全模式下 SB 重启后 5 秒内就注完了。
2. **注入后 SB 里只有 ODebug**：其它 tweak 要 `!safe off` + `!safe respring` 才回来。
3. 设备上**没有 `pkill`**（`/usr/bin/sh: 1: pkill: not found`），清理测试用的一次性进程要用别的手段。

---

## 注意事项 / 已知限制

1. **改注入目标后需重启目标 App**：loader 只在进程启动时读 Filter，运行中的 App 不会动态注入。
2. **改调试令牌需重启 SpringBoard**：控制台在 SpringBoard 进程，token 读取有 `dispatch_once` 缓存。
3. **控制台只绑定 `127.0.0.1`**：电脑连接需 `iproxy`，或直接用设备 SSH。
4. **`!vcapp` / `!vcapp top` 是广播**：所有被注入的目标 App 都会响应 dump，日志里按 bundleId 区分。
5. **roothide 专属**：依赖 `jbroot()` 路径解析与 roothide loader 的 Filter 行为。
6. **`!vc top` 的"最上层"是近似**：沿 presented/容器链走到不能再走为止，对 tab 控制器取
   `selectedViewController`、导航栈取 `topViewController`，一般能到当前显示页面。
7. **HID 触摸注入需要每次启动解析当前触摸屏 SenderID**：旧实现固定 SenderID，在 iPhone16,2 / iOS 17.2.1 上会出现“HID 事件已提交”但页面不变化。1.0.202-3 起按 `PrimaryUsagePage=0x0D`、`PrimaryUsage=0x04` 选取内置触摸屏并用其 IORegistry 注册项 ID 作为 SenderID；安装后需重载 SpringBoard 才生效。1.0.203 起先用 `!hid status` 查看 `source=dynamic|fallback`；回退时仍以 `!shot` 前后对比或主机客户端 `--verify` 核对实际效果。

---

## 优化进展与后续方向

1.0.203 已实现：

- **主机侧操作客户端** `tools/odebug_mobile.py`：统一 AUTH、4321/4322、截图取回解码、HID 手势、前后截图 SHA-256 对比和只读 `smoke`。
- **`!open` 等待语义**：可选 `waitMs`（0..10000，默认 3000）；bundleId 返回 `OK`（已确认前台）/`ACCEPTED`/`PENDING`/`FAIL`，URL 只确认系统接受。
- **HID 自检** `!hid status`：只读报告触摸屏 SenderID 来源、屏幕状态门、最近提交的 SenderID/时间/次数和最近请求；明确 `submitted` 不等于被消费。
- **文档与测试**：命令表、手机操作章节、主机客户端用法和单元/协议测试同步更新。

仍待推进：

- **统一通道命令表**：明确标出 4321 与 4322 每个同名命令（如 `!ps`、`!ls`、`!safe`）的返回差异，并让两边的帮助文本与 README 共用同一份命令声明。
- **可选 OCR**：主机客户端目前只做截图字节对比；语义识别可接入 Vision/OCR 工具，但不应把哈希变化当作页面内容正确的充分证据。
- **自动真机回归**：在受控设备上定期执行 `smoke → shot → tap --verify → shot`，捕获 SenderID 回退、坐标空间变化、界面无响应等回归；本次以人工真机验收为主。
- **拆分 README**：全文已超过 1600 行；可拆成快速上手、4321 命令、4322 守护进程、安全模式、开发与取证几个文档，本文件保留总览和链接。

---

## 常见问题

**Q: 设置里选完 App，`!vcapp` 没反应？**
A: 三步检查——① 设置保存后 `Filter` 是否包含该 App（`plutil -convert xml1 ...settings.plist`）；
② 是否**重启了目标 App**；③ `idevicesyslog | grep "\[ODebug\] ctor"` 是否出现 `proc=该App isTarget=1`。

**Q: SpringBoard 都看不到 `[ODebug] ctor`？**
A: 检查 `ODebug.plist` 是否还是软链（`ls -la .../ODebug.plist`，应为 `-> .../com.tanyou.opendebug.settings.plist`）。
重装一次即可（postinst 会重建软链）。

**Q: `nc` 连不上？**
A: 确认控制台日志 `[TANConsole] ✅ 已启动 (端口4321)`；控制台只绑设备回环，用设备 SSH 连；
若设备没 `nc`，用 `bash -c 'exec 3<>/dev/tcp/127.0.0.1/4321; ...'`。

**Q: `!vc top` 返回旧版 `keyWindow:` 而不是 `Top:`？**
A: 控制台还是旧代码，重启 SpringBoard 让新 dylib 生效（`killall -9 SpringBoard`），或重装。

认证失败 (未认证: 请发送 AUTH ...)

原因：本地缓存的 Token 与手机端不一致。

解决：运行 rm ~/.odebug_token，然后重新启动 ./odebug.sh 抓取最新 Token，或前往手机设置里手动输入。

### USB 救援诊断

手机已经启用 iDownload 时，可指定设备 UDID 和通过设备证据确认的当前 jbroot，执行只读诊断：

```sh
python3 tools/usb_rescue_status.py --udid <UDID> --jbroot /private/var/containers/Bundle/Application/.jbroot-<标识>
```

脚本使用仅监听本机的 USB 转发，读取身份、launchd 任务、两个安全模式路径和 daemon 日志；默认只读。追加 `--start` 会请求 bootstrap 已安装的 odebugd 并打印结果；不改动标记、不重启设备。已有任务时 bootstrap 可能返回已加载，需以 launchd 状态及端口连接为准。安全模式标记存在时，odebugd 暂停向 SpringBoard 自动注入；手动 `!auto run` 同样拒绝执行。独立控制端口是否可用仍需现场验证。


多台手机选择：普通运行 `./odebug.sh` 会自动扫描局域网；发现多台时显示设备名、IP、端口和版本供选择，单台则直接连接。指定 `ODEBUG_HOST=<IP>` 时直连该地址；`ODEBUG_CHOOSE=1` 可强制显示选择列表。

### 早期救援服务

本节已按 Relaxin `main` 的公开快照 `f44e0acfef4453989381736e0c86b9c14e7ea045` 核对，不再沿用 Dopamine/RootHide 的行为推断：

- `Vendor/Dopamine/BaseBin/launchdhook/src/daemon_hook.m` 只把 jbroot 的 `basebin/LaunchDaemons` 注入 launchd 扫描结果，不扫描 `Library/LaunchDaemons`。
- `RelaxinEngine/Bootstrap/RLXBaseBinInstaller.m` 安装 BaseBin 时先删除整个 `basebin` 目录，再解包；同时把 `basebin/LaunchDaemons/*.plist` 中 `ProgramArguments` 的 `@JBROOT@` 原地展开为真实 jbroot。这个快照不生成 `__Patched` 字段。
- `Vendor/Dopamine/BaseBin/jbctl/src/internal.m` 的 `jbctl internal startup` 会随后执行 `launchctl bootstrap system /Library/LaunchDaemons`。
- `com.aapl.relaxin.startup.plist` 使用 `Interactive`、`RunAtLoad=true`，并通过 `ProgramArguments` 调用 `@JBROOT@/basebin/jbctl internal startup`。

因此救援采用两个不同 Label，而不是把同一个 job 放进两个目录：

1. `com.tanyou.odebug-rescue` 位于 `basebin/LaunchDaemons`，由 `launchdhook` 最早注入 launchd。它每 60 秒检查一次 `odebugd`。
2. `com.tanyou.odebug-rescue-repair` 位于 `Library/LaunchDaemons`，会随 Relaxin startup 的 `bootstrap system` 启动。它每 300 秒检查 BaseBin 早期 plist；BaseBin 升级把它整体删除后，它会从 `usr/share/odebugd` 的模板补回，并注册早期 job。

两个 job 共用同一套救援逻辑，但 LaunchDaemon 不直接调用 shell 脚本：包内的原生 `usr/libexec/odebug_rescue_launcher` 会扫描当前 `.jbroot-*`，设置 `ODEBUG_RESCUE_JBROOT`，再用该 jbroot 的 shell 执行 `usr/libexec/odebug-rescue`。这样既不依赖 iOS 真实根中不存在的 `/bin/sh`，也能跨 BaseBin 随机化继续工作。真机对照测试确认：`/var/jb/usr/libexec/odebug_rescue_launcher` 可被 launchd 正常执行；同一程序即使签名有效，只要放在 `/var/mobile/Library/Logs/`，launchd 就会返回 `78 EX_CONFIG`。安装时 postinst 会先用设备自带 `ldid` 重签 launcher，再 `bootout` 缓存的旧救援 job 并 `bootstrap` 新 plist，确保新的 ProgramArguments 立即进入 launchd。脚本先解析 `launchctl print` 的实际生效域，核对 `state = running`、PID 仍存活，并用原生 launcher 的 `--probe-port 4322` 检查回环端口。若 job 完全未注册，依次执行 `bootstrap system`、`bootstrap user/501`，最后才尝试旧式 `launchctl load -w`。若 job 已注册但 PID 或端口不健康，只对 `com.tanyou.odebugd` 执行服务级 `kickstart -k`；仍未恢复时才对该服务 `bootout` 并重新 bootstrap。恢复尝试默认写入 300 秒冷却，避免 launchd 每分钟重复拉起造成风暴。该路径不注入 SpringBoard、不修改 `.safe_mode`/`.eksafemode`，也不重启 SpringBoard、设备或用户空间。

安装后可在设备 root shell 运行以下只读诊断：

```sh
/var/jb/usr/libexec/odebug_rescue_launcher --diagnose
cat /var/mobile/Library/Logs/odebug-rescue.log
```

这个服务的边界必须明确：`launchdhook` 本身没有注入 launchd，或整个 Relaxin bootstrap 没启动时，rescue 也不可能运行；那种情况下仍要使用 iDownload/USB 根 shell。它负责恢复“`odebugd` job 丢失/尚未注册”“job 已注册但进程卡死或 4322 不监听”以及“BaseBin 更新删除了早期 rescue plist”的场景。

`odebugd` 启动时仍会做一次模板恢复作为额外保护；Library 中的 repair job 负责解决 `odebugd` 自己未启动时无法自愈的循环依赖。Relaxin 的 `rerandomizeRoot:` 会整体改名 `.jbroot-*`，因此三个 rescue plist 的 `ProgramArguments` 使用 Relaxin 维护的稳定兼容路径 `/var/jb/usr/libexec/odebug_rescue_launcher`，而不是固化当前随机 jbroot 名。原生 launcher 自己会扫描真实 `.jbroot-*` 定位 `odebugd`、`launchctl` 和 plist。安装维护脚本会尝试把两个 rescue job 注册到 `system` 域。注册失败不会触发 respring，Relaxin 下一次 startup 仍会扫描 Library 中的 repair job。

### 原版窗口状态的固定采样

`!re windowstate tojb` 在主线程一次性采样原版 TrollOpenJB 2.0.1 的窗口几何、
父视图和 scene/handle/controller/host 身份，以及关闭/mini/复用状态。它只遍历已在
UI 层级中的窗口，不接收地址、selector 或对象表达式，不读私有 ivar、CA 或图片内容。
原版 UUID、类来源、getter IMP 来源及返回 ABI 不匹配时拒绝该项；缺字段、异常、
非有限数和截断会显式报告。它不能证明一个功能已执行，也不覆盖脱离 UI 树的对象。

通过已绑定到本机的 USB 转发采集，PID 必须来自当前设备预检：

```sh
python3 -B tools/odebug_window_state_capture.py --port 14324 \
  --expected-pid <当前SpringBoardPID> --prompt-token --out /private/tmp/window-state.json
```

隐藏输入的凭据仅在该进程内使用；输出文件以0600新建，不覆盖已有回执。
主机校验器拒绝 PID 漂移、错误 UUID、非主线程、不完整字段、超预算或部分失败。
零窗口快照只证明当时未在遍历范围发现目标，不等于窗口管理器为空。

`!re ui` 和 `!vc` 同样通过限时主线程采样器执行。排队超时会取消尚未启动的采样；
已在执行的系统 getter 不能被强制中断，循环预算与合作取消限制后续工作。


`!re windowaction tojb toggle-multiscreen` 是独立的显式动作入口：固定调用已核的
原版 `+[TOJBBarGestureBridge toggleMultiScreenMode]`，始终在主线程，调用前核
原版 UUID、Class/IMP 来源与精确无参 void ABI。它不接受其他类、selector 或地址。
`status=invoked` 仅证明入口调用，需另采快照/截图验收结果。超时或异常可能发生在
动作已启动之后，禁止自动重试；先核当前状态。只读 windowstate 不会执行此动作。

动作入口目前只准入已实证的 arm64e 2.0.1：注册 IMP 必须是 RVA 0x5E2C4，
且12字节入口指令与冻结原件一致。其他架构、方法交换、入口改写、ABI或来源不符均
拒绝调用；这是比较门，不会调用裸地址或改写原版指令。只读快照仍支持两原版切片。

普通无参 trace 仅记录元数据并转发原方法，不再按 `TOJBClass009` 名称匹配后自动
读取额外菜单 getter；跨版本同名类不能作为对象/ABI 依据。几何取值使用显式 profile。


windowstate 的采样范围为 `attached-original-hosts-v1`：根据原版986B8/981CC/982D8，
只遍历原版专属TOJBClass015窗口子树和SBRootSceneWindow直接子视图；找到浮窗后
不进入其scene子树。回执的枚举窗口数与采样宿主数分开记载。系统其他窗口不是这份
快照的采样范围；宿主均不可见时明确报告partial，不用完整空数组代替未知。

### 恢复后两次只读观察的离线对照

`python3 -B tools/odebug_re_compare.py before.json after.json --recovery --incident incident.json --out comparison.json`

两个观察文件使用相同的设备和启动会话摘要（deviceHash、bootHash，64 位十六进制 SHA-256）、递增的 Unix 秒 time、正整数 pid 与 daemon、布尔 normal、模块名数组 modules、按类别列文件名的 reports 字典。reportsComplete 仅在已核实观察区间覆盖完整时为 true。输入属于私有材料，报告只输出变化类别与数量，不复制原始标识、文件名和日志。

可选 incident 的 stat 前两列是长度和 Unix 修改时间，watchdog 以 YYYY-MM-DD HH:MM:SS +0800 形式的带时区时间开头。时间差仅描述观察，writer 保留 null。match（0）只表示两次观测可比且所查指标一致，different（1）表示状态、报告集合变化或区间内存在事件。缺证、跨设备或跨启动返回 pending（3），参数错误为 2。此模式不访问手机，不替代功能验收。

如果两次观察之间另有同设备的快照，在 `--recovery` 下按采集先后重复传入 `--between <快照.json>`。例如 `python3 -B tools/odebug_re_compare.py start.json end.json --recovery --between middle.json`。工具按相邻快照对照，记录中途出现又消失的变化、采样数量和最大间隔。中间证据缺失或时间倒序会返回 pending。未采样的时间仍属未知。

### daemon 自进程内存观测（2026-12-14）

现有连接和命令结束日志同时记录 RSS、TASK_VM_INFO 的 phys_footprint 和端口名数量。只查询 mach_task_self()。调用失败或返回结构不足时显示 unavailable，真实零值仍显示0。采集函数自带局部自动释放池，端口数组在读取后释放。没有改变鉴权、权限、调试路由、系统内存限额或采样频率。

该改进用于核对daemon的计费内存，尚未证明历史Jetsam来源，也不提供分配栈或泄漏定案。源码测试和双架构构建通过后，仍需独立的设备部署与观测回执。

### 只读辅助函数的释放边界（2026-12-14）

日志格式化和标记存在性检查各自建立局部自动释放池，使临时字符串在正常返回时回收；标记判断结果和日志内容保持原语义。主机测试使用实际函数与延迟释放探针，去掉任一池可复现返回时尚未释放的情况。重载旧daemon使用明确服务标识，设备上仍以实际PID、路径和代码身份判断结果。

本次真机相近窗口中，旧观测版约24分钟计费内存2.5→3.6MB，修复版约26分钟为2.5→2.6MB后保持。该结果仅覆盖所测周期及负载，不保证长期或全部负载无泄漏。

2026-12-14：cache-symbol已接入现有TANReverseEvidence与namespace回归，主机真实缓存样本和arm64/arm64e对象编译通过；本轮未链接可部署包、未部署。4322守护端仍只支持既有module，不能把4321新命令当作当前设备已具备能力。ABI来源为Apple开源dyld的dyld_priv.h，弱导入缺失时返回unsupported；该命令不调用偏移处代码，也不检查其他进程内存。
