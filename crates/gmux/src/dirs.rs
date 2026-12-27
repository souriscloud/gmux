//! Folders worth starting in: the ones used lately, then projects (folders
//! with a repository) and what lies near the top of the home folder.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

const RECENT: usize = 200;
const SKIP: [&str; 12] =
    ["node_modules", "target", "build", "dist", "vendor", "Library", "Applications", "Pods", "venv", "__pycache__", "Pictures", "Music"];

fn file() -> PathBuf {
    crate::service::socket_path().with_file_name("recent")
}

fn recent() -> Vec<String> {
    fs::read_to_string(file()).unwrap_or_default().lines().map(str::to_string).collect()
}

/// Puts a folder at the top of the recent ones.
pub fn remember(dir: &str) {
    let mut all = recent();
    all.retain(|d| d != dir);
    all.insert(0, dir.to_string());
    all.truncate(RECENT);
    let _ = fs::write(file(), all.join("\n") + "\n");
}

fn scan(dir: &Path, depth: usize, projects: &mut Vec<String>, others: &mut Vec<String>) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    let mut below = Vec::new();
    for e in entries.flatten() {
        let name = e.file_name();
        let name = name.to_string_lossy();
        // Links are not followed, so there are no loops.
        if !name.starts_with('.') && !SKIP.contains(&&*name) && e.file_type().is_ok_and(|t| t.is_dir()) {
            below.push(e.path());
        }
    }
    below.sort();
    for d in below {
        let text = d.to_string_lossy().into_owned();
        // `.git` is a file in a worktree.
        let project = d.join(".git").exists();
        if project {
            projects.push(text);
        } else if depth <= 3 {
            others.push(text);
        }
        if depth < if project { 4 } else { 5 } {
            scan(&d, depth + 1, projects, others);
        }
    }
}

pub fn list() -> Vec<String> {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let (mut projects, mut others) = (Vec::new(), Vec::new());
    // Asking macOS for these would pop up a permission question.
    let private = ["Desktop", "Documents", "Downloads", "Movies", "Public", "Parallels"];
    for e in fs::read_dir(&home).into_iter().flatten().flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') || SKIP.contains(&&*name) || !e.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        others.push(e.path().to_string_lossy().into_owned());
        if !private.contains(&&*name) {
            scan(&e.path(), 2, &mut projects, &mut others);
        }
    }
    let mut seen = HashSet::new();
    recent()
        .into_iter()
        .filter(|d| Path::new(d).is_dir())
        .chain(projects)
        .chain([home.to_string_lossy().into_owned()])
        .chain(others)
        .filter(|d| seen.insert(d.clone()))
        .collect()
}
