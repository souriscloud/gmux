//! Ways out of the service that may be blocked by the other side: a window
//! that hangs, a program that never reads. Nothing here waits while the
//! caller holds a lock, and nothing grows without an end.

use crate::proto::{write_frame, SESSIONS};
use std::io::{self, Write};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::net::UnixStream;
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// So much may wait for a window before its program has to.
const ROOM: usize = 1 << 20;
/// A window that takes nothing for so long is given up. Only the program in it
/// waits meanwhile, and a Mac that is very busy can hold up an app for long.
const PATIENCE: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 60 });

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// The window that shows a session.
pub struct Window {
    sock: UnixStream,
    queue: Mutex<Queue>,
    moved: Condvar,
}

#[derive(Default)]
struct Queue {
    waiting: Vec<u8>,
    /// Someone is writing what was taken from here.
    busy: bool,
    gone: bool,
}

impl Window {
    pub fn new(sock: UnixStream) -> io::Result<Arc<Window>> {
        // macOS waits in spite of MSG_DONTWAIT; so nothing on this one waits.
        never_block(sock.as_raw_fd());
        // The usual 8 KB would send most output the long way round.
        let size: libc::c_int = 256 << 10;
        unsafe { libc::setsockopt(sock.as_raw_fd(), libc::SOL_SOCKET, libc::SO_SNDBUF, &size as *const _ as _, 4) };
        Ok(Arc::new(Window { sock, queue: Mutex::default(), moved: Condvar::new() }))
    }

    /// Never waits. False once the window is gone.
    pub fn send(self: &Arc<Self>, kind: u8, body: &[u8]) -> bool {
        let mut head = [kind, 0, 0, 0, 0];
        head[1..].copy_from_slice(&(body.len() as u32).to_le_bytes());
        let mut q = lock(&self.queue);
        if q.gone {
            return false;
        }
        let mut sent = 0;
        if !q.busy {
            // Straight away, if there is room: this is every key and most output.
            let part = |b: &[u8]| libc::iovec { iov_base: b.as_ptr() as _, iov_len: b.len() };
            let mut parts = [part(&head), part(body)];
            let mut m: libc::msghdr = unsafe { std::mem::zeroed() };
            (m.msg_iov, m.msg_iovlen) = (parts.as_mut_ptr(), 2);
            let n = unsafe { libc::sendmsg(self.sock.as_raw_fd(), &m, 0) };
            if n < 0 && !matches!(io::Error::last_os_error().raw_os_error(), Some(libc::EAGAIN | libc::EINTR | libc::ENOBUFS | libc::EMSGSIZE)) {
                self.give_up(&mut q);
                return false;
            }
            sent = n.max(0) as usize;
        }
        if sent < head.len() + body.len() {
            q.waiting.extend_from_slice(&head[sent.min(head.len())..]);
            q.waiting.extend_from_slice(&body[sent.saturating_sub(head.len())..]);
            if !q.busy {
                q.busy = true;
                let me = self.clone();
                if std::thread::Builder::new().stack_size(128 << 10).spawn(move || me.drain()).is_err() {
                    self.give_up(&mut q);
                    return false;
                }
            }
        }
        true
    }

    fn drain(&self) {
        let mut now = Vec::new();
        loop {
            {
                let mut q = lock(&self.queue);
                now.clear();
                std::mem::swap(&mut now, &mut q.waiting);
                if now.is_empty() || q.gone {
                    q.busy = false;
                    q.waiting = Vec::new();
                    self.moved.notify_all();
                    return;
                }
            }
            self.moved.notify_all();
            if !self.write(&now) {
                self.give_up(&mut lock(&self.queue));
            }
        }
    }

    fn write(&self, mut b: &[u8]) -> bool {
        while !b.is_empty() {
            match (&self.sock).write(b) {
                Ok(n) if n > 0 => b = &b[n..],
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    let mut p = libc::pollfd { fd: self.sock.as_raw_fd(), events: libc::POLLOUT, revents: 0 };
                    if unsafe { libc::poll(&mut p, 1, PATIENCE.as_millis() as _) } == 0 {
                        return false;
                    }
                }
                _ => return false,
            }
        }
        true
    }

    fn give_up(&self, q: &mut Queue) {
        q.gone = true;
        // Its own thread reads the end and cleans up.
        let _ = self.sock.shutdown(std::net::Shutdown::Both);
        self.moved.notify_all();
    }

    /// Waits until the window keeps up again. To be called without any lock:
    /// only the program that writes so much is held up.
    pub fn room(&self) {
        let mut q = lock(&self.queue);
        while q.waiting.len() > ROOM && !q.gone {
            q = self.moved.wait(q).unwrap_or_else(|e| e.into_inner());
        }
    }
}

/// Someone who wants to know what sessions there are. Only the latest list
/// counts, so one that is slow misses some and one that hangs costs nothing.
#[derive(Default)]
pub struct Watcher {
    next: Mutex<(Option<Arc<Vec<u8>>>, bool)>,
    news: Condvar,
}

impl Watcher {
    pub fn tell(&self, list: &Arc<Vec<u8>>) -> bool {
        let mut n = lock(&self.next);
        n.0 = Some(list.clone());
        self.news.notify_one();
        !n.1
    }

