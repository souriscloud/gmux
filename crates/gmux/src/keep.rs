//! The keeper: a small process that starts the programs and holds their
//! terminals, so that they go on when the service crashes or is replaced by a
//! newer one. It reads and writes no terminal and understands nothing of what
//! it keeps. It has to work with services of later versions, so what is said
//! here may only be added to.

use crate::proto::Size;
use crate::service::{socket_path, Guard};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::fs::{self, File};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicU32, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

/// Service → keeper. Files come along with `Spawn` (the terminal's own end,
/// then the program's) and `Adopt` (its own end).
#[derive(Serialize, Deserialize, Clone)]
#[serde(tag = "do", rename_all = "snake_case")]
enum Ask {
    /// The service itself; `exe` starts it again.
    Hello { version: String, exe: PathBuf },
    /// One session with its terminal, its note and its picture.
    Take { id: u32 },
    /// Takes the place of what the session had before. The note comes along, or
    /// a service that ends right now would leave a program nobody knows about.
    Spawn {
        id: u32,
        command: Vec<String>,
        cwd: String,
        env: BTreeMap<String, String>,
        /// Since 0.8.2.
        #[serde(default)]
        note: String,
    },
    /// Started by a keeper that is gone.
    Adopt { id: u32, pid: i32 },
    /// What a later service needs to know, and what is on the screen.
    Note { id: u32, note: String },
    Release { id: u32 },
    /// The service ends on purpose, and `exe` takes over.
    Leave { exe: PathBuf },
    /// Our folder was deleted; the socket is needed again.
    Door,
    /// Ends, but only if it holds nothing.
    Retire,
    /// Ends, and hangs up on every program.
    End,
}

#[derive(Serialize, Deserialize)]
struct Asked {
    seq: u32,
    #[serde(flatten)]
    ask: Ask,
}

/// Keeper → service. `seq` 0 is the end of a program, which nobody asked for.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
pub struct Told {
    seq: u32,
    error: Option<String>,
    pub version: String,
    /// What it holds.
    pub ids: Vec<u32>,
    /// The service before left on purpose.
    pub planned: bool,
    pub pid: i32,
    pub note: String,
    end: Option<End>,
}

#[derive(Serialize, Deserialize, Clone, Copy, Default, Debug, PartialEq)]
pub struct End {
    pub code: i32,
    /// By a signal.
    pub killed: bool,
}

fn path(what: &str) -> PathBuf {
    socket_path().with_extension(what)
}

// MARK: messages with files

/// Lengths of the two parts, the message, then bytes that go with it.
fn pack(message: &impl Serialize, blob: &[u8]) -> Vec<u8> {
    let m = serde_json::to_vec(message).unwrap_or_default();
    let mut b = Vec::with_capacity(8 + m.len() + blob.len());
    b.extend((m.len() as u32).to_le_bytes());
    b.extend((blob.len() as u32).to_le_bytes());
    b.extend(m);
    b.extend(blob);
    b
}

/// The files go with the first byte.
fn send(sock: RawFd, b: &[u8], files: &[RawFd]) -> io::Result<usize> {
    unsafe {
        let mut part = libc::iovec { iov_base: b.as_ptr() as _, iov_len: b.len() };
        let mut m: libc::msghdr = std::mem::zeroed();
        (m.msg_iov, m.msg_iovlen) = (&mut part, 1);
        let mut room = [0u64; 8];
        if !files.is_empty() {
            let size = (files.len() * 4) as u32;
            m.msg_control = room.as_mut_ptr() as _;
            m.msg_controllen = libc::CMSG_SPACE(size);
            let c = libc::CMSG_FIRSTHDR(&m);
            ((*c).cmsg_level, (*c).cmsg_type, (*c).cmsg_len) = (libc::SOL_SOCKET, libc::SCM_RIGHTS, libc::CMSG_LEN(size));
            std::ptr::copy_nonoverlapping(files.as_ptr(), libc::CMSG_DATA(c) as *mut RawFd, files.len());
        }
        match libc::sendmsg(sock, &m, 0) {
            n if n >= 0 => Ok(n as usize),
            _ => Err(io::Error::last_os_error()),
        }
    }
}

#[derive(Default)]
struct Inbox {
    bytes: Vec<u8>,
    files: VecDeque<OwnedFd>,
}

