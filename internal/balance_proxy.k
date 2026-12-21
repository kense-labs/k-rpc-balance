namespace balance_proxy;
import net;
import std;
import .balance_ip;
import os;
struct Route { scheme: u8[..8] = "", host: u8[..253] = "", port: i64 = 0 }
inline fn proxy_diagnostic(rc: i64) -> const u8[:] {
    if rc == 0 { return "ok"; } if rc == 1 { return "invalid destination"; } if rc == 2 { return "invalid proxy endpoint"; } return "invalid exclusion";
}
inline fn lower(s: const u8[:]) -> u8[>..] {
    var v = str(""); for c in s { v.push(if c >= 65 && c <= 90 { c + 32 } else { c }); } return v;
}
fn dns(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 253 || s[0] == 46 || ends_with(s, ".") { return false; }
    var numeric = true;
    for part in split(s, 46) {
        if part.len == 0 || part.len > 63 || part[0] == 45 || part[part.len - 1] == 45 { return false; }
        for c in part { if c >= 48 && c <= 57 { continue; } numeric = false; if !(c >= 97 && c <= 122) && c != 45 { return false; } }
    }
    return !numeric;
}
inline fn port_number(raw: const u8[:]) -> i64 {
    if raw.len == 0 || raw.len > 5 { return -1; } var v = 0; for c in raw { if c < 48 || c > 57 { return -1; } v = v * 10 + c - 48; }
    if v == 0 || v > 65535 { return -1; } return v;
}
fn endpoint(s: const u8[:], fallback: i64, out: Route&) -> bool {
    if s.len == 0 || s.len > 263 { return false; }
    var ip: u8[16] = [0; 16]; var host = str(""); var port = fallback;
    if s[0] == 91 {
        let end = find(s, "]"); if end < 2 || balance_ip::parse(s[1..end], ip) != 16 { return false; } host.append(s[1..end]);
        if end + 1 < s.len { if s[end + 1] != 58 { return false; } port = port_number(s[end + 2..]); }
    } else {
        let name, p, has = split_once(s, 58); host.append(name); if has { port = port_number(p); }
        if ends_with(host, ".") { host.pop(); }
        if balance_ip::parse(host, ip) != 4 && !dns(host) { return false; }
    }
    if port < 0 { return false; } out.host = host; out.port = port; return true;
}
fn rule(raw: const u8[:], dest: const Route&) -> i64 {
    if raw[..] == "*" { return 1; }
    var ip: u8[16] = [0; 16]; var target: u8[16] = [0; 16]; let family = balance_ip::parse(dest.host, target);
    if contains(raw, 47) {
        let base, mask, has = split_once(raw, 47); let n = balance_ip::parse(base, ip);
        if n == 0 || mask.len == 0 || mask.len > 3 { return -1; }
        var width = 0; for c in mask { if c < 48 || c > 57 { return -1; } width = width * 10 + c - 48; }
        if width > 8 * n { return -1; }
        return if balance_ip::contains_ip(raw, dest.host) { 1 } else { 0 };
    }
    var item = Route { .. }; let skip = if starts_with(raw, "*.") { 2 } else { if starts_with(raw, ".") { 1 } else { 0 } };
    if balance_ip::parse(raw, ip) == 16 { item.host = raw; } else if !endpoint(raw[skip..], 0, item) { return -1; }
    if item.port != 0 && item.port != dest.port { return 0; }
    let kind = balance_ip::parse(item.host, ip);
    if kind != 0 || family != 0 {
        if skip != 0 || kind != family { return 0; }
        for i in kind { if ip[i] != target[i] { return 0; } } return 1;
    }
    if skip == 0 && item.host[..] == dest.host[..] { return 1; }
    let ending = str(".", item.host); return if ends_with(dest.host, ending) { 1 } else { 0 };
}
fn select_proxy(url: const u8[:], enabled: bool, http: const u8[:], https: const u8[:], exclude: const u8[:], out: Route&) -> i64 {
    if url.len > 8192 || exclude.len > 16384 { return 1; }
    for c in url { if c <= 32 || c == 127 || c == 92 { return 1; } }
    let scheme, rest, ok = split_once(url, "://"); if !ok || (scheme != "https" && scheme != "http") { return 1; }
    var end = 0; while end < rest.len && rest[end] != 47 && rest[end] != 63 && rest[end] != 35 { end += 1; }
    var dest = Route { .. }; if !endpoint(lower(rest[0..end]), if scheme == "https" { 443 } else { 80 }, dest) { return 1; }
    let proxy = if scheme == "https" { https } else { http };
    var bypass = !enabled || proxy.len == 0 || dest.host[..] == "localhost" || balance_ip::contains_ip("127.0.0.0/8", dest.host) || balance_ip::contains_ip("::1/128", dest.host);
    if !bypass {
        for part in split(exclude, 44) {
            let token = lower(trim(part)); if token.len == 0 { continue; }
            let verdict = rule(token, dest); if verdict < 0 { return 3; } if verdict == 1 { bypass = true; }
        }
    }
    if bypass { out = Route { .. }; return 0; }
    if proxy.len > 280 { return 2; }
    let proto, authority, given = split_once(proxy, "://"); let kind = if given { proto } else { "http" };
    if kind != "http" && kind != "https" && kind != "socks5" { return 2; }
    let port = if kind == "https" { 443 } else { if kind == "http" { 80 } else { 1080 } };
    var selected = Route { .. }; if !endpoint(lower(if given { authority } else { proxy }), port, selected) { return 2; }
    selected.scheme = kind; out = selected; return 0;
}
inline fn setting(upper: const u8[:], small: const u8[:]) -> u8[>..] {
    var v = str(""); if !env(upper, v) || v.len == 0 { let exists = env(small, v); } return v;
}
fn agent_proxy(url: const u8[:], out: Route&) -> i64 {
    var flag = str(""); let set = env("K3S_AGENT_HTTP_PROXY_ALLOWED", flag); let v = lower(flag);
    return select_proxy(url, set && (v[..] == "true" || v[..] == "t" || v[..] == "1"), setting("HTTP_PROXY", "http_proxy"), setting("HTTPS_PROXY", "https_proxy"), setting("NO_PROXY", "no_proxy"), out);
}

