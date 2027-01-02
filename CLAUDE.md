# gmux

A native Mac terminal for long-running coding agents. A Rust service owns the
sessions and outlives the window; a Swift/AppKit app shows them with Ghostty's
engine. It has to be extremely fast and light, look like a part of macOS, and
never lose a session. What it does for its user: [README.md](README.md), in detail [docs/GUIDE.md](docs/GUIDE.md). How it
works inside, and why: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). What is
open: [docs/TODO.md](docs/TODO.md).

## Never

- Never touch the gmux in use. It runs from `/Applications/gmux.app` with its
  data in `~/.gmux`, probably with real work in it, maybe with you in it. Every
  build you try gets its own `GMUX_SOCKET` in a short temporary path (sockets
  allow about 100 characters). Stop what you started by process id; no `pkill gmux`.
- Never type into a session that waits for an approval, an answer or a password,
  and never weaken the checks that refuse it.
- Never edit the user's own agent settings (`~/.claude`, `~/.codex`, …). What
  gmux needs is passed at the start of a session.
- Never wait for a window, a program, a file or the network while holding a lock
  in the service, or on the main thread of the app.
- What shows a session's title, message or branch reads `world`, never `raw`: private
  tabs depend on it.
- No panics in the service or the keeper: built with `panic = "abort"`, one ends
  the process. Programs outlive a crash of the service, but not of both. No
  `unwrap` on anything that comes from outside.
- What the keeper understands may only be added to: it lives on through updates
  and has to work with every later service. Keep it small.
- Ghostty stays unmodified, and no code is copied from other terminals.
- The repository is public: no names, paths, clients or screens of real work in it, nor
  in commits. Pictures come from `scripts/shots.py`.
- Commit, push and release only when asked. No secrets in the repository;
  `.env` is ignored by git.

## Build and test

```sh
scripts/deps.sh                 # once: Ghostty and Zig, into .deps
scripts/app.sh [target.app]     # build/gmux.app, signed by nobody
cargo test                      # fast, no service
tests/all.sh                    # everything, 3 to 4 minutes; do this before a release
tests/e2e.py check|restart|refresh|stress|measure     # one part of it
tests/careful.py [names]         # what went wrong once: lost keys, sessions, crashes
tests/keep.py [names]            # programs outlive a crash and an update of the service
tests/quit.sh gmux.app          # quitting completely leaves nothing, and all comes back
tests/install.sh gmux.app       # the disk image: installs, updates, ejects itself
tests/control.py [gmux.app]     # everything by program; approvals stay with the person
tests/walk.sh gmux.app          # the app walks through its features by itself
tests/reply.py [names]           # answers to last words, reopen, fork, tasks, with made-up agents
tests/limits.py [names]          # usage limits, the list of all, who asks 1Password
tests/overview.py gmux.app [-v] [folder]   # both in the app, with pictures
tests/cards.py gmux.app [-v]     # cards that come by themselves, their keys, links, text size
tests/glass.py gmux.app [-v]     # see-through terminals: no overlaps, no holes; shows through see-through windows
tests/health.py [gmux.app]       # the record of what gmux costs
tests/focus.py gmux.app          # real key presses over everything, on a Mac nobody uses
tests/bench.py folder            # next to other terminals; opens windows, so on a Mac nobody uses
```

- `tests/e2e.py` and the soak tests use `target/release/gmux`: build it first.
- Tests of the app set `GMUX_TEST`, which keeps its window behind the others and
  its settings apart. It needs a Mac with a screen, not locked.
- Measure `latency` and `measure` alone; the rest can run side by side.
- A window in a test has to be read all the time, as Ghostty does, or it blocks.
- After a run, no `gmux serve` or `gmux keep` of yours may be left, and
  `~/Library/Logs/DiagnosticReports` may hold no new gmux report.
- A change that could leak or block: also `tests/soak.py`, `tests/soak-app.py`
  and `tests/stall.py`. Low points that rise from round to round are a leak.
- A new test has to fail without the fix. Break it on purpose once.
- Put a new build under a new name; macOS refuses a program that was overwritten
  while it ran.

What to expect on an M-series Mac: key to picture 11 ms, 0 % CPU when idle,
about 20 MB for 15 sessions with 20,000 lines each, 110 MB/s of output, 0.2 s for
another service to take over.

## The code

