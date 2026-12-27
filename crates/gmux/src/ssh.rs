//! `gmux ssh`: ssh to a machine that knows this terminal afterwards. The first
//! time it puts Ghostty's description into `~/.terminfo` there, and then opens the
//! session over the same connection, so nobody has to log in twice. What came of
//! it is remembered, and from then on this is only ssh with the right TERM. Where
//! it does not work out, and for everything that is no terminal, ssh runs as ever.

use crate::service::socket_path;
use serde::{Deserialize, Serialize};
use std::collections::{hash_map::DefaultHasher, BTreeMap, HashMap};
use std::hash::{Hash, Hasher};
use std::io::{self, BufRead, BufReader, Write};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const NAME: &str = "xterm-ghostty";
const DAY: u64 = 24 * 60 * 60;
/// Once the login is through; a router may answer with a menu and wait for ever.
const PATIENCE: Duration = Duration::from_secs(8);

/// Runs in whatever shell is there, by way of `sh`: no quote and no backslash.
/// Comes with the description twice, compiled in one line and then as text.
const SCRIPT: &str = "umask 022; t=xterm-ghostty; d=$HOME/.terminfo; read -r b
known() { if command -v infocmp >/dev/null 2>&1; then infocmp $t >/dev/null 2>&1; else [ -s $d/x/$t ]; fi; }
known && echo gmux:known && exit 0
[ -n \"$HOME\" ] && mkdir -p \"$d\" 2>/dev/null || { echo gmux:no; exit 0; }
if command -v tic >/dev/null 2>&1; then
cat >\"$d/.gmux.$$\"; tic -x -o \"$d\" \"$d/.gmux.$$\" >/dev/null 2>&1; rm -f \"$d/.gmux.$$\"
known && echo gmux:put $(id -u) && exit 0
fi
mkdir -p \"$d/x\" && echo \"$b\" | base64 -d >\"$d/x/$t\" 2>/dev/null
known && echo gmux:put $(id -u) && exit 0
rm -f \"$d/x/$t\"; echo gmux:no";

#[derive(Serialize, Deserialize, Clone)]
struct Known {
    ok: bool,
    /// Of its host key: another machine by the same name has to be asked again.
    key: u64,
    at: u64,
}

/// What of a command line is about the connection.
#[derive(Debug, Default, PartialEq)]
struct Line {
    /// Options and the host, without `-t`.
    base: Vec<String>,
    tty: bool,
    command: bool,
    /// Something without a session, or with a connection of its own making.
    other: bool,
}

fn parse(args: &[String]) -> Option<Line> {
    let mut l = Line::default();
    let (mut host, mut i) = (false, 0);
    while i < args.len() {
        let a = &args[i];
        if a == "--" && !host {
            i += 1;
            l.base.push(a.clone());
            l.base.push(args.get(i)?.clone());
            l.command = args.len() > i + 1;
            return Some(l);
        }
        if !a.starts_with('-') || a.len() < 2 {
            if host {
                l.command = true;
                return Some(l);
            }
            host = true;
            l.base.push(a.clone());
            i += 1;
            continue;
        }
        let (mut keep, mut value) = (String::from("-"), None);
        for (n, c) in a.char_indices().skip(1) {
            match c {
                't' => l.tty = true,
                'T' | 'N' | 'n' | 'f' | 's' | 'G' | 'V' | 'M' | 'W' | 'O' | 'Q' | 'S' => l.other = true,
                _ => keep.push(c),
            }
            if "BbcDEeFIiJLlmOoPpQRSWw".contains(c) {
                if n + 1 == a.len() {
                    i += 1;
                    value = Some(args.get(i)?.clone());
                } else {
                    keep.push_str(&a[n + 1..]);
                }
                break;
            }
        }
        if keep.len() > 1 {
            l.base.push(keep);
            l.base.extend(value);
        }
        i += 1;
    }
    host.then_some(l)
}

fn ssh(args: &[String], term: Option<&str>, over: Option<&PathBuf>) -> io::Error {
    let mut c = Command::new("ssh");
    if let Some(p) = over {
        c.arg("-o").arg(format!("ControlPath={}", p.display())).args(["-o", "ControlMaster=no"]);
    }
    if let Some(t) = term {
        c.env("TERM", t);
        // Only a server that is set up for it takes them.
        c.args(["-o", "SendEnv=COLORTERM TERM_PROGRAM TERM_PROGRAM_VERSION"]);
    }
    c.args(args).exec()
}

/// The settings that ssh would use, from files and arguments.
fn settings(l: &Line) -> Option<HashMap<String, String>> {
    let o = Command::new("ssh").arg("-G").args(&l.base).stderr(Stdio::null()).stdin(Stdio::null()).output().ok()?;
    if !o.status.success() {
        return None;
    }
    let mut m = HashMap::new();
    for line in String::from_utf8_lossy(&o.stdout).lines() {
        let (k, v) = line.split_once(' ').unwrap_or((line, ""));
        if k == "setenv" && v.starts_with("TERM=") {
            m.insert("term".into(), v.into());
        }
        m.entry(k.to_string()).or_insert_with(|| v.to_string());
    }
    Some(m)
}

/// Of the host key we know; nothing if there is none, and then nothing is remembered.
fn fingerprint(s: &HashMap<String, String>) -> Option<u64> {
    let get = |k: &str| s.get(k).map_or("", String::as_str);
    let host = if get("hostkeyalias").is_empty() { get("hostname") } else { get("hostkeyalias") };
    let name = if get("port") == "22" || !get("hostkeyalias").is_empty() { host.to_string() } else { format!("[{host}]:{}", get("port")) };
    let home = std::env::var("HOME").unwrap_or_default();
    let mut h = DefaultHasher::new();
    let mut any = false;
    for f in get("userknownhostsfile").split(' ').chain(get("globalknownhostsfile").split(' ')).filter(|f| !f.is_empty()) {
        let f = f.strip_prefix("~/").map_or(f.to_string(), |r| format!("{home}/{r}"));
        let Ok(o) = Command::new("ssh-keygen").args(["-F", &name, "-f", &f]).stderr(Stdio::null()).stdin(Stdio::null()).output() else { continue };
        for line in String::from_utf8_lossy(&o.stdout).lines().filter(|l| !l.starts_with('#')) {
            // Without the name, which is hashed anew by some.
            line.split_once(' ').map_or(line, |(_, k)| k).hash(&mut h);
            any = true;
        }
    }
    any.then(|| h.finish())
}

fn store() -> PathBuf {
    socket_path().with_file_name("ssh.json")
}

fn remembered() -> BTreeMap<String, Known> {
    std::fs::read(store()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn remember(who: &str, k: Known) {
    let mut all = remembered();
    all.insert(who.into(), k);
    let tmp = store().with_extension(format!("json.{}", std::process::id()));
    if serde_json::to_vec(&all).ok().is_some_and(|b| std::fs::write(&tmp, b).is_ok()) {
        let _ = std::fs::rename(&tmp, store());
    }
}

fn base64(b: &[u8]) -> String {
    const SET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(b.len() * 4 / 3 + 4);
    for c in b.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..4 {
            out.push(if i <= c.len() { SET[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' });
        }
    }
    out
}

/// Ghostty's description as our app brings it: compiled in a line, then as text.
fn description() -> Option<Vec<u8>> {
    let dir = std::env::current_exe().ok()?.parent()?.parent()?.join("Resources/terminfo");
    let mut all = base64(&std::fs::read(dir.join("78").join(NAME)).ok()?).into_bytes();
    all.push(b'\n');
    let text = Command::new("/usr/bin/infocmp").args(["-x", "-A"]).arg(&dir).arg(NAME).stderr(Stdio::null()).output().ok()?;
    all.extend(&text.stdout);
    (text.status.success() && !text.stdout.is_empty()).then_some(all)
}

enum Went {
    Known,
    Put { root: bool },
    No,
    /// Never got in; ssh has said why.
    Out(i32),
}

fn teach(l: &Line, over: Option<&PathBuf>, what: Vec<u8>) -> io::Result<Went> {
    let mut c = Command::new("ssh");
    if let Some(p) = over {
        c.arg("-o").arg(format!("ControlPath={}", p.display())).args(["-o", "ControlMaster=yes", "-o", "ControlPersist=5"]);
    }
    // The first one counts, so these win over files and arguments.
    c.args(["-o", "ClearAllForwardings=yes", "-o", "RequestTTY=no", "-o", "RemoteCommand=none", "-o", "PermitLocalCommand=no"]);
    c.args(&l.base).arg(format!("sh -c '{SCRIPT}'")).stdin(Stdio::piped()).stdout(Stdio::piped());
    let mut p = c.spawn()?;
    if let Some(mut i) = p.stdin.take() {
        std::thread::spawn(move || i.write_all(&what));
    }
    let (tx, rx) = mpsc::channel();
    if let Some(o) = p.stdout.take() {
        std::thread::spawn(move || {
            // A banner of its .bashrc may come before.
            for line in BufReader::new(o).split(b'\n').map_while(Result::ok).take(10_000) {
                if let Some(at) = line.windows(5).position(|w| w == b"gmux:") {
                    let _ = tx.send(String::from_utf8_lossy(&line[at + 5..]).trim().to_string());
                    return;
                }
            }
        });
    }
    let mut inside: Option<Instant> = None;
    let said = loop {
        match rx.recv_timeout(Duration::from_millis(50)) {
            Ok(s) => break Some(s),
            Err(mpsc::RecvTimeoutError::Disconnected) => break None,
            Err(_) => {}
        }
        // Its socket is there as soon as the login is through. Before that a
        // person may be looking for the password, which takes as long as it takes.
        if inside.is_none() && over.is_some_and(|p| p.exists()) {
            inside = Some(Instant::now());
        }
        if inside.is_some_and(|t| t.elapsed() > PATIENCE) {
            let _ = p.kill();
            break None;
        }
    };
    let was_in = inside.is_some() || over.is_some_and(|p| p.exists());
    let code = p.wait()?.code();
    Ok(match said.as_deref() {
        Some("known") => Went::Known,
        Some(s) if s.starts_with("put") => Went::Put { root: s.ends_with(" 0") },
        None if code == Some(255) && !was_in => Went::Out(255),
        _ => Went::No,
    })
}

pub fn run(args: Vec<String>) -> io::Result<i32> {
    if args.first().is_some_and(|a| a == "--forget") {
        match std::fs::remove_file(store()) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => return Ok(0),
        }
    }
    let tty = |fd| unsafe { libc::isatty(fd) == 1 };
    let usual = |s: &HashMap<String, String>, k: &str, v: &str| s.get(k).is_none_or(|x| x == v);
    // Only what opens a terminal over there, from one of ours.
    let plan = parse(&args).filter(|l| tty(0) && tty(2) && !l.other && (l.tty || !l.command)).and_then(|l| {
        let s = settings(&l)?;
        // Who has set up their own way knows better.
        let fine = !s.contains_key("term") && usual(&s, "sessiontype", "default") && !s.get("requesttty").is_some_and(|r| r == "false" || r == "no") && usual(&s, "stdinnull", "no") && usual(&s, "forkafterauthentication", "no");
        fine.then_some((l, s))
    });
    let Some((l, s)) = plan else { return Err(ssh(&args, None, None)) };
    if !crate::client::world().map_or(true, |w| w.layout.on("ssh")) {
        return Err(ssh(&args, None, None));
    }
    let get = |k: &str| s.get(k).map_or("", String::as_str);
    let who = format!("{}@{}:{} {}", get("user"), get("hostname"), get("port"), get("proxyjump"));
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let key = fingerprint(&s);
    if let Some(k) = remembered().get(&who).filter(|k| Some(k.key) == key && now.saturating_sub(k.at) < if k.ok { 14 * DAY } else { DAY }) {
        return Err(ssh(&args, Some(if k.ok { NAME } else { "xterm-256color" }), None));
    }
    let Some(what) = description() else { return Err(ssh(&args, None, None)) };
    // One login for both, unless ssh is set up to share connections anyway.
    let shares = !["", "false", "no"].contains(&get("controlmaster")) || !["", "none"].contains(&get("controlpath"));
    let path = socket_path().with_file_name(format!("ssh-{}", std::process::id()));
    // ssh appends some letters while it makes it, and there is room for 104.
    let over = (!shares && path.as_os_str().len() < 80 && !path.to_string_lossy().contains(['%', ' ', '"'])).then_some(path);
    let went = teach(&l, over.as_ref(), what)?;
    let ok = match went {
        Went::Out(code) => return Ok(code),
        Went::Known => true,
        Went::Put { root } => {
            eprintln!("gmux: {} knows this terminal now (~/.terminfo)", get("hostname"));
            if !root {
                eprintln!("      for sudo as well, once over there: infocmp -x {NAME} | sudo tic -x -o /etc/terminfo -");
            }
            true
        }
        Went::No => {
            eprintln!("gmux: {} does not take Ghostty's terminfo, so it is xterm-256color there", get("hostname"));
            false
        }
    };
    // Anew, as the first login may just have added it.
    if let Some(key) = fingerprint(&s) {
        remember(&who, Known { ok, key, at: now });
    }
    Err(ssh(&args, Some(if ok { NAME } else { "xterm-256color" }), over.filter(|p| p.exists()).as_ref()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_lines() {
        let p = |s: &str| parse(&s.split(' ').map(String::from).collect::<Vec<_>>());
        let l = |base: &str, tty, command, other| Some(Line { base: base.split(' ').map(String::from).collect(), tty, command, other });
        assert_eq!(p("host"), l("host", false, false, false));
        assert_eq!(p("-p 22 -i key me@host"), l("-p 22 -i key me@host", false, false, false));
        assert_eq!(p("-p22 -Att host -L 1:a:2 tmux attach -t x"), l("-p22 -A host -L 1:a:2", true, true, false));
        assert_eq!(p("host ls -t"), l("host", false, true, false));
        assert_eq!(p("-- host ls"), l("-- host", false, true, false));
        assert!(p("-N -L 1:a:2 host").unwrap().other && p("-T git@host").unwrap().other && p("-O exit host").unwrap().other);
        assert_eq!(p("-l t host"), l("-l t host", false, false, false));
        assert_eq!(p("-V"), None);
        assert_eq!(p("-p"), None);
    }

    #[test]
    fn in_letters() {
        assert_eq!([&b""[..], b"a", b"ab", b"abc", b"\xff\xfe\x00\x01"].map(base64), ["", "YQ==", "YWI=", "YWJj", "//4AAQ=="]);
        assert!(!SCRIPT.contains(['\'', '\\', '!']));
    }
}
