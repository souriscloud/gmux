//! What an agent said last, for an answer from somewhere else. Most questions
//! are no prompts but the end of what it wrote. Its own file has the text; it
//! only counts if the end of it is on the screen too, so that nothing of
//! another conversation is ever shown or answered.

use serde::Serialize;
use serde_json::Value;
use std::fs::File;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

#[derive(Serialize, Clone, PartialEq, Debug)]
pub struct Said {
    /// Of this message: who answers says what they read.
    pub id: String,
    pub text: String,
    /// It ends with a question.
    pub asks: bool,
}

/// The last message in the file, if nothing came after it.
pub fn read(file: &Path, agent: &str) -> Option<Said> {
    let mut f = File::open(file).ok()?;
    let len = f.metadata().ok()?.len();
    // These files can be very long, and pictures in them too.
    for most in [256u64 << 10, 8 << 20] {
        let mut b = Vec::new();
        f.seek(SeekFrom::Start(len.saturating_sub(most))).ok()?;
        (&mut f).take(most).read_to_end(&mut b).ok()?;
        match last(&String::from_utf8_lossy(&b), agent) {
            Some(r) => return r,
            None if len <= most => return None,
            None => {}
        }
    }
    None
}

fn tail(file: &Path) -> Option<String> {
    let mut f = File::open(file).ok()?;
    let len = f.metadata().ok()?.len();
    f.seek(SeekFrom::Start(len.saturating_sub(256 << 10))).ok()?;
    let mut b = Vec::new();
    f.take(256 << 10).read_to_end(&mut b).ok()?;
    Some(String::from_utf8_lossy(&b).into_owned())
}

/// What Claude wrote into its file lately, the latest first, without its helpers.
fn lately(tail: &str) -> impl Iterator<Item = Value> + '_ {
    tail.lines().rev().filter(|l| l.contains("\"assistant\"") || l.contains("\"user\"")).filter_map(|l| serde_json::from_str::<Value>(l).ok())
        .filter(|v| (v["type"] == "assistant" || v["type"] == "user") && v["isSidechain"] != true && v["isMeta"] != true)
}

/// Whether Claude was stopped by a usage limit, and nothing came after that.
pub fn limited(file: &Path) -> bool {
    tail(file).is_some_and(|t| lately(&t).next().is_some_and(|v| v["isApiErrorMessage"] == true && v["error"] == "rate_limit"))
}

/// The same of Codex, which says so only on its screen: above its field. An
/// agent can also write about limits; so it has to be marked as an error, or
/// the limit be known to be used up.
pub fn limited_codex(screen: &str, full: bool) -> bool {
    let all: Vec<&str> = screen.trim_end().lines().filter(|l| !l.trim().is_empty()).collect();
    let end = all.iter().rposition(|l| l.trim_start().starts_with('›')).unwrap_or(all.len());
    // It may be wrapped.
    let near = &all[end.saturating_sub(5)..end];
    let Some(from) = near.iter().rposition(|l| l.trim_start().starts_with('■')).or(full.then_some(0)) else { return false };
    near[from..].join(" ").split_whitespace().collect::<Vec<_>>().join(" ").contains("hit your usage limit")
}

/// The latest words of an agent at work, between what it does.
pub fn latest(file: &Path, agent: &str) -> Option<String> {
    let t = tail(file)?;
    let text = if agent == "codex" {
        t.lines().rev().filter(|l| l.contains("\"agent_message\"")).find_map(|l| serde_json::from_str::<Value>(l).ok()?["payload"]["message"].as_str().map(str::to_string))?
    } else {
        lately(&t).take_while(|v| v["type"] == "assistant" || v["message"]["content"].is_array()).filter(|v| v["type"] == "assistant" && v["isApiErrorMessage"] != true).find_map(|v| {
            v["message"]["content"].as_array()?.iter().rev().find_map(|c| c["text"].as_str().filter(|t| !t.trim().is_empty()).map(str::to_string))
        })?
    };
    (!crate::ask::hidden(&text)).then_some(text)
}