impl Inbox {
    /// False at the end.
    fn read(&mut self, sock: RawFd) -> io::Result<bool> {
        let had = self.bytes.len();
        self.bytes.resize(had + (256 << 10), 0);
        let n = unsafe {
            let mut part = libc::iovec { iov_base: self.bytes[had..].as_mut_ptr() as _, iov_len: 256 << 10 };
            let mut room = [0u64; 8];
            let mut m: libc::msghdr = std::mem::zeroed();
            (m.msg_iov, m.msg_iovlen) = (&mut part, 1);
            (m.msg_control, m.msg_controllen) = (room.as_mut_ptr() as _, 64);
            let n = libc::recvmsg(sock, &mut m, 0);
            let e = io::Error::last_os_error();
            let mut c = if n > 0 { libc::CMSG_FIRSTHDR(&m) } else { std::ptr::null_mut() };
            while !c.is_null() {
                if (*c).cmsg_level == libc::SOL_SOCKET && (*c).cmsg_type == libc::SCM_RIGHTS {
                    for i in 0..((*c).cmsg_len as usize - libc::CMSG_LEN(0) as usize) / 4 {
                        let fd = *(libc::CMSG_DATA(c) as *const RawFd).add(i);
                        libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
                        self.files.push_back(OwnedFd::from_raw_fd(fd));
                    }
                }
                c = libc::CMSG_NXTHDR(&m, c);
            }
            self.bytes.truncate(had + n.max(0) as usize);
            if n < 0 {
                return Err(e);
            }
            n
        };
        Ok(n > 0)
    }

    fn next(&mut self) -> Option<(Vec<u8>, Vec<u8>)> {
        let len = |i: usize| self.bytes.get(i..i + 4).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize);
        let (m, b) = (len(0)?, len(4)?);
        if self.bytes.len() < 8 + m + b {
            return None;
        }
        let r = (self.bytes[8..8 + m].to_vec(), self.bytes[8 + m..8 + m + b].to_vec());
        self.bytes.drain(..8 + m + b);
        if self.bytes.is_empty() {
            self.bytes = Vec::new();
        }
        Some(r)
    }
}

fn buffers(sock: RawFd) {
    let size: libc::c_int = 256 << 10;
    for what in [libc::SO_SNDBUF, libc::SO_RCVBUF] {
        unsafe { libc::setsockopt(sock, libc::SOL_SOCKET, what, &size as *const _ as _, 4) };
    }
}

// MARK: starting programs

/// Each session and window needs a few files, and macOS allows only 256 at
/// first. The programs get what was usual, some choke on more.
static USUAL: OnceLock<libc::rlimit> = OnceLock::new();

pub fn more_files() {
    let mut l: libc::rlimit = unsafe { std::mem::zeroed() };
    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut l) } == 0 {
        let _ = USUAL.set(l);
        // More than this macOS refuses, whatever it says.
        l.rlim_cur = l.rlim_max.min(10240).max(l.rlim_cur);
        unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &l) };
    }
}

