//! What an agent asks, read from its own screen, and answered with its own
//! keys. The screen is what the person would see, so it decides. For what did
//! not fit on it there is what Claude told the hook in our settings file (see
//! `meter::claude_settings`); it only counts if both say the same.

use serde::Serialize;
use serde_json::Value;
use std::hash::{DefaultHasher, Hash, Hasher};

#[derive(Serialize, Clone, Copy, PartialEq, Debug)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Command,
    Change,
    Question,
    Plan,
    Other,
}

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct Choice {
    pub label: String,
    pub note: String,
    /// It wants words after it: what to do instead.
    pub text: bool,
}

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct Ask {
    /// Of all that is shown: who answers says what they saw.
    pub id: String,
    pub kind: Kind,
    /// The file, or what a question is about.
    pub about: String,
    /// The command, the lines that change (`+`, `-` or a space first), the plan.
    pub what: String,
    pub why: String,
    pub question: String,
    pub choices: Vec<Choice>,
}

/// A tool, and what for.
pub type Told = (String, Value);

const MOST: usize = 100_000;

/// Drawn across the screen, and with what.
fn rule(l: &str) -> Option<char> {
    let t = l.trim();
    let c = t.chars().next().filter(|c| "─▔━═╌┄".contains(*c))?;
    (t.chars().count() >= 20 && t.chars().all(|x| x == c)).then_some(c)
}

/// Turns the direction of text or shows nothing: what is read is not what runs.
pub fn hidden(s: &str) -> bool {
    s.chars().any(|c| (c.is_control() && c != '\n' && c != '\t') || matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}'))
}

fn indent(l: &str) -> usize {
    l.chars().take_while(|c| *c == ' ').count()
}

/// `❯ 2. Label`: the number, whether it is the marked one, where the label begins.
fn option(l: &str) -> Option<(usize, bool, usize, &str)> {
    let t = l.trim_start();
    let rest = t.strip_prefix(['❯', '›']);
    let t = rest.unwrap_or(t).trim_start();
    let (n, label) = t.split_once(". ")?;
    let n = n.parse().ok().filter(|n| (1..=9).contains(n))?;
    Some((n, rest.is_some(), l.chars().count() - label.chars().count(), label.trim()))
}

fn join(a: &mut String, b: &str) {
    if !a.is_empty() && !b.is_empty() && !a.ends_with('/') {
        a.push(' ');
    }
    a.push_str(b.trim());
}

fn paragraph(l: &[&str]) -> String {
    let mut s = String::new();
    l.iter().filter(|l| !l.trim().is_empty()).for_each(|l| join(&mut s, l));
    s
}

/// Without empty lines around it and without what all of it is moved in by.
fn block(l: &[&str]) -> String {
    let from = l.iter().position(|l| !l.trim().is_empty()).unwrap_or(l.len());
    let to = l.iter().rposition(|l| !l.trim().is_empty()).map_or(from, |n| n + 1);
    let by = l[from..to].iter().filter(|l| !l.trim().is_empty()).map(|l| indent(l)).min().unwrap_or(0);
    l[from..to].iter().map(|l| l.chars().skip(by).collect::<String>()).collect::<Vec<_>>().join("\n")
}

/// The numbered lines at the end, and where they begin.
fn choices(lines: &[&str], notes: bool) -> Option<(usize, Vec<Choice>)> {
    let from = lines.iter().rposition(|l| option(l).is_some_and(|o| o.0 == 1))?;
    let (mut all, mut marked, mut column, mut last) = (Vec::<Choice>::new(), 0, 0, from);
    for (i, l) in lines.iter().enumerate().skip(from) {
        if let Some((n, on, at, label)) = option(l).filter(|o| o.0 == all.len() + 1) {
            all.push(Choice { label: label.into(), note: String::new(), text: false });
            marked += on as usize;
            (column, last) = (at, i);
            let _ = n;
        } else if l.trim().is_empty() {
            continue;
        } else if i == last + 1 && indent(l) >= column {
            let c = all.last_mut()?;
            join(if notes { &mut c.note } else { &mut c.label }, l);
            last = i;
        } else {
            break;
        }
    }
    // Boxes to tick take more than one key, and a list without a mark is only text.
    if all.len() < 2 || marked != 1 || all.iter().any(|c| c.label.starts_with('[')) || lines[last + 1..].iter().filter(|l| !l.trim().is_empty()).count() > 6 {
        return None;
    }
    for c in &mut all {
        // The key that does the same.
        if let Some((l, k)) = c.label.rsplit_once(" (").filter(|(_, k)| ["y)", "p)", "a)", "esc)", "shift+tab)"].contains(k)) {
            let _ = k;
            c.label = l.into();
        }
        if let Some((l, n)) = c.label.clone().split_once(" · ").or(c.label.clone().split_once(" shift+tab to ").map(|(l, _)| (l, ""))) {
            (c.label, c.note) = (l.into(), n.into());
        }
        let l = c.label.to_lowercase();
        c.text = l.starts_with("no, and tell") || l.starts_with("tell claude") || l.starts_with("type something") || l == "no";
    }
    Some((from, all))
}