/// What Claude said its command is for, the one that runs now.
pub fn purpose(file: &Path) -> Option<String> {
    let t = tail(file)?;
    let v = lately(&t).find(|v| v["type"] == "assistant")?;
    let d = v["message"]["content"].as_array()?.iter().rev().find(|c| c["type"] == "tool_use")?["input"]["description"].as_str()?.trim();
    (!d.is_empty() && !crate::ask::hidden(d)).then(|| d.chars().take(160).collect())
}

/// A few lines of it: the question at its end, or else how it begins.
pub fn gist(text: &str, asks: bool) -> String {
    let (mut code, mut all) = (false, vec![String::new()]);
    for l in text.lines().map(str::trim) {
        let fence = l.starts_with("```");
        code ^= fence;
        if l.is_empty() {
            all.push(String::new());
        } else if !fence && !code && !l.starts_with(['|', '#']) {
            let (p, l) = (all.last_mut().unwrap(), plain(l).replace("**", "").replace('`', ""));
            if !p.is_empty() {
                p.push(' ');
            }
            p.push_str(&l);
        }
    }
    all.retain(|p| !p.is_empty());
    let p = if asks { all.last().cloned() } else { all.first().map(|p| if p.chars().count() < 60 { all.iter().take(2).cloned().collect::<Vec<_>>().join(" ") } else { p.clone() }) }.unwrap_or_default();
    if p.chars().count() > 320 { p.chars().take(319).chain(['…']).collect() } else { p }
}

/// None if this part of the file does not tell.
fn last(tail: &str, agent: &str) -> Option<Option<Said>> {
    let (mut of, mut all) = (String::new(), Vec::<String>::new());
    for l in tail.lines().rev().filter(|l| l.contains("\"assistant\"") || l.contains("\"user\"") || l.contains("\"task_") || l.contains("\"turn_") || l.contains("\"user_message\"")) {
        // The first line may have lost its beginning.
        let Ok(v) = serde_json::from_str::<Value>(l) else { continue };
        if agent == "codex" {
            match v["payload"]["type"].as_str().filter(|_| v["type"] == "event_msg") {
                Some("task_complete") => return Some(v["payload"]["last_agent_message"].as_str().and_then(|t| said(v["payload"]["turn_id"].as_str().unwrap_or(""), t))),
                Some("task_started" | "turn_started" | "user_message" | "turn_aborted") => return Some(None),
                _ => continue,
            }
        }
        // Its helpers, and what was only put in for it to know.
        if v["isSidechain"] == true || v["isMeta"] == true || v["isCompactSummary"] == true {
            continue;
        }
        let m = &v["message"];
        match v["type"].as_str() {
            Some("assistant") => {
                let id = m["id"].as_str().unwrap_or("");
                if !all.is_empty() && id != of {
                    break;
                }
                if m["stop_reason"] == "tool_use" || m["content"].as_array().is_some_and(|c| c.iter().any(|c| c["type"] == "tool_use")) {
                    if all.is_empty() { return Some(None) } else { break }
                }
                // One message can be several lines, a part of it in each.
                of = id.into();
                let t: Vec<&str> = m["content"].as_array().into_iter().flatten().filter_map(|c| c["text"].as_str()).collect();
                if !t.is_empty() {
                    all.push(t.join("\n\n"));
                }
            }
            Some("user") => {
                if all.is_empty() { return Some(None) } else { break }
            }
            _ => {}
        }
    }
    all.reverse();
    (!all.is_empty()).then(|| said(&of, &all.join("\n\n")))
}

fn said(id: &str, text: &str) -> Option<Said> {
    let text = text.trim();
    if text.is_empty() || text.len() > 100_000 || crate::ask::hidden(text) {
        return None;
    }
    let mut h = DefaultHasher::new();
    (id, text).hash(&mut h);
    Some(Said { id: format!("{:016x}", h.finish()), text: text.into(), asks: asks(text) })
}

