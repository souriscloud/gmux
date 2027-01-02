//! Putting a new version of Claude under a session that waits: which ones can
//! be replaced without anything getting lost, and what they are started with.

use crate::agents;
use crate::meter::{self, Meter};
use std::fs;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// `2.1.358`, comparable.
pub fn number(v: &str) -> Option<Vec<u32>> {
    let n: Option<Vec<u32>> = v.split('.').map(|p| p.parse().ok()).collect();
    n.filter(|n| n.len() == 3)
}

/// The version a new start would get. Only Claude's own installer keeps the
/// versions side by side; others replace the program under its feet.
pub fn installed(user: &Path) -> Option<String> {
    let to = fs::read_link(user.join(".local/bin/claude")).ok()?;
    let whole = to.metadata().ok()?.modified().ok()?.elapsed().is_ok_and(|t| t > Duration::from_secs(30));
    let v = to.file_name()?.to_str()?.to_string();
    (whole && number(&v).is_some()).then_some(v)
}

/// The options Claude was started with that have to be given again. None if
/// one is among them that is not known here: then it is better left alone.
pub fn options(argv: &[String]) -> Option<Vec<String>> {
    const ALONE: [&str; 13] = [
        "--dangerously-skip-permissions", "--allow-dangerously-skip-permissions", "--verbose", "--chrome", "--no-chrome", "--ide", "--strict-mcp-config",
        "--brief", "--disable-slash-commands", "--safe-mode", "--restricted", "--bare", "--ax-screen-reader",
    ];
    const ONE: [&str; 13] = [
        "--model", "--effort", "--permission-mode", "--agent", "--agents", "--append-system-prompt", "--system-prompt", "--settings", "--setting-sources",
        "--plugin-dir", "--plugin-url", "--fallback-model", "--autocompact",
    ];
    const MAYBE: [&str; 2] = ["--remote-control", "--prompt-suggestions"];
    const MANY: [&str; 8] = ["--add-dir", "--mcp-config", "--allowedTools", "--allowed-tools", "--disallowedTools", "--disallowed-tools", "--tools", "--betas"];
    // The conversation brings these along.
    const GONE: [&str; 4] = ["--continue", "-c", "--fork-session", "--"];
    const GONE_WITH: [&str; 5] = ["--resume", "-r", "--session-id", "--name", "-n"];
    let mut out: Vec<String> = Vec::new();
    let mut rest = argv.iter().skip(1).peekable();
    while let Some(a) = rest.next() {
        // What it was first asked; it must not be asked again.
        if !a.starts_with('-') {
            continue;
        }
        let (name, joined) = a.split_once('=').map_or((a.as_str(), false), |(n, _)| (n, true));
        let gone = GONE.contains(&name) || GONE_WITH.contains(&name);
        if !gone {
            out.push(a.clone());
        }
        let most = if joined || ALONE.contains(&name) || GONE.contains(&name) { 0 } else if ONE.contains(&name) || MAYBE.contains(&name) || GONE_WITH.contains(&name) { 1 } else if MANY.contains(&name) { usize::MAX } else if joined { 0 } else { return None };
        if joined && !(ONE.contains(&name) || MAYBE.contains(&name) || MANY.contains(&name) || gone) {
            return None;
        }
        for _ in 0..most {
            // A value may start with a dash only where there has to be one.
            let Some(v) = rest.next_if(|v| ONE.contains(&name) || !v.starts_with('-')) else { break };
            if !gone {
                out.push(v.clone());
            }
        }
    }
    // Shells do not agree on what a backslash in quotes means.
    out.iter().all(|a| !a.contains(['\\', '\n'])).then_some(out)
}

/// What may be written to disk of them, and whether that is all. Prompts and
/// settings given in place can hold secrets.
pub fn storable(options: &[String]) -> (Vec<String>, bool) {
    let mut out: Vec<String> = Vec::new();
    let (mut whole, mut skip) = (true, false);
    for (i, a) in options.iter().enumerate() {
        if a.starts_with("--") {
            let values = options[i + 1..].iter().take_while(|v| !v.starts_with("--"));
            skip = a.split('=').next().unwrap_or("").ends_with("-prompt") || a.contains('{') || values.into_iter().any(|v| v.contains('{'));
        }
        whole &= !skip;
        if !skip {
            out.push(a.clone());
        }
    }
    (out, whole)
}

