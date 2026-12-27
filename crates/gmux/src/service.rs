//! The background process that owns every terminal. Threads block on their
//! file descriptors, so an idle service uses no CPU at all.

use crate::layout::{Layout, Place};
use crate::meter::{self, Limit, Meter};
use crate::proto::*;
use crate::status::{Record, State as Doing, Status};
use crate::vt::{Effects, Step, Terminal};
use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub fn socket_path() -> PathBuf {
    if let Some(p) = std::env::var_os("GMUX_SOCKET") {
        return p.into();
    }
    PathBuf::from(std::env::var_os("HOME").expect("HOME is not set")).join(".gmux/gmux.sock")
}

struct Session {
    id: u32,
    name: Mutex<String>,
    cwd: String,
    program: String,
    pid: AtomicI32,
    pty: File,
    flags: Arc<Flags>,
    screen: Mutex<Screen>,
    started: SystemTime,
    /// Where its agent keeps its account, if not in the usual place.
    account: String,
    codex_home: PathBuf,
    meter: Mutex<Meter>,
    hold: bool,
    /// The program is gone; true once the session may go too.
    over: AtomicBool,
    leave: (Mutex<bool>, Condvar),
}

#[derive(Default)]
struct Flags {
    attached: AtomicBool,
    /// An agent is in front.
    agent: AtomicBool,
    status: Mutex<Status>,
}

struct Screen {
    vt: Terminal,
    /// The one window that shows this session.
    client: Option<UnixStream>,
    /// Counts attaches, so a window that was replaced knows it.
    turn: u64,
    title: String,
    now: Record,
    since: u64,
    front: Front,
}

/// The program in front, looked up when it changes.
#[derive(Default)]
struct Front {
    group: i32,
    name: String,
    /// Look again until then: a new process first carries the shell's name.
    until: Option<Instant>,
}

struct State {
    next: u32,
    sessions: BTreeMap<u32, Arc<Session>>,
    watchers: Vec<UnixStream>,
    last: Option<World>,
    layout: Layout,
    /// By agent and account.
    limits: BTreeMap<(String, String), Vec<Limit>>,
}

fn state() -> MutexGuard<'static, State> {
    static S: OnceLock<Mutex<State>> = OnceLock::new();
    let new = || {
        let layout = Layout::load(fs::read_to_string(layout_path()).ok());
        Mutex::new(State { next: 0, sessions: BTreeMap::new(), watchers: Vec::new(), last: None, layout, limits: BTreeMap::new() })
    };
    S.get_or_init(new).lock().unwrap()
}

fn layout_path() -> PathBuf {
    socket_path().with_extension("layout.json")
}

/// Whole or not at all, and only for this user: it can hold variables.
fn save(l: &Layout) -> io::Result<()> {
    let new = layout_path().with_extension("new");
    let mut f = fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?;
    f.write_all(&serde_json::to_vec_pretty(l)?)?;
    fs::rename(new, layout_path())
}

/// The name a process was started under: `claude`, `cursor-agent`, `vim`.
fn process_name(pid: i32) -> Option<String> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid];
    let mut buf = vec![0u8; 256 << 10];
    let mut len = buf.len();
    if unsafe { libc::sysctl(mib.as_mut_ptr(), 3, buf.as_mut_ptr() as _, &mut len, std::ptr::null_mut(), 0) } != 0 || len < 4 {
        return None;
    }
    // Number of arguments, path of the program, padding, then the arguments.
    let rest = &buf[4..len];
    let path = rest.iter().position(|b| *b == 0)?;
    let args = rest[path..].iter().position(|b| *b != 0)? + path;
    let arg = String::from_utf8_lossy(rest[args..].split(|b| *b == 0).next()?);
    Some(arg.trim_start_matches('-').rsplit('/').next()?.to_string())
}

