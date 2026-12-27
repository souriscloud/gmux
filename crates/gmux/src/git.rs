//! Branch and number of changed files of a folder.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// Only there is git started at all.
pub fn root(dir: &str) -> Option<PathBuf> {
    Path::new(dir).ancestors().find(|p| p.join(".git").exists()).map(PathBuf::from)
}

pub fn look(root: &Path) -> Option<(String, u32)> {
    // A repository can name a program to run as fsmonitor; looking must not run it.
    let o = Command::new("git").args(["--no-optional-locks", "-c", "core.fsmonitor=false", "-C"]).arg(root).args(["status", "--porcelain=v2", "--branch"]).stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    o.status.success().then(|| parse(&String::from_utf8_lossy(&o.stdout)))
}

fn parse(s: &str) -> (String, u32) {
    let (mut branch, mut commit, mut changes) = (String::new(), "", 0);
    for l in s.lines() {
        match l.strip_prefix("# ") {
            None => changes += 1,
            Some(h) => {
                if let Some(b) = h.strip_prefix("branch.head ") {
                    branch = b.into();
                } else if let Some(c) = h.strip_prefix("branch.oid ") {
                    commit = c.get(..7).unwrap_or(c);
                }
            }
        }
    }
    if branch == "(detached)" {
        branch = commit.into();
    }
    (branch, changes)
}

#[test]
fn reads_status() {
    assert_eq!(parse("# branch.oid 0123456789\n# branch.head main\n1 .M N... a\n? b\n"), ("main".into(), 2));
    assert_eq!(parse("# branch.oid 0123456789\n# branch.head (detached)\n"), ("0123456".into(), 0));
    assert_eq!(root("/"), None);
}