/// Whether the agent was typed into a shell all by itself. `screen` when it had
/// just started; anything that is not certain counts as no.
pub fn typed_alone(screen: &str, argv: &[String]) -> bool {
    let args = argv.iter().skip(1).enumerate().filter(|(i, a)| *i > 0 || !a.ends_with("/claude")).map(|(_, a)| a.as_str());
    let want = std::iter::once("claude").chain(args).collect::<Vec<_>>().join(" ");
    let word = |l: &str| l.match_indices("claude").map(|(i, _)| i).filter(|i| l[..*i].chars().next_back().is_none_or(char::is_whitespace) && l[i + 6..].chars().next().is_none_or(|c| !c.is_alphanumeric() && c != '/' && c != '-')).last();
    let Some((l, at)) = screen.trim_end().lines().rev().take(40).find_map(|l| Some((l, word(l)?))) else { return false };
    let Some(rest) = l[at..].strip_prefix(&want) else { return false };
    // Some prompts write on the right side too.
    let ends = rest.trim().is_empty() || (rest.starts_with("  ") && !rest.contains([';', '&', '|', '<', '>']));
    let before = l[..at].split_whitespace().next_back().unwrap_or("");
    ends && !before.contains('=') && !["|", "env", "time", "command", "exec", "noglob", "do", "then", "else", "{", "!"].contains(&before)
}

/// The words of what was typed, without keys such as arrows.
pub fn readable(typed: &[u8]) -> String {
    let t = String::from_utf8_lossy(typed);
    let mut out = String::new();
    let mut rest = t.chars().peekable();
    while let Some(c) = rest.next() {
        match c {
            '\x1b' => {
                if rest.next_if(|c| *c == '[' || *c == 'O').is_some() {
                    while rest.next().is_some_and(|c| !c.is_ascii_alphabetic() && c != '~') {}
                }
            }
            '\r' | '\n' | '\t' => out.push(' '),
            c if !c.is_control() => out.push(c),
            _ => {}
        }
    }
    out.trim().chars().take(400).collect()
}

/// What happened in a conversation since its program started.
#[derive(Default, Debug)]
pub struct Past {
    pub mode: String,
    model: bool,
    effort: bool,
    /// Seconds since 1970 of the last time it wanted to be woken.
    wake: u64,
    monitor: bool,
}

pub fn transcript(home: &Path, id: &str) -> Option<PathBuf> {
    let f = |d: fs::DirEntry| Some(d.path().join(format!("{id}.jsonl"))).filter(|p| p.is_file());
    fs::read_dir(home.join("projects")).ok()?.flatten().find_map(f)
}

/// `started`: as in the lines, `2026-12-27T13:54:23.503Z`; earlier ones do not count.
pub fn past(file: &Path, started: &str) -> Past {
    let mut p = Past::default();
    let Ok(f) = fs::File::open(file) else { return p };
    let (mut lines, mut line, mut when) = (BufReader::with_capacity(1 << 20, f), Vec::new(), String::new());
    while lines.read_until(b'\n', &mut line).is_ok_and(|n| n > 0) {
        let l = String::from_utf8_lossy(&line);
        if let Some(t) = l.split("\"timestamp\":\"").nth(1).and_then(|t| t.get(..24)) {
            when = t.to_string();
        }
        if l.starts_with("{\"type\":\"permission-mode\"") {
            p.mode = l.split("\"permissionMode\":\"").nth(1).and_then(|m| m.split('"').next()).unwrap_or("").into();
        }
        if when.as_str() >= started {
            // Said, not only talked about: the lines also hold files and lists of tools.
            let typed = |c: &str| l.contains(&format!("<command-name>{c}<")) && value(&l)["type"] != "assistant";
            p.model |= typed("/model");
            p.effort |= typed("/effort");
            let calls = |t: &str| {
                l.contains(&format!("\"name\":\"{t}\"")) && {
                    let v = value(&l);
                    v["type"] == "assistant" && v["message"]["content"].as_array().into_iter().flatten().any(|c| c["type"] == "tool_use" && c["name"] == t)
                }
            };
            p.monitor |= calls("Monitor");
            if calls("ScheduleWakeup") {
                p.wake = seconds(&when).unwrap_or(u64::MAX);
            }
        }
        line.clear();
    }
    p
}

fn value(l: &str) -> serde_json::Value {
    serde_json::from_str(l).unwrap_or_default()
}

/// Of `2026-12-27T13:54:23…`.
fn seconds(t: &str) -> Option<u64> {
    let n = |r: std::ops::Range<usize>| t.get(r)?.parse::<i64>().ok();
    let (y, m, d) = (n(0..4)?, n(5..7)?, n(8..10)?);
    // Days since 1970, years starting in March.
    let (y, m) = if m > 2 { (y, m - 3) } else { (y - 1, m + 9) };
    let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + d - 1 - 719_468;
    u64::try_from(days * 86400 + n(11..13)? * 3600 + n(14..16)? * 60 + n(17..19)?).ok()
}

