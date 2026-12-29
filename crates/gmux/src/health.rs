//! What gmux itself costs, and what happened to it. Every five minutes a line
//! of numbers, and a line for each start, takeover and trouble. Never a name, a
//! folder or a text of anyone's: both files can be shown to others. They stay
//! on this Mac and stop growing at a few megabytes.

use crate::service::{file, Guard};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, Ordering::Relaxed};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

const EVERY: f64 = 300.0;
const STATS: &str = "stats";
const LOG: &str = "log";

/// Bytes that programs wrote.
pub static OUTPUT: AtomicU64 = AtomicU64::new(0);
/// The window, as long as it watches the list.
static APP: AtomicI32 = AtomicI32::new(0);
static ON: AtomicBool = AtomicBool::new(true);
static STALLS: Mutex<(u32, u32)> = Mutex::new((0, 0));

/// What a part of gmux holds now, and what it used since the line before.
#[derive(Serialize, Deserialize, Default, Clone, Copy, Debug, PartialEq)]
pub struct Cost {
    pub mb: f64,
    pub cpu_ms: f64,
    /// How often it woke a sleeping processor.
    pub wakes: u64,
}

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Sample {
    /// Seconds since 1970.
    pub at: u64,
    pub version: String,
    /// Since the line before, without the time the Mac slept.
    pub awake: f64,
    pub sessions: usize,
    pub output: u64,
    /// By part: `app`, `windows` (the connectors), `service`, `keeper`.
    pub parts: BTreeMap<String, Cost>,
    /// How often the window stood still, and the longest, in milliseconds.
    pub stalls: u32,
    pub longest: u32,
}

pub fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

fn awake() -> f64 {
    let mut t: libc::timespec = unsafe { std::mem::zeroed() };
    unsafe { libc::clock_gettime(libc::CLOCK_UPTIME_RAW, &mut t) };
    t.tv_sec as f64 + t.tv_nsec as f64 / 1e9
}

/// Memory as Activity Monitor counts it, processor time in ms, and wakeups.
fn usage(pid: i32) -> Option<Cost> {
    let mut u: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
    if unsafe { libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V4, &mut u as *mut _ as _) } != 0 {
        return None;
    }
    #[repr(C)]
    struct Base {
        numer: u32,
        denom: u32,
    }
    extern "C" {
        fn mach_timebase_info(info: *mut Base) -> i32;
    }
    let mut b = Base { numer: 1, denom: 1 };
    unsafe { mach_timebase_info(&mut b) };
    let ms = (u.ri_user_time + u.ri_system_time) as f64 * b.numer as f64 / b.denom.max(1) as f64 / 1e6;
    Some(Cost { mb: u.ri_phys_footprint as f64 / 1e6, cpu_ms: ms, wakes: u.ri_pkg_idle_wkups })
}

fn children(pid: i32) -> Vec<i32> {
    let mut b = vec![0i32; 512];
    let n = unsafe { libc::proc_listchildpids(pid, b.as_mut_ptr() as _, (b.len() * 4) as i32) };
    b.truncate(n.max(0) as usize);
    b
}

fn processes() -> Vec<(&'static str, i32)> {
    let mut all = vec![("service", std::process::id() as i32)];
    all.extend(crate::keep::pid().map(|p| ("keeper", p)));
    let app = APP.load(Relaxed);
    if app > 0 {
        all.push(("app", app));
        // Ghostty starts them through `login`, which is not ours to ask about.
        let direct = children(app);
        let below = direct.iter().flat_map(|p| children(*p)).collect::<Vec<_>>();
        all.extend(direct.into_iter().chain(below).map(|p| ("windows", p)));
    }
    all
}

/// Parts with their use since `before`, which is then brought up to date. Who
/// was not there counts from now on.
fn parts(before: &mut HashMap<i32, Cost>) -> BTreeMap<String, Cost> {
    let mut sum = BTreeMap::<String, Cost>::new();
    let mut seen = HashMap::new();
    for (part, pid) in processes() {
        let Some(c) = usage(pid) else { continue };
        let was = before.get(&pid).copied().unwrap_or(c);
        let s = sum.entry(part.into()).or_default();
        s.mb += c.mb;
        s.cpu_ms += (c.cpu_ms - was.cpu_ms).max(0.0);
        s.wakes += c.wakes.saturating_sub(was.wakes);
        seen.insert(pid, c);
    }
    *before = seen;
    let short = |x: f64| (x * 100.0).round() / 100.0;
    sum.values_mut().for_each(|c| (c.mb, c.cpu_ms) = (short(c.mb), short(c.cpu_ms)));
    sum
}

/// What was last written down.
struct Last {
    awake: f64,
    output: u64,
    of: HashMap<i32, Cost>,
}

static LAST: Mutex<Option<Last>> = Mutex::new(None);

/// Seconds between two lines; tests are in a hurry.
pub fn every() -> f64 {
    std::env::var("GMUX_STATS_EVERY").ok().and_then(|s| s.parse().ok()).filter(|s| *s >= 0.1).unwrap_or(EVERY)
}