fn agent(name: &str) -> &'static str {
    match name {
        "claude" => "claude",
        "codex" => "codex",
        "cursor-agent" | "cursor" => "cursor",
        "agy" | "antigravity" => "agy",
        _ => "",
    }
}

/// Answers the program's queries while no window is attached (an attached
/// Ghostty answers them itself).
struct Answers {
    pty: RawFd,
    flags: Arc<Flags>,
}

impl Effects for Answers {
    fn reply(&mut self, bytes: &[u8]) {
        // Except for this one, which Ghostty's window leaves unanswered.
        if self.flags.attached.load(Relaxed) && !bytes.starts_with(b"\x1b]7501;") {
            return;
        }
        // Never block here: the program may not be reading.
        let mut p = libc::pollfd { fd: self.pty, events: libc::POLLOUT, revents: 0 };
        unsafe {
            if libc::poll(&mut p, 1, 0) == 1 && p.revents & libc::POLLOUT != 0 {
                libc::write(self.pty, bytes.as_ptr() as _, bytes.len());
            }
        }
    }

    fn bell(&mut self) {
        self.flags.status.lock().unwrap().bell();
    }

    fn status(&mut self, id: String, record: Option<Record>) {
        let mut s = self.flags.status.lock().unwrap();
        match record {
            Some(r) => s.report(&id, r),
            None => s.clear(&id),
        }
    }

    fn notification(&mut self, title: String, body: String) {
        self.flags.status.lock().unwrap().notification(&title, &body);
    }

    fn progress(&mut self, on: bool, failed: bool, percent: Option<u8>) {
        self.flags.status.lock().unwrap().progress(on, failed, percent);
    }

    fn shell(&mut self, step: Step) {
        let mut s = self.flags.status.lock().unwrap();
        match step {
            Step::Prompt => s.program_ended(),
            Step::Started => s.command_started(),
            Step::Ended(code) => s.command_ended(code, self.flags.agent.load(Relaxed), Instant::now()),
        }
    }
}

fn set_size(pty: RawFd, s: Size) {
    let ws = libc::winsize { ws_row: s.rows.max(1), ws_col: s.cols.max(1), ws_xpixel: s.width, ws_ypixel: s.height };
    unsafe { libc::ioctl(pty, libc::TIOCSWINSZ, &ws) };
}

fn cell(s: Size) -> (u32, u32) {
    ((s.width / s.cols.max(1)) as u32, (s.height / s.rows.max(1)) as u32)
}

impl Session {
    fn info(&self) -> Info {
        let (title, now, since, front) = {
            let s = self.screen.lock().unwrap();
            (s.title.clone(), s.now.clone(), s.since, s.front.name.clone())
        };
        let meter = self.meter.lock().unwrap().clone();
        let running = if front.is_empty() { self.program.clone() } else { front };
        Info {
            id: self.id,
            name: self.name.lock().unwrap().clone(),
            title,
            agent: agent(&running).into(),
            running,
            // These two need the layout and the other sessions: see `world`.
            attention: false,
            limits: Vec::new(),
            model: meter.model,
            context: meter.context,
            state: now.state.name().into(),
            message: now.message,
            progress: now.progress,
            since,
            program: self.program.clone(),
            cwd: self.cwd.clone(),
            pid: self.pid.load(Relaxed),
            attached: self.flags.attached.load(Relaxed),
        }
    }

    fn resize(&self, screen: &mut Screen, s: Size) {
        let (w, h) = cell(s);
        screen.vt.resize(s.cols, s.rows, w, h);
        set_size(self.pty.as_raw_fd(), s);
    }