    /// The first list, unless a newer one came meanwhile.
    pub fn begin(&self, list: Vec<u8>) {
        let mut n = lock(&self.next);
        n.0.get_or_insert(Arc::new(list));
        self.news.notify_one();
    }

    pub fn end(&self) {
        lock(&self.next).1 = true;
        self.news.notify_one();
    }

    /// Writes until the end.
    pub fn run(&self, mut to: UnixStream) {
        loop {
            let list = {
                let mut n = lock(&self.next);
                loop {
                    if n.1 {
                        return;
                    }
                    if let Some(l) = n.0.take() {
                        break l;
                    }
                    n = self.news.wait(n).unwrap_or_else(|e| e.into_inner());
                }
            };
            if write_frame(&mut to, SESSIONS, &list).is_err() {
                let _ = to.shutdown(std::net::Shutdown::Both);
                return self.end();
            }
        }
    }
}

/// Reads and writes on a terminal return at once; `ready` waits.
pub fn never_block(fd: RawFd) {
    unsafe { libc::fcntl(fd, libc::F_SETFL, libc::fcntl(fd, libc::F_GETFL) | libc::O_NONBLOCK) };
}

/// Reads as if it waited, from what does not.
pub struct Patient<'a>(pub &'a UnixStream);

impl io::Read for Patient<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        loop {
            match self.0.read(buf) {
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => ready(self.0.as_raw_fd(), -1),
                r => return r,
            };
        }
    }
}

/// Something to read, or the end. -1 waits for ever.
pub fn ready(fd: RawFd, ms: i32) -> bool {
    let mut p = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
    unsafe { libc::poll(&mut p, 1, ms) != 0 }
}

/// Types into a program, at the pace it reads: a paste can be long. Stops when
/// the program ends, when `until` has passed, or when `from`, the window it
/// comes from, is closed.
pub fn put(fd: RawFd, mut b: &[u8], from: Option<RawFd>, until: Option<Instant>) -> io::Result<()> {
    while !b.is_empty() {
        let n = unsafe { libc::write(fd, b.as_ptr() as _, b.len()) };
        if n > 0 {
            b = &b[n as usize..];
            continue;
        }
        let e = io::Error::last_os_error();
        match e.raw_os_error() {
            Some(libc::EINTR) => continue,
            Some(libc::EAGAIN) => {}
            _ => return Err(e),
        }
        if until.is_some_and(|t| Instant::now() > t) {
            return Err(io::ErrorKind::TimedOut.into());
        }
        let mut p = [libc::pollfd { fd, events: libc::POLLOUT, revents: 0 }, libc::pollfd { fd: from.unwrap_or(-1), events: 0, revents: 0 }];
        unsafe { libc::poll(p.as_mut_ptr(), 2, 1000) };
        if p[1].revents & (libc::POLLHUP | libc::POLLERR | libc::POLLNVAL) != 0 {
            return Err(io::ErrorKind::BrokenPipe.into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::{read_frame, OUTPUT};

    #[test]
    fn all_arrives_in_order() {
        let (a, mut b) = UnixStream::pair().unwrap();
        let w = Window::new(a).unwrap();
        let t = std::thread::spawn(move || {
            for i in 0..3000u32 {
                let n = [0, 1, 700, 70_000][i as usize % 4];
                let mut body = i.to_le_bytes().to_vec();
                body.resize(4 + n, i as u8);
                assert!(w.send(OUTPUT, &body));
                w.room();
            }
        });
        let mut body = Vec::new();
        for i in 0..3000u32 {
            assert_eq!(read_frame(&mut b, &mut body).unwrap(), Some(OUTPUT));
            assert_eq!(body[..4], i.to_le_bytes());
            assert_eq!(body.len(), 4 + [0, 1, 700, 70_000][i as usize % 4]);
            assert!(body[4..].iter().all(|x| *x == i as u8));
        }
        t.join().unwrap();
    }

    #[test]
    fn one_that_hangs_holds_up_nobody() {
        let (a, _b) = UnixStream::pair().unwrap();
        let w = Window::new(a).unwrap();
        let t = Instant::now();
        for _ in 0..100 {
            w.send(OUTPUT, &[0; 65536]);
        }
        assert!(t.elapsed() < Duration::from_millis(300));
        while w.send(OUTPUT, b"x") {
            assert!(t.elapsed() < Duration::from_secs(8));
            std::thread::sleep(Duration::from_millis(50));
        }
        w.room();
    }

    #[test]
    fn only_the_latest_list() {
        let (a, mut b) = UnixStream::pair().unwrap();
        let w = Arc::new(Watcher::default());
        for i in 0..50u8 {
            assert!(w.tell(&Arc::new(vec![i])));
        }
        w.begin(vec![200]);
        let me = w.clone();
        let t = std::thread::spawn(move || me.run(a));
        let mut body = Vec::new();
        read_frame(&mut b, &mut body).unwrap();
        assert_eq!(body, [49]);
        w.end();
        t.join().unwrap();
        assert!(!w.tell(&Arc::new(vec![1])));
    }
}
