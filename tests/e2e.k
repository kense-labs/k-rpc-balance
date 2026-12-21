import std;
import rpc_balance from "..";
import rpc_balance.internal.balance_crypto_tls;
import rpc_balance.internal.balance_crypto_x509;
import rpc_balance.internal.balance_crypto_ecdsa;
import rpc_balance.internal.balance_digest_sha2;
import rpc_balance.internal.balance_proxy;
import rpc_balance.internal.balance_val;
import rpc_balance.internal.balance_ip;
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
    let av = args();
    if av.len == 3 && starts_with(av[1], "--") {
        balance_mock_server(av[1], av[2]);
        return;
    }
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
    assert(rpc_balance::balance_diagnostic(4) == "cancelled");
    extra_balance_checks();
    print("E2E OK");
}
fn balance_mock_server(mode: const u8[:], port_s: const u8[:]) {
    let ED_SEED = "\x02\x9b\xd7\x17\xb7\x5d\x9a\x88\xf7\xa0\x5f\x84\xfd\xd6\xee\xfd\xf7\xbd\x9c\xdd\x44\x9e\xd1\xa6\x1a\x28\x52\x7a\x8f\xc3\x53\x70";
    let ED_PUB = "\x6c\x4f\x70\xf6\x44\xed\xdf\x3d\x81\xfb\xce\xf7\x65\x42\x3a\x51\x3f\x28\x29\x6d\xd5\x86\x7c\x07\xe0\x4e\xb1\xda\xa9\xcc\x54\x96";
    let ED_CERT = "\x30\x81\xec\x30\x81\x9f\xa0\x03\x02\x01\x02\x02\x01\x65\x30\x05\x06\x03\x2b\x65\x70\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x54\x65\x73\x74\x20\x43\x41\x30\x1e\x17\x0d\x32\x35\x30\x31\x30\x31\x30\x30\x30\x30\x30\x30\x5a\x17\x0d\x33\x30\x30\x31\x30\x31\x30\x30\x30\x30\x30\x30\x5a\x30\x14\x31\x12\x30\x10\x06\x03\x55\x04\x03\x0c\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00\x6c\x4f\x70\xf6\x44\xed\xdf\x3d\x81\xfb\xce\xf7\x65\x42\x3a\x51\x3f\x28\x29\x6d\xd5\x86\x7c\x07\xe0\x4e\xb1\xda\xa9\xcc\x54\x96\xa3\x18\x30\x16\x30\x14\x06\x03\x55\x1d\x11\x04\x0d\x30\x0b\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x05\x06\x03\x2b\x65\x70\x03\x41\x00\xfa\x7e\x7a\x36\x25\xf2\x88\x48\xc4\x72\x93\xbf\x23\x6d\x07\x44\x76\x71\x0c\x9d\xd6\xa5\x22\x0a\xc3\xa0\x5d\x5c\x87\x60\x89\x19\xe0\xe1\x0a\x20\x99\x2f\x94\x6c\xf7\x1b\xbb\x4f\xd9\x96\x2c\x18\x75\xef\x0a\xa5\xa7\xb6\xa3\x91\xff\xa3\x92\x08\xe7\xcf\xd8\x0c";
    let CA_DER = "\x30\x82\x01\x8b\x30\x82\x01\x32\xa0\x03\x02\x01\x02\x02\x14\x41\xc3\xb9\xed\xe9\x94\xf0\xe9\x20\xdc\xf0\xd4\xc1\xe0\x69\x01\xb1\xaa\x16\xb5\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x1e\x17\x0d\x32\x36\x31\x32\x32\x30\x31\x33\x32\x38\x34\x38\x5a\x17\x0d\x33\x32\x30\x36\x31\x31\x31\x33\x32\x38\x34\x38\x5a\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x1b\x24\x39\xab\x54\x79\x99\x11\x47\x6c\x2d\x44\x84\x5c\xc2\x7c\x23\x9f\x0f\x79\x39\x9b\xae\xe1\x2a\xe9\x22\x35\xc8\x9b\x36\x93\xc7\x40\x0d\xab\x3e\xb2\xfb\x3f\xcf\xbe\x9d\xd6\x9e\x55\x87\xcf\x83\x3b\xab\xec\xed\x63\x1d\xaf\x55\x48\xa8\x04\x92\xe4\xf1\x3d\xa3\x66\x30\x64\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x12\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x08\x30\x06\x01\x01\xff\x02\x01\x01\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x01\x06\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x69\xe7\x1f\x28\x42\x79\x43\x78\x03\x60\x80\x96\x71\x03\xd4\xf2\x29\xb7\x44\x9d\x29\x40\xb1\xc8\xbf\x03\xc8\x55\xc6\x0b\x81\x2b\x02\x20\x6d\x64\x93\xfc\x0d\xdf\x8b\xff\x45\x9f\xac\x36\x88\x11\x28\xc5\x10\x6c\xe1\xb7\xe1\xef\x80\x43\xb2\x0d\xc5\x86\x1a\x63\x3b\x7a";
    let SRV_SEC1 = "\x30\x77\x02\x01\x01\x04\x20\xb8\x94\xdf\x3e\x60\x46\x0f\x7c\x8f\x0b\xe3\x45\x49\x97\xac\xf9\x21\x7d\xd0\x1d\xdb\xad\xc9\xfb\xe9\x06\xb9\x62\x72\xf7\x09\x6a\xa0\x0a\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\xa1\x44\x03\x42\x00\x04\x50\xf3\xae\x49\xe8\x5f\xe4\x71\x52\x76\xa1\x71\xe8\xda\x62\x72\xe9\xb0\xd2\x27\xe3\x7d\x92\x45\x43\x19\x30\xfd\x74\x2b\xbf\x8e\x5a\x51\x07\x61\xaf\x0b\xc8\x8f\x01\x65\xe7\xb3\x01\x2a\xc6\xa4\x1c\xf2\x98\x7f\xf4\x49\x2b\xb7\x2e\xd1\x9d\x16\x7c\x26\x78\x55";
    let SRV_DER = "\x30\x82\x01\xc4\x30\x82\x01\x6b\xa0\x03\x02\x01\x02\x02\x14\x70\x98\xaf\xb1\x7a\x9b\xe8\x06\x73\xa5\x15\x9f\x47\x93\x4f\x22\x1c\xb2\x4a\xdd\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x1e\x17\x0d\x32\x36\x31\x32\x32\x30\x31\x33\x32\x38\x34\x38\x5a\x17\x0d\x32\x39\x30\x39\x31\x35\x31\x33\x32\x38\x34\x38\x5a\x30\x14\x31\x12\x30\x10\x06\x03\x55\x04\x03\x0c\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x50\xf3\xae\x49\xe8\x5f\xe4\x71\x52\x76\xa1\x71\xe8\xda\x62\x72\xe9\xb0\xd2\x27\xe3\x7d\x92\x45\x43\x19\x30\xfd\x74\x2b\xbf\x8e\x5a\x51\x07\x61\xaf\x0b\xc8\x8f\x01\x65\xe7\xb3\x01\x2a\xc6\xa4\x1c\xf2\x98\x7f\xf4\x49\x2b\xb7\x2e\xd1\x9d\x16\x7c\x26\x78\x55\xa3\x81\x9c\x30\x81\x99\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x07\x80\x30\x1d\x06\x03\x55\x1d\x25\x04\x16\x30\x14\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x01\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x02\x30\x1a\x06\x03\x55\x1d\x11\x04\x13\x30\x11\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x87\x04\x7f\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x93\x91\x23\x27\xf7\x8d\x46\x79\xbd\xd2\x8e\x19\x10\xe5\x8f\x33\x88\x58\x7a\xf6\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x56\x63\x30\x3f\xa4\x1e\x9c\x7e\x2a\xa8\x6f\x06\x26\x27\x48\x0f\xad\x67\xbb\x6f\x9f\x69\x08\x16\x2a\xfa\xcc\xb6\x4a\x57\xb1\x8e\x02\x20\x0b\x9b\x11\x06\xf3\x6c\xa8\x3a\x4a\xa6\xbf\x57\x95\x74\xfa\x86\x7e\x57\x4b\x02\x2f\xc9\x2c\x82\xa3\xa1\x7a\x87\x53\xcd\xdc\xda";

    let port, ok = parse_int(port_s); assert(ok);
    let l = net::listen_tcp("127.0.0.1", port as i32); assert(l > 0); defer net::close(l);
    write_stderr("READY\n");
    let peer = net::accept(l, 3000); assert(peer > 0); defer net::close(peer);
    assert(net::set_timeout(peer, 2000, 2000));
    var req = str("");
    if mode == "--http-ok" { net::read(peer, req, 1024); sleep_ms(15); net::write_all(peer, "HTTP/1.1 200 OK\r\n\r\n"); sleep_ms(30); return; }
    if mode == "--http-407" { net::read(peer, req, 1024); net::write_all(peer, "HTTP/1.1 407 Auth\r\n\r\n"); return; }
    if mode == "--http-eof" { net::read(peer, req, 1024); return; }
    if mode == "--http-huge" { net::read(peer, req, 1024); var j: u8[>..] = []; for i in 16400 { j.push('A'); } net::write_all(peer, j); return; }
    if mode == "--socks-ok" { net::read(peer, req, 64); sleep_ms(15); net::write_all(peer, "\x05\x00"); req.clear(); net::read(peer, req, 64); net::write_all(peer, "\x05\x00\x00\x03\x04test\x00\x50"); sleep_ms(30); return; }
    if mode == "--socks-bad" { net::read(peer, req, 64); net::write_all(peer, "\x05\x00"); req.clear(); net::read(peer, req, 64); net::write_all(peer, "\x05\x01\x00\x01"); return; }
    if mode == "--socks-eof" { net::read(peer, req, 64); net::write_all(peer, "\x05\x00"); req.clear(); net::read(peer, req, 64); net::write_all(peer, "\x05\x00\x00\x01"); return; }
    if mode == "--socks-to" { net::read(peer, req, 64); sleep_ms(120); return; }
    // TLS 1.3 modes: --tls-ed, --tls-p256, --tls-p256-bad, --tls-bad, --tls-proxy
    var ch_rec = str("");
    while ch_rec.len < 5 { assert(net::read(peer, ch_rec, 5 - ch_rec.len) > 0); }
    let ch_end = 5 + balance_crypto_tls::big(ch_rec, 3, 2);
    while ch_rec.len < ch_end { assert(net::read(peer, ch_rec, ch_end - ch_rec.len) > 0); }
    let ch = ch_rec[5..];
    let is_h2 = mode == "--tls-ed";
    let key_off = if is_h2 { ch.len - 41 } else { ch.len - 32 };
    let cli_pub = ch[key_off..key_off + 32];
    let bob:  u8[32] = [93, 171, 8, 126, 98, 74, 138, 75, 121, 225, 127, 139, 131, 128, 14, 230, 111, 59, 177, 41, 38, 24, 182, 253, 28, 47, 139, 39, 255, 136, 224, 235];
    let bpub: u8[32] = [222, 158, 219, 125, 123, 125, 193, 180, 211, 91, 97, 194, 236, 228, 53, 55, 63, 131, 67, 200, 91, 120, 103, 77, 173, 252, 126, 20, 111, 136, 43, 79];
    var shared: u8[32] = [0; 32];
    assert(balance_crypto_tls::x25519(bob, cli_pub, shared));
    var sh = str("\x02\x00\x00\x56\x03\x03");
    for i in 32 { sh.push((32 + i) as u8); }
    sh.append("\x00\x13\x03\x00\x00\x2e");
    if is_h2 {
        sh.append("\x00\x2b\x00\x02\x03\x04\x00\x33\x00\x24\x00\x1d\x00\x20"); sh.append(bpub);
    } else {
        sh.append("\x00\x33\x00\x24\x00\x1d\x00\x20"); sh.append(bpub); sh.append("\x00\x2b\x00\x02\x03\x04");
    }
    var sh_rec = str("\x16\x03\x03\x00\x5a"); sh_rec.append(sh);
    assert(net::write_all(peer, sh_rec));
    if mode == "--tls-bad" {
        var hello_b = str(ch); hello_b.append(sh);
        let z0: u8[32] = [0; 32];
        let h_b = balance_crypto_tls::auth(balance_crypto_tls::derive(balance_crypto_tls::auth(z0, z0), "derived", balance_crypto_tls::sha256(""), 32), shared);
        let hs_b = balance_crypto_tls::derive(h_b, "s hs traffic", balance_crypto_tls::sha256(hello_b), 32);
        var s_b = balance_crypto_tls::Session { .. }; balance_crypto_tls::install(s_b, hs_b);
        let frag = "\x08\x00\x00\x4001234567890123456789012345678901";
        for k in 32 { var r1 = str(""); assert(balance_crypto_tls::protect(s_b, 22, frag[k..k + 1], r1)); if !net::write_all(peer, r1) { break; } }
        return;
    }
    if is_h2 { assert(net::write_all(peer, "\x14\x03\x03\x00\x01\x01")); }
    var hello = str(ch); hello.append(sh);
    let zeros: u8[32] = [0; 32];
    let early = balance_crypto_tls::auth(zeros, zeros);
    let empty = balance_crypto_tls::sha256("");
    let salt = balance_crypto_tls::derive(early, "derived", empty, 32);
    let hand = balance_crypto_tls::auth(salt, shared);
    let hh = balance_crypto_tls::sha256(hello);
    let hs = balance_crypto_tls::derive(hand, "s hs traffic", hh, 32);
    var srv_hs = balance_crypto_tls::Session { .. }; balance_crypto_tls::install(srv_hs, hs);
    var flight = str("");
    if is_h2 {
        flight.append("\x08\x00\x00\x0b\x00\x09\x00\x10\x00\x05\x00\x03\x02h2");
        flight.append("\x0d\x00\x00\x20\x00\x00\x1d\x00\x0d\x00\x04\x00\x02\x04\x03\x00\x32\x00\x04\x00\x02\x04\x03\x00\x2f\x00\x05\x00\x03\x00\x01x\x00\x05\x00\x00");
    } else {
        flight.append("\x08\x00\x00\x02\x00\x00");
    }
    let cert_bytes = if is_h2 { ED_CERT } else { SRV_DER };
    var cert_msg = str("");
    balance_crypto_tls::put16(cert_msg, 0x0b00); balance_crypto_tls::put16(cert_msg, cert_bytes.len + 9);
    balance_crypto_tls::put16(cert_msg, 0); balance_crypto_tls::put16(cert_msg, cert_bytes.len + 5);
    cert_msg.push(0); balance_crypto_tls::put16(cert_msg, cert_bytes.len); cert_msg.append(cert_bytes); balance_crypto_tls::put16(cert_msg, 0);
    flight.append(cert_msg);
    var tr = str(hello); tr.append(flight);
    var to_sign = str(""); for i in 64 { to_sign.push(32); }
    to_sign.append("TLS 1.3, server CertificateVerify"); to_sign.push(0); to_sign.append(balance_crypto_tls::sha256(tr));
    var sig = str("");
    if is_h2 {
        var esig: u8[64] = [0; 64]; assert(balance_crypto_tls::sign_ed25519(ED_SEED, ED_PUB, to_sign, esig)); sig.append(esig);
    } else {
        assert(balance_crypto_ecdsa::sign_p256(SRV_SEC1[7..39], SRV_SEC1[56..], to_sign, sig));
        if mode == "--tls-p256-bad" { sig[sig.len - 1] ^= 1; }
    }
    var cv = str("");
    balance_crypto_tls::put16(cv, 0x0f00); balance_crypto_tls::put16(cv, sig.len + 4);
    balance_crypto_tls::put16(cv, if is_h2 { 0x0807 } else { 0x0403 }); balance_crypto_tls::put16(cv, sig.len); cv.append(sig);
    flight.append(cv); tr.append(cv);
    let fkey = balance_crypto_tls::derive(hs, "finished", "", 32);
    let fin_mac = balance_crypto_tls::auth(fkey, balance_crypto_tls::sha256(tr));
    flight.append("\x14\x00\x00\x20"); flight.append(fin_mac);
    tr.append("\x14\x00\x00\x20"); tr.append(fin_mac);
    let split_at = flight.len / 2;
    var rec1 = str(""); assert(balance_crypto_tls::protect(srv_hs, 22, flight[..split_at], rec1));
    var rec2 = str(""); assert(balance_crypto_tls::protect(srv_hs, 22, flight[split_at..], rec2));
    assert(net::write_all(peer, rec1)); assert(net::write_all(peer, rec2));
    if mode == "--tls-p256-bad" { return; }
    let dl = clock_ns() + 3000000000;
    var cfin = str(""); assert(balance_crypto_tls::receive_before(peer, cfin, dl));
    let full = balance_crypto_tls::sha256(tr);
    let next = balance_crypto_tls::derive(hand, "derived", empty, 32);
    let master = balance_crypto_tls::auth(next, zeros);
    let s_app = balance_crypto_tls::derive(master, "s ap traffic", full, 32);
    let c_app = balance_crypto_tls::derive(master, "c ap traffic", full, 32);
    var srv_tx = balance_crypto_tls::Session { .. }; balance_crypto_tls::install(srv_tx, s_app);
    var srv_rx = balance_crypto_tls::Session { .. }; balance_crypto_tls::install(srv_rx, c_app);
    if mode == "--tls-proxy-huge" {
        var creq = str(""); assert(balance_crypto_tls::receive_before(peer, creq, dl));
        var big_h: u8[>..] = []; for k in 16384 { big_h.push('A'); }
        var r_big = str(""); assert(balance_crypto_tls::protect(srv_tx, 23, big_h, r_big));
        assert(net::write_all(peer, r_big));
        sleep_ms(30);
        return;
    }
    if mode == "--tls-proxy" {
        // Read encrypted CONNECT request
        var creq = str(""); assert(balance_crypto_tls::receive_before(peer, creq, dl));
        var plain = str(""); assert(balance_crypto_tls::decrypt(srv_rx, creq, 23, plain) && starts_with(plain, "CONNECT "));
        // Send NewSessionTicket + HTTP/1.1 200 OK + data + close_notify!
        var r_tkt = str(""); assert(balance_crypto_tls::protect(srv_tx, 22, "\x04\0\0\x0e\0\0\0\x01\0\0\0\0\0\0\x01K\0\0", r_tkt));
        var r_ok = str(""); assert(balance_crypto_tls::protect(srv_tx, 23, "HTTP/1.1 200 OK\r\n\r\n", r_ok));
        assert(net::write_all(peer, str(r_tkt, r_ok)));
        // Read tunnelled client data ("hi") + client close_notify
        var cd = str(""); assert(balance_crypto_tls::receive_before(peer, cd, dl));
        plain.clear(); assert(balance_crypto_tls::decrypt(srv_rx, cd, 23, plain) && plain[..] == "hi");
        var r_d = str(""); assert(balance_crypto_tls::protect(srv_tx, 23, "ok", r_d));
        var r_cn = str(""); assert(balance_crypto_tls::protect(srv_tx, 21, "\x01\x00", r_cn));
        assert(net::write_all(peer, str(r_d, r_cn)));
        var ce = str(""); let _ = balance_crypto_tls::receive_before(peer, ce, dl);
        return;
    }
    var app_rec = str(""); assert(balance_crypto_tls::protect(srv_tx, 23, "pong", app_rec));
    assert(net::write_all(peer, app_rec));
    var drain = str(""); while balance_crypto_tls::receive_before(peer, drain, dl) {}
}

