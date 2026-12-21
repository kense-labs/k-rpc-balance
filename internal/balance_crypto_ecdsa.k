namespace balance_crypto_ecdsa;
import std;
import .balance_modular;
import .balance_digest_sha2;
struct Point { x: balance_modular::Num = balance_modular::Num { .. }, y: balance_modular::Num = balance_modular::Num { .. }, z: balance_modular::Num = balance_modular::Num { .. } }
struct PublicKey { point: Point = Point { .. }, active: bool = false }
inline fn ecdsa_diagnostic(rc: i64) -> const u8[:] { if rc == 0 { return "ok"; } if rc == 1 { return "invalid P-256 public key"; } if rc == 2 { return "unsupported algorithm"; } if rc == 3 { return "invalid signature encoding"; } return "signature mismatch"; }
inline fn prime() -> balance_modular::Field { return balance_modular::field("\xff\xff\xff\xff\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff"); }
inline fn order() -> balance_modular::Field { return balance_modular::field("\xff\xff\xff\xff\x00\x00\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xbc\xe6\xfa\xad\xa7\x17\x9e\x84\xf3\xb9\xca\xc2\xfc\x63\x25\x51"); }
inline fn base(f: const balance_modular::Field&) -> Point {
    return Point { x: balance_modular::enter(f, balance_modular::load("\x6b\x17\xd1\xf2\xe1\x2c\x42\x47\xf8\xbc\xe6\xe5\x63\xa4\x40\xf2\x77\x03\x7d\x81\x2d\xeb\x33\xa0\xf4\xa1\x39\x45\xd8\x98\xc2\x96")), y: balance_modular::enter(f, balance_modular::load("\x4f\xe3\x42\xe2\xfe\x1a\x7f\x9b\x8e\xe7\xeb\x4a\x7c\x0f\x9e\x16\x2b\xce\x33\x57\x6b\x31\x5e\xce\xcb\xb6\x40\x68\x37\xbf\x51\xf5")), z: f.one };
}
inline fn twice(f: const balance_modular::Field&, a: balance_modular::Num) -> balance_modular::Num { return balance_modular::add(f, a, a); }
inline fn square(f: const balance_modular::Field&, a: balance_modular::Num) -> balance_modular::Num { return balance_modular::mul(f, a, a); }
inline fn inverse(f: const balance_modular::Field&, a: balance_modular::Num) -> balance_modular::Num {
    let exp = balance_modular::sub_raw(f.modulus, balance_modular::small(2), 8); return balance_modular::power(f, a, exp, 256);
}
// Jacobian point doubling for a = -3.
fn double_point(f: const balance_modular::Field&, p: Point) -> Point {
    if balance_modular::zero(p.z, 8) || balance_modular::zero(p.y, 8) { return Point { .. }; }
    let delta = square(f, p.z); let gamma = square(f, p.y); let beta = balance_modular::mul(f, p.x, gamma);
    let factor = balance_modular::mul(f, balance_modular::sub(f, p.x, delta), balance_modular::add(f, p.x, delta));
    let alpha = balance_modular::add(f, twice(f, factor), factor);
    let four = twice(f, twice(f, beta)); let x = balance_modular::sub(f, square(f, alpha), twice(f, four));
    let z = twice(f, balance_modular::mul(f, p.y, p.z));
    let y = balance_modular::sub(f, balance_modular::mul(f, alpha, balance_modular::sub(f, four, x)), twice(f, twice(f, twice(f, square(f, gamma)))));
    return Point { x: x, y: y, z: z };
}
// The second operand has affine coordinates (z = 1).
fn plus(f: const balance_modular::Field&, p: Point, q: Point) -> Point {
    if balance_modular::zero(p.z, 8) { return q; }
    let zz = square(f, p.z);
    let h = balance_modular::sub(f, balance_modular::mul(f, q.x, zz), p.x);
    let r = balance_modular::sub(f, balance_modular::mul(f, q.y, balance_modular::mul(f, p.z, zz)), p.y);
    if balance_modular::zero(h, 8) { if balance_modular::zero(r, 8) { return double_point(f, p); } return Point { .. }; }
    let hh = square(f, h); let hhh = balance_modular::mul(f, h, hh); let v = balance_modular::mul(f, p.x, hh);
    let x = balance_modular::sub(f, balance_modular::sub(f, square(f, r), hhh), twice(f, v));
    let y = balance_modular::sub(f, balance_modular::mul(f, r, balance_modular::sub(f, v, x)), balance_modular::mul(f, p.y, hhh));
    return Point { x: x, y: y, z: balance_modular::mul(f, p.z, h) };
}
inline fn release(key: PublicKey&) { key = PublicKey { .. }; }
fn init(key: PublicKey&, encoded: const u8[:]) -> i64 {
    if encoded.len != 65 || encoded[0] != 4 { return 1; }
    let f = prime(); let x = balance_modular::load(encoded[1..33]); let y = balance_modular::load(encoded[33..]);
    if balance_modular::cmp(x, f.modulus, 8) >= 0 || balance_modular::cmp(y, f.modulus, 8) >= 0 { return 1; }
    let a = balance_modular::enter(f, x); let b = balance_modular::enter(f, y); let coef = balance_modular::enter(f, balance_modular::load("\x5a\xc6\x35\xd8\xaa\x3a\x93\xe7\xb3\xeb\xbd\x55\x76\x98\x86\xbc\x65\x1d\x06\xb0\xcc\x53\xb0\xf6\x3b\xce\x3c\x3e\x27\xd2\x60\x4b"));
    let cube = balance_modular::mul(f, square(f, a), a); let rhs = balance_modular::add(f, balance_modular::sub(f, cube, balance_modular::add(f, twice(f, a), a)), coef);
    if balance_modular::cmp(square(f, b), rhs, 8) != 0 { return 1; }
    key = PublicKey { point: Point { x: a, y: b, z: f.one }, active: true }; return 0;
}
fn integer(s: const u8[:], p: i64&, value: balance_modular::Num&) -> bool {
    if s.len - p < 3 || s[p] != 2 { return false; } let size = s[p + 1] as i64; p += 2;
    if size < 1 || size > 33 || size > s.len - p || s[p] >= 128 { return false; }
    let end = p + size; if s[p] == 0 && size > 1 { if s[p + 1] < 128 { return false; } p += 1; }
    if end - p > 32 { return false; } value = balance_modular::load(s[p..end]); p = end; return true;
}
fn verify_ecdsa(key: const PublicKey&, algorithm: const u8[:], message: const u8[:], signature: const u8[:]) -> i64 {
    if !key.active { return 1; }
    var r = balance_modular::Num { .. }; var s = balance_modular::Num { .. };
    if algorithm == "ES256" {
        if signature.len != 64 { return 3; } r = balance_modular::load(signature[0..32]); s = balance_modular::load(signature[32..]);
    } else if algorithm == "ECDSA-P256-SHA256-DER" {
        if signature.len < 8 || signature.len > 72 || signature[0] != 48 || signature[1] != signature.len - 2 { return 3; }
        var p = 2; if !integer(signature, p, r) || !integer(signature, p, s) || p != signature.len { return 3; }
    } else { return 2; }
    let n = order(); if balance_modular::zero(r, 8) || balance_modular::zero(s, 8) || balance_modular::cmp(r, n.modulus, 8) >= 0 || balance_modular::cmp(s, n.modulus, 8) >= 0 { return 3; }
    let hash = balance_digest_sha2::sha256(message); var z = balance_modular::load(hash);
    if balance_modular::cmp(z, n.modulus, 8) >= 0 { z = balance_modular::sub_raw(z, n.modulus, 8); }
    let w = inverse(n, balance_modular::enter(n, s)); let a = balance_modular::mul(n, w, z); let b = balance_modular::mul(n, w, r);
    let f = prime(); let g = base(f); var sum = Point { .. };
    for i in 256 {
        sum = double_point(f, sum); if balance_modular::bit(a, 255 - i) { sum = plus(f, sum, g); } if balance_modular::bit(b, 255 - i) { sum = plus(f, sum, key.point); }
    }
    if balance_modular::zero(sum.z, 8) { return 4; }
    var x = balance_modular::leave(f, balance_modular::mul(f, sum.x, inverse(f, square(f, sum.z))));
    if balance_modular::cmp(x, n.modulus, 8) >= 0 { x = balance_modular::sub_raw(x, n.modulus, 8); }
    return if balance_modular::cmp(x, r, 8) == 0 { 0 } else { 4 };
}

