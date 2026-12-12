# 有限域契约验证

- 实现提交 `25a253c00ad36bd1cddad8b0ad2063234de6796b`，工具 `k v0.4.1-65-gaa152f5 (runtime ad0b647c1a57)`
- [端到端程序](../tests/e2e.k) 通过。验证范围为纯 K TCP 轮询与双向转发。每个池接收单个 IPv4 EndpointSlice 的有序完整快照，按命名空间、服务标签、UID 和具名 TCP 端口核对，最多 100 项，每项一个地址且显式声明 ready。只选就绪且未终止的地址，空集合撤销路由，非法快照保留原池。同版本重放保留轮询位置。调用方负责顺序、监听、取消流与客户端连接，forward 关闭后端连接。relay 在读写间检查取消和总预算，已写字节不能撤回。未覆盖 UDP、内核 NAT、会话亲和、自动重连和并发调度。 apply_event 接收按服务过滤的有序 ADDED、MODIFIED、DELETED。仅匹配身份的删除清空池，调用方负责书签和断线重建。 Directory 按连续的本地接收序号合并同一服务至多 8 个切片，按 IPv4 和端口去重，保留仍存在的下一轮询目标。拒绝跨 UID、重号或跳号更新。序号由调用方在有序流入口分配，资源版本不作数值排序，不识别上游已乱序且被重新编号的同 UID 消息。 Binding 校验单栈 IPv4 ClusterIP 服务的身份、服务网段、地址一致性和具名 TCP 端口。创建、更新和删除只改变解析值，套接字及接口由调用方管理。
- [独立判据及枚举](model.k) 生成 412 个观察值，期望为真的有 49 个，为假的有 363 个。
- 输入边界为两端各三种状态、十种正常或异常输入、两种取消条件。成功后独立检查连续三次选择，失败核对版本、游标和旧地址。K TCP 回环另测批量二进制、空载荷、半关闭、超时、预先取消与迟到响应。有限模型不覆盖系统调用和并发时序。 保留 180 项，加入两种先前状态、四类事件与四种身份组合，范围扩展至 211 和 212。 新增 128 项双切片检查，覆盖地址和端口相同或不同、就绪条件、八种删除和错误输入、游标是否前进，两个范围由 211 和 212 扩展到 339 和 340。另测 800 项遍历、第九片拒绝、重建后旧 UID 删除。 新增 72 项 Service 事件检查覆盖初始状态、四类动作和九种字段组合。两组范围扩大至 411 和 412，保留所有既有用例。
- 契约文件 SHA-256 为 `d13f07ea8b9c4106d48381bc515af4d28bcfb115bdfb33db4ccc3afa161c53eb`。

## 结果

```text
states: 823 generated, 412 distinct, 0 left on queue, depth 2
actions (times enabled): Done=411 Evaluate=411
VERDICT: PASS
states: 825 generated, 413 distinct, 0 left on queue, depth 2
actions (times enabled): Done=412 Evaluate=412
VERDICT: PASS
```

TLC 穷举前 N−1 和全部 N 个观察值。每个编号由 K 测试程序的循环确定。每行包含编号、独立预期、实际判定与后置条件。模型校验判定相符且后置条件成立。检查对象是实际 K 代码在有限域内的结果表，不覆盖未枚举输入、真实并发交错、编译器正确性或外部服务行为。

## 反例

在临时副本把 `!balance_ip::contains_ip(cidr, address)` 改为 `false` 后，第 341 号观察值出现反例。预期 0，实际 1，后置条件 0。模型中反转 Observed 判断也触发 ContractHolds 违规。原始源码未被更改。

## 复核

运行 `k run tests/e2e.k` 和 `k run verification/model.k`。正式复核使用 kense 主仓库的 [验证脚本](https://github.com/kense-labs/kense/blob/main/ecosystem/verify.py) 和 dmoka/skills 的 model-check-design 工具。
