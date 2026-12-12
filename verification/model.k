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
}