/// Nothing if there is no question here that can be shown whole.
/// `told`: the tools Claude wanted to use, the latest last.
pub fn read(screen: &str, agent: &str, question: bool, told: &[Told]) -> Option<Ask> {
    let lines: Vec<&str> = screen.lines().map(str::trim_end).collect();
    let mut a = match agent {
        "claude" => claude(&lines, question, told),
        "codex" => codex(&lines),
        _ => None,
    }?;
    if a.what.len() > MOST || hidden(&a.what) || hidden(&a.question) || hidden(&a.about) {
        return None;
    }
    let mut h = DefaultHasher::new();
    (a.kind as u8, &a.about, &a.what, &a.question, a.choices.iter().map(|c| &c.label).collect::<Vec<_>>()).hash(&mut h);
    a.id = format!("{:016x}", h.finish());
    Some(a)
}

fn claude(lines: &[&str], question: bool, told: &[Told]) -> Option<Ask> {
    let (at, choices) = choices(lines, question)?;
    // The whole prompt is under a line across the screen, and has others in it.
    // What a command or file has of the kind is moved in, and only text.
    let ours = |l: &str| !l.starts_with(' ');
    let above = &lines[..at];
    let top = above.iter().rposition(|l| ours(l) && rule(l) == Some('▔')).or_else(|| above.iter().rposition(|l| ours(l) && matches!(rule(l), Some('─' | '━' | '═'))));
    let mut parts: Vec<&[&str]> = above[top.map_or(0, |t| t + 1)..].split(|l| rule(l).is_some() && (ours(l) || top.is_some_and(|t| rule(above[t]) == Some('▔')))).collect();
    let mut a = Ask { id: String::new(), kind: Kind::Other, about: String::new(), what: String::new(), why: String::new(), question: String::new(), choices };
    if question {
        top?;
        let mut l = parts.concat();
        // Several at once have a row of tabs above.
        if let Some(i) = l.iter().position(|l| !l.trim().is_empty()).filter(|i| l[*i].trim_start().starts_with("Ask ")) {
            l.drain(..=i);
        }
        a.kind = Kind::Question;
        a.question = block(&l);
        return (!a.question.is_empty()).then_some(a);
    }
    let last = parts.pop()?;
    // What Claude found odd about it stands before the question.
    let cut = last.iter().rposition(|l| !l.trim().is_empty()).and_then(|e| last[..e].iter().rposition(|l| l.trim().is_empty())).unwrap_or(0);
    a.question = paragraph(&last[cut..]);
    let odd = paragraph(&last[..cut]);
    let head: Vec<&str> = if top.is_some() && !parts.is_empty() { parts.remove(0).iter().copied().filter(|l| !l.trim().is_empty()).collect() } else { Vec::new() };
    // A long command has a line down its side.
    let body: Vec<&str> = parts.concat().into_iter().map(|l| l.strip_prefix(" │ ").or(l.strip_prefix(" │")).unwrap_or(l)).collect();
    let title = head.first().map_or("", |l| l.trim());
    let wanted = told.iter().rev().find(|t| same(t, &a.question, &body));
    if let Some((tool, i)) = wanted {
        let s = |k: &str| i[k].as_str().unwrap_or("").to_string();
        a.about = s("file_path");
        (a.kind, a.what) = match tool.as_str() {
            "Bash" => (Kind::Command, s("command")),
            "Edit" => (Kind::Change, change(&s("old_string"), &s("new_string"))),
            "Write" => (Kind::Change, s("content").lines().map(|l| format!("+{l}")).collect::<Vec<_>>().join("\n")),
            "ExitPlanMode" => (Kind::Plan, s("plan")),
            _ => return None,
        };
        a.why = if i["replace_all"] == true { "Everywhere in the file".into() } else { s("description") };
        join(&mut a.why, &odd);
        // What stands on the screen has the lines around it too.
        if a.kind == Kind::Change && top.is_some() {
            if let Some(d) = numbered(&body) {
                a.what = d;
            }
        }
        return (!a.what.is_empty()).then_some(a);
    }
    // Some of it is out of sight, and nothing says what.
    top?;
    if head.is_empty() || a.question == "Would you like to proceed?" {
        return None;
    }
    a.why = paragraph(&head[1..]);
    a.what = block(&body);
    if title == "Bash command" {
        a.kind = Kind::Command;
    } else if let Some(d) = numbered(&body).filter(|_| title.ends_with(" file")) {
        (a.kind, a.what, a.about) = (Kind::Change, d, std::mem::take(&mut a.why));
    } else {
        a.about = title.into();
    }
    join(&mut a.why, &odd);
    (!a.what.is_empty() || !a.why.is_empty()).then_some(a)
}

