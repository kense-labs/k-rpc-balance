namespace rpc_balance;
import std;
import net;
import os;
import .internal.balance_ip;
import .internal.balance_val;

struct Peer { host: u8[..15] = "", port: i64 = 0 }
struct Pool {
    space: u8[..63], service: u8[..63], port_name: u8[..63],
    uid:   u8[..128] = "", version: u8[..255] = "",
    peers: Peer[100] = [Peer { .. }; 100], count: i64 = 0, cursor: i64 = 0,
}
fn balance_diagnostic(code: i64) -> const u8[:] {
    if code == 0 { return "ok"; }
    if code == 1 { return "invalid endpoint data"; }
    if code == 2 { return "wrong service, slice or port"; }
    if code == 3 { return "no ready peers"; }
    if code == 4 { return "cancelled"; }
    if code == 5 { return "deadline exceeded"; }
    return "transport failure";
}
fn valid(ip: const u8[:]) -> bool {
    var bytes: u8[16] = [0; 16];
    return balance_ip::parse(ip, bytes) == 4 && bytes[0] != 0 && bytes[0] != 127 && bytes[0] < 224 && !(bytes[0] == 169 && bytes[1] == 254);
}
// Accept one ordered IPv4 slice per pool. Invalid updates leave the active
// membership and the round-robin cursor unchanged. A valid empty set clears it.
fn replace_slice(pool: Pool&, raw: const u8[:]) -> i64 {
    if pool.space.len == 0 || pool.service.len == 0 || pool.port_name.len == 0 || raw.len > 1048576 { return 1; }
    var p = balance_val::Pool { .. }; let root, err = balance_val::parse_json(p, raw);
    if root < 0 || err.len > 0 { return 1; }
    return apply_object(pool, p, root, "SNAPSHOT");
}
// One ordered, service-filtered watch. The caller restarts from a snapshot
// after disconnect and handles bookmarks and API errors separately.
fn apply_event(pool: Pool&, line: const u8[:]) -> i64 {
    if line.len > 1048576 { return 1; }
    var p = balance_val::Pool { .. }; let root, err = balance_val::parse_json(p, line);
    if root < 0 || err.len > 0 { return 1; }
    let event = balance_val::obj_get_str(p, root, "type");
    if event != "ADDED" && event != "MODIFIED" && event != "DELETED" { return 1; }
    if (event == "ADDED") != (pool.uid.len == 0) { return 2; }
    return apply_object(pool, p, balance_val::obj_get(p, root, "object"), event);
}
fn apply_object(pool: Pool&, p: const balance_val::Pool&, root: i64, event: const u8[:]) -> i64 {
    if pool.space.len == 0 || pool.service.len == 0 || pool.port_name.len == 0 { return 1; }
    if balance_val::obj_get_str(p, root, "apiVersion") != "discovery.k8s.io/v1" || balance_val::obj_get_str(p, root, "kind") != "EndpointSlice" || balance_val::obj_get_str(p, root, "addressType") != "IPv4" { return 1; }
    let m = balance_val::obj_get(p, root, "metadata"); let labels = balance_val::obj_get(p, m, "labels");
    let uid = balance_val::obj_get_str(p, m, "uid"); let rv = balance_val::obj_get_str(p, m, "resourceVersion");
    if uid.len == 0 || uid.len > 128 || rv.len == 0 || rv.len > 255 { return 1; }
    if balance_val::obj_get_str(p, m, "namespace") != pool.space[..] || balance_val::obj_get_str(p, labels, "kubernetes.io/service-name") != pool.service[..] || (pool.uid.len > 0 && pool.uid[..] != uid) { return 2; }
    if event == "DELETED" {
        pool = Pool { pool.space, pool.service, pool.port_name, .. }; return 0;
    }
    var port = 0; let rc = tcp_port(p, root, pool.port_name, port); if rc != 0 { return rc; }
    let endpoints = balance_val::obj_get(p, root, "endpoints");
    if endpoints < 0 || p.vals[endpoints].kind != balance_val::KIND_ARR || balance_val::arr_len(p, endpoints) > 100 { return 1; }
    var next = Pool { pool.space, pool.service, pool.port_name, uid, rv, .. };
    for i in balance_val::arr_len(p, endpoints) {
        let e = balance_val::arr_get(p, endpoints, i);
        let ips = balance_val::obj_get(p, e, "addresses");
        if balance_val::arr_len(p, ips) != 1 { return 1; }
        let ip = balance_val::as_str(p, balance_val::arr_get(p, ips, 0)); if !valid(ip) { return 1; }
        let flags = balance_val::obj_get(p, e, "conditions");
        let ready = balance_val::obj_get(p, flags, "ready"); let ending = balance_val::obj_get(p, flags, "terminating");
        if ready < 0 || p.vals[ready].kind != balance_val::KIND_BOOL || (ending >= 0 && p.vals[ending].kind != balance_val::KIND_BOOL) { return 1; }
        if !p.vals[ready].bval || (ending >= 0 && p.vals[ending].bval) { continue; }
        for j in next.count { if next.peers[j].host[..] == ip { return 1; } }
        next.peers[next.count] = Peer { ip, port }; next.count += 1;
    }
    if rv == pool.version[..] {
        if next.count != pool.count { return 1; }
        for i in next.count { if next.peers[i].host[..] != pool.peers[i].host[..] || next.peers[i].port != pool.peers[i].port { return 1; } }
        return 0;
    }
    pool = next; return 0;
}
fn choose_peer(pool: Pool&, cancelled: bool, out: Peer&) -> i64 {
    if cancelled { return 4; }
    if pool.count == 0 { return 3; }
    if pool.count < 0 || pool.count > 100 || pool.cursor < 0 || pool.cursor >= pool.count { return 1; }
    let peer = pool.peers[pool.cursor];
    if peer.port < 1 || peer.port > 65535 || !valid(peer.host) { return 1; }
    pool.cursor = (pool.cursor + 1) % pool.count; out = peer; return 0;
}