/// A new process begins with nothing of ours, in a session of its own.
fn clean(cmd: &mut Command, tty: bool) -> &mut Command {
    let usual = USUAL.get().copied();
    let open = unsafe { libc::getdtablesize() }.min(10240);
    unsafe {
        cmd.pre_exec(move || {
            // Whatever another thread was just opening, such as the terminal of
            // another session, is not for this program.
            for fd in 3..open {
                libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
            }
            if let Some(l) = &usual {
                libc::setrlimit(libc::RLIMIT_NOFILE, l);
            }
            for s in 1..32 {
                libc::signal(s, libc::SIG_DFL);
            }
            if libc::setsid() < 0 || (tty && libc::ioctl(0, libc::TIOCSCTTY as _, 0) < 0) {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        })
    }
}

/// One of our own two processes, which outlives whoever starts it.
fn start(exe: &PathBuf, what: &str) -> io::Result<std::process::Child> {
    let mut cmd = Command::new(exe);
    cmd.arg(what).current_dir("/").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    clean(&mut cmd, false).spawn()
}

// MARK: the keeper

struct Kept {
    pid: i32,
    pty: OwnedFd,
    note: String,
    picture: Vec<u8>,
    end: Option<End>,
}

struct Conn {
    sock: UnixStream,
    inbox: Inbox,
    out: VecDeque<(Vec<u8>, usize, Vec<OwnedFd>)>,
    service: bool,
    gone: bool,
}

impl Conn {
    fn tell(&mut self, t: &Told, blob: &[u8], files: Vec<OwnedFd>) {
        self.out.push_back((pack(t, blob), 0, files));
        self.flush();
    }

    fn flush(&mut self) {
        while let Some((b, sent, files)) = self.out.front_mut() {
            let raw: Vec<_> = if *sent == 0 { files.iter().map(|f| f.as_raw_fd()).collect() } else { Vec::new() };
            match send(self.sock.as_raw_fd(), &b[*sent..], &raw) {
                Ok(n) => *sent += n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                // Waits for room, see `POLLOUT`.
                Err(e) if matches!(e.raw_os_error(), Some(libc::EAGAIN | libc::ENOBUFS)) => return,
                Err(_) => return self.gone = true,
            }
            if *sent == b.len() {
                self.out.pop_front();
            }
        }
    }
}

struct Keeper {
    kept: BTreeMap<u32, Kept>,
    /// Started here and not ended yet, also the service.
    children: Vec<i32>,
    exe: PathBuf,
    planned: bool,
    /// When the service came.
    since: Instant,
    /// Without a service since; when to start one; how often that was tried.
    away: Option<Instant>,
    again: Instant,
    tries: u32,
    /// Asked by the system to go.
    leaving: Option<Instant>,
    over: bool,
}

static WAKE: AtomicI32 = AtomicI32::new(-1);
static TERM: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(s: i32) {
    if s == libc::SIGTERM {
        TERM.store(true, Relaxed);
    }
    unsafe { libc::write(WAKE.load(Relaxed), b"s".as_ptr() as _, 1) };
}

/// The socket and the lock that says it is ours.
fn open() -> io::Result<(File, UnixListener, u64)> {
    let door = path("keep.sock");
    let _ = fs::create_dir_all(door.parent().unwrap_or("/".as_ref()));
    let lock = File::create(path("keep.lock"))?;
    if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
        return Err(io::Error::new(io::ErrorKind::AddrInUse, "the keeper is already running"));
    }
    let _ = fs::remove_file(&door);
    let l = UnixListener::bind(&door)?;
    fs::set_permissions(&door, fs::Permissions::from_mode(0o600))?;
    l.set_nonblocking(true)?;
    let node = door.metadata()?.ino();
    Ok((lock, l, node))
}

pub fn run() -> io::Result<()> {
    more_files();
    let mut ours = open()?;
    let mut wake = [0; 2];
    unsafe {
        libc::pipe(wake.as_mut_ptr());
        for fd in wake {
            libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
            crate::pipe::never_block(fd);
        }
        WAKE.store(wake[1], Relaxed);
        for s in [libc::SIGCHLD, libc::SIGTERM] {
            libc::signal(s, on_signal as *const () as _);
        }
        for s in [libc::SIGHUP, libc::SIGINT, libc::SIGPIPE] {
            libc::signal(s, libc::SIG_IGN);
        }
    }
    let now = Instant::now();
    let mut k = Keeper { kept: BTreeMap::new(), children: Vec::new(), exe: std::env::current_exe()?, planned: false, since: now, away: Some(now), again: now + Duration::from_secs(10), tries: 0, leaving: None, over: false };
    let mut conns: Vec<Conn> = Vec::new();
    loop {
        let poll = |fd, events| libc::pollfd { fd, events, revents: 0 };
        let mut fds = vec![poll(wake[0], libc::POLLIN), poll(ours.1.as_raw_fd(), libc::POLLIN)];
        fds.extend(conns.iter().map(|c| poll(c.sock.as_raw_fd(), libc::POLLIN | if c.out.is_empty() { 0 } else { libc::POLLOUT })));
        let next = k.leaving.map(|t| t + Duration::from_secs(1)).or(k.away.map(|_| k.again));
        let wait = next.map_or(-1, |t| t.saturating_duration_since(Instant::now()).as_millis() as i32 + 1);
        if unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, wait) } < 0 && io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
            std::thread::sleep(Duration::from_millis(100));
        }
        let mut b = [0u8; 64];
        while unsafe { libc::read(wake[0], b.as_mut_ptr() as _, 64) } > 0 {}
        for (pid, end) in k.reap() {
            for c in conns.iter_mut().filter(|c| c.service) {
                c.tell(&Told { pid, end: Some(end), ..Default::default() }, &[], Vec::new());
            }
        }
        for c in &mut conns {
            c.flush();
            match c.inbox.read(c.sock.as_raw_fd()) {
                Ok(true) => {}
                Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted) => {}
                _ => c.gone = true,
            }
            // What came before the end still counts.
            while let Some((m, blob)) = c.inbox.next() {
                k.hear(c, &m, blob, &mut ours);
            }
        }
        while let Ok((sock, _)) = ours.1.accept() {
            if crate::service::same_user(&sock) && sock.set_nonblocking(true).is_ok() {
                buffers(sock.as_raw_fd());
                conns.push(Conn { sock, inbox: Inbox::default(), out: VecDeque::new(), service: false, gone: false });
            }
        }
        conns.retain(|c| !c.gone);
        if TERM.swap(false, Relaxed) && k.leaving.is_none() {
            k.leaving = Some(Instant::now());
        }
        if !k.go_on(conns.iter().any(|c| c.service), &mut ours) {
            return Ok(());
        }
    }
}

