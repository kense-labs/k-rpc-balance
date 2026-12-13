import std;
import rpc_balance from "..";
fn law(index: i64, expected: bool, actual: bool, post: bool) {
    print(index, " ", if expected { 1 } else { 0 }, " ", if actual { 1 } else { 0 }, " ", if post { 1 } else { 0 });
}
fn main() {
    let flags = ["\"ready\":true", "\"ready\":false", "\"ready\":true,\"terminating\":true"];
    var index = 0;
    for left in 3 { for right in 3 { for fault in 10 { for stop in 2 {
        let space = if fault == 1 { "alien" } else { "ns" };
        let id = if fault == 2 { "other" } else { "id" };
        let service = if fault == 3 { "other" } else { "svc" };
        let port = if fault == 4 { 0 } else { 80 };
        let ip = if fault == 5 { "127.0.0.1" } else if fault == 6 { "10.0.0.256" } else { "10.0.0.2" };
        let protocol = if fault == 7 { "UDP" } else { "TCP" };
        let rv = if fault == 8 { "" } else { "new" };
        let state = if fault == 9 { "\"ready\":\"true\"" } else { flags[right] };
        let data = str("{\"apiVersion\":\"discovery.k8s.io/v1\",\"kind\":\"EndpointSlice\",\"addressType\":\"IPv4\",\"metadata\":{\"name\":\"unit\",\"namespace\":\"", space, "\",\"uid\":\"", id, "\",\"resourceVersion\":\"", rv, "\",\"labels\":{\"kubernetes.io/service-name\":\"", service, "\"}},\"ports\":[{\"name\":\"http\",\"protocol\":\"", protocol, "\",\"port\":", port, "}],\"endpoints\":[{\"addresses\":[\"10.0.0.1\"],\"conditions\":{", flags[left], "}},{\"addresses\":[\"", ip, "\"],\"conditions\":{", state, "}}]}");
        var pool = rpc_balance::Pool { "ns", "svc", "http", "id", "old", .. };
        pool.count = 2; pool.cursor = 1; pool.peers[1] = rpc_balance::Peer { "10.0.0.5", 8080 };
        let rc = rpc_balance::replace_slice(pool, data);
        var post = pool.uid[..] == "id";
        if fault != 0 {
            post = post && pool.version[..] == "old" && pool.count == 2 && pool.cursor == 1 && pool.peers[1].host[..] == "10.0.0.5" && pool.peers[1].port == 8080;
        } else {
            let count = (if left == 0 { 1 } else { 0 }) + (if right == 0 { 1 } else { 0 });
            post = post && pool.version[..] == "new" && pool.count == count && pool.cursor == 0;
            var peer = rpc_balance::Peer { "keep", 1 };
            for turn in 3 {
                let result = rpc_balance::choose_peer(pool, stop == 1, peer);
                if stop == 1 || count == 0 {
                    post = post && result == (if stop == 1 { 4 } else { 3 }) && pool.cursor == 0 && peer.host[..] == "keep" && peer.port == 1;
                } else {
                    let first = left == 0 && (right != 0 || turn != 1);
                    post = post && result == 0 && peer.host[..] == (if first { "10.0.0.1" } else { "10.0.0.2" }) && peer.port == 80 && pool.cursor == (turn + 1) % count;
                }
            }
        }
        law(index, fault == 0, rc == 0, post); index += 1;
    } } } }

    let ops = ["ADDED", "MODIFIED", "DELETED", "INVALID"];
    for prior in 2 { for op in 4 { for kind in 4 {
        var state = rpc_balance::Pool { "ns", "svc", "http", .. };
        if prior == 1 { state.uid = "id"; state.version = "old"; state.count = 1; state.peers[0] = rpc_balance::Peer { "10.0.0.4", 80 }; }
        let line = str("{\"type\":\"", ops[op], "\",\"object\":{\"apiVersion\":\"discovery.k8s.io/v1\",\"kind\":\"EndpointSlice\",\"addressType\":\"IPv4\",\"metadata\":{\"namespace\":\"", if kind == 2 { "bad" } else { "ns" }, "\",\"uid\":\"", if kind == 1 { "alt" } else { "id" }, "\",\"resourceVersion\":\"new\",\"labels\":{\"kubernetes.io/service-name\":\"", if kind == 3 { "bad" } else { "svc" }, "\"}},\"ports\":[{\"name\":\"http\",\"protocol\":\"TCP\",\"port\":80}],\"endpoints\":[]}}");
        let ok = rpc_balance::apply_event(state, line) == 0;
        let want = (prior == 0 && op == 0 && kind < 2) || (prior == 1 && (op == 1 || op == 2) && kind == 0);
        let expected = if want { 0 } else { prior };
        let uid = if want { if op == 2 { "" } else if kind == 1 { "alt" } else { "id" } } else if prior == 1 { "id" } else { "" };
        let version = if want { if op == 2 { "" } else { "new" } } else if prior == 1 { "old" } else { "" };
        law(index, want, ok, state.count == expected && state.uid[..] == uid && state.version[..] == version && state.service[..] == "svc" && (expected == 0 || state.peers[0].host[..] == "10.0.0.4")); index += 1;
    } } }
    for ip in 2 { for port in 2 { for ready in 2 { for mode in 8 { for advance in 2 {
        var dir = rpc_balance::Directory { "ns", "svc", "http", .. };
        let a = record("ADDED", "a", "u", 1, 80, true);
        let b = record("ADDED", "b", "v", 1 + ip, 80 + port, ready == 1);
        let first = rpc_balance::merge_event(dir, 1, a);
        let second = rpc_balance::merge_event(dir, 2, b);
        let distinct = ready == 1 && (ip != 0 || port != 0);
        var peer = rpc_balance::Peer { .. };
        var post = first == 0 && second == 0 && dir.count == (if distinct { 2 } else { 1 });
        if advance == 1 { post = post && rpc_balance::select_member(dir, false, peer) == 0 && peer.host[..] == "10.0.0.1" && peer.port == 80; }
        let line = record(if mode == 5 { "ADDED" } else { "DELETED" }, if mode == 4 { "b" } else { "a" }, if mode == 3 { "bad" } else if mode == 6 { "v" } else { "u" }, 1, 80, true);
        let seq = if mode == 1 { 2 } else if mode == 2 { 4 } else { 3 };
        let rc = rpc_balance::merge_event(dir, seq, if mode == 7 { "{}" } else { line });
        let valid = mode == 0;
        let expected = if valid { ready } else if distinct { 2 } else { 1 };
        post = post && dir.count == expected && dir.sequence == (if valid { 3 } else { 2 }) && dir.shards[1].pool.uid[..] == "v" && dir.shards[0].name[..] == (if valid { "" } else { "a" });
        for i in 3 {
            let code = rpc_balance::select_member(dir, false, peer);
            if expected == 0 { post = post && code == 3; } else {
                let use_b = valid || (distinct && (i + advance) % 2 == 1);
                post = post && code == 0 && peer.host[..] == (if use_b && ip == 1 { "10.0.0.2" } else { "10.0.0.1" }) && peer.port == (if use_b { 80 + port } else { 80 });
            }
        }
        law(index, valid, rc == 0, post); index += 1;
    } } } } }
    for prior in 2 { for op in 4 { for issue in 9 {
        binding_law(index, prior, op, issue); index += 1;
    } } }
    for state in 8 { for event in 4 { for count in 2 { for t in 3 {
        transition_law(index, state, event, count, t); index += 1;
    } } } }
    for policy in 2 { for left in 8 { for right in 8 { for seed in 4 {
        order_law(index, policy, left, right, seed); index += 1;
    } } } }
    for a in 4 { for b in 4 { for c in 4 { for d in 4 {
        membership_law(index, a, b, c, d); index += 1;
    } } } }
    for split in 2 { for first in 5 { for second in 5 { for time in 6 {
        debounce_law(index, split, first, second, time); index += 1;
    } } } }
    for split in 2 { for event in 4 { for step in 5 { for offset in 3 {
        retry_law(index, split, event, step, offset); index += 1;
    } } } }
    for scheme in 2 { for host in 3 { for change in 4 { for issue in 20 {
        cache_law(index, scheme, host, change, issue); index += 1;
    } } } }
    for length in 5 { for offset in [-1, 0, 1, 2, 3, 4] { for closed in 2 { for written in [-1, 0, 1, 2, 3, 4, 5] {
        var buf = rpc_balance::Pipe { offset: offset, eof: closed == 1, .. };
        let bytes = "ABCD";
        buf.bytes.append(bytes[..length]);
        let want = closed == 0 && offset >= 0 && offset < length && written >= 0 && offset + written <= length;
        let valid = rpc_balance::consume(buf, written);
        let done = want && offset + written == length;
        let post = buf.eof == (closed == 1) && buf.offset == (if done { 0 } else if want { offset + written } else { offset }) && buf.bytes[..] == bytes[..if done { 0 } else { length }];
        law(index, want, valid, post); index += 1;
    } } } }
    for host, which in ["127.0.0.1", "0.0.0.0", "::ffff:7f00:1", "::1", "0:0:0:0:0:0:0:1", "::", "localhost", "LOCALHOST", "127.0.0.2", "192.0.2.7", "2001:db8::1", "api.example"] {
        for family in 2 { for same in 2 {
            let target = rpc_balance::Address { host, if same == 1 { 6444 } else { 6443 } };
            let want = same == 1 && ((family == 0 && which < 3) || (family == 1 && which >= 3 && which < 6) || which == 6 || which == 7);
            law(index, want, rpc_balance::self_address(target, 6444, family == 1), !rpc_balance::self_address(target, 0, family == 1)); index += 1;
        } }
    }
    for prior in 3 { for running in 2 { for enable in 2 { for skip in 2 { for kind in 6 {
        route_law(index, prior, running, enable, skip, kind); index += 1;
    } } } } }
    let lens = [0, 16, 17, 18, 16401, 16640, 16641, 65535];
    for typ in 3 { for ver in 3 { for len in lens {
        var h = str(""); h.push((22 + typ) as u8); h.push(3); h.push((2 + ver) as u8); h.push((len >> 8) as u8); h.push((len & 255) as u8);
        let ok = typ == 1 && ver == 1 && len >= 17 && len <= 16640;
        let size = rpc_balance::proxy_size(h);
        law(index, ok, size > 0, size == (if ok { len + 5 } else { -1 })); index += 1;
    } } }
    for prior in 2 { for active in 2 { for skip in 2 { for form in 6 {
        tls_route_law(index, prior, active, skip, form); index += 1;
    } } } }
}
fn record(op: const u8[:], name: const u8[:], uid: const u8[:], ip: i64, port: i64, ready: bool) -> u8[>..] {
    return str("{\"type\":\"", op, "\",\"object\":{\"apiVersion\":\"discovery.k8s.io/v1\",\"kind\":\"EndpointSlice\",\"addressType\":\"IPv4\",\"metadata\":{\"name\":\"", name, "\",\"namespace\":\"ns\",\"uid\":\"", uid, "\",\"resourceVersion\":\"v\",\"labels\":{\"kubernetes.io/service-name\":\"svc\"}},\"ports\":[{\"name\":\"http\",\"protocol\":\"TCP\",\"port\":", port, "}],\"endpoints\":[{\"addresses\":[\"10.0.0.", ip, "\"],\"conditions\":{\"ready\":", if ready { "true" } else { "false" }, "}}]}}");
}
fn binding_law(index: i64, prior: i64, op: i64, issue: i64) {
    let actions = ["ADDED", "MODIFIED", "DELETED", "OTHER"];
    let ip = if issue == 1 { "10.44.0.1" } else if issue == 2 { "10.43.0.21" } else { "10.43.0.20" };
    let uid = if issue == 3 { "b" } else { "a" };
    let name = if issue == 4 { "other" } else { "store" };
    let port = if issue == 5 { 65536 } else { 8080 };
    let protocol = if issue == 6 { "UDP" } else { "TCP" };
    let rv = if issue == 7 { "old" } else if issue == 8 { "" } else { "new" };
    let line = str("{\"type\":\"", actions[op], "\",\"object\":{\"apiVersion\":\"v1\",\"kind\":\"Service\",\"metadata\":{\"name\":\"", name, "\",\"namespace\":\"default\",\"uid\":\"", uid, "\",\"resourceVersion\":\"", rv, "\"},\"spec\":{\"type\":\"ClusterIP\",\"clusterIP\":\"", ip, "\",\"ports\":[{\"name\":\"http\",\"protocol\":\"", protocol, "\",\"port\":", port, "}]}}}");
    var b = rpc_balance::Binding { "default", "store", "http", .. };
    if prior == 1 { b = rpc_balance::Binding { "default", "store", "http", "a", "old", "10.43.0.20", 80 }; }
    let ok = rpc_balance::service_event(b, "10.43.0.0/16", line) == 0;
    let add = op == 0 && prior == 0 && (issue == 0 || issue == 2 || issue == 3 || issue == 7);
    let change = op == 1 && prior == 1 && issue == 0;
    let drop = op == 2 && prior == 1 && issue != 3 && issue != 4 && issue != 8;
    let want = add || change || drop;
    var post = b.service[..] == "store" && b.space[..] == "default" && b.port_name[..] == "http";
    if add || change { post = post && b.version[..] == rv && b.uid[..] == uid && b.address[..] == ip && b.port == 8080; }
    else if drop || prior == 0 { post = post && b.version.len == 0 && b.uid.len == 0 && b.address.len == 0 && b.port == 0; }
    else { post = post && b.version[..] == "old" && b.uid[..] == "a" && b.address[..] == "10.43.0.20" && b.port == 80; }
    law(index, want, ok, post);
}
// Independent decision tables indexed by the numeric health gauge.
fn transition_law(index: i64, state: i64, event: i64, count: i64, t: i64) {
    let poll_fail = [0, 1, 2, 3, 4, 1, 1, 1];
    let dial_fail = [0, 1, 2, 1, 1, 1, 1, 1];
    let poll_ok = [0, 4, 2, 4, 6, 5, 6, 7];
    let dial_ok = [0, 4, 2, 4, 4, 7, 7, 7];
    var want = poll_fail[state];
    if event == 1 { want = dial_fail[state]; }
    if event == 2 {
        want = poll_ok[state];
        if state == 4 && count == 1 { want = 7; }
        if state == 6 && t == 2 { want = 5; }
    }
    if event == 3 { want = dial_ok[state]; }
    let got = rpc_balance::transition(state, event % 2 == 1, event >= 2, count, 59999999999 + t);
    law(index, want != state, got != state, want == got);
}
fn order_law(index: i64, policy: i64, left: i64, right: i64, seed: i64) {
    var p = rpc_balance::Supervisor { .. };
    p.weighted = policy == 1;
    p.servers[0].state = left; p.servers[1].state = right;
    p.servers[1].connections = seed % 2;
    var order: i64[65] = [-1; 65]; var random = rng { seed as u64 };
    let n = rpc_balance::dial_order(p, order, random);
    var want = 0; if left > 0 { want += 1; } if right > 0 { want += 1; }
    var first = if right > left || (right == left && seed % 2 == 1) { 1 } else { 0 };
    if policy == 1 && left >= 5 && right >= 5 {
        let weights = [0, 0, 0, 0, 0, 1, 2, 1];
        var sample = rng { seed as u64 };
        let ticket = rand_int(sample, weights[left] + weights[right]);
        let threshold = if first == 0 { weights[left] } else { weights[right] };
        if ticket >= threshold { first = 1 - first; }
    }
    let post = n == want && order[n] == -1 && (n == 0 || order[0] == first) && (n < 2 || order[1] == 1 - first);
    law(index, want > 0, n > 0, post);
}
fn membership_law(index: i64, a: i64, b: i64, c: i64, d: i64) {
    let x = rpc_balance::Address { "node.local", 6443 };
    let y = rpc_balance::Address { "::1", 6444 };
    let none = rpc_balance::Address { .. };
    let bad = rpc_balance::Address { "bad host", 0 };
    let fallback = [none, x, y, bad];
    let all = [x, y, x];
    var p = rpc_balance::Supervisor { .. };
    let before = rpc_balance::configure(p, all[..a], fallback[b]);
    let old = p.serial;
    let got = rpc_balance::configure(p, all[..c], fallback[d]);
    var members = c; var def = d;
    if d == 3 { members = a; def = b; if b == 3 { members = 0; def = 0; } }
    var post = before == (b != 3) && (got || old == p.serial);
    var expected = 0;
    for i in 2 {
        let slot = rpc_balance::server_slot(p, all[i]);
        if members > i || def == i + 1 {
            expected += 1;
            let state = if members > i { 3 } else { 2 };
            post = post && slot >= 0 && p.servers[slot].state == state && p.servers[slot].fallback == (def == i + 1);
        } else { post = post && slot == -1; }
    }
    var actual = 0;
    for i in 65 { if p.servers[i].id != 0 { actual += 1; } }
    law(index, d != 3, got, post && actual == expected);
}
fn stage(a: rpc_balance::Agent&, op: i64, port: i64, now: i64) -> bool {
    let host = if op == 1 { "base" } else if op == 2 { "::1" } else if op == 3 { "bad host" } else { "other" };
    let x = rpc_balance::Address { host, port };
    let targets = [x, x];
    if op == 0 { return rpc_balance::stage_addresses(a, targets[..0], now); }
    return rpc_balance::stage_addresses(a, targets, now);
}
fn debounce_law(index: i64, dual: i64, first: i64, second: i64, time: i64) {
    var a = rpc_balance::Agent { .. };
    let fallback = rpc_balance::Address { "base", 6443 };
    let port = if dual == 1 { 9443 } else { 6443 };
    let times = [2999999999, 3000000000, 3000000001, 3999999999, 4000000000, 4000000001];
    let now = times[time];
    var addr = rpc_balance::Address { .. };
    assert(rpc_balance::start_agent(a, fallback, dual * 9443, 0));
    let token = rpc_balance::take_attempt(a, addr);
    let left = stage(a, first, port, 0); let right = stage(a, second, port, 1000000000);
    assert(rpc_balance::tick(a, now));
    let latest = second != 0 && second != 3;
    var selected = if latest { second } else { first };
    if selected == 3 { selected = 0; }
    let waiting = selected != 0 && (time == 0 || (latest && time < 4));
    if waiting { selected = 0; }
    let hosts = ["base", "base", "::1", "", "other"];
    let host = hosts[selected];
    let old = rpc_balance::attempt_slot(a, token);
    let fresh = rpc_balance::take_attempt(a, addr);
    var post = left == (first != 3) && right == (second != 3) && (a.size > 0) == waiting;
    post = post && addr.host[..] == host && addr.port == 6443 && a.links[1].addr.port == 0;
    post = post && (old >= 0) == (host == "base") && a.supervisor.servers[0].fallback;
    let slot = if host == "base" { 0 } else { 1 };
    let state = if selected == 0 { 2 } else { 3 };
    post = post && a.supervisor.servers[slot].state == state && a.supervisor.servers[slot].addr.host[..] == host;
    if dual == 1 { post = post && a.api.servers[slot].state == state && a.api.servers[slot].addr.host[..] == host && a.api.servers[slot].addr.port == port; }
    else { post = post && a.api.servers[0].id == 0; }
    law(index, host != "base", fresh > 0, post);
}
fn retry_law(index: i64, dual: i64, event: i64, step: i64, offset: i64) {
    var a = rpc_balance::Agent { .. };
    let fallback = rpc_balance::Address { "base", 6443 };
    var addr = rpc_balance::Address { .. };
    let port = if dual == 1 { 9443 } else { 6443 };
    assert(rpc_balance::start_agent(a, fallback, dual * 9443, 0) && stage(a, 1, port, 0));
    let id = rpc_balance::take_attempt(a, addr);
    if event > 0 { assert(rpc_balance::report_link(a, id, true, 100)); }
    assert(rpc_balance::tick(a, 3000000000));
    if event < 2 { assert(rpc_balance::report_link(a, id, false, 3000000000)); }
    if event == 2 { assert(!rpc_balance::report_link(a, id, true, 3000000000)); }
    if event == 3 { rpc_balance::stop_agent(a); }
    let now = 3000000000 + step * 1000000000 + offset - 1;
    let accepted = rpc_balance::tick(a, now);
    let wake = rpc_balance::wake_at(a);
    let retry = rpc_balance::take_attempt(a, addr);
    let expected_wake = if event == 3 { -1 } else if event < 2 && now >= 6000000000 { now } else if event < 2 && now >= 5000000000 { 6000000000 } else if now < 4000000000 { 4000000000 } else { now + 1000000000 };
    var post = wake == expected_wake && accepted == (event != 3 && now >= 3000000000);
    let states = [3, 4, 4, 0];
    var expected = states[event];
    if event == 2 && now >= 4000000000 { expected = 6; }
    post = post && a.supervisor.servers[0].state == expected && (rpc_balance::attempt_slot(a, id) >= 0) == (event == 2);
    if dual == 1 { post = post && a.api.servers[0].state == expected; }
    if event != 2 { post = post && !rpc_balance::report_link(a, id, true, 8000000000); }
    law(index, event < 2 && now >= 6000000000, retry > id, post);
}
fn cache_law(index: i64, mode: i64, host: i64, change: i64, issue: i64) {
    let hosts = ["seed.local", "127.0.0.1", "::1"]; let names = ["seed.local", "127.0.0.1", "[::1]"];
    let schemes = ["http", "https"];
    let scheme = schemes[mode]; let fallback = rpc_balance::Address { hosts[host], 6443 };
    let stored_scheme = if change == 1 { schemes[1 - mode] } else { scheme };
    let stored_host = if change == 2 { names[(host + 1) % 3] } else { names[host] };
    let stored_port = if change == 3 { 8443 } else { 6443 };
    let url = str(stored_scheme, "://", stored_host, ":", stored_port);
    var data = str("{\"ServerURL\":\"", url, "\",\"ServerAddresses\":");
    let examples = ["[]", "[\"127.0.0.1:1\"]", "[\"[::1]:65535\"]", "[\"node.local:80\",\"node.local:80\"]", "[\"node.local:80\",\"[::1]:443\"]", "[\"x:0\"]", "[\"x:65536\"]", "[\"x:01\"]", "[\"::1:443\"]", "[\"[node]:80\"]", "[\"x:80\",false]", "[null]", "{}", "null", "[\"x:80\",\"bad host:44\"]", "[\"x:80\"] ,\"ServerAddresses\":[]", "[\"x:80\"]} trailing", "[\"x:80\\u0000\"]"];
    if issue < 18 { data.append(examples[issue]); }
    else {
        data.push('['); for j in issue + 46 {
            if j > 0 { data.push(','); }
            data.append(str("\"n:", j + 1, "\""));
        }
        data.push(']');
    }
    data.push('}');
    var result = rpc_balance::Snapshot { .. };
    result.members[0] = fallback; result.count = 1;
    let valid = rpc_balance::decode_config(data, scheme, fallback, result);
    let expected = change == 0 && (issue < 5 || issue == 18);
    var post = result.count == 1 && rpc_balance::same_address(result.members[0], fallback);
    if expected {
        if issue == 0 { post = result.count == 0; }
        else if issue == 1 { post = result.count == 1 && result.members[0].host[..] == "127.0.0.1" && result.members[0].port == 1; }
        else if issue == 2 { post = result.count == 1 && result.members[0].host[..] == "::1" && result.members[0].port == 65535; }
        else if issue == 3 { post = result.count == 1 && result.members[0].host[..] == "node.local" && result.members[0].port == 80; }
        else if issue == 4 { post = result.count == 2 && result.members[0].port == 80 && result.members[1].host[..] == "::1" && result.members[1].port == 443; }
        else { post = result.count == 64; for j in 64 { post = post && result.members[j].host[..] == "n" && result.members[j].port == j + 1; } }
    }
    law(index, expected, valid, post);
}
fn route_law(index: i64, prior: i64, running: i64, enable: i64, skip: i64, kind: i64) {
    let choices = ["", "http://Proxy:8888", "https://secure:443", "socks5://other", "bad endpoint", "[::1]:3128"];
    var a = rpc_balance::Agent { .. };
    let url = "https://api.test:6443";
    if prior == 2 { assert(rpc_balance::select_agent_route(a, url, true, "", "socks5://old:8080", "")); }
    if prior == 1 { assert(rpc_balance::select_agent_route(a, url, true, "", "old:8080", "")); }
    let fallback = rpc_balance::Address { "server", 9345 };
    if running == 1 { assert(rpc_balance::start_agent(a, fallback, 6443, 0)); }
    let got = rpc_balance::select_agent_route(a, url, enable == 1, "", choices[kind], if skip == 1 { ".test" } else { "" });
    let direct = enable == 0 || skip == 1 || kind == 0;
    let want = running == 0 && (direct || kind == 1 || kind == 3 || kind == 5);
    var expect = rpc_balance::Address { .. };
    if !want && prior > 0 { expect = rpc_balance::Address { "old", 8080 }; }
    if want && !direct { expect = if kind == 1 { rpc_balance::Address { "proxy", 8888 } } else { rpc_balance::Address { "::1", 3128 } }; }
    if running == 0 { assert(rpc_balance::start_agent(a, fallback, 6443, 0)); }
    if want && !direct && kind == 3 { expect = rpc_balance::Address { "other", 1080 }; }
    let proto = if expect.port == 0 { "" } else if (want && kind == 3) || (!want && prior == 2) { "socks5" } else { "http" };
    let members = [rpc_balance::Address { "next", 6443 }];
    assert(rpc_balance::stage_addresses(a, members, 1) && rpc_balance::tick(a, 3000000001));
    let post = a.supervisor.protocol[..] == proto && a.api.protocol[..] == proto && rpc_balance::same_address(a.api.route, expect) && rpc_balance::same_address(a.supervisor.route, expect);
    rpc_balance::stop_agent(a);
    law(index, want, got, post && a.api.protocol.len == 0 && a.supervisor.protocol.len == 0 && a.api.route.port == 0 && a.supervisor.route.port == 0);
}
fn tls_route_law(index: i64, prior: i64, active: i64, skip: i64, form: i64) {
    var agent = rpc_balance::Agent { .. };
    let url = "https://api.test";
    if prior == 1 { assert(rpc_balance::select_agent_route(agent, url, true, "", "old:8888", "")); }
    let fallback = rpc_balance::Address { "server", 9345 };
    if active == 1 { assert(rpc_balance::start_agent(agent, fallback, 6443, 0)); }
    let lengths = [0, 127, 128, 16384, 16385, 256];
    var ca = str(""); while ca.len < lengths[form] { ca.push(48); }
    if form == 5 { ca[0] = 0; }
    let ok = rpc_balance::select_agent_route(agent, url, true, "", "https://new:443", if skip == 1 { "*" } else { "" }, ca);
    let want = active == 0 && (skip == 1 || form == 2 || form == 3);
    let secure = want && skip == 0;
    let prior_kept = !want && prior == 1;
    let name = if secure { "https" } else if prior_kept { "http" } else { "" };
    let port = if secure { 443 } else if prior_kept { 8888 } else { 0 };
    let anchor = if secure { ca[..] } else { "" };
    let post = agent.api.protocol[..] == name && agent.supervisor.protocol[..] == name && agent.api.route.port == port && agent.supervisor.route.port == port && agent.api.proxy_ca[..] == anchor && agent.supervisor.proxy_ca[..] == anchor;
    rpc_balance::stop_agent(agent);
    law(index, want, ok, post && agent.api.proxy_ca.len == 0 && agent.supervisor.proxy_ca.len == 0);
}