// Borrow both TCP streams. A positive cancellation handle must be a separate
// readable stream. Readiness on it (including EOF) cancels pending transfers.
struct Direction { offset: i64 = 0, done: bool = false }
fn step(src: i64, dst: i64, buf: u8[>..]&, state: Direction&) -> i64 {
    if state.done { return 0; }
    if state.offset < 0 || state.offset > buf.len { return -1; }
    if buf.len > 0 {
        let sent = net::write_some(dst, buf[state.offset..]);
        if sent <= 0 { return sent; }
        state.offset += sent;
        if state.offset == buf.len { buf.clear(); state.offset = 0; }
        return 1;
    }
    let n = net::read_some(src, buf, 16384);
    if n == -2 { return 0; }
    if n < 0 { return -1; }
    if n == 0 {
        if !net::shutdown_write(dst) { return -1; }
        state.done = true;
    }
    return 1;
}
fn relay(client: i64, backend: i64, cancel: i64, ms: i64) -> i64 {
    if client <= 0 || backend <= 0 || client == backend || cancel == client || cancel == backend || cancel < 0 || ms < 1 || ms > 60000 { return 1; }
    let until = clock_ns() + ms * 1000000;
    var up = Direction { .. }; var down = Direction { .. };
    var a = str(""); var b = str("");
    while !up.done || !down.done {
        if cancel > 0 && net::poll_read(cancel, 0) != 0 { return 4; }
        if clock_ns() >= until { return 5; }
        let first = step(client, backend, a, up);
        if first < 0 { return 6; }
        if cancel > 0 && net::poll_read(cancel, 0) != 0 { return 4; }
        if clock_ns() >= until { return 5; }
        let second = step(backend, client, b, down);
        if second < 0 { return 6; }
        if first == 0 && second == 0 { sleep_ms(1); }
    }
    return 0;
}
// Caller owns the accepted socket. The backend socket is always closed here.
fn forward(pool: Pool&, client: i64, cancel: i64, ms: i64) -> i64 {
    if client <= 0 || cancel < 0 || cancel == client || ms < 1 || ms > 60000 { return 1; }
    var peer = Peer { .. };
    let rc = choose_peer(pool, cancel > 0 && net::poll_read(cancel, 0) != 0, peer);
    if rc != 0 { return rc; }
    return forward_peer(peer, client, cancel, ms);
}
fn forward_peer(peer: const Peer&, client: i64, cancel: i64, ms: i64) -> i64 {
    if client <= 0 || cancel < 0 || client == cancel || ms < 1 || ms > 60000 || !valid(peer.host) || peer.port < 1 || peer.port > 65535 { return 1; }
    let start = clock_ns();
    let backend = net::connect_tcp(peer.host, peer.port as i32, ms as i32);
    if backend <= 0 { return 6; } defer net::close(backend);
    let left = ms - (clock_ns() - start) / 1000000;
    if left <= 0 { return 5; }
    return relay(client, backend, cancel, left);
}