fn extra_balance_checks() {
    let ED_SEED = "\x02\x9b\xd7\x17\xb7\x5d\x9a\x88\xf7\xa0\x5f\x84\xfd\xd6\xee\xfd\xf7\xbd\x9c\xdd\x44\x9e\xd1\xa6\x1a\x28\x52\x7a\x8f\xc3\x53\x70";
    let ED_PUB = "\x6c\x4f\x70\xf6\x44\xed\xdf\x3d\x81\xfb\xce\xf7\x65\x42\x3a\x51\x3f\x28\x29\x6d\xd5\x86\x7c\x07\xe0\x4e\xb1\xda\xa9\xcc\x54\x96";
    let ED_CERT = "\x30\x81\xec\x30\x81\x9f\xa0\x03\x02\x01\x02\x02\x01\x65\x30\x05\x06\x03\x2b\x65\x70\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x54\x65\x73\x74\x20\x43\x41\x30\x1e\x17\x0d\x32\x35\x30\x31\x30\x31\x30\x30\x30\x30\x30\x30\x5a\x17\x0d\x33\x30\x30\x31\x30\x31\x30\x30\x30\x30\x30\x30\x5a\x30\x14\x31\x12\x30\x10\x06\x03\x55\x04\x03\x0c\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00\x6c\x4f\x70\xf6\x44\xed\xdf\x3d\x81\xfb\xce\xf7\x65\x42\x3a\x51\x3f\x28\x29\x6d\xd5\x86\x7c\x07\xe0\x4e\xb1\xda\xa9\xcc\x54\x96\xa3\x18\x30\x16\x30\x14\x06\x03\x55\x1d\x11\x04\x0d\x30\x0b\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x05\x06\x03\x2b\x65\x70\x03\x41\x00\xfa\x7e\x7a\x36\x25\xf2\x88\x48\xc4\x72\x93\xbf\x23\x6d\x07\x44\x76\x71\x0c\x9d\xd6\xa5\x22\x0a\xc3\xa0\x5d\x5c\x87\x60\x89\x19\xe0\xe1\x0a\x20\x99\x2f\x94\x6c\xf7\x1b\xbb\x4f\xd9\x96\x2c\x18\x75\xef\x0a\xa5\xa7\xb6\xa3\x91\xff\xa3\x92\x08\xe7\xcf\xd8\x0c";
    let CA_DER = "\x30\x82\x01\x8b\x30\x82\x01\x32\xa0\x03\x02\x01\x02\x02\x14\x41\xc3\xb9\xed\xe9\x94\xf0\xe9\x20\xdc\xf0\xd4\xc1\xe0\x69\x01\xb1\xaa\x16\xb5\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x1e\x17\x0d\x32\x36\x31\x32\x32\x30\x31\x33\x32\x38\x34\x38\x5a\x17\x0d\x33\x32\x30\x36\x31\x31\x31\x33\x32\x38\x34\x38\x5a\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x1b\x24\x39\xab\x54\x79\x99\x11\x47\x6c\x2d\x44\x84\x5c\xc2\x7c\x23\x9f\x0f\x79\x39\x9b\xae\xe1\x2a\xe9\x22\x35\xc8\x9b\x36\x93\xc7\x40\x0d\xab\x3e\xb2\xfb\x3f\xcf\xbe\x9d\xd6\x9e\x55\x87\xcf\x83\x3b\xab\xec\xed\x63\x1d\xaf\x55\x48\xa8\x04\x92\xe4\xf1\x3d\xa3\x66\x30\x64\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x12\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x08\x30\x06\x01\x01\xff\x02\x01\x01\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x01\x06\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x69\xe7\x1f\x28\x42\x79\x43\x78\x03\x60\x80\x96\x71\x03\xd4\xf2\x29\xb7\x44\x9d\x29\x40\xb1\xc8\xbf\x03\xc8\x55\xc6\x0b\x81\x2b\x02\x20\x6d\x64\x93\xfc\x0d\xdf\x8b\xff\x45\x9f\xac\x36\x88\x11\x28\xc5\x10\x6c\xe1\xb7\xe1\xef\x80\x43\xb2\x0d\xc5\x86\x1a\x63\x3b\x7a";
    let SRV_SEC1 = "\x30\x77\x02\x01\x01\x04\x20\xb8\x94\xdf\x3e\x60\x46\x0f\x7c\x8f\x0b\xe3\x45\x49\x97\xac\xf9\x21\x7d\xd0\x1d\xdb\xad\xc9\xfb\xe9\x06\xb9\x62\x72\xf7\x09\x6a\xa0\x0a\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\xa1\x44\x03\x42\x00\x04\x50\xf3\xae\x49\xe8\x5f\xe4\x71\x52\x76\xa1\x71\xe8\xda\x62\x72\xe9\xb0\xd2\x27\xe3\x7d\x92\x45\x43\x19\x30\xfd\x74\x2b\xbf\x8e\x5a\x51\x07\x61\xaf\x0b\xc8\x8f\x01\x65\xe7\xb3\x01\x2a\xc6\xa4\x1c\xf2\x98\x7f\xf4\x49\x2b\xb7\x2e\xd1\x9d\x16\x7c\x26\x78\x55";
    let SRV_DER = "\x30\x82\x01\xc4\x30\x82\x01\x6b\xa0\x03\x02\x01\x02\x02\x14\x70\x98\xaf\xb1\x7a\x9b\xe8\x06\x73\xa5\x15\x9f\x47\x93\x4f\x22\x1c\xb2\x4a\xdd\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x12\x31\x10\x30\x0e\x06\x03\x55\x04\x03\x0c\x07\x74\x65\x73\x74\x2d\x63\x61\x30\x1e\x17\x0d\x32\x36\x31\x32\x32\x30\x31\x33\x32\x38\x34\x38\x5a\x17\x0d\x32\x39\x30\x39\x31\x35\x31\x33\x32\x38\x34\x38\x5a\x30\x14\x31\x12\x30\x10\x06\x03\x55\x04\x03\x0c\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x50\xf3\xae\x49\xe8\x5f\xe4\x71\x52\x76\xa1\x71\xe8\xda\x62\x72\xe9\xb0\xd2\x27\xe3\x7d\x92\x45\x43\x19\x30\xfd\x74\x2b\xbf\x8e\x5a\x51\x07\x61\xaf\x0b\xc8\x8f\x01\x65\xe7\xb3\x01\x2a\xc6\xa4\x1c\xf2\x98\x7f\xf4\x49\x2b\xb7\x2e\xd1\x9d\x16\x7c\x26\x78\x55\xa3\x81\x9c\x30\x81\x99\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x07\x80\x30\x1d\x06\x03\x55\x1d\x25\x04\x16\x30\x14\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x01\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x02\x30\x1a\x06\x03\x55\x1d\x11\x04\x13\x30\x11\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x87\x04\x7f\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x93\x91\x23\x27\xf7\x8d\x46\x79\xbd\xd2\x8e\x19\x10\xe5\x8f\x33\x88\x58\x7a\xf6\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x6c\x66\xdb\x2a\x82\xbb\xd5\x6a\x68\x85\x81\x90\xd9\x4d\x85\x1d\x56\x25\x73\x0d\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x56\x63\x30\x3f\xa4\x1e\x9c\x7e\x2a\xa8\x6f\x06\x26\x27\x48\x0f\xad\x67\xbb\x6f\x9f\x69\x08\x16\x2a\xfa\xcc\xb6\x4a\x57\xb1\x8e\x02\x20\x0b\x9b\x11\x06\xf3\x6c\xa8\x3a\x4a\xa6\xbf\x57\x95\x74\xfa\x86\x7e\x57\x4b\x02\x2f\xc9\x2c\x82\xa3\xa1\x7a\x87\x53\xcd\xdc\xda";

    let example_key = "\x30\x77\x02\x01\x01\x04\x20\xc9\xaf\xa9\xd8\x45\xba\x75\x16\x6b\x5c\x21\x57\x67\xb1\xd6\x93\x4e\x50\xc3\xdb\x36\xe8\x9b\x12\x7b\x8a\x62\x2b\x12\x0f\x67\x21\xa0\x0a\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\xa1\x44\x03\x42\x00\x04\x60\xfe\xd4\xba\x25\x5a\x9d\x31\xc9\x61\xeb\x74\xc6\x35\x6d\x68\xc0\x49\xb8\x92\x3b\x61\xfa\x6c\xe6\x69\x62\x2e\x60\xf2\x9f\xb6\x79\x03\xfe\x10\x08\xb8\xbc\x99\xa4\x1a\xe9\xe9\x56\x28\xbc\x64\xf2\xf1\xb2\x0c\x2d\x7e\x9f\x51\x77\xa3\xc2\x94\xd4\x46\x22\x99";
    let example_leaf = "\x30\x82\x01\x91\x30\x82\x01\x38\xa0\x03\x02\x01\x02\x02\x14\x1e\x18\x66\xe0\x21\x92\xad\x47\xdf\xe9\x6b\x18\x27\x18\x3d\x97\x14\x2c\x9b\xf7\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x54\x65\x73\x74\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x32\x30\x33\x33\x5a\x17\x0d\x32\x37\x30\x31\x31\x31\x31\x36\x32\x30\x33\x33\x5a\x30\x1a\x31\x18\x30\x16\x06\x03\x55\x04\x03\x0c\x0f\x72\x66\x63\x36\x39\x37\x39\x2d\x66\x69\x78\x74\x75\x72\x65\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x60\xfe\xd4\xba\x25\x5a\x9d\x31\xc9\x61\xeb\x74\xc6\x35\x6d\x68\xc0\x49\xb8\x92\x3b\x61\xfa\x6c\xe6\x69\x62\x2e\x60\xf2\x9f\xb6\x79\x03\xfe\x10\x08\xb8\xbc\x99\xa4\x1a\xe9\xe9\x56\x28\xbc\x64\xf2\xf1\xb2\x0c\x2d\x7e\x9f\x51\x77\xa3\xc2\x94\xd4\x46\x22\x99\xa3\x67\x30\x65\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x07\x80\x30\x13\x06\x03\x55\x1d\x25\x04\x0c\x30\x0a\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x02\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x1a\x95\x69\x57\x9b\xce\x32\x9a\x94\x2d\x07\x69\xc9\xc0\xb5\x64\x31\x56\x37\x10\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x4c\xd8\xf1\x5c\x30\x24\xa4\x59\x3c\x15\x8a\xd2\x1c\xbc\x8e\xd6\xc7\xdb\xc7\x3a\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x72\x7c\x16\xc5\x8a\x8b\x74\x99\x86\x39\x6c\x29\x9c\xca\xe3\xbb\x6e\x28\x20\x64\x5f\xe0\x17\x2a\xb7\xdf\x01\xe9\x68\x81\x6c\x9b\x02\x20\x38\x99\x3c\x6a\x20\x04\x3e\xa4\x4d\xce\xea\xb7\x12\xe3\x85\x52\xa6\x5d\x09\x06\xb1\x38\xbd\x0e\x02\xa2\x7b\xf5\x0f\x43\x74\x04";
    // 1. balance_val JSON & arr_get branches
    var vp = balance_val::Pool { .. };
    let rich = "{\"a\":null,\"b\":true,\"c\":false,\"d\":-7,\"e\":1.5,\"f\":1.0,\"g\":[],\"h\":[1,2],\"i\":{},\"s\":\"\\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041\\u00e9\\u4e2d\\uD83D\\uDE00\"}";
    let rid, rerr = balance_val::parse_json(vp, rich); assert(rid >= 0 && rerr.len == 0);
    let jbads = ["", "\"", "\"\\", "\"\\x\"", "\"\\u12\"", "\"\\uGGGG\"", "\"\x01\"", "{1}", "{\"a\"1}", "{\"a\":1", "{\"a\":1 2}", "{\"a\":@}", "[1", "[1 2]", "[@]", "-", "@", "1 2"];
    for jb in jbads { let bid, berr = balance_val::parse_json(vp, jb); assert(bid < 0 && berr.len > 0); }
    let did, derr = balance_val::parse_json(vp, "{\"a\":1,\"a\":2}"); assert(did < 0 && derr.len > 0);
    assert(balance_val::intern(vp, "").len == 0);
    let harr = balance_val::obj_get(vp, rid, "h");
    assert(balance_val::arr_get(vp, harr, 99) == -1 && balance_val::arr_get(vp, -1, 0) == -1);
    assert(balance_val::as_str(vp, rid).len == 0 && balance_val::as_str(vp, -1).len == 0);
    balance_val::obj_set_span(vp, rid, balance_val::intern(vp, "a"), balance_val::new_int(vp, 9));
    assert(balance_val::obj_get(vp, -1, "a") == -1);
    assert(balance_ip::contains_ip("10.0.0.0/8", "10.1.2.3") && !balance_ip::contains_ip("10.0.0.0/8", "11.1.2.3"));

    // 2. balance_proxy branches (rule, connect_ok, socks_request, socks_boundary, dial_supervisor)
    var pr = balance_proxy::Route { .. };
    assert(balance_proxy::select_proxy("http://10.0.0.1:80", true, "proxy:8080", "", "*,10.0.0.0/8,10.0.0.2,10.0.0.1,*.lab.test:6443,.svc", pr) == 0 && pr.port == 0);
    assert(balance_proxy::select_proxy("https://api.lab.test:443", true, "", "https://[2001:db8::1]:8443", "10.0.0.0/8,10.0.0.2,api.lab.test,*.other.test:443", pr) == 0);
    assert(balance_proxy::select_proxy("https://api.lab.test:443", true, "", "http://proxy:8080", "10.0.0.0/33", pr) == 3);
    assert(balance_proxy::select_proxy("https://api.lab.test:443", true, "", "http://proxy:8080", "bad host", pr) == 3);
    assert(balance_proxy::socks_request("127.0.0.1:6443").len == 10);
    assert(balance_proxy::socks_request("api.example.com:6443").len > 10);
    assert(balance_proxy::socks_request("[::1]:6443").len == 22);
    assert(balance_proxy::socks_boundary("") == 4 && balance_proxy::socks_boundary("\x05\x01\x00\x01") == -1);
    assert(balance_proxy::socks_boundary("\x05\x00\x00\x01") == 10 && balance_proxy::socks_boundary("\x05\x00\x00\x04") == 22);
    assert(balance_proxy::socks_boundary("\x05\x00\x00\x09") == -1 && balance_proxy::socks_boundary("\x05\x00\x00\x03") == 5);
    assert(balance_proxy::socks_boundary("\x05\x00\x00\x03\x00") == -1 && balance_proxy::socks_boundary("\x05\x00\x00\x03\x04") == 11);
    assert(balance_proxy::connect_ok("HTTP/1.1 200 OK\r\nX-Test: val\r\n\r\n"));
    assert(!balance_proxy::connect_ok("HTTP/1.1 407 Auth\r\n\r\n"));
    assert(!balance_proxy::connect_ok("HTTP/1.1 200 OK\r\nbad header\r\n\r\n"));
    assert(!balance_proxy::connect_ok("HTTP/1.1 200 OK\r\nbad@hdr: x\r\n\r\n"));
    for pmode in ["--http-ok", "--http-407", "--http-eof", "--http-huge", "--socks-ok", "--socks-bad", "--socks-eof", "--socks-to"] {
        let probe = net::listen_tcp("127.0.0.1", 0); assert(probe > 0); let bport = net::local_port(probe); net::close(probe);
        let ch = proc_spawn_ex(str("k\0run\0tests/e2e.k\0--\0", pmode, "\0", bport, "\0\0"), "", "", true, "", false, true); assert(ch > 0);
        var rdy = str("");
        for tk in 200 { if (proc_poll(ch, 20) & 2) != 0 { let rn = proc_read_err(ch, rdy, 64); if rn > 0 && find(rdy, "READY") >= 0 { break; } } }
        var rt = balance_proxy::Route { .. };
        rt.scheme = if starts_with(pmode, "--socks") { "socks5" } else { "http" };
        rt.host = "127.0.0.1"; rt.port = bport;
        let ms = if pmode == "--socks-to" { 40 } else { 2000 };
        let fd = balance_proxy::dial_supervisor(rt, "svc:6443", ms);
        if pmode == "--http-ok" || pmode == "--socks-ok" { assert(fd > 0); net::close(fd); } else { assert(fd < 0); }
        proc_wait(ch); proc_close(ch);
    }

    // 3. TLS 1.3 + X509 P-256 + ECDSA + SHA-256 + rpc_balance HTTPS CONNECT proxy (service_https/proxy_handshake/proxy_up/proxy_down)
    var m60 = str(""); for i in 60 { m60.push(97); }
    assert(balance_crypto_tls::sha256(m60).len == 32 && balance_digest_sha2::sha256(m60).len == 32);
    var ek = balance_crypto_ecdsa::PublicKey { .. };
    assert(balance_crypto_ecdsa::init(ek, SRV_SEC1[56..]) == 0 && balance_crypto_ecdsa::verify_ecdsa(ek, "RS256", "m", "\0") == 2);
    var esig = str("");
    assert(balance_crypto_ecdsa::sign_p256_drbg(SRV_SEC1[7..39], SRV_SEC1[56..], "sample", 1, esig));
    assert(!balance_crypto_ecdsa::sign_p256_drbg(SRV_SEC1[7..39], SRV_SEC1[56..], "sample", 16, esig));
    let leaf = "\x30\x82\x01\xe2\x30\x82\x01\x88\xa0\x03\x02\x01\x02\x02\x14\x18\xd8\x81\x1d\x64\xaa\xce\x76\xb0\x66\x8d\x30\x2e\x88\x7a\x80\x0d\x66\x28\xe9\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0e\x31\x0c\x30\x0a\x06\x03\x55\x04\x03\x0c\x03\x6d\x69\x64\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x32\x37\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x6c\x65\x61\x66\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xae\xb3\x82\xaa\x32\xb4\xc6\x30\x22\x2b\x95\xa6\xbd\x9c\x87\xfc\xc4\x0c\x69\x66\xbe\x53\xde\xd1\x2c\xb5\xa9\x99\x76\x50\xcb\xe5\xcf\x9b\x72\xd2\xc6\xe4\x0d\x69\xed\x05\xb6\xa5\x4a\x9c\x08\x54\x46\x67\x4a\xde\x7d\x64\x7c\xec\xfa\xc9\xdd\xc9\xa5\xf8\xd5\x82\xa3\x81\xc2\x30\x81\xbf\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x05\xa0\x30\x13\x06\x03\x55\x1d\x25\x04\x0c\x30\x0a\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x01\x30\x4a\x06\x03\x55\x1d\x11\x04\x43\x30\x41\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x82\x16\x6b\x75\x62\x65\x72\x6e\x65\x74\x65\x73\x2e\x64\x65\x66\x61\x75\x6c\x74\x2e\x73\x76\x63\x87\x04\x7f\x00\x00\x01\x87\x04\x0a\x2b\x00\x01\x87\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x62\x60\x29\xfa\x14\xd8\xf5\x10\x89\x29\xbe\xed\xd0\xe0\xbb\xef\x73\x33\x2b\x9c\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x23\x22\x43\x3f\xf7\x5b\x0b\x24\x46\x88\x60\x2d\x58\x8a\x5c\x59\xe0\x7d\x38\x59\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x48\x00\x30\x45\x02\x21\x00\x9a\x00\x34\x62\xeb\x2e\xdf\x4c\xc7\x0b\x52\x70\xdb\xab\xb2\xf9\x79\xea\x4d\x39\x92\xae\x85\x0d\xa3\xac\xb8\xcb\x79\xa7\x59\xbc\x02\x20\x25\xea\x41\xf0\xf6\x7c\xad\x6e\x8f\x36\x4f\x71\x28\x52\x7b\x1c\x86\x0f\x35\x0f\x00\x1f\xb9\x82\x51\xd9\xf8\x9c\xe7\x0f\xab\x52";
    let mid = "\x30\x82\x01\x85\x30\x82\x01\x2b\xa0\x03\x02\x01\x02\x02\x14\x4e\x07\x61\x83\x6f\xfe\x4b\x4a\xf8\xbd\xce\x62\x51\x83\xe3\x7c\xea\xc0\x0d\x1e\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x32\x39\x30\x39\x30\x37\x31\x36\x31\x30\x31\x32\x5a\x30\x0e\x31\x0c\x30\x0a\x06\x03\x55\x04\x03\x0c\x03\x6d\x69\x64\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\x55\xd0\x11\xf4\x93\xa2\x00\xd4\x58\x07\x7e\xcf\x01\x54\x81\xde\x1c\x7c\x4b\x0a\x31\xed\xdf\x44\x81\xc7\x3a\x3d\x76\x6e\x34\x0b\x28\x8d\x1c\xe0\xff\x2c\xf4\x8f\x63\xf5\xe5\xc5\xc4\xc9\x26\xcb\xbd\x46\x4e\xbd\xf8\xcd\x45\x56\xa0\xca\x7f\x7f\xb4\xd0\x10\xcd\xa3\x66\x30\x64\x30\x12\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x08\x30\x06\x01\x01\xff\x02\x01\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x01\x06\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x23\x22\x43\x3f\xf7\x5b\x0b\x24\x46\x88\x60\x2d\x58\x8a\x5c\x59\xe0\x7d\x38\x59\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x0e\x83\xd0\x63\xbd\x96\xc0\xf9\xf8\x26\x93\x0c\xf7\x20\x85\x3f\xc7\x89\x34\x15\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x48\x00\x30\x45\x02\x21\x00\xc8\x23\x6a\x85\x3e\xb8\xea\x06\x66\x9b\xf7\x2e\xfd\x5a\x4f\xa3\x6d\xe7\x61\x29\x17\xdd\x04\x72\xe3\x1e\x37\x40\xa9\x07\xe3\x1f\x02\x20\x5f\x29\xd8\x5d\x3c\x7f\xc4\xf4\x40\x86\x60\xce\x51\xdb\x50\x40\x82\x68\xfa\xa0\xaa\xb4\xa0\x62\x2b\x2f\xbb\x37\xd4\x4b\x15\x75";
    let root1 = "\x30\x82\x01\x66\x30\x82\x01\x0b\xa0\x03\x02\x01\x02\x02\x14\x5b\xdb\x6d\x36\xa5\x91\x3b\x54\x14\xa8\x69\xf1\xb1\xe9\x0b\x60\x9d\xef\x03\xaa\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x33\x36\x31\x32\x30\x39\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xdf\x25\xae\x2b\xcd\x77\x09\x08\x2d\x39\xb4\x4a\xcb\x2e\x6d\x97\x66\x7b\x33\x35\xd4\x7e\xfd\x50\xbe\x06\x7a\x51\x67\xfd\x63\xbc\xb5\xab\xe4\xbe\x20\xc0\x21\x2a\x6e\xb6\x4f\x3a\xe2\xbe\x69\x2f\x5a\x9d\x0d\x17\x83\x8e\x27\x71\x42\xfc\x0f\xa1\x85\x5c\xf3\xec\xa3\x45\x30\x43\x30\x12\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x08\x30\x06\x01\x01\xff\x02\x01\x01\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x01\x06\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x0e\x83\xd0\x63\xbd\x96\xc0\xf9\xf8\x26\x93\x0c\xf7\x20\x85\x3f\xc7\x89\x34\x15\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x49\x00\x30\x46\x02\x21\x00\xd9\xe2\x4c\xca\xdb\xf7\x7f\xca\xa6\xf8\x3b\xdb\xdf\xbd\xc6\x5d\xd2\x47\x6c\xa8\x73\x2c\x6c\xe8\x55\x48\x1d\x3a\xc0\x93\x9c\x35\x02\x21\x00\xb2\xea\x37\xc5\x86\x47\xaf\xed\x01\x0c\x74\x1d\x2d\xb7\x2e\x52\x25\x57\x6a\xf2\x26\x4a\x6b\xcc\xdc\xcb\xaf\x45\x61\x99\xd6\xae";
    let root0 = "\x30\x82\x01\x66\x30\x82\x01\x0b\xa0\x03\x02\x01\x02\x02\x14\x60\x73\x20\xe3\xa8\x51\xf0\x2a\x22\x73\xcc\x21\xad\x93\xbd\x65\xde\xbf\x6d\x0e\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x33\x36\x31\x32\x30\x39\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xdf\x25\xae\x2b\xcd\x77\x09\x08\x2d\x39\xb4\x4a\xcb\x2e\x6d\x97\x66\x7b\x33\x35\xd4\x7e\xfd\x50\xbe\x06\x7a\x51\x67\xfd\x63\xbc\xb5\xab\xe4\xbe\x20\xc0\x21\x2a\x6e\xb6\x4f\x3a\xe2\xbe\x69\x2f\x5a\x9d\x0d\x17\x83\x8e\x27\x71\x42\xfc\x0f\xa1\x85\x5c\xf3\xec\xa3\x45\x30\x43\x30\x12\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x08\x30\x06\x01\x01\xff\x02\x01\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x01\x06\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x0e\x83\xd0\x63\xbd\x96\xc0\xf9\xf8\x26\x93\x0c\xf7\x20\x85\x3f\xc7\x89\x34\x15\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x49\x00\x30\x46\x02\x21\x00\xd1\xcb\xc2\xba\x97\x8b\xab\x09\xdc\xb7\x90\xc3\x3e\x6d\x1c\x85\x1a\x33\x7e\xdb\x76\x7a\x03\x89\x1d\x52\x11\x47\x6b\x9b\x1e\x71\x02\x21\x00\xbe\x04\x83\xc0\x5e\xd6\x94\x76\x30\xc5\x29\x88\x9a\x5a\xb1\xf9\x2f\x6c\x75\xe9\x5e\x43\x26\x87\xfa\x33\x81\x4e\xeb\x81\xe9\x7c";
    let direct = "\x30\x82\x01\xe3\x30\x82\x01\x89\xa0\x03\x02\x01\x02\x02\x14\x39\x17\x89\xf8\x53\x4c\x57\xfe\x42\x78\x00\xeb\xeb\x60\xae\x61\x36\xbc\x73\xcc\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x72\x6f\x6f\x74\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x32\x37\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x6c\x65\x61\x66\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xae\xb3\x82\xaa\x32\xb4\xc6\x30\x22\x2b\x95\xa6\xbd\x9c\x87\xfc\xc4\x0c\x69\x66\xbe\x53\xde\xd1\x2c\xb5\xa9\x99\x76\x50\xcb\xe5\xcf\x9b\x72\xd2\xc6\xe4\x0d\x69\xed\x05\xb6\xa5\x4a\x9c\x08\x54\x46\x67\x4a\xde\x7d\x64\x7c\xec\xfa\xc9\xdd\xc9\xa5\xf8\xd5\x82\xa3\x81\xc2\x30\x81\xbf\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x05\xa0\x30\x13\x06\x03\x55\x1d\x25\x04\x0c\x30\x0a\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x01\x30\x4a\x06\x03\x55\x1d\x11\x04\x43\x30\x41\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x82\x16\x6b\x75\x62\x65\x72\x6e\x65\x74\x65\x73\x2e\x64\x65\x66\x61\x75\x6c\x74\x2e\x73\x76\x63\x87\x04\x7f\x00\x00\x01\x87\x04\x0a\x2b\x00\x01\x87\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x62\x60\x29\xfa\x14\xd8\xf5\x10\x89\x29\xbe\xed\xd0\xe0\xbb\xef\x73\x33\x2b\x9c\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x0e\x83\xd0\x63\xbd\x96\xc0\xf9\xf8\x26\x93\x0c\xf7\x20\x85\x3f\xc7\x89\x34\x15\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x48\x00\x30\x45\x02\x21\x00\xab\xb6\x74\x4c\xc2\xec\xb7\x95\x6d\x0a\x9d\x78\xf5\xcb\xce\x9b\x9f\x37\xfc\x5a\x18\x51\x0f\x03\x4a\x32\xbe\x0a\x95\x29\x99\x5e\x02\x20\x0e\xef\x63\xc6\x3c\xb8\x20\x20\xdc\x03\xb7\x7a\x49\x03\x60\x66\x89\x03\x80\x35\x4c\x26\x6d\x12\xf9\x22\x42\x60\x7e\x56\xb7\xce";
    let client = "\x30\x82\x01\xe2\x30\x82\x01\x88\xa0\x03\x02\x01\x02\x02\x14\x0f\x1d\x4b\xc0\xd6\x9e\x90\x75\x7b\x55\x48\x09\xca\x95\x80\xb2\x92\x3d\x65\xc8\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0e\x31\x0c\x30\x0a\x06\x03\x55\x04\x03\x0c\x03\x6d\x69\x64\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x32\x37\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x6c\x65\x61\x66\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xae\xb3\x82\xaa\x32\xb4\xc6\x30\x22\x2b\x95\xa6\xbd\x9c\x87\xfc\xc4\x0c\x69\x66\xbe\x53\xde\xd1\x2c\xb5\xa9\x99\x76\x50\xcb\xe5\xcf\x9b\x72\xd2\xc6\xe4\x0d\x69\xed\x05\xb6\xa5\x4a\x9c\x08\x54\x46\x67\x4a\xde\x7d\x64\x7c\xec\xfa\xc9\xdd\xc9\xa5\xf8\xd5\x82\xa3\x81\xc2\x30\x81\xbf\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x05\xa0\x30\x13\x06\x03\x55\x1d\x25\x04\x0c\x30\x0a\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x02\x30\x4a\x06\x03\x55\x1d\x11\x04\x43\x30\x41\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x82\x16\x6b\x75\x62\x65\x72\x6e\x65\x74\x65\x73\x2e\x64\x65\x66\x61\x75\x6c\x74\x2e\x73\x76\x63\x87\x04\x7f\x00\x00\x01\x87\x04\x0a\x2b\x00\x01\x87\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x62\x60\x29\xfa\x14\xd8\xf5\x10\x89\x29\xbe\xed\xd0\xe0\xbb\xef\x73\x33\x2b\x9c\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x23\x22\x43\x3f\xf7\x5b\x0b\x24\x46\x88\x60\x2d\x58\x8a\x5c\x59\xe0\x7d\x38\x59\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x48\x00\x30\x45\x02\x21\x00\xf2\x4e\xfe\x60\x7b\x17\x53\x0e\xcd\xd1\x29\x13\x22\x87\xb1\x81\x59\x88\x65\x2e\x6e\x59\x53\x2f\x01\x5e\xa8\x82\xf4\x23\x1f\x27\x02\x20\x6e\xa3\x80\x59\x61\x9a\x76\x09\xf0\xa4\xc4\x69\xc8\x1b\x0e\x99\x7a\x6c\x45\x1c\xab\xe7\xc1\x43\x0a\xc7\x5d\xa2\x9b\x31\xa3\xf6";
    let wrongusage = "\x30\x82\x01\xe1\x30\x82\x01\x88\xa0\x03\x02\x01\x02\x02\x14\x66\x50\x20\x20\x50\x7f\x70\x52\x57\x23\x0b\x4c\xb8\x19\xf2\x54\x19\x30\xe4\xc5\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x30\x0e\x31\x0c\x30\x0a\x06\x03\x55\x04\x03\x0c\x03\x6d\x69\x64\x30\x1e\x17\x0d\x32\x36\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x17\x0d\x32\x37\x31\x32\x31\x32\x31\x36\x31\x30\x31\x32\x5a\x30\x0f\x31\x0d\x30\x0b\x06\x03\x55\x04\x03\x0c\x04\x6c\x65\x61\x66\x30\x59\x30\x13\x06\x07\x2a\x86\x48\xce\x3d\x02\x01\x06\x08\x2a\x86\x48\xce\x3d\x03\x01\x07\x03\x42\x00\x04\xae\xb3\x82\xaa\x32\xb4\xc6\x30\x22\x2b\x95\xa6\xbd\x9c\x87\xfc\xc4\x0c\x69\x66\xbe\x53\xde\xd1\x2c\xb5\xa9\x99\x76\x50\xcb\xe5\xcf\x9b\x72\xd2\xc6\xe4\x0d\x69\xed\x05\xb6\xa5\x4a\x9c\x08\x54\x46\x67\x4a\xde\x7d\x64\x7c\xec\xfa\xc9\xdd\xc9\xa5\xf8\xd5\x82\xa3\x81\xc2\x30\x81\xbf\x30\x0c\x06\x03\x55\x1d\x13\x01\x01\xff\x04\x02\x30\x00\x30\x0e\x06\x03\x55\x1d\x0f\x01\x01\xff\x04\x04\x03\x02\x05\x20\x30\x13\x06\x03\x55\x1d\x25\x04\x0c\x30\x0a\x06\x08\x2b\x06\x01\x05\x05\x07\x03\x01\x30\x4a\x06\x03\x55\x1d\x11\x04\x43\x30\x41\x82\x09\x6c\x6f\x63\x61\x6c\x68\x6f\x73\x74\x82\x16\x6b\x75\x62\x65\x72\x6e\x65\x74\x65\x73\x2e\x64\x65\x66\x61\x75\x6c\x74\x2e\x73\x76\x63\x87\x04\x7f\x00\x00\x01\x87\x04\x0a\x2b\x00\x01\x87\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x30\x1d\x06\x03\x55\x1d\x0e\x04\x16\x04\x14\x62\x60\x29\xfa\x14\xd8\xf5\x10\x89\x29\xbe\xed\xd0\xe0\xbb\xef\x73\x33\x2b\x9c\x30\x1f\x06\x03\x55\x1d\x23\x04\x18\x30\x16\x80\x14\x23\x22\x43\x3f\xf7\x5b\x0b\x24\x46\x88\x60\x2d\x58\x8a\x5c\x59\xe0\x7d\x38\x59\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02\x03\x47\x00\x30\x44\x02\x20\x6a\x4d\xb1\xd1\xc6\x6f\x66\xdf\x6e\xdb\xe3\x82\x86\xc8\x22\xa4\xf6\xa5\xde\xb6\x15\x9d\xa2\x97\xec\x7c\x11\x64\xb8\xe3\xf0\x6a\x02\x20\x60\x6e\xfc\x53\xb7\xd0\x01\xe7\x82\x7a\xe2\x7e\xf3\xb4\xe2\x16\xb8\x1d\x9c\xb6\x7f\x66\x49\x03\xda\x55\x52\xa3\xe1\x11\x1b\x22";
    let point = "\x04\xae\xb3\x82\xaa\x32\xb4\xc6\x30\x22\x2b\x95\xa6\xbd\x9c\x87\xfc\xc4\x0c\x69\x66\xbe\x53\xde\xd1\x2c\xb5\xa9\x99\x76\x50\xcb\xe5\xcf\x9b\x72\xd2\xc6\xe4\x0d\x69\xed\x05\xb6\xa5\x4a\x9c\x08\x54\x46\x67\x4a\xde\x7d\x64\x7c\xec\xfa\xc9\xdd\xc9\xa5\xf8\xd5\x82";
    var xkey: u8[65] = [0; 65];
    for host in ["localhost", "kubernetes.default.svc", "127.0.0.1", "10.43.0.1"] {
        assert(balance_crypto_x509::validate_p256(leaf, mid, root1, host, 20270101000000, xkey) && xkey[..] == point);
        assert(balance_crypto_x509::validate_p256(direct, "", root0, host, 20270101000000, xkey));
    }
    assert(!balance_crypto_x509::validate_p256(client, mid, root1, "localhost", 20270101000000, xkey));
    assert(!balance_crypto_x509::validate_p256(wrongusage, mid, root1, "localhost", 20270101000000, xkey));
    assert(!balance_crypto_x509::validate_p256(leaf, mid, root0, "localhost", 20270101000000, xkey));
    assert(!balance_crypto_x509::validate_p256(leaf, mid, root1, "localhost", 20270229000000, xkey));
    for i in leaf.len { assert(!balance_crypto_x509::validate_p256(leaf[..i], mid, root1, "localhost", 20270101000000, xkey)); }
    var gt_sp = balance_crypto_x509::Span { 0, 0, 17 };
    assert(balance_crypto_x509::cert_time("\x18\x0f20550101000000Z", gt_sp) == 20550101000000);
    var entries = str("");
    entries.push(0); balance_crypto_tls::put16(entries, leaf.len); entries.append(leaf); balance_crypto_tls::put16(entries, 0);
    entries.push(0); balance_crypto_tls::put16(entries, mid.len); entries.append(mid); balance_crypto_tls::put16(entries, 0);
    entries.push(0); balance_crypto_tls::put16(entries, root1.len); entries.append(root1); balance_crypto_tls::put16(entries, 0);
    assert(balance_crypto_tls::server_path(entries, root1, "localhost", 20270101000000, 0x0403, xkey));
    assert(!balance_crypto_tls::server_path(entries, root1, "localhost", 20270101000000, 0x0999, xkey));
    var tr_ed = str("sf"); var pr_ed = str("");
    assert(balance_crypto_tls::client_proof(ED_CERT, ED_SEED, tr_ed, pr_ed));
    assert(!balance_crypto_tls::client_proof(example_leaf, ED_SEED, tr_ed, pr_ed));
    assert(!balance_crypto_tls::requests_scheme("", 0x0101));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x0b\x00\x00\x09\x00\x0d\x00\x04\x00\x02\x08\x07", 0x0403));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x0b\x00\x00\x09\x00\x63\x00\x04\x00\x02\x08\x07", 0x0807));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x13\x00\x00\x11\x00\x0d\x00\x04\x00\x02\x08\x07\x00\x0d\x00\x04\x00\x02\x08\x07", 0x0807));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x10\x00\x00\x0e\x00\x0d\x00\x04\x00\x02\x08\x07\x00\x05\x00\x01x", 0x0807));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x12\x00\x00\x10\x00\x0d\x00\x04\x00\x02\x08\x07\x00\x2f\x00\x03\x00\x01x", 0x0807));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x14\x00\x00\x12\x00\x0d\x00\x04\x00\x02\x08\x07\x00\x2f\x00\x05\x00\x03\x00\x00x", 0x0807));
    assert(!balance_crypto_tls::requests_scheme("\x0d\x00\x00\x0d\x00\x00\x0b\x00\x0d\x00\x04\x00\x02\x08\x07\x00\x05", 0x0807));
    assert(balance_crypto_tls::extensions_ok("\x08\0\0\x0a\0\x08\0\x0a\0\x04\0\x02\0\x1d", false));
    assert(!balance_crypto_tls::extensions_ok("\x08\0\0\x0a\0\x08\0\x0a\0\x04\0\x04\0\x1d", false));
    for tmode in ["--tls-ed", "--tls-p256", "--tls-p256-bad", "--tls-bad", "--tls-proxy", "--tls-proxy-huge"] {
        let probe = net::listen_tcp("127.0.0.1", 0); assert(probe > 0); let bport = net::local_port(probe); net::close(probe);
        let ch = proc_spawn_ex(str("k\0run\0tests/e2e.k\0--\0", tmode, "\0", bport, "\0\0"), "", "", true, "", false, true); assert(ch > 0);
        var rdy = str("");
        for tk in 200 { if (proc_poll(ch, 20) & 2) != 0 { let rn = proc_read_err(ch, rdy, 64); if rn > 0 && find(rdy, "READY") >= 0 { break; } } }
        if tmode == "--tls-proxy-huge" {
            var ag = rpc_balance::Agent { .. };
            var hrt = balance_proxy::Route { .. }; hrt.scheme = "https"; hrt.host = "127.0.0.1"; hrt.port = bport;
            assert(rpc_balance::install_route(ag, hrt, CA_DER));
            let tgt = rpc_balance::Address { "10.0.0.1", 6443 };
            var sess = rpc_balance::Session { .. };
            assert(rpc_balance::proxy_connect(ag.supervisor, tgt, 3000, clock_ns() + 3000000000, sess) == -1);
            var o0 = str(""); assert(rpc_balance::proxy_record(sess, "", o0) == -1);
            let lp = net::listen_tcp("127.0.0.1", 0); assert(lp > 0); defer net::close(lp);
            let c1, c2 = pair(lp); defer net::close(c1); defer net::close(c2);
            assert(net::write_all(c1, "x"));
            assert(net::poll_read(c2, 500) != 0);
            var su = rpc_balance::Session { client: c2, .. }; su.tls.tx.live = true; su.tls.tx.seq = 0xffffffffffffffff;
            assert(rpc_balance::proxy_up(su, c1) == -1);
            proc_wait(ch); proc_close(ch);
            continue;
        }
        if tmode == "--tls-proxy" {
            // Exercise rpc_balance HTTPS CONNECT proxy path end-to-end!
            var ag = rpc_balance::Agent { .. };
            var hrt = balance_proxy::Route { .. }; hrt.scheme = "https"; hrt.host = "127.0.0.1"; hrt.port = bport;
            assert(!rpc_balance::install_route(ag, hrt, "short"));
            assert(rpc_balance::install_route(ag, hrt, CA_DER));
            let tgt = rpc_balance::Address { "10.0.0.1", 6443 };
            assert(rpc_balance::configure(ag.supervisor, [tgt], tgt));
            let lp = net::listen_tcp("127.0.0.1", 0); assert(lp > 0); defer net::close(lp);
            let c_cli, c_srv = pair(lp); defer net::close(c_cli); defer net::close(c_srv);
            var sess = rpc_balance::Session { client: c_srv, .. };
            let bfd = rpc_balance::proxy_connect(ag.supervisor, tgt, 3000, clock_ns() + 3000000000, sess);
            assert(bfd > 0); defer net::close(bfd);
            assert(net::write_all(c_cli, "hi") && net::shutdown_write(c_cli));
            var done = false;
            for step in 500 {
                let st = rpc_balance::service_https(sess, bfd);
                if st == 2 { done = true; break; }
                assert(st >= 0);
                sleep_ms(2);
            }
            assert(done);
            var got_ok = str(""); check(c_cli, "ok");
            proc_wait(ch); proc_close(ch);
            continue;
        }
        let fd = net::connect_tcp("127.0.0.1", bport, 2000); assert(fd > 0);
        assert(net::set_timeout(fd, 2000, 2000));
        var chan = balance_crypto_tls::Channel { .. };
        if tmode == "--tls-ed" {
            assert(balance_crypto_tls::mutual_h2(fd, "localhost", ED_PUB, 20270101000000, example_leaf, example_key, chan));
        } else if tmode == "--tls-p256" {
            assert(balance_crypto_tls::handshake(fd, "localhost", CA_DER, 20270101000000, chan));
        } else {
            let tr_bad = if tmode == "--tls-p256-bad" { CA_DER } else { ED_PUB };
            assert(!balance_crypto_tls::handshake(fd, "localhost", tr_bad, 20270101000000, chan));
        }
        balance_crypto_tls::reset(chan); net::close(fd); proc_wait(ch); proc_close(ch);
    }

    // 4. rpc_balance remaining small branches: balance_diagnostic(5,7,9), wake_at, default_address empty, weighted ticket loop
    assert(rpc_balance::balance_diagnostic(5) == "deadline exceeded");
    assert(rpc_balance::balance_diagnostic(7) == "connection capacity exhausted");
    assert(rpc_balance::balance_diagnostic(9) == "transport failure");
    var empty_sup = rpc_balance::Supervisor { .. };
    assert(rpc_balance::default_address(empty_sup).port == 0);
    var wag = rpc_balance::Agent { .. };
    wag.fallback = rpc_balance::Address { "127.0.0.1", 6443 };
    wag.now = 100; wag.poll_at = 500; wag.size = 1; wag.due = 300;
    wag.links[0].addr = rpc_balance::Address { "127.0.0.1", 6444 }; wag.links[0].retry_at = 200;
    assert(rpc_balance::wake_at(wag) == 200);
    // Weighted pick across multiple healthy servers (hits line 434 ticket loop!)
    var wsup = rpc_balance::Supervisor { weighted: true, .. };
    let wl = net::listen_tcp("127.0.0.1", 0); assert(wl > 0); defer net::close(wl);
    let wa = local(wl);
    let wms = [rpc_balance::Address { "127.0.0.1", wa.port }, rpc_balance::Address { "127.0.0.2", wa.port }, rpc_balance::Address { "127.0.0.3", wa.port }, rpc_balance::Address { "127.0.0.4", wa.port }];
    assert(rpc_balance::configure(wsup, wms, wa));
    for i in 4 { let sid = wsup.servers[i].id; assert(rpc_balance::health(wsup, sid, 2) && rpc_balance::health(wsup, sid, 2)); }
    var ord: i64[65] = [0; 65]; var wr = rng { 7 };
    for t in 16 { let _ = rpc_balance::dial_order(wsup, ord, wr); }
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