impl Keeper {
    /// False when it is time to end.
    fn go_on(&mut self, service: bool, ours: &mut (File, UnixListener, u64)) -> bool {
        let now = Instant::now();
        if self.over {
            return false;
        }
        if let Some(t) = self.leaving {
            // As the Mac shuts down the service ends too, and says so. If it
            // lives on, it holds the terminals itself and starts another keeper.
            return service && now < t + Duration::from_secs(1);
        }
        if service {
            self.away = None;
            return true;
        }
        if self.away.is_none() {
            if self.kept.is_empty() {
                return false;
            }
            self.away = Some(now);
            if self.planned || self.since.elapsed() > Duration::from_secs(60) {
                self.tries = 0;
            }
            // A moment for whoever ends it with the service.
            self.again = now + Duration::from_millis(if self.planned { 0 } else { 300 });
        }
        if now < self.again {
            return true;
        }
        if self.kept.is_empty() {
            return false;
        }
        self.door(ours);
        let own = std::env::current_exe().unwrap_or_default();
        for exe in [&self.exe.clone(), &own] {
            if let Ok(c) = start(exe, "serve") {
                self.children.push(c.id() as i32);
                break;
            }
        }
        // Not without end, should it be something in here that brings it down.
        self.tries += 1;
        self.again = now + Duration::from_secs(2 << self.tries.min(5));
        true
    }

    fn door(&self, ours: &mut (File, UnixListener, u64)) {
        if !path("keep.sock").metadata().is_ok_and(|m| m.ino() == ours.2) {
            if let Ok(new) = open() {
                *ours = new;
            }
        }
    }

    fn reap(&mut self) -> Vec<(i32, End)> {
        let mut ended = Vec::new();
        self.children.retain(|&pid| {
            let mut s = 0;
            match unsafe { libc::waitpid(pid, &mut s, libc::WNOHANG) } {
                0 => return true,
                n if n == pid => {
                    let s = std::process::ExitStatus::from_raw(s);
                    ended.push((pid, End { code: s.code().unwrap_or(-1), killed: s.signal().is_some() }));
                }
                _ if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted => return true,
                _ => ended.push((pid, End::default())),
            }
            false
        });
        // The rest was a service, or belongs to a session that is over.
        ended.retain(|(pid, end)| self.kept.values_mut().filter(|k| k.pid == *pid).map(|k| k.end = Some(*end)).count() > 0);
        ended
    }

