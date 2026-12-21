# k-rpc-balance

English | [简体中文](README.zh-CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE) [![K >= 0.8.5](https://img.shields.io/badge/K-%3E%3D0.8.5-0f766e.svg)](https://github.com/kense-labs/klang) [![Version](https://img.shields.io/badge/version-v0.2.2-1d4ed8.svg)](CHANGELOG.md) [![E2E Coverage](https://img.shields.io/badge/E2E%20Coverage-100.00%25-16a34a.svg)](tests/e2e.k) [![TLC Verified](https://img.shields.io/badge/TLC%201.7.4-PASS%20x2-16a34a.svg)](verification/README.md)

**K0473** · Pure-K **负载均衡** library (`网络服务 / 服务通信`) for the [Kense K Language Ecosystem](https://github.com/kense-labs/kense/tree/main/ecosystem).

## Overview

纯 K TCP 轮询与双向转发。每个池接收单个 IPv4 EndpointSlice 的有序完整快照，按命名空间、服务标签、UID 和具名 TCP 端口核对，最多 100 项，每项一个地址且显式声明 ready。只选就绪且未终止的地址，空集合撤销路由，非法快照保留原池。同版本重放保留轮询位置。调用方负责顺序、监听、取消流与客户端连接，forward 关闭后端连接。relay 在读写间检查取消和总预算，已写字节不能撤回。未覆盖 UDP、内核 NAT、会话亲和、自动重连和并发调度。 apply_event 接收按服务过滤的有序 ADDED、MODIFIED、DELETED。仅匹配身份的删除清空池，调用方负责书签和断线重建。 Directory 按连续的本地接收序号合并同一服务至多 8 个切片，按 IPv4 和端口去重，保留仍存在的下一轮询目标。拒绝跨 UID、重号或跳号更新。序号由调用方在有序流入口分配，资源版本不作数值排序，不识别上游已乱序且被重新编号的同 UID 消息。 Binding 校验单栈 IPv4 ClusterIP 服务的身份、服务网段、地址一致性和具名 TCP 端口。创建、更新和删除只改变解析值，套接字及接口由调用方管理。 Supervisor 单所有者模式支持 64 个成员、一个默认地址、256 个连接，逐个 TCP 拨号、健康结果、首选或加权选择、备用和活动连接清理。取消和超时在阻塞调用前后检查。未覆盖自动探测、并发和跨语言互通。 Agent 在单调时钟下合并 64 项地址更新，按 3 秒稳定期和重连等待、1 秒健康周期同步两个端口。由外部传输提交隧道状态并执行取消，未覆盖实际 WebSocket 隧道和并发事件。 K3s 地址缓存支持匹配恢复、损坏重建及失败重试。单写入者和可信父目录，最多 64 项及 64 KiB。双端口从同一份 Supervisor 缓存派生，不保证断电持久性。 K3s Agent 本地双向 TCP 转发，按连接令牌检查撤销，分方向保留未写入字节和半关闭，避免拨回本地监听地址。 Agent 启动前为两个池选择相同 HTTP 或无需认证的 SOCKS5 路由，运行中不改写，地址轮换保留路由，关闭清空。拨号失败继续通过该代理尝试剩余候选。 缓存启动沿用本次选择，不从文件加载代理。 Agent 本地监听器支持 TLS 1.3 HTTPS 代理，显式 P-256 DER 根，握手后经 CONNECT 双向转发。原始 dial 不交付 HTTPS 代理套接字。实验性实现，未验证完整 PKIX、密钥更新和侧信道安全。

## Architecture

- **Public Facade**: [`rpc_balance.k`](rpc_balance.k) (`namespace rpc_balance;`) exposes stable domain types, diagnostics, and primary APIs.
- **Isolated Internals**: [`internal/`](internal/) (`balance_civil.k, balance_crypto_ecdsa.k, balance_crypto_tls.k, balance_crypto_x509.k, balance_digest_sha2.k, balance_ip.k, balance_modular.k, balance_proxy.k, balance_val.k`) encapsulates core algorithms and invariants in package-scoped namespaces for collision-free multi-package imports.
- **Zero Native/FFI Dependencies**: 100% pure K (`>=0.8.5`), offline-lockable via `k.kcl` + `k.lock`.

## Installation & Usage

Install via the K package manager (`k >= 0.8.5`) with SemVer range resolution:

```sh
k add kense-labs/k-rpc-balance --version "^0.2.2"
k lock
k audit
```

Import the root module in your K source file:

```k
import rpc_balance;
```

See [`tests/e2e.k`](tests/e2e.k) for complete runnable end-to-end examples covering normal flows, error diagnostics, and isolated replay.

## Verification & Quality Gates

| Gate | Status | Evidence |
| --- | --- | --- |
| Pure-K Purity | **PASS** (zero FFI / foreign code) | [`rpc_balance.k`](rpc_balance.k) |
| End-to-End Tests | **PASS** (**100.00%** `.k` line coverage via `clang --coverage` + `llvm-cov`) | [`tests/e2e.k`](tests/e2e.k) |
| Formal Verification | **PASS x2** (3004 bounded observations, TLC 1.7.4 `Prefix` & `Full`, `able-to-fail`, `escape-hatches: 0`) | [`verification/README.md`](verification/README.md) |
| Mutation Testing | **KILLED** (single-site source mutant caught with recorded counterexample) | [`verification/contract.json`](verification/contract.json) |
| Package & SemVer | **PASS** (`k lock`, `k audit`, `k build -O3 --lto --cpu=native`, `k publish --dry-run`, consumer install verified) | [`k.kcl`](k.kcl) · [`CHANGELOG.md`](CHANGELOG.md) |
| Performance | **PASS** (`-O3 --lto --cpu=native`, BCE-optimized pure K) | [`k.kcl`](k.kcl) |


Run all checks locally:

```sh
k task ci
```

Verification domain: 两端各三种状态、十种正常或异常输入、两种取消条件。成功后独立检查连续三次选择，失败核对版本、游标和旧地址。K TCP 回环另测批量二进制、空载荷、半关闭、超时、预先取消与迟到响应。有限模型不覆盖系统调用和并发时序。 保留 180 项，加入两种先前状态、四类事件与四种身份组合，范围扩展至 211 和 212。 新增 128 项双切片检查，覆盖地址和端口相同或不同、就绪条件、八种删除和错误输入、游标是否前进，两个范围由 211 和 212 扩展到 339 和 340。另测 800 项遍历、第九片拒绝、重建后旧 UID 删除。 新增 72 项 Service 事件检查覆盖初始状态、四类动作和九种字段组合。两组范围扩大至 411 和 412，保留所有既有用例。 新增 192 个状态表检查（含一分钟前后各一纳秒）、512 个双后端排序检查和 256 个连续配置检查。两组观测为 1371 和 1372 项。独立 TCP 回环检查连接保留、切换、释放和取消，模型不证明系统调用行为、随机性分布或任意长度事件流。 Agent 增加 300 项地址更新序列和 120 项报告、停止及重试时限检查。总范围 1791 和 1792。独立 TCP 双端口回环验证失败关闭和令牌失效。 新增 480 项缓存检查，覆盖两种协议、三种默认主机、四种 URL 组合和二十种成员输入，检查拒绝后原快照不变。两组观测扩大为 2271 和 2272。 新增 420 项缓冲长度、偏移、关闭状态和写入量组合，48 项监听地址、地址族和端口组合。未覆盖 DNS 别名回环和长时运行。 新增 96 项代理配置生命周期组合，覆盖旧配置、运行状态、开关、排除和六种地址。另测代理自指和超时释放。 配置生命周期从 96 组扩展至 144 组，覆盖已有 SOCKS5 配置及两池协议一致性。缓存命中、重建和不持久化另由端到端测试检查。 新增 72 项外层记录长度与类型检查，48 项信任根容器长度、路由保留和清空检查。模型仅使用模拟字节检查容器边界，实际证书由联测覆盖。

## Versioning & Documentation

This package follows [SemVer 2.0.0](https://semver.org/) and the [K Ecosystem Versioning Policy](https://github.com/kense-labs/kense/blob/main/ecosystem/VERSIONING.md).

- [CHANGELOG](CHANGELOG.md) · [Architecture & Design](DESIGN.md) · [API Specification](API.md) · [Acceptance Criteria](ACCEPTANCE.md)

## License

Licensed under the [MIT License](LICENSE).
