# `!re snapshot` 对象生命周期崩溃修复

## 现场

2026-11-25 23:39:46 和 23:43:12，SpringBoard `69037`、`69348`
在读取菜单 UIButton 的 `_tag` 时崩溃。第二次报告：

`/var/mobile/Logs/CrashReporter/SpringBoard-2026-11-25-234312.ips`

项目证据：

`evidence/device/three-library-final-acceptance-20261125/SpringBoard-2026-11-25-234312.ips`

## 根因

菜单在 12 秒手势结束时释放。主机侧批量检查仍持有刚读取的 UIButton
地址。旧 `!re snapshot` 先用 `vm_region` 判定可读，再直接执行
Objective-C 类读取，存在两个竞态：

1. `vm_region` 返回可读后对象可能在访问前释放或解映射。
2. arm64e 对象 isa 与 runtime 类表指针都带 PAC，未剥离时不能可靠匹配。

## 修复

OpenDebug 1.0.190 把对象头和 ivar 字节读取改为
`vm_read_overwrite`。1.0.191 再对对象 isa 和 `objc_getClassList`
类指针两侧剥离 PAC 后比对。只有 isa 精确属于当前 registered class
才继续查找 ivar。对象型 ivar 也通过安全 copyout 读取，不再调用
`object_getClass` 或 `object_getIvar` 解引用竞态对象。

## 真机验证

- `!re snapshot 0x20 _tag`：返回“对象头无效或生命周期已结束”。
- 已退出进程的旧 UIButton 地址：返回“对象地址不可读”。
- SpringBoard PID 不变。
- 安全模式标记不存在。
- OpenDebug Python 测试 `96/96`、Objective-C 证据回归、arm64/arm64e
  构建和签名通过。
- DEB SHA-256：`52d0d871b926e4c4853856f65a9e38e1c97d8002bdad970a6299f3a228825134`
