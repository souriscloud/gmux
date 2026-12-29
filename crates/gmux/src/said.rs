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
        out.push_str(a);
        rest = b.split_once(')').map_or("", |b| b.1);
    }
    out + rest
}

#[cfg(test)]
mod tests {
    use super::*;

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
