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
    Err(io::Error::new(io::ErrorKind::TimedOut, "the gmux service did not stop"))
}

pub fn ask(req: &Request) -> io::Result<Reply> {
    let mut c = connect()?;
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
    let result = loop {
        if unsafe { libc::poll(fds.as_mut_ptr(), 3, -1) } < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            return Err(io::Error::last_os_error());
        }
        if fds[2].revents != 0 {
            unsafe { libc::read(pipe[0], buf.as_mut_ptr() as _, 64) };
            write_frame(&mut sock, RESIZE, &serde_json::to_vec(&size())?)?;
        }
        if fds[1].revents != 0 {
            match io::stdin().lock().read(&mut buf) {
                Ok(0) | Err(_) => break Ok(0),
                Ok(n) => write_frame(&mut sock, INPUT, &buf[..n])?,
            }
        }
        if fds[0].revents != 0 {
            match read_frame(&mut sock, &mut body)? {
                Some(OUTPUT) => {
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