| | |
|---|---|
| `crates/gmux/src/service.rs` | sessions, their threads, requests, restart, silent Claude update |
| `…/keep.rs` | the keeper: starts programs, holds their terminals |
| `…/pipe.rs` | everything that may be blocked by the other side |
| `…/vt.rs` | libghostty-vt: follows the output, writes the replay |
| `…/agents.rs`, `fresh.rs`, `meter.rs` | what is known about Claude, Codex, Cursor, Antigravity |
| `…/status.rs` | working, finished, blocked: where it comes from |
| `…/layout.rs` | spaces, groups, tabs, splits, options; on disk |
| `…/control.rs` | for agents and scripts: guide, waiting, events, options, MCP |
| `…/ssh.rs`, `shell/` | ssh that installs the terminfo |
| `…/skill.rs` | what agents get to know of gmux by themselves |
| `app/Menu.swift` | the menus of a right click |
| `app/Glass.swift` | the look of everything that pops up; `GMUX_TEST=pop` and `help` for pictures |
| `app/Help.swift`, `HelpPages.swift` | help and the shortcuts, which are read from the menus |
| `app/Control.swift` | `gmux app …`: the window and ⌘K without a person |
| `…/client.rs`, `proto.rs`, `main.rs` | connector, frames, command line |
| `app/main.swift` | `Controller`: window, menus, selection |
| `app/Stage.swift`, `TerminalView.swift`, `Ghostty.swift` | splits, one terminal, the engine |
| `app/Sidebar.swift`, `Header.swift`, `State.swift` | list, title bar, signs |
| `app/Palette.swift`, `Commands.swift`, `Typed.swift` | ⌘K: panel, commands, written commands |
| `…/ask.rs` | what Claude or Codex asks, read from its screen and Claude's hook; samples in `crates/gmux/tests/asks` |
| `…/health.rs`, `app/Standstill.swift` | what gmux itself costs, day by day, and what happened to it |
| `…/said.rs` | what Claude or Codex wrote last, and whether it asks |
| `app/Links.swift` | what a click on a path or link opens; never a program |
| `app/Overview.swift` | all sessions at once, by what they need |
| `…/unlock.rs`, `app/Unlock.swift` | which session asks 1Password, and the note beside its window |
| `app/Private.swift` | private tabs: what is hidden, the veil, Touch ID |
| `app/Card.swift`, `Quick.swift` | answer card; quick terminal and the system-wide shortcuts |
| `app/Peek.swift`, `Style.swift`, `MenuBar.swift` | small window and notifications, name and colour, menu bar |
| `app/Service.swift`, `Model.swift` | the app's side of the service |
| `app/Update.swift`, `Install.swift` | the app replaces itself; installs itself from the disk image |
| `app/About.swift` | version, updates as they happen, what is new (`CHANGELOG.md`) |
| `scripts/shots.py` | the pictures for README and website, from made-up sessions |
| `scripts/licences.py` | `app/Licences.txt`; again when Ghostty or a crate changes |
| `scripts/dmg.sh`, `dmg-art.swift` | the disk image and its picture |
| `app/SelfTest.swift` | `GMUX_TEST` modes |

Logic belongs in Rust; the app shows and asks. Whatever can be done with the
mouse can be done in ⌘K, and so by `gmux app run`; what is new in the command line
goes into the guide in `control.rs`, and what a person should know into `HelpPages.swift`; and features can be switched off there (`Commands.swift`).

Style: short names, few helpers, comments only for the reason. Texts for people
are plain and short. Views are made once and changed, not made anew: AppKit keeps
a little of each view that comes and goes. In Rust use `get()` for a copy of
something under a lock; `guard()` inside a larger expression can live longer than
it looks.

## Release

1. Version in `crates/gmux/Cargo.toml` (only the last number goes up, also for new
   features, unless the user says otherwise), then
   `cargo build`, so that `Cargo.lock` follows. What it brings goes into
   `CHANGELOG.md`, for the person who uses it: the app and the release show it.
2. `tests/all.sh`, commit, push `main`.
3. `scripts/release.sh` (`--dry` stops before publishing). It needs the Developer
   ID in the keychain, `gh` signed in as `souriscloud`, and `NOTARYTOOL_PROFILE`
   in `.env`. No CI.

Installed copies find it within six hours, or with *Check for Updates*. The app
is replaced at once if its window is closed. The new app starts its own service,
which takes the sessions over from the old one (from 0.8.1 on).
