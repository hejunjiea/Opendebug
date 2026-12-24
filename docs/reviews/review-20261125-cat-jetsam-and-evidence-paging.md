# 1.0.187：大文件读取 Jetsam 与 Evidence 分页修复

## 根因

`!cat` 的 `stringFromFile()` 先使用 `NSData dataWithContentsOfFile:` 读取整个文件，再截取前 512 KiB。设备日志增长到 125,142,393 字节后，两条 Jetsam 报告分别在 15:01:50 和 15:01:53 以 `per-process-limit` 终止 `odebugd`，对应 PID 53776、54473。SpringBoard 不是这两个 Jetsam 的受害者。

`!re evidence read` 的 offset 使用十六进制解析，但 length 使用 `integerValue`。传入 `0x20000` 时长度退化为 1 字节，导致主机分页下载无法前进。

## 修复

- `stringFromFile()` 改为 `NSFileHandle readDataOfLength:cap`，内存上限由请求长度决定，并在 `@finally` 关闭句柄。
- Evidence length 同时支持十进制和 `0x` 十六进制；无效长度返回显式 JSON 错误。
- 新增 128 KiB 首页、offset 0x20000 第二页和 EOF 断言。
- 新增大文件不得整文件载入的静态回归。

## 验证

- Python 测试：80/80。
- `tests/test_re_namespace.sh`：通过。
- 双架构 `odebugd` 与 `ODebug.dylib` 构建、打包、设备 Entitlement 检查通过。
- 设备安装 `com.tanyou.odebug 1.0.187-2+debug` 后，读取 125 MiB 日志返回 524 KiB，守护进程 PID 55082 前后不变。
- SpringBoard 未因本次安装重启。

包 SHA-256：`444986242261a6f85aa14bd6fbcb88a215411c9ce2b6abc9de45f9016097fbbb`。
设备重签后 `odebugd` SHA-256：`25297068538dad8e870b5c04ee69b6364fcbc806a2f79fbad684856176d89349`。
