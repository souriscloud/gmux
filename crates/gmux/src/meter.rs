//! How full an agent's context is and how much of the plan is used, in the
//! agents' own numbers. Nothing is asked over the network.

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs::{self, File};
use crate::service::Guard;
use std::collections::BTreeMap;
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::SystemTime;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Limit {
    /// The window it counts over: `5h`, `7d`.
    pub label: String,
    /// Percent.
    pub used: u8,
    /// Seconds since 1970, 0 if unknown.
    pub resets: u64,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Meter {
    pub model: String,
    /// Percent.
    pub context: Option<u8>,
    pub limits: Vec<Limit>,
    /// As they are now, to start it the same way again.
    pub effort: String,
    pub added: Vec<String>,
}

fn percent(v: &Value) -> Option<u8> {
    v.as_f64().map(|p| p.round().clamp(0.0, 100.0) as u8)
}

fn window(minutes: u64) -> String {
    match minutes {
        m if m >= 1440 && m % 1440 == 0 => format!("{}d", m / 1440),
        m if m >= 60 && m % 60 == 0 => format!("{}h", m / 60),
        m => format!("{m}m"),
    }
}

/// What Claude Code gives to a status line.
pub fn claude(v: &Value) -> Meter {
    let limits = v["rate_limits"].as_object().into_iter().flatten().filter_map(|(k, l)| {
        let label = match k.as_str() {
            "five_hour" => "5h".into(),
            "seven_day" => "7d".into(),
            k => k.replace("seven_day_", "7d ").replace("five_hour_", "5h ").replace('_', " "),
        };
        Some(Limit { label, used: percent(&l["used_percentage"])?, resets: l["resets_at"].as_u64().unwrap_or(0) })
    });
    Meter { model: v["model"]["display_name"].as_str().unwrap_or("").into(), context: percent(&v["context_window"]["used_percentage"]), limits: limits.collect(), effort: v["effort"]["level"].as_str().unwrap_or("").into(), added: v["workspace"]["added_dirs"].as_array().into_iter().flatten().filter_map(|d| d.as_str().map(str::to_string)).collect() }
}

/// The last count in the end of a Codex session file.
fn codex_tail(tail: &str) -> Option<Meter> {
    let v: Value = tail.lines().rev().filter(|l| l.contains("\"token_count\"")).find_map(|l| serde_json::from_str(l).ok())?;
    let p = &v["payload"];
    let (used, size) = (p["info"]["last_token_usage"]["total_tokens"].as_f64(), p["info"]["model_context_window"].as_f64());
    let context = used.zip(size).filter(|(_, s)| *s > 0.0).map(|(u, s)| (u / s * 100.0).round().clamp(0.0, 100.0) as u8);
    let limits = ["primary", "secondary"].iter().filter_map(|k| {
        let l = &p["rate_limits"][k];
        Some(Limit { label: window(l["window_minutes"].as_u64()?), used: percent(&l["used_percent"])?, resets: l["resets_at"].as_u64().unwrap_or(0) })
    });
    Some(Meter { model: String::new(), context, limits: limits.collect(), ..Default::default() })
}

fn part(path: &Path, from: SeekFrom, len: u64) -> io::Result<String> {
    let mut f = File::open(path)?;
    f.seek(from)?;
    let mut b = Vec::new();
    f.take(len).read_to_end(&mut b)?;
    Ok(String::from_utf8_lossy(&b).into_owned())
}

/// Every session file of Codex, the newest days first.
fn codex_files(home: &Path) -> impl Iterator<Item = PathBuf> {
    fn newest(dir: &Path) -> Vec<PathBuf> {
        let mut v: Vec<PathBuf> = fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).collect();
        v.sort();
        v.reverse();
        v
    }
    newest(&home.join("sessions")).into_iter().flat_map(|y| newest(&y)).flat_map(|m| newest(&m)).flat_map(|d| newest(&d))
}

fn codex_id(file: &Path) -> Option<String> {
    let n = file.file_name()?.to_str()?.split('.').next()?;
    n.get(n.len().checked_sub(36)?..).map(str::to_string)
}

pub fn codex_by_id(home: &Path, id: &str) -> Option<PathBuf> {
    codex_files(home).find(|f| codex_id(f).as_deref() == Some(id))
}

/// Whether the first line, which never changes, names this folder. Asked every
/// few seconds for the same files, so the answer is kept.
fn codex_here(f: &Path, here: &str) -> bool {
    static KNOWN: Mutex<BTreeMap<(PathBuf, String), bool>> = Mutex::new(BTreeMap::new());
    let key = (f.to_path_buf(), here.to_string());
    if let Some(k) = KNOWN.guard().get(&key) {
        return *k;
    }
    let mut head = Vec::new();
    let _ = File::open(f).and_then(|f| BufReader::new(f.take(256 << 10)).read_until(b'\n', &mut head));
    let head = String::from_utf8_lossy(&head);
    // Helpers it starts itself have files too.
    let yes = head.contains(here) && !head.contains("\"subagent\"");
    if head.ends_with('\n') {
        let mut k = KNOWN.guard();
        if k.len() > 5000 {
            k.clear();
        }
        k.insert(key, yes);
    }
    yes
}

