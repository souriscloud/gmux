//! What programs need to work gmux without a person: waiting, events, the
//! app's window, and the same as a tool for agents (`gmux mcp`). Everything
//! goes through the same requests as the app's own.

use crate::client;
use crate::layout::OPTIONS;
use crate::proto::{self, Info, Request, World};
use crate::service::socket_path;
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::io::{self, BufRead, Read, Write};
use std::os::unix::net::UnixStream;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub const GUIDE: &str = "\
gmux for agents
===============

You are probably inside gmux if GMUX_SESSION is set: that is your own session.
Everything a person can do here can be done with this command. <session> is a
number or a name that only one session has. Add --json where it says so and
read that; a failure is one line on stderr and exit code 1.

LOOK
  gmux self                        your own session, as JSON
  gmux ls --json                   every session: state, message, agent, folder, branch,
                                   context, limits, what runs
  gmux get <session> [field]       one of them, or one field of it
  gmux spaces --json               spaces, groups, tabs, splits and options, with their ids
  gmux overview                    all but the private ones, as JSON, with the gist of what
                                   each said last; limited: when its usage limit resets
  gmux text <session> [--last N]   everything it has written, or the last lines
  gmux screen <session> [--json|--ansi]
                                   what is on its screen now; JSON has cursor and size,
                                   ansi has the colours
  gmux find <text>                 lines with this text in all sessions
  gmux events [--session <session>]
                                   one JSON line for everything that changes, until ended

States: idle, working, done, error, and blocked: approval, question, auth.

WORK
  gmux new --agent claude -n api -C ~/work/api        prints the number of the session
  gmux new --agent codex \"fix the login\" -- -m <model>   with its first task, and its own
                                   options after --
  gmux new -n tests -- npm test    a command; also --space, --split <session>, --down
  gmux fork <session> [--down]     a second Claude or Codex beside it that knows the same
                                   conversation; prints its number
  gmux send <session> <text>       types it and presses Return (--no-enter: only types;
                                   - as text reads it from stdin)
  gmux send --wait <session> <text>
                                   and returns when the work is over, with the state
  gmux key <session> ctrl+c up enter shift+tab f5 a
                                   presses keys, one after the other
  gmux wait <session> [--state done,idle] [--text <text>] [--timeout <seconds>]
                                   until it stops working, or is in a state, or shows a
                                   text; prints the state. Exit code 2: time is up
  gmux resize <session> 200x50     only while no window shows it
  gmux rename <session> <name>
  gmux stats [--json]              what gmux itself costs in memory and processor time, now
                                   and by day, and what happened to it
  gmux mark <session>              calls for the person again until they were there
  gmux ended                       sessions that ended lately, as JSON: key, name, cwd, agent
  gmux reopen [key]                brings one back, an agent in its conversation; without a
                                   key the latest; prints its number
  gmux kill <session>…             ends sessions; not all of them, see MANNERS

