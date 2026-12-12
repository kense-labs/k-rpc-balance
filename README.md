# k-rpc-balance

K0473 · 负载均衡 · **实验性实现** · [MIT](LICENSE) · [生态目录](https://github.com/kense-labs/kense/tree/main/ecosystem)

纯 K TCP 轮询与双向转发。每个池接收单个 IPv4 EndpointSlice 的有序完整快照，按命名空间、服务标签、UID 和具名 TCP 端口核对，最多 100 项，每项一个地址且显式声明 ready。只选就绪且未终止的地址，空集合撤销路由，非法快照保留原池。同版本重放保留轮询位置。调用方负责顺序、监听、取消流与客户端连接，forward 关闭后端连接。relay 在读写间检查取消和总预算，已写字节不能撤回。未覆盖 UDP、内核 NAT、会话亲和、自动重连和并发调度。 apply_event 接收按服务过滤的有序 ADDED、MODIFIED、DELETED。仅匹配身份的删除清空池，调用方负责书签和断线重建。 Directory 按连续的本地接收序号合并同一服务至多 8 个切片，按 IPv4 和端口去重，保留仍存在的下一轮询目标。拒绝跨 UID、重号或跳号更新。序号由调用方在有序流入口分配，资源版本不作数值排序，不识别上游已乱序且被重新编号的同 UID 消息。 Binding 校验单栈 IPv4 ClusterIP 服务的身份、服务网段、地址一致性和具名 TCP 端口。创建、更新和删除只改变解析值，套接字及接口由调用方管理。

## 使用与验证

在消费项目运行 `k add kense-labs/k-rpc-balance` 和 `k lock`，然后在源码中使用 `import rpc_balance;`。

[实现](rpc_balance.k) · [端到端示例](tests/e2e.k) · [验证记录与反例](verification/README.md)

~~~sh
k install --locked --offline
k test --locked --offline
k verify
k build --locked --offline
~~~

两端各三种状态、十种正常或异常输入、两种取消条件。成功后独立检查连续三次选择，失败核对版本、游标和旧地址。K TCP 回环另测批量二进制、空载荷、半关闭、超时、预先取消与迟到响应。有限模型不覆盖系统调用和并发时序。 保留 180 项，加入两种先前状态、四类事件与四种身份组合，范围扩展至 211 和 212。 新增 128 项双切片检查，覆盖地址和端口相同或不同、就绪条件、八种删除和错误输入、游标是否前进，两个范围由 211 和 212 扩展到 339 和 340。另测 800 项遍历、第九片拒绝、重建后旧 UID 删除。 新增 72 项 Service 事件检查覆盖初始状态、四类动作和九种字段组合。两组范围扩大至 411 和 412，保留所有既有用例。

[设计](DESIGN.md)、[接口草案](API.md)和[验收规划](ACCEPTANCE.md)保留立项时的约定。已验证边界以当前证据为准。
