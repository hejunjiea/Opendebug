# 三库快速排他验收

`tools/odebug_three_library_verify.py` 通过 `odebugd` 的 `4322` AUTH
协议执行只读镜像检查，用于原版基线、复刻排他和恢复原版三个阶段。

## 命令

```sh
python3 tools/odebug_three_library_verify.py \
  --host 172.20.10.1 \
  --token-file ~/.odebug_token \
  --host-spec "SpringBoard,${SPRINGBOARD_PID},TrollOpenJB.dylib,TrollOpenJBReplica.dylib" \
  --host-spec "Preferences,${PREFERENCES_PID},TrollOpenKeyboard.dylib,TrollOpenKeyboardReplica.dylib" \
  --host-spec "mediaserverd,${MEDIASERVERD_PID},TrollOpenCamera.dylib,TrollOpenCameraReplica.dylib" \
  --original-only-host-spec "SpringBoard-helper,${SPRINGBOARD_PID},AATrollOpenUnlock.dylib,AATrollOpenUnlockReplica.dylib"
```

`--host-spec` 可重复。每个值的四段依次是宿主名、进程 PID、原版模块片段和
复刻模块片段。工具固定连接 `4322`，不访问 TLS、`4321` 或 MCP。

对于装有原版辅助包的设备，加入上述 `--original-only-host-spec`。同一 PID
必须出现在普通配对项中。原版基线和恢复原版时，要求恰好一个原版辅助库且无
历史复刻辅助库。复刻排他时要求两者均未加载。辅助项在
`original_only_targets` 中报告观测路径、计数和预期，任何差异都令总体检查失败。
没有这类辅助库的项目可以省略该参数。

每次运行的命令顺序如下：

1. `!safe status`
2. 每个宿主执行 `!re module <pid> <original-module>`
3. 每个宿主执行 `!re module <pid> <replica-module>`

相同命令只查询一次。默认单命令超时为 5 秒，可用 `--timeout` 调整。

## 判定

每个目标必须严格返回：

- 唯一 `[re.module]` 标记。
- `pid` 与请求 PID 完全一致。
- 正数 `镜像数`。
- 每个镜像索引小于该镜像总数。
- 没有匹配时必须出现明确的“没有匹配”行。

目标状态只有以下四类：

| 状态 | 原版匹配数 | 复刻匹配数 |
|---|---:|---:|
| `original-only` | >0 | 0 |
| `replica-only` | 0 | >0 |
| `mixed` | >0 | >0 |
| `missing` | 0 | 0 |

同一 PID 的原版与复刻查询必须报告相同镜像数。所有宿主还必须得到同一个
`original-only` 或 `replica-only` 状态，工具才会输出总体 `mode`：

- 全部 `original-only`：`mode=original`
- 全部 `replica-only`：`mode=replica`
- `mixed`、`missing`、`error`、宿主间状态不一致、安全模式标记存在或协议
  失败：总体 `status=fail`

## 协议安全门

每次命令建立独立 TCP 连接并发送：

```text
AUTH <token> <command>\n
```

只有读取到 `__ODEBUG_END__` 且标记后存在换行时，响应才算完整。连接
提前关闭、超时、非法 UTF-8、响应超过 4 MiB、缺少结束标记、PID 不匹配、
镜像索引越界或 600 行显示上限可能截断时全部 fail-closed。

工具的 JSON 使用排序键和固定缩进；不会输出 token。退出码为 `0` 仅表示
总体 `status=pass`，其他情况为 `1`。

## 输出示例

```json
{
  "mode": "replica",
  "safe": {
    "safe_mode": false
  },
  "schema": "odebug-three-library-verify-v1",
  "status": "pass",
  "targets": [
    {
      "classification": "replica-only",
      "name": "SpringBoard",
      "pid": 1234
    }
  ]
}
```

实际输出还包含每个 needle 的匹配路径和加载地址。本工具只证明指定 PID
在查询时刻的模块排他状态，不替代设置面板、Camera 行为或 UI 功能验收。
