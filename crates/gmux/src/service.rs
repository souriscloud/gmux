//! The background process that owns every terminal. Threads block on their
//! file descriptors, so an idle service uses no CPU at all.

use crate::agents::{self, by_name as agent, Homes, Saved};
use crate::fresh;
use crate::git;
use crate::health;
use crate::keep::{self, open_pty};
use crate::layout::{Edit, Layout, Place};
use crate::meter::{self, Limit, Meter};
use crate::pipe::{self, Watcher, Window};
use crate::proto::*;
use crate::status::{Record, State as Doing, Status};
use crate::vt::{Effects, Step, Terminal};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use serde::{Deserialize, Serialize};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU64, AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock, RwLock, RwLockReadGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub fn socket_path() -> PathBuf {
    if let Some(p) = std::env::var_os("GMUX_SOCKET") {
        return p.into();
    }
    PathBuf::from(std::env::var_os("HOME").expect("HOME is not set")).join(".gmux/gmux.sock")
}

/// A thread that failed while it held a lock must not take the rest with it.
pub trait Guard<T> {
    fn guard(&self) -> MutexGuard<'_, T>;
    /// A copy, with the lock given back at once. Inside a larger expression
    /// `guard()` can hold it for longer than it looks.
    fn get(&self) -> T where T: Clone {
        self.guard().clone()
    }
}

impl<T> Guard<T> for Mutex<T> {
    fn guard(&self) -> MutexGuard<'_, T> {
        self.lock().unwrap_or_else(|e| e.into_inner())
    }
}

pub struct Session {
    pub id: u32,
    name: Mutex<String>,
    /// Where its program is now.
    cwd: Mutex<String>,
    program: String,
    /// All its variables, to start its program again.
    env: BTreeMap<String, String>,
    size: Mutex<Size>,
    /// Counts its changes.
    sizes: AtomicU64,
    pub pid: AtomicI32,
    pty: File,
    flags: Arc<Flags>,
    screen: Mutex<Screen>,
    /// What of it the others see, so that no list has to wait for a terminal.
    face: Mutex<Face>,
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
    /// It did not even start; its conversation is still worth opening.
    failed: AtomicBool,
    git: Mutex<(String, u32)>,
    secret: AtomicBool,
    meter: Mutex<Meter>,
    /// What Claude wanted to do lately, see `ask.rs`.
    told: Mutex<Vec<crate::ask::Told>>,
    /// What was answered last: its question stays on the screen for a moment.
    replied: Mutex<Option<(String, Instant)>>,
    /// Its last words are a question; and since when it waits with them.
    asks: AtomicBool,
    heard: AtomicU64,
    /// The usage limit it stopped at.
    cut: Mutex<Cut>,
    /// What in it asks 1Password, and what for; see `unlock.rs`.
    pub wants: Mutex<(String, String)>,
    hold: bool,
    /// Of the agent, for the next start.
    options: Mutex<Vec<String>>,
    /// There are more of them, which are not kept.
    partial: AtomicBool,
    /// The agent runs by itself: nothing in the shell waits for its end.
    alone: AtomicBool,
    /// What was started with the session has not ended yet.
    first: AtomicBool,
    /// When someone last wrote, and whether it may still stand there unsent.
    wrote: Mutex<(Option<Instant>, Draft)>,
    renewal: Mutex<Renewal>,
    /// The program is gone; true once the session may go too.
    over: AtomicBool,
    leave: (Mutex<bool>, Condvar),
    /// What the keeper was told last, see `Held`.
    noted: Mutex<String>,
    /// After a crash: what is above the screen is not ours to show.
    patched: bool,
}

#[derive(Default, Clone, Copy)]
struct Cut {
    /// As `Info::limited`.
    resets: u64,
    /// When it was told to go on, and how often in a row.
    told: u64,
    times: u32,
}

/// All that another service needs to go on with a session whose program still
/// runs. It may come from an older version or a newer one, so nothing in here
/// is ever required.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
struct Held {
    name: String,
    cwd: String,
    program: String,
    env: BTreeMap<String, String>,
    size: Size,
    started: u64,
    conversation: (String, PathBuf),
    plain: bool,
    kept: BTreeMap<String, String>,
    problem: Option<(String, Saved)>,
    was: Option<Saved>,
    hold: bool,
    options: Vec<String>,
    partial: bool,
    alone: bool,
    first: bool,
    meter: Meter,
    /// By itself, so that one it cannot read costs only this.
    status: serde_json::Value,
    title: String,
    since: u64,
    front: String,
    /// See `Renewal`.
    next: Option<(Vec<String>, String)>,
}

/// What was written to an agent and may still stand in its field.
#[derive(Clone, Copy, Default, PartialEq)]
enum Draft {
    #[default]
    None,
    Open,
    /// Return was pressed; gone once it works.
    Sent,
}

/// While the agent is replaced the picture stands still.
#[derive(Default)]
struct Renewal {
    /// What was known before.
    status: Option<Status>,
    /// What the terminal runs when its program has ended.
    next: Option<(Vec<String>, String)>,
    /// Typed meanwhile, as long as `holds`.
    held: Vec<u8>,
    holds: bool,
    /// The version last tried; once is enough.
    tried: String,
}

#[derive(Default)]
struct Flags {
    /// The windows are not told what happens, see `Renewal`.
    still: AtomicBool,
    /// Counts the pieces of output.
    said: AtomicU64,
    attached: AtomicBool,
    /// Its window sends nothing more for now, see `hand_over`.
    paused: AtomicBool,
    /// An agent is in front.
    agent: AtomicBool,
    status: Mutex<Status>,
}

#[derive(Clone, Default)]
struct Face {
    title: String,
    now: Record,
    since: u64,
    front: String,
    marked: bool,
}

struct Screen {
    vt: Terminal,
    /// The one window that shows this session.
    client: Option<Arc<Window>>,
    links: Links,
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

pub struct State {
    next: u32,
    pub sessions: BTreeMap<u32, Arc<Session>>,
    watchers: Vec<Arc<Watcher>>,
    last: Option<World>,
    pub layout: Layout,
    /// By agent and account.
    limits: BTreeMap<(String, PathBuf), Vec<Limit>>,
    problems: Vec<String>,
    saved: Vec<Saved>,
    /// Could not be opened this time; kept for the next.
    unopened: Vec<Saved>,
    /// Those that ended, the latest last, see `bring_back`.
    ended: Vec<Ended>,
    /// Until all are open again the files stay as they are: they are complete.
    restoring: bool,
    closing: bool,
}

/// A session that ended, to be opened again if the person wants it back.
#[derive(Serialize, Deserialize, Clone, Default)]
#[serde(default)]
struct Ended {
    /// When, in milliseconds since 1970; no two have the same.
    key: u64,
    /// As it was shown.
    name: String,
    saved: Saved,
    place: Place,
}

const ENDED: usize = 20;

pub fn state() -> MutexGuard<'static, State> {
    static S: OnceLock<Mutex<State>> = OnceLock::new();
    let new = || {
        Mutex::new(State {
            next: 0, sessions: BTreeMap::new(), watchers: Vec::new(), last: None, layout: Layout::new(), limits: BTreeMap::new(),
            problems: Vec::new(), saved: Vec::new(), unopened: Vec::new(), ended: Vec::new(), restoring: false, closing: false,
        })
    };
    S.get_or_init(new).guard()
}

pub fn file(name: &str) -> PathBuf {
    socket_path().with_extension(name)
}

/// Whole or not at all, and only for this user: it can hold variables.
fn save(name: &str, what: &impl serde::Serialize) {
    let write = || {
        let new = file(&format!("{name}.new"));
        // Only what can be read back replaces the last good one.
        let mut f = fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&new)?;
        f.write_all(&serde_json::to_vec_pretty(what)?)?;
        // On the disk before the name points to it, should the power go.
        const F_BARRIERFSYNC: libc::c_int = 85;
        unsafe { libc::fcntl(f.as_raw_fd(), F_BARRIERFSYNC) };
        fs::rename(new, file(name))
    };
    if let Err(e) = write() {
        problem(format!("Your spaces and sessions cannot be saved right now ({e}). gmux goes on and tries again with the next change."));
    }
}

/// Shown in the window until dismissed. Never while the state is locked.
#[track_caller]
fn problem(text: String) {
    // Not the text: it can have a name or a folder in it.
    health::log(&format!("trouble, service.rs:{}", std::panic::Location::caller().line()));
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
    let read = |t: &str| serde_json::from_str::<Vec<Saved>>(t).map_err(|e| e.to_string());
    let there = file("sessions.json").exists();
    let saved = load("sessions.json", read).inspect(|s| save("sessions.backup.json", s));
    let saved = saved.or_else(|| {
        let old = there.then(|| load("sessions.backup.json", read)).flatten()?;
        problem("The list of your sessions was damaged. These are the ones from when gmux last started.".into());
        Some(old)
    });
    let saved = saved.unwrap_or_default();
    let ended = load("ended.json", |t| serde_json::from_str::<Vec<Ended>>(t).map_err(|e| e.to_string())).unwrap_or_default();
    state().ended = ended;
    // What runs is not opened again but taken over.
    let link = keep::there();
    let held: HashSet<u32> = link.iter().flat_map(|l| l.hello.ids.iter().copied()).collect();
    let mut ids: HashSet<u32> = saved.iter().map(|s| s.id).chain(held.iter().copied()).collect();
    let read = |t: &str| Layout::load(t, &ids);
    let there = file("layout.json").exists();
    let layout = load("layout.json", read).or_else(|| {
        let old = load("layout.backup.json", read)?;
        problem(format!("The list of your spaces was {}. This is how they were when gmux last started.", if there { "damaged" } else { "missing" }));
        Some(old)
    });
    let layout = layout.unwrap_or_else(Layout::new);
    if !layout.on("resume") {
        ids = held.clone();
    }
    LINES.store(layout.lines(), Relaxed);
    health::begin(layout.on("stats"));
    {
        let mut st = state();
        st.restoring = true;
        st.layout = layout;
        st.next = ids.iter().copied().max().unwrap_or(0);
        if ids.is_empty() {
            st.layout.keep(&ids);
        }
        save_unlocked(st, "layout.backup.json");
    }
    let mut again = ids.clone();
    let mut crashed = false;
    for (l, id) in link.iter().flat_map(|l| held.iter().map(move |id| (l, *id))) {
        match adopt(l, id) {
            Ok(()) => {
                crashed |= !l.hello.planned;
                again.remove(&id);
            }
            Err(e) => {
                keep::release(id);
                problem(format!("A session could not be taken over: {e}"));
            }
        }
    }
    if crashed {
        problem("gmux's background service stopped unexpectedly and was started again. Your programs went on, but what they wrote before may be missing above.".into());
    }
    for (n, s) in saved.into_iter().filter(|s| ids.contains(&s.id)).enumerate() {
        if !again.remove(&s.id) {
            continue;       // the same number twice
        }
        let what = if s.name.is_empty() { s.cwd.clone() } else { s.name.clone() };
        let back = s.clone();
        let place = Place { near: Some(s.id), ..Default::default() };
        if let Err(e) = reopen(s, n, place) {
            state().unopened.push(back);
            problem(format!("{what} could not be opened again: {e}"));
        }
    }
    // Whatever has no session after all.
    let mut st = state();
    let alive = st.sessions.keys().copied().collect();
    st.layout.keep(&alive);
    // Now it is all there, and gets written.
    (st.restoring, st.last) = (false, None);
}

fn save_unlocked(st: MutexGuard<State>, name: &str) {
    let l = st.layout.clone();
    drop(st);
    save(name, &l);
}