pub fn stamp(ms: u64) -> String {
    let (s, mut days) = (ms / 1000, (ms / 86_400_000) as i64 + 719_468);
    let era = days / 146_097;
    days -= era * 146_097;
    let y = (days - days / 1460 + days / 36_524 - days / 146_096) / 365;
    let d = days - (365 * y + y / 4 - y / 100);
    let m = (5 * d + 2) / 153;
    let (day, month) = (d - (153 * m + 2) / 5 + 1, if m < 10 { m + 3 } else { m - 9 });
    let year = y + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}.{:03}Z", s / 3600 % 24, s / 60 % 60, s % 60, ms % 1000)
}

/// Why nothing may be stopped now, if so.
pub fn holds(p: &Past, now: u64) -> Option<&'static str> {
    if p.monitor {
        return Some("it watches something in the background");
    }
    // An hour is the longest it can ask for.
    (p.wake.saturating_add(3900) > now).then_some("it wants to wake up by itself soon")
}

/// The options for going on as it is now, not as it was at its start.
pub fn adjusted(options: &[String], p: &Past, m: &Meter) -> Option<Vec<String>> {
    let bypass = p.mode == "bypassPermissions";
    let mut out: Vec<String> = Vec::new();
    let mut allowed = false;
    let mut rest = options.iter().peekable();
    while let Some(a) = rest.next() {
        let (name, joined) = a.split_once('=').map_or((a.as_str(), None), |(n, v)| (n, Some(v)));
        match name {
            "--dangerously-skip-permissions" => {
                allowed = true;
                // Asking again since: it stays possible, but is not switched back on.
                out.push(if bypass || p.mode.is_empty() { a.clone() } else { "--allow-dangerously-skip-permissions".into() });
            }
            "--permission-mode" => {
                let v = joined.map(str::to_string).or_else(|| rest.next().cloned())?;
                allowed |= v == "bypassPermissions";
                // Any other mode comes back with the conversation.
                if v == p.mode || p.mode.is_empty() {
                    out.extend(["--permission-mode".to_string(), v]);
                }
            }
            "--model" | "--effort" => {
                let v = joined.map(str::to_string).or_else(|| rest.next().cloned())?;
                if !(if name == "--model" { p.model } else { p.effort }) {
                    out.extend([name.to_string(), v]);
                }
            }
            _ => out.push(a.clone()),
        }
    }
    if bypass && !allowed {
        return None;
    }
    if p.effort && ["low", "medium", "high", "xhigh", "max"].contains(&m.effort.as_str()) {
        out.extend(["--effort".to_string(), m.effort.clone()]);
    }
    for d in m.added.iter().filter(|d| !options.contains(d)) {
        out.extend(["--add-dir".to_string(), d.clone()]);
    }
    Some(out)
}

/// The end of a screen, where Claude says what it waits for.
fn foot(screen: &str) -> String {
    let all: Vec<&str> = screen.trim_end().lines().filter(|l| !l.trim().is_empty()).collect();
    all[all.len().saturating_sub(12)..].join("\n").to_lowercase()
}

/// It waits for its usage limit and goes on by itself.
pub fn waits(screen: &str) -> bool {
    let f = foot(screen);
    ["continuing automatically", "continuing shortly", "set to continue automatically"].iter().any(|w| f.contains(w)) && !f.contains("automatic continue")
}

/// It would have gone on, but the Mac slept: now it waits for a person.
pub fn slept(screen: &str) -> bool {
    let f = foot(screen);
    f.contains("usage limit has reset") && !f.contains("automatic continue")
}

/// Whether the field to write in is empty; none if there is no such field.
pub fn field_empty(screen: &str) -> Option<bool> {
    let all: Vec<&str> = screen.trim_end().lines().collect();
    let at = all.iter().rposition(|l| l.trim_start().starts_with('❯')).filter(|i| i + 16 >= all.len())?;
    let line = |l: &str| l.trim_start().starts_with(['─', '╰', '━']);
    // Its other lines, down to the border.
    let more = all[at + 1..].iter().position(|l| line(l)).is_some_and(|n| all[at + 1..at + 1 + n].iter().any(|l| !l.trim().is_empty()));
    Some(all[at].trim_start().trim_start_matches('❯').trim().is_empty() && !more)
}

