mod agents;
mod ask;
mod client;
mod control;
mod dirs;
mod fresh;
mod git;
mod health;
mod keep;
mod layout;
mod meter;
mod pipe;
mod proto;
mod said;
mod service;
mod skill;
mod ssh;
mod status;
mod unlock;
mod vt;

use proto::Request;
use std::io::{self, Write};

const HELP: &str = "\
gmux: a terminal for long-running coding agents.
An agent or a script? `gmux help agent` explains everything, in detail.

gmux new [-n name] [-C folder] [--size COLSxROWS] [command…]
                                            start a session, print its number;
         --agent claude|codex|cursor|agy|shell [task] [-- its options]
                                            in a login shell; --prompt <text> is a task too
         --space <name>, --split <session>, --down say where
gmux attach <session>                       show it in this terminal
gmux ls [--json]                            list sessions
gmux get <session> [field]                  one session as JSON; `gmux self`: the one around you
gmux send <session> [--no-enter] [--force] [--wait] <text>
                                            type into a session; refused while it waits
                                            for an approval or an answer; - reads stdin
gmux key <session> [--force] <key>…         press keys: ctrl+c up enter shift+tab f5
gmux ask <session>                          what its agent asks for, as JSON
gmux answer <session> <id> <number> [text]  answer that, unless something else is asked by now
gmux said <session>                         what its agent wrote last, if it waits, as JSON
gmux overview                               every session with its state, its last words and
                                            the limit it waits for, as JSON
gmux reply <session> <id> <text>            answer that, unless it has gone on since
gmux mark <session>                         calls for you again until you were there
gmux ended                                  sessions that ended lately, as JSON
gmux reopen [key]                           bring one back; without a key the latest
gmux fork <session> [--down]                a second Claude or Codex beside it that knows
                                            the same conversation
gmux wait <session> [--state a,b] [--text t] [--timeout secs]
                                            until it stops working, or as said
gmux text <session> [--last N]              print its screen and scrollback
gmux screen <session> [--json|--ansi]       only what is on its screen now
gmux resize <session> COLSxROWS             while no window shows it
gmux find <text>                            lines with this text, in every session
gmux watch                                  print the list on every change
gmux events [--session <session>]           only what changed, a line of JSON each
gmux kill <session>… | --all                end sessions
gmux rename <session> <name>
gmux spaces [--json]                        spaces, groups, tabs and splits
gmux edit <json>                            change them, e.g. '{\"op\":\"add_space\",\"name\":\"Work\"}'
gmux option [key [on|off]]                  features, and to switch them
gmux app [command…]                         the window: what it shows, and everything in ⌘K
gmux ssh …                                  ssh that brings Ghostty's terminfo along; sessions
                                            use it by themselves (--forget: ask all hosts anew)
gmux mcp                                    all of this as a tool for agents, over stdio
gmux skill [install|remove|show]            lets your agents know of gmux by themselves
gmux dismiss                                what went wrong has been read
gmux help agent                             how a program works gmux, in detail
gmux dirs                                   folders to start in, recent ones first
gmux status                                 the service: process, version, sessions, memory
gmux stats [--json]                         what gmux itself costs, now and by day, and what
                                            happened to it
gmux refresh                                a new version of Claude for the sessions that wait;
                                            says which were left alone, and why
gmux stop                                   end the service; agents and shells are opened
                                            again when it next starts; not from inside a session
gmux restart [--gentle]                     another service, programs go on;
                                            --gentle: only if nothing is in the way
gmux serve                                  run the service (starts by itself)";

fn program_file(pid: i32) -> Option<String> {
    let mut b = vec![0u8; 4096];
    let n = unsafe { libc::proc_pidpath(pid, b.as_mut_ptr() as _, 4096) };
    (n > 0).then(|| String::from_utf8_lossy(&b[..n as usize]).into_owned())
}

/// An agent the way it would run if typed into a new terminal window.
fn login(agent: &str, place: &layout::Place, options: &[String], words: &str) -> io::Result<Vec<String>> {
    if agent == "shell" && !(options.is_empty() && words.is_empty()) {
        return Err(io::Error::other("a shell takes no task; leave out --agent to run a command"));
    }
    let mut l = client::world()?.layout;
    let mut env: std::collections::BTreeMap<_, _> = std::env::vars().collect();
    env.extend(l.target(place).map(|s| s.env.clone()).unwrap_or_default());
    let settings = (agent == "claude").then(|| meter::settings(&agents::Homes::new(&env).claude, &l)).flatten();
    agents::first(agent, options, words, settings.as_deref())
}

