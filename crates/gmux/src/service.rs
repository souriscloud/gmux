//! The background process that owns every terminal. Threads block on their
//! file descriptors, so an idle service uses no CPU at all.

use crate::agents::{self, by_name as agent, Homes, Saved};
use crate::git;
use crate::layout::{Layout, Place};
use crate::meter::{self, Limit, Meter};
use crate::proto::*;
use crate::status::{Record, State as Doing, Status};
use crate::vt::{Effects, Step, Terminal};
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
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

/// A thread that failed while it held a lock must not take the rest with it.
trait Guard<T> {
    fn guard(&self) -> MutexGuard<'_, T>;
}

impl<T> Guard<T> for Mutex<T> {
    fn guard(&self) -> MutexGuard<'_, T> {
        self.lock().unwrap_or_else(|e| e.into_inner())
    }
}

struct Session {
    id: u32,
    name: Mutex<String>,
    /// Where its program is now.
    cwd: Mutex<String>,
    program: String,
    pid: AtomicI32,
    pty: File,
    flags: Arc<Flags>,
    screen: Mutex<Screen>,
    started: SystemTime,
    homes: Homes,
    /// Of the agent that runs, or ran last; with the file for Codex.
    conversation: Mutex<(String, PathBuf)>,
    /// Started as a shell, whatever was typed into it since.
    plain: bool,
    /// What describes its terminal, see `Saved`.
    kept: BTreeMap<String, String>,
    /// Could not be opened again: why, and what it was.
    problem: Option<(String, Saved)>,
    /// What it was before a restart, until the agent in its shell shows up.
    was: Mutex<Option<Saved>>,
    /// Ended from outside, as in a shutdown; it is still worth opening again.
    lost: AtomicBool,
    git: Mutex<(String, u32)>,
    /// Git runs, and should once more.
    asking: Mutex<(bool, bool)>,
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
    asked: Option<Instant>,
}

struct State {
    next: u32,
    sessions: BTreeMap<u32, Arc<Session>>,
    watchers: Vec<UnixStream>,
    last: Option<World>,
    layout: Layout,
    /// By agent and account.
    limits: BTreeMap<(String, PathBuf), Vec<Limit>>,
    problems: Vec<String>,
    saved: Vec<Saved>,
    closing: bool,
}

fn state() -> MutexGuard<'static, State> {
    static S: OnceLock<Mutex<State>> = OnceLock::new();
    let new = || {
        Mutex::new(State {
            next: 0, sessions: BTreeMap::new(), watchers: Vec::new(), last: None, layout: Layout::new(), limits: BTreeMap::new(),
            problems: Vec::new(), saved: Vec::new(), closing: false,
        })
    };
    S.get_or_init(new).guard()
}

fn file(name: &str) -> PathBuf {
    socket_path().with_extension(name)
}

/// Whole or not at all, and only for this user: it can hold variables.
fn save(name: &str, what: &impl serde::Serialize) {
    let write = || {
        let new = file(&format!("{name}.new"));
        // Only what can be read back replaces the last good one.
        let mut f = fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?;
        f.write_all(&serde_json::to_vec_pretty(what)?)?;
        fs::rename(new, file(name))
    };
    if let Err(e) = write() {
        problem(format!("Your spaces and sessions cannot be saved right now ({e}). gmux goes on and tries again with the next change."));
    }
}

/// Shown in the window until dismissed. Never while the state is locked.
fn problem(text: String) {
    { let _ = std::io::Write::write_fmt(&mut std::io::stderr(), format_args!("gmux: {text}\n")); }
    let mut st = state();
    if !st.problems.contains(&text) {
        st.problems.push(text);
    }
}