/// Opens one that ended, where it was: an agent in its conversation, a shell
/// in its folder.
fn bring_back(key: Option<u64>) -> Result<u32, String> {
    let e = {
        let mut st = state();
        let at = key.map_or(st.ended.len().checked_sub(1), |k| st.ended.iter().position(|e| e.key == k));
        st.ended.remove(at.ok_or("there is nothing to open again")?)
    };
    let mut place = e.place.clone();
    let r = (|| {
        let all: Vec<_> = state().sessions.values().cloned().collect();
        if let Some(o) = all.iter().find(|s| !e.saved.conversation.is_empty() && s.conversation.guard().0 == e.saved.conversation) {
            return Err(format!("that conversation is open already, in session {}", o.id));
        }
        let mut st = state();
        // Its space or group may be gone by now.
        if !st.layout.spaces.iter().any(|s| Some(s.id) == place.space) {
            (place.space, place.group) = (None, None);
        }
        if !st.layout.spaces.iter().any(|s| s.items.iter().any(|i| i.group && Some(i.id) == place.group)) {
            place.group = None;
        }
        st.next += 1;
        let id = st.next;
        drop(st);
        reopen(Saved { id, working: false, ..e.saved.clone() }, 0, place)?;
        Ok(id)
    })();
    if r.is_err() {
        let mut st = state();
        st.ended.push(e);
        st.ended.sort_by_key(|e| e.key);
    }
    save_ended();
    r
}

fn save_ended() {
    static ORDER: Mutex<()> = Mutex::new(());
    let _order = ORDER.guard();
    let all = state().ended.clone();
    save("ended.json", &all);
}

/// One session as it was: the agent in its conversation, or a shell.
fn reopen(s: Saved, nth: usize, place: Place) -> Result<(), String> {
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
    let size = Size::default();
    let new = |cwd: String, command, conversation: String, problem| {
        create(New { id: Some(s.id), name: Some(s.name.clone()), command, cwd, env: env.clone(), size, place: place.clone(), hold: !s.agent.is_empty() && !s.shell, plain: s.shell || s.agent.is_empty(), conversation, options: s.options.clone(), was: (s.shell && !s.agent.is_empty()).then(|| s.clone()), problem })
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
    let settings = (s.agent == "claude").then(|| meter::settings(&homes.claude, &l)).flatten();
    let conversation = if known { s.conversation.clone() } else { String::new() };
    let past = fresh::transcript(&homes.claude, &conversation).filter(|_| s.agent == "claude").map(|f| fresh::past(&f, "")).unwrap_or_default();
    let options = fresh::adjusted(&s.options, &past, &Meter::default()).unwrap_or_else(|| s.options.clone());
    if s.partial && !s.agent.is_empty() {
        problem(format!("{} was started with options that gmux does not keep, and came back without them. Look before you rely on one that restricts it.", if s.name.is_empty() { &s.cwd } else { &s.name }));
    }
    let mut command = agents::command(&s.agent, &conversation, &options, carry_on, settings.as_deref()).map_err(|e| e.to_string())?;
    if s.shell && !s.agent.is_empty() {
        then_shell(&mut command);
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

/// A shell to go on in when the agent ends.
fn then_shell(command: &mut Vec<String>) {
    let sh = meter::quoted(command[0].as_ref());
    let line = command.pop().unwrap_or_default();
    command.push(format!("{line}; exec {sh} -l"));
}

/// What a process was started with.
pub fn arguments(pid: i32) -> Option<Vec<String>> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid];
    let mut buf = vec![0u8; 256 << 10];
    let mut len = buf.len();
    if unsafe { libc::sysctl(mib.as_mut_ptr(), 3, buf.as_mut_ptr() as _, &mut len, std::ptr::null_mut(), 0) } != 0 || len < 4 {
        return None;
    }
    // Number of arguments, path of the program, padding, then the arguments.
    let count = u32::from_ne_bytes([buf[0], buf[1], buf[2], buf[3]]) as usize;
    let rest = &buf[4..len];
    let path = rest.iter().position(|b| *b == 0)?;
    let args = rest[path..].iter().position(|b| *b != 0)? + path;
    Some(rest[args..].split(|b| *b == 0).take(count).map(|a| String::from_utf8_lossy(a).into_owned()).collect())
}

/// The name a process was started under: `claude`, `cursor-agent`, `vim`.
fn process_name(pid: i32) -> Option<String> {
    Some(arguments(pid)?.first()?.trim_start_matches('-').rsplit('/').next()?.to_string())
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
        if self.flags.attached.load(Relaxed) && !self.flags.still.load(Relaxed) && !bytes.starts_with(b"\x1b]7501;") {
            return;
        }
        // Does not wait: the program may not be reading.
        unsafe { libc::write(self.pty, bytes.as_ptr() as _, bytes.len()) };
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

/// The engine gives up, and with it everything here, when a very large screen
/// fills with wide characters inside a link. On such screens links become
/// plain text: the sequence gets a number that means nothing.
#[derive(Default)]
struct Links {
    /// So much of the start of one was at the end of the last piece.
    seen: usize,
}

impl Links {
    fn strip<'a>(&mut self, cells: usize, b: &'a [u8]) -> std::borrow::Cow<'a, [u8]> {
        const START: &[u8] = b"\x1b]8;;";
        if cells <= 30_000 && self.seen < 4 || (self.seen == 0 && !b.contains(&0x1b)) {
            self.seen = 0;
            return b.into();
        }
        let mut out = Vec::with_capacity(b.len() + 16);
        for &c in b {
            // The semicolons are held back until it is clear what follows them.
            match self.seen {
                4 if c != b';' => {
                    out.extend(b"8;");
                    self.seen = 0;
                }
                5 => {
                    // Nothing after both of them ends a link.
                    out.extend(if c == 0x1b || c == 7 { &b";;"[..] } else { b"8;;" });
                    self.seen = 0;
                }
                _ => {}
            }
            self.seen = if START.get(self.seen) == Some(&c) { self.seen + 1 } else { usize::from(c == 0x1b) };
            if self.seen < 4 {
                out.push(c);
            }
        }
        out.into()
    }
}

pub fn set_size(pty: RawFd, s: Size) {
    let ws = libc::winsize { ws_row: s.rows.max(1), ws_col: s.cols.max(1), ws_xpixel: s.width, ws_ypixel: s.height };
    unsafe { libc::ioctl(pty, libc::TIOCSWINSZ, &ws) };
}

fn cell(s: Size) -> (u32, u32) {
    ((s.width / s.cols.max(1)) as u32, (s.height / s.rows.max(1)) as u32)
}

impl Session {
    fn info(&self) -> Info {
        let Face { title, now, since, front, marked } = self.face.get();
        let meter = self.meter.get();
        let (branch, changes) = self.git.get();
        let running = if front.is_empty() { self.program.clone() } else { front };
        let wants = self.wants.get();
        Info {
            id: self.id,
            name: self.name.get(),
            title,
            agent: agent(&running).into(),
            running,
            resumes: !self.conversation.get().0.is_empty(),
            branch,
            changes,
            // These two need the layout and the other sessions: see `world`.
            attention: false,
            limits: Vec::new(),
            model: meter.model,
            context: meter.context,
            state: now.state.name().into(),
            asks: self.asks.load(Relaxed) && matches!(now.state, Doing::Idle | Doing::Done),
            marked,
            limited: if matches!(now.state, Doing::Working) { 0 } else { self.cut.guard().resets },
            unlock: wants.0,
            purpose: wants.1,
            message: now.message,
            progress: now.progress,
            since,
            program: self.program.clone(),
            cwd: self.cwd.get(),
            pid: self.pid.load(Relaxed),
            attached: self.flags.attached.load(Relaxed),
            secret: self.secret.load(Relaxed),
        }
    }

    fn resize(self: &Arc<Self>, screen: &mut Screen, s: Size) {
        let s = s.sane();
        let (w, h) = cell(s);
        screen.vt.resize(s.cols, s.rows, w, h);
        let old = std::mem::replace(&mut *self.size.guard(), s);
        set_size(self.pty.as_raw_fd(), s);
        if (old.cols, old.rows) == (s.cols, s.rows) || !screen.vt.alternate() {
            return;
        }
        // A smaller screen cuts the picture of a full-screen program. If it soon
        // has its old size again the program may see no change, as Claude does,
        // and then draws only what is new into what is left.
        let n = self.sizes.fetch_add(1, Relaxed) + 1;
        let s = self.clone();
        thread(move || {
            std::thread::sleep(Duration::from_millis(200));
            if s.sizes.load(Relaxed) == n {
                s.redraw();
            }
        });
    }

    /// Programs draw themselves again when they see another size.
    fn redraw(&self) {
        let said = self.flags.said.load(Relaxed);
        for less in [1, 0] {
            {
                let z = self.size.guard();
                set_size(self.pty.as_raw_fd(), Size { rows: z.rows.saturating_sub(less).max(1), ..*z });
            }
            // Until it had time to see it, which one that is busy says by going on.
            for _ in 0..if less == 1 { 10 } else { 0 } {
                std::thread::sleep(Duration::from_millis(100));
                if self.flags.said.load(Relaxed) != said {
                    break;
                }
            }
        }
    }

