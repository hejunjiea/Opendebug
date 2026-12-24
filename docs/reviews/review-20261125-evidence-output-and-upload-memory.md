# 2026-11-25 Evidence 输出与上传内存稳定性

## 问题与根因

真机证据 `f03-replica-20261125-arc-highlight` 记录了 5 条命令，但
`records[].output` 全部为空。根因有两处：

1. `TANHookConsole.m` 的私有响应函数直接写 socket，没有调用
   `TANREAppendOutput()`，因此 hook/trace 文本未进入 evidence record。
2. `TANREEndEvidence()` 先封存 pending record，再停用会话。主控制台随后
   记录的结束回复已经不在活动会话内。

连续 24 KiB `!putb` 上传又暴露了第二个稳定性问题。odebugd 的
`@autoreleasepool` 只包围整条长连接，没有按命令释放；同时每条上传命令的
完整 base64 被写入日志。实测 RSS 每块增加约 0.45 MiB，第 9 块后进程被
系统终止，连接关闭且安装没有执行。

## 修复

- `TANHookConsole.m` 的 `tan_sendRsp()` 现在先写 evidence recorder，再写
  socket。
- `TANReverseEvidence.m` 在 pending record 封存之前写入结束摘要。
- 直接 `!hook` / `!unhook` 不再在 `TANREBeginCommand()` 之前早退；
  它们与 `!re trace` 重写路径共用同一条 command/output 记录链。
- `odebugd.m` 为每条命令建立独立 `@autoreleasepool`。
- `!putb` 日志改为 `!putb <redacted>`，其他超长命令只记录前 240 字符。
- `!log` 改为真正读取日志尾部 512 KiB，避免日志增长后返回空结果。

## 主机回归

| 验证 | 结果 |
|---|---|
| 新红测：hook 命令输出必须进入 evidence record | 修改前失败 |
| 新红测：end 记录必须包含结束摘要 | 修改前未覆盖，修复后通过 |
| `tests/test_re_namespace.sh` | 通过 |
| `python3 -m unittest discover -s tests -p 'test_*.py'` | `68/68` 通过 |
| Theos arm64 + arm64e clean build | 通过 |

新增测试：

- `tests/test_hook_evidence_output.m`
- `tests/test_odebugd_upload_memory.py`

## 真机验证

设备为 iPhone16,2、iOS 17.2.1、roothide。

### Evidence smoke

安装 `com.tanyou.odebug 1.0.181-8+debug` 后，在 SpringBoard PID 42801
上跨连接执行：

```text
!re evidence begin odebug-181-6-trace-smoke
!re trace list
!re evidence end
```

结果为 `records=2`、`outputBytes=110`。两条 record 均有非空输出：

```text
command: !re trace list
output:  (无活跃 hook)

command: !re evidence end
output:  ✅ 证据会话已结束
        文件: .../20261125-101653-odebug-181-6-trace-smoke.json
```

### Direct hook smoke

`1.0.181-9+debug` 在 SpringBoard PID 43635 上执行：

```text
!re evidence begin odebug-181-9-direct-hook-smoke
!hook list
!unhook NSObject missingEvidenceSmoke:
!re trace list
!re evidence end
```

结果为 `records=4`、`outputBytes=138`。直接 hook、直接 unhook、trace
重写和 end 四条 record 均保留非空 output，证明快速分支早退问题已消除。

### Upload smoke

两次复现均使用同一 24 KiB 分块协议：

| 版本 | 结果 | PID | RSS 观察 |
|---|---|---|---|
| 1.0.181-6/7 修复中 | 文件可到达末尾，但连接结束后 daemon 发生额外重启，无法排除风险 | 42912 → 43052/43053 | 尚无合格尾部日志 |
| 1.0.181-8 | 296072 字节上传和 `!pute` 一次完成 | 43131 全程不变 | 18.7 → 19.2 → 19.0 MiB，16 个块稳定，无线性增长 |
| 1.0.181-9 | 直接 hook evidence 4/4 record 非空 | SpringBoard 43635 | odebugd 上传修复保持 |

`1.0.181-8` 日志同时确认每条记录都是 `!putb <redacted>`，没有复制
base64 payload。上传文件
`/var/mobile/Media/odebug-guard-d639eded.deb` 在设备上为 296072 字节，
与宿主 DEB 大小一致。

## 构建身份

| 项目 | 值 |
|---|---|
| 包名 | `com.tanyou.odebug` |
| 设备版本 | `1.0.181-9+debug` |
| 架构 | `iphoneos-arm64e` |
| DEB | `packages/com.tanyou.odebug_1.0.181-9+debug_iphoneos-arm64e.deb` |
| DEB SHA-256 | `59d11ddaaff4a1b783b71163dbd1a2c5b79603afb50b927375dfeaa921303451` |

## 证据

- `odebug-1.0.181-6-trace-evidence.json`
- `odebug-1.0.181-8-upload-smoke-log.txt`
- `odebug-1.0.181-8-upload-smoke-sys.txt`
- `odebug-1.0.181-8-upload-smoke-ls.txt`
- `odebug-1.0.181-8-dpkg-after-install.txt`
- `odebug-1.0.181-8-install.json`
- `odebug-1.0.181-9-install.json`
- `odebug-1.0.181-9-direct-hook-evidence.json`

## 边界

- OpenDebug SpringBoard 插件已加载新二进制；odebugd 已实际执行上传 smoke。
- 本轮 ODebugd 内存修复只验证到 296 KiB 级协议 payload，未声明无限大小
  上传上限。
- 复刻插件的 F03 横屏仍待真机方向验收。