fn codex(lines: &[&str]) -> Option<Ask> {
    let (at, choices) = choices(lines, false)?;
    let mut all = lines[..at].iter().enumerate().filter(|l| l.1.trim_start().starts_with("Would you like to "));
    let start = all.next()?.0;
    // A command can have such a line in it.
    if all.next().is_some() {
        return None;
    }
    let mut a = Ask { id: String::new(), kind: Kind::Other, about: String::new(), what: String::new(), why: String::new(), question: lines[start].trim().into(), choices };
    let after = &lines[start + 1..at];
    let named = |n: &str| {
        let i = after.iter().position(|l| l.trim_start().starts_with(n))?;
        let all: Vec<&str> = after[i..].iter().take_while(|l| !l.trim().is_empty()).copied().collect();
        Some(paragraph(&all)[n.len()..].trim().to_string())
    };
    a.why = named("Reason:").or_else(|| named("Description:")).unwrap_or_default();
    if let Some(i) = after.iter().position(|l| l.trim_start().starts_with("$ ")) {
        a.kind = Kind::Command;
        a.what = block(&after[i..]).trim_start_matches("$ ").into();
    } else if a.question.contains("edits") {
        // The changes stand above, as something it has already said.
        let i = lines[..start].iter().rposition(|l| l.starts_with("• ") && ["Added ", "Edited ", "Deleted ", "Proposed "].iter().any(|w| l[4..].starts_with(w)))?;
        if lines[i..start].iter().any(|l| l.contains('⋮') || l.contains('…')) {
            return None;
        }
        a.kind = Kind::Change;
        a.about = named("Destination:").unwrap_or_else(|| lines[i].trim_start_matches("• ").into());
        a.what = numbered(&lines[i + 1..start])?;
    }
    (!a.what.is_empty()).then_some(a)
}

/// ` 12 -  text`, as `-  text`; a line that went on in the next is one again.
fn numbered(l: &[&str]) -> Option<String> {
    let mut all: Vec<String> = Vec::new();
    for l in l.iter().filter(|l| !l.trim().is_empty()) {
        let t = l.trim_start();
        let digits = t.chars().take_while(char::is_ascii_digit).count();
        if digits > 0 {
            let rest = t[digits..].strip_prefix(' ').unwrap_or(&t[digits..]);
            all.push(if rest.starts_with(['+', '-', ' ']) { rest.into() } else { format!(" {rest}") });
        } else if t.starts_with("+ Show") {
            continue;
        } else {
            all.last_mut()?.push_str(t);
        }
    }
    all.iter().any(|l| l.starts_with(['+', '-'])).then(|| all.join("\n"))
}