/// Called about every minute; writes when it is time. `on` is the person's switch.
pub fn tick(sessions: usize, on: bool) {
    ON.store(on, Relaxed);
    if !on {
        *LAST.guard() = None;
        return;
    }
    let (t, out) = (awake(), OUTPUT.load(Relaxed));
    let s = {
        let mut l = LAST.guard();
        let Some(last) = l.as_mut() else {
            let mut of = HashMap::new();
            parts(&mut of);
            *l = Some(Last { awake: t, output: out, of });
            return;
        };
        if t - last.awake < every() * 0.9 {
            return;
        }
        let (stalls, longest) = std::mem::take(&mut *STALLS.guard());
        let s = Sample { at: now(), version: env!("CARGO_PKG_VERSION").into(), awake: (t - last.awake).round(), sessions, output: out - last.output, parts: parts(&mut last.of), stalls, longest };
        (last.awake, last.output) = (t, out);
        s
    };
    if let Ok(l) = serde_json::to_string(&s) {
        put(STATS, &l, 4 << 20);
    }
}

/// One line more; a full file makes room by taking the place of the older one.
fn put(name: &str, line: &str, most: u64) {
    static ONE: Mutex<()> = Mutex::new(());
    let _one = ONE.guard();
    let f = file(name);
    if f.metadata().is_ok_and(|m| m.len() > most) {
        let _ = std::fs::rename(&f, file(&format!("{name}.old")));
    }
    // In one piece. If the disk is full, this is the least that is missed.
    if let Ok(mut f) = std::fs::OpenOptions::new().append(true).create(true).mode(0o600).open(f) {
        let _ = f.write_all(format!("{line}\n").as_bytes());
    }
}

/// `what` is written by us, and never holds anything of the person's.
pub fn log(what: &str) {
    if ON.load(Relaxed) {
        put(LOG, &format!("{} {what}", when(now(), c"%Y-%m-%d %H:%M:%S")), 1 << 20);
    }
}

/// From the start, before the first tick.
pub fn begin(on: bool) {
    ON.store(on, Relaxed);
}

/// The window watches the list from now on, or no longer.
pub fn app(pid: i32, there: bool) {
    if there {
        if APP.swap(pid, Relaxed) != pid {
            log(&format!("app {pid} is there"));
        }
    } else if APP.compare_exchange(pid, 0, Relaxed, Relaxed).is_ok() {
        log(&format!("app {pid} has gone"));
    }
}

pub fn stalled(ms: u32) {
    {
        let mut s = STALLS.guard();
        *s = (s.0 + 1, s.1.max(ms));
    }
    log(&format!("app stood still for {ms} ms"));
}

fn when(at: u64, how: &std::ffi::CStr) -> String {
    let (at, mut b) = (at as libc::time_t, [0u8; 64]);
    let n = unsafe {
        let mut tm = std::mem::zeroed();
        libc::localtime_r(&at, &mut tm);
        libc::strftime(b.as_mut_ptr() as _, b.len(), how.as_ptr(), &tm)
    };
    String::from_utf8_lossy(&b[..n]).into_owned()
}

fn read(name: &str) -> String {
    [format!("{name}.old"), name.into()].iter().map(|n| std::fs::read(file(n)).map_or(String::new(), |b| String::from_utf8_lossy(&b).into_owned())).collect()
}

/// For `gmux stats`: now, each day, and what happened last.
pub fn report(sessions: usize) -> Value {
    let samples: Vec<Sample> = read(STATS).lines().filter_map(|l| serde_json::from_str(l).ok()).collect();
    let mut days = BTreeMap::<String, Vec<&Sample>>::new();
    for s in &samples {
        days.entry(when(s.at, c"%Y-%m-%d")).or_default().push(s);
    }
    let days: Vec<_> = days.iter().map(|(d, s)| day(d, s)).collect();
    let events = read(LOG);
    let events: Vec<_> = events.lines().rev().take(200).collect::<Vec<_>>().into_iter().rev().collect();
    // `cpu_ms` is of no use without a time it belongs to.
    let now: BTreeMap<_, _> = parts(&mut HashMap::new()).into_iter().map(|(k, c)| (k, c.mb)).collect();
    json!({ "version": env!("CARGO_PKG_VERSION"), "on": ON.load(Relaxed), "sessions": sessions, "mb": now, "days": days, "events": events })
}

