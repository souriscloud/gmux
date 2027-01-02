//! What goes over the socket: one JSON request line-frame from the client,
//! then frames in both directions. A frame is kind (u8), length (u32 LE), body.

use crate::layout::{Edit, Layout, Place};
use crate::meter::{Limit, Meter};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::{self, Read, Write};

/// Client → service.
pub const REQUEST: u8 = 1;
pub const INPUT: u8 = 2;
pub const RESIZE: u8 = 3;
/// All that was typed before a PAUSE has been sent.
pub const PAUSED: u8 = 4;
/// Service → client.
pub const REPLY: u8 = 10;
pub const OUTPUT: u8 = 11;
pub const EXIT: u8 = 12;
/// Another client took the session over.
pub const TAKEN: u8 = 13;
pub const SESSIONS: u8 = 14;
/// Which program it is (process number, i32), before the first OUTPUT.
pub const PROGRAM: u8 = 15;
/// The service was told to stop: not worth waiting for.
pub const STOPPED: u8 = 16;
/// Keep what is typed: 1, or go on: 0. Another service is about to take over.
pub const PAUSE: u8 = 17;

const MAX_FRAME: usize = 256 << 20;

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct Size {
    pub cols: u16,
    pub rows: u16,
    /// Whole area in pixels, 0 if unknown.
    pub width: u16,
    pub height: u16,
}