    fn hear(&mut self, c: &mut Conn, m: &[u8], blob: Vec<u8>, ours: &mut (File, UnixListener, u64)) {
        let asked = match serde_json::from_slice::<Asked>(m) {
            Ok(a) => a,
            Err(e) => {
                let seq = serde_json::from_slice::<serde_json::Value>(m).ok().and_then(|v| v["seq"].as_u64()).unwrap_or(0) as u32;
                return c.tell(&Told { seq, error: Some(format!("the keeper does not know this: {e}")), ..Default::default() }, &[], Vec::new());
            }
        };
        let mut told = Told { seq: asked.seq, version: env!("CARGO_PKG_VERSION").into(), ..Default::default() };
        let (mut out, mut files) = (Vec::new(), Vec::new());
        match asked.ask {
            Ask::Hello { exe, .. } => {
                c.service = true;
                self.exe = exe;
                (self.since, self.away) = (Instant::now(), None);
                told.planned = std::mem::take(&mut self.planned);
                told.ids = self.kept.keys().copied().collect();
            }
            Ask::Take { id } => match self.kept.get_mut(&id).and_then(|k| Some((k.pty.try_clone().ok()?, k))) {
                Some((pty, k)) => {
                    (told.pid, told.note, told.end) = (k.pid, k.note.clone(), k.end);
                    // Given out once: should it be what brings the service
                    // down, that happens only once too.
                    out = std::mem::take(&mut k.picture);
                    files.push(pty);
                }
                None => told.error = Some("no such session".into()),
            },
            Ask::Spawn { id, command, cwd, env, note } => match (c.inbox.files.pop_front(), c.inbox.files.pop_front()) {
                (Some(pty), Some(tty)) => match program(id, &command, &cwd, &env, tty) {
                    Ok(pid) => {
                        told.pid = pid;
                        self.children.push(pid);
                        self.kept.insert(id, Kept { pid, pty, note, picture: Vec::new(), end: None });
                    }
                    Err(e) => told.error = Some(e),
                },
                _ => told.error = Some("no terminal came along".into()),
            },
            Ask::Adopt { id, pid } => match c.inbox.files.pop_front() {
                Some(pty) => drop(self.kept.insert(id, Kept { pid, pty, note: String::new(), picture: Vec::new(), end: None })),
                None => told.error = Some("no terminal came along".into()),
            },
            Ask::Note { id, note } => {
                if let Some(k) = self.kept.get_mut(&id) {
                    if !note.is_empty() {
                        k.note = note;
                    }
                    if !blob.is_empty() {
                        k.picture = blob;
                    }
                }
            }
            Ask::Release { id } => drop(self.kept.remove(&id)),
            Ask::Leave { exe } => (self.exe, self.planned) = (exe, true),
            Ask::Door => self.door(ours),
            Ask::Retire => {
                self.over = self.kept.is_empty();
                if !self.over {
                    told.error = Some("in use".into());
                }
            }
            Ask::End => {
                self.over = true;
                for k in self.kept.values() {
                    for g in [unsafe { libc::tcgetpgrp(k.pty.as_raw_fd()) }, if k.end.is_none() { k.pid } else { 0 }] {
                        if g > 1 {
                            unsafe { libc::kill(-g, libc::SIGHUP) };
                        }
                    }
                }
            }
        }
        c.tell(&told, &out, files);
    }
}

fn program(id: u32, command: &[String], cwd: &str, env: &BTreeMap<String, String>, tty: OwnedFd) -> Result<i32, String> {
    let name = command.first().ok_or("no command")?;
    let io = |fd: &OwnedFd| fd.try_clone().map_err(|e| e.to_string());
    let mut cmd = Command::new(name);
    cmd.args(&command[1..]).current_dir(cwd).env_clear().envs(env).env("GMUX_SESSION", id.to_string());
    cmd.stdin(io(&tty)?).stdout(io(&tty)?).stderr(io(&tty)?);
    let child = clean(&mut cmd, true).spawn().map_err(|e| format!("cannot run {name}: {e}"))?;
    Ok(child.id() as i32)
}

// MARK: the service's side

/// What waits to be sent: a later note takes the place of an earlier one, so
/// a keeper that hangs costs nothing.
struct Out {
    seq: u32,
    /// The session, if it is a note.
    note: Option<u32>,
    ask: Ask,
    blob: Vec<u8>,
    files: Vec<OwnedFd>,
}

type Answer = (Told, Vec<u8>, Vec<OwnedFd>);

pub struct Link {
    sock: UnixStream,
    pub hello: Told,
    queue: Mutex<Vec<Out>>,
    news: Condvar,
    waiting: Mutex<HashMap<u32, std::sync::mpsc::Sender<Answer>>>,
    seq: AtomicU32,
    dead: AtomicBool,
}

static LINK: Mutex<Option<Arc<Link>>> = Mutex::new(None);
static ENDS: (Mutex<BTreeMap<i32, End>>, Condvar) = (Mutex::new(BTreeMap::new()), Condvar::new());

fn thread(f: impl FnOnce() + Send + 'static) -> io::Result<()> {
    std::thread::Builder::new().stack_size(256 << 10).spawn(f).map(drop)
}