// A directory represents one filtered watch. Sequence numbers are assigned
// at stream ingress and remain separate from opaque resource versions.
struct Shard {
    name: u8[..253] = "",
    pool: Pool      = Pool { "", "", "", .. },
}
struct Directory {
    space:  u8[..63], service: u8[..63], port_name: u8[..63],
    shards: Shard[8]  = [Shard { .. }; 8], sequence: i64 = 0,
    peers:  Peer[800] = [Peer { .. }; 800], count: i64 = 0, cursor: i64 = 0,
}
fn same_peer(a: const Peer&, b: const Peer&) -> bool {
    return a.port == b.port && a.host[..] == b.host[..];
}
fn merge_event(d: Directory&, sequence: i64, line: const u8[:]) -> i64 {
    if sequence < 1 || sequence - 1 != d.sequence || line.len > 1048576 { return 1; }
    if d.count < 0 || d.count > 800 || d.cursor < 0 || (d.count > 0 && d.cursor >= d.count) { return 1; }
    var p = balance_val::Pool { .. }; let root, err = balance_val::parse_json(p, line);
    if root < 0 || err.len != 0 { return 1; }
    let op = balance_val::obj_get_str(p, root, "type");
    if op != "ADDED" && op != "MODIFIED" && op != "DELETED" { return 1; }
    let obj = balance_val::obj_get(p, root, "object"); let meta = balance_val::obj_get(p, obj, "metadata");
    let name = balance_val::obj_get_str(p, meta, "name");
    let uid = balance_val::obj_get_str(p, meta, "uid");
    if name.len == 0 || name.len > 253 || uid.len == 0 { return 1; }
    var slot = -1; var free_slot = -1;
    for i in 8 {
        if d.shards[i].name.len == 0 { if free_slot < 0 { free_slot = i; } continue; }
        let by_name = d.shards[i].name[..] == name;
        let by_uid = d.shards[i].pool.uid[..] == uid;
        if by_name != by_uid { return 2; }
        if by_name { slot = i; }
    }
    var update = Pool { d.space, d.service, d.port_name, .. };
    if op == "ADDED" {
        if slot >= 0 || free_slot < 0 { return 2; }
        slot = free_slot;
    } else {
        if slot < 0 { return 2; }
        update = d.shards[slot].pool;
    }
    let rc = apply_object(update, p, obj, op);
    if rc != 0 { return rc; }
    // Stage the union so invalid input never changes the active directory.
    var unique: Peer[800] = [Peer { .. }; 800]; var size = 0; var cursor = 0;
    for i in 8 {
        let part = if i == slot { update } else { d.shards[i].pool };
        if part.count < 0 || part.count > 100 { return 1; }
        for j in part.count {
            let member = part.peers[j]; var duplicate = false;
            for k in size { if same_peer(unique[k], member) { duplicate = true; break; } }
            if duplicate { continue; }
            if d.count > 0 && same_peer(d.peers[d.cursor], member) { cursor = size; }
            unique[size] = member; size += 1;
        }
    }
    d.shards[slot] = if op == "DELETED" { Shard { .. } } else { Shard { name, update } };
    d.peers = unique; d.count = size; d.cursor = cursor; d.sequence = sequence; return 0;
}
fn select_member(d: Directory&, cancelled: bool, out: Peer&) -> i64 {
    if cancelled { return 4; }
    if d.count == 0 { return 3; }
    if d.count < 0 || d.count > 800 || d.cursor < 0 || d.cursor >= d.count { return 1; }
    let peer = d.peers[d.cursor];
    if peer.port < 1 || peer.port > 65535 || !valid(peer.host) { return 1; }
    out = peer; d.cursor = (d.cursor + 1) % d.count; return 0;
}
fn forward_member(d: Directory&, client: i64, cancel: i64, ms: i64) -> i64 {
    if client <= 0 || cancel < 0 || cancel == client || ms < 1 || ms > 60000 { return 1; }
    var peer = Peer { .. }; let rc = select_member(d, cancel > 0 && net::poll_read(cancel, 0) != 0, peer);
    if rc != 0 { return rc; }
    return forward_peer(peer, client, cancel, ms);
}

