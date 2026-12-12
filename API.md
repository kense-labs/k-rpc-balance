# 负载均衡接口草案

建议导入名为 `rpc_balance`。以下为讨论用伪签名，未承诺 K ABI。

```text
choose_peer(input, options) -> Result
balance_diagnostic(error) -> Diagnostic
```

| 契约 | 含义 |
| --- | --- |
| 输入 | 本地对端与消息，首个夹具使用「为负载均衡构造最小有效本地对端与消息，调用 choose_peer。对照组覆盖双向回环、空消息与批量请求」 |
| 成功 | 返回会话事件及结果，可按[验收用例](ACCEPTANCE.md)复核 |
| 失败 | 保留错误分类和出错上下文。取消后不交付迟到响应 |
| 生命周期 | 调用方持有输入。跨调用保存的数据须显式复制或转移所有权 |
