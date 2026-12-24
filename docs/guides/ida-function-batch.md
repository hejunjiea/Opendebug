# 多 IDA 实例函数批量查询

`tools/ida_mcp_http.py --config` 对多个已运行的 IDA MCP HTTP 实例并发调用
`lookup_funcs`。这条路径只读，不调用 rename、comment mutation、`idb_save`
或任何写入工具。

## 配置

```json
{
  "timeout": 30,
  "retries": 1,
  "functions": ["0x1000", "0x2000"],
  "instances": [
    {
      "label": "main-runtime",
      "port": 13337,
      "functions": ["0x5F598", "0x5B708"]
    },
    {
      "label": "preferences",
      "endpoint": "http://127.0.0.1:13342/mcp",
      "timeout": 20,
      "functions": ["0x906C"]
    }
  ]
}
```

- `label` 必填且必须唯一，用于把结果与具体 IDA 实例对应起来。
- `endpoint` 必须是绝对 HTTP(S) MCP URL；省略时由本机 `port` 生成
  `http://127.0.0.1:<port>/mcp`。
- 实例 `functions`、`timeout`、`retries` 覆盖顶层默认值。配置没有顶层
  `functions` 时，每个实例必须提供自己的函数列表。
- `timeout` 必须大于零。`retries` 是首次请求之后的额外尝试次数。

## 命令

校验配置并生成计划：

```sh
python3 tools/ida_mcp_http.py \
  --config analysis/ida-instances.json \
  --dry-run
```

执行只读查询并把同一份 JSON 报告另存到文件：

```sh
python3 tools/ida_mcp_http.py \
  --config analysis/ida-instances.json \
  --workers 4 \
  --out analysis/ida-functions.json
```

`--timeout` 和 `--retries` 可覆盖配置顶层默认值。`--workers` 限制并发实例数，
默认取实例数与 32 中的较小值。输出实例始终按配置顺序排列，不受完成先后影响。

## 结果

报告 `schema` 为 `odebug-ida-function-batch-v1`，并固定包含
`readOnly: true`、`dryRun`、`tool: "lookup_funcs"`、`summary` 和
`instances`。每个实例结果包含：

- `label`、`endpoint`、`timeout` 和 `retries`；
- 传输是否成功、`responseRequestId` 和实例级 `error`；
- 与输入函数列表顺序一致的 `functions`；
- 每项查询的原始 `row`、规范化 `function`、是否找到，以及缺行错误。

HTTP 408、425、429、500、502、503、504、连接错误和超时会按 `retries`
重试。每次重试都分配新的 JSON-RPC `id`，且仍只接受与当前请求 ID 完全匹配的响应。
当前请求超时后，服务端可能已经处理该只读查询，重试会再次查询同一地址。

## 退出码

- `0`：所有实例都成功返回，且每个输入函数都有一条结果行。
- `1`：报告已生成，但至少一个实例通信失败或缺少查询结果。
- `2`：配置无效、CLI 参数组合无效或报告无法写出。