// The configured server selects the route once. Supervisor endpoints may change.
fn connect_request(address: const u8[:]) -> u8[>..] {
    var dst = Route { .. };
    if address.len > 263 || !endpoint(lower(address), 0, dst) || dst.port == 0 { return str(""); }
    var authority = str(dst.host);
    if contains(dst.host, 58) { authority = str("[", dst.host, "]"); }
    authority.append(str(":", dst.port));
    return str("CONNECT ", authority, " HTTP/1.1\r\nHost: ", authority, "\r\n\r\n");
}

fn connect_ok(header: const u8[:]) -> bool {
    if header.len > 16384 || find(header, "\r\n\r\n") != header.len - 4 { return false; }
    let line, fields, found = split_once(header, "\r\n");
    if !found || !(starts_with(line, "HTTP/1.1 ") || starts_with(line, "HTTP/1.0 ")) { return false; }
    if line.len < 12 || line[9..12] != "200" || (line.len > 12 && line[12] != 32) { return false; }
    for c in line { if (c < 32 && c != 9) || c == 127 { return false; } }
    for field in split(fields, "\r\n") {
        if field.len == 0 { continue; }
        let name, value, ok = split_once(field, 58);
        if !ok || name.len == 0 { return false; }
        for c in name {
            if !(c >= 65 && c <= 90) && !(c >= 97 && c <= 122) && !(c >= 48 && c <= 57) && !contains("!#$%&'*+-.^_|\x60~", c) { return false; }
        }
        for c in value { if (c < 32 && c != 9) || c == 127 { return false; } }
    }
    return true;
}

fn socks_request(address: const u8[:]) -> u8[>..] {
    var dst = Route { .. };
    if address.len > 263 || !endpoint(lower(address), 0, dst) || dst.port == 0 { return str(""); }
    var ip: u8[16] = [0; 16]; let n = balance_ip::parse(dst.host, ip);
    var request = str("\x05\x01\x00");
    if n == 0 {
        request.push(3); request.push(dst.host.len as u8); request.append(dst.host);
    } else {
        if n == 4 { request.push(1); } else { request.push(4); }
        request.append(ip[..n]);
    }
    request.push((dst.port >> 8) as u8); request.push((dst.port & 255) as u8);
    return request;
}