/// Reads one of our files; one that makes no sense is put aside, not lost.
fn load<T>(name: &str, read: impl Fn(&str) -> Result<T, String>) -> Option<T> {
    let text = match fs::read_to_string(file(name)) {
        Ok(t) => t,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return None,
        Err(e) => {
            problem(format!("{} cannot be read ({e}).", file(name).display()));
            return None;
        }
    };
    match read(&text) {
        Ok(v) => Some(v),
        Err(e) => {
            let secs = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
            let aside = file(&format!("{name}.damaged-{secs}"));
            let _ = fs::rename(file(name), &aside);
            problem(format!("{} was damaged ({e}). It is kept as {}.", file(name).display(), aside.display()));
            None
        }
    }
}

/// Spaces as they were, and the sessions that were open.
fn restore() {
    let saved: Vec<Saved> = load("sessions.json", |t| serde_json::from_str(t).map_err(|e| e.to_string())).unwrap_or_default();
    let mut ids: HashSet<u32> = saved.iter().map(|s| s.id).collect();
    let read = |t: &str| Layout::load(t, &ids);
    let there = file("layout.json").exists();
    let layout = load("layout.json", read).or_else(|| {
        let old = load("layout.backup.json", read)?;
        problem(format!("The list of your spaces was {}. This is how they were when gmux last started.", if there { "damaged" } else { "missing" }));
        Some(old)
    });
    let layout = layout.unwrap_or_else(Layout::new);
    if !layout.on("resume") {
        ids.clear();
    }
    {
        let mut st = state();
        st.layout = layout;
        st.next = ids.iter().copied().max().unwrap_or(0);
        if ids.is_empty() {
            st.layout.keep(&ids);
        }
        save_unlocked(st, "layout.backup.json");
    }
    let mut again = ids.clone();
    for (n, s) in saved.into_iter().filter(|s| ids.contains(&s.id)).enumerate() {
        if !again.remove(&s.id) {
            continue;       // the same number twice
        }
        let what = if s.name.is_empty() { s.cwd.clone() } else { s.name.clone() };
        if let Err(e) = reopen(s, n) {
            problem(format!("{what} could not be opened again: {e}"));
        }
    }
    // Whatever has no session after all.
    let mut st = state();
    let alive = st.sessions.keys().copied().collect();
    st.layout.keep(&alive);
}

fn save_unlocked(st: MutexGuard<State>, name: &str) {
    let l = st.layout.clone();
    drop(st);
    save(name, &l);
}

