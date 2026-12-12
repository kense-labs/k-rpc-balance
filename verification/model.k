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