/// The conversation a Codex started in this folder is in, if there is only
/// one it can be. `others` are those of other sessions.
pub fn codex_file(home: &Path, cwd: &str, started: SystemTime, others: &[String]) -> Option<(String, PathBuf)> {
    let here = format!("\"cwd\":{}", serde_json::to_string(cwd).ok()?);
    let mut found = None;
    // Sorted by the time they were made, which is part of the name.
    for f in codex_files(home).take(200) {
        let Ok(made) = f.metadata().and_then(|m| m.created()) else { continue };
        if made < started {
            break;
        }
        if !codex_here(&f, &here) {
            continue;
        }
        let Some(id) = codex_id(&f).filter(|i| !others.contains(i)) else { continue };
        if found.replace((id, f)).is_some() {
            return None;
        }
    }
    found
}

pub fn codex(file: &Path) -> Option<Meter> {
    let len = file.metadata().ok()?.len();
    codex_tail(&part(file, SeekFrom::Start(len.saturating_sub(256 << 10)), 256 << 10).ok()?)
}

pub fn read_json(p: PathBuf) -> Value {
    fs::read_to_string(p).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

fn claude_home() -> PathBuf {
    std::env::var_os("CLAUDE_CONFIG_DIR").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".claude"))
}

pub fn quoted(p: &Path) -> String {
    // A backslash stands outside the quotes: fish takes it for more than one inside.
    format!("'{}'", p.to_string_lossy().chars().map(|c| if matches!(c, '\'' | '\\') { format!("'\\{c}'") } else { c.into() }).collect::<String>())
}

/// The settings file for one start of Claude, if there is something to set.
pub fn settings(home: &Path, l: &crate::layout::Layout) -> Option<PathBuf> {
    let (meter, cards) = (l.on("claude_meter"), l.on("cards"));
    (meter || cards).then(|| claude_settings(home, crate::service::socket_path().parent().unwrap_or("/".as_ref()), meter, cards).ok()).flatten()
}

/// Settings for one start of Claude: its status line goes through `gmux
/// meter`, which shows the person's own, and what it asks for is told to `gmux
/// asks`, which says nothing back, so it asks as ever. Their settings are not
/// touched, and their own hooks run too.
fn claude_settings(home: &Path, dir: &Path, meter: bool, cards: bool) -> io::Result<PathBuf> {
    let theirs = read_json(home.join("settings.json"));
    let mut line = theirs["statusLine"].as_object().cloned().unwrap_or_default();
    line.insert("type".into(), "command".into());
    line.insert("command".into(), format!("{} meter", quoted(&std::env::current_exe()?)).into());
    let (path, new) = (dir.join("claude-settings.json"), dir.join(format!("claude-settings.{}", std::process::id())));
    let mut all = serde_json::Map::new();
    if meter {
        all.insert("statusLine".into(), line.into());
    }
    if cards {
        let command = format!("{} asks", quoted(&std::env::current_exe()?));
        all.insert("hooks".into(), serde_json::json!({ "PermissionRequest": [{ "hooks": [{ "type": "command", "command": command, "timeout": 5 }] }] }));
    }
    fs::write(&new, Value::Object(all).to_string())?;
    fs::rename(&new, &path)?;
    Ok(path)
}

/// Runs as Claude's status line.
pub fn status_line(report: impl FnOnce(Meter)) -> io::Result<i32> {
    let mut input = String::new();
    io::stdin().read_to_string(&mut input)?;
    let v: Value = serde_json::from_str(&input).unwrap_or_default();
    report(claude(&v));
    let project = PathBuf::from(v["workspace"]["project_dir"].as_str().unwrap_or("/nonexistent")).join(".claude");
    let places = [project.join("settings.local.json"), project.join("settings.json"), claude_home().join("settings.json")];
    let Some(own) = places.into_iter().find_map(|p| read_json(p)["statusLine"]["command"].as_str().map(str::to_string)) else { return Ok(0) };
    let mut c = Command::new("/bin/sh").arg("-c").arg(own).stdin(Stdio::piped()).spawn()?;
    // It may not read it all, which is its business.
    let _ = c.stdin.take().unwrap().write_all(input.as_bytes());
    Ok(c.wait()?.code().unwrap_or(1))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_both() {
        let v = serde_json::json!({ "model": { "display_name": "Opus" }, "context_window": { "used_percentage": 41.6 },
            "rate_limits": { "five_hour": { "used_percentage": 12, "resets_at": 99 }, "seven_day_opus": { "used_percentage": 101 }, "odd": {} } });
        let m = claude(&v);
        assert_eq!((m.model.as_str(), m.context), ("Opus", Some(42)));
        assert_eq!(m.limits, [Limit { label: "5h".into(), used: 12, resets: 99 }, Limit { label: "7d opus".into(), used: 100, resets: 0 }]);
        assert_eq!(claude(&Value::Null), Meter::default());

        let line = r#"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":50000},"model_context_window":200000},"rate_limits":{"primary":{"used_percent":6.0,"window_minutes":300,"resets_at":7},"secondary":null}}}"#;
        let m = codex_tail(&format!("half a li\n{line}\n{{\"type\":\"other\"}}\n")).unwrap();
        assert_eq!((m.context, m.limits), (Some(25), vec![Limit { label: "5h".into(), used: 6, resets: 7 }]));
        assert!(codex_tail("").is_none());
    }
}