/// One session as it was: the agent in its conversation, or a shell.
fn reopen(s: Saved, nth: usize) -> Result<(), String> {
    let place = Place { near: Some(s.id), ..Default::default() };
    let mut env = s.env.clone();
    for k in agents::KEPT {
        // From an app that has moved since: this one's own is right.
        if let Ok(v) = std::env::var(k) {
            if !env.contains_key(k) || (k.starts_with("TERMINFO") && !PathBuf::from(&env[k]).exists()) {
                env.insert(k.into(), v);
            }
        }
    }
    env.extend(state().layout.target(&place)?.env.clone());
    let homes = Homes::new(&env);
    let size = Size { cols: 120, rows: 36, width: 0, height: 0 };
    let new = |cwd: String, command, conversation: String, problem| {
        create(New { id: Some(s.id), name: Some(s.name.clone()), command, cwd, env: env.clone(), size, place: place.clone(), hold: !s.agent.is_empty() && !s.shell, plain: s.shell || s.agent.is_empty(), conversation, was: (s.shell && !s.agent.is_empty()).then(|| s.clone()), problem })
    };
    if !PathBuf::from(&s.cwd).is_dir() {
        // Elsewhere the agent would work on the wrong files.
        let text = format!("The folder {} is not there any more, so {} was not started", s.cwd, if s.agent.is_empty() { "this shell" } else { &s.agent });
        new("/".into(), vec!["/usr/bin/true".into()], s.conversation.clone(), Some((text, s.clone())))?;
        return Ok(());
    }
    let known = agents::exists(&s.agent, &s.conversation, &homes);
    if !known && !s.conversation.is_empty() && s.working {
        problem(format!("The conversation of {} is not on disk any more, so {} started a new one.", s.name, s.agent));
    }
    let l = state().layout.clone();
    let carry_on = known && s.working && l.on("carry_on");
    let settings = (s.agent == "claude" && l.on("claude_meter")).then(|| meter::claude_settings(&homes.claude, socket_path().parent().unwrap_or("/".as_ref())).ok()).flatten();
    let conversation = if known { s.conversation.clone() } else { String::new() };
    let mut command = agents::command(&s.agent, &conversation, carry_on, settings.as_deref()).map_err(|e| e.to_string())?;
    if s.shell && !s.agent.is_empty() {
        let sh = meter::quoted(command[0].as_ref());
        let line = command.pop().unwrap_or_default();
        command.push(format!("{line}; exec {sh} -l"));
    }
    if nth > 0 {
        // Not a dozen agents in the same moment.
        let wait = format!("{:.1}", nth.min(40) as f64 * 0.4);
        command.splice(0..0, ["/bin/sh", "-c", "sleep \"$0\"; exec \"$@\"", &wait].map(String::from));
    }
    new(s.cwd.clone(), command, conversation, None)?;
    if s.working && !carry_on {
        if let Ok(x) = find(&s.id.to_string()) {
            x.change(|st| st.report("gmux", Record { state: Doing::Error, message: "Interrupted by a restart".into(), progress: None }));
        }
    }
    Ok(())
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
        self.flags.status.guard().bell();
    }

    fn status(&mut self, id: String, record: Option<Record>) {
        let mut s = self.flags.status.guard();
        match record {
            Some(r) => s.report(&id, r),
            None => s.clear(&id),
        }
    }

    fn notification(&mut self, title: String, body: String) {
        self.flags.status.guard().notification(&title, &body);
    }

    fn progress(&mut self, on: bool, failed: bool, percent: Option<u8>) {
        self.flags.status.guard().progress(on, failed, percent);
    }

    fn shell(&mut self, step: Step) {
        let mut s = self.flags.status.guard();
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
            let s = self.screen.guard();
            (s.title.clone(), s.now.clone(), s.since, s.front.name.clone())
        };
        let meter = self.meter.guard().clone();
        let (branch, changes) = self.git.guard().clone();
        let running = if front.is_empty() { self.program.clone() } else { front };
        Info {
            id: self.id,
            name: self.name.guard().clone(),
            title,
            agent: agent(&running).into(),
            running,
            resumes: !self.conversation.guard().0.is_empty(),
            branch,
            changes,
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
            cwd: self.cwd.guard().clone(),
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
        // Output can come in thousands of pieces a second.
        if group == f.group && f.asked.is_some_and(|t| t.elapsed() < Duration::from_millis(50)) {
            return false;
        }
        f.asked = Some(now());
        if group != f.group {
            f.group = group;
            f.until = Some(now() + Duration::from_secs(1));
        } else if f.until.is_some_and(|t| now() > t) {
            f.until = None;
        }
        // The shell itself in front: it waits, or it runs `program` for us, or
        // an agent it was given to open again, in its own group.
        let name = if group <= 0 || (group == self.pid.load(Relaxed) && !self.plain) {
            String::new()
        } else if group == self.pid.load(Relaxed) {
            agents::group(group).into_iter().filter_map(process_name).find(|n| !agent(n).is_empty()).unwrap_or_default()
        } else {
            process_name(group).unwrap_or_default()
        };
        let changed = name != f.name;
        if changed && name.is_empty() {
            self.flags.status.guard().program_ended();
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
        let now = self.flags.status.guard().now();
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
            state().limits.insert((agent.into(), self.account(agent)), m.limits.clone());
        }
        *self.meter.guard() = m;
        announce();
    }

    fn account(&self, agent: &str) -> PathBuf {
        if agent == "codex" { self.homes.codex.clone() } else { self.homes.claude.clone() }
    }

    /// Which conversation its agent is in, where, and in which state the
    /// folder is. Asked each time the output pauses.
    fn learn(self: &Arc<Self>, last: &mut Option<Instant>) {
        let front = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        let i = self.info();
        // `shell -c claude` leaves it in the shell's own group.
        let mut them = agents::group(front);
        them.retain(|p| !i.agent.is_empty() && process_name(*p).is_some_and(|n| agent(&n) == i.agent));
        if let Some(d) = agents::folder(*them.first().unwrap_or(&front)) {
            *self.cwd.guard() = d;
        }
        self.look_at_git();
        if i.agent == "codex" {
            // While it works now and then, and always when it stops.
            if i.state == "working" && last.is_some_and(|t| t.elapsed() < Duration::from_secs(3)) {
                return;
            }
            *last = Some(Instant::now());
            self.learn_codex();
        } else if let Some(id) = them.iter().find_map(|p| agents::conversation(&i.agent, *p, &self.homes)) {
            self.conversation.guard().0 = id;
        }
    }

    /// Codex tells its numbers only to its own session file.
    fn learn_codex(&self) {
        let cwd = self.cwd.guard().clone();
        let (mine, mut path) = self.conversation.guard().clone();
        let mut others = Vec::new();
        let mut twins = false;
        let all: Vec<_> = state().sessions.values().filter(|s| s.id != self.id).cloned().collect();
        for s in all {
            let id = s.conversation.guard().0.clone();
            twins |= *s.cwd.guard() == cwd && s.info().agent == "codex";
            others.push(id);
        }
        // With another one here, a new file may be that one's.
        if mine.is_empty() || !twins {
            others.push(mine.clone());
            if let Some(new) = meter::codex_file(&self.homes.codex, &cwd, self.started, &others) {
                // One that is older than the one in use was left behind.
                let made = |p: &PathBuf| p.metadata().and_then(|m| m.modified()).ok();
                if mine.is_empty() || made(&new.1) > made(&path) {
                    path = new.1.clone();
                    *self.conversation.guard() = new;
                }
            }
        }
        if path.as_os_str().is_empty() && !mine.is_empty() {
            path = meter::codex_by_id(&self.homes.codex, &mine).unwrap_or_default();
            self.conversation.guard().1 = path.clone();
        }
        if let Some(m) = meter::codex(&path) {
            self.measured("codex", m);
        }
    }

    fn look_at_git(self: &Arc<Self>) {
        if !state().layout.on("git") {
            *self.git.guard() = Default::default();
            return;
        }
        {
            let mut a = self.asking.guard();
            let running = a.0;
            *a = (true, running);
            if running {
                return;
            }
        }
        let s = self.clone();
        thread(move || loop {
            let dir = s.cwd.guard().clone();
            let new = git::look(&dir).unwrap_or_default();
            let news = std::mem::replace(&mut *s.git.guard(), new.clone()) != new;
            if news {
                announce();
            }
            std::thread::sleep(Duration::from_secs(2));
            let mut a = s.asking.guard();
            if !a.1 {
                a.0 = false;
                return;
            }
            a.1 = false;
        });
    }

    /// What it takes to open it again; none if it ended by itself.
    fn saved(&self) -> Option<Saved> {
        if let Some((_, s)) = &self.problem {
            return Some(s.clone());
        }
        if self.over.load(Relaxed) && !self.lost.load(Relaxed) {
            return None;
        }
        let i = self.info();
        {
            let mut was = self.was.guard();
            if !i.agent.is_empty() || self.started.elapsed().is_ok_and(|t| t > Duration::from_secs(60)) {
                *was = None;
            }
            if let Some(w) = &*was {
                return Some(w.clone());
            }
        }
        let name = if i.name == folder_name(&i.cwd) { String::new() } else { i.name };
        let conversation = if i.agent.is_empty() { String::new() } else { self.conversation.guard().0.clone() };
        Some(Saved { id: self.id, name, cwd: i.cwd, agent: i.agent, conversation, shell: self.plain, working: i.state == "working", env: self.kept.clone() })
    }

    /// The program went at once or failed: its last words stay until someone
    /// has read them.
    fn linger(&self, code: i32) {
        let what = match (&self.problem, code) {
            (Some((p, _)), _) => p.clone(),
            (_, 0) => format!("{} ended", self.program),
            (_, 127) => format!("{} is not installed, or not in your shell's PATH", self.program),
            _ => format!("{} ended with code {code}", self.program),
        };
        let note = format!("\r\n\x1b[0m\x1b[2m{what}. Return closes this session.\x1b[0m\r\n");
        self.flags.status.guard().report("", Record { state: Doing::Error, message: what, progress: None });
        {
            let mut s = self.screen.guard();
            if let Some(c) = &mut s.client {
                let _ = write_frame(c, OUTPUT, note.as_bytes());
            }
            s.vt.write(note.as_bytes());
            self.settle(&mut s);
        }
        self.over.store(true, Relaxed);
        announce();
        let mut go = self.leave.0.guard();
        while !*go {
            go = self.leave.1.wait(go).unwrap_or_else(|e| e.into_inner());
        }
    }

    fn leave(&self) {
        *self.leave.0.guard() = true;
        self.leave.1.notify_all();
    }

    fn change(&self, f: impl FnOnce(&mut Status)) {
        f(&mut self.flags.status.guard());
        if self.settle(&mut self.screen.guard()) {
            announce();
        }
    }

    fn signaller(&self) -> impl Fn(i32) + Send + 'static {
        let front = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        let pid = self.pid.load(Relaxed);
        move |signal| {
            for g in [front, pid] {
                if g > 1 {
                    unsafe { libc::kill(-g, signal) };
                }
            }
        }
    }

    /// Hangs up, as closing a terminal does; what is still there after a
    /// moment is killed.
    fn end(self: &Arc<Self>) {
        self.leave();
        if self.over.load(Relaxed) {
            return;
        }
        let hit = self.signaller();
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
                        let mut s = self.screen.guard();
                        (s.front.until, s.front.asked) = (Some(Instant::now()), None);
                        let front = self.look(&mut s.front);
                        self.settle(&mut s) || front
                    };
                    if changed {
                        announce();
                    }
                    self.learn(&mut read);
                    announce();
                    save_sessions();
                }
            }
            let n = match (&self.pty).read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            };
            quiet = false;
            let mut s = self.screen.guard();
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
            self.flags.status.guard().title(working);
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
        let end = child.wait().unwrap_or_default();
        let code = end.code().unwrap_or(-1);
        // At a shutdown the programs may be stopped a moment before we are.
        if !*self.leave.0.guard() && (end.signal().is_some() || matches!(code, 129 | 137 | 143)) {
            self.lost.store(true, Relaxed);
            if !self.hold {
                std::thread::sleep(Duration::from_secs(3));
            }
        }
        let brief = self.started.elapsed().is_ok_and(|t| t < Duration::from_secs(20));
        if self.problem.is_some() || (self.hold && !*self.leave.0.guard() && (brief || !matches!(code, 0 | 130))) {
            self.linger(code);
        }
        {
            let mut st = state();
            st.sessions.remove(&self.id);
            st.layout.ended(self.id);
        }
        if let Some(mut c) = self.screen.guard().client.take() {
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
    let _order = ORDER.guard();
    let mut new = world();
    let old = {
        let st = state();
        if st.closing || st.last.as_ref() == Some(&new) {
            return;
        }
        st.last.as_ref().map(|l| l.layout.clone())
    };
    if old.as_ref() != Some(&new.layout) {
        save("layout.json", &new.layout);
        new.problems = state().problems.clone();
    }
    save_sessions();
    let mut st = state();
    let Ok(body) = serde_json::to_vec(&new) else { return };
    st.last = Some(new);
    st.watchers.retain_mut(|w| write_frame(w, SESSIONS, &body).is_ok());
}

