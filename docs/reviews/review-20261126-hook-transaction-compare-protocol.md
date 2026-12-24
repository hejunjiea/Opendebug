# OpenDebug 1.0.193：Hook 事务、证据比较、偏好隔离与响应完整性

本轮针对复刻动态验收中会直接造成宿主损坏或假阳性的三个问题完成修复，并保留 1.0.191 的 UIKit 主线程门、`!re snapshot` 生命周期防护和三名宿主核验能力。

## Hook 安装事务

`TANHookConsole.m` 原实现先调用 `MSHookMessageEx`，再检查重复项和空闲槽位。重复 hook 或达到 32 槽上限时，方法已经被 swizzle，但 `!re trace list` 看不到记录，`!re trace clear` 也无法恢复。

1.0.192 改为持锁完成重复项检查和槽位预留，再执行 swizzle。substrate 返回失败时用 hook 前保存的 `rawImp` 恢复方法实现。`v@:@?` 的 void、一个对象参数、一个 block 参数也改用独立的精确 ABI trampoline，不再复用返回 id 的三对象参数模板。

真机 smoke：

```text
OK: 已 hook TOJBClass041.TOJBMETHOD081:（20 秒后自动恢复）
FAIL: 已 hook 过
OK: 已恢复 1 个 hook
(无活跃 hook)
```

SpringBoard PID 未变化，安全模式标记不存在。

## 证据比较

`odebug_re_compare.py` 原先把所有四位以上的十六进制值归一化为 `<address>`。`reason=0x0001 level=0x0004` 与 `reason=0x0002 level=0x0008` 会被误判为 match。

1.0.192 只归一化已知指针字段、模块加载地址和 `!re` 命令中的地址参数。`reason`、`level`、`state`、`type`、`mask` 等业务值保持原值。新增失败用例验证两组不同的 0x 业务值产生 `different`。

## 响应完整性

`odebug_re_run.receive_reply()` 原先在 EOF 或空闲超时后接受没有协议结束标记的残包。1.0.192 保留“完全空响应”的既有诊断，同时拒绝任何非空但缺少 `__ODEBUG_END__` 的响应。新增 socketpair 用例验证残包报错。

## 回归

```text
OpenDebug Python: 102/102 PASS
OpenDebug 1.0.193-2 arm64/arm64e build and signing: PASS
Package SHA-256:
09bab8707dcd3e8d97f21cbf31685ab926c40f9aac58df88542b3970c0f18951
```

## 1.0.193：禁止 `!eval` 触碰偏好系统

1.0.192 真机执行

```text
!eval [[NSUserDefaults standardUserDefaults] persistentDomainForName:@"com.charlieleung.trollopenjbprefs"]
```

后 4321 连接立即断开，SpringBoard `70845` 进入安全模式。`!safe off` 删除确认存在的标记并重启一次 SpringBoard，恢复进程为 `70858`。恢复后的崩溃目录没有新增 `.ips`，但安全模式和进程替换均已保存。

1.0.193 在 `!eval` 调用前同时拒绝 UIKit/CoreAnimation、`NSUserDefaults`、`persistentDomainForName:`、`CFPreferencesCopyAppValue`、`CFPreferencesSetAppValue` 和 `CFPreferencesAppSynchronize`。偏好验收改用设置页或受控测试工具，禁止再从后台 eval 绕过 cfprefsd。

同版补充 `B@:@B` 的 bool-object-bool trampoline，使 `launchApplicationWithIdentifier:suspended:` 可以被精确观察，供长按应用启动真机验收使用。
