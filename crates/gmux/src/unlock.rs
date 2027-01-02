//! Which session 1Password is asked by. Its window names gmux, whichever of
//! the sessions it is for; but the program that asks is a child of one of them
//! and waits as long as the window is there. Looked for only while an agent
//! works: whoever types `op` by hand knows why.

use crate::service::{arguments, state, Guard, Session};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::Arc;
use std::time::Duration;

const ASKS: [&str; 3] = ["op", "op-ssh-sign", "ssh"];
/// It has its answer by then, or what it started is at work.
const LONG: u64 = 120;

pub fn watch() {
    static ON: AtomicBool = AtomicBool::new(false);
    if ON.swap(true, Relaxed) {
        return;
    }
    crate::service::thread(|| {
        // Since when it runs; 0 for what does not matter. Only the new ones are looked at.
        let mut known: BTreeMap<i32, u64> = BTreeMap::new();
        loop {
            let all: Vec<Arc<Session>> = state().sessions.values().cloned().collect();
            let on = wanted() && all.iter().any(|s| s.works());
            look(if on { all_processes() } else { Vec::new() }, &all, &mut known);
            if !on {
                break;
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        ON.store(false, Relaxed);
        // One that began in just that moment.
        let all: Vec<Arc<Session>> = state().sessions.values().cloned().collect();
        if wanted() && all.iter().any(|s| s.works()) {
            watch();
        }
    });
}

fn wanted() -> bool {
    let on = state().layout.on("unlock");
    on
}

fn look(now: Vec<i32>, all: &[Arc<Session>], known: &mut BTreeMap<i32, u64>) {
    known.retain(|p, _| now.binary_search(p).is_ok());
    let mut asks: BTreeMap<u32, (String, String)> = BTreeMap::new();
    let (time, mut maybe) = (crate::fresh::now(), BTreeMap::new());
    for p in now {
        let since = *known.entry(p).or_insert_with(|| if ASKS.contains(&name(p).as_str()) { parent(p).1 } else { 0 });
        if since + LONG < time {
            continue;
        }
        let Some((id, by)) = owner(p, all) else { continue };
        let Some(a) = arguments(p) else { continue };
        // Most of `ssh` has its key already, so it only counts if nobody else asks.
        if name(p) == "ssh" { &mut maybe } else { &mut asks }.insert(id, (what(&a), by));
    }
    if asks.is_empty() {
        asks = maybe;
    }
    let mut news = false;
    for s in all {
        let new = asks.remove(&s.id).map(|(what, by)| if by.is_empty() { what } else { format!("{by} → {what}") }).unwrap_or_default();
        let was = s.wants.get();
        // Claude can write down what it does a moment after it began with it.
        let why = if new.is_empty() { String::new() } else if was.0 == new && !was.1.is_empty() { was.1.clone() } else { s.purpose() };
        if was != (new.clone(), why.clone()) {
            *s.wants.guard() = (new, why);
            news = true;
        }
    }
    if news {
        crate::service::announce();
    }
}

/// The session it runs in, and the script on the way there, if one started it.
fn owner(pid: i32, all: &[Arc<Session>]) -> Option<(u32, String)> {
    let (mut p, mut by) = (parent(pid).0, String::new());
    for _ in 0..40 {
        if p <= 1 {
            return None;
        }
        if let Some(s) = all.iter().find(|s| s.pid.load(Relaxed) == p) {
            return Some((s.id, by));
        }
        if by.is_empty() {
            by = arguments(p).map(|a| script(&a)).unwrap_or_default();
        }
        p = parent(p).0;
    }
    None
}

fn base(s: &str) -> &str {
    s.trim_start_matches('-').rsplit('/').next().unwrap_or("")
}

/// `deploy.sh` of `bash ./deploy.sh now`; nothing for a shell with a line to run.
fn script(a: &[String]) -> String {
    let program = &*a.first().map_or("", |p| base(p)).to_lowercase();
    let runs = ["sh", "bash", "zsh", "fish", "node", "python", "python3", "ruby", "bun"].contains(&program);
    if runs { a.get(1).filter(|f| !f.starts_with('-') && f.len() < 400).map_or(String::new(), |f| base(f).into()) } else if ["make", "just", "npm", "terraform", "git"].contains(&program) { program.into() } else { String::new() }
}

/// What it wants, without what could be a secret: `password=…` can stand there
/// in the open.
fn what(a: &[String]) -> String {
    let program = a.first().map_or("", |p| base(p));
    if program != "op" {
        return if program == "ssh" { "ssh, with a key".into() } else { "signing a commit".into() };
    }
    let word = |w: &&String| !w.is_empty() && w.len() < 24 && w.bytes().all(|b| b.is_ascii_lowercase() || b == b'-') && !w.starts_with('-');
    let mut out = vec!["op".to_string()];
    let verbs: Vec<_> = a[1..].iter().take_while(word).take(2).collect();
    out.extend(verbs.iter().map(|v| v.to_string()));
    if verbs.first().is_some_and(|v| *v == "run") {
        out.extend(a.iter().skip_while(|x| *x != "--").nth(1).map(|c| base(c).to_string()));
    }
    out.extend(a[1..].iter().find(|x| x.starts_with("op://") && !x.contains('=')).map(|x| x.chars().filter(|c| !c.is_control()).take(120).collect()));
    out.join(" ")
}

fn all_processes() -> Vec<i32> {
    let mut b = vec![0i32; 16 << 10];
    let n = unsafe { libc::proc_listallpids(b.as_mut_ptr() as _, (b.len() * 4) as i32) };
    b.truncate(n.max(0) as usize);
    b.retain(|p| *p > 1);
    b.sort_unstable();
    b
}

fn name(pid: i32) -> String {
    let mut b = [0u8; 64];
    let n = unsafe { libc::proc_name(pid, b.as_mut_ptr() as _, b.len() as u32) };
    String::from_utf8_lossy(&b[..n.clamp(0, 64) as usize]).into_owned()
}

/// And since when it runs itself.
fn parent(pid: i32) -> (i32, u64) {
    let mut i: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    if unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, &mut i as *mut _ as _, size) } == size { (i.pbi_ppid as i32, i.pbi_start_tvsec) } else { (0, 0) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn says_what_without_secrets() {
        let t = |l: &str| what(&l.split(' ').map(String::from).collect::<Vec<_>>());
        assert_eq!(t("/opt/homebrew/bin/op read op://Team/Api/key"), "op read op://Team/Api/key");
        assert_eq!(t("op item create --title x password=hunter2"), "op item create");
        assert_eq!(t("op item edit Mine op://a=b password=hunter2"), "op item edit");
        assert_eq!(t("op run --env-file .env -- ./bin/deploy --token hunter2"), "op run deploy");
        assert_eq!(t("op --account hunter2 item get Mail"), "op");
        assert_eq!(t("op"), "op");
        assert_eq!(what(&[]), "signing a commit");
        let s = |l: &str| script(&l.split(' ').map(String::from).collect::<Vec<_>>());
        assert_eq!((s("bash ./scripts/deploy.sh now"), s("zsh -c op_read"), s("-zsh"), s("make all")), ("deploy.sh".into(), String::new(), String::new(), "make".into()));
    }

    #[test]
    fn python_of_macos() {
        assert_eq!(script(&["/x/Python.app/Contents/MacOS/Python".into(), "tools/fetch.py".into()]), "fetch.py");
    }

    #[test]
    fn knows_processes() {
        let me = std::process::id() as i32;
        assert!(all_processes().binary_search(&me).is_ok() && parent(me).0 > 0 && crate::fresh::now() - parent(me).1 < 600 && !name(me).is_empty() && parent(99_999_999) == (0, 0));
    }
}