// RFC 6979 section 3.2 with qlen = hlen = 256.
fn mac256(key: const u8[:], data: const u8[:]) -> u8[32] {
    assert(key.len == 32);
    var inner: u8[64] = [54; 64];
    var outer: u8[64] = [92; 64];
    for i in 32 { inner[i] ^= key[i]; outer[i] ^= key[i]; }
    var h = balance_digest_sha2::sha256_init();
    balance_digest_sha2::sha256_update(h, inner);
    balance_digest_sha2::sha256_update(h, data);
    let mid = balance_digest_sha2::sha256_final(h);
    var g = balance_digest_sha2::sha256_init();
    balance_digest_sha2::sha256_update(g, outer);
    balance_digest_sha2::sha256_update(g, mid);
    return balance_digest_sha2::sha256_final(g);
}
inline fn reduce_order(n: const balance_modular::Field&, x: balance_modular::Num) -> balance_modular::Num {
    if balance_modular::cmp(x, n.modulus, 8) >= 0 { return balance_modular::sub_raw(x, n.modulus, 8); }
    return x;
}
fn select_num(a: balance_modular::Num, b: balance_modular::Num, mask: u64) -> balance_modular::Num {
    var out = a;
    for i in 8 { out.w[i] ^= (a.w[i] ^ b.w[i]) & mask; }
    return out;
}
fn times_base(f: const balance_modular::Field&, scalar: balance_modular::Num) -> Point {
    let generator = base(f);
    var p = Point { .. };
    for j in 256 {
        let bit = 255 - j;
        let mask = ((scalar.w[bit / 32] >> (bit % 32)) & 1) * balance_modular::MASK;
        let doubled = double_point(f, p);
        let added = plus(f, doubled, generator);
        p = Point { select_num(doubled.x, added.x, mask), select_num(doubled.y, added.y, mask), select_num(doubled.z, added.z, mask) };
    }
    return p;
}
fn der_int(bytes: const u8[:], out: u8[>..]&) {
    var first = 0;
    while first + 1 < bytes.len && bytes[first] == 0 { first += 1; }
    let padded = bytes[first] >= 128;
    out.push(2);
    out.push((bytes.len - first + (if padded { 1 } else { 0 })) as u8);
    if padded { out.push(0); }
    out.append(bytes[first..]);
}
inline fn sign_p256(secret: const u8[:], point: const u8[:], message: const u8[:], out: u8[>..]&) -> bool {
    return sign_p256_drbg(secret, point, message, 0, out);
}
fn sign_p256_drbg(secret: const u8[:], point: const u8[:], message: const u8[:], skip: i64, out: u8[>..]&) -> bool {
    if secret.len != 32 || point.len != 65 { return false; }
    let n = order();
    let d = balance_modular::load(secret);
    if balance_modular::zero(d, 8) || balance_modular::cmp(d, n.modulus, 8) >= 0 { return false; }
    var key = PublicKey { .. };
    if init(key, point) != 0 { return false; }
    let f = prime();
    let pub = times_base(f, d);
    let zz = square(f, pub.z);
    let px = balance_modular::mul(f, key.point.x, zz);
    let py = balance_modular::mul(f, key.point.y, balance_modular::mul(f, zz, pub.z));
    if balance_modular::cmp(pub.x, px, 8) != 0 || balance_modular::cmp(pub.y, py, 8) != 0 { return false; }
    let digest = balance_digest_sha2::sha256(message);
    let z = reduce_order(n, balance_modular::load(digest));
    var input: u8[97] = [0; 97];
    balance_modular::store(z, input[65..]);
    var v: u8[32] = [1; 32];
    var k: u8[32] = [0; 32];
    for i in 32 { input[33 + i] = secret[i]; }
    for step in 2 {
        for i in 32 { input[i] = v[i]; }
        input[32] = step as u8;
        k = mac256(k, input);
        v = mac256(k, v);
    }
    for attempt in 16 {
        v = mac256(k, v);
        let nonce = balance_modular::load(v);
        if attempt >= skip && !balance_modular::zero(nonce, 8) && balance_modular::cmp(nonce, n.modulus, 8) < 0 {
            let p = times_base(f, nonce);
            let x = balance_modular::leave(f, balance_modular::mul(f, p.x, inverse(f, square(f, p.z))));
            let r = reduce_order(n, x);
            let rd = balance_modular::mul(n, balance_modular::enter(n, r), d);
            let s = balance_modular::mul(n, inverse(n, balance_modular::enter(n, nonce)), balance_modular::add(n, z, rd));
            if !balance_modular::zero(r, 8) && !balance_modular::zero(s, 8) {
                var bytes: u8[32] = [0; 32];
                var body = str("");
                balance_modular::store(r, bytes);
                der_int(bytes, body);
                balance_modular::store(s, bytes);
                der_int(bytes, body);
                var sig = str("");
                sig.push(48); sig.push(body.len as u8); sig.append(body);
                if verify_ecdsa(key, "ECDSA-P256-SHA256-DER", message, sig) != 0 { return false; }
                out.append(sig);
                return true;
            }
        }
        for i in 32 { input[i] = v[i]; }
        input[32] = 0;
        k = mac256(k, input[..33]);
        v = mac256(k, v);
    }
    return false;
}
