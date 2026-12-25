# 批次 0：现状基线与回退材料

> 日期：2026-12-25。阶段：第 0 批（只读盘点 + 基线固定）。
> 本批未修改任何业务代码，未编译，未安装，未重载 SpringBoard，未连接或操作手机，未提交/推送。

## 1. 两个项目的精确基线

| 项目 | Git HEAD | 工作区状态 | 源码规模 |
|---|---|---|---|
| OpenDebug（主工程） | `d3059eade44877c21acbbcdcb0d179ef6cdf1d95`（2026-12-25 02:57:24 +0800，`release 1.0.203`） | 仅未跟踪文件：待确认方案文档本批新增的 `docs/merge/`；无已跟踪文件改动 | `src/` 31 个 C/ObjC/汇编源文件 |
| ios-mcp（来源工程，仅读取） | `a3c278c3bb54f721833ff8ee73abdffdbb751819` | **脏工作区**：11 个已修改文件（+936/−280），3 个未跟踪项（`.github/`、`scripts/sync_version.py`、`scripts/test_host.sh`） | `src/` + `prefs/` 53 个源文件 |

ios-mcp 的未提交改动是本次迁移必须覆盖的真实状态，不能只按 HEAD 迁移：

- 改动补丁：`docs/merge/baseline/ios-mcp-worktree-a3c278c-dirty.patch`，SHA-256 `5043c0c1a0ee503ff7c6de21bb35c255790f4f0649fcd1ad3d88f7512312f30e`
- 改动文件清单：`docs/merge/baseline/ios-mcp-worktree-status.txt`
- 改动集中在 `MCPServer.m`、`AccessibilityManager.*`、`MCPUIElementsFacade.*`、`IOSMCPPreferences.h`、设置页资源与 `build.sh`

## 2. 构建与环境基线

| 项 | 值 |
|---|---|
| 主工程包 ID / 名称 | `com.tanyou.odebug` / `ODebug`（`Makefile`） |
| 构建方案 | `THEOS_PACKAGE_SCHEME=roothide`（`Makefile:2`，`build_all.sh:4` 注明只有 roothide 一种包） |
| 部署目标 / 架构 | `iphone:clang:latest:15.0`；`arm64 arm64e` |
| Theos | `THEOS=/opt/theos` |
| clang | Homebrew clang 22.1.8 |
| 主要工具 | `ldid`、`dpkg-deb`、`python3` 均在 PATH |
| 主工程产物 | `ODebug.dylib`（SpringBoard 插件）、`odebugd`（LaunchDaemon，root）、`odebug_rescue_launcher`、Settings 偏好包 |
| 来源工程产物 | `ios-mcp`（SpringBoard 插件，HTTP 8090）、`iosmcpprefs`、`mcp-logreader`、`mcp-ocr-worker`、`mcp-root`、`mcp-roothelper`、`mcp-ldid`、AppSync 系辅助件 |

基线里已发现、留待后续批次处理的构建隐患（本批只记录，未改动）：

- `Makefile:1` 硬编码 `THEOS_DEVICE_IP = 192.168.180.14`，与当前实际设备地址（172.20.10.1）不一致。
- `Makefile:64` 的 `after-install:: install.exec "killall -9 SpringBoard"` 会在任何 `make install` 时自动重启桌面。
- `README.md:12` 写“支持 roothide 与 rootless”，但 `Makefile:2` 与 `build_all.sh` 只产出 roothide 包。

## 3. 基线留档物（`docs/merge/baseline/`）

| 文件 | 内容 | 大小 |
|---|---|---|
| `OpenDebug-d3059ea-src.tar.gz` | OpenDebug 工作区快照（排除 `.git`、`.theos`、`packages`、`.DS_Store`、`*.deb`，共 1401 项） | 6.7 MB |
| `OpenDebug-src-sha256.txt` | `src/` 全部 31 个源文件逐文件 SHA-256 | 2.6 KB |
| `ios-mcp-src-sha256.txt` | ios-mcp `src/` + `prefs/` 全部 53 个源文件逐文件 SHA-256（含脏工作区内容） | 5.0 KB |
| `ios-mcp-worktree-a3c278c-dirty.patch` | ios-mcp 未提交改动完整补丁 | 84 KB |
| `ios-mcp-worktree-status.txt` | ios-mcp `git status --porcelain` 输出 | 491 B |
| `OpenDebug-status.txt` | OpenDebug `git status --porcelain` 输出 | 154 B |
| `OpenDebug-HEAD.txt` / `ios-mcp-HEAD.txt` | 两个仓库的 HEAD 提交号 | 41 B |

快照压缩包 SHA-256：`7bfcf6b3d6a240c882df47ad5af0cd269f3322996eb102cd7943dbd59548a1ec`

## 4. 回退做法

### 源码回退（OpenDebug）

1. 本批改动只新增 `docs/merge/`（未跟踪）与方案文档，业务源码零改动。
2. 需要回到 HEAD 时：`git checkout -- .`（会丢弃后续批次已跟踪文件改动），或直接从基线包恢复：
   `tar xzf docs/merge/baseline/OpenDebug-d3059ea-src.tar.gz -C <空目录>`，再对照 `OpenDebug-src-sha256.txt` 校验。
3. 后续每批开始前，以本批基线包 + 上一批已验证包为回退点；不覆盖本目录的基线文件。

### 来源工程回退（ios-mcp）

本次迁移只读取 ios-mcp，不写入。若误改，回到基线状态：

1. `git checkout -- .` 恢复已跟踪文件到 HEAD（注意这会丢掉那 11 个文件的未提交迁移相关改动，因此优先用补丁恢复）。
2. 从 OpenDebug 侧找回原始脏工作区内容：`git apply docs/merge/baseline/ios-mcp-worktree-a3c278c-dirty.patch`（在 ios-mcp 根目录执行），再用 `ios-mcp-src-sha256.txt` 逐文件核对。
3. `.github/`、`scripts/sync_version.py`、`scripts/test_host.sh` 为未跟踪文件，本批未纳入补丁，迁移期间不删除、不修改。

### 设备侧回退

- 本批未连接设备，因此尚未录制“当前安装包版本 / 实际加载镜像 SHA-256”。
- 真机安装窗口开启时，第一件事是补录该快照（候选包版本、设备上 `ODebug.dylib` 与 `odebugd` 的 SHA-256、关键偏好键），再谈安装与回退；本批不写死回退包名。

## 5. 本批结论

- 基线已固定：OpenDebug 干净工作区 `d3059ea` + ios-mcp 脏工作区 `a3c278c`（补丁可复原）。
- 迁移台账见 `docs/merge/01-tool-ledger.md`（46 工具 + HTTP 端点 + 设置 + 辅助组件 + 许可证）。
- 去重矩阵见 `docs/merge/02-dedup-matrix.md`（跨项目去重 + OpenDebug 内部重复命令归并）。
- 下一步：批次 1“统一底座”开始前先确认去重归属，先在离线环境实现，不触达设备。