fn save_sessions() {
    // The file must not end up older than what is remembered of it.
    static ORDER: Mutex<()> = Mutex::new(());
    let _order = ORDER.guard();
    let all: Vec<_> = state().sessions.values().cloned().collect();
    let new: Vec<Saved> = all.iter().filter_map(|s| s.saved()).collect();
    {
        let mut st = state();
        if st.closing || st.saved == new {
            return;
        }
        st.saved = new.clone();
    }
    save("sessions.json", &new);
}

fn world() -> World {
    let (sessions, layout, problems) = {
        let st = state();
        (st.sessions.values().cloned().collect::<Vec<_>>(), st.layout.clone(), st.problems.clone())
    };
    let mut list: Vec<Info> = sessions.iter().map(|s| s.info()).collect();
    let limits = state().limits.clone();
    for (i, s) in list.iter_mut().zip(&sessions) {
        i.attention = layout.may_call(s.id, s.screen.guard().now.state);
        i.limits = limits.get(&(i.agent.clone(), s.account(&i.agent))).cloned().unwrap_or_default();
    }
    World { sessions: list, layout, problems }
}

fn find(key: &str) -> Result<Arc<Session>, String> {
    let st = state();
    if let Some(s) = key.parse().ok().and_then(|id| st.sessions.get(&id)) {
        return Ok(s.clone());
    }
    let mut hits = st.sessions.values().filter(|s| *s.name.guard() == key);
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

struct New {
    /// The number it had before.
    id: Option<u32>,
    name: Option<String>,
    command: Vec<String>,
    cwd: String,
    env: BTreeMap<String, String>,
    size: Size,
    place: Place,
    hold: bool,
    plain: bool,
    conversation: String,
    was: Option<Saved>,
    problem: Option<(String, Saved)>,
}

fn create(new: New) -> Result<u32, String> {
    let New { id, name, command, cwd, mut env, size, place, hold, plain, conversation, was, problem } = new;
    env.extend(state().layout.target(&place)?.env.clone());
    if !PathBuf::from(&cwd).is_dir() {
        return Err(format!("the folder {cwd} is not there"));
    }
    let (pty, tty) = open_pty(size).map_err(|e| format!("cannot open a terminal: {e}"))?;
    let program = command.first().ok_or("no command")?;
    let id = id.unwrap_or_else(|| {
        let mut st = state();
        st.next += 1;
        st.next
    });
    let homes = Homes::new(&env);
    let kept = env.iter().filter(|(k, _)| agents::KEPT.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect();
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
    let cwd = problem.as_ref().map_or(cwd, |(_, s)| s.cwd.clone());
    let name = Mutex::new(name.filter(|n| !n.is_empty()).unwrap_or_else(|| folder_name(&cwd)));
    let s = Arc::new(Session {
        id,
        name,
        program: if problem.is_none() && !plain && command.iter().skip(1).any(|a| a == "-c") && !(command[0] == "/bin/sh" && command.last().is_some_and(|l| l == "-l")) { command.last().and_then(|l| l.split(' ').next()).unwrap_or("").into() } else { String::new() },
        cwd: Mutex::new(cwd),
        pid: AtomicI32::new(child.id() as i32),
        pty,
        flags,
        screen: Mutex::new(Screen { vt, client: None, turn: 0, title: String::new(), now: Record::default(), since: 0, front: Front::default() }),
        started: SystemTime::now(),
        homes,
        conversation: Mutex::new((conversation, PathBuf::new())),
        plain,
        kept,
        problem,
        was: Mutex::new(was),
        lost: AtomicBool::new(false),
        git: Mutex::default(),
        asking: Mutex::default(),
        meter: Mutex::default(),
        hold,
        over: AtomicBool::new(false),
        leave: Default::default(),
    });
    {
        let mut st = state();
        st.sessions.insert(id, s.clone());
        // One that is back has its place already. For a new one it may have
        // gone meanwhile; the session still needs one.
        if !st.layout.sessions().contains(&id) && st.layout.started(id, &place).is_err() {
            st.layout.started(id, &Place::default())?;
        }
    }
    crate::dirs::remember(&s.cwd.guard());
    announce();
    thread(move || s.pump(child));
    Ok(id)
}

fn attach(s: Arc<Session>, mut conn: UnixStream, size: Size) -> io::Result<()> {
    let out = conn.try_clone()?;
    // A window that stops reading must not hold up the program for ever.
    out.set_write_timeout(Some(Duration::from_secs(5)))?;
    let me = {
        let mut screen = s.screen.guard();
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
                    s.resize(&mut s.screen.guard(), size);
                }
            }
            _ => {}
        }
    }
    {
        let mut screen = s.screen.guard();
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
        Request::New { name, command, cwd, env, size, place, hold } => {
            let new = New { id: None, name, plain: !hold, command, cwd, env, size, place, hold, conversation: String::new(), was: None, problem: None };
            Reply { id: Some(create(new)?), ..Default::default() }
        }
        Request::Find { text } => {
            let text = text.to_lowercase();
            let all: Vec<_> = state().sessions.values().cloned().collect();
            let mut found = Vec::new();
            for s in all.iter().filter(|_| !text.trim().is_empty()) {
                let t = s.screen.guard().vt.text();
                // The latest first, and not the same line over and over.
                let mut seen = HashSet::new();
                found.extend(t.lines().rev().map(str::trim).filter(|l| l.to_lowercase().contains(&text) && seen.insert(l.to_string())).take(20).map(|l| (s.id, l.chars().take(300).collect())));
            }
            Reply { found: Some(found), ..Default::default() }
        }
        Request::Dismiss => {
            state().problems.clear();
            announce();
            Reply::default()
        }
        Request::List => Reply { sessions: Some(world().sessions), ..Default::default() },
        Request::Meter { session, meter } => {
            find(&session)?.measured("claude", meter);
            Reply::default()
        }
        Request::Text { session } => {
            Reply { text: Some(find(&session)?.screen.guard().vt.text()), ..Default::default() }
        }
        Request::Send { session, text, enter, force } => {
            let s = find(&session)?;
            let now = s.screen.guard().now.clone();
            if now.state.blocked() && !force {
                let what = if now.message.is_empty() { now.state.name() } else { &now.message };
                return Err(format!("{} waits for an answer ({what}); this text would be taken for one. Look first, or use --force", s.name.guard()));
            }
            let put = |b: &[u8]| (&s.pty).write_all(b).map_err(|e| e.to_string());
            if !text.is_empty() {
                // An escape in the text could end the paste early and type commands.
                let clean: String = text.chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect();
                if s.screen.guard().vt.bracketed_paste() {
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
            *s.name.guard() = if name.is_empty() { folder_name(&s.cwd.guard()) } else { name.into() };
            announce();
            Reply::default()
        }
        Request::Version => Reply { text: Some(env!("CARGO_PKG_VERSION").into()), ..Default::default() },
        Request::Attach { .. } | Request::Watch => return Err("not here".into()),
    })
}

