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

## Supervisor 本地负载均衡

对照 [K3s servers.go](https://github.com/k3s-io/k3s/blob/e9ea7119a4f59ea0f01c66b2952abe376b10dd18/pkg/agent/loadbalancer/servers.go)。由一个事件循环独占 Supervisor，不能复制含活动连接的实例。使用方式见 [K 回环测试](tests/e2e.k)。

- configure 接收最多 64 个 Address 和一个默认地址。以原始 host 和 port 匹配，空默认地址取消回退。数字 IP 或 ASCII DNS 标签，不接受方括号、区域标识符或尾点。非法输入不改变状态。成员删除立即关闭连接，默认地址退出成员表后留在备用状态。角色变化或重建会换发 id。
- health 使用当前服务器 id，0 表示无新结果，1 表示失败，2 表示成功。调用者负责探测和计时。同代结果须按顺序提交。过期 id 返回 false。状态值按上游指标使用 1 到 7。preferred 超过 60 秒后的成功检查才降为 healthy。
- weighted 默认关闭，按状态和连接数降序拨号。同分按槽位顺序。开启时健康及以上后端按权重无放回抽取，preferred 权重为 2，其余为 1。低状态后端仍按原顺序回退。
- dial 接收取消套接字（0 表示无）和 1 到 60000 毫秒预算，返回错误码和本实例的连接令牌。0 成功，1 参数非法，3 无目标，4 取消，5 超时，6 全部失败，7 已占用 256 个连接。阻塞解析和拨号只能在返回后检查取消及超期。失败不交付令牌。
- socket_for 借出描述符，每次变更后须重新查询，失效返回 -1。调用者不能直接关闭。release 释放一个令牌，shutdown 清空连接和成员。保留序号防止同一实例重用旧令牌。

## Agent 地址同步和健康调度

使用单一事件循环，now 来自同一单调纳秒时钟。调用者负责传输和计时，保留一个 Agent 实例，不能复制或直接修改内部状态。

1. start_agent 接收默认 Supervisor 地址和独立 API 端口，0 表示共用。默认地址先作为备用，立即可领取连接尝试。
2. stage_addresses 接收完整的 API 地址列表，最多 64 项。独立端口模式要求每项使用配置的 API 端口，映射时只替换端口。非空合法列表重新开始 3 秒等待，空列表和拒绝的输入保留未决更新。
3. 在 wake_at 返回的期限或事件到达时调用 tick。先应用到期地址，再按一秒间隔读取最新状态。跳过的周期不会补算。共享地址保留原尝试，移除的地址令牌失效。wake_at 为 -1 表示已停止。
4. 用 take_attempt 循环领取到期地址至返回 0。非零令牌仅在本实例内有效。传输建立成功后 report_link 提交 true，失败或断开时提交 false，3 秒后可重试。重复建立、迟到结果及倒退时间均拒绝。调用者在 attempt_slot 为负时取消对应传输。
5. stop_agent 撤销所有尝试并关闭两个负载均衡池的连接。外部传输由调用者关闭。重新启动同一实例保留序号和单调时钟下界。

## 后端地址缓存

- config_bytes 和 save_config 按 K3s 的 ServerURL 和 ServerAddresses 写入 JSON。只记录默认地址和正式成员，排除纯备用节点。传入 http 或 https，端口显式给出。IPv6 使用方括号。
- decode_config 和 load_config 严格检查两个字段、默认 URL 完整匹配、原始列表最多 64 项、文件最多 65536 字节。保留首次出现的地址，拒绝非法项、前导零端口、额外字段和重复字段。失败时保留原 Snapshot。
- update_config 用于单个 Supervisor。返回 0 表示从匹配文件恢复，1 表示用当前池重建缺失、损坏或不匹配的文件，-1 表示文件操作或配置失败。匹配地址不重建已有连接。
- start_cached 在已停止的 Agent 上启动。以一个 Supervisor 文件恢复，独立 API 池从相同主机和指定 API 端口派生。独立端口模式要求缓存成员使用 Supervisor 的默认端口。返回值同 update_config。缓存不恢复健康状态或令牌。
- tick_cached 使用与启动时相同的路径和协议，0 无写入，1 写入完成，-1 时间、协议或调度错误，-2 已应用但存盘失败。-2 时保留 dirty 标记，下次调用重试最新生效列表。停止前调用方须自行处理未成功的写入。
- 由一个写入者在已存在的可信父目录内使用固定路径，拒绝符号链接目标。通过 K 标准库 write_file_atomic 替换普通文件。未提供多写入者协调、父目录竞争防护或断电持久性保证。

## K3s Agent 本地 TCP 监听

open_local(front, ipv6, port, capacity) 只在 127.0.0.1 或 ::1 监听，端口 0 请求动态分配并写入 front.port。容量为 1 至 256，默认 256。每个 LocalProxy 固定与一个 Supervisor 配合，可使用 Agent.supervisor 或 Agent.api。应在同一事件循环内调用 tick、poll_local 和配置更新，关闭时先 close_local，再 stop_agent。

poll_local(front, pool, cancel, dial_ms) 先为各存量连接的两个方向分别执行一次非阻塞读或写，再尝试接收一个新客户端。每方向最多暂存 16384 字节，保留部分写入后的剩余数据。读到 EOF 后通知另一端写半关闭，反向传输继续。每轮通过连接令牌重新获取后端，地址移除或健康降级撤销令牌后关闭对应客户端。已有会话不改绑后端。容量不足时关闭新接入的连接。返回 0 表示本轮完成，1 参数错误，3 无目标，4 取消并关闭监听，5 拨号超时，6 监听或拨号失败，7 容量已满。错误计数 errors 是 aborted 中的传输错误子集。取消句柄传 0 表示禁用，正数应使用独立套接字。

dial 增加可选监听端口和地址族以跳过指向自身的候选。识别同端口本地地址、通配地址和 localhost，其他 DNS 别名由配置方排除。拨号超时 1 至 60000 毫秒，所有候选共享。拨号期间单线程暂缓已有连接的调度。未设置转发总时限，不解析 TLS 内容，未实现 TCP 保活调优、SNI 分流或 PROXY 协议。

## Agent 的 HTTP 和 SOCKS5 代理

在 start_agent 或 start_cached 之前调用 select_agent_route(agent, url, enabled, http, https, exclude) 或 load_agent_route(agent, url)。后者按 K3S_AGENT_HTTP_PROXY_ALLOWED、HTTP_PROXY、HTTPS_PROXY、NO_PROXY 和小写代理变量读取配置。按初始 URL 选择一次，两个池同时生效。调用失败保留原值，启动方应中止启动。运行中拒绝修改，stop_agent 清空配置。不调用时默认直连。

支持无认证 HTTP CONNECT 和 SOCKS5 TCP CONNECT，HTTPS 代理须传入独立信任根。单次 dial 的所有候选共享同一路由和预算，不会在代理失败后改用直连。连接成功后数据流仍需由上层验证目标 TLS。代理地址指向已知本地监听端点时返回 3。取消在同步握手前后生效，系统 DNS 阻塞可能超过预算。缓存只存后端地址，重启时应重新加载代理配置。

## HTTPS 代理

select_agent_route 和 load_agent_route 增加末尾可选参数 ca。HTTPS 代理要求单个 P-256 DER 根证书。配置阶段检查外层标记和 128 至 16384 字节长度，握手验证链、有效期和代理主机名。代理主机支持小写 DNS 名和 IPv4。当前路由与信任根在 start_cached 期间保留，stop_agent 清空，缓存不写入信任根。

通过 poll_local 使用 HTTPS 代理。原始 dial 接口无法表示外层 TLS 状态，遇到 HTTPS 路由返回 1 和空令牌。传输使用 TLS 1.3、X25519、ChaCha20-Poly1305 和 HTTP/1.1 CONNECT，握手与重试共享预算。上行缓存一条至多 16406 字节的密文记录，下行按头部精确读取至多 16645 字节，验签后再转交。遇到裸 EOF 报错。支持完整的单记录会话票据消息并丢弃，不支持恢复和 KeyUpdate。目标 TLS 由本地客户端独立完成。继承实验性 TLS 库的证书和侧信道限制，禁止用于生产。
