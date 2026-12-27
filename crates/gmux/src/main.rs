mod agents;
mod client;
mod dirs;
mod fresh;
mod git;
mod keep;
mod layout;
mod meter;
mod pipe;
mod proto;
mod service;
mod status;
mod vt;

use proto::Request;
use std::io::{self, Write};

const HELP: &str = "\
gmux new [-n name] [-C folder] [--size COLSxROWS] [command…]
                                            start a session, print its number;
         --agent claude|codex|cursor|agy|shell   in a login shell
         --space <name>, --split <session>, --down say where
gmux attach <session>                       show it in this terminal
gmux ls [--json]                            list sessions
gmux send <session> [--no-enter] [--force] <text>
                                            type into a session; refused while it waits
                                            for an approval or an answer
gmux text <session>                         print its screen and scrollback
gmux find <text>                            lines with this text, in every session
gmux watch                                  print the list on every change
gmux kill <session>… | --all                end sessions
gmux rename <session> <name>
gmux spaces                                 spaces, groups, tabs and splits
gmux edit <json>                            change them, e.g. '{\"op\":\"add_space\",\"name\":\"Work\"}'
gmux dirs                                   folders to start in, recent ones first
gmux status                                 the service: process, version, sessions, memory
gmux refresh                                a new version of Claude for the sessions that wait;
                                            says which were left alone, and why
gmux stop                                   end the service; agents and shells are opened
                                            again when it next starts
gmux restart [--gentle]                     another service, programs go on;
                                            --gentle: only if nothing is in the way
gmux serve                                  run the service (starts by itself)";

fn program_file(pid: i32) -> Option<String> {
    let mut b = vec![0u8; 4096];
    let n = unsafe { libc::proc_pidpath(pid, b.as_mut_ptr() as _, 4096) };
    (n > 0).then(|| String::from_utf8_lossy(&b[..n as usize]).into_owned())
}

/// An agent the way it would run if typed into a new terminal window.
fn login(agent: &str, place: &layout::Place) -> io::Result<Vec<String>> {
    let mut l = client::world()?.layout;
    let mut env: std::collections::BTreeMap<_, _> = std::env::vars().collect();
    env.extend(l.target(place).map(|s| s.env.clone()).unwrap_or_default());
    let dir = service::socket_path();
    let settings = (agent == "claude" && l.on("claude_meter")).then(|| meter::claude_settings(&agents::Homes::new(&env).claude, dir.parent().unwrap_or("/".as_ref())).ok()).flatten();
    agents::command(agent, "", &[], false, settings.as_deref())
}

