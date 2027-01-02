# How gmux works

```
gmux.app (Swift)                               gmux serve (Rust)
  window ── Ghostty surface ── gmux attach ──┐
  window ── Ghostty surface ── gmux attach ──┤ socket  ── session: pty + libghostty-vt
  sidebar, header, ⌘K ── "watch" ────────────┤         ── session: pty + libghostty-vt
  changes ── gmux <command> ─────────────────┘         ── layout, limits, problems
                                               gmux keep (Rust)
                                                 starts the programs, holds each pty
```

## Socket

`~/.gmux/gmux.sock`, folder 0700, socket 0600, and the other side must be the same
user. A frame is kind (u8), length (u32, little endian), body. Requests and lists
are JSON, terminal bytes are raw. See `proto.rs`. Any program of the same user can
control sessions; that is the boundary, as for any terminal.

## Service

One thread per session reads its terminal (`pump`): the window gets the bytes
first, then the emulator, then the state is looked at. Others block on their
descriptors, so an idle service uses no CPU.

**History.** `Layout::lines` lines per session, 50,000 unless set. What nobody has
looked at for two seconds is packed by the emulator to about a tenth (`pack`), a
step of 0.2 ms at a time. Reading unpacks it again, so what is asked often, such as
whether an agent's field is empty, reads the screen only (`Terminal::screen`).
macOS keeps large freed blocks for later and counts them as ours, more with every
long history that is read; `MallocLargeCache=0`, set in `stand_alone`, stops that.

**Locks.** Held for a moment and never while waiting for someone else.
- `screen` is the emulator and the window. Lists do not take it, they read `face`.
- Order where two are needed: `screen`, `renewal`, `status`. Under the global
  `state()` only a session's `name` may be taken, and never the other way round.
- Output to a window goes through `pipe::Window`: written at once if there is
  room, else queued, at most about 1 MB; then only that session's program waits. A
  window that takes nothing for a minute is given up, and the app opens it again.
- Lists go through `pipe::Watcher`: only the newest counts.
- Terminals never block; `pipe::put` types at the pace the program reads.

**Files** next to the socket: `gmux.layout.json` with a last good `backup`,
`gmux.sessions.json` (what to open again) with a `backup` from the last start,
`recent` (folders),
`claude-settings.json` (the status line for sessions started here). Written
to a new file, flushed and renamed. A damaged one becomes `*.damaged-<time>`.
While sessions are being opened again nothing is written, so a service killed at
that moment forgets none. One that could not be opened stays on the list.

**Permissions.** macOS asks in the name of the "responsible" program. Keeper and
service declare themselves responsible (`client::stand_alone`) and carry the identifier of
the app, so what is granted to gmux holds for all sessions, with or without the
app. macOS checks a running program against its file, so an update keeps the
replaced app in `~/.gmux/replaced` as long as a keeper or service from it runs
(`uses` in `gmux status`).

