//! What gmux knows about each agent: how to start it, which conversation a
//! running one is in, and how to open that conversation again.

use crate::meter;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// Enough of a session to open it again after the service was gone.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Saved {
    pub id: u32,
    pub name: String,
    pub cwd: String,
    /// Empty: a shell.
    pub agent: String,
    pub conversation: String,
    /// The agent was typed into a shell, which goes on after it.
    pub shell: bool,
    /// It was in the middle of something.
    pub working: bool,
    /// The options it was started with, see `fresh::options`.
    pub options: Vec<String>,
    /// It had more, which are secret or not known.
    pub partial: bool,
    /// Only what describes the terminal. The login shell sets up the rest, and
    /// secrets in variables do not end up on disk.
    pub env: BTreeMap<String, String>,
}

pub const KEPT: [&str; 13] = ["TERM", "TERMINFO", "COLORTERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "GHOSTTY_RESOURCES_DIR", "LANG", "HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR"];

const CARRY_ON: &str = "The terminal was restarted while you were working. Check what is already done, then continue where you left off.";

pub fn by_name(name: &str) -> &'static str {
    match name {
        "claude" => "claude",
        "codex" => "codex",
        "cursor-agent" | "cursor" => "cursor",
        "agy" | "antigravity" => "agy",
        _ => "",
    }
}

/// Where the agents keep their things, for the variables of one session.
#[derive(Clone, Debug)]
pub struct Homes {
    pub claude: PathBuf,
    pub codex: PathBuf,
    pub user: PathBuf,
}

impl Homes {
    pub fn new(env: &BTreeMap<String, String>) -> Homes {
        let user = PathBuf::from(env.get("HOME").cloned().or(std::env::var("HOME").ok()).unwrap_or("/".into()));
        let at = |k: &str, or: &str| env.get(k).filter(|v| !v.is_empty()).map_or_else(|| user.join(or), PathBuf::from);
        Homes { claude: at("CLAUDE_CONFIG_DIR", ".claude"), codex: at("CODEX_HOME", ".codex"), user }
    }
}

fn is_id(s: &str) -> bool {
    s.len() == 36 && s.bytes().enumerate().all(|(i, b)| if [8, 13, 18, 23].contains(&i) { b == b'-' } else { b.is_ascii_hexdigit() })
}

/// The conversation this process is in. Codex does not show it; its session
/// files do, see `meter::codex_file`.
pub fn conversation(agent: &str, pid: i32, homes: &Homes) -> Option<String> {
    let id = match agent {
        "claude" => meter::read_json(homes.claude.join(format!("sessions/{pid}.json")))["sessionId"].as_str()?.to_string(),
        "agy" => open_files(pid).iter().find_map(|f| f.split_once("/conversations/").map(|(_, r)| r.split('.').next().unwrap_or("").to_string()))?,
        "cursor" => open_files(pid).iter().find_map(|f| f.split_once("/.cursor/chats/").and_then(|(_, r)| r.split('/').nth(1)).map(str::to_string))?,
        _ => return None,
    };
    is_id(&id).then_some(id)
}

/// Whether the conversation is still on disk. An empty one never was.
pub fn exists(agent: &str, id: &str, homes: &Homes) -> bool {
    let dirs = |p: PathBuf| fs::read_dir(p).into_iter().flatten().flatten().map(|e| e.path()).collect::<Vec<_>>();
    if !is_id(id) {
        return false;
    }
    match agent {
        "claude" => dirs(homes.claude.join("projects")).iter().any(|d| d.join(format!("{id}.jsonl")).metadata().is_ok_and(|m| m.len() > 0)),
        "codex" => meter::codex_by_id(&homes.codex, id).is_some(),
        "agy" => homes.user.join(format!(".gemini/antigravity-cli/conversations/{id}.db")).exists(),
        "cursor" => dirs(homes.user.join(".cursor/chats")).iter().any(|d| d.join(id).exists()),
        _ => false,
    }
}

pub fn shell() -> String {
    unsafe {
        let p = libc::getpwuid(libc::getuid());
        if p.is_null() || (*p).pw_shell.is_null() {
            return "/bin/zsh".into();
        }
        std::ffi::CStr::from_ptr((*p).pw_shell).to_string_lossy().into_owned()
    }
}

