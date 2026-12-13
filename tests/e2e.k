import std;
import rpc_balance from "..";
import net;
import os;
fn pair(l: i64) -> i64, i64 {
    let a = net::connect_tcp("127.0.0.1", net::local_port(l), 1000); let b = net::accept(l, 1000);
    assert(a > 0 && b > 0 && net::set_timeout(a, 1000, 1000) && net::set_timeout(b, 1000, 1000)); return a, b;
}
fn check(fd: i64, want: const u8[:]) {
    var out = str(""); loop { let n = net::read(fd, out, 97); if n == 0 { break; } assert(n > 0 && out.len <= want.len); }
    assert(out[..] == want);
}
fn transfer(l: i64, mode: i64) {
    let a, b = pair(l); defer net::close(a); defer net::close(b);
    let c, d = pair(l); defer net::close(c); defer net::close(d);
    let stop, signal = pair(l); defer net::close(stop); defer net::close(signal);
    if mode == 1 {
        assert(net::write_all(d, "late") && net::write_all(signal, "cancel"));
        // Independent TCP streams can become readable in either order.
        assert(net::poll_read(stop, 1000) > 0 && net::poll_read(c, 1000) > 0);
        assert(rpc_balance::relay(b, c, stop, 500) == 4 && net::poll_read(a, 10) == 0); return;
    }
    if mode == 2 { assert(rpc_balance::relay(b, c, stop, 10) == 5 && net::poll_read(a, 5) == 0); return; }
    var messages = str("");
    if mode == 0 { for i in 4096 { messages.append("\0\x03a\0b\0\0"); } }
    assert(net::write_all(a, messages) && net::shutdown_write(a));
    assert(net::write_all(d, "reply\0ok") && net::shutdown_write(d));
    assert(rpc_balance::relay(b, c, stop, 1000) == 0); check(d, messages); check(a, "reply\0ok");
}
fn main() {
    assert(rpc_balance::proxy_utc(0) == 19700101000000 && rpc_balance::proxy_utc(951782400) == 20000229000000);
    let ticket = "\x04\0\0\x0e\0\0\0\x01\0\0\0\0\0\0\x01K\0\0";
    assert(rpc_balance::tickets(ticket) && rpc_balance::tickets(str(ticket, ticket)));
    for j in ticket.len { assert(!rpc_balance::tickets(ticket[..j])); }
    assert(!rpc_balance::tickets("\x04\0\0\x0e\0\0\0\x01\0\0\0\0\0\0\0K\0\0"));
    route_test();
    local_checks(false); local_checks(true);
    cache_cycle();
    agent_sync(); agent_capacity();
    supervisor(); policies(false); policies(true);
    compete(false); compete(true); standby_drain(); full_list();
    capacity();
    let l = net::listen_tcp("127.0.0.1", 0); assert(l > 0); defer net::close(l);
    for mode in 4 { transfer(l, mode); }
    let prefix = "{\"apiVersion\":\"discovery.k8s.io/v1\",\"kind\":\"EndpointSlice\",\"addressType\":\"IPv4\",\"metadata\":{\"name\":\"s\",\"namespace\":\"ns\",\"uid\":\"u\",\"resourceVersion\":\"";
    let suffix = "\",\"labels\":{\"kubernetes.io/service-name\":\"api\"}},\"ports\":[{\"name\":\"web\",\"protocol\":\"TCP\",\"port\":8080}],\"endpoints\":[";
    let ready = "{\"addresses\":[\"10.1.0.1\"],\"conditions\":{\"ready\":true}},{\"addresses\":[\"10.1.0.2\"],\"conditions\":{\"ready\":true}}";
    var p = rpc_balance::Pool { "ns", "api", "web", .. }; var peer = rpc_balance::Peer { .. };
    let data = str(prefix, "1", suffix, ready, "]}");
    assert(rpc_balance::replace_slice(p, data) == 0);
    assert(rpc_balance::choose_peer(p, false, peer) == 0 && peer.host[..] == "10.1.0.1");
    assert(rpc_balance::replace_slice(p, data) == 0 && p.cursor == 1);
    assert(rpc_balance::replace_slice(p, str(prefix, "1", suffix, "]}")) == 1 && p.cursor == 1);
    assert(rpc_balance::replace_slice(p, str(prefix, "2", suffix, ready, ",{}]}")) == 1 && p.cursor == 1);
    assert(rpc_balance::choose_peer(p, true, peer) == 4 && peer.host[..] == "10.1.0.1");
    assert(rpc_balance::choose_peer(p, false, peer) == 0 && peer.host[..] == "10.1.0.2");
    assert(rpc_balance::replace_slice(p, str(prefix, "2", suffix, "]}")) == 0 && rpc_balance::choose_peer(p, false, peer) == 3);
    var stream = rpc_balance::Pool { "ns", "api", "web", .. };
    let add = str("{\"type\":\"ADDED\",\"object\":", data, "}");
    let drop = str("{\"type\":\"DELETED\",\"object\":", data, "}");
    assert(rpc_balance::apply_event(stream, drop) == 2);
    assert(rpc_balance::apply_event(stream, add) == 0 && stream.count == 2);
    assert(rpc_balance::apply_event(stream, add) == 2 && stream.count == 2);
    assert(rpc_balance::apply_event(stream, drop) == 0 && stream.count == 0);
    assert(rpc_balance::choose_peer(stream, false, peer) == 3);
    assert(rpc_balance::apply_event(stream, add) == 0 && stream.count == 2);
    assert(rpc_balance::balance_diagnostic(4) == "cancelled"); print("E2E OK");
}
fn event_data(op: const u8[:], slot: i64, id: i64, n: i64) -> u8[>..] {
    var line = str("{\"type\":\"", op, "\",\"object\":{\"apiVersion\":\"discovery.k8s.io/v1\",\"kind\":\"EndpointSlice\",\"addressType\":\"IPv4\",\"metadata\":{\"name\":\"s", slot, "\",\"namespace\":\"ns\",\"uid\":\"u", id, "\",\"resourceVersion\":\"x\",\"labels\":{\"kubernetes.io/service-name\":\"svc\"}},\"ports\":[{\"name\":\"web\",\"protocol\":\"TCP\",\"port\":8000}],\"endpoints\":[");
    for i in n {
        if i > 0 { line.push(44); }
        line.append(str("{\"addresses\":[\"10.4.", slot, ".", i + 1, "\"],\"conditions\":{\"ready\":true}}"));
    }
    line.append("]}}"); return line;
}
fn capacity() {
    var d = rpc_balance::Directory { "ns", "svc", "web", .. };
    assert(rpc_balance::merge_event(d, 1, event_data("ADDED", 1, 1, 101)) == 1 && d.sequence == 0);
    for i in 8 { assert(rpc_balance::merge_event(d, i + 1, event_data("ADDED", i, i, 100)) == 0); }
    assert(d.count == 800 && rpc_balance::merge_event(d, 9, event_data("ADDED", 8, 8, 1)) == 2 && d.sequence == 8);
    var peer = rpc_balance::Peer { .. };
    for i in 800 {
        assert(rpc_balance::select_member(d, false, peer) == 0 && peer.host[..] == str("10.4.", i / 100, ".", i % 100 + 1));
    }
    assert(d.cursor == 0 && rpc_balance::select_member(d, true, peer) == 4 && d.cursor == 0);
    assert(rpc_balance::merge_event(d, 9, event_data("DELETED", 0, 0, 0)) == 0 && d.count == 700);
    assert(rpc_balance::merge_event(d, 10, event_data("ADDED", 0, 9, 1)) == 0 && d.count == 701);
    assert(rpc_balance::merge_event(d, 11, event_data("DELETED", 0, 0, 0)) == 2 && d.count == 701 && d.sequence == 10);
    assert(rpc_balance::select_member(d, false, peer) == 0 && peer.host[..] == "10.4.1.1");
}
fn local(l: i64) -> rpc_balance::Address {
    return rpc_balance::Address { "127.0.0.1", net::local_port(l) };
}
fn open_channel(p: rpc_balance::Supervisor&, l: i64) -> i64, i64 {
    let rc, token = rpc_balance::dial(p, 0, 1000);
    assert(rc == 0 && token > 0);
    let peer = net::accept(l, 1000);
    assert(peer > 0 && net::set_timeout(peer, 1000, 1000));
    let fd = rpc_balance::socket_for(p, token);
    assert(fd > 0 && net::write_all(fd, "k3s"));
    var msg = str("");
    while msg.len < 3 { assert(net::read(peer, msg, 3) > 0); }
    assert(msg[..] == "k3s");
    return token, peer;
}
fn supervisor() {
    var p = rpc_balance::Supervisor { .. };
    let l = net::listen_tcp("127.0.0.1", 0); assert(l > 0); defer net::close(l);
    let bad = net::listen_tcp("127.0.0.1", 0); assert(bad > 0);
    let a = local(l); let b = local(bad); net::close(bad);
    let none = rpc_balance::Address { .. };
    let members = [b, b, a];
    assert(rpc_balance::configure(p, members[..2], a));
    let stop, send = pair(l); defer net::close(stop); defer net::close(send);
    assert(net::write_all(send, "stop") && net::poll_read(stop, 1000) > 0);
    let cancelled, zero = rpc_balance::dial(p, stop, 1000);
    assert(cancelled == 4 && zero == 0 && p.servers[0].state == 3);
    let token, peer = open_channel(p, l); defer net::close(peer);
    assert(p.servers[0].state == 1 && p.servers[1].state == 2 && p.servers[2].id == 0);
    let old = p.servers[1].id;
    let broken = [rpc_balance::Address { "bad host", 443 }];
    assert(!rpc_balance::configure(p, broken, none) && p.servers[1].id == old);
    assert(rpc_balance::configure(p, members, a));
    assert(!rpc_balance::health(p, old, 2) && p.servers[1].state == 3);
    let id = p.servers[1].id;
    assert(rpc_balance::health(p, id, 2) && rpc_balance::health(p, id, 1) && p.servers[1].state == 4);
    assert(rpc_balance::health(p, id, 2) && p.servers[1].state == 7);
    assert(rpc_balance::configure(p, members[..2], a) && p.servers[1].state == 2);
    check(peer, ""); assert(rpc_balance::socket_for(p, token) < 0);
    let newer, peer2 = open_channel(p, l); defer net::close(peer2);
    assert(!rpc_balance::release(p, token) && rpc_balance::socket_for(p, newer) > 0);
    assert(rpc_balance::configure(p, members[..2], none)); check(peer2, "");
    let failed, empty = rpc_balance::dial(p, 0, 500); assert(failed == 6 && empty == 0);
    rpc_balance::shutdown(p);
    let missing, blank = rpc_balance::dial(p, 0, 1000); assert(missing == 3 && blank == 0);
}
fn policies(weighted: bool) {
    let a = net::listen_tcp("127.0.0.1", 0); let b = net::listen_tcp("127.0.0.1", 0);
    assert(a > 0 && b > 0); defer net::close(a); defer net::close(b);
    var p = rpc_balance::Supervisor { .. }; p.weighted = weighted;
    let x = local(a); let y = local(b); let members = [x, y];
    let fallback = rpc_balance::Address { .. }; assert(rpc_balance::configure(p, members, fallback));
    let first = p.servers[0].id; let second = p.servers[1].id;
    let t1, c1 = open_channel(p, a); defer net::close(c1);
    assert(rpc_balance::health(p, second, 2) && rpc_balance::health(p, second, 2));
    let t2, c2 = open_channel(p, b); defer net::close(c2);
    assert(p.servers[1].state == 7 && p.servers[1].connections == 1);
    assert((rpc_balance::socket_for(p, t1) > 0) == weighted);
    let want = if weighted { 7 } else { 6 }; assert(rpc_balance::health(p, first, 2) && p.servers[0].state == want);
    assert(rpc_balance::health(p, second, 1) && p.servers[1].state == 1);
    check(c2, ""); assert(!rpc_balance::release(p, t2));
    assert(rpc_balance::release(p, t1) == weighted); check(c1, "");
    let t3, c3 = open_channel(p, a); defer net::close(c3);
    assert(p.servers[0].state == 7 && p.servers[0].connections == 1);
    rpc_balance::shutdown(p); check(c3, ""); assert(!rpc_balance::release(p, t3));
}
// Start with two live backends, then ask first policy to break the tie.
fn compete(more: bool) {
    let a = net::listen_tcp("127.0.0.1", 0); let b = net::listen_tcp("127.0.0.1", 0);
    assert(a > 0 && b > 0); defer net::close(a); defer net::close(b);
    var p = rpc_balance::Supervisor { .. }; p.weighted = true;
    let x = local(a); let y = local(b); let members = [x, y]; let none = rpc_balance::Address { .. };
    assert(rpc_balance::configure(p, members, none));
    let first = p.servers[0].id; let second = p.servers[1].id;
    let t1, c1 = open_channel(p, a); defer net::close(c1);
    assert(rpc_balance::health(p, second, 2) && rpc_balance::health(p, second, 2));
    let t2, c2 = open_channel(p, b); defer net::close(c2);
    if more {
        let extra, c3 = open_channel(p, b); net::close(c3);
        assert(rpc_balance::socket_for(p, extra) > 0 && p.servers[1].connections == 2);
    }
    p.weighted = false;
    assert(rpc_balance::health(p, first, 2));
    assert((rpc_balance::socket_for(p, t1) < 0) == more && (rpc_balance::socket_for(p, t2) > 0) == more);
    if more { assert(p.servers[0].state == 6 && p.servers[1].state == 7); check(c1, ""); }
    else { assert(p.servers[0].state == 7 && p.servers[1].state == 6); check(c2, ""); }
    rpc_balance::shutdown(p);
    if more { check(c2, ""); } else { check(c1, ""); }
}
fn standby_drain() {
    let a = net::listen_tcp("127.0.0.1", 0); let b = net::listen_tcp("127.0.0.1", 0);
    assert(a > 0 && b > 0); defer net::close(a); defer net::close(b);
    var p = rpc_balance::Supervisor { .. }; p.weighted = true;
    let fallback = local(a); let x = local(b); let members = [x];
    assert(rpc_balance::configure(p, members[..0], fallback));
    let t1, c1 = open_channel(p, a); defer net::close(c1);
    assert(rpc_balance::configure(p, members, fallback));
    let t2, c2 = open_channel(p, b); defer net::close(c2);
    assert(rpc_balance::health(p, p.servers[1].id, 2));
    check(c1, ""); assert(!rpc_balance::release(p, t1) && rpc_balance::release(p, t2)); check(c2, "");
    rpc_balance::shutdown(p);
}
fn full_list() {
    var p = rpc_balance::Supervisor { .. };
    let fallback = rpc_balance::Address { "localhost", 6443 };
    var members: rpc_balance::Address[65] = [fallback; 65];
    for i in 65 { members[i].port = 10000 + i; }
    assert(rpc_balance::configure(p, members[..64], fallback));
    let last = p.servers[64].id;
    assert(last > 0 && !rpc_balance::configure(p, members, fallback) && p.servers[64].id == last);
    assert(rpc_balance::configure(p, members[1..], fallback));
    assert(rpc_balance::server_slot(p, members[0]) < 0 && rpc_balance::server_slot(p, members[64]) == 0);
    rpc_balance::shutdown(p);
}