/// Taken until the sessions are back.
static READY: std::sync::RwLock<()> = std::sync::RwLock::new(());

fn serve_client(mut conn: UnixStream) -> io::Result<()> {
    drop(READY.read());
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
    if let Err(e) = std::thread::Builder::new().stack_size(512 << 10).spawn(f) {
        { let _ = std::io::Write::write_fmt(&mut std::io::stderr(), format_args!("gmux: cannot start a thread: {e}\n")); }
    }
}

fn same_user(conn: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    unsafe { libc::getpeereid(conn.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::getuid() }
}

/// The socket, and the lock that says it is ours.
fn open() -> io::Result<(File, u64)> {
    let path = socket_path();
    fs::DirBuilder::new().recursive(true).mode(0o700).create(path.parent().unwrap_or("/".as_ref()))?;
    // One service per socket. The lock goes away with the process.
    let lock = File::create(path.with_extension("lock"))?;
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err(io::Error::new(io::ErrorKind::AddrInUse, "gmux is already running"));
    }
    let _ = fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600))?;
    let node = path.metadata()?.ino();
    thread(move || {
        for conn in listener.incoming() {
            match conn {
                Ok(c) if same_user(&c) => thread(move || drop(serve_client(c))),
                Ok(_) => {}
                // Such as too many open files: that passes.
                Err(_) => std::thread::sleep(Duration::from_millis(100)),
            }
        }
    });
    Ok((lock, node))
}

