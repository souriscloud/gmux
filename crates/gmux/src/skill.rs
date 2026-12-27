//! `gmux skill`: lets agents know by themselves what gmux is. A small file where
//! they look for skills, that sends them to `gmux help agent`; so what they read
//! belongs to the gmux that runs, however old the file is. Only when asked to.

use crate::agents::Homes;
use std::io;
use std::path::{Path, PathBuf};

const MARK: &str = "<!-- written by gmux; `gmux skill remove` takes it away -->";

fn text(gmux: &str) -> String {
    format!(
        "---
name: gmux
description: Control gmux, the terminal app this agent may be running in. Use when the user mentions gmux, or when GMUX_SESSION is set and the task involves other terminal sessions or agents: start, list, read, type into or wait for them, arrange splits, tabs, groups and spaces, run something side by side or in the background where the user can watch, or drive the gmux window.
---
{MARK}

# gmux

A Mac terminal for long-running coding agents. Everything in it can be done with the
`gmux` command. If GMUX_SESSION is set you are inside, and that is your own session.

1. Run `gmux help agent` first. It explains every command, and fits the installed version.
   If `gmux` is not found, it is `{gmux}`.
2. `gmux self` is you, `gmux ls --json` is everybody, `gmux spaces --json` how it is arranged.
3. Typical: `gmux new --agent claude -n api -C ~/work/api --split $GMUX_SESSION`,
   `gmux send --wait api \"run the tests\"`, `gmux text api --last 40`.

Sessions belong to the user. Do not end, rename or type into those you did not start
unless asked, and never answer an approval, a question or a password for the user.
"
    )
}

/// Who reads it, and the folder of skills; only of those that are used here.
fn places() -> Vec<(&'static str, PathBuf)> {
    let env = std::env::vars().collect();
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let mut all = Vec::new();
    let claude = PathBuf::from(&Homes::new(&env).claude);
    if claude.is_dir() {
        all.push(("Claude", claude.join("skills")));
    }
    let shared: Vec<_> = [("Codex", ".codex"), ("Antigravity", ".gemini")].into_iter().filter(|(_, d)| home.join(d).is_dir()).map(|(n, _)| n).collect();
    match shared[..] {
        [_, _] => all.push(("Codex and Antigravity", home.join(".agents/skills"))),
        [one] => all.push((one, home.join(".agents/skills"))),
        _ => {}
    }
    if home.join(".cursor").is_dir() {
        all.push(("Cursor", home.join(".cursor/skills")));
    }
    all
}

/// Ours, somebody else's by the same name, or none.
fn there(f: &Path) -> Option<bool> {
    match std::fs::read_to_string(f) {
        Ok(t) => Some(t.contains(MARK)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        Err(_) => Some(false),
    }
}

pub fn run(what: Option<&str>) -> io::Result<()> {
    let all = places();
    if all.is_empty() {
        return Err(io::Error::other("no agent has its folder here yet"));
    }
    let me = std::env::current_exe()?;
    for (who, dir) in &all {
        let dir = dir.join("gmux");
        let f = dir.join("SKILL.md");
        let ours = there(&f);
        match what {
            Some("show") => return Ok(print!("{}", text(&me.to_string_lossy()))),
            Some("install") if ours != Some(false) => {
                std::fs::create_dir_all(&dir)?;
                let tmp = dir.join(".SKILL.md.new");
                std::fs::write(&tmp, text(&me.to_string_lossy()))?;
                std::fs::rename(&tmp, &f)?;
            }
            Some("remove") if ours == Some(true) => {
                std::fs::remove_file(&f)?;
                // Only if nothing of anybody is left in it.
                let _ = std::fs::remove_dir(&dir);
            }
            None | Some("install" | "remove") => {}
            Some(x) => return Err(io::Error::other(format!("gmux skill {x}? There are install, remove and show"))),
        }
        println!("{who}: {}", match there(&f) {
            Some(true) => "knows gmux",
            Some(false) => "has another skill named gmux, which stays as it is",
            None => "does not know gmux yet",
        });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn fits_every_agent() {
        let t = super::text("/x/gmux");
        let d = t.lines().find_map(|l| l.strip_prefix("description: ")).unwrap();
        assert!(t.starts_with("---\nname: gmux\n") && d.len() <= 1024 && !d[8..].contains(": GMUX") && t.contains(super::MARK), "{}", d.len());
    }
}