/// Whether someone is asked for something at the end. A question further up
/// was most often answered by what follows it.
fn asks(text: &str) -> bool {
    let end = |l: &str| l.trim_end_matches(|c: char| c.is_whitespace() || "*_`\"”)“'’".contains(c)).ends_with(['?', '？']);
    let list = |l: &str| l.trim_start().starts_with(['-', '*', '•', '|']) || l.trim_start().split_once(['.', ')']).is_some_and(|(n, _)| !n.is_empty() && n.len() < 3 && n.bytes().all(|b| b.is_ascii_alphanumeric()));
    let mut code = false;
    let lines: Vec<&str> = text.lines().filter(|l| {
        let fence = l.trim_start().starts_with("```");
        code ^= fence;
        !fence && !code && !l.trim().is_empty()
    }).collect();
    // What there is to choose from can stand below the question.
    let choices = lines.iter().rev().take_while(|l| list(l) && !end(l)).count();
    let rest = &lines[..lines.len() - choices];
    let Some(l) = rest.last() else { return false };
    // Or a word after it: "Shall I? The tests take a while."
    end(l) || (choices == 0 && l.split(['?', '？']).count() > 1 && l.rsplit(['?', '？']).next().is_some_and(|r| r.starts_with([' ', '*']) && r.chars().count() < 160))
}

/// Whether the end of the text stands on the screen. Only letters and digits
/// count: the rest is drawn in another way.
pub fn shown(text: &str, screen: &str) -> bool {
    let bare = |s: &str| s.chars().filter(|c| c.is_alphanumeric()).collect::<String>();
    let screen = bare(screen);
    // Tables are drawn in cells. A few letters alone stand on many screens.
    let mut lines = text.lines().rev().filter(|l| !l.trim_start().starts_with('|')).map(|l| bare(&plain(l))).filter(|l| !l.is_empty()).take(4).peekable();
    let Some(first) = lines.peek().cloned() else { return false };
    let l = lines.find(|l| l.chars().count() >= 12).unwrap_or(first);
    let n = l.chars().count();
    screen.contains(&l.chars().skip(n.saturating_sub(32)).collect::<String>())
}