/// Sleeps until our folder changes or someone asks us to end.
struct Events(OwnedFd);

impl Events {
    fn new() -> io::Result<Events> {
        let q = unsafe { libc::kqueue() };
        if q < 0 {
            return Err(io::Error::last_os_error());
        }
        let e = Events(unsafe { OwnedFd::from_raw_fd(q) });
        for s in [libc::SIGTERM, libc::SIGINT] {
            unsafe { libc::signal(s, libc::SIG_IGN) };
            e.add(s as usize, libc::EVFILT_SIGNAL, 0);
        }
        Ok(e)
    }

    fn add(&self, ident: usize, filter: i16, fflags: u32) {
        let k = libc::kevent { ident, filter, flags: libc::EV_ADD | libc::EV_CLEAR, fflags, data: 0, udata: std::ptr::null_mut() };
        unsafe { libc::kevent(self.0.as_raw_fd(), &k, 1, std::ptr::null_mut(), 0, std::ptr::null()) };
    }

    fn folder(&self) -> Option<File> {
        let f = File::open(socket_path().parent()?).ok()?;
        self.add(f.as_raw_fd() as usize, libc::EVFILT_VNODE, libc::NOTE_WRITE | libc::NOTE_DELETE | libc::NOTE_RENAME);
        Some(f)
    }

