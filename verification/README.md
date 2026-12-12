# 有限域契约验证

- 实现提交 `8521f728008796310c53477a5b5776a5d9186761`，工具 `k v0.4.1-65-gaa152f5 (runtime ad0b647c1a57)`
- [端到端程序](../tests/e2e.k) 通过。验证范围为纯 K TCP 轮询与双向转发。每个池接收单个 IPv4 EndpointSlice 的有序完整快照，按命名空间、服务标签、UID 和具名 TCP 端口核对，最多 100 项，每项一个地址且显式声明 ready。只选就绪且未终止的地址，空集合撤销路由，非法快照保留原池。同版本重放保留轮询位置。调用方负责顺序、监听、取消流与客户端连接，forward 关闭后端连接。relay 在读写间检查取消和总预算，已写字节不能撤回。未覆盖多切片、UDP、内核 NAT、会话亲和、自动重连和并发调度。
- [独立判据及枚举](model.k) 生成 180 个观察值，期望为真的有 18 个，为假的有 162 个。
- 输入边界为两端各三种状态、十种正常或异常输入、两种取消条件。成功后独立检查连续三次选择，失败核对版本、游标和旧地址。K TCP 回环另测批量二进制、空载荷、半关闭、超时、预先取消与迟到响应。有限模型不覆盖系统调用和并发时序。
- 契约文件 SHA-256 为 `5a76d4e7812084b77d0c62b95da5c7ea0aacc64d117b5b3d4ade855a127ddab9`。

## 结果

```text
states: 359 generated, 180 distinct, 0 left on queue, depth 2
actions (times enabled): Done=179 Evaluate=179
VERDICT: PASS
states: 361 generated, 181 distinct, 0 left on queue, depth 2
actions (times enabled): Done=180 Evaluate=180
VERDICT: PASS
```

TLC 穷举前 N−1 和全部 N 个观察值。每个编号由 K 测试程序的循环确定。每行包含编号、独立预期、实际判定与后置条件。模型校验判定相符且后置条件成立。检查对象是实际 K 代码在有限域内的结果表，不覆盖未枚举输入、真实并发交错、编译器正确性或外部服务行为。

## 反例

在临时副本把 `pool.uid[..] != uid` 改为 `pool.uid[..] == uid` 后，第 0 号观察值出现反例。预期 1，实际 0，后置条件 0。模型中反转 Observed 判断也触发 ContractHolds 违规。原始源码未被更改。

## 复核

运行 `k run tests/e2e.k` 和 `k run verification/model.k`。正式复核使用 kense 主仓库的 [验证脚本](https://github.com/kense-labs/kense/blob/main/ecosystem/verify.py) 和 dmoka/skills 的 model-check-design 工具。