fn day(name: &str, all: &[&Sample]) -> Value {
    let awake: f64 = all.iter().map(|s| s.awake).sum();
    let mut parts = BTreeMap::<&str, (f64, f64, f64, u64, u32)>::new();
    for (k, c) in all.iter().flat_map(|s| &s.parts) {
        let p = parts.entry(k).or_default();
        *p = (p.0 + c.mb, p.1.max(c.mb), p.2 + c.cpu_ms, p.3 + c.wakes, p.4 + 1);
    }
    let per = |x: f64| if awake > 0.0 { x / awake } else { 0.0 };
    let short = |x: f64| (x * 1000.0).round() / 1000.0;
    let parts: BTreeMap<_, _> = parts.into_iter().map(|(k, (mb, most, cpu, wakes, n))| {
        (k, json!({ "mb": short(mb / n as f64), "most_mb": most, "cpu_percent": short(per(cpu) / 10.0), "wakes_per_s": short(per(wakes as f64)) }))
    }).collect();
    json!({
        "day": name, "awake_s": awake, "sessions": all.iter().map(|s| s.sessions).max(),
        "output_mb": all.iter().map(|s| s.output).sum::<u64>() / 1_000_000,
        "stalls": all.iter().map(|s| s.stalls).sum::<u32>(), "longest_ms": all.iter().map(|s| s.longest).max(), "parts": parts,
    })
}

/// The report as a person reads it.
pub fn show(v: &Value) -> String {
    let n = |v: &Value| v.as_f64().unwrap_or(0.0);
    let parts = ["app", "windows", "service", "keeper"];
    let mut o = format!("gmux {}, {} sessions\n\nMEMORY NOW\n", v["version"].as_str().unwrap_or("?"), v["sessions"]);
    for p in parts.iter().filter(|p| !v["mb"][**p].is_null()) {
        o += &format!("  {p:<9}{:>7.1} MB\n", n(&v["mb"][p]));
    }
    o += &format!("  {:<9}{:>7.1} MB\n", "together", parts.iter().map(|p| n(&v["mb"][p])).sum::<f64>());
    o += "\nBY DAY       awake  sessions   app: memory (most)      cpu   rest: memory      cpu    output   stood still\n";
    let days = v["days"].as_array().map_or(&[][..], |d| d);
    for d in days.iter().rev().take(14).rev() {
        let (app, rest) = (&d["parts"]["app"], &parts[1..]);
        let sum = |k: &str| rest.iter().map(|p| n(&d["parts"][p][k])).sum::<f64>();
        let still = match d["stalls"].as_u64() {
            Some(0) | None => "never".into(),
            Some(c) => format!("{c} times, up to {} ms", d["longest_ms"]),
        };
        o += &format!("  {} {:>6.1} h {:>8} {:>8.0} MB ({:>4.0}) {:>9.2} % {:>9.1} MB {:>7.2} % {:>6} MB   {still}\n", d["day"].as_str().unwrap_or("?"), n(&d["awake_s"]) / 3600.0, d["sessions"], n(&app["mb"]), n(&app["most_mb"]), n(&app["cpu_percent"]), sum("mb"), sum("cpu_percent"), d["output_mb"]);
    }
    if days.is_empty() {
        o += if v["on"] == false { "  Switched off in the settings.\n" } else { "  Nothing yet; the first line comes after about five minutes.\n" };
    }
    o += "\nWHAT HAPPENED LAST\n";
    let events = v["events"].as_array().map_or(&[][..], |e| e);
    for e in events.iter().rev().take(20).rev() {
        o += &format!("  {}\n", e.as_str().unwrap_or(""));
    }
    if events.is_empty() {
        o += "  Nothing.\n";
    }
    o + "\ncpu: percent of one core. Only numbers are kept, and only on this Mac.\n"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_day_counts_only_time_awake() {
        let s = |mb: f64, cpu_ms: f64| Sample { awake: 300.0, sessions: 3, output: 2_000_000, stalls: 1, longest: mb as u32, parts: [("app".to_string(), Cost { mb, cpu_ms, wakes: 600 })].into(), ..Default::default() };
        let (a, b) = (s(100.0, 3000.0), s(200.0, 0.0));
        let d = day("2026-01-02", &[&a, &b]);
        let app = &d["parts"]["app"];
        assert_eq!((app["mb"].as_f64(), app["most_mb"].as_f64()), (Some(150.0), Some(200.0)));
        // Three seconds of ten minutes.
        assert_eq!((app["cpu_percent"].as_f64(), app["wakes_per_s"].as_f64()), (Some(0.5), Some(2.0)));
        assert_eq!((d["stalls"].as_u64(), d["longest_ms"].as_u64(), d["output_mb"].as_u64()), (Some(2), Some(200), Some(4)));
    }

    #[test]
    fn processor_time_is_in_milliseconds() {
        let me = std::process::id() as i32;
        let mut before = HashMap::from([(me, usage(me).unwrap())]);
        let real = || {
            let mut t: libc::timespec = unsafe { std::mem::zeroed() };
            unsafe { libc::clock_gettime(libc::CLOCK_PROCESS_CPUTIME_ID, &mut t) };
            t.tv_sec as f64 * 1e3 + t.tv_nsec as f64 / 1e6
        };
        let a = real();
        while real() - a < 200.0 {
            std::hint::black_box((0..1000).sum::<u64>());
        }
        let (did, c) = (real() - a, parts(&mut before)["service"]);
        assert!((c.cpu_ms - did).abs() < 0.2 * did, "{} is not {did}", c.cpu_ms);
    }
}