    /// Costs one call per piece of output unless the program in front changed.
    fn look(&self, f: &mut Front) -> bool {
        let group = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        let now = || Instant::now();
        if group == f.group && f.until.is_none() {
            return false;
        }
        if group != f.group {
            f.group = group;
            f.until = Some(now() + Duration::from_secs(1));
        } else if f.until.is_some_and(|t| now() > t) {
            f.until = None;
        }
        // The shell itself in front: it waits, or it runs `program` for us.
        let name = if group <= 0 || group == self.pid.load(Relaxed) { String::new() } else { process_name(group).unwrap_or_default() };
        let changed = name != f.name;
        if changed && name.is_empty() {
            self.flags.status.lock().unwrap().program_ended();
        }
        // While the shell is in front again its last command still counts, until the next prompt.
        if !name.is_empty() {
            self.flags.agent.store(!agent(&name).is_empty(), Relaxed);
        }
        f.name = name;
        changed
    }

    /// Takes over the state as it is now; says whether that is news.
    fn settle(&self, s: &mut Screen) -> bool {
        let now = self.flags.status.lock().unwrap().now();
        if now == s.now {
            return false;
        }
        if now.state != s.now.state {
            s.since = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        }
        s.now = now;
        true
    }

    fn measured(&self, agent: &str, m: Meter) {
        if !m.limits.is_empty() {
            state().limits.insert((agent.into(), self.account.clone()), m.limits.clone());
        }
        *self.meter.lock().unwrap() = m;
        announce();
    }

    /// Codex tells its numbers only to its own session file.
    fn measure_codex(&self, last: &mut Option<Instant>, now: bool) {
        if !now && last.is_some_and(|t| t.elapsed() < Duration::from_secs(3)) {
            return;
        }
        *last = Some(Instant::now());
        let Some(mut m) = meter::codex(&self.codex_home, &self.cwd, self.started) else { return };
        let twins = world().sessions.iter().filter(|s| s.agent == "codex" && s.cwd == self.cwd).count();
        if twins > 1 {
            m.context = None;       // which of them the file is about is not known
        }
        self.measured("codex", m);
    }

    /// The program went at once or failed: its last words stay until someone
    /// has read them.
    fn linger(&self, code: i32) {
        let what = if code == 0 { format!("{} ended", self.program) } else { format!("{} ended with code {code}", self.program) };
        let note = format!("\r\n\x1b[0m\x1b[2m{what}. Return closes this session.\x1b[0m\r\n");
        self.flags.status.lock().unwrap().report("", Record { state: Doing::Error, message: what, progress: None });
        {
            let mut s = self.screen.lock().unwrap();
            if let Some(c) = &mut s.client {
                let _ = write_frame(c, OUTPUT, note.as_bytes());
            }
            s.vt.write(note.as_bytes());
            self.settle(&mut s);
        }
        self.over.store(true, Relaxed);
        announce();
        let mut go = self.leave.0.lock().unwrap();
        while !*go {
            go = self.leave.1.wait(go).unwrap();
        }
    }

    fn leave(&self) {
        *self.leave.0.lock().unwrap() = true;
        self.leave.1.notify_all();
    }

    fn change(&self, f: impl FnOnce(&mut Status)) {
        f(&mut self.flags.status.lock().unwrap());
        if self.settle(&mut self.screen.lock().unwrap()) {
            announce();
        }
    }

    /// Hangs up, as closing a terminal does; what is still there after a
    /// moment is killed.
    fn end(self: &Arc<Self>) {
        self.leave();
        if self.over.load(Relaxed) {
            return;
        }
        let front = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        let pid = self.pid.load(Relaxed);
        let hit = move |signal| {
            for g in [front, pid] {
                if g > 1 {
                    unsafe { libc::kill(-g, signal) };
                }
            }
        };
        hit(libc::SIGHUP);
        let id = self.id;
        thread(move || {
            std::thread::sleep(Duration::from_secs(3));
            // Gone from the list means gone; its number may be reused by then.
            if state().sessions.contains_key(&id) {
                hit(libc::SIGKILL);
            }
        });
    }

