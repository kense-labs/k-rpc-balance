import std;
import rpc_balance from "..";
import net;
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
