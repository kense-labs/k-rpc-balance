namespace balance_civil;
import std;
struct Date { year: i64 = 1, month: i64 = 1, day: i64 = 1 }
inline fn civil_diagnostic(rc: i64) -> const u8[:] { if rc == 0 { return "ok"; } if rc == 1 { return "invalid date"; } return "outside years 1-9999"; }
inline fn month_days(y: i64, m: i64) -> i64 {
    if y < 1 || y > 9999 || m < 1 || m > 12 { return 0; }
    if m == 2 && y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) { return 29; }
    let lengths = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]; return lengths[m - 1];
}
inline fn before_year(y: i64) -> i64 {
    if y < 1 || y > 10000 { return -1; } let n = y - 1; return 365 * n + n / 4 - n / 100 + n / 400;
}
// Zero-based day from 0001-01-01, or -1 for a malformed date.
fn ordinal(date: Date) -> i64 {
    if date.day < 1 || date.day > month_days(date.year, date.month) { return -1; }
    var n = before_year(date.year) + date.day - 1; for m in 1..date.month { n += month_days(date.year, m); } return n;
}
fn from_ordinal(n: i64, out: Date&) -> i64 {
    if n < 0 || n >= 3652059 { return 2; }
    var lo = 1; var hi = 10000;
    while lo + 1 < hi { let mid = (lo + hi) / 2; if before_year(mid) <= n { lo = mid; } else { hi = mid; } }
    var day = n - before_year(lo); var m = 1;
    while day >= month_days(lo, m) { day -= month_days(lo, m); m += 1; }
    out.year = lo; out.month = m; out.day = day + 1; return 0;
}
fn add_days(date: Date, delta: i64, out: Date&) -> i64 {
    let n = ordinal(date); if n < 0 { return 1; }
    if delta < -n || delta > 3652058 - n { return 2; } return from_ordinal(n + delta, out);
}
fn from_unix(seconds: i64, out: Date&) -> i64 {
    if seconds < -62135596800 || seconds > 253402300799 { return 2; }
    return from_ordinal((seconds + 62135596800) / 86400, out);
}
fn midnight_utc(date: Date) -> i64, bool {
    let n = ordinal(date); if n < 0 { return 0, false; } return (n - 719162) * 86400, true;
}
