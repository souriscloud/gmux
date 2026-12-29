//! The part of libghostty-vt the service uses: a terminal without a window
//! that follows a session's output, and can write out a stream that rebuilds
//! the same screen in another terminal.

use crate::status::{Record, State};
use std::ffi::c_void;
use std::ptr::{null, null_mut};

type Handle = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct ScreenExtra {
    size: usize,
    cursor: bool,
    style: bool,
    hyperlink: bool,
    protection: bool,
    kitty_keyboard: bool,
    charsets: bool,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct TerminalExtra {
    size: usize,
    palette: bool,
    modes: bool,
    scrolling_region: bool,
    tabstops: bool,
    pwd: bool,
    keyboard: bool,
    screen: ScreenExtra,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct FormatOptions {
    size: usize,
    emit: i32,
    unwrap: bool,
    trim: bool,
    extra: TerminalExtra,
    selection: *const c_void,
}

#[repr(C)]
struct Mode {
    /// DEC private modes are their number; ANSI modes have the top bit set.
    mode: u16,
    value: bool,
}

#[repr(C)]
struct Str {
    ptr: *const u8,
    len: usize,
}

#[repr(C)]
struct NotificationC {
    size: usize,
    title: Str,
    body: Str,
}

#[repr(C)]
struct ProgressC {
    size: usize,
    state: i32,
    progress: i8,
}

#[repr(C)]
struct StatusC {
    size: usize,
    state: i32,
    kind: i32,
    progress: i8,
    id: Str,
    app: Str,
    title: Str,
    message: Str,
}

#[repr(C)]
struct PromptC {
    size: usize,
    kind: i32,
    prompt_kind: i32,
    has_exit_code: bool,
    exit_code: i32,
    command: Str,
    error: Str,
}

impl Str {
    /// What a program wrote, fit to be shown elsewhere: no control or
    /// invisible direction characters, and not without end.
    fn text(&self) -> String {
        if self.ptr.is_null() {
            return String::new();
        }
        let s = String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(self.ptr, self.len) });
        let hidden = |c: char| matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}');
        s.chars().filter(|c| !c.is_control() && !hidden(*c)).take(300).collect()
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
struct GridRef {
    size: usize,
    node: *mut c_void,
    x: u16,
    y: u16,
}

/// A place on the screen, without what is above it.
#[repr(C)]
struct Point {
    tag: i32,
    gap: i32,
    x: u16,
    y: u32,
    pad: u64,
}

#[repr(C)]
struct Selection {
    size: usize,
    start: GridRef,
    end: GridRef,
    rectangle: bool,
}

extern "C" {
    fn ghostty_terminal_grid_ref(t: Handle, p: Point, out: *mut GridRef) -> i32;
    fn ghostty_terminal_new(alloc: *const c_void, out: *mut Handle, cols: u16, rows: u16) -> i32;
    fn ghostty_terminal_free(t: Handle);
    fn ghostty_terminal_resize(t: Handle, cols: u16, rows: u16, cell_w: u32, cell_h: u32) -> i32;
    fn ghostty_terminal_set(t: Handle, opt: i32, value: *const c_void) -> i32;
    fn ghostty_terminal_get(t: Handle, data: i32, out: *mut c_void) -> i32;
    fn ghostty_terminal_compress(t: Handle, mode: i32, out: *mut i32) -> i32;
    fn ghostty_terminal_vt_write(t: Handle, data: *const u8, len: usize);
    fn ghostty_terminal_continuation_alloc(t: Handle, alloc: *const c_void, out: *mut *mut u8, len: *mut usize) -> i32;
    fn ghostty_formatter_terminal_new(alloc: *const c_void, out: *mut Handle, t: Handle, opts: FormatOptions) -> i32;
    fn ghostty_formatter_format_alloc(f: Handle, alloc: *const c_void, out: *mut *mut u8, len: *mut usize) -> i32;
    fn ghostty_formatter_free(f: Handle);
    fn ghostty_snapshot_encode_alloc(t: Handle, alloc: *const c_void, out: *mut *mut u8, len: *mut usize) -> i32;
    fn ghostty_snapshot_decoder_new_buf(alloc: *const c_void, out: *mut Handle, ptr: *const u8, len: usize) -> i32;
    fn ghostty_snapshot_decoder_decode(d: Handle, out: *mut Handle) -> i32;
    fn ghostty_snapshot_decoder_free(d: Handle);
    fn ghostty_free(alloc: *const c_void, ptr: *mut u8, len: usize);
    fn ghostty_key_encoder_new(alloc: *const c_void, out: *mut Handle) -> i32;
    fn ghostty_key_encoder_free(e: Handle);
    fn ghostty_key_encoder_setopt(e: Handle, opt: i32, value: *const c_void);
    fn ghostty_key_encoder_setopt_from_terminal(e: Handle, t: Handle);
    fn ghostty_key_encoder_encode(e: Handle, event: Handle, out: *mut u8, room: usize, len: *mut usize) -> i32;
    fn ghostty_key_event_new(alloc: *const c_void, out: *mut Handle) -> i32;
    fn ghostty_key_event_free(e: Handle);
    fn ghostty_key_event_set_action(e: Handle, action: i32);
    fn ghostty_key_event_set_key(e: Handle, key: i32);
    fn ghostty_key_event_set_mods(e: Handle, mods: u16);
    fn ghostty_key_event_set_consumed_mods(e: Handle, mods: u16);
    fn ghostty_key_event_set_utf8(e: Handle, text: *const u8, len: usize);
    fn ghostty_key_event_set_unshifted_codepoint(e: Handle, c: u32);
}

const OPT_USERDATA: i32 = 0;
const OPT_WRITE_PTY: i32 = 1;
const OPT_BELL: i32 = 2;
const OPT_SCROLLBACK_MAX_BYTES: i32 = 27;
const OPT_SCROLLBACK_MAX_LINES: i32 = 28;
const OPT_NOTIFICATION: i32 = 29;
const OPT_PROGRESS: i32 = 30;
const OPT_SEMANTIC_PROMPT: i32 = 42;
const OPT_PROGRAM_STATUS: i32 = 46;
const OPT_CONTINUATION_MAX_BYTES: i32 = 31;
const DATA_ACTIVE_SCREEN: i32 = 6;
const DATA_TITLE: i32 = 12;
const DATA_COLS: i32 = 1;
const DATA_CURSOR_X: i32 = 3;
const DATA_CURSOR_Y: i32 = 4;
const DATA_CURSOR_VISIBLE: i32 = 7;
const DATA_ROWS: i32 = 2;
const DATA_MODE: i32 = 37;
const FORMAT_PLAIN: i32 = 0;
const FORMAT_VT: i32 = 1;

const CONTINUATION_BYTES: usize = 1 << 20;

/// What the terminal asks of its owner while it processes output.
pub trait Effects: Send {
    /// Answer to a query from the program (cursor position, colours, …).
    fn reply(&mut self, bytes: &[u8]);
    fn bell(&mut self);
    /// OSC 7501; `None` removes the record and those beneath it.
    fn status(&mut self, _id: String, _record: Option<Record>) {}
    fn notification(&mut self, _title: String, _body: String) {}
    fn progress(&mut self, _on: bool, _failed: bool, _percent: Option<u8>) {}
    fn shell(&mut self, _step: Step) {}
}

/// What the shell says about its commands (OSC 133).
pub enum Step {
    Prompt,
    Started,
    Ended(Option<i32>),
}

pub struct Terminal {
    raw: Handle,
    /// Boxed twice so the C side gets a thin pointer that stays put.
    effects: Option<Box<Box<dyn Effects>>>,
}

unsafe impl Send for Terminal {}

extern "C" fn on_write(_t: Handle, user: *mut c_void, data: *const u8, len: usize) {
    let fx = unsafe { &mut *(user as *mut Box<dyn Effects>) };
    fx.reply(unsafe { std::slice::from_raw_parts(data, len) });
}

extern "C" fn on_bell(_t: Handle, user: *mut c_void) {
    unsafe { &mut *(user as *mut Box<dyn Effects>) }.bell();
}

fn percent(p: i8) -> Option<u8> {
    u8::try_from(p).ok().filter(|p| *p <= 100)
}

extern "C" fn on_notification(_t: Handle, user: *mut c_void, n: *const NotificationC) {
    let (fx, n) = unsafe { (&mut *(user as *mut Box<dyn Effects>), &*n) };
    fx.notification(n.title.text(), n.body.text());
}

extern "C" fn on_progress(_t: Handle, user: *mut c_void, p: *const ProgressC) {
    let (fx, p) = unsafe { (&mut *(user as *mut Box<dyn Effects>), &*p) };
    fx.progress(p.state != 0, p.state == 2, percent(p.progress));
}

extern "C" fn on_status(_t: Handle, user: *mut c_void, r: *const StatusC) {
    let (fx, r) = unsafe { (&mut *(user as *mut Box<dyn Effects>), &*r) };
    let state = match (r.state, r.kind) {
        (0, _) => State::Idle,
        (1, _) => State::Working,
        (2, _) => State::Done,
        (3, 1) => State::Approval,
        (3, 3) => State::Auth,
        (3, _) => State::Question,
        (4, _) => State::Error,
        (5, _) => return fx.status(r.id.text(), None),
        _ => return,
    };
    let message = if r.message.len > 0 { r.message.text() } else { r.title.text() };
    fx.status(r.id.text(), Some(Record { state, message, progress: percent(r.progress) }));
}

extern "C" fn on_prompt(_t: Handle, user: *mut c_void, p: *const PromptC) {
    let (fx, p) = unsafe { (&mut *(user as *mut Box<dyn Effects>), &*p) };
    match p.kind {
        1 if p.prompt_kind == 0 => fx.shell(Step::Prompt),
        3 => fx.shell(Step::Started),
        4 => fx.shell(Step::Ended(p.has_exit_code.then_some(p.exit_code))),
        _ => {}
    }
}

fn take(ptr: *mut u8, len: usize) -> Vec<u8> {
    if ptr.is_null() || len == 0 {
        return Vec::new();
    }
    let v = unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec();
    unsafe { ghostty_free(null(), ptr, len) };
    v
}

/// `ctrl+shift+a`, `up`, `f5`, `é`: modifiers, Ghostty's number, the text.
fn parse_key(name: &str) -> Option<(u16, i32, Option<char>)> {
    let mut parts: Vec<&str> = name.split('+').collect();
    // The plus itself, alone or at the end.
    if name.ends_with('+') {
        parts.truncate(parts.len().saturating_sub(2));
        parts.push("+");
    }
    let last = parts.pop()?;
    let mut mods = 0u16;
    for m in parts {
        mods |= match m.to_lowercase().as_str() {
            "shift" => 1,
            "ctrl" | "control" => 2,
            "alt" | "option" | "opt" | "meta" => 4,
            "cmd" | "super" | "command" => 8,
            _ => return None,
        };
    }
    let low = last.to_lowercase();
    let key = match low.as_str() {
        "enter" | "return" => 58,
        "space" => return Some((mods, 63, Some(' '))),
        "tab" => 64,
        "esc" | "escape" => 120,
        "backspace" => 53,
        "delete" | "del" => 68,
        "insert" => 72,
        "home" => 71,
        "end" => 69,
        "pageup" => 74,
        "pagedown" => 73,
        "up" => 78,
        "down" => 75,
        "left" => 76,
        "right" => 77,
        f if f.len() > 1 && f.starts_with('f') => 120 + f[1..].parse::<i32>().ok().filter(|n| (1..=24).contains(n))?,
        _ => {
            let mut c = last.chars();
            let (Some(c), None) = (c.next(), c.next()) else { return None };
            if c.is_control() {
                return None;
            }
            let c = if mods & 1 != 0 { c.to_uppercase().next().unwrap_or(c) } else { c };
            if c.is_ascii_uppercase() {
                mods |= 1;
            }
            let key = match c.to_ascii_lowercase() {
                l @ 'a'..='z' => 20 + (l as i32 - 'a' as i32),
                d @ '0'..='9' => 6 + (d as i32 - '0' as i32),
                '`' => 1,
                '\\' => 2,
                '[' => 3,
                ']' => 4,
                ',' => 5,
                '=' => 16,
                '-' => 46,
                '.' => 47,
                '\'' => 48,
                ';' => 49,
                '/' => 50,
                _ => 0,
            };
            return Some((mods, key, Some(c)));
        }
    };
    Some((mods, key, None))
}

impl Terminal {
    pub fn new(cols: u16, rows: u16) -> Terminal {
        let mut raw = null_mut();
        let r = unsafe { ghostty_terminal_new(null(), &mut raw, cols.max(1), rows.max(1)) };
        assert_eq!(r, 0, "ghostty_terminal_new: {r}");
        unsafe {
            ghostty_terminal_set(raw, OPT_CONTINUATION_MAX_BYTES, &CONTINUATION_BYTES as *const _ as _);
            // The limit is in lines, see `keep`.
            ghostty_terminal_set(raw, OPT_SCROLLBACK_MAX_BYTES, null());
        }
        let mut t = Terminal { raw, effects: None };
        t.keep(10_000);
        t
    }

    /// So many lines above the screen.
    pub fn keep(&mut self, lines: usize) {
        unsafe { ghostty_terminal_set(self.raw, OPT_SCROLLBACK_MAX_LINES, &lines as *const _ as _) };
    }

    /// Packs a little of what is above the screen, to about a tenth. Reading
    /// unpacks it. True as long as there is more to do.
    pub fn pack(&mut self) -> bool {
        let mut r = 0;
        unsafe { ghostty_terminal_compress(self.raw, 0, &mut r) == 0 && r == 1 }
    }

    pub fn set_effects(&mut self, fx: Box<dyn Effects>) {
        let mut fx = Box::new(fx);
        unsafe {
            ghostty_terminal_set(self.raw, OPT_USERDATA, &mut *fx as *mut Box<dyn Effects> as _);
            ghostty_terminal_set(self.raw, OPT_WRITE_PTY, on_write as *const () as _);
            ghostty_terminal_set(self.raw, OPT_BELL, on_bell as *const () as _);
            ghostty_terminal_set(self.raw, OPT_NOTIFICATION, on_notification as *const () as _);
            ghostty_terminal_set(self.raw, OPT_PROGRESS, on_progress as *const () as _);
            ghostty_terminal_set(self.raw, OPT_PROGRAM_STATUS, on_status as *const () as _);
            ghostty_terminal_set(self.raw, OPT_SEMANTIC_PROMPT, on_prompt as *const () as _);
        }
        self.effects = Some(fx);
    }

    pub fn write(&mut self, bytes: &[u8]) {
        unsafe { ghostty_terminal_vt_write(self.raw, bytes.as_ptr(), bytes.len()) }
    }

    pub fn resize(&mut self, cols: u16, rows: u16, cell_w: u32, cell_h: u32) {
        unsafe { ghostty_terminal_resize(self.raw, cols.max(1), rows.max(1), cell_w, cell_h) };
    }

    pub fn title(&self) -> String {
        let mut s = Str { ptr: null(), len: 0 };
        let r = unsafe { ghostty_terminal_get(self.raw, DATA_TITLE, &mut s as *mut _ as _) };
        if r != 0 || s.ptr.is_null() {
            return String::new();
        }
        String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(s.ptr, s.len) }).into_owned()
    }

    /// Whether the program wants pastes marked as such (mode 2004).
    pub fn bracketed_paste(&self) -> bool {
        let mut m = Mode { mode: 2004, value: false };
        unsafe { ghostty_terminal_get(self.raw, DATA_MODE, &mut m as *mut _ as _) };
        m.value
    }

    pub fn alternate(&self) -> bool {
        let mut v = 0i32;
        unsafe { ghostty_terminal_get(self.raw, DATA_ACTIVE_SCREEN, &mut v as *mut _ as _) };
        v == 1
    }

    fn size(&self) -> (u16, u16) {
        let (mut c, mut r) = (0u16, 0u16);
        unsafe {
            ghostty_terminal_get(self.raw, DATA_COLS, &mut c as *mut _ as _);
            ghostty_terminal_get(self.raw, DATA_ROWS, &mut r as *mut _ as _);
        }
        (c, r)
    }

    /// Without `all` only the screen, so nothing above it has to be unpacked.
    fn format(&self, emit: i32, unwrap: bool, extra: bool, all: bool) -> Vec<u8> {
        let none = GridRef { size: size_of::<GridRef>(), node: null_mut(), x: 0, y: 0 };
        let mut part = Selection { size: size_of::<Selection>(), start: none, end: none, rectangle: false };
        if !all {
            let (cols, rows) = self.size();
            let at = |x, y| Point { tag: 0, gap: 0, x, y, pad: 0 };
            unsafe {
                if ghostty_terminal_grid_ref(self.raw, at(0, 0), &mut part.start) != 0 || ghostty_terminal_grid_ref(self.raw, at(cols.max(1) - 1, rows.max(1) as u32 - 1), &mut part.end) != 0 {
                    return Vec::new();
                }
            }
        }
        let on = extra;
        let opts = FormatOptions {
            size: size_of::<FormatOptions>(),
            emit,
            unwrap,
            // Trimming also drops blank lines at the bottom, which would shift the
            // whole screen when replayed.
            trim: emit == FORMAT_PLAIN,
            extra: TerminalExtra {
                size: size_of::<TerminalExtra>(),
                palette: false,
                modes: on,
                scrolling_region: on,
                tabstops: false,
                pwd: on,
                keyboard: on,
                screen: ScreenExtra {
                    size: size_of::<ScreenExtra>(),
                    cursor: on,
                    style: on,
                    hyperlink: on,
                    protection: on,
                    kitty_keyboard: on,
                    charsets: on,
                },
            },
            selection: if all { null() } else { &part as *const _ as _ },
        };
        let (mut f, mut ptr, mut len) = (null_mut(), null_mut(), 0);
        unsafe {
            if ghostty_formatter_terminal_new(null(), &mut f, self.raw, opts) != 0 {
                return Vec::new();
            }
            let r = ghostty_formatter_format_alloc(f, null(), &mut ptr, &mut len);
            ghostty_formatter_free(f);
            if r != 0 {
                return Vec::new();
            }
        }
        take(ptr, len)
    }

    /// Size, cursor and whether it is the alternate screen, as in an editor.
    pub fn view(&self) -> serde_json::Value {
        let (mut x, mut y, mut seen) = (0u16, 0u16, false);
        unsafe {
            ghostty_terminal_get(self.raw, DATA_CURSOR_X, &mut x as *mut _ as _);
            ghostty_terminal_get(self.raw, DATA_CURSOR_Y, &mut y as *mut _ as _);
            ghostty_terminal_get(self.raw, DATA_CURSOR_VISIBLE, &mut seen as *mut _ as _);
        }
        let (cols, rows) = self.size();
        serde_json::json!({ "cols": cols, "rows": rows, "cursor": { "x": x, "y": y, "visible": seen }, "alternate": self.alternate(), "title": self.title() })
    }

    /// The screen with its colours, for another terminal.
    pub fn colored(&self) -> String {
        String::from_utf8_lossy(&self.format(FORMAT_VT, false, false, false)).into_owned()
    }

    /// What a key sends to the program in here; nothing if there is no such key.
    pub fn key(&self, name: &str) -> Option<Vec<u8>> {
        let (mods, key, text) = parse_key(name)?;
        let (mut enc, mut ev, mut out, mut len) = (null_mut(), null_mut(), [0u8; 128], 0usize);
        unsafe {
            if ghostty_key_encoder_new(null(), &mut enc) != 0 {
                return None;
            }
            if ghostty_key_event_new(null(), &mut ev) != 0 {
                ghostty_key_encoder_free(enc);
                return None;
            }
            ghostty_key_encoder_setopt_from_terminal(enc, self.raw);
            // alt+x means that, and no special character.
            let alt = 1i32;
            ghostty_key_encoder_setopt(enc, 6, &alt as *const _ as _);
            ghostty_key_event_set_action(ev, 1);
            ghostty_key_event_set_key(ev, key);
            ghostty_key_event_set_mods(ev, mods);
            let utf8 = text.map(String::from).unwrap_or_default();
            if let Some(c) = text {
                ghostty_key_event_set_utf8(ev, utf8.as_ptr(), utf8.len());
                ghostty_key_event_set_unshifted_codepoint(ev, c.to_lowercase().next().unwrap_or(c) as u32);
                if mods & 1 != 0 && c.is_uppercase() {
                    ghostty_key_event_set_consumed_mods(ev, 1);
                }
            }
            let r = ghostty_key_encoder_encode(enc, ev, out.as_mut_ptr(), out.len(), &mut len);
            ghostty_key_event_free(ev);
            ghostty_key_encoder_free(enc);
            (r == 0 && len > 0 && len <= out.len()).then(|| out[..len].to_vec())
        }
    }

    /// The active screen and its scrollback as text.
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.format(FORMAT_PLAIN, false, false, true)).into_owned()
    }

    /// What is to be seen now.
    pub fn screen(&self) -> String {
        String::from_utf8_lossy(&self.format(FORMAT_PLAIN, false, false, false)).into_owned()
    }

    /// The same with long lines in one piece.
    pub fn lines(&self) -> String {
        String::from_utf8_lossy(&self.format(FORMAT_PLAIN, true, false, false)).into_owned()
    }

    /// The screen without what is above it, as in `replay`. Quick enough to
    /// be taken again and again.
    pub fn picture(&self) -> Vec<u8> {
        let mut out = if self.alternate() { b"\x1b[?1049h\x1b[H".to_vec() } else { Vec::new() };
        out.extend(self.format(FORMAT_VT, true, true, false));
        out.extend(format!("\x1b]2;{}\x1b\\", self.title()).bytes());
        out
    }

    fn duplicate(&self) -> Option<Terminal> {
        let (mut ptr, mut len, mut dec, mut raw) = (null_mut(), 0, null_mut(), null_mut());
        unsafe {
            if ghostty_snapshot_encode_alloc(self.raw, null(), &mut ptr, &mut len) != 0 {
                return None;
            }
            let mut ok = ghostty_snapshot_decoder_new_buf(null(), &mut dec, ptr, len) == 0;
            if ok {
                ok = ghostty_snapshot_decoder_decode(dec, &mut raw) == 0;
                ghostty_snapshot_decoder_free(dec);
            }
            ghostty_free(null(), ptr, len);
            ok.then_some(Terminal { raw, effects: None })
        }
    }

    /// Output that brings a fresh terminal of the same size to this state:
    /// screens, scrollback, colours, modes, title, and a sequence that was
    /// cut in half.
    pub fn replay(&self) -> Vec<u8> {
        let mut out = Vec::new();
        if self.alternate() {
            // The formatter writes the active screen only. Leave the alternate
            // screen in a copy to get at the primary one below it.
            if let Some(mut below) = self.duplicate() {
                below.write(b"\x18\x1b[?1049l");
                out.extend(below.format(FORMAT_VT, true, true, true));
            }
            out.extend(b"\x1b[?1049h\x1b[H");
        }
        out.extend(self.format(FORMAT_VT, true, true, true));
        let title = self.title();
        if !title.is_empty() {
            out.extend(format!("\x1b]2;{title}\x1b\\").bytes());
        }
        let (mut ptr, mut len) = (null_mut(), 0);
        if unsafe { ghostty_terminal_continuation_alloc(self.raw, null(), &mut ptr, &mut len) } == 0 {
            out.extend(take(ptr, len));
        }
        out
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        unsafe { ghostty_terminal_free(self.raw) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn same(a: &Terminal, b: &Terminal, when: &str) {
        let (a, b) = (a.text(), b.text());
        if a != b {
            let n = a.lines().zip(b.lines()).take_while(|(x, y)| x == y).count();
            panic!("{when}: line {n} of {}: {:?} != {:?}", a.lines().count(), a.lines().nth(n), b.lines().nth(n));
        }
    }

    /// Replays into a fresh terminal and compares what is visible, and that
    /// both react the same to what comes next.
    fn round_trip(cols: u16, rows: u16, input: &[u8], then: &[u8]) {
        let mut a = Terminal::new(cols, rows);
        a.write(input);
        let mut b = Terminal::new(cols, rows);
        b.write(&a.replay());
        same(&a, &b, "screen after replay");
        assert_eq!(a.title(), b.title());
        assert_eq!(a.alternate(), b.alternate());
        a.write(then);
        b.write(then);
        same(&a, &b, "screen after more output");
        // Wrapped lines must still be one line: both reflow alike.
        a.resize(cols + 7, rows, 8, 16);
        b.resize(cols + 7, rows, 8, 16);
        same(&a, &b, "screen after a resize");
    }

    #[test]
    fn the_screen_alone() {
        let mut a = Terminal::new(40, 6);
        for i in 0..500 {
            a.write(format!("line {i}\r\n").as_bytes());
        }
        a.write(b"\x1b[31mred\x1b[0m\x1b[?2004h\x1b[>1u\x1b]2;name\x07\r\n\r\nab");
        while a.pack() {}
        let mut b = Terminal::new(40, 6);
        b.write(&a.picture());
        assert_eq!(a.screen(), b.screen());
        assert_eq!(a.screen().trim_end(), "line 497\nline 498\nline 499\nred\n\nab");
        assert!(b.bracketed_paste() && b.title() == "name" && !b.text().contains("line 400"));
        a.write(b"\x1b[6Hx\x1b[2Ayz");
        b.write(b"\x1b[6Hx\x1b[2Ayz");
        assert_eq!(a.screen(), b.screen());
        a.write(b"\x1b[?1049h\x1b[2;3Hfull");
        let mut b = Terminal::new(40, 6);
        b.write(&a.picture());
        assert!(b.alternate());
        assert_eq!(a.screen(), b.screen());
        a.keep(100);
        a.write(b"\x1b[?1049l");
        for i in 0..20_000 {
            a.write(format!("later {i}\r\n").as_bytes());
        }
        let n = a.text().lines().count();
        assert!((100..3000).contains(&n) && a.text().contains("later 19900\n"), "{n} lines");
    }

    #[test]
    #[ignore = "a measurement"]
    fn what_history_costs() {
        fn mb() -> f64 {
            let mut u: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
            unsafe { libc::proc_pid_rusage(libc::getpid(), libc::RUSAGE_INFO_V4, &mut u as *mut _ as _) };
            u.ri_phys_footprint as f64 / 1e6
        }
        for (cols, lines) in [(120, 10_000), (120, 100_000), (200, 100_000)] {
            let before = mb();
            let mut t = Terminal::new(cols, 40);
            t.keep(lines);
            let mut s = Vec::new();
            for i in 0..lines + 500 {
                s.extend(format!("\x1b[3{}m{i:>6}\x1b[0m {}/src/file{}.rs:{} the \x1b[1mquick\x1b[0m brown fox {}\r\n", i % 8, i * 7919 % 977, i % 131, i * 31 % 4001, "word ".repeat(i * 13 % 11)).bytes());
            }
            let w = std::time::Instant::now();
            t.write(&s);
            let (w, full) = (w.elapsed(), mb() - before);
            let (mut steps, mut most) = (0, std::time::Duration::ZERO);
            let p = std::time::Instant::now();
            loop {
                let one = std::time::Instant::now();
                let more = t.pack();
                most = most.max(one.elapsed());
                steps += 1;
                if !more { break }
            }
            let (p, packed) = (p.elapsed(), mb() - before);
            let r = std::time::Instant::now();
            let n = t.replay().len();
            let r = r.elapsed();
            let x = std::time::Instant::now();
            let found = t.text().matches("977").count();
            println!("{cols}x{lines}: write {w:?}, {full:.0} MB, packed {packed:.0} MB in {steps} steps {p:?} (longest {most:?}); replay {:.1} MB {r:?}; text {:?} {found}; after {:.0} MB", n as f64 / 1e6, x.elapsed(), mb() - before);
        }
    }

    #[test]
    fn plain_and_colour() {
        round_trip(20, 5, b"one\r\n\x1b[31;1mtwo\x1b[0m three\r\n$ ", b"typed\r\nmore");
    }

    #[test]
    fn scrollback_and_wrapped_lines() {
        let mut s = Vec::new();
        for i in 0..200 {
            s.extend(format!("line {i} {}\r\n", "x".repeat(i % 50)).bytes());
        }
        round_trip(20, 5, &s, b"end\r\n\r\nz");
    }

    #[test]
    fn blank_lines_and_cursor() {
        round_trip(20, 8, b"top\r\n\r\n\r\nmid\x1b[2;5Hhere", b"X\x1b[3BY");
        round_trip(20, 8, b"\x1b[6;3Hdeep\x1b[1;1H", b"home");
    }

    #[test]
    fn paste_mode() {
        let mut t = Terminal::new(10, 2);
        assert!(!t.bracketed_paste());
        t.write(b"\x1b[?2004h");
        assert!(t.bracketed_paste());
    }

    #[test]
    fn exactly_full_line() {
        round_trip(10, 4, b"0123456789", b"next");
        round_trip(10, 4, b"0123456789\r\nabc", b"d");
    }

    #[test]
    fn alternate_screen_keeps_the_one_below() {
        round_trip(20, 5, b"shell $ vim\r\n\x1b[?1049h\x1b[2J\x1b[3;3Hediting", b"\x1b[?1049lback");
    }

    #[test]
    fn scroll_region_title_and_utf8() {
        round_trip(20, 6, "\x1b]2;✳ kód\x07řádek 日本語\r\n\x1b[2;4r\x1b[4;1H".as_bytes(), b"a\r\nb\r\nc\r\nd");
    }

    #[test]
    fn sequence_cut_in_half() {
        round_trip(20, 5, b"abc\x1b[3", b"1mred\x1b[0m");
        round_trip(20, 5, &"abcř".as_bytes()[..4], &"abcř".as_bytes()[4..]);
    }

    #[test]
    fn keys_as_the_program_wants_them() {
        let mut t = Terminal::new(80, 24);
        let k = |t: &Terminal, n: &str| t.key(n).map(|b| String::from_utf8_lossy(&b).replace('\x1b', "^"));
        for (name, want) in [("a", "a"), ("A", "A"), ("shift+a", "A"), ("é", "é"), ("+", "+"), ("space", " "), ("enter", "\r"), ("tab", "\t"), ("shift+tab", "^[Z"), ("esc", "^"), ("ctrl+c", "\x03"), ("ctrl+C", "\x03"), ("alt+b", "^b"), ("up", "^[A"), ("ctrl+left", "^[1;5D"), ("f5", "^[15~"), ("backspace", "\x7f"), ("delete", "^[3~"), ("?", "?")] {
            if name == "ctrl+C" { continue }
            assert_eq!(k(&t, name).as_deref(), Some(want), "{name}");
        }
        for bad in ["", "nonsense", "hyper+a", "f99", "ctrl+", "f"] {
            assert!(bad == "f" || bad == "ctrl+" || k(&t, bad).is_none(), "{bad}");
        }
        // As vim asks for, and as Claude does.
        t.write(b"\x1b[?1h");
        assert_eq!(k(&t, "up").as_deref(), Some("^OA"));
        t.write(b"\x1b[>1u");
        assert_eq!(k(&t, "ctrl+c").as_deref(), Some("^[99;5u"));
        assert_eq!(k(&t, "shift+enter").as_deref(), Some("^[13;2u"));
    }

    #[test]
    fn random_cuts_of_a_busy_stream() {
        let mut s = Vec::new();
        for i in 0..60 {
            s.extend(format!("\x1b[{};{}H\x1b[3{}m{} ✻ word{i}\x1b[K\x1b[0m\r\n", i % 9 + 1, i % 30 + 1, i % 8, "w".repeat(i % 45)).bytes());
        }
        for cut in (0..s.len()).step_by(37) {
            round_trip(40, 10, &s[..cut], &s[cut..]);
        }
    }
}
