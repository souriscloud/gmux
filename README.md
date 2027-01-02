# gmux

**A native Mac terminal for coding agents that run for hours.** Claude Code, Codex,
Cursor and Antigravity side by side, in sessions that go on when the window closes, the
app updates or something crashes. You see at a glance who works, who is done and who
waits for you, and answer from whatever app you are in.

![Public beta](https://img.shields.io/badge/public-beta-orange) ![macOS 26](https://img.shields.io/badge/macOS-26%2B-blue) ![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-success) ![License](https://img.shields.io/badge/license-AGPL--3.0-green)

![Three agents side by side, with spaces, groups and their states in the sidebar](docs/screenshots/1-window.png)

## Install

Download **gmux.dmg** from the [newest release](https://github.com/souriscloud/gmux/releases/latest),
open it and drag gmux into Applications. It is signed and notarized, and keeps itself up
to date. It needs macOS 26 on Apple Silicon, and the agents you want to use.

**This is a beta.** It is used every day for real work, but so far by few people and on
few Macs. Version numbers stay below 1.0, and shortcuts may still move. If something
breaks, [say so](https://github.com/souriscloud/gmux/issues): what you did, your macOS
version and the version from *About gmux*.

## What it does

**Sessions that outlive everything but the Mac.** Programs belong to a tiny process of
their own, not to the window. Close it, update gmux, let it crash: they run on. After a
reboot, agents reopen in their conversation and shells in their folder.

**Answer from anywhere.** When Claude or Codex wants something and you are not looking, a
card comes with the question and its answers, over any app. Click one, or press ⌃⌥A and
its number. If it just stops with "Shall I push it?", you can say yes, or anything else,
right there.

![The answer card: Claude asks whether it may run a command](docs/screenshots/2-card.png)

**Everything at a glance.** ⇧⌘O shows all sessions of all spaces: who needs you, who works,
who has finished, who waits for a usage limit, and what each said last.

**Know who asks.** When an agent wants a secret from 1Password, a note beside its window says
which session it is and what for.

**Everything by keyboard.** ⌘K finds or does anything: `claude ~/shop`, `split codex`,
`space lab`. Splits, spaces with their own colour and profile, groups, find in all
sessions.

![The command panel](docs/screenshots/3-palette.png)

**Private tabs.** ⌘L blurs a tab until your finger is on Touch ID. It locks itself when
you go elsewhere. It keeps out eyes, not programs that run as you.

![A private tab, locked](docs/screenshots/4-private.png)

**A quick terminal.** ⌃⌥T brings a shell down over any app and puts it away again.

![The quick terminal](docs/screenshots/6-quick.png)

**Agents can run it too.** `gmux` is there in every session, with a guide for agents and
an MCP server. "Start three Claudes for these issues, side by side, and tell me when they
are done" is something you can ask of the one you talk to. What waits for an approval
still waits for *you*.

**Light.** Terminals are drawn by [Ghostty](https://ghostty.org)'s engine, unmodified. No
Electron. On an M-series Mac: about 11 ms from key to picture, and about 20 MB for the
service with 15 full sessions, which uses no CPU when idle. `gmux stats` shows what it costs
you, day by day. [Next to other terminals](docs/BENCHMARKS.md), measured, including where
others are faster.

The pictures show made-up sessions. All shortcuts and details: [docs/GUIDE.md](docs/GUIDE.md),
or *Help* in the app.

## Good to know

- **No account, no telemetry.** gmux itself only asks GitHub for new releases, and that
  can be switched off. What your agents send is between you and them. What `gmux stats`
  shows is kept in `~/.gmux`, as numbers without names, folders or text, and is never sent;
  that can be switched off too.
- **Your agents' settings stay as they are.** What gmux needs is passed when a session
  starts. A skill for agents is installed only if you click for it.
- **Idle Claude sessions move to a new Claude version by themselves**, in the same
  conversation. That can be switched off as well (⌘,).
- **Any program of yours can reach your sessions**, as with every terminal multiplexer.
  Refusals towards agents keep honest ones honest; they are no sandbox.
- **Not related** to the other projects named gmux, or to Ghostty, Anthropic, OpenAI,
  Cursor or Google.

## Build it yourself

```sh
scripts/deps.sh                # once: Ghostty 1.4.0 and Zig, into .deps
scripts/app.sh                 # build/gmux.app (needs Rust, and Xcode with its Metal toolchain)
tests/all.sh                   # every test, then measurements
```

| Part | What it is |
|---|---|
| `crates/gmux` | Rust: the service, the connector (`gmux attach`) and the command line |
| `app/` | Swift/AppKit window |
| `.deps/` | Ghostty and Zig, fetched and built, not in the repository |

A copy built here does not update itself. How it works inside:
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Rules, tests and releases, for people and
agents: [CLAUDE.md](CLAUDE.md). What is open: [docs/TODO.md](docs/TODO.md).

## Licence

[AGPL-3.0](LICENSE). What is built in, and under which licences:
[app/Licences.txt](app/Licences.txt).

More apps: [apps.souris.cloud](https://apps.souris.cloud)