fn run(mut args: std::vec::IntoIter<String>) -> io::Result<i32> {
    let bad = |m: &str| io::Error::new(io::ErrorKind::InvalidInput, format!("{m}\n\n{HELP}"));
    let first = args.next();
    if ["text", "ls", "find", "watch", "dirs", "spaces", "refresh", "help"].contains(&first.as_deref().unwrap_or("help")) {
        // `gmux text 3 | head` ends quietly, as everywhere.
        unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
    }
    match first.as_deref() {
        Some("serve") => {
            client::stand_alone(c"serve");
            service::run()?
        }
        Some("keep") => {
            // It starts the programs, so macOS asks in its name.
            client::stand_alone(c"keep");
            keep::run()?
        }
        Some("new") => {
            let (mut name, mut cwd, mut command, mut size) = (None, std::env::current_dir()?, Vec::new(), client::size());
            // Started from inside a session: in the same space.
            let mut hold = false;
            let mut agent = None;
            let mut place = layout::Place { near: std::env::var("GMUX_SESSION").ok().and_then(|s| s.parse().ok()), ..Default::default() };
            while let Some(a) = args.next() {
                match a.as_str() {
                    "-n" => name = Some(args.next().ok_or_else(|| bad("-n needs a name"))?),
                    "-C" => {
                        let d = args.next().ok_or_else(|| bad("-C needs a folder"))?;
                        cwd = std::fs::canonicalize(&d).map_err(|e| io::Error::other(if e.kind() == io::ErrorKind::NotFound { format!("the folder {d} is not there") } else { format!("cannot use {d}: {e}") }))?;
                    }
                    "--agent" => agent = Some(args.next().unwrap_or_default()),
                    "--place" => place = serde_json::from_str(&args.next().unwrap_or_default())?,
                    "--space" => {
                        let n = args.next().unwrap_or_default();
                        let l = client::world()?.layout;
                        let s = l.spaces.iter().find(|s| s.name.eq_ignore_ascii_case(&n) || s.id.to_string() == n);
                        place = layout::Place { space: Some(s.ok_or_else(|| bad(&format!("no space {n}")))?.id), ..Default::default() };
                    }
                    "--split" => place.split = Some(args.next().and_then(|s| s.parse().ok()).ok_or_else(|| bad("--split needs a session's number"))?),
                    "--down" => place.down = true,
                    "--size" => {
                        let v = args.next().unwrap_or_default();
                        let (c, r) = v.split_once('x').and_then(|(c, r)| Some((c.parse().ok()?, r.parse().ok()?))).ok_or_else(|| bad("--size needs COLSxROWS"))?;
                        size = proto::Size { cols: c, rows: r, width: 0, height: 0 };
                    }
                    "--" => command.extend(args.by_ref()),
                    _ => {
                        command.push(a);
                        command.extend(args.by_ref());
                    }
                }
            }
            if let Some(a) = agent {
                hold = a != "shell";
                command = login(&a, &place)?;
            }
            if command.is_empty() {
                command = vec![std::env::var("SHELL").unwrap_or("/bin/zsh".into()), "-l".into()];
            }
            // What the terminal around us set for itself must not leak in.
            const OURS: [&str; 6] = ["TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION"];
            let env = std::env::vars().filter(|(k, _)| !k.starts_with("GMUX_") && !OURS.contains(&k.as_str())).collect();
            let cwd = cwd.to_string_lossy().into_owned();
            let r = client::ask(&Request::New { name, command, cwd, env, size, place, hold })?;
            println!("{}", r.id.unwrap_or(0));
        }
        // The app starts every terminal with the same command and names the session in the environment.
        Some("attach") => return client::attach(args.next().or_else(|| std::env::var("GMUX_ATTACH").ok()).ok_or_else(|| bad("which session?"))?),
        Some("ls") => {
            let list = client::ask(&Request::List)?.sessions.unwrap_or_default();
            if args.next().as_deref() == Some("--json") {
                println!("{}", serde_json::to_string(&list)?);
            } else {
                for s in list {
                    let mark = if s.attention { "!" } else if s.attached { "*" } else { " " };
                    println!("{mark} {:>3}  {:<20} {:<9} {:<40} {}", s.id, s.name, s.state, if s.message.is_empty() { &s.title } else { &s.message }, s.cwd);
                }
            }
        }
        Some("send") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let mut rest: Vec<String> = args.collect();
            let (mut enter, mut force) = (true, false);
            while let Some(o) = rest.first().map(String::as_str).filter(|o| ["--no-enter", "--force"].contains(o)) {
                if o == "--force" { force = true } else { enter = false }
                rest.remove(0);
            }
            client::ask(&Request::Send { session, text: rest.join(" "), enter, force })?;
        }
        Some("text") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            println!("{}", client::ask(&Request::Text { session })?.text.unwrap_or_default());
        }
        Some("kill") => {
            let mut sessions: Vec<String> = args.collect();
            if sessions.is_empty() {
                return Err(bad("which session?"));
            }
            if sessions == ["--all"] {
                sessions = client::ask(&Request::List)?.sessions.unwrap_or_default().iter().map(|s| s.id.to_string()).collect();
            }
            client::ask(&Request::Kill { sessions })?;
        }
        Some("seen") => drop(client::ask(&Request::Seen { session: args.next().ok_or_else(|| bad("which session?"))? })?),
        // Claude's status line, in sessions started by gmux.
        Some("meter") => {
            return meter::status_line(|m| {
                if let (Ok(session), Some(_)) = (std::env::var("GMUX_SESSION"), client::service_pid()) {
                    let _ = client::ask(&Request::Meter { session, meter: m });
                }
            })
        }
        Some("rename") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            client::ask(&Request::Rename { session, name: args.collect::<Vec<_>>().join(" ") })?;
        }
        Some("edit") => {
            let edit = serde_json::from_str(&args.next().ok_or_else(|| bad("edit needs JSON"))?)?;
            if let Some(id) = client::ask(&Request::Edit { edit })?.id {
                println!("{id}");
            }
        }
        Some("spaces") => {
            let w = client::world()?;
            let line = |t: &layout::Item, pad: &str| {
                let ids = t.root.as_ref().map(|r| r.sessions()).unwrap_or_default();
                let names = ids.iter().filter_map(|i| w.sessions.iter().find(|s| s.id == *i)).map(|s| format!("{} {}", s.id, s.name)).collect::<Vec<_>>();
                println!("{pad}{}{}", names.join(" | "), if t.name.is_empty() { String::new() } else { format!("  ({})", t.name) });
            };
            for s in &w.layout.spaces {
                println!("{}  [{} {}]", s.name, s.id, s.color);
                for i in &s.items {
                    if i.group {
                        println!("  {}/  [{}]", i.name, i.id);
                        i.tabs.iter().for_each(|t| line(t, "    "));
                    } else {
                        line(i, "  ");
                    }
                }
            }
        }
        Some("find") => {
            for (id, line) in client::ask(&Request::Find { text: args.collect::<Vec<_>>().join(" ") })?.found.unwrap_or_default() {
                println!("{id}\t{line}");
            }
        }
        Some("refresh") => print!("{}", client::ask(&Request::Refresh)?.text.unwrap_or_default()),
        Some("dismiss") => drop(client::ask(&Request::Dismiss)?),
        Some("dirs") => {
            let mut out = io::BufWriter::new(io::stdout().lock());
            for d in dirs::list() {
                writeln!(out, "{d}")?;
            }
            out.flush()?;
        }
        Some("restart") => client::restart(args.next().as_deref() == Some("--gentle"))?,
        Some("stop") => client::stop()?,
        Some("status") => {
            // Never starts the service, only looks.
            let Some(pid) = client::service_pid() else {
                println!("{{}}");
                return Ok(0);
            };
            // The programs that must stay where they are.
            let uses: Vec<String> = [Some(pid), keep::pid()].into_iter().flatten().filter_map(program_file).collect();
            let soon = Some(std::time::Duration::from_secs(1));
            let Ok(list) = client::ask_for(&Request::List, soon) else {
                println!("{}", serde_json::json!({ "pid": pid, "version": "?", "current": true, "sessions": 0, "bytes": 0, "hung": true, "uses": uses }));
                return Ok(0);
            };
            let sessions = list.sessions.unwrap_or_default().len();
            let version = client::ask_for(&Request::Version, soon).ok().and_then(|r| r.text).unwrap_or("older".into());
            // Both processes, that is what sessions cost.
            let bytes: u64 = [Some(pid), keep::pid()].into_iter().flatten().map(|p| {
                let mut u: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
                unsafe { libc::proc_pid_rusage(p, libc::RUSAGE_INFO_V4, &mut u as *mut _ as _) };
                u.ri_phys_footprint
            }).sum();
            println!("{}", serde_json::json!({ "pid": pid, "version": version, "current": version == env!("CARGO_PKG_VERSION"), "sessions": sessions, "bytes": bytes, "uses": uses }));
        }
        Some("watch") => {
            let mut c = client::connect()?;
            proto::write_frame(&mut c, proto::REQUEST, &serde_json::to_vec(&Request::Watch)?)?;
            let mut body = Vec::new();
            while proto::read_frame(&mut c, &mut body)?.is_some() {
                body.push(b'\n');
                io::stdout().write_all(&body)?;
                io::stdout().flush()?;
            }
        }
        Some("help" | "--help" | "-h") | None => println!("{HELP}"),
        Some(other) => return Err(bad(&format!("unknown command {other}"))),
    }
    Ok(0)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(args.into_iter()) {
        Ok(code) => std::process::exit(code),
        Err(e) => {
            { let _ = std::io::Write::write_fmt(&mut std::io::stderr(), format_args!("gmux: {e}\n")); }
            std::process::exit(1);
        }
    }
}