/// `[words](address)` shows only its words.
fn plain(l: &str) -> String {
    let (mut out, mut rest) = (String::new(), l);
    while let Some((a, b)) = rest.split_once("](") {
        let at = a.rfind('[').unwrap_or(a.len());
        out.push_str(&a[..at]);
        out.push_str(a[at..].trim_start_matches('['));
        rest = b.split_once(')').map_or("", |b| b.1);
    }
    out + rest
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stopped_by_a_limit() {
        let dir = std::env::temp_dir().join(format!("gmux-limit-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let f = dir.join("a.jsonl");
        let put = |l: &[&str]| std::fs::write(&f, l.join("\n")).unwrap();
        let (hit, said) = (r#"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"You've hit your session limit"}]}}"#, r#"{"type":"assistant","message":{"content":[{"type":"text","text":"Half of it is there."}]}}"#);
        let run = r#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"./deploy.sh","description":"Deploy the release build"}}]}}"#;
        put(&[said, hit, r#"{"type":"user","isMeta":true,"message":{"content":"x"}}"#, r#"{"type":"system","subtype":"x"}"#]);
        assert!(limited(&f));
        put(&[hit, r#"{"type":"user","message":{"content":"go on"}}"#]);
        assert!(!limited(&f));
        put(&[&hit.replace("rate_limit", "authentication_failed")]);
        assert!(!limited(&f));
        put(&[said, run]);
        assert_eq!((latest(&f, "claude").as_deref(), purpose(&f).as_deref(), limited(&f)), (Some("Half of it is there."), Some("Deploy the release build"), false));
        put(&[run, r#"{"type":"user","message":{"content":"And now the tests"}}"#]);
        assert_eq!(latest(&f, "claude"), None);
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(!limited(&f));
        let s = "• Working on it\n\n■ You've hit your usage\n  limit. Try again at 3:45 PM.\n\n› \n\n  gpt-5 · 80% left";
        assert!(limited_codex(s, false) && !limited_codex(&s.replace("› ", "a\nb\nc\nd\ne\nf\n› "), true) && !limited_codex("› what does it say once you've hit your usage limit", true));
    }

    #[test]
    fn writes_about_limits() {
        let s = "• It now says “You have hit your usage limit” there. Shall I push it?\n\n› \n";
        assert!(!limited_codex(s, false) && limited_codex(s, true));
    }

    #[test]
    fn says_it_in_short() {
        assert_eq!(gist("Done.\n\n## Changes\n\nThe **cart** is kept in `store.ts` now.\n\n```\ncode\n```\n\nShall I [push](https://x.y) it?", false), "Done. The cart is kept in store.ts now.");
        assert_eq!(gist("Done.\n\nMore.\n\nShall I [push](https://x.y) it?", true), "Shall I push it?");
        assert_eq!((gist("```\nx\n```", false), gist(&"ä".repeat(900), false).chars().count()), (String::new(), 320));
    }


    fn line(kind: &str, id: &str, content: Value, more: Value) -> String {
        let mut v = serde_json::json!({ "type": kind, "message": { "id": id, "content": content } });
        v.as_object_mut().unwrap().extend(more.as_object().cloned().unwrap_or_default());
        v.to_string()
    }

    #[test]
    fn claude() {
        let text = |t: &str| serde_json::json!([{ "type": "text", "text": t }]);
        let no = serde_json::json!({});
        let old = line("assistant", "a", text("Earlier?"), no.clone());
        let user = line("user", "", "go".into(), no.clone());
        let all = [old.clone(), user.clone(), line("assistant", "b", text("Done."), no.clone()), line("assistant", "b", text("Shall I push it?"), no.clone()), "{\"type\":\"system\",\"subtype\":\"turn_duration\"}".into(), line("user", "", "x".into(), serde_json::json!({ "isMeta": true }))].join("\n");
        let s = last(&all, "claude").unwrap().unwrap();
        assert_eq!((s.text.as_str(), s.asks), ("Done.\n\nShall I push it?", true));
        // Someone wrote since, or it goes on.
        assert_eq!(last(&format!("{all}\n{user}"), "claude"), Some(None));
        let tool = line("assistant", "c", serde_json::json!([{ "type": "tool_use", "name": "Bash" }]), no.clone());
        assert_eq!(last(&format!("{all}\n{tool}"), "claude"), Some(None));
        // A helper says nothing to the person.
        let helper = line("assistant", "h", text("Which one?"), serde_json::json!({ "isSidechain": true }));
        assert_eq!(last(&format!("{all}\n{helper}"), "claude").unwrap().unwrap().id, s.id);
        assert_eq!(last("", "claude"), None);
        assert_eq!(last("{\"type\":\"assistant\", broken", "claude"), None);
    }

    #[test]
    fn codex() {
        let e = |p: Value| serde_json::json!({ "type": "event_msg", "payload": p }).to_string();
        let done = e(serde_json::json!({ "type": "task_complete", "turn_id": "1", "last_agent_message": "Which of the two?" }));
        assert!(last(&done, "codex").unwrap().unwrap().asks);
        assert_eq!(last(&format!("{done}\n{}", e(serde_json::json!({ "type": "task_started" }))), "codex"), Some(None));
    }

    #[test]
    fn questions() {
        for t in ["Shall I?", "All done.\n\n**Want me to push it?**", "Which one?\n1. this\n2. that", "Do you want (a) or (b)?\n\n- a: fast\n- b: safe", "Shall I release it? The tests are green.", "Mám to nasadit?"] {
            assert!(asks(t), "{t}");
        }
        for t in ["Done.", "Why did it fail? The lock was held.\n\nIt is fixed now.", "```\nreally?\n```", "- one\n- two", "", "See https://example.com/?a=b for more"] {
            assert!(!asks(t), "{t}");
        }
    }

    #[test]
    fn on_the_screen() {
        let screen = "⏺ All tests pass.\n\n  Shall I push it to main and\n  release version two?\n\n✻ Churned\n──────\n❯ \n";
        assert!(shown("All tests pass.\n\nShall I **push** it to [main](https://x.y/main) and release version two?", screen));
        assert!(!shown("All tests pass.\n\nShall I delete the branch and release version two?", screen));
        assert!(!shown("Something else entirely, from another conversation", screen));
        assert!(shown("Done.", "⏺ Done.\n❯ "));
        assert!(!shown("", screen));
    }
}
