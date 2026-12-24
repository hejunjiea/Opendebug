# OpenDebug 单 selector trace probe

日期：2026-11-27。

新增 `tools/odebug_trace_probe.py`，把以下流程封装为一次命令：

1. 拒绝已有活跃 hook，避免覆盖未知运行时状态；
2. 用 `!re selector` 核对类、方法、type encoding 和 IDA offset；
3. 通过 `!re trace add ... --ttl N` 安装一个 hook；
4. 等待调用方在同一窗口触发一次用户动作；
5. 读取 `!re trace log`；
6. 读取活跃列表，执行 `!re trace remove` 和 `!re trace clear`；
7. 再读列表，只有最终为空才返回成功；空调用单独返回 `NO_CALLS`。

## 离线验证

```text
tests.test_trace_probe: 4/4 pass
OpenDebug Python suite: 118/118 pass
```

原始日志：[trace-probe-suite-20261127.log](trace-probe-suite-20261127.log)，
SHA-256 `1fca666f231413e2648bb6d1a6b3cf128baa6e1fbf9551422690db11e42a34ed`。

覆盖已有 hook 拒绝、无调用、selector 安装/日志/清理成功，以及不合法
selector 参数拒绝。工具对 token 只用 `--token-file` 或环境变量，不把 AUTH
请求写入 transcript。

## 真机验证

2026-11-27 在 iPhone16,2 / iOS 17.2.1 / roothide SpringBoard 上执行：

```text
selector=TOJBMETHOD214:
owner=TOJBClass004
typeEncoding=v24@0:8@16
idaOffset=0x4faec
callCount=7
all arg0=0x0
cleanup remove=yes clear=yes finalActiveHooks=none
```

原始 transcript 由 TrollOpenJB 项目保存于
`evidence/device/opendebug-trace-wave11-20261127/transcript.json`。它证明
selector 被调用，不证明业务动作、高亮或 UI 完成。

## 仓库卫生

`.gitignore` 已加入 `TOKEN=*` 和 `.odebug_token`。已从 Git index 移除
历史 `TOKEN=*` 文件但保留本地文件；移除 Git 历史中的旧凭据仍需在主 agent
批准的单独批次中处理。