    /// Runs until the program closes the terminal.
    fn pump(self: Arc<Self>, mut child: std::process::Child) {
        let mut buf = vec![0u8; 64 << 10];
        let (mut quiet, mut read) = (true, None);
        loop {
            if !quiet {
                // One more look after the output stops: many programs start
                // and end without a word.
                let mut p = libc::pollfd { fd: self.pty.as_raw_fd(), events: libc::POLLIN, revents: 0 };
                if unsafe { libc::poll(&mut p, 1, 250) } == 0 {
                    quiet = true;
                    let changed = {
                        let mut s = self.screen.lock().unwrap();
                        let front = self.look(&mut s.front);
                        self.settle(&mut s) || front
                    };
                    if changed {
                        announce();
                    }
                    let i = self.info();
                    if i.agent == "codex" {
                        // While it works now and then, and always when it stops.
                        self.measure_codex(&mut read, i.state != "working");
                    }
                }
            }
            let n = match (&self.pty).read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            };
            quiet = false;
            let mut s = self.screen.lock().unwrap();
            // The window first: it is what someone waits for.
            if let Some(c) = &mut s.client {
                if write_frame(c, OUTPUT, &buf[..n]).is_err() {
                    let _ = c.shutdown(std::net::Shutdown::Both);
                    s.client = None;
                    self.flags.attached.store(false, Relaxed);
                }
            }
            s.vt.write(&buf[..n]);
            // Agents spin a character in the title many times a second. That is
            // one fact, "working", and no reason to wake every window.
            let raw = s.vt.title();
            let (title, working) = split_title(&raw);
            self.flags.status.lock().unwrap().title(working);
            let front = self.look(&mut s.front);
            let renamed = title != s.title;
            if renamed {
                s.title = title.to_string();
            }
            let changed = self.settle(&mut s) || front || renamed;
            drop(s);
            if changed {
                announce();
            }
        }
        let code = child.wait().ok().and_then(|s| s.code()).unwrap_or(-1);
        let brief = self.started.elapsed().is_ok_and(|t| t < Duration::from_secs(20));
        if self.hold && !*self.leave.0.lock().unwrap() && (brief || !matches!(code, 0 | 130)) {
            self.linger(code);
        }
        {
            let mut st = state();
            st.sessions.remove(&self.id);
            st.layout.ended(self.id);
        }
        if let Some(mut c) = self.screen.lock().unwrap().client.take() {
            let _ = write_frame(&mut c, EXIT, &code.to_le_bytes());
        }
        announce();
    }
}

/// Takes the status character off a title: "◐ Fix the build" is a program at
/// work, "✳ Fix the build" is Claude waiting.
fn split_title(raw: &str) -> (&str, bool) {
    let mut chars = raw.chars();
    match chars.next() {
        Some(c) if chars.as_str().starts_with(' ') => match c {
            '\u{2801}'..='\u{28ff}' | '◐' | '◑' | '◒' | '◓' | '✢' | '✶' | '✻' | '✽' => (chars.as_str().trim_start(), true),
            '✳' | '·' | '\u{2800}' => (chars.as_str().trim_start(), false),
            _ => (raw, false),
        },
        _ => (raw, false),
    }
}

fn announce() {
    // One at a time, or an older list could arrive last.
    static ORDER: Mutex<()> = Mutex::new(());
    let _order = ORDER.lock().unwrap();
    let new = world();
    let mut st = state();
    if st.last.as_ref() == Some(&new) {
        return;
    }
    if st.last.as_ref().map(|l| &l.layout) != Some(&new.layout) {
        if let Err(e) = save(&new.layout) {
            eprintln!("cannot save the layout: {e}");
        }
    }
    let body = serde_json::to_vec(&new).unwrap();
    st.last = Some(new);
    st.watchers.retain_mut(|w| write_frame(w, SESSIONS, &body).is_ok());
}