fn run(mut args: std::vec::IntoIter<String>) -> io::Result<i32> {
    let bad = |m: &str| io::Error::new(io::ErrorKind::InvalidInput, format!("{m}\n\n{HELP}"));
    let first = args.next();
    if ["text", "screen", "ask", "ls", "get", "self", "find", "watch", "events", "option", "dirs", "spaces", "refresh", "help", "said", "ended", "stats", "overview"].contains(&first.as_deref().unwrap_or("help")) {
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
            let (mut agent, mut words, mut plain) = (None, None, 0);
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
                    "--split" => place.split = Some(control::info(&args.next().ok_or_else(|| bad("--split needs a session"))?)?.id),
                    "--prompt" => words = Some(args.next().ok_or_else(|| bad("--prompt needs a text"))?),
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
                        // Up to the dashes it is a task, if this is for an agent.
                        plain = command.iter().position(|c| c == "--").unwrap_or(command.len());
                    }
                }
            }
            if let Some(a) = agent {
                hold = a != "shell";
                let mut options = command.split_off(plain);
                options.drain(..usize::from(options.first().is_some_and(|o| o == "--")));
                if command.first().is_some_and(|c| c.starts_with('-')) {
                    return Err(bad(&format!("{} is not for gmux; what is for the agent goes after --", command[0])));
                }
                if words.is_some() && !command.is_empty() {
                    return Err(bad("the task is there twice"));
                }
                command = login(&a, &place, &options, &words.unwrap_or_else(|| command.join(" ")))?;
            } else if words.is_some() {
                return Err(bad("--prompt needs --agent"));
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
            let (mut enter, mut force, mut wait) = (true, false, false);
            let mut session = session;
            // Before the session or after it.
            loop {
                match session.as_str() {
                    "--no-enter" => enter = false,
                    "--force" => force = true,
                    "--wait" => wait = true,
                    _ => break,
                }
                session = if rest.is_empty() { return Err(bad("which session?")) } else { rest.remove(0) };
            }
            while let Some(o) = rest.first().map(String::as_str).filter(|o| ["--no-enter", "--force", "--wait"].contains(o)) {
                match o {
                    "--force" => force = true,
                    "--wait" => wait = true,
                    _ => enter = false,
                }
                rest.remove(0);
            }
            let mut text = rest.join(" ");
            if text == "-" {
                text.clear();
                io::Read::read_to_string(&mut io::stdin(), &mut text)?;
                text.truncate(text.trim_end_matches('\n').len());
            }
            let before = if wait { Some(control::info(&session)?) } else { None };
            client::ask(&Request::Send { session, text, enter, force })?;
            if let Some(b) = before {
                return control::wait_for_work(&b, None);
            }
        }
        Some("text") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let text = client::ask(&Request::Text { session })?.text.unwrap_or_default();
            match args.next().as_deref() {
                Some("--last") => {
                    let n: usize = args.next().and_then(|n| n.parse().ok()).ok_or_else(|| bad("--last needs a number"))?;
                    let all: Vec<&str> = text.trim_end().lines().collect();
                    println!("{}", all[all.len().saturating_sub(n)..].join("\n"));
                }
                Some(o) => return Err(bad(&format!("unknown option {o}"))),
                None => println!("{text}"),
            }
        }
        Some("screen") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let how = args.next();
            let v = client::ask(&Request::Screen { session, ansi: how.as_deref() == Some("--ansi") })?.value.unwrap_or_default();
            if how.as_deref() == Some("--json") { control::print(&v)? } else { println!("{}", v["text"].as_str().unwrap_or("")) }
        }
        Some("ask") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            match client::ask(&Request::Ask { session })?.value {
                Some(v) => control::print(&v)?,
                None => return Err(bad("nothing is asked that can be told apart; see `gmux screen`")),
            }
        }
        Some("answer") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let id = args.next().ok_or_else(|| bad("the answer to what? `gmux ask` prints an id"))?;
            let choice = args.next().and_then(|n| n.parse().ok()).ok_or_else(|| bad("which answer? a number"))?;
            client::ask(&Request::Answer { session, id, choice, text: args.collect::<Vec<_>>().join(" ") })?;
        }
        Some("said") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            match client::ask(&Request::Said { session })?.value {
                Some(v) => control::print(&v)?,
                None => return Err(io::Error::other("it does not wait with a message on its screen")),
            }
        }
        Some("overview") => control::print(&client::ask(&Request::Overview)?.value.unwrap_or_default())?,
        Some("reply") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let id = args.next().ok_or_else(|| bad("the reply to what? `gmux said` prints an id"))?;
            client::ask(&Request::Reply { session, id, text: args.collect::<Vec<_>>().join(" ") })?;
        }
        Some("mark") => drop(client::ask(&Request::Mark { session: args.next().ok_or_else(|| bad("which session?"))? })?),
        Some("stats") => {
            let v = client::ask(&Request::Stats)?.value.unwrap_or_default();
            if args.next().as_deref() == Some("--json") { control::print(&v)? } else { print!("{}", health::show(&v)) }
        }
        Some("ended") => control::print(&client::ask(&Request::Ended)?.value.unwrap_or_default())?,
        Some("reopen") => {
            let key = args.next().map(|k| k.parse().map_err(|_| bad("reopen needs a key from `gmux ended`, or nothing"))).transpose()?;
            println!("{}", client::ask(&Request::Reopen { key })?.id.unwrap_or(0));
        }
        Some("fork") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            println!("{}", client::ask(&Request::Fork { session, down: args.next().as_deref() == Some("--down") })?.id.unwrap_or(0));
        }
        Some("key") => {
            let mut keys: Vec<String> = args.collect();
            let force = keys.iter().take(2).position(|k| k == "--force").map(|i| keys.remove(i)).is_some();
            if keys.is_empty() {
                return Err(bad("which session?"));
            }
            let session = keys.remove(0);
            if keys.is_empty() {
                return Err(bad("which key?"));
            }
            client::ask(&Request::Keys { session, keys, force })?;
        }
        Some("wait") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let mut u = control::Until { states: Vec::new(), text: None, limit: None };
            while let Some(a) = args.next() {
                let v = args.next().ok_or_else(|| bad(&format!("{a} needs something")))?;
                match a.as_str() {
                    "--state" => {
                        u.states = v.split(',').map(|s| s.trim().to_lowercase()).collect();
                        const ALL: [&str; 9] = ["idle", "working", "done", "error", "approval", "question", "auth", "blocked", "ended"];
                        if let Some(x) = u.states.iter().find(|s| !ALL.contains(&s.as_str())) {
                            return Err(bad(&format!("no state {x}; there are {}", ALL.join(", "))));
                        }
                    }
                    "--text" => u.text = Some(v),
                    "--timeout" => u.limit = Some(v.parse().ok().and_then(|s| std::time::Duration::try_from_secs_f64(s).ok()).ok_or_else(|| bad("--timeout needs seconds"))?),
                    _ => return Err(bad(&format!("unknown option {a}"))),
                }
            }
            return control::wait(&session, u);
        }
        Some(which @ ("get" | "self")) => {
            let key = if which == "get" { args.next().ok_or_else(|| bad("which session?"))? } else { std::env::var("GMUX_SESSION").map_err(|_| io::Error::other("this does not run in a gmux session"))? };
            let v = serde_json::to_value(control::info(&key)?)?;
            match args.next() {
                None => control::print(&v)?,
                Some(f) => match v.get(&f) {
                    Some(serde_json::Value::String(s)) => println!("{s}"),
                    Some(x) => println!("{x}"),
                    None => return Err(io::Error::other(format!("no field {f}; there are {}", v.as_object().map(|o| o.keys().cloned().collect::<Vec<_>>().join(", ")).unwrap_or_default()))),
                },
            }
        }
        Some("resize") => {
            let session = args.next().ok_or_else(|| bad("which session?"))?;
            let v = args.next().unwrap_or_default();
            let (cols, rows) = v.split_once('x').and_then(|(c, r)| Some((c.parse().ok()?, r.parse().ok()?))).ok_or_else(|| bad("resize needs COLSxROWS"))?;
            client::ask(&Request::Resize { session, size: proto::Size { cols, rows, width: 0, height: 0 } })?;
        }
        Some("events") => {
            let only = if args.next().as_deref() == Some("--session") { Some(args.next().ok_or_else(|| bad("which session?"))?) } else { None };
            control::events(only)?;
        }
        Some("option") => control::option(args.next(), args.next())?,
        Some("app") => control::app(args.collect())?,
        Some("mcp") => control::mcp()?,
        Some("skill") => skill::run(args.next().as_deref())?,
        Some("ssh") => return ssh::run(args.collect()),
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
        // Claude's hook. Whatever happens, it says nothing: Claude then asks.
        Some("asks") => {
            let mut b = Vec::new();
            let _ = io::Read::read_to_end(&mut io::Read::take(io::stdin(), 4 << 20), &mut b);
            let v: serde_json::Value = serde_json::from_slice(&b).unwrap_or_default();
            if let (Ok(session), Some(tool), Some(_)) = (std::env::var("GMUX_SESSION"), v["tool_name"].as_str(), client::service_pid()) {
                let _ = client::ask(&Request::Asks { session, tool: tool.into(), input: v["tool_input"].clone() });
            }
        }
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
            if args.next().as_deref() == Some("--json") {
                control::print(&w.layout)?;
                return Ok(0);
            }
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
        Some("restart") => {
            client::may_stop()?;
            client::restart(args.next().as_deref() == Some("--gentle"))?;
        }
        Some("stop") => {
            client::may_stop()?;
            client::stop()?;
        }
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
        Some("help" | "--help" | "-h") | None => println!("{}", if args.next().is_some_and(|a| a.starts_with("agent")) { control::GUIDE } else { HELP }),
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
