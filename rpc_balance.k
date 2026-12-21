namespace rpc_balance;
import std;
import net;
import os;
import json;
import .internal.balance_ip;
import .internal.balance_proxy;
import .internal.balance_crypto_tls;
import .internal.balance_civil;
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
    if code == 7 { return "connection capacity exhausted"; }
    return "transport failure";
}
inline fn valid(ip: const u8[:]) -> bool {
    var bytes: u8[16] = [0; 16];
    return balance_ip::parse(ip, bytes) == 4 && bytes[0] != 0 && bytes[0] != 127 && bytes[0] < 224 && !(bytes[0] == 169 && bytes[1] == 254);
}
// Accept one ordered IPv4 slice per pool. Invalid updates leave the active
// membership and the round-robin cursor unchanged. A valid empty set clears it.
inline fn replace_slice(pool: Pool&, raw: const u8[:]) -> i64 {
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
inline fn same_peer(a: const Peer&, b: const Peer&) -> bool {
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

// Local supervisor balancer. A single event loop owns the list and its sockets.
let FAILED:     i64 = 1;
let STANDBY:    i64 = 2;
let UNCHECKED:  i64 = 3;
let RECOVERING: i64 = 4;
let HEALTHY:    i64 = 5;
let PREFERRED:  i64 = 6;
let ACTIVE:     i64 = 7;

struct Address { host: u8[..253] = "", port: i64 = 0 }
struct Server {
    addr:  Address = Address { .. }, id: i64 = 0, fallback: bool = false,
    state: i64     = 0, changed: i64 = 0, connections: i64 = 0,
}
struct Channel { id: i64 = 0, server: i64 = 0, fd: i64 = 0 }
struct Supervisor {
    proxy_ca: u8[..16384]  = "",
    protocol: u8[..8]      = "",
    route:    Address      = Address { .. },
    servers:  Server[65]   = [Server { .. }; 65],
    channels: Channel[256] = [Channel { .. }; 256],
    serial:   i64          = 0, weighted: bool = false,
}
fn address_ok(a: const Address&) -> bool {
    if a.port < 1 || a.port > 65535 || a.host.len == 0 { return false; }
    var bytes: u8[16] = [0; 16];
    if balance_ip::parse(a.host, bytes) != 0 { return true; }
    var numeric = true;
    for part in split(a.host, '.') {
        if part.len == 0 || part.len > 63 || part[0] == '-' || part[part.len - 1] == '-' { return false; }
        for c in part {
            if c >= '0' && c <= '9' { continue; }
            if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '-') { return false; }
            numeric = false;
        }
    }
    return !numeric && !ends_with(a.host, ".");
}
inline fn same_address(a: const Address&, b: const Address&) -> bool {
    return a.port == b.port && a.host[..] == b.host[..];
}
fn server_slot(p: const Supervisor&, a: const Address&) -> i64 {
    for i in 65 { if p.servers[i].id > 0 && same_address(p.servers[i].addr, a) { return i; } }
    return -1;
}
fn drain(p: Supervisor&, i: i64) {
    let id = p.servers[i].id;
    if id == 0 { return; }
    for j in 256 {
        if p.channels[j].server == id {
            net::close(p.channels[j].fd);
            p.channels[j] = Channel { .. };
        }
    }
    p.servers[i].connections = 0;
}
fn shutdown(p: Supervisor&) {
    p.route = Address { .. }; p.protocol = ""; p.proxy_ca.clear();
    for i in 65 { drain(p, i); p.servers[i] = Server { .. }; }
}
fn listed(a: const Address&, members: const Address[:]) -> bool {
    for i in members.len { if same_address(a, members[i]) { return true; } }
    return false;
}
// Validate the entire snapshot before detaching a single connection.
fn configure(p: Supervisor&, members: const Address[:], fallback: const Address&) -> bool {
    let has = fallback.port != 0 || fallback.host.len != 0;
    if members.len > 64 || (has && !address_ok(fallback)) || p.serial > 9223372036854775742 { return false; }
    for i in members.len { if !address_ok(members[i]) { return false; } }
    let now = clock_ns();
    for i in 65 {
        if p.servers[i].id == 0 { continue; }
        let present = listed(p.servers[i].addr, members);
        let keep = has && same_address(p.servers[i].addr, fallback);
        p.servers[i].fallback = keep;
        if !present && !keep {
            drain(p, i); p.servers[i] = Server { .. };
        } else if present == (p.servers[i].state == STANDBY) {
            if !present { drain(p, i); }
            p.serial += 1;
            for j in 256 { if p.channels[j].server == p.servers[i].id { p.channels[j].server = p.serial; } }
            p.servers[i].id = p.serial;
            p.servers[i].state = if present { UNCHECKED } else { STANDBY };
            p.servers[i].changed = now;
        }
    }
    for n in members.len + 1 {
        var a = fallback;
        if n < members.len { a = members[n]; } else if !has { break; }
        if server_slot(p, a) >= 0 { continue; }
        for i in 65 {
            if p.servers[i].id != 0 { continue; }
            p.serial += 1;
            p.servers[i] = Server { a, p.serial, same_address(a, fallback), if n == members.len { STANDBY } else { UNCHECKED }, now, 0 };
            break;
        }
    }
    return true;
}
fn transition(state: i64, dial: bool, ok: bool, count: i64, age_ns: i64) -> i64 {
    if !ok {
        if state >= HEALTHY || (dial && (state == UNCHECKED || state == RECOVERING)) { return FAILED; }
    } else if state == FAILED || state == UNCHECKED { return RECOVERING; }
    else if state == RECOVERING && !dial { return if count > 0 { ACTIVE } else { PREFERRED }; }
    else if (state == HEALTHY || state == PREFERRED) && dial { return ACTIVE; }
    else if state == PREFERRED && age_ns > 60000000000 { return HEALTHY; }
    return state;
}
fn record_result(p: Supervisor&, i: i64, dial: bool, ok: bool) {
    record_at(p, i, dial, ok, clock_ns());
}
fn record_at(p: Supervisor&, i: i64, dial: bool, ok: bool, now: i64) {
    let old = p.servers[i].state;
    let count = p.servers[i].connections;
    var next = transition(old, dial, ok, count, now - p.servers[i].changed);
    if next == old { return; }
    if next == FAILED && old >= HEALTHY { drain(p, i); }
    if next == ACTIVE {
        for j in 65 {
            let other = p.servers[j].state;
            if i == j || other == 0 || (p.weighted && other >= RECOVERING) { continue; }
            if other == ACTIVE {
                if p.servers[j].connections > count {
                    next = PREFERRED; drain(p, i);
                } else {
                    p.servers[j].state = PREFERRED; drain(p, j);
                }
            } else if other != UNCHECKED && other != PREFERRED { drain(p, j); }
        }
    }
    p.servers[i].state = next; p.servers[i].changed = now;
}
// Unknown, failed and successful poll results use 0, 1 and 2 respectively.
fn health(p: Supervisor&, id: i64, result: i64) -> bool {
    if id <= 0 || result < 0 || result > 2 { return false; }
    for i in 65 {
        if p.servers[i].id == id {
            if result > 0 { record_result(p, i, false, result == 2); }
            return true;
        }
    }
    return false;
}
inline fn weight(state: i64) -> i64 { return if state == PREFERRED { 2 } else { 1 }; }
fn dial_order(p: const Supervisor&, order: i64[:], random: rng&) -> i64 {
    if order.len < 65 { return -1; }
    var n = 0; var total = 0; var healthy = 0;
    for i in 65 {
        let state = p.servers[i].state;
        if state == 0 { continue; }
        if state >= HEALTHY { total += weight(state); healthy += 1; }
        var j = n;
        while j > 0 {
            let k = order[j - 1];
            if p.servers[k].state > state || (p.servers[k].state == state && p.servers[k].connections >= p.servers[i].connections) { break; }
            order[j] = k; j -= 1;
        }
        order[j] = i; n += 1;
    }
    if p.weighted {
        for i in healthy {
            var ticket = rand_int(random, total);
            var j = i;
            while ticket >= weight(p.servers[order[j]].state) {
                ticket -= weight(p.servers[order[j]].state); j += 1;
            }
            let tmp = order[i]; order[i] = order[j]; order[j] = tmp;
            total -= weight(p.servers[order[i]].state);
        }
    }
    return n;
}
inline fn socket_for(p: const Supervisor&, token: i64) -> i64 {
    if token > 0 { for i in 256 { if p.channels[i].id == token { return p.channels[i].fd; } } }
    return -1;
}
fn release(p: Supervisor&, token: i64) -> bool {
    if token <= 0 { return false; }
    for j in 256 {
        if p.channels[j].id != token { continue; }
        for i in 65 {
            if p.servers[i].id == p.channels[j].server { p.servers[i].connections -= 1; break; }
        }
        net::close(p.channels[j].fd); p.channels[j] = Channel { .. };
        return true;
    }
    return false;
}
inline fn interrupted(cancel: i64, until: i64) -> i64 {
    if cancel > 0 && net::poll_read(cancel, 0) != 0 { return 4; }
    if clock_ns() >= until { return 5; }
    return 0;
}
// Attempt each candidate at most once under a shared monotonic deadline.
inline fn dial(p: Supervisor&, cancel: i64, ms: i64, local_port: i64 = 0, ipv6: bool = false) -> i64, i64 {
    if p.protocol[..] == "https" { return 1, 0; }
    var stream = Session { .. };
    return dial_stream(p, cancel, ms, local_port, ipv6, stream);
}
fn dial_stream(p: Supervisor&, cancel: i64, ms: i64, local_port: i64, ipv6: bool, stream: Session&) -> i64, i64 {
    if cancel < 0 || ms < 1 || ms > 60000 || p.serial == 9223372036854775807 { return 1, 0; }
    if p.route.port != 0 && self_address(p.route, local_port, ipv6) { return 3, 0; }
    let until = clock_ns() + ms * 1000000;
    var slot = -1;
    for j in 256 { if p.channels[j].id == 0 { slot = j; break; } }
    if slot < 0 { return 7, 0; }
    var order: i64[65] = [0; 65]; var random = rng { random_seed() };
    let n = dial_order(p, order, random);
    if n == 0 { return 3, 0; }
    var attempted = false;
    for k in n {
        let before = interrupted(cancel, until); if before != 0 { return before, 0; }
        let i = order[k];
        if self_address(p.servers[i].addr, local_port, ipv6) { continue; }
        attempted = true;
        let left = (until - clock_ns() + 999999) / 1000000;
        if left <= 0 { return 5, 0; }
        let fd = proxy_connect(p, p.servers[i].addr, left, until, stream);
        let after = interrupted(cancel, until);
        if after != 0 { if fd > 0 { net::close(fd); } return after, 0; }
        if fd <= 0 { record_result(p, i, true, false); continue; }
        p.serial += 1;
        p.channels[slot] = Channel { p.serial, p.servers[i].id, fd };
        p.servers[i].connections += 1;
        record_result(p, i, true, true);
        if p.channels[slot].id != 0 { return 0, p.serial; }
    }
    return if attempted { 6 } else { 3 }, 0;
}

// Agent address reconciliation. The transport owns each session and reports
// establishment and termination. All timestamps use one monotonic ns clock.
struct Link {
    addr:     Address = Address { .. }, attempt: i64 = 0, result: i64 = 0,
    retry_at: i64     = 0, connected: bool = false,
}
struct Agent {
    dirty:      bool        = false,
    supervisor: Supervisor  = Supervisor { .. }, api: Supervisor = Supervisor { .. },
    fallback:   Address     = Address { .. }, api_port: i64 = 0,
    links:      Link[64]    = [Link { .. }; 64],
    pending:    Address[64] = [Address { .. }; 64], size: i64 = 0,
    due:        i64         = 0, poll_at: i64 = 0, now: i64 = 0, serial: i64 = 0,
}
// Freeze one routing decision for both pools before starting the Agent.
fn install_route(a: Agent&, route: const balance_proxy::Route&, ca: const u8[:]) -> bool {
    if a.fallback.port != 0 { return false; }
    if route.scheme[..] == "https" {
        if ca.len < 128 || ca.len > 16384 || ca[0] != 48 { return false; }
        a.supervisor.proxy_ca = ca; a.api.proxy_ca = ca;
    } else {
        if route.scheme.len > 0 && route.scheme[..] != "http" && route.scheme[..] != "socks5" { return false; }
        a.supervisor.proxy_ca.clear(); a.api.proxy_ca.clear();
    }
    a.supervisor.route = Address { route.host, route.port }; a.api.route = a.supervisor.route;
    a.supervisor.protocol = route.scheme; a.api.protocol = route.scheme;
    return true;
}
fn select_agent_route(a: Agent&, url: const u8[:], enabled: bool, http: const u8[:], https: const u8[:], exclude: const u8[:], ca: const u8[:] = "") -> bool {
    var route = balance_proxy::Route { .. };
    return balance_proxy::select_proxy(url, enabled, http, https, exclude, route) == 0 && install_route(a, route, ca);
}
fn load_agent_route(a: Agent&, url: const u8[:], ca: const u8[:] = "") -> bool {
    var route = balance_proxy::Route { .. };
    return balance_proxy::agent_proxy(url, route) == 0 && install_route(a, route, ca);
}
inline fn valid_time(a: const Agent&, now: i64) -> bool {
    return now >= a.now && now <= 9223372033854775807;
}
fn start_agent(a: Agent&, fallback: const Address&, api_port: i64, now: i64) -> bool {
    if a.fallback.port != 0 || !valid_time(a, now) || !address_ok(fallback) || api_port < 0 || api_port > 65535 { return false; }
    if a.supervisor.serial > 9223372036854775742 || a.api.serial > 9223372036854775742 { return false; }
    if !configure(a.supervisor, a.pending[..0], fallback) { return false; }
    if api_port != 0 {
        let target = Address { fallback.host, api_port };
        if !configure(a.api, a.pending[..0], target) { return false; }
    }
    a.fallback = fallback; a.api_port = api_port; a.now = now; a.poll_at = now;
    a.links[0] = Link { fallback, .. };
    return true;
}
fn stop_agent(a: Agent&) {
    shutdown(a.supervisor); shutdown(a.api);
    for i in 64 { a.links[i] = Link { .. }; }
    a.dirty = false; a.size = 0; a.due = 0; a.fallback = Address { .. };
}
fn stage_addresses(a: Agent&, addresses: const Address[:], now: i64) -> bool {
    if a.fallback.port == 0 || !valid_time(a, now) || addresses.len > 64 { return false; }
    for i in addresses.len {
        if !address_ok(addresses[i]) || (a.api_port != 0 && addresses[i].port != a.api_port) { return false; }
    }
    a.now = now;
    if addresses.len > 0 {
        for i in addresses.len { a.pending[i] = addresses[i]; }
        a.size = addresses.len; a.due = now + 3000000000;
    }
    return true;
}
fn reconcile_agent(a: Agent&, now: i64) -> bool {
    if a.size == 0 || !valid_time(a, now) || now < a.due { return false; }
    if a.supervisor.serial > 9223372036854775742 || a.api.serial > 9223372036854775742 { return false; }
    var targets: Address[64] = [Address { .. }; 64];
    var n = 0;
    for i in a.size {
        var target = a.pending[i];
        if a.api_port != 0 { target.port = a.fallback.port; }
        if !listed(target, targets[..n]) { targets[n] = target; n += 1; }
    }
    if !configure(a.supervisor, targets[..n], a.fallback) { return false; }
    if a.api_port != 0 {
        let fallback = Address { a.fallback.host, a.api_port };
        if !configure(a.api, a.pending[..a.size], fallback) { return false; }
    }
    var links: Link[64] = [Link { .. }; 64];
    for i in n {
        links[i] = Link { targets[i], .. };
        for j in 64 {
            if same_address(a.links[j].addr, targets[i]) { links[i] = a.links[j]; break; }
        }
    }
    a.dirty = true; a.links = links; a.size = 0; a.due = 0;
    return true;
}
// Apply settled endpoints before consuming reports, even if both timers fire.
fn tick(a: Agent&, now: i64) -> bool {
    if a.fallback.port == 0 || !valid_time(a, now) { return false; }
    if a.size > 0 && now >= a.due && !reconcile_agent(a, now) { return false; }
    a.now = now;
    if now < a.poll_at { return true; }
    a.poll_at = now + 1000000000;
    for i in 64 {
        let result = a.links[i].result;
        if result == 0 { continue; }
        let j = server_slot(a.supervisor, a.links[i].addr);
        if j >= 0 { record_at(a.supervisor, j, false, result == 2, now); }
        if a.api_port != 0 {
            let target = Address { a.links[i].addr.host, a.api_port };
            let k = server_slot(a.api, target);
            if k >= 0 { record_at(a.api, k, false, result == 2, now); }
        }
    }
    return true;
}
// Returns zero if no attempt is due. The driver cancels attempts that are
// absent after reconciliation. The attempt sequence survives stop/start.
fn take_attempt(a: Agent&, target: Address&) -> i64 {
    if a.serial == 9223372036854775807 { return 0; }
    for i in 64 {
        if a.links[i].addr.port != 0 && a.links[i].attempt == 0 && a.links[i].retry_at <= a.now {
            a.serial += 1; a.links[i].attempt = a.serial;
            target = a.links[i].addr;
            return a.serial;
        }
    }
    return 0;
}
inline fn attempt_slot(a: const Agent&, token: i64) -> i64 {
    if token > 0 { for i in 64 { if a.links[i].attempt == token { return i; } } }
    return -1;
}
fn report_link(a: Agent&, token: i64, connected: bool, now: i64) -> bool {
    let i = attempt_slot(a, token);
    if i < 0 || !valid_time(a, now) || (connected && a.links[i].connected) { return false; }
    a.now = now;
    a.links[i].connected = connected;
    a.links[i].result = if connected { 2 } else { 1 };
    if !connected {
        a.links[i].attempt = 0; a.links[i].retry_at = now + 3000000000;
    }
    return true;
}
// Earliest timer for a single-owner driver. -1 means stopped.
fn wake_at(a: const Agent&) -> i64 {
    if a.fallback.port == 0 { return -1; }
    var next = a.poll_at;
    if a.size > 0 && a.due < next { next = a.due; }
    for i in 64 {
        if a.serial < 9223372036854775807 && a.links[i].addr.port > 0 && a.links[i].attempt == 0 && a.links[i].retry_at < next {
            next = a.links[i].retry_at;
        }
    }
    return if next < a.now { a.now } else { next };
}

// K3s lbConfig stores addresses only. Never persist live sockets, health,
// retry tokens or the current order of outstanding connection attempts.
struct Snapshot {
    members: Address[64] = [Address { .. }; 64], count: i64 = 0,
}
fn parse_address(s: const u8[:], out: Address&) -> bool {
    if s.len < 3 || s.len > 261 { return false; }
    let bracket = s[0] == '[';
    let start = if bracket { 1 } else { 0 };
    let sep = if bracket { find(s, "]:") } else { find(s, ":") };
    if sep <= start || sep - start > 253 { return false; }
    let host = s[start..sep];
    if contains(host, ':') != bracket { return false; }
    let digits = s[sep + 1 + start..];
    if digits.len == 0 || digits.len > 5 || digits[0] == '0' { return false; }
    var port = 0;
    for c in digits { if c < '0' || c > '9' { return false; } port = port * 10 + c - 48; }
    let a = Address { host, port };
    if !address_ok(a) { return false; }
    out = a; return true;
}
inline fn authority(a: const Address&) -> u8[>..] {
    if a.port == 0 { return str(""); }
    if contains(a.host, ':') { return str("[", a.host, "]:", a.port); }
    return str(a.host, ":", a.port);
}
inline fn default_address(p: const Supervisor&) -> Address {
    for i in 65 { if p.servers[i].fallback { return p.servers[i].addr; } }
    return Address { .. };
}
fn config_bytes(p: const Supervisor&, scheme: const u8[:], out: u8[>..]&) -> bool {
    if scheme != "https" && scheme != "http" { return false; }
    let fallback = default_address(p);
    if fallback.port != 0 && !address_ok(fallback) { return false; }
    var buf = str("{\n  \"ServerURL\": \"", scheme, "://", authority(fallback), "\",\n  \"ServerAddresses\": [");
    var n = 0;
    for i in 65 {
        if p.servers[i].id == 0 || p.servers[i].state == STANDBY { continue; }
        if n >= 64 || !address_ok(p.servers[i].addr) { return false; }
        if n > 0 { buf.push(','); }
        buf.append(str("\n    \"", authority(p.servers[i].addr), "\"")); n += 1;
    }
    if n > 0 { buf.append("\n  "); }
    buf.append("]\n}"); out.append(buf); return true;
}
// Stage the entire list before changing the caller's snapshot.
fn decode_config(raw: const u8[:], scheme: const u8[:], fallback: const Address&, out: Snapshot&) -> bool {
    if raw.len > 65536 || (scheme != "https" && scheme != "http") { return false; }
    if (fallback.port != 0 || fallback.host.len != 0) && !address_ok(fallback) { return false; }
    var doc: json::Node[>..] = []; var scratch = str("");
    let root, err = json::parse(raw, doc, scratch);
    if err.len != 0 { return false; }
    guard root else { return false; }
    match root.val { Obj obj => { if obj.count != 2 { return false; } }, _ => { return false; }, }
    let url, ok = json::as_string(json::member(root, "ServerURL"));
    let expected = str(scheme, "://", authority(fallback));
    if !ok || url != expected[..] { return false; }
    let entries = json::member(root, "ServerAddresses"); guard entries else { return false; }
    match entries.val { Arr arr => { if arr.count > 64 { return false; } }, _ => { return false; }, }
    var next = Snapshot { .. };
    var item = entries.first;
    while item {
        let s, valid = json::as_string(item); var a = Address { .. };
        if !valid || !parse_address(s, a) { return false; }
        if !listed(a, next.members[..next.count]) { next.members[next.count] = a; next.count += 1; }
        item .= item.next;
    }
    out = next; return true;
}
inline fn cache_path(path: const u8[:]) -> bool {
    if path.len == 0 || contains(path, 0) { return false; }
    let kind = stat_kind(path, false); return kind == 0 || kind == 1;
}
fn save_config(p: const Supervisor&, scheme: const u8[:], path: const u8[:]) -> bool {
    var data = str("");
    return cache_path(path) && config_bytes(p, scheme, data) && write_file_atomic(path, data);
}
// 0 matching cache, 1 missing or unusable, -1 I/O or invalid target.
fn load_config(path: const u8[:], scheme: const u8[:], fallback: const Address&, out: Snapshot&) -> i64 {
    if !cache_path(path) { return -1; }
    if stat_kind(path, false) == 0 { return 1; }
    var data = str(""); var failed = false;
    let opened = with_read_file(path) {
        while data.len <= 65536 {
            let n = it(data, 65537 - data.len);
            if n < 0 { failed = true; break; }
            if n == 0 { break; }
        }
    };
    if !opened || failed { return -1; }
    return if decode_config(data, scheme, fallback, out) { 0 } else { 1 };
}
// 0 restored, 1 rewrote a missing/mismatched cache, -1 no change on error.
fn update_config(p: Supervisor&, scheme: const u8[:], path: const u8[:]) -> i64 {
    let fallback = default_address(p); var next = Snapshot { .. };
    let rc = load_config(path, scheme, fallback, next);
    if rc < 0 { return -1; }
    if rc == 1 { return if save_config(p, scheme, path) { 1 } else { -1 }; }
    return if configure(p, next.members[..next.count], fallback) { 0 } else { -1 };
}

// Boot from the Supervisor file. In split mode, derive the API pool from
// the same hosts so stale independent caches cannot disagree at startup.
fn start_cached(a: Agent&, fallback: const Address&, api_port: i64, now: i64, scheme: const u8[:], path: const u8[:]) -> i64 {
    if a.fallback.port != 0 || (scheme != "https" && scheme != "http") { return -1; }
    var saved = Snapshot { .. };
    var rc = load_config(path, scheme, fallback, saved);
    if rc < 0 { return -1; }
    if api_port != 0 {
        for i in saved.count {
            if saved.members[i].port != fallback.port { rc = 1; break; }
            saved.members[i].port = api_port;
        }
    }
    var fresh = Agent { .. };
    fresh.now = a.now; fresh.serial = a.serial;
    fresh.supervisor.serial = a.supervisor.serial; fresh.api.serial = a.api.serial;
    fresh.supervisor.weighted = a.supervisor.weighted; fresh.api.weighted = a.api.weighted;
    fresh.supervisor.route = a.supervisor.route; fresh.api.route = a.api.route;
    fresh.supervisor.proxy_ca = a.supervisor.proxy_ca; fresh.api.proxy_ca = a.api.proxy_ca;
    fresh.supervisor.protocol = a.supervisor.protocol; fresh.api.protocol = a.api.protocol;
    if !start_agent(fresh, fallback, api_port, now) { return -1; }
    if rc == 1 {
        if !save_config(fresh.supervisor, scheme, path) { return -1; }
    } else if saved.count > 0 {
        if !stage_addresses(fresh, saved.members[..saved.count], now) { return -1; }
        fresh.due = now;
        if !reconcile_agent(fresh, now) { return -1; }
    }
    fresh.dirty = false; a = fresh; return rc;
}

// Match K3s live updates even on a failed checkpoint. Retry only the newest
// applied membership on the next call; never publish an unsettled candidate.
fn tick_cached(a: Agent&, now: i64, scheme: const u8[:], path: const u8[:]) -> i64 {
    if (scheme != "http" && scheme != "https") || !tick(a, now) { return -1; }
    if !a.dirty { return 0; }
    if !save_config(a.supervisor, scheme, path) { return -2; }
    a.dirty = false; return 1;
}

// A loopback listener belongs to one supervisor. Re-check the channel token on
// every pass because membership and health updates can revoke its descriptor.
struct Pipe { bytes: u8[..16406] = "", offset: i64 = 0, eof: bool = false }
struct Session { inbox: u8[..16645] = "", tls: balance_crypto_tls::Channel = balance_crypto_tls::Channel { .. }, client: i64 = 0, token: i64 = 0, up: Pipe = Pipe { .. }, down: Pipe = Pipe { .. } }
struct LocalProxy {
    ipv6:     bool = false,
    listener: i64  = 0, port: i64 = 0, capacity: i64 = 0, active: i64 = 0,
    accepted: i64  = 0, rejected: i64 = 0, completed: i64 = 0, aborted: i64 = 0, errors: i64 = 0,
    sessions: Session[>..],
}
fn self_address(addr: const Address&, port: i64, ipv6: bool) -> bool {
    if port <= 0 || port != addr.port { return false; }
    var name = str(""); for c in addr.host { name.push(if c >= 65 && c <= 90 { c + 32 } else { c }); }
    if name == "localhost" { return true; }
    var ip: u8[16] = [0; 16]; let size = balance_ip::parse(addr.host, ip);
    if size == 4 { return !ipv6 && ip[1] == 0 && ip[2] == 0 && ((ip[0] == 127 && ip[3] == 1) || (ip[0] == 0 && ip[3] == 0)); }
    if size != 16 { return false; }
    for i in 10 { if ip[i] != 0 { return false; } }
    if ip[10] == 255 && ip[11] == 255 { return !ipv6 && ip[12] == 127 && ip[13] == 0 && ip[14] == 0 && ip[15] == 1; }
    for i in 10..15 { if ip[i] != 0 { return false; } }
    return ipv6 && ip[15] <= 1;
}
fn open_local(f: LocalProxy&, ipv6: bool, port: i64, capacity: i64 = 256) -> i64 {
    if f.listener != 0 || f.active != 0 || port < 0 || port > 65535 || capacity < 1 || capacity > 256 { return 1; }
    let listener = net::listen_tcp(if ipv6 { "::1" } else { "127.0.0.1" }, port as i32);
    if listener <= 0 { return 6; }
    let bound = net::local_port(listener);
    if bound <= 0 { net::close(listener); return 6; }
    f.ipv6 = ipv6; f.listener = listener; f.port = bound; f.capacity = capacity; f.sessions.clear();
    f.accepted = 0; f.rejected = 0; f.completed = 0; f.aborted = 0; f.errors = 0;
    return 0;
}
// Commit only the bytes actually written. A blocked write keeps its suffix.
inline fn consume(pipe: Pipe&, written: i64) -> bool {
    if pipe.eof || pipe.offset < 0 || pipe.offset >= pipe.bytes.len || written < 0 || written > pipe.bytes.len - pipe.offset { return false; }
    pipe.offset += written;
    if pipe.offset == pipe.bytes.len { pipe.bytes.clear(); pipe.offset = 0; }
    return true;
}
fn pump(src: i64, dst: i64, pipe: Pipe&, reverse_done: bool) -> i64 {
    if pipe.eof { return 0; }
    if pipe.bytes.len > 0 {
        if pipe.offset < 0 || pipe.offset >= pipe.bytes.len { return -1; }
        let n = net::write_some(dst, pipe.bytes[pipe.offset..]);
        if !consume(pipe, n) { return -1; }
        return if n > 0 { 1 } else { 0 };
    }
    var data = str("");
    let n = net::read_some(src, data, 16384);
    if n == -2 { return 0; }
    if n < 0 { return -1; }
    if n == 0 {
        if !reverse_done && !net::shutdown_write(dst) { return -1; }
        pipe.eof = true;
    } else { pipe.bytes.append(data); }
    return 1;
}
fn finish_session(f: LocalProxy&, p: Supervisor&, slot: i64, success: bool) {
    if slot < 0 || slot >= f.sessions.len || f.sessions[slot].client <= 0 { return; }
    net::close(f.sessions[slot].client);
    let _ = release(p, f.sessions[slot].token);
    f.sessions[slot] = Session { .. }; f.active -= 1;
    if success { f.completed += 1; } else { f.aborted += 1; }
}
fn close_local(f: LocalProxy&, p: Supervisor&) {
    if f.listener > 0 { net::close(f.listener); }
    for i in f.sessions.len { finish_session(f, p, i, false); }
    f.listener = 0; f.port = 0; f.capacity = 0; f.sessions.clear();
}
fn service_session(s: Session&, p: const Supervisor&) -> i64 {
    let backend = socket_for(p, s.token);
    if backend <= 0 { return -2; }
    if p.protocol[..] == "https" { return service_https(s, backend); }
    let a = pump(s.client, backend, s.up, s.down.eof);
    if a < 0 { return -1; }
    let b = pump(backend, s.client, s.down, s.up.eof);
    if b < 0 { return -1; }
    if s.up.eof && s.down.eof { return 2; }
    return if a + b > 0 { 1 } else { 0 };
}
// One cooperative scheduling pass. Existing connections are serviced before
// admitting at most one new client. The timeout applies only to dialing.
fn poll_local(f: LocalProxy&, p: Supervisor&, cancel: i64, dial_ms: i64) -> i64 {
    if f.listener <= 0 || cancel < 0 || cancel == f.listener || dial_ms < 1 || dial_ms > 60000 { return 1; }
    if cancel > 0 && net::poll_read(cancel, 0) != 0 { close_local(f, p); return 4; }
    var busy = false;
    for i in f.sessions.len {
        if f.sessions[i].client == 0 { continue; }
        let rc = service_session(f.sessions[i], p);
        if rc == -1 { f.errors += 1; }
        if rc != 0 { busy = true; }
        if rc < 0 || rc == 2 { finish_session(f, p, i, rc == 2); }
    }
    let client = net::accept(f.listener, 0);
    if client < 0 { return 6; }
    if client == 0 { if !busy { sleep_ms(1); } return 0; }
    if f.active >= f.capacity { net::close(client); f.rejected += 1; return 7; }
    var s = Session { .. };
    let code, token = dial_stream(p, cancel, dial_ms, f.port, f.ipv6, s);
    if code != 0 {
        net::close(client); f.rejected += 1;
        if code == 4 { close_local(f, p); }
        return code;
    }
    var slot = f.sessions.len;
    for i in f.sessions.len { if f.sessions[i].client == 0 { slot = i; break; } }
    s.client = client; s.token = token;
    if slot == f.sessions.len { f.sessions.push(s); } else { f.sessions[slot] = s; }
    f.active += 1; f.accepted += 1; return 0;
}

inline fn proxy_utc(seconds: i64) -> i64 {
    var date = balance_civil::Date { .. };
    if seconds < 0 || balance_civil::from_unix(seconds, date) != 0 { return 0; }
    return (date.year * 10000 + date.month * 100 + date.day) * 1000000 + seconds / 3600 % 24 * 10000 + seconds / 60 % 60 * 100 + seconds % 60;
}

// Only accept complete NewSessionTicket messages. No resumption state is stored.
fn tickets(data: const u8[:]) -> bool {
    var i = 0;
    while i < data.len {
        if data.len - i < 4 || data[i] != 4 { return false; }
        let n = balance_crypto_tls::big(data, i + 1, 3);
        if n < 14 || n > data.len - i - 4 { return false; }
        let end = i + n + 4;
        let at = i + 13 + data[i + 12];
        if at + 4 > end { return false; }
        let length = balance_crypto_tls::big(data, at, 2);
        let ext = at + 2 + length;
        if length == 0 || ext + 2 > end || balance_crypto_tls::big(data, ext, 2) != end - ext - 2 { return false; }
        i = end;
    }
    return i > 0;
}
fn proxy_record(s: Session&, wire: const u8[:], out: u8[>..]&) -> i64 {
    if balance_crypto_tls::decrypt(s.tls.rx, wire, 23, out) { return 1; }
    var control = str("");
    if balance_crypto_tls::decrypt(s.tls.rx, wire, 21, control) && control == "\x01\x00" { return 2; }
    if balance_crypto_tls::decrypt(s.tls.rx, wire, 22, control) && tickets(control) { return 0; }
    return -1;
}
fn proxy_handshake(fd: i64, p: const Supervisor&, target: const Address&, until: i64, s: Session&) -> bool {
    let now = proxy_utc(time_ns() / 1000000000);
    if now == 0 || !balance_crypto_tls::negotiate(fd, p.route.host, p.proxy_ca, now, "", "", s.tls, false, until) { return false; }
    let req = balance_proxy::connect_request(authority(target));
    var wire = str("");
    if req.len == 0 || !balance_crypto_tls::protect(s.tls.tx, 23, req, wire) || !balance_proxy::send_until(fd, wire, until) { return false; }
    var head = str("");
    while head.len < 16384 {
        if !balance_crypto_tls::receive_before(fd, wire, until) { return false; }
        let rc = proxy_record(s, wire, head);
        if rc < 0 || rc == 2 { return false; }
        let pos = find(head, "\r\n\r\n");
        if pos >= 0 {
            if !balance_proxy::connect_ok(head[..pos + 4]) || clock_ns() >= until { return false; }
            s.down.bytes = head[pos + 4..]; return true;
        }
    }
    return false;
}
fn proxy_connect(p: const Supervisor&, target: const Address&, left: i64, until: i64, s: Session&) -> i64 {
    if p.protocol[..] == "https" {
        let fd = net::connect_tcp(p.route.host, p.route.port as i32, left as i32);
        if fd <= 0 { return -1; }
        if !proxy_handshake(fd, p, target, until, s) {
            balance_crypto_tls::reset(s.tls); net::close(fd); return -1;
        }
        return fd;
    }
    var via = balance_proxy::Route { .. };
    if p.route.port != 0 { via.host = p.route.host; via.port = p.route.port; via.scheme = p.protocol; }
    return balance_proxy::dial_supervisor(via, authority(target), left);
}

fn flush_pipe(fd: i64, pipe: Pipe&) -> i64 {
    let n = net::write_some(fd, pipe.bytes[pipe.offset..]);
    if !consume(pipe, n) { return -1; }
    return if n > 0 { 1 } else { 0 };
}
fn proxy_up(s: Session&, fd: i64) -> i64 {
    if s.up.eof { return 0; }
    if s.up.bytes.len > 0 { return flush_pipe(fd, s.up); }
    if !s.tls.tx.live {
        s.up.eof = true;
        return 1;
    }
    var data = str("");
    let n = net::read_some(s.client, data, 16384);
    if n == -2 { return 0; }
    if n < 0 { return -1; }
    var wire = str("");
    if n == 0 {
        if !balance_crypto_tls::protect(s.tls.tx, 21, "\x01\x00", wire) { return -1; }
        balance_crypto_tls::close(s.tls.tx);
    } else if !balance_crypto_tls::protect(s.tls.tx, 23, data, wire) { return -1; }
    s.up.bytes = wire; return 1;
}
inline fn proxy_size(header: const u8[:]) -> i64 {
    if header.len < 5 { return 5; }
    let size = balance_crypto_tls::big(header, 3, 2);
    if balance_crypto_tls::big(header, 0, 3) != 0x170303 || size < 17 || size > 16640 { return -1; }
    return size + 5;
}
fn proxy_down(s: Session&, fd: i64) -> i64 {
    if s.down.eof { return 0; }
    if s.down.bytes.len > 0 { return flush_pipe(s.client, s.down); }
    let size = proxy_size(s.inbox);
    if size <= s.inbox.len { return -1; }
    var data = str("");
    let n = net::read_some(fd, data, size - s.inbox.len);
    if n == -2 { return 0; }
    if n <= 0 { return -1; }
    s.inbox.append(data);
    if s.inbox.len < size || size == 5 { return 1; }
    var plain = str("");
    let rc = proxy_record(s, s.inbox, plain);
    s.inbox.clear();
    if rc < 0 { return -1; }
    if rc == 2 {
        if !net::shutdown_write(s.client) { return -1; }
        s.down.eof = true;
    } else if rc == 1 { s.down.bytes = plain; }
    return 1;
}
fn service_https(s: Session&, backend: i64) -> i64 {
    let up = proxy_up(s, backend);
    if up < 0 { return -1; }
    let down = proxy_down(s, backend);
    if down < 0 { return -1; }
    if s.up.eof && s.down.eof { return 2; }
    return if up + down > 0 { 1 } else { 0 };
}
