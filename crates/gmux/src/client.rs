//! The connector: puts this terminal in raw mode and shows a session in it.

use crate::proto::*;
use crate::service::socket_path;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicI32, Ordering::Relaxed};
use std::time::Duration;

/// Connects, starting the service if it is not running.
pub fn connect() -> io::Result<UnixStream> {
    let path = socket_path();
    if let Ok(c) = UnixStream::connect(&path) {
        return Ok(c);
    }
    let mut cmd = Command::new(std::env::current_exe()?);
    cmd.arg("serve").current_dir("/").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    unsafe {
        cmd.pre_exec(|| {
            // Out of this terminal and process group: it has to outlive both.
            libc::setsid();
            Ok(())
        });
    }
    cmd.spawn()?;
    for _ in 0..200 {
        std::thread::sleep(Duration::from_millis(10));
        if let Ok(c) = UnixStream::connect(&path) {
            return Ok(c);
        }
    }
    Err(io::Error::new(io::ErrorKind::TimedOut, "the gmux service did not start"))
}

/// macOS asks "may gmux see your documents?" in the name of the program that
/// is responsible for the one that wants to. That was whoever started the
/// service, and when the app quits or updates it is nobody, so every tool
/// would have to ask for itself. The service answers for its sessions.
pub fn stand_alone() {
    type Whose = unsafe extern "C" fn(libc::pid_t) -> libc::pid_t;
    type Disclaim = unsafe extern "C" fn(*mut libc::posix_spawnattr_t, libc::c_int) -> libc::c_int;
    extern "C" {
        static environ: *const *mut libc::c_char;
    }
    unsafe {
        // Not in the public headers, so nothing depends on them being there.
        let (a, b) = (libc::dlsym(libc::RTLD_DEFAULT, c"responsibility_get_pid_responsible_for_pid".as_ptr()), libc::dlsym(libc::RTLD_DEFAULT, c"responsibility_spawnattrs_setdisclaim".as_ptr()));
        if a.is_null() || b.is_null() || std::env::var_os("GMUX_ALONE").is_some() {
            return std::env::remove_var("GMUX_ALONE");
        }
        let (whose, disclaim) = (std::mem::transmute::<*mut libc::c_void, Whose>(a), std::mem::transmute::<*mut libc::c_void, Disclaim>(b));
        let Some(me) = std::env::current_exe().ok().and_then(|p| std::ffi::CString::new(p.into_os_string().into_encoded_bytes()).ok()) else { return };
        if whose(libc::getpid()) == libc::getpid() {
            return;
        }
        // Once is enough, whatever comes of it.
        std::env::set_var("GMUX_ALONE", "1");
        let mut attr = std::mem::zeroed();
        libc::posix_spawnattr_init(&mut attr);
        // The same process starts over.
        libc::posix_spawnattr_setflags(&mut attr, libc::POSIX_SPAWN_SETEXEC as _);
        disclaim(&mut attr, 1);
        let argv = [me.as_ptr() as *mut libc::c_char, c"serve".as_ptr() as _, std::ptr::null_mut()];
        libc::posix_spawn(std::ptr::null_mut(), me.as_ptr(), std::ptr::null(), &attr, argv.as_ptr(), environ);
        // Only if that did not work: as before, then.
        std::env::remove_var("GMUX_ALONE");
    }
}

/// Process number of the running service, whatever its version.
pub fn service_pid() -> Option<i32> {
    let c = UnixStream::connect(socket_path()).ok()?;
    let (mut pid, mut len) = (0i32, 4u32);
    let r = unsafe { libc::getsockopt(c.as_raw_fd(), libc::SOL_LOCAL, libc::LOCAL_PEERPID, &mut pid as *mut _ as _, &mut len) };
    (r == 0 && pid > 0).then_some(pid)
}

/// Sessions and how they are arranged.
pub fn world() -> io::Result<World> {
    let mut c = connect()?;
    write_frame(&mut c, REQUEST, &serde_json::to_vec(&Request::Watch)?)?;
    let mut body = Vec::new();
    match read_frame(&mut c, &mut body)? {
        Some(SESSIONS) => Ok(serde_json::from_slice(&body)?),
        _ => Err(io::Error::other("the gmux service did not answer")),
    }
}

/// Ends the service. Its sessions are opened again when it next starts.
pub fn stop() -> io::Result<()> {
    let Some(pid) = service_pid() else { return Ok(()) };
    unsafe { libc::kill(pid, libc::SIGTERM) };
    for _ in 0..200 {
        if unsafe { libc::kill(pid, 0) } != 0 {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    // It hangs. What was open is on disk all the time.
    if service_pid() == Some(pid) {
        unsafe { libc::kill(pid, libc::SIGKILL) };
    }
    Ok(())
}

pub fn ask(req: &Request) -> io::Result<Reply> {
    ask_for(req, None)
}

/// With a limit on how long to wait for the answer.
pub fn ask_for(req: &Request, most: Option<Duration>) -> io::Result<Reply> {
    let mut c = connect()?;
    c.set_read_timeout(most)?;
    write_frame(&mut c, REQUEST, &serde_json::to_vec(req)?)?;
    let mut body = Vec::new();
    match read_frame(&mut c, &mut body)? {
        Some(REPLY) => {}
        _ => return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "the gmux service closed the connection")),
    }
    let r: Reply = serde_json::from_slice(&body)?;
    match r.error {
        Some(e) => Err(io::Error::other(e)),
        None => Ok(r),
    }
}

