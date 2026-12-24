# !eval 后台 UIKit 崩溃修复

## 现场

2026-11-25 23:02:59，SpringBoard `67544` 在复刻主库已加载后崩溃。
触发命令为：

```text
!eval [[TOJBReplicaFanMenuRootView alloc] init]
```

崩溃报告：

`/var/mobile/Library/Logs/CrashReporter/SpringBoard-2026-11-25-230259.ips`

本地证据：

`evidence/device/three-library-final-acceptance-20261125/SpringBoard-2026-11-25-230259.read.ips`

## 根因

4321 控制台的每客户端命令循环运行在 dispatch 后台队列。报告的故障线程是
`com.apple.root.utility-qos`，栈为：

```text
CA_ABORT_ON_NON_MAIN_THREAD_TRANSACTION_PUSH
CA::Transaction::ensure_implicit
UIViewCommonInitWithFrame
-[TOJBReplicaFanMenuRootView initWithFrame:]
tan_evalExpr
TANDebugConsoleEvaluateCommand
```

这不是 TrollOpen 复刻业务路径。它是 OpenDebug `!eval` 允许后台构造 UIKit
对象造成的工具诱发崩溃，并随后产生 `.eksafemode`。

## 修复

`TANDebugConsoleEvalExpressionRequiresMainThread` 在求值前做两层检查：

1. 用 Objective-C runtime 类层级识别 UIView、UIViewController、UIWindow、
   UIResponder、UIScene、UIApplication、UIGestureRecognizer、CALayer、
   CAAnimation 等对象，覆盖插件自定义子类。
2. 对实例地址表达式检查 `alloc`、`init`、`window`、`view`、`layer`、
   `addSubview:`、`setNeedsLayout` 等主线程限定 selector。

后台表达式命中时直接返回错误，不调用任何目标方法。只读视图检查继续使用
`!re ui`、`!re ivars`、`!re snapshot` 和 `!re vc`。

## 验证要求

- Python 主机测试锁定检查函数和两个求值入口的调用顺序。
- Objective-C 主机测试验证 UIView/UIApplication 表达式被拒绝，
  Foundation-only 表达式不受影响。
- arm64 与 arm64e 双架构构建和签名通过。
- 安装后先运行原会崩溃的表达式，确认返回拒绝文本且 SpringBoard PID 不变。