**Links on huge screens.** Ghostty 1.4.0 ends the whole process ("increaseCapacity
OutOfSpace") when a very large screen fills with wide characters inside a link.
Above 30,000 cells `Links` turns the link sequence into an unknown one, in what
the window gets too. Sizes are limited to 1000x500.

**Programs get only their own terminal.** Everything above 2 is closed between
fork and exec, as another thread may just be opening one.

## Keeper (`keep.rs`)

A second small process is the parent of all programs and holds a copy of every
terminal. It reads nothing from them. The service asks it over `gmux.keep.sock` to
start a program and gets the terminal as a file (`SCM_RIGHTS`). With each session it
leaves a note (`Held`: name, variables, state, conversation, …) and the last picture
of the screen, taken when the output pauses, at most every five seconds otherwise.
Both exist in memory only.

- **The service crashes:** the keeper starts it again after 0.3 s (later and later if
  that happens again and again). It takes every session with its note, so an approval
  is still an approval, shows the last picture and changes the size for a moment, which
  makes programs draw themselves. What was above the screen is gone in the service,
  but a window that was open still has it. The person is told.
- **Another version takes over** (`gmux restart`, `hand_over`): windows are asked to
  keep what is typed and confirm that everything before is sent (`PAUSE`, `PAUSED`);
  a gate stops all readers between two pieces of output, and changes of size; notes and whole histories go
  to the keeper; the service leaves without a word to the programs. The next one has
  full-screen programs draw themselves again (`redraw`), as after a change of size. Nothing is lost,
  and if something is in the way nothing happens and it says what.
- **It is told to stop:** the moment is written down (`*.stopped`). A takeover starts two
  services, and the one left over waits half a second for the lock; a service that was
  started before that moment does not come up.
- **`gmux attach` reconnects** by itself in both cases. If the session has another
  program than before, what was typed meanwhile is thrown away.
- **The keeper dies:** the service has the terminals too, starts another keeper and
  gives them to it. Exit codes of those programs are unknown from then on.
- **Both are gone:** as after a reboot, see "Opening again".
- `gmux stop` and SIGTERM to the service end the programs; SIGTERM to the keeper
  alone does not.

A keeper lives on through updates while it holds something, so old keepers meet new
services and the other way round. `Held` and the messages only ever gain fields. A
picture is given out once, so one that brings the service down does so once.

The first note travels with the request to start the program, so there is no moment
in which the keeper holds a program without knowing whose it is.

## What it costs (`health.rs`)

The thread that wakes once a minute anyway writes a line every five minutes: footprint,
processor time and wakeups of service, keeper, app and connectors, bytes of output, and
standstills. The app is known by its connection to the list. Time the Mac slept does not
count. `Standstill.swift` measures each turn of the main thread, without a timer, and
tells the service of those over 250 ms. The log has fixed words and numbers only; a
trouble is written as the line of source it came from, as its text can have a name in it.

## Who has the keyboard

`Card.takes` sees each key before the window it goes to. Over another pop-up (`Frame`) a
card takes its ⌘ shortcuts, over the main window only ⌘Y, and never what is typed. For
0.6 s after a card came a key still means what was there before, and the repeats of a key
it took are dropped, or a held ⌘W would go on to end a session. `Card.before` is the window
that gets the keyboard back.

## By program (`control.rs`, `Control.swift`)

`gmux` in a session's PATH, last, so it hides nothing. Sessions and their order go
through the service; the window has a socket of its own, `gmux.app.sock`, with the
same frames, that works while the app runs. `gmux app run` walks the pages of ⌘K by
title, so a new command there can be used by program without more work. It is done on
the main run loop, not the main queue, which stands still while a dialog is open.

Keys are made by Ghostty's own encoder with the modes of that terminal, so they are
what the window would send. `wait` and `events` sit on the same list as the app
(`Watch`) and cost nothing while nothing happens; only waiting for a text looks again
and again.

**Who asks.** For typing the service looks up the process at the other end of the
socket and its parents. If one of them is a session's program, approvals, questions
and passwords are refused whatever is said (`may_type`), as is switching on the option
that allows it, here and through ⌘K, and typing through `gmux attach`. It guards
against an agent that is too eager. One that wants to get around it can, as it runs as
the same user.

Ending every session, stopping, restarting and quitting are refused in the same way
(`may_stop`, option `agents_end`): in the service for `kill` and `hand_over`, in the
command line before it sends a signal, and in the app for ⌘K and its dialogs. If the
service hangs, the command line looks for the keeper among its own parents. What asks
from a session of another service, such as a test inside gmux, is not inside this one.

## What terminal this is (`identify` in `service.rs`, `ssh.rs`, `shell/`)

Sessions are `TERM=xterm-256color`, because TERM travels (ssh, sudo, containers) and its
meaning does not. TERMINFO leads to our own entry by that name with everything Ghostty
can do, made in `app.sh`. For ssh there is more: `shell/` defines an `ssh` function that
calls `gmux ssh`. fish finds it through XDG_DATA_DIRS and zsh through ZDOTDIR, both put
back at once; bash gets an exported function. The first time `gmux ssh` logs in with a
connection to share, installs `xterm-ghostty` over it and opens the session on it; what
came of it is in `ssh.json`, together with a hash of the host key, so that a new machine
by an old name is asked again. After that it only sets TERM and becomes `ssh`.
Everything without a terminal goes straight to ssh.

## State of a session

From the best source there is: OSC 7501 from the program itself; else OSC 9;4
progress, notifications, the bell, the title's spinner, and the shell's OSC 133
marks. `status.rs` has the order and what clears what.

## Opening again

Agents come back with their own resume option in the same conversation, shells in
their folder, other commands only as a note. The number of the conversation:

- Claude: `~/.claude/sessions/<pid>.json`, for any process of the group in front.
- Codex: the newest matching file in its sessions folder; one that another session
  uses is not taken.
- Cursor, Antigravity: see `agents.rs`.

`CLAUDE_CONFIG_DIR` and the like are respected.

## Silent Claude update (`fresh.rs`, `Session::renew`)

The installed version is the target of `~/.local/bin/claude`, the running one is in
the session file. If they differ and nothing can get lost, the picture is held
(`flags.still`), SIGTERM ends Claude, the new one resumes, the window gets one new
picture, and held keys follow in order. Three ways, by how it was started: the
session's own program, a command given at the start, or typed into a shell.

Facts found by trying, version 2.1.35x, undocumented and able to change:

- The session file has `status` (`idle`, `busy`, `shell`), `version`, `startedAt`.
- SIGTERM ends it cleanly within a second or so.
- `--resume` restores conversation, model, name, permission mode (not bypass),
  scheduled tasks and goal. It does not restore `--add-dir`, `--mcp-config`,
  `--settings`, plugin folders, tool flags, background shells and monitors. So the
  start options are given again, and sessions with the rest are left alone.
- Transcript lines also list the tools there are. Only a `tool_use` in an
  assistant's line is a use.

What a shell does after Claude ends must not happen because of an update: `claude;
deploy`, a script, or `X=1 claude`, whose variable would be lost. gmux knows how it
started what it put together itself; for the rest it reads the line it was typed on
(`fresh::typed_alone`), and anything unclear counts as no.

Held keys are delivered only if the same conversation is back with a field to write
in. Else they are named in the message, as a shell would run them. `gmux send` waits
for the end of an update. A draft counts as gone only after a plain Return outside
of a question (`Draft`).

When in doubt a session is left alone, and `gmux refresh` says why.

## App

`Controller` holds what is shown; every change goes to the service and comes back
as a new list, so there is one truth. `Stage` keeps a few terminals alive (most
recent first, all but one of the hidden for three minutes) and frees the rest; the
service replays them. A new terminal stays
invisible until its picture is complete, which `gmux attach` says with the title
`gmux:ready`. A terminal that goes by itself is opened again (`mend`) unless
another window has it. A session is in one place at a time: while it is in the
small window or the quick terminal its tab has a gap, and choosing the tab brings
it back.

A click on a path (`Links.swift`) is always taken from Ghostty, which would give what
nobody takes to `open`, and that starts scripts and programs.

## Private tabs (`Private.swift`)

`private` is kept with the tab in the layout, and whatever it is split or joined with
becomes private too. Which one is open is only known to the app, and forgotten when
another tab is shown, the window closes or hides, or the Mac sleeps or locks. The app
keeps the list as it came in `raw`, and everything else reads `world`, where sessions in
a locked tab have no title, message or branch: a new place that shows them needs no
care. The veil comes before the terminal and goes only when another picture is there,
and a terminal below it takes no keyboard. Cards and the small window, which come over
other apps, are never used for private tabs. It is against eyes. `gmux text` reads on.

## Questions of agents

`ask.rs` reads the prompt from the agent's own screen: numbered answers, the
question, and what it is about. What is longer than the screen comes from Claude's
`PermissionRequest` hook (`gmux asks`, in the settings file that sessions started
here get); it prints nothing, so Claude asks as always. A prompt that is cut off
and has no matching hook, hides characters or looks unusual is no `Ask` at all, and
the terminal is shown instead: a card must never say less than the prompt.

An answer names the id of its question, a fingerprint of all that was shown. The
service reads the screen again right before it presses the digit, and takes each
question once. New Claude or Codex versions may draw differently: save the screen
into `crates/gmux/tests/asks` and add a test.

`said.rs` does the same for last words. They are read from Claude's transcript or
Codex's session file, once each time it stops, and only if nothing came after them and
their end is on the screen. `asks` says that they end with a question. A reply (`Reply`)
is refused if there are other last words by now, a menu is open, or the field holds
something unsent; what Claude suggests there itself, in faint letters, is not that.

In the app `Notifier` finds what is new, and `Controller.calls` decides who gets a card.
Whether gmux is in front only decides where it comes and whether there is a sound or a
notification. `tests/cards.py` therefore lets everything come through the service's
list: offering a card by hand in a test once hid that none ever came.

## Usage limits

Claude notes a stop at a limit as an error line in its transcript, Codex only says it on its
screen; when it resets is known from `meter.rs`. `Session.cut` holds that until it works
again. It is not its own state, as to everything else the session has simply stopped.
Claude (2.1.234 and later) waits and goes on by itself, which ends with its process, so
`replaceable` refuses. Where it does not, `go_on` types, if the option is on: by the clock,
after a grace, through `send` and with the same look at the field as a reply.

## Who asks 1Password (`unlock.rs`, `Unlock.swift`)

`op` has nothing to tell it by, but it waits as a child of its session as long as the window
is there. So while an agent works, and only then, the service looks four times a second for
new processes of that name and walks up to the session. An `ssh` may ask as well or not; it
counts only if nobody else does. Of the arguments only verbs and `op://` get out. The app
looks for 1Password's window (above layer 0) only while somebody asks, and shows nothing
without it. Its prompts often last just two or three seconds.

## Overview (`Overview.swift`)

It lies over the stage, which keeps its terminals but gets no keyboard (`Stage.away`), and
nothing behind it counts as seen. What was said last comes from the service in one request
(`Overview`), without private tabs; the rest is what the list knows anyway.

Never run a modal alert from a block of the main queue: the list, the menu bar and
notifications stand still until it is answered. Use `tell`.

## Learned the hard way

- Any Finder mark on the app, such as a hidden extension set by a disk image tool,
  fails the strict signature check, and the app would never update itself.
- `panic = "abort"`: also `eprintln!` panics when stderr is closed.
- macOS waits on a local socket in spite of `MSG_DONTWAIT`; the socket itself has
  to be non-blocking.
- The default limit is 256 open files. The service raises it for itself and gives
  the programs the usual one.
- `heap` and `leaks` stop the app while they look; with a big one for seconds.
- A thread that never ends needs its own `autoreleasepool` per round.
- What `applicationDidFinishLaunching` uses must exist before the window becomes
  key, or it crashes at launch, but only outside of tests.