fn world() -> World {
    let (sessions, layout) = {
        let st = state();
        (st.sessions.values().cloned().collect::<Vec<_>>(), st.layout.clone())
    };
    let mut list: Vec<Info> = sessions.iter().map(|s| s.info()).collect();
    let limits = state().limits.clone();
    for (i, s) in list.iter_mut().zip(&sessions) {
        i.attention = layout.may_call(s.id, s.screen.lock().unwrap().now.state);
        i.limits = limits.get(&(i.agent.clone(), s.account.clone())).cloned().unwrap_or_default();
    }
    World { sessions: list, layout }
}

fn find(key: &str) -> Result<Arc<Session>, String> {
    let st = state();
    if let Some(s) = key.parse().ok().and_then(|id| st.sessions.get(&id)) {
        return Ok(s.clone());
    }
    let mut hits = st.sessions.values().filter(|s| *s.name.lock().unwrap() == key);
    match (hits.next(), hits.next()) {
        (Some(s), None) => Ok(s.clone()),
        (Some(_), _) => Err(format!("more than one session is called {key}, use its number")),
        _ => Err(format!("no session {key}")),
    }
}

fn folder_name(cwd: &str) -> String {
    PathBuf::from(cwd).file_name().map_or_else(|| "/".into(), |n| n.to_string_lossy().into_owned())
}

fn open_pty(size: Size) -> io::Result<(File, OwnedFd)> {
    let (mut m, mut s) = (0, 0);
    unsafe {
        if libc::openpty(&mut m, &mut s, std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) != 0 {
            return Err(io::Error::last_os_error());
        }
        libc::fcntl(m, libc::F_SETFD, libc::FD_CLOEXEC);
        libc::fcntl(s, libc::F_SETFD, libc::FD_CLOEXEC);
        set_size(m, size);
        let mut t: libc::termios = std::mem::zeroed();
        if libc::tcgetattr(s, &mut t) == 0 {
            t.c_iflag |= libc::IUTF8;
            libc::tcsetattr(s, libc::TCSANOW, &t);
        }
        Ok((File::from_raw_fd(m), OwnedFd::from_raw_fd(s)))
    }
}