/// The same on a screen with its colours: what stands there faintly is a
/// suggestion of the agent and goes with the first key. Codex has its own sign.
pub fn field_free(colored: &str) -> Option<bool> {
    let (mut bare, mut said, mut faint, mut rest) = (String::new(), String::new(), false, colored.chars().peekable());
    while let Some(c) = rest.next() {
        if c != '\x1b' {
            bare.push(c);
            said.push(if faint && c != '\n' { ' ' } else { c });
            continue;
        }
        if rest.next_if_eq(&'[').is_none() {
            continue;
        }
        let mut p = String::new();
        let end = loop {
            match rest.next() {
                Some(c) if c.is_ascii_alphabetic() => break c,
                Some(c) => p.push(c),
                None => break ' ',
            }
        };
        if end == 'm' {
            let mut n = p.split(';');
            while let Some(x) = n.next() {
                match x {
                    "" | "0" | "22" => faint = false,
                    "2" => faint = true,
                    // A colour, whose numbers mean nothing of the kind.
                    "38" | "48" | "58" => drop(if n.next() == Some("5") { n.next() } else { n.nth(2) }),
                    _ => {}
                }
            }
        }
    }
    // A choice is no field.
    if !field(&bare.replace('›', "❯")) {
        return None;
    }
    field_empty(&said.replace('›', "❯"))
}

/// Whether there is a field to write in, and not a choice like `❯ 1. Yes`.
pub fn field(screen: &str) -> bool {
    let Some(empty) = field_empty(screen) else { return false };
    empty || screen.trim_end().lines().rev().find_map(|l| l.trim_start().strip_prefix('❯')).is_some_and(|l| {
        let l = l.trim_start().trim_start_matches(|c: char| c.is_ascii_digit());
        !l.starts_with(['.', ')'])
    })
}

pub fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

/// Helpers write to files of their own next to the conversation.
pub fn helpers_busy(transcript: &Path) -> bool {
    let recent = |p: PathBuf| p.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|t| t < Duration::from_secs(120));
    fs::read_dir(transcript.with_extension("").join("subagents")).into_iter().flatten().flatten().any(|e| recent(e.path()))
}

/// Claude's own note about a running session.
pub struct Note {
    pub version: String,
    pub status: String,
    pub conversation: String,
    pub started: u64,
}