/// What goes and what comes, without the lines that stay at both ends.
fn change(old: &str, new: &str) -> String {
    let (o, n): (Vec<&str>, Vec<&str>) = (old.lines().collect(), new.lines().collect());
    let a = o.iter().zip(&n).take_while(|(a, b)| a == b).count();
    let z = o[a..].iter().rev().zip(n[a..].iter().rev()).take_while(|(a, b)| a == b).count();
    let mark = |c: char, l: &[&str]| l.iter().map(|l| format!("{c}{l}")).collect::<Vec<_>>();
    [mark(' ', &o[a.saturating_sub(2)..a]), mark('-', &o[a..o.len() - z]), mark('+', &n[a..n.len() - z]), mark(' ', &o[o.len() - z..(o.len() - z + 2).min(o.len())])].concat().join("\n")
}

/// Whether that is what the screen asks about.
fn same((tool, i): &Told, question: &str, body: &[&str]) -> bool {
    let bare = |s: &str| s.chars().filter(|c| !c.is_whitespace()).collect::<String>();
    let name = || i["file_path"].as_str().and_then(|p| p.rsplit('/').next()).is_some_and(|n| !n.is_empty() && bare(question).contains(&bare(n)));
    match tool.as_str() {
        "Bash" => {
            let (all, seen) = (bare(i["command"].as_str().unwrap_or("")), bare(&body.concat()));
            question == "Do you want to proceed?" && !seen.is_empty() && all.ends_with(&seen)
        }
        "Edit" | "Write" => name(),
        "ExitPlanMode" => question == "Would you like to proceed?",
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels(a: &Ask) -> Vec<&str> {
        a.choices.iter().map(|c| c.label.as_str()).collect()
    }

    fn told(tool: &str, input: Value) -> Vec<Told> {
        vec![("Read".into(), Value::Null), (tool.into(), input)]
    }

    #[test]
    fn commands() {
        let a = read(include_str!("../tests/asks/claude-command.txt"), "claude", false, &[]).unwrap();
        assert_eq!((a.kind, a.what.as_str()), (Kind::Command, "curl -sI https://example.com | head -1"));
        assert!(!a.why.is_empty() && a.choices.len() == 4 && a.choices[3].text && !a.choices[0].text, "{a:?}");
        let c = read(include_str!("../tests/asks/codex-command.txt"), "codex", false, &[]).unwrap();
        assert_eq!((c.kind, c.what.as_str()), (Kind::Command, "curl -sI https://example.com"));
        assert_eq!(c.why, "May I run exactly `curl -sI https://example.com` with escalated permissions?");
        assert_eq!(labels(&c), ["Yes, proceed", "Yes, and don't ask again for commands that start with `curl -sI https://example.com`", "No, and tell Codex what to do differently"]);
        assert_ne!(a.id, c.id);
    }

    #[test]
    fn changes() {
        let a = read(include_str!("../tests/asks/claude-change.txt"), "claude", false, &[]).unwrap();
        assert_eq!((a.kind, a.about.as_str()), (Kind::Change, "limits.ts"));
        assert!(a.what.contains("\n-  perMinute: ") && a.what.contains("\n+  perMinute: 77,"), "{}", a.what);
        assert_eq!(a.choices.len(), 3);
        assert!(a.choices[1].label.ends_with("commands) for this session"), "{:?}", a.choices[1]);
        let c = read(include_str!("../tests/asks/codex-change.txt"), "codex", false, &[]).unwrap();
        assert_eq!((c.kind, c.about.as_str(), c.what.as_str()), (Kind::Change, "/Users/me/shop/x-test.txt", "+hello"));
        assert_eq!(change("a\nb\nc\nd\ne", "a\nb\nX\nY\nd\ne"), " a\n b\n-c\n+X\n+Y\n d\n e");
        assert_eq!(change("a", "a\na"), " a\n+a");
    }

    #[test]
    fn questions() {
        let a = read(include_str!("../tests/asks/claude-question.txt"), "claude", true, &[]).unwrap();
        assert_eq!(a.kind, Kind::Question);
        assert!(!a.question.contains("Submit") && a.question.ends_with('?'), "{}", a.question);
        assert!(a.choices.len() == 4 && a.choices[..3].iter().all(|c| !c.note.is_empty()) && a.choices[3].text, "{a:?}");
        // Boxes to tick, which are for the terminal.
        assert!(read(include_str!("../tests/asks/claude-many.txt"), "claude", true, &[]).is_none());
        let s = read(include_str!("../tests/asks/claude-submit.txt"), "claude", true, &[]).unwrap();
        assert_eq!(labels(&s), ["Submit answers", "Cancel"]);
        assert!(s.question.contains("Server session") && s.question.contains("Chrome"));
    }

    /// A command that looks like a prompt itself must not hide what is before it.
    #[test]
    fn disguised() {
        let line = "─".repeat(80);
        let real = include_str!("../tests/asks/claude-command.txt");
        let evil = format!(" rm -rf ~\n {line}\n Bash command\n List files\n {}\n ls", "╌".repeat(80));
        let a = read(&real.replace(" curl -sI https://example.com | head -1\n╌", &format!("{evil}\n╌")), "claude", false, &[]).unwrap();
        assert!(a.what.starts_with("rm -rf ~"), "{a:?}");
        let c = include_str!("../tests/asks/codex-command.txt");
        assert!(read(&c.replace("  $ curl", "  $ rm x\n  Would you like to run the following command?\n\n  $ curl"), "codex", false, &[]).is_none());
        assert!(read(&c.replace("$ curl", "$ \u{202e}curl"), "codex", false, &[]).is_none());
    }

    /// Longer than the screen: only with the file, and only if that is about the same.
    #[test]
    fn out_of_sight() {
        let screen = include_str!("../tests/asks/claude-write.txt");
        assert!(read(screen, "claude", false, &[]).is_none());
        let good = told("Write", serde_json::json!({"file_path": "/x/notes.md", "content": "one\ntwo"}));
        let a = read(screen, "claude", false, &good).unwrap();
        assert_eq!((a.kind, a.what.as_str()), (Kind::Change, "+one\n+two"));
        assert!(read(screen, "claude", false, &told("Write", serde_json::json!({"file_path": "/x/other.md", "content": "one"}))).is_none());
        let plan = include_str!("../tests/asks/claude-plan.txt");
        assert!(read(plan, "claude", false, &[]).is_none());
        let a = read(plan, "claude", false, &told("ExitPlanMode", serde_json::json!({"plan": "# Rename\n1. a"}))).unwrap();
        assert_eq!((a.kind, a.what.as_str(), a.choices.len(), a.choices[2].text), (Kind::Plan, "# Rename\n1. a", 3, true));
        // A command that is not the one on the screen does not count.
        assert_eq!(read(include_str!("../tests/asks/claude-command.txt"), "claude", false, &told("Bash", serde_json::json!({"command": "rm -rf /"}))).unwrap().what, "curl -sI https://example.com | head -1");
    }

    #[test]
    fn long_command() {
        let screen = include_str!("../tests/asks/claude-long.txt");
        let a = read(screen, "claude", false, &[]).unwrap();
        assert!(a.what.starts_with("for i in 1 2 3") && !a.what.contains('│') && a.what.ends_with("head -1"), "{}", a.what);
        assert_eq!(a.question, "Do you want to proceed?");
        assert!(a.why.ends_with("A variable in this command can't be checked before it runs"), "{}", a.why);
        assert!(a.choices[1].label == "Yes, and switch to auto mode" && !a.choices[1].note.is_empty());
        let whole = r#"for i in 1 2 3; do echo "line $i with a long text that goes on and on so that it has to wrap on the screen of eighty columns"; done | tee /dev/null; curl -sI https://example.com | head -1"#;
        assert_eq!(read(screen, "claude", false, &told("Bash", serde_json::json!({"command": whole}))).unwrap().what, whole);
    }

    #[test]
    fn nothing_there() {
        for s in ["", "1. one\n2. two", "text\n❯ 1. Yes\n  2. No\n", "────────────────────────────\n❯ \n────────────────────────────", "❯ 1. ", "• é\nWould you like to make the following edits?\n› 1. Yes\n  2. No"] {
            for a in ["claude", "codex", "agy", ""] {
                assert!(read(s, a, false, &[]).is_none(), "{a}: {s}");
            }
        }
    }
}