#[derive(Serialize, Deserialize, Debug)]
#[serde(tag = "do", rename_all = "snake_case")]
pub enum Request {
    New {
        name: Option<String>,
        command: Vec<String>,
        cwd: String,
        env: BTreeMap<String, String>,
        size: Size,
        #[serde(default)]
        place: Place,
        /// Stay there to be read when the program fails or ends at once.
        #[serde(default)]
        hold: bool,
    },
    /// Then OUTPUT frames until EXIT or TAKEN; INPUT and RESIZE go back.
    Attach { session: String, size: Size },
    List,
    /// A SESSIONS frame now and after every change.
    Watch,
    /// Typed into the session as if pasted; `enter` presses Return after it.
    /// Refused while the program waits for an answer, unless `force`: the
    /// text would answer something its writer has not seen.
    Send { session: String, text: String, enter: bool, #[serde(default)] force: bool },
    /// Keys by name, such as `ctrl+c` or `up`, one after the other, as the
    /// program wants them right now. Refused as `Send` is.
    Keys { session: String, keys: Vec<String>, #[serde(default)] force: bool },
    /// What is to be seen of it now, with cursor and size.
    Screen { session: String, #[serde(default)] ansi: bool },
    /// What its agent asks for right now, see `ask.rs`; no value if that
    /// cannot be told, and its terminal has to be looked at.
    Ask { session: String },
    /// The answer to the ask with this `id`, by number, with `text` where it
    /// takes words. Refused if anything else is asked by now.
    Answer { session: String, id: String, choice: u8, #[serde(default)] text: String },
    /// What its agent wrote last, if it waits and that is on its screen, see
    /// `said.rs`.
    Said { session: String },
    /// All sessions with what their agents wrote last, in short. Private ones
    /// are not in it.
    Overview,
    /// An answer to that, typed as `Send` does it. Refused if it has gone on
    /// since, or if something stands in its field already.
    Reply { session: String, id: String, text: String },
    /// Calls for the person again, until they have been there.
    Mark { session: String },
    /// Those that ended lately, the latest first.
    Ended,
    /// Brings one of them back; the latest without a `key`.
    Reopen { #[serde(default)] key: Option<u64> },
    /// Another agent next to it that knows the same conversation.
    Fork { session: String, #[serde(default)] down: bool },
    /// Only while no window decides about its size.
    Resize { session: String, size: Size },
    Meter { session: String, meter: Meter },
    /// Claude is about to ask whether it may use this tool.
    Asks { session: String, tool: String, input: serde_json::Value },
    Text { session: String },
    /// Asks the programs to end, and after a moment makes them.
    Kill { sessions: Vec<String> },
    /// Someone looked at it, so what is done needs no one any more.
    Seen { session: String },
    Edit { edit: Edit },
    /// Names a session; empty goes back to its folder's name.
    Rename { session: String, name: String },
    Version,
    /// What gmux costs and what happened to it, see `health.rs`.
    Stats,
    /// The app's window did not react for so long, in milliseconds.
    Stalled { ms: u32 },
    /// Lines with this text, in any session.
    Find { text: String },
    /// The person has read what went wrong.
    Dismiss,
    /// Puts the installed version of Claude under every session that can take
    /// it now, and says what became of each.
    Refresh,
    /// Whether whoever asks may stop or replace the service.
    MayStop,
    /// Gives all sessions to the service of this program and ends.
    HandOver { exe: std::path::PathBuf },
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Info {
    pub id: u32,
    pub name: String,
    pub title: String,
    pub cwd: String,
    pub pid: i32,
    pub attached: bool,
    /// It asks for a password: what is typed is not shown.
    #[serde(default)]
    pub secret: bool,
    /// Wants someone, and is not muted.
    pub attention: bool,
    #[serde(default)]
    pub model: String,
    /// How full the agent's context is, in percent.
    #[serde(default)]
    pub context: Option<u8>,
    /// Of the folder it is in, if that is a repository.
    #[serde(default)]
    pub branch: String,
    #[serde(default)]
    pub changes: u32,
    /// Comes back in the same conversation after a restart.
    #[serde(default)]
    pub resumes: bool,
    /// Of the account it runs on.
    #[serde(default)]
    pub limits: Vec<Limit>,
    /// `idle`, `working`, `done`, `error`, or blocked on `approval`, `question`, `auth`.
    #[serde(default)]
    pub state: String,
    /// Its agent's last words are a question, though it does not wait for a key.
    #[serde(default)]
    pub asks: bool,
    /// The person wants to come back to it.
    #[serde(default)]
    pub marked: bool,
    /// It stopped at a usage limit of its account: when that resets, in seconds
    /// since 1970; 1 if that is not known, 0 if it did not.
    #[serde(default)]
    pub limited: u64,
    /// What in it asks 1Password right now, such as `op read op://…`, and what
    /// its agent said that is for.
    #[serde(default)]
    pub unlock: String,
    #[serde(default)]
    pub purpose: String,
    /// The program's own words for it.
    #[serde(default)]
    pub message: String,
    #[serde(default)]
    pub progress: Option<u8>,
    /// When `state` began, in seconds since 1970.
    #[serde(default)]
    pub since: u64,
    /// What was started in the shell, such as `claude`; empty for a plain shell.
    #[serde(default)]
    pub program: String,
    /// `claude`, `codex`, `cursor`, `agy` or empty, also when typed into a shell.
    #[serde(default)]
    pub agent: String,
    /// What runs right now; empty while a shell waits for a command.
    #[serde(default)]
    pub running: String,
}

/// The body of a SESSIONS frame.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct World {
    pub sessions: Vec<Info>,
    pub layout: Layout,
    /// What went wrong and was worked around, until it is dismissed.
    #[serde(default)]
    pub problems: Vec<String>,
}

#[derive(Serialize, Deserialize, Default, Debug)]
pub struct Reply {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sessions: Option<Vec<Info>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub found: Option<Vec<(u32, String)>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub value: Option<serde_json::Value>,
}

pub fn write_frame(w: &mut impl Write, kind: u8, body: &[u8]) -> io::Result<()> {
    let mut head = [0u8; 5];
    head[0] = kind;
    head[1..].copy_from_slice(&(body.len() as u32).to_le_bytes());
    if body.len() <= 4096 {
        // One write, so one wakeup on the other side.
        let mut buf = [0u8; 4096 + 5];
        buf[..5].copy_from_slice(&head);
        buf[5..5 + body.len()].copy_from_slice(body);
        return w.write_all(&buf[..5 + body.len()]);
    }
    w.write_all(&head)?;
    w.write_all(body)
}

/// Reads one frame into `body`; `None` when the other side is gone.
pub fn read_frame(r: &mut impl Read, body: &mut Vec<u8>) -> io::Result<Option<u8>> {
    let mut head = [0u8; 5];
    match r.read_exact(&mut head) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e),
    }
    let len = u32::from_le_bytes(head[1..].try_into().unwrap()) as usize;
    if len > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "frame too large"));
    }
    body.resize(len, 0);
    r.read_exact(body)?;
    Ok(Some(head[0]))
}

impl Default for Size {
    fn default() -> Size {
        Size { cols: 120, rows: 36, width: 0, height: 0 }
    }
}

impl Size {
    /// Memory for a screen is taken by its size, whoever asks for it.
    pub fn sane(self) -> Size {
        Size { cols: self.cols.clamp(1, 1000), rows: self.rows.clamp(1, 500), ..self }
    }
}
