# 第三方许可与归属说明

本文件记录迁移过程中复用的第三方代码归属，不改变各来源工程原有许可，也不表示 OpenDebug 整体适用单一许可。

## ios-mcp（MIT）

- 来源：`ios-mcp`（仓库 HEAD `a3c278c3bb54f721833ff8ee73abdffdbb751819` 及其基线中记录的脏工作区内容）。
- 许可：MIT License，Copyright (c) 2026 witchan。
- 迁移范围：`src/plugin/ODAXSession.m` 的文本匹配/可见元素筛选/结果摘要语义、`src/plugin/ODAXTools.m` 的参数与结果形状，以及 `src/plugin/ODAXRuntime.m` 使用的私有 AXRuntime 符号与数字属性 ID（由 `ios-mcp/src/accessibility` 与私有头文件获知）。实现为独立精简适配，不整文件复制原文件。

### MIT License 原文

```text
MIT License

Copyright (c) 2026 witchan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## PaddleOCR / ONNX Runtime / 模型（批次 4）

- 来源：`ios-mcp` 仓内 `mcp-ocr-worker` 与随附的 `third_party/paddleocr`（PaddleOCR PP-OCRv5_mobile 检测/识别模型、ONNX Runtime 1.20.1 运行库、Clipper 等依赖）。
- 许可：PaddleOCR 为 Apache License 2.0；ONNX Runtime 为 MIT License；其余第三方组件许可见 `third_party/paddleocr/LICENSE-*` 与 `third_party/paddleocr/ONNXRuntime-ThirdPartyNotices.txt`，原文随包安装至 `/usr/share/opendebug/paddleocr/`。
- 迁移范围：`ocr-worker/`（独立进程 `odebug-ocr-worker`，通过 stdin/stdout 4 字节大端长度 + JSON 帧与插件通信）与 `third_party/paddleocr/` 资源；插件宿主只编排，不链接推理框架。Vision 路径直接使用系统 Vision 框架，无第三方依赖。
- 模型权重与运行库随 deb 一起分发，`/usr/share/opendebug/paddleocr/sha256.json` 记录各文件校验和，打包脚本 `tools/stage_ocr_worker.sh` 负责校验与安装。

## 统一日志辅助件（批次 5）

- 来源：`ios-mcp` 仓内 `mcp-logreader`（`main.m` 与 `mcp-logreader_entitlements.plist`），OpenDebug 版位于 `logreader/`（`main.m`、`entitlements.plist`、`Makefile`），安装为 `/usr/bin/odebug-logreader`。
- 许可：随 `ios-mcp` 一并适用上方 MIT License（Copyright (c) 2026 witchan）。
- 迁移范围：保留原辅助件连接 `diagnosticd` 的 `OSLogEventLiveStream` 活捕获思路与私有 entitlement 声明，改为独立可执行文件 `odebug-logreader`（application-identifier `com.tanyou.odebug.logreader`），输出 NDJSON 摘要/错误行；由 `ODDaemonLogService` 以子进程方式调用并解析。签名后的 arm64 产物（含 entitlements）由 `tools/stage_logreader.sh` 打入 deb。

后续若迁入其他第三方辅助件、模型或引擎，应在对应批次补充其独立许可与归属；本文件当前覆盖批次 3 的 AX 适配、批次 4 的 OCR worker 与批次 5 的日志辅助件。