ARRANGE     gmux edit '<json>'; ids are in `gmux spaces --json`
  {\"op\":\"add_space\",\"name\":\"Work\",\"icon\":\"hammer.fill\",\"color\":\"blue\"}     prints its id
  {\"op\":\"set\",\"id\":7,\"name\":\"…\",\"color\":\"#rrggbb\",\"icon\":\"…\",\"folder\":\"…\",\"collapsed\":true,\"mute\":\"done|all|\"}
  {\"op\":\"set\",\"id\":<tab>,\"private\":true}   blurred in the window until the person unlocks it
  {\"op\":\"env\",\"id\":<space>,\"key\":\"K\",\"value\":\"V\"}        for new sessions in the space
  {\"op\":\"move_space\",\"id\":7,\"to\":0}   {\"op\":\"delete_space\",\"id\":7}
  {\"op\":\"group\",\"tabs\":[1,2],\"name\":\"…\",\"color\":\"…\"}   {\"op\":\"add_group\",\"space\":7,\"name\":\"…\"}   {\"op\":\"ungroup\",\"id\":9}
  {\"op\":\"move\",\"id\":<tab or group>,\"space\":7,\"group\":9,\"at\":0}
  {\"op\":\"join\",\"session\":3,\"with\":4,\"down\":false,\"before\":false}      a split of the two
  {\"op\":\"join_tab\",\"id\":3,\"with\":4,\"down\":true}   {\"op\":\"swap\",\"a\":3,\"b\":4}   {\"op\":\"break\",\"session\":3}
  {\"op\":\"ratio\",\"id\":<split>,\"ratio\":0.6}   {\"op\":\"even\",\"id\":<tab>}
  {\"op\":\"split_to_group\",\"id\":<tab>}   {\"op\":\"group_to_split\",\"id\":<group>}
  gmux option                      features and whether they are on
  gmux option <key> on|off         gmux option history 100000

THE WINDOW   (the app has to run: gmux app open)
  gmux app                         what it shows, as JSON: window, space, tab, session,
                                   palette, dialog, update
  gmux app select <session>        gmux app space <id or name>
  gmux app show [session]          brings it to the front; hide closes the window
  gmux app frame <x> <y> <w> <h>   gmux app sidebar|overview|zoom|fullscreen [on|off]
  gmux app commands [page…]        everything in ⌘K right now, or in one of its pages
  gmux app run <command> [choice…] does it: gmux app run \"Split Right\"
                                   gmux app run Settings… Scrollback 100000
                                   gmux app run \"color pink\"
  gmux app dialog [button]         what a dialog asks; presses a button of it
  `window.number` is for: screencapture -x -l<number> picture.png

OTHER MACHINES
  ssh works as ever, and installs Ghostty's terminfo when it opens a terminal there.
  An agent or shell on a server: gmux new -n web -- ssh -t host, or type ssh into a shell.

THE SERVICE
  gmux status    gmux refresh
  gmux restart    gmux stop        not from inside a session, see MANNERS

QUESTIONS
  gmux ask <session>               what Claude or Codex asks there, as JSON: id, kind, what,
                                   question, choices; fails if it cannot be told apart
  gmux answer <session> <id> <number> [words]
                                   only if that is still asked; for the person, see MANNERS
  gmux said <session>              what Claude or Codex wrote last while it waits, as JSON: id,
                                   text, asks (it ends with a question)
  gmux reply <session> <id> <text> only if it has not gone on since, and nothing unsent stands
                                   in its field

MANNERS
- Sessions belong to a person who may be watching. Do not end, rename or type into
  one you did not start unless that is what you were asked for.
- What waits for an approval, an answer or a password waits for the person. `send`,
  `key` and `answer` refuse it, and --force does not help you, unless the person has
  switched on \"Agents may answer for you\". Do not look for a way around it: say
  which session waits, and for what.
- Ending every session, `gmux stop`, `gmux restart` and quitting the app are refused
  from inside a session: they would end the work of others, and you. The person can
  switch on \"Agents may end everything\".
- Rather `gmux wait` than asking again and again.
";

fn other(m: impl Into<String>) -> io::Error {
    io::Error::other(m.into())
}

fn same(i: &Info, key: &str) -> bool {
    i.id.to_string() == key || i.name == key
}

pub fn info(key: &str) -> io::Result<Info> {
    let mut all = client::ask(&Request::List)?.sessions.unwrap_or_default();
    if let Some(n) = all.iter().position(|i| i.id.to_string() == key) {
        return Ok(all.swap_remove(n));
    }
    all.retain(|i| i.name == key);
    match all.len() {
        1 => Ok(all.remove(0)),
        0 => Err(other(format!("no session {key}"))),
        _ => Err(other(format!("more than one session is called {key}, use its number"))),
    }
}

pub fn print(v: &impl serde::Serialize) -> io::Result<()> {
    println!("{}", serde_json::to_string(v)?);
    Ok(())
}

/// What a program says of itself counts; of a shell that says nothing, whether
/// something runs in it.
fn busy(i: &Info) -> bool {
    i.state == "working" || (i.state == "idle" && i.agent.is_empty() && !i.running.is_empty())
}

pub struct Until {
    pub states: Vec<String>,
    pub text: Option<String>,
    pub limit: Option<Duration>,
}

/// Blocks without asking again and again, but for `text`, which nobody announces.
fn follow(limit: Option<Duration>, mut f: impl FnMut(World) -> io::Result<bool>) -> io::Result<bool> {
    let end = limit.map(|l| Instant::now() + l);
    // The service may be replaced meanwhile.
    'again: loop {
        let mut c = client::connect()?;
        proto::write_frame(&mut c, proto::REQUEST, &serde_json::to_vec(&Request::Watch)?)?;
        let mut body = Vec::new();
        loop {
            let left = end.map(|e| e.saturating_duration_since(Instant::now()));
            if left == Some(Duration::ZERO) {
                return Ok(false);
            }
            c.set_read_timeout(left)?;
            match proto::read_frame(&mut c, &mut body) {
                Ok(Some(proto::SESSIONS)) => {
                    if f(serde_json::from_slice(&body)?)? {
                        return Ok(true);
                    }
                }
                Ok(Some(_)) => {}
                Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => return Ok(false),
                _ => {
                    std::thread::sleep(Duration::from_millis(200));
                    continue 'again;
                }
            }
        }
    }
}

/// Says the state it ended in; exit code 2 if that did not come in time.
pub fn wait(session: &str, u: Until) -> io::Result<i32> {
    let id = info(session)?.id.to_string();
    if let Some(text) = u.text {
        let end = u.limit.map(|l| Instant::now() + l);
        loop {
            let there = client::ask(&Request::Screen { session: id.clone(), ansi: false })?.value.is_some_and(|v| v["text"].as_str().unwrap_or("").contains(&text));
            if there || end.is_some_and(|e| Instant::now() >= e) {
                println!("{}", info(&id).map_or("ended".into(), |i| i.state));
                return Ok(if there { 0 } else { 2 });
            }
            std::thread::sleep(Duration::from_millis(150));
        }
    }
    let blocked = ["approval", "question", "auth"];
    let mut state = String::new();
    let ok = follow(u.limit, |w| {
        let Some(i) = w.sessions.iter().find(|i| same(i, &id)) else {
            state = "ended".into();
            return Ok(true);
        };
        state = i.state.clone();
        Ok(if u.states.is_empty() { !busy(i) } else { u.states.iter().any(|s| *s == i.state || (s == "blocked" && blocked.contains(&i.state.as_str()))) })
    })?;
    println!("{state}");
    // Ended is an answer to "until it stops", but not to "until it is done".
    Ok(if ok && (state != "ended" || u.states.is_empty() || u.states.iter().any(|s| s == "ended")) { 0 } else { 2 })
}

/// After something was typed: until it began and is over again. What is over
/// too quickly to be seen working counts as over after a moment.
pub fn wait_for_work(before: &Info, limit: Option<Duration>) -> io::Result<i32> {
    let id = before.id.to_string();
    let began = follow(Some(limit.unwrap_or(Duration::MAX).min(Duration::from_secs(4))), |w| {
        Ok(w.sessions.iter().find(|i| same(i, &id)).is_none_or(|i| busy(i) || (i.since, &i.state) != (before.since, &before.state)))
    })?;
    if !began {
        eprintln!("gmux: nothing was seen to run; it may have been over at once");
    }
    wait(&id, Until { states: Vec::new(), text: None, limit })
}

/// One line of JSON for everything that is different from before.
pub fn events(only: Option<String>) -> io::Result<()> {
    let only = only.map(|k| info(&k)).transpose()?.map(|i| i.id);
    let mut last: Option<(BTreeMap<u32, Map<String, Value>>, Value, Vec<String>)> = None;
    follow(None, |w| {
        let now: BTreeMap<u32, Map<String, Value>> = w.sessions.iter().filter(|i| only.is_none_or(|o| o == i.id)).filter_map(|i| Some((i.id, serde_json::to_value(i).ok()?.as_object()?.clone()))).collect();
        let layout = serde_json::to_value(&w.layout)?;
        let mut out = Vec::new();
        if let Some((was, arranged, problems)) = &last {
            for (id, i) in &now {
                let Some(old) = was.get(id) else {
                    out.push(json!({ "event": "opened", "id": id, "session": i }));
                    continue;
                };
                let new: Map<_, _> = i.iter().filter(|(k, v)| old.get(*k) != Some(v)).map(|(k, v)| (k.clone(), v.clone())).collect();
                if !new.is_empty() {
                    let old: Map<_, _> = new.keys().filter_map(|k| Some((k.clone(), old.get(k)?.clone()))).collect();
                    out.push(json!({ "event": "changed", "id": id, "name": i["name"], "now": new, "was": old }));
                }
            }
            out.extend(was.iter().filter(|(id, _)| !now.contains_key(id)).map(|(id, i)| json!({ "event": "closed", "id": id, "name": i["name"] })));
            if only.is_none() && *arranged != layout {
                out.push(json!({ "event": "layout", "layout": layout }));
            }
            out.extend(w.problems.iter().filter(|p| only.is_none() && !problems.contains(p)).map(|p| json!({ "event": "problem", "message": p })));
        } else {
            out.push(json!({ "event": "ready", "sessions": now.keys().collect::<Vec<_>>() }));
        }
        let mut to = io::stdout().lock();
        for e in out {
            writeln!(to, "{e}")?;
        }
        to.flush()?;
        last = Some((now, layout, w.problems));
        Ok(false)
    })
    .map(drop)
}

pub fn option(key: Option<String>, value: Option<String>) -> io::Result<()> {
    let l = client::world()?.layout;
    let Some(key) = key else {
        println!("{:<14} {:<7} lines to scroll back", "history", l.lines());
        for (k, what) in OPTIONS {
            println!("{k:<14} {:<7} {what}", if l.on(k) { "on" } else { "off" });
        }
        return Ok(());
    };
    let edit = match (key.as_str(), value.as_deref()) {
        ("history", None) => return print(&l.lines()),
        ("history", Some(n)) => json!({ "op": "history", "lines": n.parse::<usize>().map_err(|_| other("history needs a number of lines"))? }),
        (k, _) if !OPTIONS.iter().any(|(o, _)| *o == k) => return Err(other(format!("no option {k}; `gmux option` lists them"))),
        (k, None) => {
            println!("{}", if l.on(k) { "on" } else { "off" });
            return Ok(());
        }
        (k, Some(v @ ("on" | "off"))) => json!({ "op": "option", "key": k, "on": v == "on" }),
        _ => return Err(other("an option is on or off")),
    };
    client::ask(&Request::Edit { edit: serde_json::from_value(edit)? }).map(drop)
}

/// Asks the app, which listens next to the service's socket while it runs.
pub fn app(args: Vec<String>) -> io::Result<()> {
    let path = socket_path().with_extension("app.sock");
    let mut conn = UnixStream::connect(&path);
    if args.first().is_some_and(|a| a == "open") && conn.is_err() {
        let me = std::env::current_exe()?;
        let bundle = me.ancestors().find(|p| p.extension().is_some_and(|e| e == "app")).ok_or_else(|| other("this gmux is not in an app"))?;
        let mut c = Command::new("/usr/bin/open");
        c.arg("-g");
        if let Some(s) = std::env::var_os("GMUX_SOCKET") {
            c.args(["-n", "--env"]).arg(format!("GMUX_SOCKET={}", s.to_string_lossy()));
        }
        if !c.arg(bundle).status()?.success() {
            return Err(other("the gmux app does not open"));
        }
        for _ in 0..100 {
            std::thread::sleep(Duration::from_millis(100));
            conn = UnixStream::connect(&path);
            if conn.is_ok() {
                break;
            }
        }
    }
    let mut c = conn.map_err(|_| other("the gmux app is not open; `gmux app open` opens it"))?;
    c.set_read_timeout(Some(Duration::from_secs(10)))?;
    let args = if args.first().is_some_and(|a| a == "open") { vec!["state".into()] } else { args };
    proto::write_frame(&mut c, proto::REQUEST, &serde_json::to_vec(&json!({ "args": args }))?)?;
    let mut body = Vec::new();
    match proto::read_frame(&mut c, &mut body) {
        Ok(Some(proto::REPLY)) => {}
        Err(e) if matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut) => return Err(other("the gmux app does not answer")),
        _ => return Err(other("the gmux app closed the connection")),
    }
    let v: Value = serde_json::from_slice(&body)?;
    match v["error"].as_str() {
        Some(e) => Err(other(e)),
        None => print(&v["value"]),
    }
}

/// A server for agents that take tools (Model Context Protocol, over stdin and
/// stdout). One tool with the words of this command, so it can do all of it and
/// costs an agent few words to know about.
pub fn mcp() -> io::Result<()> {
    let me = std::env::current_exe()?;
    let about = format!("Controls gmux, the terminal that runs coding agents and shells in sessions: list, start, read, type into, wait for and arrange sessions, and drive its window. `args` are the arguments of the `gmux` command, one per item, such as [\"ls\",\"--json\"]. Call it with [\"help\",\"agent\"] first; that explains everything.{}", std::env::var("GMUX_SESSION").map_or(String::new(), |s| format!(" Your own session is {s}.")));
    let mut out = io::stdout().lock();
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(q) = serde_json::from_str::<Value>(&line) else {
            writeln!(out, "{}", json!({ "jsonrpc": "2.0", "id": null, "error": { "code": -32700, "message": "not JSON" } }))?;
            out.flush()?;
            continue;
        };
        // Without a number nobody waits for an answer.
        let Some(id) = q.get("id") else { continue };
        let r = match q["method"].as_str().unwrap_or("") {
            "initialize" => Ok(json!({
                "protocolVersion": q["params"]["protocolVersion"].as_str().unwrap_or("2025-06-18"),
                "capabilities": { "tools": {} },
                "serverInfo": { "name": "gmux", "version": env!("CARGO_PKG_VERSION") },
            })),
            "ping" => Ok(json!({})),
            "tools/list" => Ok(json!({ "tools": [{
                "name": "gmux",
                "description": about,
                "inputSchema": { "type": "object", "required": ["args"], "properties": {
                    "args": { "type": "array", "items": { "type": "string" } },
                    "stdin": { "type": "string", "description": "For `send <session> -`" },
                } },
            }] })),
            "tools/call" if q["params"]["name"] == "gmux" => Ok(call(&me, &q["params"]["arguments"])),
            "tools/call" => Err((-32602, "no such tool")),
            _ => Err((-32601, "no such method")),
        };
        let r = match r {
            Ok(v) => json!({ "jsonrpc": "2.0", "id": id, "result": v }),
            Err((code, m)) => json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": m } }),
        };
        writeln!(out, "{r}")?;
        out.flush()?;
    }
    Ok(())
}

fn call(me: &std::path::Path, a: &Value) -> Value {
    let say = |text: String, bad: bool| json!({ "content": [{ "type": "text", "text": text }], "isError": bad });
    let args: Vec<&str> = a["args"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
    // These never end, or are no business of an agent.
    if args.first().is_none_or(|f| ["attach", "watch", "events", "serve", "keep", "mcp", "meter"].contains(f)) {
        return say("this one cannot be used here; [\"wait\", …] waits for a session".into(), true);
    }
    let run = || -> io::Result<(String, bool)> {
        let mut p = Command::new(me).args(&args).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
        if let Some(mut i) = p.stdin.take() {
            let _ = i.write_all(a["stdin"].as_str().unwrap_or("").as_bytes());
        }
        let mut err = p.stderr.take();
        let e = std::thread::spawn(move || {
            let mut b = Vec::new();
            err.as_mut().map(|e| e.read_to_end(&mut b));
            b
        });
        let o = p.wait_with_output()?;
        let mut t = String::from_utf8_lossy(&o.stdout).into_owned();
        t.push_str(&String::from_utf8_lossy(&e.join().unwrap_or_default()));
        if o.status.code() == Some(2) {
            t.push_str("(time was up)");
        }
        Ok((t, o.status.code() == Some(1)))
    };
    run().map_or_else(|e| say(e.to_string(), true), |(t, bad)| say(t, bad))
}
