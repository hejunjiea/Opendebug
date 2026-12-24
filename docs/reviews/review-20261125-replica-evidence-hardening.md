# 复刻对照证据链加固

日期：2026-11-25

## 修复范围

### 原版/复刻输入比较

`odebug_re_compare.py` 支持场景声明 `ignored_inputs`。这些键不参加 original/replica 的值相等比较，适用于 `runId`、`stage`、`evidenceName`、`evidencePath` 等每轮元数据；若同一键列入 `required_inputs`，仍会检查两份证据是否都提供该键，缺失继续记为 pending。

TDD 用例先验证不同 `runId` 与 `stage` 不会造成假差异，并验证缺失必需 `runId` 仍 pending。旧实现用例失败，修复后通过。F03 hit 与 hover 两个场景都明确列出四个元数据键。比较器拒绝非 string 数组配置，避免 `null` traceback 和字符串逐字符误解析。

### 单条记录截断

`odebug_re_run.py` 既拒绝证据根的 `truncated=true`，也拒绝 `records[]` 中任何 `truncated=true` 的记录，错误包含记录序号；证据文档没有 `records` 数组也会失败。新增单记录截断与缺失数组用例先在旧实现上失败，修复后通过，避免把局部不完整证据作为成功采集。

## 验证

运行：

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -p 'test_*.py'
```

结果：58 项通过。覆盖 runner 拒绝场景命令、协议响应校验、证据分块身份/长度校验、根/单条记录截断和 records schema、比较器元数据忽略、配置类型及 required-input 存在性。

本轮没有运行设备场景，也没有触碰 IDA。比较器忽略字段需由场景显式声明，行为输入默认仍参加比较。