impl Link {
    fn new(sock: UnixStream) -> io::Result<Arc<Link>> {
        buffers(sock.as_raw_fd());
        let mut l = Link { sock, hello: Told::default(), queue: Mutex::default(), news: Condvar::new(), waiting: Mutex::default(), seq: AtomicU32::new(1), dead: AtomicBool::new(false) };
        // Before the threads, so that it can still be written down.
        let hello = pack(&Asked { seq: 1, ask: Ask::Hello { version: env!("CARGO_PKG_VERSION").into(), exe: std::env::current_exe()? } }, &[]);
        l.sock.set_read_timeout(Some(Duration::from_secs(10)))?;
        send(l.sock.as_raw_fd(), &hello, &[])?;
        let mut inbox = Inbox::default();
        while l.hello.version.is_empty() {
            if !inbox.read(l.sock.as_raw_fd())? {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            while let Some((m, _)) = inbox.next() {
                let t: Told = serde_json::from_slice(&m)?;
                if t.seq == 1 {
                    l.hello = t;
                } else if let Some(e) = t.end {
                    ENDS.0.guard().insert(t.pid, e);
                }
            }
        }
        l.sock.set_read_timeout(None)?;
        let l = Arc::new(l);
        let (a, b) = (l.clone(), l.clone());
        thread(move || a.write())?;
        thread(move || b.read(inbox))?;
        Ok(l)
    }

    fn write(&self) {
        loop {
            let all = {
                let mut q = self.queue.guard();
                while q.is_empty() && !self.dead.load(Relaxed) {
                    q = self.news.wait(q).unwrap_or_else(|e| e.into_inner());
                }
                std::mem::take(&mut *q)
            };
            if self.dead.load(Relaxed) {
                return;
            }
            for o in all {
                let b = pack(&Asked { seq: o.seq, ask: o.ask }, &o.blob);
                let (mut sent, files): (usize, Vec<_>) = (0, o.files.iter().map(|f| f.as_raw_fd()).collect());
                while sent < b.len() {
                    match send(self.sock.as_raw_fd(), &b[sent..], if sent == 0 { &files } else { &[] }) {
                        Ok(n) => sent += n,
                        Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                        Err(_) => return drop(self.sock.shutdown(std::net::Shutdown::Both)),
                    }
                }
            }
        }
    }

    fn read(self: Arc<Self>, mut inbox: Inbox) {
        loop {
            while let Some((m, blob)) = inbox.next() {
                let Ok(t) = serde_json::from_slice::<Told>(&m) else { continue };
                if t.seq == 0 {
                    if let Some(e) = t.end {
                        ENDS.0.guard().insert(t.pid, e);
                        ENDS.1.notify_all();
                    }
                } else if let Some(w) = self.waiting.guard().remove(&t.seq) {
                    let files = inbox.files.drain(..).collect();
                    let _ = w.send((t, blob, files));
                }
            }
            match inbox.read(self.sock.as_raw_fd()) {
                Ok(true) => {}
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                _ => break,
            }
        }
        self.dead.store(true, Relaxed);
        drop(self.queue.guard());
        self.news.notify_all();
        self.waiting.guard().clear();
        ENDS.1.notify_all();
        crate::service::keeper_gone();
    }

    fn post(&self, ask: Ask, blob: Vec<u8>, files: Vec<OwnedFd>, seq: u32) {
        let note = if let Ask::Note { id, .. } = &ask { Some(*id) } else { None };
        let mut q = self.queue.guard();
        if let Some(old) = note.and_then(|_| q.iter_mut().find(|o| o.note == note)) {
            if let (Ask::Note { note: new, .. }, Ask::Note { note: was, .. }) = (&ask, &mut old.ask) {
                if !new.is_empty() {
                    was.clone_from(new);
                }
            }
            if !blob.is_empty() {
                old.blob = blob;
            }
        } else {
            q.push(Out { seq, note, ask, blob, files });
        }
        self.news.notify_one();
    }

    fn call(&self, ask: Ask, blob: Vec<u8>, files: Vec<OwnedFd>) -> Result<Answer, String> {
        self.call_for(ask, blob, files, 20)
    }

    fn call_for(&self, ask: Ask, blob: Vec<u8>, files: Vec<OwnedFd>, secs: u64) -> Result<Answer, String> {
        let seq = self.seq.fetch_add(1, Relaxed) + 1;
        let (to, from) = std::sync::mpsc::channel();
        self.waiting.guard().insert(seq, to);
        if self.dead.load(Relaxed) {
            self.waiting.guard().remove(&seq);
        }
        self.post(ask, blob, files, seq);
        match from.recv_timeout(Duration::from_secs(secs)) {
            Ok((Told { error: Some(e), .. }, ..)) => Err(e),
            Ok(a) => Ok(a),
            Err(_) => {
                self.waiting.guard().remove(&seq);
                Err("gmux's keeper does not answer".into())
            }
        }
    }

    /// One session it holds: its number of the process, note, picture, terminal.
    pub fn take(&self, id: u32) -> Result<(Told, Vec<u8>, File), String> {
        let (t, picture, files) = self.call(Ask::Take { id }, Vec::new(), Vec::new())?;
        let pty = files.into_iter().next().ok_or("no terminal came along")?;
        if let Some(e) = t.end {
            ENDS.0.guard().insert(t.pid, e);
        }
        Ok((t, picture, pty.into()))
    }

    pub fn adopt(&self, id: u32, pid: i32, pty: &File) -> Result<(), String> {
        let pty = pty.try_clone().map_err(|e| e.to_string())?;
        self.call(Ask::Adopt { id, pid }, Vec::new(), vec![pty.into()]).map(drop)
    }

    pub fn note(&self, id: u32, note: String) {
        self.post(Ask::Note { id, note }, Vec::new(), Vec::new(), u32::MAX);
    }

    /// The last note of a service that leaves: arrives for certain.
    pub fn hand_over(&self, id: u32, note: String, picture: Vec<u8>) -> Result<(), String> {
        self.queue.guard().retain(|o| o.note != Some(id));
        self.call(Ask::Note { id, note }, picture, Vec::new()).map(drop)
    }

    pub fn leave(&self, exe: PathBuf) -> Result<(), String> {
        self.call(Ask::Leave { exe }, Vec::new(), Vec::new()).map(drop)
    }
}

/// The keeper, if one runs.
pub fn there() -> Option<Arc<Link>> {
    let mut l = LINK.guard();
    if let Some(l) = l.as_ref().filter(|l| !l.dead.load(Relaxed)) {
        return Some(l.clone());
    }
    *l = UnixStream::connect(path("keep.sock")).ok().and_then(|s| Link::new(s).ok());
    l.clone()
}

/// The keeper; started if there is none. `new` then gets to know it first.
pub fn link(new: impl Fn(&Link)) -> Result<Arc<Link>, String> {
    let mut l = LINK.guard();
    let mut old = l.take().filter(|l| !l.dead.load(Relaxed));
    let number = crate::fresh::number;
    if let Some(k) = old.take_if(|k| number(&k.hello.version) < number(env!("CARGO_PKG_VERSION"))) {
        // From before an update. One without programs can go.
        if k.call_for(Ask::Retire, Vec::new(), Vec::new(), 2).is_err() {
            old = Some(k);
        }
    }
    if let Some(k) = old {
        *l = Some(k.clone());
        return Ok(k);
    }
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let mut why = String::new();
    for n in 0..300 {
        match UnixStream::connect(path("keep.sock")).and_then(Link::new) {
            Ok(k) => {
                new(&k);
                *l = Some(k.clone());
                return Ok(k);
            }
            Err(e) => {
                why = e.to_string();
                // It took the connection and then said nothing for ten seconds,
                // which is no way for so small a thing to behave.
                if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) {
                    if let Some(p) = pid() {
                        unsafe { libc::kill(p, libc::SIGKILL) };
                    }
                }
            }
        }
        // Again after a while, in case the last one was only just ending.
        if n % 100 == 0 {
            match start(&exe, "keep") {
                // Or its number would stay taken when it ends.
                Ok(mut c) => drop(thread(move || drop(c.wait()))),
                Err(e) => why = e.to_string(),
            }
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    Err(format!("gmux's keeper does not start: {why}"))
}

/// Starts a program on a new terminal.
pub fn spawn(link: &Link, id: u32, command: &[String], cwd: &str, env: &BTreeMap<String, String>, note: String, pty: &File, tty: OwnedFd) -> Result<i32, String> {
    let own = pty.try_clone().map_err(|e| e.to_string())?;
    let ask = Ask::Spawn { id, command: command.into(), cwd: cwd.into(), env: env.clone(), note };
    Ok(link.call(ask, Vec::new(), vec![own.into(), tty])?.0.pid)
}

/// What a later service has to know. Never waits.
pub fn note(id: u32, note: String, picture: Vec<u8>) {
    if let Some(l) = LINK.guard().as_ref() {
        l.post(Ask::Note { id, note }, picture, Vec::new(), u32::MAX);
    }
}

/// The session is over.
pub fn release(id: u32) {
    if let Some(l) = LINK.guard().as_ref() {
        l.post(Ask::Release { id }, Vec::new(), Vec::new(), u32::MAX);
    }
}

pub fn door() {
    if let Some(l) = LINK.guard().as_ref() {
        l.post(Ask::Door, Vec::new(), Vec::new(), u32::MAX);
    }
}

/// Ends every program and the keeper. For whoever is not the service too.
pub fn end() -> bool {
    let Ok(sock) = UnixStream::connect(path("keep.sock")) else { return false };
    let _ = sock.set_read_timeout(Some(Duration::from_secs(1)));
    send(sock.as_raw_fd(), &pack(&Asked { seq: 2, ask: Ask::End }, &[]), &[]).is_ok() && Inbox::default().read(sock.as_raw_fd()).is_ok()
}

/// Until the program has ended, and how. Its terminal is closed already.
pub fn wait(pid: i32) -> End {
    let mut ends = ENDS.0.guard();
    let mut gone = 0;
    loop {
        if let Some(e) = ends.remove(&pid) {
            return e;
        }
        // Not a child of this keeper, or the keeper is gone: nobody knows how.
        if unsafe { libc::kill(pid, 0) } != 0 {
            gone += 1;
            if gone > 5 {
                return End::default();
            }
        }
        ends = ENDS.1.wait_timeout(ends, Duration::from_millis(100)).unwrap_or_else(|e| e.into_inner()).0;
    }
}

/// Process number and program file of a running keeper.
pub fn pid() -> Option<i32> {
    crate::client::owner(&UnixStream::connect(path("keep.sock")).ok()?)
}

pub fn open_pty(size: Size) -> io::Result<(File, OwnedFd)> {
    let (mut m, mut s) = (0, 0);
    unsafe {
        if libc::openpty(&mut m, &mut s, std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) != 0 {
            return Err(io::Error::last_os_error());
        }
        libc::fcntl(m, libc::F_SETFD, libc::FD_CLOEXEC);
        libc::fcntl(s, libc::F_SETFD, libc::FD_CLOEXEC);
        crate::service::set_size(m, size);
        let mut t: libc::termios = std::mem::zeroed();
        if libc::tcgetattr(s, &mut t) == 0 {
            t.c_iflag |= libc::IUTF8;
            libc::tcsetattr(s, libc::TCSANOW, &t);
        }
        Ok((File::from_raw_fd(m), OwnedFd::from_raw_fd(s)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};

    #[test]
    fn files_travel_with_their_message() {
        let (a, b) = UnixStream::pair().unwrap();
        let mut inbox = Inbox::default();
        let big = vec![7u8; 300_000];
        let t = std::thread::spawn(move || {
            for i in 0..4 {
                let (r, w) = UnixStream::pair().unwrap();
                (&w).write_all(&[i as u8]).unwrap();
                let m = pack(&Asked { seq: i, ask: Ask::Release { id: i } }, &big);
                let mut n = send(a.as_raw_fd(), &m, &[r.as_raw_fd()]).unwrap();
                while n < m.len() {
                    n += send(a.as_raw_fd(), &m[n..], &[]).unwrap();
                }
            }
        });
        for i in 0..4 {
            let (m, blob) = loop {
                if let Some(x) = inbox.next() { break x }
                assert!(inbox.read(b.as_raw_fd()).unwrap());
            };
            assert_eq!(serde_json::from_slice::<Asked>(&m).unwrap().seq, i);
            assert!(blob.len() == 300_000 && blob.iter().all(|x| *x == 7));
            let mut one = [0];
            UnixStream::from(inbox.files.pop_front().unwrap()).read_exact(&mut one).unwrap();
            assert_eq!(one[0], i as u8);
        }
        t.join().unwrap();
        assert!(!inbox.read(b.as_raw_fd()).unwrap());
    }
}