/// An agent the way it would run if typed into a new terminal window, in its
/// `conversation` if there is one.
pub fn command(agent: &str, conversation: &str, options: &[String], carry_on: bool, settings: Option<&Path>) -> io::Result<Vec<String>> {
    let shell = shell();
    let more = if carry_on { format!(" {}", meter::quoted(CARRY_ON.as_ref())) } else { String::new() };
    let known = !conversation.is_empty();
    let line = match agent {
        "shell" | "" => return Ok(vec![shell, "-l".into()]),
        "claude" => {
            let plain = |o: &str| o.starts_with("--") && o.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-');
            let mut set: String = options.iter().map(|o| if plain(o) { format!(" {o}") } else { format!(" {}", meter::quoted(o.as_ref())) }).collect();
            // Theirs count more than our numbers.
            if let Some(p) = settings.filter(|_| !options.iter().any(|o| o.starts_with("--settings"))) {
                set += &format!(" --settings {}", meter::quoted(p));
            }
            if known { format!("claude{set} --resume {conversation}{more}") } else { format!("claude{set}") }
        }
        "codex" if known => format!("codex resume {conversation}{more}"),
        "agy" if known && carry_on => format!("agy --conversation {conversation} --prompt-interactive{more}"),
        "agy" if known => format!("agy --conversation {conversation}"),
        "cursor" if known => format!("cursor-agent --resume {conversation}{more}"),
        "codex" | "agy" => agent.into(),
        "cursor" => "cursor-agent".into(),
        _ => return Err(io::Error::new(io::ErrorKind::InvalidInput, format!("unknown agent {agent}"))),
    };
    Ok(vec![shell, "-l".into(), "-i".into(), "-c".into(), line])
}

fn info(pid: i32, call: impl Fn(*mut libc::c_void, i32) -> i32, len: usize) -> Option<Vec<u8>> {
    let mut b = vec![0u8; len];
    let n = call(b.as_mut_ptr() as _, len as i32);
    (pid > 0 && n > 0).then(|| {
        b.truncate(n as usize);
        b
    })
}

fn path_at(b: &[u8], at: usize) -> Option<String> {
    let s = b.get(at..)?;
    let s = &s[..s.iter().position(|c| *c == 0).unwrap_or(s.len())];
    (!s.is_empty()).then(|| String::from_utf8_lossy(s).into_owned())
}

/// The processes of a group.
pub fn group(id: i32) -> Vec<i32> {
    let b = info(id, |b, n| unsafe { libc::proc_listpids(2, id as u32, b, n) }, 4 * 1024).unwrap_or_default();
    b.chunks_exact(4).map(|c| i32::from_ne_bytes([c[0], c[1], c[2], c[3]])).filter(|p| *p > 0).collect()
}

/// Files a process has open.
fn open_files(pid: i32) -> Vec<String> {
    let list = info(pid, |b, n| unsafe { libc::proc_pidinfo(pid, 1, 0, b, n) }, 8 * 4096).unwrap_or_default();
    let mut all = Vec::new();
    for f in list.chunks_exact(8) {
        let (fd, kind) = (i32::from_ne_bytes([f[0], f[1], f[2], f[3]]), u32::from_ne_bytes([f[4], f[5], f[6], f[7]]));
        if kind == 1 {
            // struct vnode_fdinfowithpath: 24 bytes on the file, 152 on the node, the path.
            all.extend(info(pid, |b, n| unsafe { libc::proc_pidfdinfo(pid, fd, 2, b, n) }, 1200).and_then(|b| path_at(&b, 176)));
        }
    }
    all
}

/// The folder a process is in now.
pub fn folder(pid: i32) -> Option<String> {
    // struct proc_vnodepathinfo: the same node and path, first for the folder.
    info(pid, |b, n| unsafe { libc::proc_pidinfo(pid, 9, 0, b, n) }, 2352).and_then(|b| path_at(&b, 152))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "3dc2498f-64f6-40b3-8aad-5d1da531b67c";

    #[test]
    fn looks_into_a_process() {
        let dir = std::env::temp_dir().join(format!("gmux-{}/conversations", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let _f = fs::File::create(dir.join(format!("{ID}.db"))).unwrap();
        let me = std::process::id() as i32;
        let homes = Homes::new(&BTreeMap::new());
        assert_eq!(conversation("agy", me, &homes).as_deref(), Some(ID));
        assert_eq!(folder(me).map(PathBuf::from), std::env::current_dir().ok());
        assert!(folder(-1).is_none() && open_files(99_999_999).is_empty());
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn opens_again() {
        let line = |a, c, on| command(a, c, &[], on, None).unwrap().pop().unwrap();
        assert_eq!(line("claude", "", true), "claude");
        assert_eq!(line("claude", ID, false), format!("claude --resume {ID}"));
        assert!(line("codex", ID, true).starts_with(&format!("codex resume {ID} 'The terminal")));
        assert_eq!(line("agy", ID, false), format!("agy --conversation {ID}"));
        assert!(command("nano", "", &[], false, None).is_err());
        assert!(!is_id("3dc2498f-64f6-40b3-8aad-5d1da531b67;rm") && is_id(ID));
    }
}