    /// True when it is time to end.
    fn wait(&self) -> bool {
        let mut k: libc::kevent = unsafe { std::mem::zeroed() };
        let n = unsafe { libc::kevent(self.0.as_raw_fd(), std::ptr::null(), 0, &mut k, 1, std::ptr::null()) };
        n == 1 && k.filter == libc::EVFILT_SIGNAL
    }
}

pub fn run() -> io::Result<()> {
    unsafe { libc::signal(libc::SIGHUP, libc::SIG_IGN) };
    let events = Events::new()?;
    // Whoever connects during this waits in the queue of the socket.
    let hold = READY.write();
    let mut ours = open()?;
    restore();
    drop(hold);
    announce();
    let mut folder = events.folder();
    loop {
        // Looked at once before the first wait too, in case it changed meanwhile.
        let there = |ours: &(File, u64)| socket_path().metadata().is_ok_and(|m| m.ino() == ours.1);
        while !there(&ours) {
            // Someone deleted or moved it. The sessions live on, so they need a door.
            match open() {
                Ok(new) => {
                    ours = new;
                    let (l, s) = { let st = state(); (st.layout.clone(), st.saved.clone()) };
                    save("layout.json", &l);
                    save("sessions.json", &s);
                    problem("gmux's own folder was deleted or moved while it ran. Your sessions are fine, and it was written again.".into());
                    announce();
                }
                Err(_) => std::thread::sleep(Duration::from_secs(1)),
            }
            folder = events.folder();
        }
        let _ = &folder;
        if events.wait() {
            break;
        }
    }
    // What runs now is what comes back, so nothing is taken off the list any more.
    save_sessions();
    let all: Vec<_> = {
        let mut st = state();
        st.closing = true;
        st.sessions.values().cloned().collect()
    };
    for s in all {
        s.signaller()(libc::SIGHUP);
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