pub fn note(homes: &agents::Homes, pid: i32) -> Option<Note> {
    let j = meter::read_json(homes.claude.join(format!("sessions/{pid}.json")));
    let s = |k: &str| j[k].as_str().map(str::to_string);
    Some(Note { version: s("version")?, status: s("status").unwrap_or_default(), conversation: s("sessionId")?, started: j["startedAt"].as_u64()? })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn waits_for_its_limit() {
        let s = |l: &str| format!("⏺ Half of it\n\n{l}\n\n────\n❯ \n────\n  ~/shop");
        let on = s("Usage limit reached · limit resets 3:45pm\n  Continuing automatically at 3:45pm · esc to cancel");
        assert!(waits(&on) && !slept(&on));
        let late = s("Your usage limit has reset\n  Press ⏎ to continue");
        assert!(slept(&late) && !waits(&late));
        for off in [s("Automatic continue cancelled · /rate-limit-options to wait again"), s("Your usage limit has reset\n  Automatic continue cancelled"), s("")] {
            assert!(!waits(&off) && !slept(&off));
        }
    }


    #[test]
    fn typed_by_itself() {
        let t = |l: &str, a: &str| typed_alone(&format!("old $ claude; rm x\n{l}\n\n"), &v(a));
        assert!(t("me@mac ~/work> claude", "claude"));
        assert!(t("➜  gmux git:(main) ✗ claude --model opus            10:32", "claude --model opus"));
        assert!(t("$ cd x && claude", "claude /x/bin/claude"));
        for (l, a) in [("$ claude; git push", "claude"), ("$ claude && x", "claude"), ("$ claude --verbose  ; x", "claude --verbose"), ("$ X=1 claude", "claude"), ("$ echo hi | claude", "claude"),
            ("$ (claude)", "claude"), ("$ cc", "claude"), ("$ claude", "claude --model x"), ("$ claude --model xy", "claude --model x"), ("$ time claude", "claude"), ("", "claude")] {
            assert!(!t(l, a), "{l}");
        }
    }

    #[test]
    fn fields() {
        assert_eq!(field_empty("────\n❯ \n────\n  hint"), Some(true));
        assert_eq!(field_empty("────\n❯ \n  second line\n────\n  hint"), Some(false));
        assert_eq!(field_empty("nothing"), None);
        assert!(field("❯ ") && field("❯ a suggestion") && !field("How?\n❯ 1. From summary\n  2. Full") && !field("x"));
        assert_eq!(readable(b"ab\x1b[A\x1bOB c\r\x7fd\x1b[200~e\x1b[201~"), "ab c de");
    }

    #[test]
    fn nothing_secret_on_disk() {
        assert_eq!(storable(&v("--model x --append-system-prompt secret --disallowedTools Bash Edit")), (v("--model x --disallowedTools Bash Edit"), false));
        assert_eq!(storable(&v("--mcp-config a.json {b --verbose")), (v("--verbose"), false));
        assert_eq!(storable(&v("--model x")), (v("--model x"), true));
    }

    fn v(s: &str) -> Vec<String> {
        s.split_whitespace().map(str::to_string).collect()
    }

    #[test]
    fn repeats_options() {
        let o = |s: &str| options(&v(s)).map(|o| o.join(" "));
        assert_eq!(o("claude"), Some("".into()));
        assert_eq!(o("claude --resume 123 --model opus fix"), Some("--model opus".into()));
        assert_eq!(o("claude --add-dir /a /b --verbose -c"), Some("--add-dir /a /b --verbose".into()));
        assert_eq!(o("claude --model=opus -r"), Some("--model=opus".into()));
        assert_eq!(o("claude --settings {\"a\":1} -n x"), Some("--settings {\"a\":1}".into()));
        assert_eq!(o("claude --worktree x"), None, "not known: hands off");
        assert_eq!(o("claude --odd=1"), None);
        assert_eq!(options(&["claude".into(), "--system-prompt".into(), "a\\b".into()]), None);
    }

    #[test]
    fn keeps_what_was_changed() {
        let a = |s: &str, p: &Past, m: &Meter| adjusted(&v(s), p, m).map(|o| o.join(" "));
        let (none, m) = (Past::default(), Meter { effort: "high".into(), added: vec!["/x".into()], ..Default::default() });
        let plain = Meter::default();
        assert_eq!(a("--model opus --permission-mode plan", &none, &plain), Some("--model opus --permission-mode plan".into()));
        let changed = Past { mode: "default".into(), model: true, effort: true, ..Default::default() };
        assert_eq!(a("--model opus --effort low --permission-mode plan", &changed, &m), Some("--effort high --add-dir /x".into()));
        assert_eq!(a("--dangerously-skip-permissions", &changed, &plain), Some("--allow-dangerously-skip-permissions".into()), "never more than there is now");
        let bypass = Past { mode: "bypassPermissions".into(), ..Default::default() };
        assert_eq!(a("--dangerously-skip-permissions", &bypass, &plain), Some("--dangerously-skip-permissions".into()));
        assert_eq!(a("--verbose", &bypass, &plain), None);
    }

    #[test]
    fn reads_a_conversation() {
        let f = std::env::temp_dir().join(format!("gmux-past-{}", std::process::id()));
        let day = |h: u32| format!("2026-12-27T{h:02}:00:00.000Z");
        fs::write(&f, format!("{{\"type\":\"user\",\"timestamp\":\"{}\",\"c\":\"<command-name>/model</command-name>\"}}\n{{\"type\":\"permission-mode\",\"permissionMode\":\"plan\"}}\n{{\"type\":\"x\",\"timestamp\":\"{}\",\"tools\":[{{\"name\":\"Monitor\"}}]}}\n{{\"type\":\"assistant\",\"timestamp\":\"{}\",\"message\":{{\"content\":[{{\"type\":\"tool_use\",\"name\":\"ScheduleWakeup\"}}]}}}}\n", day(8), day(9), day(10))).unwrap();
        let p = past(&f, &day(9));
        assert_eq!((p.mode.as_str(), p.model, p.monitor), ("plan", false, false));
        assert!(holds(&p, p.wake + 60).is_some() && holds(&p, p.wake + 4000).is_none());
        assert!(past(&f, &day(7)).model);
        fs::remove_file(f).unwrap();
        assert_eq!(seconds("2026-12-27T13:54:23.503Z"), Some(1_798_379_663));
        assert_eq!(stamp(1_798_379_663_503), "2026-12-27T13:54:23.503Z");
        assert_eq!(field_empty("x\n❯ old\n──\n❯ \n──\n  mode"), Some(true));
        assert_eq!((field_empty("❯ half a tho\n──"), field_empty("a menu")), (Some(false), None));
        assert!(number("2.1.358") > number("2.1.99") && number("latest").is_none());
    }
}