pub fn size() -> Size {
    let mut ws: libc::winsize = unsafe { std::mem::zeroed() };
    unsafe { libc::ioctl(1, libc::TIOCGWINSZ, &mut ws) };
    let or = |v, d| if v == 0 { d } else { v };
    Size { cols: or(ws.ws_col, 80), rows: or(ws.ws_row, 24), width: ws.ws_xpixel, height: ws.ws_ypixel }
}

struct Raw(libc::termios);

impl Raw {
    fn enter() -> Option<Raw> {
        unsafe {
            let mut t: libc::termios = std::mem::zeroed();
            if libc::tcgetattr(0, &mut t) != 0 {
                return None;
            }
            let old = Raw(t);
            libc::cfmakeraw(&mut t);
            libc::tcsetattr(0, libc::TCSANOW, &t);
            Some(old)
        }
    }
}

impl Drop for Raw {
    fn drop(&mut self) {
        unsafe { libc::tcsetattr(0, libc::TCSANOW, &self.0) };
    }
}

static WAKE: AtomicI32 = AtomicI32::new(-1);

extern "C" fn on_winch(_: i32) {
    unsafe { libc::write(WAKE.load(Relaxed), b"w".as_ptr() as _, 1) };
}

pub fn attach(session: String) -> io::Result<i32> {
    let mut sock = connect()?;
    let mut pipe = [0; 2];
    unsafe {
        libc::pipe(pipe.as_mut_ptr());
        libc::fcntl(pipe[1], libc::F_SETFL, libc::O_NONBLOCK);
        WAKE.store(pipe[1], Relaxed);
        libc::signal(libc::SIGWINCH, on_winch as *const () as _);
    }
    let mut announce = std::env::var_os("GMUX_ATTACH").is_some();
    let raw = Raw::enter();
    write_frame(&mut sock, REQUEST, &serde_json::to_vec(&Request::Attach { session, size: size() })?)?;

    let mut out = io::stdout().lock();
    let mut buf = vec![0u8; 64 << 10];
    let mut body = Vec::new();
    let poll = |fd| libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
    let mut fds = [poll(sock.as_raw_fd()), poll(0), poll(pipe[0])];
    crate::pipe::never_block(sock.as_raw_fd());
    let mut waiting: Vec<u8> = Vec::new();
    let result = loop {
        while !waiting.is_empty() {
            match sock.write(&waiting) {
                Ok(n) => drop(waiting.drain(..n)),
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(e) => return Err(e),
            }
        }
        fds[0].events = libc::POLLIN | if waiting.is_empty() { 0 } else { libc::POLLOUT };
        fds[1].fd = if waiting.is_empty() { 0 } else { -1 };
        if unsafe { libc::poll(fds.as_mut_ptr(), 3, -1) } < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(io::Error::last_os_error());
        }
        if fds[2].revents != 0 {
            unsafe { libc::read(pipe[0], buf.as_mut_ptr() as _, 64) };
            write_frame(&mut waiting, RESIZE, &serde_json::to_vec(&size())?)?;
        }
        if fds[1].revents != 0 {
            match io::stdin().lock().read(&mut buf) {
                Ok(0) | Err(_) => break Ok(0),
                Ok(n) => write_frame(&mut waiting, INPUT, &buf[..n])?,
            }
        }
        if fds[0].revents & !libc::POLLOUT != 0 {
            match read_frame(&mut crate::pipe::Patient(&sock), &mut body)? {
                Some(OUTPUT) => {
                    if announce {
                        // Ghostty starts everything through `login`, which says something first.
                        out.write_all(b"\x1b[H\x1b[2J\x1b[3J")?;
                    }
                    out.write_all(&body)?;
                    if std::mem::take(&mut announce) {
                        // Tells the app that the picture is complete.
                        out.write_all(b"\x1b]2;gmux:ready\x1b\\")?;
                    }
                    out.flush()?;
                }
                Some(EXIT) => break Ok(i32::from_le_bytes(body[..4].try_into().unwrap())),
                Some(TAKEN) => break Err("this session was opened in another window".to_string()),
                Some(REPLY) => {
                    let r: Reply = serde_json::from_slice(&body)?;
                    break Err(r.error.unwrap_or_default());
                }
                Some(_) => {}
                None => break Err("the gmux service stopped".into()),
            }
        }
    };
    drop(raw);
    result.map_err(io::Error::other)
}