fn create(name: Option<String>, command: Vec<String>, cwd: String, mut env: BTreeMap<String, String>, size: Size, place: Place, hold: bool) -> Result<u32, String> {
    env.extend(state().layout.target(&place)?.env.clone());
    let (pty, tty) = open_pty(size).map_err(|e| format!("cannot open a terminal: {e}"))?;
    let program = command.first().ok_or("no command")?;
    let id = {
        let mut st = state();
        st.next += 1;
        st.next
    };
    let account = env.get("CLAUDE_CONFIG_DIR").or(env.get("CODEX_HOME")).cloned().unwrap_or_default();
    let codex_home = env.get("CODEX_HOME").map_or_else(|| PathBuf::from(env.get("HOME").map_or("", |h| h)).join(".codex"), PathBuf::from);
    if std::env::var_os("GMUX_SOCKET").is_some() {
        env.insert("GMUX_SOCKET".into(), socket_path().to_string_lossy().into_owned());
    }
    let io = |fd: &OwnedFd| fd.try_clone().map_err(|e| e.to_string());
    let mut cmd = Command::new(program);
    cmd.args(&command[1..]).current_dir(&cwd).env_clear().envs(&env).env("GMUX_SESSION", id.to_string());
    cmd.stdin(io(&tty)?).stdout(io(&tty)?).stderr(io(&tty)?);
    unsafe {
        cmd.pre_exec(|| {
            for s in 1..32 {
                libc::signal(s, libc::SIG_DFL);
            }
            if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY as _, 0) < 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let child = cmd.spawn().map_err(|e| format!("cannot run {program}: {e}"))?;
    drop(tty);
    let flags = Arc::new(Flags::default());
    let mut vt = Terminal::new(size.cols, size.rows);
    let (w, h) = cell(size);
    vt.resize(size.cols, size.rows, w, h);
    vt.set_effects(Box::new(Answers { pty: pty.as_raw_fd(), flags: flags.clone() }));
    let name = Mutex::new(name.unwrap_or_else(|| folder_name(&cwd)));
    let s = Arc::new(Session {
        id,
        name,
        program: if command.iter().any(|a| a == "-c") { command.last().unwrap().split(' ').next().unwrap().into() } else { String::new() },
        cwd,
        pid: AtomicI32::new(child.id() as i32),
        pty,
        flags,
        screen: Mutex::new(Screen { vt, client: None, turn: 0, title: String::new(), now: Record::default(), since: 0, front: Front::default() }),
        started: SystemTime::now(),
        account,
        codex_home,
        meter: Mutex::default(),
        hold,
        over: AtomicBool::new(false),
        leave: Default::default(),
    });
    {
        let mut st = state();
        st.sessions.insert(id, s.clone());
        // The place may have gone meanwhile; the session still needs one.
        if st.layout.started(id, &place).is_err() {
            st.layout.started(id, &Place::default())?;
        }
    }
    crate::dirs::remember(&s.cwd);
    announce();
    thread(move || s.pump(child));
    Ok(id)
}

fn attach(s: Arc<Session>, mut conn: UnixStream, size: Size) -> io::Result<()> {
    let out = conn.try_clone()?;
    // A window that stops reading must not hold up the program for ever.
    out.set_write_timeout(Some(Duration::from_secs(5)))?;
    let me = {
        let mut screen = s.screen.lock().unwrap();
        if let Some(mut old) = screen.client.take() {
            let _ = write_frame(&mut old, TAKEN, &[]);
        }
        // First to the new size, so the replay is laid out for this window.
        s.resize(&mut screen, size);
        let mut out = out;
        write_frame(&mut out, OUTPUT, &screen.vt.replay())?;
        screen.client = Some(out);
        s.flags.attached.store(true, Relaxed);
        screen.turn += 1;
        screen.turn
    };
    announce();
    let mut body = Vec::new();
    while let Ok(Some(kind)) = read_frame(&mut conn, &mut body) {
        match kind {
            INPUT if s.over.load(Relaxed) => {
                if body.contains(&b'\r') {
                    s.leave();
                }
            }
            INPUT => {
                if (&s.pty).write_all(&body).is_err() {
                    break;
                }
                // Not for mouse and focus reports, which nobody typed.
                if !body.starts_with(b"\x1b[") {
                    s.change(Status::typed);
                }
            }
            RESIZE => {
                if let Ok(size) = serde_json::from_slice(&body) {
                    s.resize(&mut s.screen.lock().unwrap(), size);
                }
            }
            _ => {}
        }
    }
    {
        let mut screen = s.screen.lock().unwrap();
        if screen.turn == me {
            screen.client = None;
            s.flags.attached.store(false, Relaxed);
        }
    }
    announce();
    Ok(())
}

fn answer(req: Request) -> Result<Reply, String> {
    Ok(match req {
        Request::New { name, command, cwd, env, size, place, hold } => Reply { id: Some(create(name, command, cwd, env, size, place, hold)?), ..Default::default() },
        Request::List => Reply { sessions: Some(world().sessions), ..Default::default() },
        Request::Meter { session, meter } => {
            find(&session)?.measured("claude", meter);
            Reply::default()
        }
        Request::Text { session } => {
            Reply { text: Some(find(&session)?.screen.lock().unwrap().vt.text()), ..Default::default() }
        }
        Request::Send { session, text, enter, force } => {
            let s = find(&session)?;
            let now = s.screen.lock().unwrap().now.clone();
            if now.state.blocked() && !force {
                let what = if now.message.is_empty() { now.state.name() } else { &now.message };
                return Err(format!("{} waits for an answer ({what}); this text would be taken for one. Look first, or use --force", s.name.lock().unwrap()));
            }
            let put = |b: &[u8]| (&s.pty).write_all(b).map_err(|e| e.to_string());
            if !text.is_empty() {
                // An escape in the text could end the paste early and type commands.
                let clean: String = text.chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect();
                if s.screen.lock().unwrap().vt.bracketed_paste() {
                    put(format!("\x1b[200~{clean}\x1b[201~").as_bytes())?;
                } else {
                    put(clean.replace('\n', "\r").as_bytes())?;
                }
            }
            if enter {
                // Separate from the paste, or some programs take it as part of it.
                std::thread::sleep(Duration::from_millis(30));
                put(b"\r")?;
            }
            Reply::default()
        }
        Request::Kill { sessions } => {
            // All of them exist, or nothing is ended.
            let all: Vec<_> = sessions.iter().map(|s| find(s)).collect::<Result<_, _>>()?;
            all.iter().for_each(|s| s.end());
            Reply::default()
        }
        Request::Seen { session } => {
            find(&session)?.change(Status::seen);
            Reply::default()
        }
        Request::Edit { edit } => {
            let id = state().layout.edit(edit)?;
            announce();
            Reply { id, ..Default::default() }
        }
        Request::Rename { session, name } => {
            let s = find(&session)?;
            let name = name.trim();
            *s.name.lock().unwrap() = if name.is_empty() { folder_name(&s.cwd) } else { name.into() };
            announce();
            Reply::default()
        }
        Request::Version => Reply { text: Some(env!("CARGO_PKG_VERSION").into()), ..Default::default() },
        Request::Attach { .. } | Request::Watch => unreachable!(),
    })
}

fn serve_client(mut conn: UnixStream) -> io::Result<()> {
    let mut body = Vec::new();
    while let Some(kind) = read_frame(&mut conn, &mut body)? {
        if kind != REQUEST {
            continue;
        }
        let reply = match serde_json::from_slice(&body) {
            Err(e) => Err(format!("bad request: {e}")),
            Ok(Request::Attach { session, size }) => match find(&session) {
                Ok(s) => return attach(s, conn, size),
                Err(e) => Err(e),
            },
            Ok(Request::Watch) => {
                let list = world();
                conn.set_write_timeout(Some(Duration::from_secs(1)))?;
                write_frame(&mut conn, SESSIONS, &serde_json::to_vec(&list)?)?;
                state().watchers.push(conn);
                return Ok(());
            }
            Ok(req) => answer(req),
        };
        let reply = reply.unwrap_or_else(|e| Reply { error: Some(e), ..Default::default() });
        write_frame(&mut conn, REPLY, &serde_json::to_vec(&reply)?)?;
    }
    Ok(())
}

fn thread(f: impl FnOnce() + Send + 'static) {
    std::thread::Builder::new().stack_size(512 << 10).spawn(f).expect("cannot start a thread");
}

fn same_user(conn: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    unsafe { libc::getpeereid(conn.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::getuid() }
}

pub fn run() -> io::Result<()> {
    let path = socket_path();
    let dir = path.parent().unwrap();
    fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    // One service per socket. The lock goes away with the process.
    let lock = File::create(path.with_extension("lock"))?;
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err(io::Error::new(io::ErrorKind::AddrInUse, "gmux is already running"));
    }
    let _ = fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600))?;
    unsafe { libc::signal(libc::SIGHUP, libc::SIG_IGN) };
    for conn in listener.incoming() {
        let conn = conn?;
        if same_user(&conn) {
            thread(move || drop(serve_client(conn)));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::split_title;

    #[test]
    fn titles() {
        assert_eq!(split_title("◐ Fix it"), ("Fix it", true));
        assert_eq!(split_title("⠂ Fix it"), ("Fix it", true));
        assert_eq!(split_title("✳ Fix it"), ("Fix it", false));
        assert_eq!(split_title("~/work"), ("~/work", false));
        assert_eq!(split_title("a b"), ("a b", false));
        assert_eq!(split_title(""), ("", false));
    }
}