// Resolve one named Service port. EndpointSlice ports are already resolved
// target ports. The owner configures the virtual interface and socket lifetime.
struct Binding {
    space: u8[..63], service: u8[..63], port_name: u8[..63],
    uid:   u8[..128] = "", version: u8[..255] = "", address: u8[..15] = "", port: i64 = 0,
}
fn service_event(b: Binding&, cidr: const u8[:], line: const u8[:]) -> i64 {
    if line.len > 1048576 || b.space.len == 0 || b.service.len == 0 || b.port_name.len == 0 { return 1; }
    var p = balance_val::Pool { .. }; let root, err = balance_val::parse_json(p, line);
    if root < 0 || err.len != 0 { return 1; }
    let op = balance_val::obj_get_str(p, root, "type");
    if op != "ADDED" && op != "MODIFIED" && op != "DELETED" { return 1; }
    if (op == "ADDED") != (b.uid.len == 0) { return 2; }
    let obj = balance_val::obj_get(p, root, "object");
    if balance_val::obj_get_str(p, obj, "kind") != "Service" || balance_val::obj_get_str(p, obj, "apiVersion") != "v1" { return 1; }
    let meta = balance_val::obj_get(p, obj, "metadata");
    let uid = balance_val::obj_get_str(p, meta, "uid"); let rv = balance_val::obj_get_str(p, meta, "resourceVersion");
    if uid.len == 0 || uid.len > 128 || rv.len == 0 || rv.len > 255 { return 1; }
    if balance_val::obj_get_str(p, meta, "name") != b.service[..] || balance_val::obj_get_str(p, meta, "namespace") != b.space[..] || (b.uid.len > 0 && uid != b.uid[..]) { return 2; }
    if op == "DELETED" { b = Binding { b.space, b.service, b.port_name, .. }; return 0; }
    let spec = balance_val::obj_get(p, obj, "spec"); let address = balance_val::obj_get_str(p, spec, "clusterIP");
    if balance_val::obj_get_str(p, spec, "type") != "ClusterIP" || !valid(address) || !balance_ip::contains_ip(cidr, address) { return 1; }
    if b.uid.len > 0 && address != b.address[..] { return 2; }
    if balance_val::obj_has(p, spec, "clusterIPs") {
        let ips = balance_val::obj_get(p, spec, "clusterIPs");
        if balance_val::arr_len(p, ips) != 1 || balance_val::as_str(p, balance_val::arr_get(p, ips, 0)) != address { return 1; }
    }
    var port = 0; let rc = tcp_port(p, spec, b.port_name, port); if rc != 0 { return rc; }
    if rv == b.version[..] && port != b.port { return 2; }
    b = Binding { b.space, b.service, b.port_name, uid, rv, address, port }; return 0;
}
fn tcp_port(p: const balance_val::Pool&, root: i64, name: const u8[:], out: i64&) -> i64 {
    let ports = balance_val::obj_get(p, root, "ports"); var port = 0;
    for i in balance_val::arr_len(p, ports) {
        let entry = balance_val::arr_get(p, ports, i);
        if balance_val::obj_get_str(p, entry, "name") != name { continue; }
        if port != 0 || balance_val::obj_get_str(p, entry, "protocol") != "TCP" { return 2; }
        let number = balance_val::obj_get(p, entry, "port");
        if number < 0 || p.vals[number].kind != balance_val::KIND_INT { return 1; }
        port = p.vals[number].ival; if port < 1 || port > 65535 { return 1; }
    }
    if port == 0 { return 2; }
    out = port; return 0;
}