    /// Costs one call per piece of output unless the program in front changed.
    fn look(&self, f: &mut Front) -> bool {
        if self.flags.still.load(Relaxed) {
            return false;
        }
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

    /// Whether a shell goes on with something when the agent ends, as after
    /// `claude; deploy`. Seen on the line it was typed on.
    fn who_waits(&self, s: &Screen) {
        let claude = agent(&s.front.name) == "claude";
        if claude && !(self.first.load(Relaxed) && self.alone.load(Relaxed)) {
            let argv = arguments(s.front.group).unwrap_or_default();
            self.alone.store(s.front.group != self.pid.load(Relaxed) && fresh::typed_alone(&s.vt.lines(), &argv), Relaxed);
        }
        let was = agent(&self.face.guard().front) == "claude";
        if was && !claude {
            self.first.store(false, Relaxed);
            self.alone.store(false, Relaxed);
        }
    }

    /// Lines are read without being shown: a password. Programs that draw
    /// everything themselves read single keys and are not meant.
    fn asks_secret(&self) -> bool {
        let mut t: libc::termios = unsafe { std::mem::zeroed() };
        unsafe { libc::tcgetattr(self.pty.as_raw_fd(), &mut t) == 0 && t.c_lflag & libc::ECHO == 0 && t.c_lflag & libc::ICANON != 0 }
    }

    /// Takes over the state as it is now; says whether that is news.
    fn settle(&self, s: &mut Screen) -> bool {
        if self.flags.still.load(Relaxed) {
            return false;
        }
        let (now, marked) = { let st = self.flags.status.guard(); (st.now(), st.marked) };
        if now == s.now && marked == self.face.guard().marked {
            return false;
        }
        if now.state != s.now.state {
            if now.state == Doing::Working {
                self.asks.store(false, Relaxed);
                self.cut.guard().resets = 0;
                crate::unlock::watch();
                // It can stop again within the same second.
                self.heard.store(u64::MAX, Relaxed);
                let mut w = self.wrote.guard();
                if w.1 == Draft::Sent {
                    w.1 = Draft::None;
                }
            }
            s.since = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        }
        s.now = now;
        self.show(s);
        true
    }

    fn show(&self, s: &Screen) {
        let marked = self.flags.status.guard().marked;
        *self.face.guard() = Face { title: s.title.clone(), now: s.now.clone(), since: s.since, front: s.front.name.clone(), marked };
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
        if ["codex", "cursor", "agy"].contains(&i.agent.as_str()) {
            if let Some(a) = them.first().and_then(|p| arguments(*p)) {
                let (kept, whole) = agents::options(&i.agent, &a);
                *self.options.guard() = kept;
                self.partial.store(!whole, Relaxed);
            }
        }
        if i.agent == "codex" {
            // While it works now and then, and always when it stops.
            if i.state == "working" && last.is_some_and(|t| t.elapsed() < Duration::from_secs(3)) {
                return;
            }
            *last = Some(Instant::now());
            self.learn_codex();
        } else if let Some(id) = them.iter().find_map(|p| agents::conversation(&i.agent, *p, &self.homes)) {
            self.conversation.guard().0 = id;
            if i.agent == "claude" {
                // Nothing that may hold a secret goes to disk with them.
                if let Some(a) = them.first().and_then(|p| arguments(*p)) {
                    let all = fresh::options(&a).map(without_ours);
                    let known = all.is_some();
                    let (kept, whole) = fresh::storable(&all.unwrap_or_default());
                    *self.options.guard() = kept;
                    self.partial.store(!known || !whole, Relaxed);
                }
            }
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
            twins |= s.cwd.get() == cwd && s.info().agent == "codex";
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

    /// Once for all sessions in the same repository, and not in quick succession.
    fn look_at_git(&self) {
        let root = state().layout.on("git").then(|| git::root(&self.cwd.get())).flatten();
        let Some(root) = root else {
            *self.git.guard() = Default::default();
            return;
        };
        // Each with whether to look once more.
        static RUNNING: Mutex<BTreeMap<PathBuf, bool>> = Mutex::new(BTreeMap::new());
        if RUNNING.guard().insert(root.clone(), true).is_some() {
            return;
        }
        thread(move || loop {
            RUNNING.guard().insert(root.clone(), false);
            let new = git::look(&root).unwrap_or_default();
            let all: Vec<_> = state().sessions.values().cloned().collect();
            let mut news = false;
            for s in all {
                if git::root(&s.cwd.get()).as_ref() == Some(&root) {
                    news |= std::mem::replace(&mut *s.git.guard(), new.clone()) != new;
                }
            }
            if news {
                announce();
            }
            std::thread::sleep(Duration::from_secs(2));
            let mut r = RUNNING.guard();
            if r.get(&root) != Some(&true) {
                r.remove(&root);
                return;
            }
        });
    }

    /// What it takes to open it again; none if it ended by itself.
    fn saved(&self) -> Option<Saved> {
        if let Some((_, s)) = &self.problem {
            return Some(s.clone());
        }
        if self.over.load(Relaxed) && !self.lost.load(Relaxed) && !self.failed.load(Relaxed) {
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
        Some(Saved { id: self.id, name, cwd: i.cwd, agent: i.agent, conversation, shell: self.plain, working: i.state == "working", options: self.options.get(), partial: self.partial.load(Relaxed), env: self.kept.clone() })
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
            if let Some(c) = &s.client {
                c.send(OUTPUT, note.as_bytes());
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
    fn pump(self: Arc<Self>, adopted: bool) {
        let mut buf = vec![0u8; 64 << 10];
        let (mut quiet, mut read, mut born, mut snapped) = (!adopted, None, Instant::now(), Instant::now());
        loop {
            if quiet {
                pipe::ready(self.pty.as_raw_fd(), -1);
            } else {
                // One more look after the output stops: many programs start
                // and end without a word.
                if !pipe::ready(self.pty.as_raw_fd(), 250) {
                    quiet = true;
                    if self.flags.still.load(Relaxed) {
                        continue;
                    }
                    let changed = {
                        let mut s = self.screen.guard();
                        (s.front.until, s.front.asked) = (Some(Instant::now()), None);
                        let front = self.look(&mut s.front);
                        if front {
                            self.who_waits(&s);
                            self.show(&s);
                        }
                        self.settle(&mut s) || front
                    };
                    let secret = self.asks_secret();
                    if self.secret.swap(secret, Relaxed) != secret || changed {
                        announce();
                    }
                    self.learn(&mut read);
                    self.hear();
                    announce();
                    save_sessions();
                    self.snap();
                    snapped = Instant::now();
                }
            }
            // From here on nothing may get lost, see `hand_over`.
            let gate = gate();
            let n = match (&self.pty).read(&mut buf) {
                Ok(n) if n > 0 => n,
                Err(e) if matches!(e.kind(), io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock) => continue,
                _ => {
                    drop(gate);
                    let next = self.renewal.guard().next.take().filter(|_| !*self.leave.0.guard());
                    let Some((command, cwd)) = next else { break };
                    keep::wait(self.pid.load(Relaxed));
                    if let Err(e) = self.again(&command, &cwd) {
                        problem(format!("{} could not be started again: {e}", self.name.get()));
                        break;
                    }
                    born = Instant::now();
                    continue;
                }
            };
            quiet = false;
            self.flags.said.fetch_add(1, Relaxed);
            health::OUTPUT.fetch_add(n as u64, Relaxed);
            let mut s = self.screen.guard();
            let size = *self.size.guard();
            let out = s.links.strip(size.cols as usize * size.rows as usize, &buf[..n]);
            if self.flags.still.load(Relaxed) {
                s.vt.write(&out);
                continue;
            }
            // The window first: it is what someone waits for.
            if s.client.as_ref().is_some_and(|c| !c.send(OUTPUT, &out)) {
                s.client = None;
                self.flags.attached.store(false, Relaxed);
            }
            s.vt.write(&out);
            // Agents spin a character in the title many times a second. That is
            // one fact, "working", and no reason to wake every window.
            let raw = s.vt.title();
            let (title, working) = split_title(&raw);
            self.flags.status.guard().title(working);
            let front = self.look(&mut s.front);
            if front {
                self.who_waits(&s);
            }
            let renamed = title != s.title;
            if renamed {
                s.title = title.to_string();
            }
            if front || renamed {
                self.show(&s);
            }
            let changed = self.settle(&mut s) || front || renamed;
            let window = s.client.clone();
            drop((s, gate));
            // One that never pauses must not be forgotten either.
            if snapped.elapsed() > Duration::from_secs(5) {
                snapped = Instant::now();
                self.snap();
            }
            if let Some(w) = window {
                w.room();
            }
            if changed {
                announce();
            }
        }
        // As it was while it ran. Not what only showed something.
        let was = self.saved().filter(|w| if w.agent.is_empty() { self.plain && self.program.is_empty() } else { agents::exists(&w.agent, &w.conversation, &self.homes) });
        let pid = self.pid.load(Relaxed);
        let end = if pid > 0 { keep::wait(pid) } else { keep::End::default() };
        // The number may be someone else's from here on.
        self.pid.store(0, Relaxed);
        keep::release(self.id);
        self.move_on(true);
        let code = end.code;
        // At a shutdown the programs may be stopped a moment before we are.
        if !*self.leave.0.guard() && (end.killed || matches!(code, 129 | 137 | 143)) {
            self.lost.store(true, Relaxed);
            if !self.hold {
                std::thread::sleep(Duration::from_secs(3));
            }
        }
        let brief = born.elapsed() < Duration::from_secs(20);
        if self.problem.is_some() || (self.hold && !*self.leave.0.guard() && (brief || !matches!(code, 0 | 130))) {
            self.failed.store(brief && code != 0 && self.hold && !self.conversation.guard().0.is_empty(), Relaxed);
            self.linger(code);
        }
        {
            let mut st = state();
            st.sessions.remove(&self.id);
            let (place, quick) = st.layout.place(self.id);
            st.layout.ended(self.id);
            if let Some(saved) = was.filter(|w| !st.closing && !(quick && w.agent.is_empty())) {
                let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64);
                let key = st.ended.last().map_or(now, |e| now.max(e.key + 1));
                st.ended.push(Ended { key, name: self.name.get(), saved, place });
                let over = st.ended.len().saturating_sub(ENDED);
                st.ended.drain(..over);
                drop(st);
                save_ended();
            }
        }
        if let Some(c) = self.screen.guard().client.take() {
            c.send(EXIT, &code.to_le_bytes());
        }
        announce();
    }
}

/// What outlives this service, see `keep`.
impl Session {
    fn held(&self) -> String {
        let Face { title, since, front, .. } = self.face.get();
        let (status, next) = {
            let r = self.renewal.guard();
            // The one that is being replaced says nothing that counts.
            (r.status.clone().unwrap_or_else(|| self.flags.status.guard().clone()), r.next.clone())
        };
        let h = Held {
            name: self.name.get(),
            cwd: self.cwd.get(),
            program: self.program.clone(),
            env: self.env.clone(),
            size: *self.size.guard(),
            started: self.started.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()),
            conversation: self.conversation.get(),
            plain: self.plain,
            kept: self.kept.clone(),
            problem: self.problem.clone(),
            was: self.was.get(),
            hold: self.hold,
            options: self.options.get(),
            partial: self.partial.load(Relaxed),
            alone: self.alone.load(Relaxed),
            first: self.first.load(Relaxed),
            meter: self.meter.get(),
            status: serde_json::to_value(status).unwrap_or_default(),
            title,
            since,
            front,
            next,
        };
        serde_json::to_string(&h).unwrap_or_default()
    }

    /// Only what is new. Never waits.
    fn note(&self) {
        if self.pid.load(Relaxed) <= 0 {
            return;
        }
        let mut noted = self.noted.guard();
        let now = self.held();
        if *noted != now {
            keep::note(self.id, now.clone(), Vec::new());
            *noted = now;
        }
    }

    /// The screen as it is, for the case that this service crashes.
    fn snap(&self) {
        if !self.flags.still.load(Relaxed) {
            // Or it could take the place of the whole history just handed over.
            let _gate = gate();
            let p = self.screen.guard().vt.picture();
            keep::note(self.id, String::new(), p);
        }
        pack(self.id);
    }
}

/// History that nobody looks at is packed after a while, to about a tenth.
/// One thread for all of them, which sleeps while there is nothing new.
fn pack(id: u32) {
    static NEW: (Mutex<BTreeSet<u32>>, Condvar) = (Mutex::new(BTreeSet::new()), Condvar::new());
    static RUNS: OnceLock<()> = OnceLock::new();
    RUNS.get_or_init(|| {
        thread(|| loop {
            let all = {
                let mut n = NEW.0.guard();
                while n.is_empty() {
                    n = NEW.1.wait(n).unwrap_or_else(|e| e.into_inner());
                }
                drop(n);
                std::thread::sleep(Duration::from_secs(2));
                std::mem::take(&mut *NEW.0.guard())
            };
            for id in all {
                let Some(s) = state().sessions.get(&id).cloned() else { continue };
                // A little at a time: someone may be typing.
                while s.screen.guard().vt.pack() {
                    std::thread::sleep(Duration::from_micros(200));
                }
            }
            extern "C" {
                fn malloc_zone_pressure_relief(zone: *mut libc::c_void, goal: usize) -> usize;
            }
            // What copying it out took is given back, not kept for next time.
            unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
        })
    });
    if NEW.0.guard().insert(id) {
        NEW.1.notify_one();
    }
}

/// Closed while everything is handed to another service.
static GATE: RwLock<()> = RwLock::new(());
static LEAVING: AtomicBool = AtomicBool::new(false);

fn gate() -> RwLockReadGuard<'static, ()> {
    while LEAVING.load(Relaxed) {
        std::thread::sleep(Duration::from_millis(5));
    }
    GATE.read().unwrap_or_else(|e| e.into_inner())
}

/// Gives every session to the keeper, picture and history included, for the
/// service of `exe` to go on with. This one then ends, and nothing else does.
fn hand_over(exe: PathBuf) -> Result<(), String> {
    let asked = Instant::now();
    let Ok(one) = RENEWING.try_lock() else { return Err("Claude is being updated in one of the sessions".into()) };
    let all: Vec<_> = state().sessions.values().cloned().collect();
    // What is typed from now on waits in the windows.
    let pause = |on: u8| all.iter().filter(|s| {
        s.flags.paused.store(false, Relaxed);
        s.screen.guard().client.as_ref().is_some_and(|c| c.send(PAUSE, &[on]))
    }).collect::<Vec<_>>();
    let windows = pause(1);
    let begin = Instant::now();
    while let Some(s) = windows.iter().find(|s| s.flags.attached.load(Relaxed) && !s.flags.paused.load(Relaxed)) {
        if begin.elapsed() > Duration::from_secs(5) {
            // What was typed into it could get lost.
            pause(0);
            return Err(format!("the window that shows {} does not answer", s.name.get()));
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    let begin = Instant::now();
    LEAVING.store(true, Relaxed);
    let shut = loop {
        match GATE.try_write() {
            Ok(g) => break Ok(g),
            Err(_) if begin.elapsed() > Duration::from_secs(3) => break Err("something is being typed into a session that does not read it".to_string()),
            Err(_) => std::thread::sleep(Duration::from_millis(1)),
        }
    };
    let r = shut.and_then(|g| {
        if let Some(s) = all.iter().find(|s| s.over.load(Relaxed)) {
            return Err(format!("{} shows why it ended; close it first", s.name.get()));
        }
        save_sessions();
        state().closing = true;
        let link = if all.is_empty() { None } else { Some(keep::link(give)?) };
        for s in all.iter().filter(|s| s.pid.load(Relaxed) > 0) {
            let all = s.screen.guard().vt.replay();
            link.as_ref().map_or(Ok(()), |l| l.hand_over(s.id, s.held(), all))?;
        }
        link.map_or(Ok(()), |l| l.leave(exe))?;
        Ok(g)
    });
    match r {
        Ok(g) => {
            std::mem::forget((g, one));
            health::log(&format!("service gave {} sessions to another one in {} ms", all.len(), asked.elapsed().as_millis()));
            thread(|| {
                // The answer still has to get out.
                std::thread::sleep(Duration::from_millis(30));
                std::process::exit(0);
            });
            Ok(())
        }
        Err(e) => {
            state().closing = false;
            LEAVING.store(false, Relaxed);
            pause(0);
            Err(e)
        }
    }
}

/// A keeper that does not know our sessions yet.
fn give(link: &keep::Link) {
    let all: Vec<_> = state().sessions.values().cloned().collect();
    for s in all {
        let pid = s.pid.load(Relaxed);
        if pid > 0 && !link.hello.ids.contains(&s.id) && link.adopt(s.id, pid, &s.pty).is_ok() {
            link.note(s.id, s.held());
        }
    }
}

/// The terminals are open here too, so nothing has happened yet; but should
/// this service go as well, they would be lost.
pub fn keeper_gone() {
    thread(|| {
        std::thread::sleep(Duration::from_millis(200));
        let needed = { let st = state(); !st.closing && !st.sessions.is_empty() };
        if needed {
            health::log("keeper has gone");
            if let Err(e) = keep::link(give) {
                problem(format!("{e}. Sessions go on, but would end with gmux's service."));
                announce();
            }
        }
    });
}

/// Goes on with a session whose program ran all the time.
fn adopt(link: &keep::Link, id: u32) -> Result<(), String> {
    let (told, picture, pty) = link.take(id)?;
    let mut h: Held = serde_json::from_str(&told.note).unwrap_or_default();
    if h.cwd.is_empty() {
        h.cwd = agents::folder(told.pid).unwrap_or("/".into());
        (h.name, h.plain) = (folder_name(&h.cwd), true);
    }
    h.size = h.size.sane();
    let planned = link.hello.planned;
    let mut before = Vec::new();
    if !planned {
        // Above the screen, where the rest is missing.
        before.extend(format!("\x1b[2m(gmux's service was started again here)\x1b[0m\x1b[{}H\n\x1b[H", h.size.rows).bytes());
    }
    before.extend(picture);
    let flags = Arc::new(Flags::default());
    *flags.status.guard() = serde_json::from_value(h.status.take()).unwrap_or_default();
    flags.agent.store(!agent(&h.front).is_empty(), Relaxed);
    let vt = terminal(h.size, pty.as_raw_fd(), &flags, &before);
    // Up to 0.10.2 a program could have heard of another size than its picture has,
    // and then would not hear of the right one: it has that already.
    set_size(pty.as_raw_fd(), h.size);
    let (title, since, front, next) = (std::mem::take(&mut h.title), h.since, std::mem::take(&mut h.front), h.next.take());
    let s = session(id, h, pty, told.pid, flags, vt, !planned);
    {
        let mut x = s.screen.guard();
        x.front.group = unsafe { libc::tcgetpgrp(s.pty.as_raw_fd()) };
        (x.front.name, x.title, x.since, x.now) = (front, title, since, s.flags.status.guard().now());
        s.show(&x);
    }
    s.secret.store(s.asks_secret(), Relaxed);
    // Something may stand there unsent; an update of the agent then looks twice.
    *s.wrote.guard() = (Some(Instant::now()), Draft::Open);
    if next.is_some() {
        // In the middle of an update of its agent, which has not much time left to end.
        s.renewal.guard().next = next;
        let s = s.clone();
        thread(move || {
            std::thread::sleep(Duration::from_secs(20));
            s.renewal.guard().next = None;
        });
    }
    let m = s.meter.get();
    if !m.limits.is_empty() {
        let a = s.info().agent;
        state().limits.insert((a.clone(), s.account(&a)), m.limits);
    }
    // A full-screen program always: up to 0.10.3 its picture could be cut.
    if !planned || s.screen.guard().vt.alternate() {
        let s = s.clone();
        thread(move || s.redraw());
    }
    enter(s, &Place::default(), true)
}

/// Replacing the agent under a session, see `fresh`.
impl Session {
    /// The program again, on a new terminal that takes the place of the old.
    fn again(&self, command: &[String], cwd: &str) -> Result<(), String> {
        let size = *self.size.guard();
        // The old one is gone, and its number with it.
        self.pid.store(0, Relaxed);
        let (pty, pid) = spawn(command, cwd, &self.env, self.id, size, self.held())?;
        let mut s = self.screen.guard();
        // The same number stands for the new one from here on, for everyone.
        if unsafe { libc::dup2(pty.as_raw_fd(), self.pty.as_raw_fd()) } < 0 {
            return Err(io::Error::last_os_error().to_string());
        }
        unsafe { libc::fcntl(self.pty.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) };
        self.pid.store(pid, Relaxed);
        s.vt = terminal(size, self.pty.as_raw_fd(), &self.flags, &[]);
        drop(s);
        self.noted.guard().clear();
        self.note();
        Ok(())
    }

    /// The picture moves again: all at once to how it is now.
    /// Without `deliver` something else is there now than what was typed for;
    /// that text is given back.
    fn move_on(&self, deliver: bool) -> String {
        let mut s = self.screen.guard();
        let mut r = self.renewal.guard();
        let Some(status) = r.status.take() else { return String::new() };
        r.next = None;
        let mut lost = String::new();
        if deliver {
            // Nothing of this was news.
            *self.flags.status.guard() = status;
        } else {
            lost = fresh::readable(&std::mem::take(&mut r.held));
            r.holds = false;
        }
        s.title = split_title(&s.vt.title()).0.to_string();
        (s.front.until, s.front.asked) = (Some(Instant::now() + Duration::from_secs(1)), None);
        let mut all = b"\x1bc\x1b[3J".to_vec();
        all.extend(s.vt.replay());
        if let Some(c) = &s.client {
            c.send(OUTPUT, &all);
        }
        self.show(&s);
        self.flags.still.store(false, Relaxed);
        drop((r, s));
        if !deliver {
            return lost;
        }
        // What is typed goes on being held until all before it is delivered.
        let until = Instant::now() + Duration::from_secs(10);
        loop {
            let held = {
                let mut r = self.renewal.guard();
                if r.held.is_empty() {
                    r.holds = false;
                    return lost;
                }
                std::mem::take(&mut r.held)
            };
            let _ = pipe::put(self.pty.as_raw_fd(), &held, None, Some(until));
        }
    }

    fn wrote(&self, b: &[u8]) {
        // Not for what the window says by itself: mouse, focus, answers.
        if [&b"\x1b[I"[..], b"\x1b[O", b"\x1b[<", b"\x1b[M", b"\x1b[?", b"\x1b]", b"\x1bP", b"\x1b_"].iter().any(|x| b.starts_with(x)) {
            return;
        }
        let blocked = self.face.guard().now.state.blocked();
        let mut w = self.wrote.guard();
        w.0 = Some(Instant::now());
        // What answers a question is not in the field, where a draft may stand.
        // Arrows count: they bring back what was written before.
        if !blocked {
            w.1 = if b.ends_with(b"\r") && !b.ends_with(b"\\\r") && !b.ends_with(b"\x1b\r") { Draft::Sent } else { Draft::Open };
        }
    }

    /// What its agent wants to know, if it can be shown whole.
    fn asked(&self) -> Option<crate::ask::Ask> {
        let i = self.info();
        let state = self.face.get().now.state;
        if !state.blocked() || i.agent.is_empty() || i.secret {
            return None;
        }
        let screen = self.screen.guard().vt.screen();
        crate::ask::read(&screen, &i.agent, state == Doing::Question, &self.told.guard())
    }

    /// What its agent wrote last, while it waits for whatever comes.
    fn said(&self) -> Option<crate::said::Said> {
        let i = self.info();
        if !matches!(i.state.as_str(), "idle" | "done") || i.secret || self.flags.still.load(Relaxed) {
            return None;
        }
        let file = self.transcript(&i.agent)?;
        let said = crate::said::read(&file, &i.agent)?;
        let screen = self.screen.guard().vt.screen();
        crate::said::shown(&said.text, &screen).then_some(said)
    }

    fn transcript(&self, agent: &str) -> Option<PathBuf> {
        let (id, path) = self.conversation.get();
        match agent {
            _ if id.is_empty() => None,
            "claude" => fresh::transcript(&self.homes.claude, &id),
            "codex" => Some(path),
            _ => None,
        }
    }

    pub fn works(&self) -> bool {
        !self.over.load(Relaxed) && self.face.get().now.state == Doing::Working
    }

    /// What its agent said about what it does right now.
    pub fn purpose(&self) -> String {
        let i = self.info();
        self.transcript(&i.agent).filter(|_| i.agent == "claude").and_then(|f| crate::said::purpose(&f)).unwrap_or_default()
    }

    /// In a few words, for a list of all: what it said last, if that is what
    /// its screen shows.
    fn gist(&self) -> String {
        let i = self.info();
        // Cut off, it has no last words, only the latest.
        if i.state != "working" && i.limited == 0 {
            return self.said().map(|s| crate::said::gist(&s.text, s.asks)).unwrap_or_default();
        }
        let Some(t) = self.transcript(&i.agent).and_then(|f| crate::said::latest(&f, &i.agent)) else { return String::new() };
        let screen = self.screen.guard().vt.screen();
        if crate::said::shown(&t, &screen) { crate::said::gist(&t, false) } else { String::new() }
    }

    /// When the usage limit resets that it stopped at, 1 if nobody knows.
    fn cut_off(&self) -> Option<u64> {
        let i = self.info();
        let key = (i.agent.clone(), self.account(&i.agent));
        // All that are used up have to reset.
        let resets = state().limits.get(&key).and_then(|a| a.iter().filter(|l| l.used >= 100 && l.resets > i.since.saturating_sub(60)).map(|l| l.resets).max());
        let yes = match i.agent.as_str() {
            "claude" => crate::said::limited(&self.transcript("claude")?),
            "codex" => crate::said::limited_codex(&self.screen.guard().vt.screen(), resets.is_some()),
            _ => false,
        };
        yes.then(|| resets.unwrap_or(1))
    }

    /// Tells it to go on once its limit has reset. Claude does that itself; it
    /// only waits for a person if the Mac slept meanwhile, and says so. Who
    /// called that off there has called it off here.
    fn go_on(&self, now: u64) -> bool {
        let (i, cut) = (self.info(), *self.cut.guard());
        if i.limited < 2 || now < i.limited + grace() || now > i.limited + DAY || i.limited > i.since + DAY || i.secret || !matches!(i.state.as_str(), "idle" | "done") {
            return false;
        }
        if cut.told + DAY > now && cut.times >= 3 {
            return false;
        }
        let (screen, field) = { let x = self.screen.guard(); (x.vt.screen(), fresh::field_free(&x.vt.colored())) };
        if field != Some(true) || (i.agent == "claude" && !fresh::slept(&screen)) || self.cut_off().is_none() {
            return false;
        }
        {
            let mut c = self.cut.guard();
            c.times = if c.told + DAY > now { c.times + 1 } else { 1 };
            c.told = now;
            // Once for each time it was stopped.
            c.resets = 1;
        }
        let ok = send(self, AFTER_LIMIT, true, false, None).is_ok();
        if !ok {
            *self.cut.guard() = cut;
        }
        ok
    }

    /// Whether it stopped with a question; looked up once each time it stops.
    fn hear(self: &Arc<Self>) {
        let Face { now, since, .. } = self.face.get();
        if !matches!(now.state, Doing::Idle | Doing::Done) || !["claude", "codex"].contains(&self.info().agent.as_str()) || self.heard.swap(since, Relaxed) == since {
            return;
        }
        let s = self.clone();
        thread(move || {
            // Its file can come a moment after its words.
            for _ in 0..8 {
                if let Some(t) = s.cut_off() {
                    if s.face.get().since == since {
                        s.cut.guard().resets = t;
                        announce();
                    }
                    return;
                }
                if let Some(said) = s.said() {
                    if s.face.get().since == since && s.asks.swap(said.asks, Relaxed) != said.asks {
                        announce();
                    }
                    return;
                }
                std::thread::sleep(Duration::from_millis(300));
                if s.over.load(Relaxed) || s.face.get().since != since {
                    return;
                }
            }
        });
    }

    fn claude(&self) -> Option<(i32, fresh::Note)> {
        let front = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        agents::group(front).into_iter().filter(|p| process_name(*p).is_some_and(|n| agent(&n) == "claude")).find_map(|p| Some((p, fresh::note(&self.homes, p)?)))
    }

    /// Nothing if it needs no other version; the way to do it, or why not now.
    fn stale(&self, new: &str, hurry: bool) -> Option<Result<Vec<String>, String>> {
        if self.over.load(Relaxed) || self.problem.is_some() || self.flags.still.load(Relaxed) || (!hurry && self.renewal.guard().tried == new) {
            return None;
        }
        let i = self.info();
        let (pid, note) = (i.agent == "claude").then(|| self.claude()).flatten()?;
        if fresh::number(&note.version)? >= fresh::number(new)? {
            return None;
        }
        Some(self.replaceable(&i, pid, &note, hurry))
    }

    fn replaceable(&self, i: &Info, pid: i32, note: &fresh::Note, hurry: bool) -> Result<Vec<String>, String> {
        let not = |s: &str| Err(s.to_string());
        let now = fresh::now();
        let quiet = self.wrote.guard().0.map_or(u64::MAX, |t| t.elapsed().as_secs());
        if i.state == "working" || note.status == "busy" {
            return not("it is working");
        }
        if ["approval", "question", "auth"].contains(&i.state.as_str()) {
            return not("it waits for an answer");
        }
        if note.status != "idle" {
            return not("something runs in its background");
        }
        // Long enough that nobody is in the middle of a thought.
        if quiet < 3 || (!hurry && (quiet < 300 || now.saturating_sub(i.since) < 120)) {
            return not("it was in use a moment ago");
        }
        let screen = self.screen.guard().vt.screen();
        // Claude goes on by itself after that, but not if it was started anew.
        if fresh::waits(&screen) || (now < i.since + DAY && self.cut_off().is_some_and(|t| t < 2 || now < t + 3600)) {
            return not("it waits for its usage limit");
        }
        match fresh::field_empty(&screen) {
            None => return not("a menu is open in it"),
            Some(false) if self.wrote.guard().1 != Draft::None => return not("something is written in it but not sent"),
            _ => {}
        }
        if screen.trim_end().lines().rev().take(8).any(|l| l.to_lowercase().contains("stash")) {
            return not("a text is put aside in it");
        }
        let Some(file) = fresh::transcript(&self.homes.claude, &note.conversation) else { return not("its conversation is empty") };
        let cwd = agents::folder(pid).unwrap_or_default();
        let slug: String = cwd.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
        if file.parent().and_then(|p| p.file_name()).is_none_or(|n| *n != *slug) || (self.plain && agents::folder(self.pid.load(Relaxed)).is_some_and(|f| f != cwd)) {
            return not("it has moved to another folder");
        }
        if fresh::helpers_busy(&file) {
            return not("its helpers are working");
        }
        let past = fresh::past(&file, &fresh::stamp(note.started));
        if let Some(why) = fresh::holds(&past, now) {
            return not(why);
        }
        let Some(options) = arguments(pid).and_then(|a| fresh::options(&a)).map(without_ours).and_then(|o| fresh::adjusted(&o, &past, &self.meter.guard())) else {
            return not("it was started in a way that cannot be repeated for certain");
        };
        let l = state().layout.clone();
        let settings = meter::settings(&self.homes.claude, &l);
        if !self.alone.load(Relaxed) {
            return not("what it was started with may do something else when it ends");
        }
        agents::command("claude", &note.conversation, &options, false, settings.as_deref()).map_err(|e| e.to_string())
    }

    /// Ends the agent and brings it back in its conversation, unseen.
    fn renew(self: &Arc<Self>, mut command: Vec<String>, new: &str) -> Result<(), String> {
        let Some((pid, note)) = self.claude() else { return Err("it has just ended".into()) };
        let cwd = agents::folder(pid).unwrap_or_default();
        // A shell that waits for it gets its prompt back; without one, as
        // after a restart of ours, the terminal itself is started again.
        let typed = self.plain && unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) } != self.pid.load(Relaxed);
        if self.plain && !typed {
            then_shell(&mut command);
        }
        {
            let _s = self.screen.guard();
            let mut r = self.renewal.guard();
            r.tried = new.into();
            r.status = Some(self.flags.status.guard().clone());
            r.holds = true;
            if !typed {
                r.next = Some((command.clone(), cwd));
            }
            self.flags.still.store(true, Relaxed);
        }
        self.note();
        let wait = |secs: u64, f: &mut dyn FnMut() -> bool| {
            let t = Instant::now();
            while t.elapsed() < Duration::from_secs(secs) {
                if f() {
                    return true;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            false
        };
        // Someone may have begun to write while we looked.
        if self.wrote.guard().0.is_some_and(|t| t.elapsed() < Duration::from_secs(2)) {
            self.renewal.guard().tried.clear();
            self.move_on(true);
            return Err("later, it is in use".into());
        }
        // Asked politely, it saves and closes everything itself.
        unsafe { libc::kill(pid, libc::SIGTERM) };
        if !wait(15, &mut || unsafe { libc::kill(pid, 0) } != 0) {
            self.move_on(true);
            return Err("it did not want to stop".into());
        }
        if typed {
            // Back in the shell it was typed into: typed again.
            let shell = self.pid.load(Relaxed);
            let front = || unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
            wait(5, &mut || front() == shell);
            self.silence(400, 5);
            let line = command.pop().unwrap_or_default();
            let _ = pipe::put(self.pty.as_raw_fd(), format!(" {line}\r").as_bytes(), None, Some(Instant::now() + Duration::from_secs(5)));
        }
        let gone = || self.over.load(Relaxed) || !state().sessions.contains_key(&self.id);
        let (began, shell) = (Instant::now(), self.pid.load(Relaxed));
        let mut there = false;
        wait(30, &mut || {
            there = self.claude().is_some_and(|(p, n)| p != pid && n.conversation == note.conversation);
            // The prompt is back, so it has failed already.
            let failed = typed && began.elapsed() > Duration::from_secs(4) && unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) } == shell;
            there || failed || gone()
        });
        self.silence(800, 8);
        let there = there && !gone();
        // It may first ask how to go on. Keys pressed for the old one are no answer to that.
        let ready = there && wait(6, &mut || fresh::field(&self.screen.guard().vt.screen()));
        let lost = self.move_on(ready);
        let lost = if lost.trim().is_empty() { String::new() } else { format!(" What you wrote meanwhile was not passed on: “{lost}”") };
        announce();
        if there && !lost.is_empty() {
            problem(format!("Claude in {} asks something after its update.{lost}", self.name.get()));
            announce();
        }
        if !there {
            let text = format!("Claude in {} did not come back after its update. The conversation is safe: claude --resume {}{}", self.name.get(), note.conversation, if lost.is_empty() { String::new() } else { format!(".{lost}") });
            problem(text.clone());
            announce();
            return Err(text);
        }
        Ok(())
    }

    /// Until nothing was written for so many milliseconds.
    fn silence(&self, ms: u64, most: u64) {
        let (start, mut last, mut since) = (Instant::now(), self.flags.said.load(Relaxed), Instant::now());
        while since.elapsed() < Duration::from_millis(ms) && start.elapsed() < Duration::from_secs(most) {
            std::thread::sleep(Duration::from_millis(50));
            let n = self.flags.said.load(Relaxed);
            if n != last {
                (last, since) = (n, Instant::now());
            }
        }
    }
}

const DAY: u64 = 86_400;
const AFTER_LIMIT: &str = "The usage limit has reset. Check what is already done, then continue where you left off.";

/// Seconds after a limit has reset; Claude goes on first, and clocks differ.
fn grace() -> u64 {
    std::env::var("GMUX_GRACE").ok().and_then(|s| s.parse().ok()).unwrap_or(120)
}

fn after_limits() {
    if !state().layout.on("after_limit") {
        return;
    }
    let all: Vec<_> = state().sessions.values().cloned().collect();
    // A few each minute, not all in the same second.
    for _ in all.iter().filter(|s| s.go_on(fresh::now())).take(3) {}
}

/// Our own settings file is given anew each time.
fn without_ours(mut o: Vec<String>) -> Vec<String> {
    while let Some(i) = o.windows(2).position(|w| w[0] == "--settings" && w[1].ends_with("/claude-settings.json")) {
        o.drain(i..i + 2);
    }
    o
}

/// One after the other, so that they do not all start at once.
static RENEWING: Mutex<()> = Mutex::new(());

fn refresh(hurry: bool) -> String {
    let _one = RENEWING.guard();
    let mut said = String::new();
    let all: Vec<_> = state().sessions.values().cloned().collect();
    for s in all {
        let Some(new) = fresh::installed(&s.homes.user) else { continue };
        if state().closing {
            break;
        }
        let name = s.name.guard().clone();
        match s.stale(&new, hurry) {
            None => {}
            Some(Ok(command)) => match s.renew(command, &new) {
                Ok(()) => said += &format!("{name}: now {new}\n"),
                Err(e) => said += &format!("{name}: {e}\n"),
            },
            Some(Err(why)) => said += &format!("{name}: later, {why}\n"),
        }
    }
    said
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

pub fn announce() {
    // One at a time, or an older list could arrive last.
    static ORDER: Mutex<()> = Mutex::new(());
    let _order = ORDER.guard();
    let mut new = world();
    let old = {
        let st = state();
        if st.closing || st.restoring || st.last.as_ref() == Some(&new) {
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
    let Ok(body) = serde_json::to_vec(&new).map(Arc::new) else { return };
    st.last = Some(new);
    st.watchers.retain(|w| w.tell(&body));
}

fn save_sessions() {
    // The file must not end up older than what is remembered of it.
    static ORDER: Mutex<()> = Mutex::new(());
    let _order = ORDER.guard();
    let all: Vec<_> = state().sessions.values().cloned().collect();
    all.iter().for_each(|s| s.note());
    let mut new: Vec<Saved> = all.iter().filter_map(|s| s.saved()).collect();
    {
        let mut st = state();
        new.extend(st.unopened.iter().cloned());
        if st.closing || st.restoring || st.saved == new {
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
        i.attention = layout.may_call(s.id, s.face.get().now.state) || (i.marked && i.state == "done");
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
    options: Vec<String>,
    was: Option<Saved>,
    problem: Option<(String, Saved)>,
}

/// See `Layout::lines`.
static LINES: AtomicUsize = AtomicUsize::new(0);

fn terminal(size: Size, pty: RawFd, flags: &Arc<Flags>, begin: &[u8]) -> Terminal {
    let mut vt = Terminal::new(size.cols, size.rows);
    vt.keep(LINES.load(Relaxed));
    let (w, h) = cell(size);
    vt.resize(size.cols, size.rows, w, h);
    vt.write(begin);
    vt.set_effects(Box::new(Answers { pty, flags: flags.clone() }));
    vt
}

/// The program in a new terminal, started and also held by the keeper.
fn spawn(command: &[String], cwd: &str, env: &BTreeMap<String, String>, id: u32, size: Size, note: String) -> Result<(File, i32), String> {
    if !PathBuf::from(cwd).is_dir() {
        return Err(format!("the folder {cwd} is not there"));
    }
    let (pty, tty) = open_pty(size).map_err(|e| format!("cannot open a terminal: {e}"))?;
    pipe::never_block(pty.as_raw_fd());
    let link = keep::link(give)?;
    let pid = keep::spawn(&link, id, command, cwd, env, note, &pty, tty)?;
    Ok((pty, pid))
}

/// What a command is to be called while it runs; nothing for a shell that waits
/// for a person.
fn runs(command: &[String]) -> String {
    let base = |s: &str| s.rsplit('/').next().unwrap_or("").to_string();
    let name = base(&command[0]);
    if !["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "pwsh"].contains(&name.trim_start_matches('-')) {
        return name;
    }
    if command.iter().skip(1).any(|a| a == "-c") {
        // Our own way to go on in a shell afterwards.
        let ours = command[0] == "/bin/sh" && command.last().is_some_and(|l| l == "-l");
        return if ours { String::new() } else { command.last().and_then(|l| l.split(' ').next()).unwrap_or("").into() };
    }
    command.iter().skip(1).find(|a| !a.starts_with('-')).map(|a| base(a)).unwrap_or_default()
}

/// Which terminal this is, whoever asked for the session and from wherever. ssh,
/// sudo and containers take TERM along, but not what it means, and hardly any
/// machine knows `xterm-ghostty`: clear, nano, less or tmux would not work there.
/// So it has the name that all of them know. On this Mac TERMINFO leads to a
/// description by that name with everything Ghostty can do.
fn identify(env: &mut BTreeMap<String, String>) {
    let res = std::env::current_exe().ok().and_then(|p| Some(p.parent()?.parent()?.join("Resources")));
    let path = |d: &str| res.as_ref().map(|r| r.join(d)).filter(|p| p.exists()).map(|p| p.to_string_lossy().into_owned());
    env.insert("TERM".into(), "xterm-256color".into());
    env.insert("COLORTERM".into(), "truecolor".into());
    env.insert("TERM_PROGRAM".into(), "ghostty".into());
    env.insert("TERM_PROGRAM_VERSION".into(), "1.4.0".into());
    for (k, v) in [("TERMINFO", path("terminfo")), ("GHOSTTY_RESOURCES_DIR", path("ghostty"))] {
        if let Some(v) = v {
            env.insert(k.into(), v);
        }
    }
    // Our `ssh` for the shells (`shell/`): each has its own way to be told, and
    // none needs a file of the person's to be changed.
    let (Some(shell), Ok(exe)) = (path("shell"), std::env::current_exe()) else { return };
    env.insert("GMUX_BIN".into(), exe.to_string_lossy().into_owned());
    let ours = |v: &str| v.contains(".app/Contents/Resources/shell");
    if env.get("XDG_DATA_DIRS").is_none_or(|v| !ours(v)) {
        match env.get("XDG_DATA_DIRS").cloned().filter(|v| !v.is_empty()) {
            Some(was) => env.insert("_GMUX_XDG_WAS".into(), was),
            None => env.remove("_GMUX_XDG_WAS"),
        };
    }
    let was = env.get("_GMUX_XDG_WAS").cloned().unwrap_or("/usr/local/share:/usr/share".into());
    env.insert("XDG_DATA_DIRS".into(), format!("{shell}:{was}"));
    env.insert("_GMUX_XDG".into(), "1".into());
    if env.get("ZDOTDIR").is_none_or(|v| !ours(v)) {
        match env.get("ZDOTDIR").cloned() {
            Some(was) => env.insert("_GMUX_ZDOTDIR".into(), was),
            None => env.remove("_GMUX_ZDOTDIR"),
        };
    }
    env.insert("ZDOTDIR".into(), format!("{shell}/zsh"));
    // As `export -f` does it, here and in the bash of macOS.
    for k in ["BASH_FUNC_ssh%%", "__BASH_FUNC<ssh>()"] {
        env.insert(k.into(), "() { if [ -x \"$GMUX_BIN\" ]; then \"$GMUX_BIN\" ssh \"$@\"; else command ssh \"$@\"; fi; }".into());
    }
}

fn create(new: New) -> Result<u32, String> {
    let New { id, name, command, cwd, mut env, size, place, hold, plain, conversation, options, was, problem } = new;
    let fresh = id.is_none();
    identify(&mut env);
    env.extend(state().layout.target(&place)?.env.clone());
    let id = id.unwrap_or_else(|| {
        let mut st = state();
        st.next += 1;
        st.next
    });
    let size = size.sane();
    let kept = env.iter().filter(|(k, _)| agents::KEPT.contains(&k.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect();
    if std::env::var_os("GMUX_SOCKET").is_some() {
        env.insert("GMUX_SOCKET".into(), socket_path().to_string_lossy().into_owned());
    }
    // Last, so it hides nothing: what runs in here can use `gmux`.
    if let Some(dir) = std::env::current_exe().ok().as_deref().and_then(|p| p.parent()).map(|d| d.to_string_lossy().into_owned()) {
        let path = env.entry("PATH".into()).or_insert_with(|| "/usr/bin:/bin:/usr/sbin:/sbin".into());
        if !path.split(':').any(|p| p == dir) {
            *path = format!("{path}:{dir}");
        }
    }
    // Put together here, or nothing but the agent.
    let alone = hold || was.is_some() || command[0].rsplit('/').next() == Some("claude");
    let start = cwd.clone();
    let cwd = problem.as_ref().map_or(cwd, |(_, s)| s.cwd.clone());
    let name = name.filter(|n| !n.is_empty()).unwrap_or_else(|| folder_name(&cwd));
    let program = if problem.is_none() && (!plain || fresh) { runs(&command) } else { String::new() };
    let started = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let h = Held { name, cwd, program, env, size, started, conversation: (conversation, PathBuf::new()), plain, kept, problem, was, hold, options, alone, first: true, ..Default::default() };
    let (pty, pid) = spawn(&command, &start, &h.env, id, size, serde_json::to_string(&h).unwrap_or_default())?;
    let flags = Arc::new(Flags::default());
    let vt = terminal(size, pty.as_raw_fd(), &flags, &[]);
    let s = session(id, h, pty, pid, flags, vt, false);
    enter(s, &place, false)?;
    Ok(id)
}

fn session(id: u32, h: Held, pty: File, pid: i32, flags: Arc<Flags>, vt: Terminal, patched: bool) -> Arc<Session> {
    Arc::new(Session {
        id,
        name: Mutex::new(h.name),
        program: h.program,
        cwd: Mutex::new(h.cwd),
        homes: Homes::new(&h.env),
        env: h.env,
        size: Mutex::new(h.size),
        sizes: AtomicU64::new(0),
        pid: AtomicI32::new(pid),
        pty,
        flags,
        screen: Mutex::new(Screen { vt, client: None, links: Links::default(), turn: 0, title: String::new(), now: Record::default(), since: 0, front: Front::default() }),
        face: Mutex::default(),
        started: UNIX_EPOCH + Duration::from_secs(h.started),
        conversation: Mutex::new(h.conversation),
        plain: h.plain,
        kept: h.kept,
        problem: h.problem,
        was: Mutex::new(h.was),
        lost: AtomicBool::new(false),
        failed: AtomicBool::new(false),
        alone: AtomicBool::new(h.alone),
        first: AtomicBool::new(h.first),
        git: Mutex::default(),
        secret: AtomicBool::new(false),
        meter: Mutex::new(h.meter),
        told: Mutex::default(),
        replied: Mutex::default(),
        asks: AtomicBool::new(false),
        heard: AtomicU64::new(u64::MAX),
        cut: Mutex::default(),
        wants: Mutex::default(),
        hold: h.hold,
        options: Mutex::new(h.options),
        partial: AtomicBool::new(h.partial),
        wrote: Mutex::default(),
        renewal: Mutex::default(),
        over: AtomicBool::new(false),
        leave: Default::default(),
        noted: Mutex::default(),
        patched,
    })
}

/// On the list, in its place, and running.
fn enter(s: Arc<Session>, place: &Place, adopted: bool) -> Result<(), String> {
    let id = s.id;
    {
        let mut st = state();
        st.sessions.insert(id, s.clone());
        // One that is back has its place already. For a new one it may have
        // gone meanwhile; the session still needs one.
        if !st.layout.sessions().contains(&id) && st.layout.started(id, place).is_err() {
            st.layout.started(id, &Place::default())?;
        }
    }
    crate::dirs::remember(&s.cwd.guard());
    s.note();
    announce();
    thread(move || s.pump(adopted));
    Ok(())
}

fn attach(s: Arc<Session>, conn: UnixStream, size: Size) -> io::Result<()> {
    let out = Window::new(conn.try_clone()?)?;
    let late;
    let me = {
        let mut screen = s.screen.guard();
        if let Some(old) = screen.client.take() {
            old.send(TAKEN, &[]);
        }
        // First to the new size, so the replay is laid out for this window. Not
        // while everything is handed over: the window soon comes to the next service.
        let open = GATE.try_read();
        late = open.is_err();
        if !late {
            s.resize(&mut screen, size);
        }
        let mut who = s.pid.load(Relaxed).to_le_bytes().to_vec();
        who.push(s.patched.into());
        out.send(PROGRAM, &who);
        out.send(OUTPUT, &screen.vt.replay());
        screen.client = Some(out);
        s.flags.attached.store(true, Relaxed);
        screen.turn += 1;
        screen.turn
    };
    if late {
        // Still here after all, if nothing came of it.
        let _gate = gate();
        s.resize(&mut s.screen.guard(), size);
    }
    announce();
    // All of its history was read just now.
    pack(s.id);
    let from = inside(&conn);
    let mut body = Vec::new();
    while let Ok(Some(kind)) = read_frame(&mut pipe::Patient(&conn), &mut body) {
        match kind {
            // See `may_type`; reports of the terminal itself go through.
            INPUT if from.is_some() && !body.starts_with(b"\x1b[?") && !body.starts_with(b"\x1b]") && may_type(&s, &body, true, from).is_err() => {}
            INPUT if s.over.load(Relaxed) => {
                if body.contains(&b'\r') {
                    s.leave();
                }
            }
            INPUT => {
                let _gate = gate();
                s.wrote(&body);
                {
                    let mut r = s.renewal.guard();
                    if r.holds {
                        // A key pressed, not the answers of the window.
                        if !body.starts_with(b"\x1b[?") && !body.starts_with(b"\x1b]") && !body.starts_with(b"\x1b[I") && !body.starts_with(b"\x1b[O") {
                            r.held.extend(&body);
                        }
                        continue;
                    }
                }
                if pipe::put(s.pty.as_raw_fd(), &body, Some(conn.as_raw_fd()), None).is_err() {
                    break;
                }
                // Not for mouse and focus reports, which nobody typed.
                if !body.starts_with(b"\x1b[") {
                    s.change(Status::typed);
                }
            }
            PAUSED => s.flags.paused.store(true, Relaxed),
            RESIZE => {
                if let Ok(size) = serde_json::from_slice(&body) {
                    // Its picture may have been handed over already; then the
                    // window tells the next service, which tells the program.
                    let _gate = gate();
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

/// The session a program was started in, however deep.
fn inside(conn: &UnixStream) -> Option<u32> {
    let pid = crate::client::owner(conn)?;
    let all: Vec<_> = state().sessions.values().map(|s| (s.pid.load(Relaxed), s.id)).collect();
    crate::client::parents(pid).find_map(|pid| all.iter().find(|(p, _)| *p == pid).map(|(_, id)| *id))
}

/// See `client::may_stop`.
fn may_stop(from: Option<u32>) -> Result<(), String> {
    if from.is_some() && !state().layout.on("agents_end") { Err(crate::client::NOT_FROM_HERE.into()) } else { Ok(()) }
}

/// Whether text or keys may go to a session now. An answer to an approval, a
/// question or a password is the person's: `force` is for them, and for what
/// runs in a session (`from`) only if they have allowed it. This keeps honest
/// agents from it; it is no wall, as they run as the same user.
fn may_type(s: &Session, b: &[u8], force: bool, from: Option<u32>) -> Result<(), String> {
    // First a sign that it is in use, which keeps an update from starting.
    s.wrote(b);
    let start = Instant::now();
    let mut waited = false;
    while s.renewal.guard().holds {
        waited = true;
        if start.elapsed() > Duration::from_secs(70) {
            return Err(format!("{} is being updated, try again in a moment", s.name.get()));
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    if waited && s.claude().is_none() {
        return Err(format!("Claude in {} did not come back after its update, so nothing was typed", s.name.get()));
    }
    let now = s.face.get().now;
    let what = if now.state.blocked() {
        format!("waits for an answer ({}); this", if now.message.is_empty() { now.state.name() } else { &now.message })
    } else if s.asks_secret() {
        "asks for a password; this".into()
    } else {
        return Ok(());
    };
    let name = s.name.get();
    if from.is_some() && !state().layout.on("agents_answer") {
        return Err(format!("{name} {what} is for the person to answer. They can allow it in gmux: Settings, Agents may answer for you"));
    }
    if force { Ok(()) } else { Err(format!("{name} {what} would be taken for it. Look first, or use --force")) }
}

/// Typed as if pasted, and Return after it.
fn send(s: &Session, text: &str, enter: bool, force: bool, from: Option<u32>) -> Result<(), String> {
    may_type(s, text.as_bytes(), force, from)?;
    let _gate = gate();
    let until = Some(Instant::now() + Duration::from_secs(20));
    let put = |b: &[u8]| pipe::put(s.pty.as_raw_fd(), b, None, until).map_err(|e| match e.kind() {
        io::ErrorKind::TimedOut => format!("{} does not read what is typed", s.name.get()),
        _ => e.to_string(),
    });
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
        s.wrote(b"\r");
        put(b"\r")?;
    }
    Ok(())
}

fn answer(req: Request, from: Option<u32>) -> Result<Reply, String> {
    Ok(match req {
        Request::New { name, command, cwd, env, size, place, hold } => {
            let new = New { id: None, name, plain: !hold, command, cwd, env, size, place, hold, conversation: String::new(), options: Vec::new(), was: None, problem: None };
            Reply { id: Some(create(new)?), ..Default::default() }
        }
        Request::Find { text } => {
            let text = text.to_lowercase();
            let all: Vec<_> = state().sessions.values().cloned().collect();
            let mut found = Vec::new();
            // At the same time: with much history each takes a moment.
            let texts: Vec<_> = std::thread::scope(|x| {
                let all: Vec<_> = all.iter().filter(|_| !text.trim().is_empty()).map(|s| (s, std::thread::Builder::new().spawn_scoped(x, || s.screen.guard().vt.text()))).collect();
                all.into_iter().map(|(s, t)| (s, t.ok().and_then(|t| t.join().ok()).unwrap_or_default())).collect()
            });
            for (s, t) in texts {
                pack(s.id);
                // The latest first, and not the same line over and over.
                let mut seen = HashSet::new();
                found.extend(t.lines().rev().map(str::trim).filter(|l| l.to_lowercase().contains(&text) && seen.insert(l.to_string())).take(20).map(|l| (s.id, l.chars().take(300).collect())));
            }
            Reply { found: Some(found), ..Default::default() }
        }
        Request::MayStop => {
            may_stop(from)?;
            Reply::default()
        }
        Request::HandOver { exe } => {
            may_stop(from)?;
            hand_over(exe)?;
            Reply::default()
        }
        Request::Refresh => Reply { text: Some(refresh(true)), ..Default::default() },
        Request::Dismiss => {
            state().problems.clear();
            announce();
            Reply::default()
        }
        Request::List => Reply { sessions: Some(world().sessions), ..Default::default() },
        Request::Asks { session, tool, input } => {
            let s = find(&session)?;
            // About itself only, and nothing that no one could read anyway.
            if from.is_some_and(|f| f != s.id) || input.to_string().len() > 200_000 {
                return Ok(Reply::default());
            }
            let mut t = s.told.guard();
            // Its helpers can ask for something at the same time.
            if t.len() > 5 {
                t.remove(0);
            }
            t.push((tool, input));
            Reply::default()
        }
        Request::Meter { session, meter } => {
            find(&session)?.measured("claude", meter);
            Reply::default()
        }
        Request::Text { session } => {
            let s = find(&session)?;
            pack(s.id);
            let text = s.screen.guard().vt.text();
            Reply { text: Some(text), ..Default::default() }
        }
        Request::Send { session, text, enter, force } => {
            let s = find(&session)?;
            send(&s, &text, enter, force, from)?;
            Reply::default()
        }
        Request::Keys { session, keys, force } => {
            let s = find(&session)?;
            // All or nothing: half of a sequence can do anything.
            if let Some(bad) = { let x = s.screen.guard(); keys.iter().find(|k| x.vt.key(k).is_none()).cloned() } {
                return Err(format!("no key is called {bad}; such as ctrl+c, shift+tab, up, enter, f5 or a letter"));
            }
            for (n, k) in keys.iter().take(1000).enumerate() {
                if n > 0 {
                    // An escape and a letter at once would be alt and that letter.
                    std::thread::sleep(Duration::from_millis(if keys[n - 1].to_lowercase().starts_with("esc") { 60 } else { 8 }));
                }
                // Looked at anew for each: the one before may have led to a question.
                let b = s.screen.guard().vt.key(k).unwrap_or_default();
                may_type(&s, &b, force, from)?;
                let _gate = gate();
                pipe::put(s.pty.as_raw_fd(), &b, None, Some(Instant::now() + Duration::from_secs(20))).map_err(|e| match e.kind() {
                    io::ErrorKind::TimedOut => format!("{} does not read what is typed", s.name.get()),
                    _ => e.to_string(),
                })?;
                if !b.starts_with(b"\x1b[") {
                    s.change(Status::typed);
                }
            }
            Reply::default()
        }
        Request::Screen { session, ansi } => {
            let s = find(&session)?;
            let x = s.screen.guard();
            let mut v = x.vt.view();
            v["text"] = if ansi { x.vt.colored() } else { x.vt.screen() }.into();
            Reply { value: Some(v), ..Default::default() }
        }
        Request::Ask { session } => Reply { value: find(&session)?.asked().map(|a| serde_json::json!(a)), ..Default::default() },
        Request::Answer { session, id, choice, text } => {
            let s = find(&session)?;
            let gone = || format!("{} asks for something else by now", s.name.get());
            let a = s.asked().filter(|a| a.id == id).ok_or_else(gone)?;
            let c = a.choices.get((choice as usize).wrapping_sub(1)).ok_or("there is no such answer")?;
            let put = |b: &[u8]| -> Result<(), String> {
                may_type(&s, b, true, from)?;
                let _gate = gate();
                pipe::put(s.pty.as_raw_fd(), b, None, Some(Instant::now() + Duration::from_secs(5))).map_err(|e| e.to_string())
            };
            may_type(&s, b"", true, from)?;
            {
                // One at a time, and each question once.
                let mut last = s.replied.guard();
                if last.as_ref().is_some_and(|(i, t)| *i == id && t.elapsed() < Duration::from_millis(1500)) {
                    return Err(format!("{} has that answer already", s.name.get()));
                }
                // The last look, right before the key.
                if s.asked().is_none_or(|a| a.id != id) {
                    return Err(gone());
                }
                put(choice.to_string().as_bytes())?;
                *last = Some((id, Instant::now()));
            }
            let text: String = text.trim().chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
            if c.text && !text.is_empty() {
                // Its field for words is there in a moment; or it asks for the
                // next thing, which these words are not for.
                std::thread::sleep(Duration::from_millis(400));
                let next = s.asked();
                if next.is_some_and(|n| n.what != a.what || n.question != a.question) || s.asks_secret() {
                    return Err(format!("{} was told, but asks for the next thing already, so your words were not sent", s.name.get()));
                }
                let b = if s.screen.guard().vt.bracketed_paste() { format!("\x1b[200~{text}\x1b[201~") } else { text };
                put(b.as_bytes())?;
                std::thread::sleep(Duration::from_millis(150));
                put(b"\r")?;
            }
            Reply::default()
        }
        Request::Said { session } => Reply { value: find(&session)?.said().map(|a| serde_json::json!(a)), ..Default::default() },
        Request::Overview => {
            let (all, l) = { let st = state(); (st.sessions.values().cloned().collect::<Vec<_>>(), st.layout.clone()) };
            let all: Vec<_> = all.iter().filter(|s| !l.is_private(s.id)).map(|s| {
                let i = s.info();
                serde_json::json!({ "id": i.id, "name": i.name, "state": i.state, "since": i.since, "asks": i.asks, "limited": i.limited, "text": s.gist() })
            }).collect();
            Reply { value: Some(all.into()), ..Default::default() }
        }
        Request::Reply { session, id, text } => {
            let s = find(&session)?;
            let name = s.name.get();
            if text.trim().is_empty() {
                return Err("there is nothing to send".into());
            }
            // Before `may_type`, which notes that something is being written.
            let mut last = s.replied.guard();
            if last.as_ref().is_some_and(|(i, _)| *i == id) {
                return Err(format!("{name} has that answer already"));
            }
            if s.said().is_none_or(|a| a.id != id) {
                return Err(format!("{name} has gone on since"));
            }
            let was = s.wrote.guard().1;
            let field = { let x = s.screen.guard(); fresh::field_free(&x.vt.colored()) };
            match field {
                None => return Err(format!("a menu is open in {name}, so nothing was sent")),
                Some(false) if was != Draft::None => return Err(format!("something stands in {name} that was not sent; look there first")),
                _ => {}
            }
            send(&s, &text, true, false, from)?;
            *last = Some((id, Instant::now()));
            Reply::default()
        }
        Request::Mark { session } => {
            find(&session)?.change(|s| s.marked = true);
            Reply::default()
        }
        Request::Ended => {
            // What is in a private tab is not told, as anywhere else.
            let all: Vec<_> = state().ended.iter().rev().map(|e| {
                let p = e.place.private;
                let t = |s: &str| if p { "" } else { s }.to_string();
                serde_json::json!({ "key": e.key, "name": if p { "Private".into() } else { e.name.clone() }, "cwd": t(&e.saved.cwd), "agent": t(&e.saved.agent), "at": e.key / 1000, "private": p })
            }).collect();
            Reply { value: Some(all.into()), ..Default::default() }
        }
        Request::Reopen { key } => Reply { id: Some(bring_back(key)?), ..Default::default() },
        Request::Fork { session, down } => {
            let s = find(&session)?;
            let i = s.info();
            let id = s.conversation.guard().0.clone();
            if !agents::exists(&i.agent, &id, &s.homes) {
                return Err(format!("{} has no conversation that can be forked", i.name));
            }
            let l = state().layout.clone();
            let settings = (i.agent == "claude").then(|| meter::settings(&s.homes.claude, &l)).flatten();
            let options = s.options.get();
            if s.partial.load(Relaxed) {
                problem(format!("{} was started with options that gmux does not keep, so its fork came without them. Look before you rely on one that restricts it.", i.name));
            }
            let command = agents::fork(&i.agent, &id, &options, settings.as_deref()).map_err(|e| e.to_string())?;
            let size = *s.size.guard();
            let place = Place { split: Some(s.id), down, ..Default::default() };
            let new = New { id: None, name: Some(format!("{} fork", i.name)), command, cwd: i.cwd, env: s.env.clone(), size, place, hold: true, plain: false, conversation: String::new(), options, was: None, problem: None };
            Reply { id: Some(create(new)?), ..Default::default() }
        }
        Request::Resize { session, size } => {
            let s = find(&session)?;
            if s.flags.attached.load(Relaxed) {
                return Err(format!("a window shows {} and decides about its size", s.name.get()));
            }
            // Its pixels stay as they were, or pictures would come out wrong.
            let old = *s.size.guard();
            let (w, h) = cell(old);
            let _gate = gate();
            let new = Size { width: (w as u16).saturating_mul(size.cols), height: (h as u16).saturating_mul(size.rows), ..size };
            s.resize(&mut s.screen.guard(), new);
            announce();
            Reply::default()
        }
        Request::Kill { sessions } => {
            // A name that is wrong ends nothing. A number may have gone just before.
            let gone = |s: &str| s.parse::<u32>().is_ok() && sessions.len() > 1;
            let all: Vec<_> = sessions.iter().map(|s| find(s)).zip(&sessions).filter(|(r, s)| r.is_ok() || !gone(s)).map(|(r, _)| r).collect::<Result<_, _>>()?;
            // All there are, whether they were counted out or not.
            let ids: HashSet<u32> = all.iter().map(|s| s.id).collect();
            if ids.len() > 1 && state().sessions.keys().all(|id| ids.contains(id)) {
                may_stop(from)?;
            }
            all.iter().for_each(|s| s.end());
            Reply::default()
        }
        Request::Seen { session } => {
            find(&session)?.change(Status::seen);
            Reply::default()
        }
        Request::Edit { edit } => {
            if let (Edit::Option { key, on: true }, Some(_)) = (&edit, from) {
                if ["agents_answer", "agents_end"].contains(&key.as_str()) {
                    return Err("only the person can allow that, in gmux under Settings".into());
                }
            }
            let (id, lines) = { let mut st = state(); (st.layout.edit(edit)?, st.layout.lines()) };
            if LINES.swap(lines, Relaxed) != lines {
                let all: Vec<_> = state().sessions.values().cloned().collect();
                all.iter().for_each(|s| s.screen.guard().vt.keep(lines));
            }
            announce();
            Reply { id, ..Default::default() }
        }
        Request::Rename { session, name } => {
            let s = find(&session)?;
            let name = name.trim();
            *s.name.guard() = if name.is_empty() { folder_name(&s.cwd.get()) } else { name.into() };
            announce();
            Reply::default()
        }
        Request::Stats => {
            let n = state().sessions.len();
            Reply { value: Some(health::report(n)), ..Default::default() }
        }
        Request::Stalled { ms } => {
            health::stalled(ms);
            Reply::default()
        }
        Request::Version => Reply { text: Some(env!("CARGO_PKG_VERSION").into()), ..Default::default() },
        Request::Attach { .. } | Request::Watch => return Err("not here".into()),
    })
}

/// Taken until the sessions are back.
static READY: RwLock<()> = RwLock::new(());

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
                let w = Arc::new(Watcher::default());
                state().watchers.push(w.clone());
                w.begin(serde_json::to_vec(&world())?);
                let app = crate::client::owner(&conn).filter(|p| process_name(*p).as_deref() == Some("gmux-app"));
                app.inspect(|p| health::app(*p, true));
                let (out, to) = (w.clone(), conn.try_clone()?);
                thread(move || out.run(to));
                // Until it goes: nothing more comes from there.
                while conn.read(&mut [0; 64]).is_ok_and(|n| n > 0) {}
                w.end();
                app.inspect(|p| health::app(*p, false));
                state().watchers.retain(|x| !Arc::ptr_eq(x, &w));
                let _ = conn.shutdown(std::net::Shutdown::Both);
                return Ok(());
            }
            Ok(req) => {
                // Only where it matters who asks.
                let from = if matches!(req, Request::Send { .. } | Request::Keys { .. } | Request::Answer { .. } | Request::Asks { .. } | Request::Kill { .. } | Request::MayStop | Request::HandOver { .. } | Request::Edit { edit: Edit::Option { .. } }) { inside(&conn) } else { None };
                answer(req, from)
            }
        };
        let reply = reply.unwrap_or_else(|e| Reply { error: Some(e), ..Default::default() });
        write_frame(&mut conn, REPLY, &serde_json::to_vec(&reply)?)?;
    }
    Ok(())
}

pub fn thread(f: impl FnOnce() + Send + 'static) {
    if let Err(e) = std::thread::Builder::new().stack_size(512 << 10).spawn(f) {
        { let _ = std::io::Write::write_fmt(&mut std::io::stderr(), format_args!("gmux: cannot start a thread: {e}\n")); }
    }
}

pub fn same_user(conn: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    unsafe { libc::getpeereid(conn.as_raw_fd(), &mut uid, &mut gid) == 0 && uid == libc::getuid() }
}

/// The socket, and the lock that says it is ours.
/// Said before it ends. A takeover starts two services, and the one that was not
/// needed waits a moment: it must not come up because of that end.
pub fn told_to_stop() {
    let _ = fs::write(socket_path().with_extension("stopped"), micros().to_string());
}

/// Only for a while, and never by a time to come, as clocks are set.
fn is_over(begun: u64, told: u64, now: u64) -> bool {
    begun > 0 && begun < told && told <= now && now - told < 60_000_000
}

fn micros() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_micros() as u64)
}

/// When this process was started, by the same clock.
fn begun() -> u64 {
    let mut i: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of_val(&i) as i32;
    let ok = unsafe { libc::proc_pidinfo(libc::getpid(), libc::PROC_PIDTBSDINFO, 0, &mut i as *mut _ as _, size) } == size;
    if ok { i.pbi_start_tvsec * 1_000_000 + i.pbi_start_tvusec } else { 0 }
}

fn open() -> io::Result<(File, u64)> {
    let path = socket_path();
    fs::DirBuilder::new().recursive(true).mode(0o700).create(path.parent().unwrap_or("/".as_ref()))?;
    // One service per socket. The lock goes away with the process.
    let lock = File::create(path.with_extension("lock"))?;
    // The one before may be just about gone.
    let mine = (0..50).any(|n| n > 0 && { std::thread::sleep(Duration::from_millis(10)); false } || unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0);
    if !mine {
        return Err(io::Error::new(io::ErrorKind::AddrInUse, "gmux is already running"));
    }
    let told = fs::read_to_string(path.with_extension("stopped")).ok().and_then(|t| t.trim().parse().ok());
    if told.is_some_and(|t| is_over(begun(), t, micros())) {
        return Err(io::Error::other("gmux was stopped meanwhile"));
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
    keep::more_files();
    unsafe { libc::signal(libc::SIGHUP, libc::SIG_IGN) };
    let events = Events::new()?;
    // Whoever connects during this waits in the queue of the socket.
    let hold = READY.write();
    let mut ours = open()?;
    restore();
    drop(hold);
    announce();
    crate::unlock::watch();
    let (n, on) = { let st = state(); (st.sessions.len(), st.layout.on("stats")) };
    health::begin(on);
    health::log(&format!("service {} started, {n} sessions", env!("CARGO_PKG_VERSION")));
    health::tick(n, on);
    let mut folder = events.folder();
    let mut refreshed = Instant::now();
    thread(move || loop {
        std::thread::sleep(Duration::from_secs_f64(health::every().min(60.0)));
        let (n, on) = { let st = state(); (st.sessions.len(), st.layout.on("stats")) };
        health::tick(n, on);
        after_limits();
        if refreshed.elapsed() > Duration::from_secs(55) && state().layout.on("fresh") {
            refreshed = Instant::now();
            refresh(false);
        }
    });
    loop {
        // Looked at once before the first wait too, in case it changed meanwhile.
        let there = |ours: &(File, u64)| socket_path().metadata().is_ok_and(|m| m.ino() == ours.1);
        while !there(&ours) {
            // Someone deleted or moved it. The sessions live on, so they need a door.
            match open() {
                Ok(new) => {
                    ours = new;
                    keep::door();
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
    told_to_stop();
    health::log("service ends");
    // What runs now is what comes back, so nothing is taken off the list any more.
    save_sessions();
    let all: Vec<_> = {
        let mut st = state();
        st.closing = true;
        st.sessions.values().cloned().collect()
    };
    for s in &all {
        if let Some(c) = &s.screen.guard().client {
            c.send(STOPPED, &[]);
        }
    }
    if !keep::end() {
        all.iter().filter(|s| !s.over.load(Relaxed)).for_each(|s| s.signaller()(libc::SIGHUP));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{begun, is_over, micros, split_title, Links};

    #[test]
    fn started_before_the_stop() {
        let s = 1_000_000;
        assert!(is_over(10 * s, 11 * s, 12 * s));
        assert!(!is_over(11 * s, 10 * s, 12 * s) && !is_over(0, 11 * s, 12 * s));
        // The clock was set back, or it is long ago.
        assert!(!is_over(10 * s, 99 * s, 12 * s) && !is_over(10 * s, 11 * s, 90 * s));
        assert!(begun() > 0 && begun() < micros() && micros() - begun() < 600 * s);
    }

    #[test]
    fn links_on_huge_screens() {
        let all = b"a\x1b]8;;http://x\x1b\\b\x1b]8;;\x1b\\c\x1b]8;id=1;y\x07d\x1b]8;;\x07\x1b]88;\x1b[8;5m\x1b\x1b]8;;z\x07";
        let want = b"a\x1b]88;;http://x\x1b\\b\x1b]8;;\x1b\\c\x1b]88;id=1;y\x07d\x1b]8;;\x07\x1b]88;\x1b[8;5m\x1b\x1b]88;;z\x07";
        for cut in 0..all.len() {
            let mut l = Links::default();
            let mut out = l.strip(48_000, &all[..cut]).into_owned();
            out.extend(l.strip(48_000, &all[cut..]).iter());
            assert_eq!(String::from_utf8_lossy(&out), String::from_utf8_lossy(want), "cut at {cut}");
            assert_eq!(l.strip(1000, all), &all[..]);
        }
    }

    #[test]
    fn what_a_command_is_called() {
        for (c, want) in [("/bin/zsh -l", ""), ("bash --norc -i", ""), ("/usr/bin/npm test", "npm"), ("sleep 9", "sleep"), ("bash /x/build.sh all", "build.sh"), ("claude", "claude")] {
            assert_eq!(super::runs(&c.split(' ').map(String::from).collect::<Vec<_>>()), want, "{c}");
        }
        assert_eq!(super::runs(&["sh".into(), "-c".into(), "make all; true".into()]), "make");
    }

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