// Return the next exact read boundary, or -1 for a rejected reply.
fn socks_boundary(reply: const u8[:]) -> i64 {
    if reply.len < 4 { return 4; }
    if reply[0] != 5 || reply[1] != 0 || reply[2] != 0 { return -1; }
    if reply[3] == 1 { return 10; }
    if reply[3] == 4 { return 22; }
    if reply[3] != 3 { return -1; }
    if reply.len < 5 { return 5; }
    if reply[4] == 0 { return -1; }
    return 7 + (reply[4] as i64);
}

fn receive_until(fd: i64, data: u8[>..]&, size: i64, deadline: i64) -> bool {
    while data.len < size {
        let left = deadline - clock_ns();
        if left <= 0 { return false; }
        let n = net::read_some(fd, data, size - data.len);
        if n == -2 {
            if net::poll_read(fd, ((left + 999999) / 1000000) as i32) <= 0 { return false; }
        } else if n <= 0 { return false; }
    }
    return data.len == size && clock_ns() < deadline;
}

fn socks_connect(fd: i64, request: const u8[:], deadline: i64) -> bool {
    var method = str(""); var reply = str("");
    if !send_until(fd, "\x05\x01\x00", deadline) || !receive_until(fd, method, 2, deadline) || method != "\x05\x00" { return false; }
    if !send_until(fd, request, deadline) { return false; }
    loop {
        let size = socks_boundary(reply);
        if size < 0 { return false; }
        if reply.len == size { return true; }
        if !receive_until(fd, reply, size, deadline) { return false; }
    }
}

fn send_until(fd: i64, request: const u8[:], deadline: i64) -> bool {
    var offset = 0;
    while offset < request.len {
        if clock_ns() >= deadline { return false; }
        let n = net::write_some(fd, request[offset..]);
        if n < 0 { return false; }
        if n == 0 { sleep_ms(1); }
        offset += n;
    }
    return true;
}
fn negotiate(fd: i64, request: const u8[:], deadline: i64) -> bool {
    if !send_until(fd, request, deadline) { return false; }
    // Read exactly through the terminator. The next byte belongs to TLS.
    var header = str("");
    while header.len < 16384 {
        let left = deadline - clock_ns();
        if left <= 0 { return false; }
        let n = net::read_some(fd, header, 1);
        if n == -2 {
            if net::poll_read(fd, ((left + 999999) / 1000000) as i32) <= 0 { return false; }
            continue;
        }
        if n != 1 { return false; }
        if ends_with(header, "\r\n\r\n") { return clock_ns() < deadline && connect_ok(header); }
    }
    return false;
}

fn dial_supervisor(route: const Route&, address: const u8[:], ms: i64 = 10000) -> i64 {
    if ms < 1 || ms > 2147483647 { return -1; }
    let socks = route.scheme[..] == "socks5";
    let request = if socks { socks_request(address) } else { connect_request(address) };
    if request.len == 0 { return -1; }
    var dst = Route { .. };
    if !endpoint(lower(address), 0, dst) { return -1; }
    let direct = route.scheme.len == 0 && route.port == 0 && route.host.len == 0;
    if !direct {
        if (!socks && route.scheme[..] != "http") || route.port < 1 || route.port > 65535 { return -1; }
        var ip: u8[16] = [0; 16];
        if balance_ip::parse(route.host, ip) == 0 && !dns(route.host) { return -1; }
        dst = route;
    }
    let deadline = clock_ns() + ms * 1000000;
    let fd = net::connect_tcp(dst.host, dst.port as i32, ms as i32);
    if fd <= 0 { return -1; }
    if clock_ns() >= deadline || (!direct && !(if socks { socks_connect(fd, request, deadline) } else { negotiate(fd, request, deadline) })) {
        net::close(fd); return -1;
    }
    return fd;
}