fn agent_sync() {
    let s = net::listen_tcp("127.0.0.1", 0); let l = net::listen_tcp("127.0.0.1", 0);
    assert(s > 0 && l > 0); defer net::close(s); defer net::close(l);
    let sup = local(s); let api = local(l);
    var a = rpc_balance::Agent { .. };
    assert(rpc_balance::start_agent(a, sup, api.port, 0));
    var addr = rpc_balance::Address { .. };
    let token = rpc_balance::take_attempt(a, addr);
    assert(token > 0 && rpc_balance::same_address(addr, sup));
    assert(rpc_balance::report_link(a, token, true, 0));
    let unwanted = rpc_balance::Address { "::1", api.port };
    let updates = [unwanted, api, api];
    assert(rpc_balance::stage_addresses(a, updates[..1], 0));
    assert(rpc_balance::stage_addresses(a, updates[1..], 1000000000));
    assert(rpc_balance::stage_addresses(a, updates[..0], 2000000000));
    assert(rpc_balance::tick(a, 3000000000) && a.supervisor.servers[0].state == 2);
    assert(rpc_balance::tick(a, 4000000000) && a.supervisor.servers[0].state == 4 && a.api.servers[0].state == 4);
    assert(a.links[0].attempt == token && rpc_balance::take_attempt(a, addr) == 0);
    let ts, cs = open_channel(a.supervisor, s); defer net::close(cs);
    let ta, ca = open_channel(a.api, l); defer net::close(ca);
    assert(rpc_balance::tick(a, 4999999999) && a.api.servers[0].state == 4);
    assert(rpc_balance::tick(a, 5000000000) && a.api.servers[0].state == 7 && a.supervisor.servers[0].state == 7);
    assert(rpc_balance::report_link(a, token, false, 5000000001));
    assert(!rpc_balance::report_link(a, token, true, 5000000002));
    assert(rpc_balance::tick(a, 6000000000) && a.api.servers[0].state == 1 && a.supervisor.servers[0].state == 1);
    check(cs, ""); check(ca, "");
    assert(!rpc_balance::release(a.supervisor, ts) && !rpc_balance::release(a.api, ta));
    assert(rpc_balance::tick(a, 8000000000) && rpc_balance::take_attempt(a, addr) == 0);
    assert(rpc_balance::tick(a, 8000000001));
    let next = rpc_balance::take_attempt(a, addr);
    assert(next > token && rpc_balance::report_link(a, next, true, 8000000001));
    assert(rpc_balance::tick(a, 9000000000) && rpc_balance::tick(a, 10000000000));
    assert(a.api.servers[0].state == 6 && a.supervisor.servers[0].state == 6);
    assert(rpc_balance::stage_addresses(a, updates[..1], 10000000000));
    assert(rpc_balance::tick(a, 13000000000) && rpc_balance::attempt_slot(a, next) < 0);
    assert(!rpc_balance::report_link(a, next, false, 13000000000));
    let ipv6 = rpc_balance::take_attempt(a, addr);
    assert(ipv6 > next && addr.host[..] == "::1" && addr.port == sup.port);
    assert(a.api.servers[1].addr.port == api.port && a.api.servers[1].state == 3);
    rpc_balance::stop_agent(a);
    assert(!rpc_balance::report_link(a, ipv6, true, 13000000001));
    assert(rpc_balance::start_agent(a, sup, 0, 13000000001));
    assert(rpc_balance::take_attempt(a, addr) > ipv6);
    rpc_balance::stop_agent(a);
}
fn agent_capacity() {
    let fallback = rpc_balance::Address { "localhost", 6443 };
    var a = rpc_balance::Agent { .. };
    assert(rpc_balance::start_agent(a, fallback, 0, 0));
    var set: rpc_balance::Address[65] = [fallback; 65];
    for i in 65 { set[i].port = 20000 + i; }
    assert(rpc_balance::stage_addresses(a, set[..64], 0));
    assert(!rpc_balance::stage_addresses(a, set, 1000000000));
    assert(rpc_balance::tick(a, 3000000000));
    var target = rpc_balance::Address { .. };
    for i in 64 {
        let id = rpc_balance::take_attempt(a, target);
        assert(id > 0 && target.port == 20000 + i && rpc_balance::report_link(a, id, true, 3000000000));
    }
    assert(rpc_balance::take_attempt(a, target) == 0 && rpc_balance::tick(a, 4000000000));
    assert(rpc_balance::stage_addresses(a, set[1..], 4000000000));
    assert(rpc_balance::tick(a, 7000000000));
    assert(rpc_balance::take_attempt(a, target) > 0 && target.port == 20064);
    assert(rpc_balance::take_attempt(a, target) == 0);
    rpc_balance::stop_agent(a);
}
fn cache_cycle() {
    let dir = str("cache-", random_seed()); assert(make_dir(dir));
    let path = str(dir, "/lb.json"); let alias = str(dir, "/alias");
    let fallback = rpc_balance::Address { "boot.local", 6443 };
    let listen = net::listen_tcp("127.0.0.1", 0); assert(listen > 0); defer net::close(listen);
    let member = local(listen); let members = [member, member];
    var a = rpc_balance::Agent { .. };
    assert(rpc_balance::start_cached(a, fallback, 0, 0, "https", path) == 1);
    assert(rpc_balance::stage_addresses(a, members, 1));
    assert(rpc_balance::tick_cached(a, 3000000000, "https", path) == 0 && !a.dirty);
    assert(rpc_balance::tick_cached(a, 3000000001, "https", dir) == -2 && a.dirty);
    var old = str(""); assert(read_file(path, old) && find(old, "ServerAddresses\": []") >= 0);
    assert(rpc_balance::tick_cached(a, 3000000002, "https", path) == 1 && !a.dirty);
    let token, peer = open_channel(a.supervisor, listen); defer net::close(peer);
    assert(rpc_balance::tick_cached(a, 3000000003, "https", path) == 0);
    var before = str(""); assert(read_file(path, before));
    assert(before[..] == str("{\n  \"ServerURL\": \"https://boot.local:6443\",\n  \"ServerAddresses\": [\n    \"127.0.0.1:", member.port, "\"\n  ]\n}"));
    assert(rpc_balance::update_config(a.supervisor, "https", path) == 0 && rpc_balance::socket_for(a.supervisor, token) > 0);
    assert(symlink("lb.json", alias) && rpc_balance::update_config(a.supervisor, "https", alias) == -1);
    assert(!rpc_balance::save_config(a.supervisor, "https", alias) && !rpc_balance::save_config(a.supervisor, "http", dir));
    assert(delete_file(alias));
    var after = str(""); assert(read_file(path, after) && before[..] == after[..]);
    rpc_balance::stop_agent(a); check(peer, "");
    assert(rpc_balance::start_cached(a, fallback, 0, 4000000000, "https", path) == 0);
    var target = rpc_balance::Address { .. };
    assert(rpc_balance::take_attempt(a, target) > 0 && rpc_balance::same_address(target, member));
    let next, peer2 = open_channel(a.supervisor, listen); defer net::close(peer2);
    assert(next > token && !rpc_balance::release(a.supervisor, token));
    assert(write_file(path, "not-json") && rpc_balance::update_config(a.supervisor, "https", path) == 1);
    assert(rpc_balance::socket_for(a.supervisor, next) > 0);
    after.clear(); assert(read_file(path, after) && before[..] == after[..]);
    rpc_balance::stop_agent(a); check(peer2, "");
    let v6 = rpc_balance::Address { "::1", 6443 }; let set = [v6];
    var p = rpc_balance::Supervisor { .. };
    assert(rpc_balance::configure(p, set, fallback) && rpc_balance::save_config(p, "https", path));
    assert(rpc_balance::select_agent_route(a, "https://server.test", true, "", "socks5://proxy.test:1080", ""));
    assert(rpc_balance::start_cached(a, fallback, 9443, 5000000000, "https", path) == 0);
    assert(a.api.protocol[..] == "socks5" && a.supervisor.protocol[..] == "socks5" && a.api.route.port == 1080 && a.supervisor.route.host[..] == "proxy.test");
    assert(a.api.servers[1].addr.host[..] == "::1" && a.api.servers[1].addr.port == 9443 && a.supervisor.servers[1].addr.port == 6443);
    rpc_balance::stop_agent(a);
    assert(rpc_balance::select_agent_route(a, "http://server.test", true, "http://proxy.test:8080", "", ""));
    assert(rpc_balance::start_cached(a, fallback, 0, 6000000000, "http", path) == 1 && a.supervisor.servers[1].id == 0);
    assert(a.api.protocol[..] == "http" && a.supervisor.protocol[..] == "http" && a.supervisor.route.port == 8080);
    var persisted = str(""); assert(read_file(path, persisted) && find(persisted, "proxy.test") < 0);
    rpc_balance::stop_agent(a);
    assert(delete_file(path) && delete_dir(dir));
    assert(rpc_balance::start_cached(a, fallback, 0, 7000000000, "https", path) == -1 && rpc_balance::wake_at(a) == -1);
}
fn connect_local(host: const u8[:], port: i64) -> i64 {
    let fd = net::connect_tcp(host, port as i32, 1000); assert(fd > 0 && net::set_timeout(fd, 1000, 1000)); return fd;
}
fn local_checks(ipv6: bool) {
    let host = if ipv6 { "::1" } else { "127.0.0.1" };
    var f = rpc_balance::LocalProxy { .. }; var p = rpc_balance::Supervisor { .. };
    assert(rpc_balance::open_local(f, ipv6, 0, 2) == 0 && f.port > 0);
    assert(rpc_balance::open_local(f, ipv6, 0) == 1);
    let addr = rpc_balance::Address { host, f.port };
    let empty = rpc_balance::Address { .. };
    let own_addr = [addr];
    assert(rpc_balance::configure(p, own_addr, empty));
    let looped = connect_local(host, f.port); defer net::close(looped);
    assert(net::poll_read(f.listener, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 3 && f.active == 0);
    check(looped, "");
    let backend = net::listen_tcp(host, 0); assert(backend > 0); defer net::close(backend);
    let members = [rpc_balance::Address { host, net::local_port(backend) }];
    assert(rpc_balance::configure(p, members, empty));
    let idle = connect_local(host, f.port); defer net::close(idle);
    assert(net::poll_read(f.listener, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 0 && f.active == 1);
    let peer = net::accept(backend, 1000); assert(peer > 0 && net::set_timeout(peer, 1000, 1000)); defer net::close(peer);
    let old = f.sessions[0].token;
    let client = connect_local(host, f.port); defer net::close(client);
    assert(net::poll_read(f.listener, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 0 && f.active == 2);
    let remote = net::accept(backend, 1000); assert(remote > 0 && net::set_timeout(remote, 1000, 1000)); defer net::close(remote);
    let overflow = connect_local(host, f.port); defer net::close(overflow);
    assert(net::poll_read(f.listener, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 7 && f.active == 2 && f.rejected == 2);
    check(overflow, "");
    var payload = str(""); for i in 6000 { payload.append("a\0b\xff"); }
    assert(net::write_all(client, payload) && net::shutdown_write(client));
    for i in 1000 {
        assert(rpc_balance::poll_local(f, p, 0, 1000) == 0);
        if f.sessions[1].up.eof { break; }
    }
    assert(f.sessions[1].up.eof && f.active == 2); check(remote, payload);
    assert(net::write_all(remote, "late\0reply") && net::shutdown_write(remote));
    for i in 1000 {
        assert(rpc_balance::poll_local(f, p, 0, 1000) == 0);
        if f.active == 1 { break; }
    }
    assert(f.active == 1 && f.completed == 1); check(client, "late\0reply");
    assert(rpc_balance::configure(p, members[..0], empty));
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 0 && f.active == 0 && f.aborted == 1);
    check(idle, ""); check(peer, "");
    assert(rpc_balance::configure(p, members, empty));
    let again = connect_local(host, f.port); defer net::close(again);
    assert(net::poll_read(f.listener, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, 0, 1000) == 0 && f.active == 1 && f.sessions[0].token != old && !rpc_balance::release(p, old));
    let other = net::accept(backend, 1000); assert(other > 0 && net::set_timeout(other, 1000, 1000)); defer net::close(other);
    let signal, stop = pair_for(host, backend); defer net::close(signal); defer net::close(stop);
    assert(net::write_all(signal, "C") && net::poll_read(stop, 1000) > 0);
    assert(rpc_balance::poll_local(f, p, stop, 1000) == 4 && f.active == 0 && f.listener == 0);
    assert(f.accepted == 3 && f.completed == 1 && f.aborted == 2);
    check(other, ""); check(again, "");
    rpc_balance::close_local(f, p); rpc_balance::shutdown(p);
}
fn pair_for(host: const u8[:], listener: i64) -> i64, i64 {
    let client = connect_local(host, net::local_port(listener));
    let peer = net::accept(listener, 1000); assert(peer > 0); return client, peer;
}
fn route_test() {
    let listener = net::listen_tcp("127.0.0.1", 0); assert(listener > 0); defer net::close(listener);
    let port = net::local_port(listener);
    var a = rpc_balance::Agent { .. };
    let url = "https://server.test";
    assert(rpc_balance::select_agent_route(a, url, true, "", str("127.0.0.1:", port), ""));
    let fallback = rpc_balance::Address { "127.0.0.1", 9345 };
    assert(rpc_balance::start_agent(a, fallback, 6443, 0));
    let looped, empty = rpc_balance::dial(a.api, 0, 1000, port);
    assert(looped == 3 && empty == 0 && net::poll_read(listener, 0) == 0);
    let timeout, token = rpc_balance::dial(a.supervisor, 0, 50);
    assert(timeout == 5 && token == 0 && net::poll_read(listener, 1000) > 0);
    let fd = net::accept(listener, 0); assert(fd > 0 && net::set_timeout(fd, 1000, 1000)); defer net::close(fd);
    check(fd, "CONNECT 127.0.0.1:9345 HTTP/1.1\r\nHost: 127.0.0.1:9345\r\n\r\n");
    for c in a.supervisor.channels { assert(c.id == 0); }
    rpc_balance::stop_agent(a);
}
