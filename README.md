# gmux

A Mac terminal for long-running coding agents. A small background service
owns every session, so closing, updating or crashing the app stops nothing.

| Part | What it is |
|---|---|
| `crates/gmux` | Rust: the service, the connector (`gmux attach`) and the command line |
| `app/` | Swift/AppKit window; terminals are drawn by Ghostty's engine |
| `.deps/` | Fetched and built by `scripts/deps.sh`: Ghostty 1.4.0 (unmodified) and Zig 0.17.1 |

Each visible terminal is a Ghostty surface running `gmux attach`. The service
follows all output with libghostty-vt, and on attach replays the screen,
scrollback and modes into the new window.

```sh
scripts/app.sh                 # build/gmux.app (needs Xcode's Metal toolchain)
cargo test                     # screens are rebuilt exactly
cargo build --release && tests/e2e.py    # real service: persistence, then measurements
gmux help                      # the bundled command line
```

Spaces hold tabs and groups of tabs; a tab shows one session or a split of
several. The service keeps the arrangement in `~/.gmux/gmux.layout.json`, so
spaces and groups return after a restart. A space has a colour, an icon, a
folder and a profile: variables such as `CLAUDE_CONFIG_DIR` for its sessions.

| Keys | |
|---|---|
| ⌘K | search everything, or write it: `claude ~/x`, `split codex x`, `space lab`; `?` lists all |
| ⌘T | new session: type to find a folder, Tab changes the program |
| ⌘D, ⇧⌘D | split right, split down |
| ⌘W, ⇧⌘W, ⌥⌘W | end the session, the whole split, all sessions |
| ⌘1–9, ⌃1–9 | tab, space |
| ⌥⌘ arrows, ⌃⌘ ←→ | part of a split, space |
| ⇧⌘U, ⌥⌘U | next one that waits here, in another space |
| ⇧⌘⏎ | the part in use alone, and back |
| ⌃⌥⌘ arrows, ⇧⌥⌘ arrows | move the divider, swap with that part |
| ⌃⇧⌘ ↑↓ | move the tab |
| ⌥⌘⏎ | answer the next one that is blocked in a small window, wherever you are |
| ⌘F, ⌘G, ⇧⌘G | find in this terminal; `find text` in ⌘K looks in all |
| ⌘R, ⇧⌘R | name and colour: session, split, group, space (Tab goes from one to the next, ↑↓ colour) |
| ⌘, | features on and off |
| ⌘Q, ⌥⌘Q | close to the menu bar, quit; sessions run on |

Agents report what they do through OSC 7501, which the service answers and
follows: working, finished, failed, or waiting for approval, an answer or a
sign-in. `gmux send` refuses to type into one that waits. Context and limits
come from Claude's status line (sessions started here get `--settings` for it;
your own settings and status line stay) and from Codex's session files.

When the service starts again, after an update, a crash or a reboot, agents
reopen in the same conversation and shells in the same folder. What runs is
noted in `~/.gmux/gmux.sessions.json`, without your environment. Any other
command is not run a second time by itself. Work that was cut off is marked, and
goes on by itself only if you switch that on. A missing folder, conversation or
program is said and nothing else is touched; a damaged file of ours is put aside
as `*.damaged-*` and the last good one is used.

The app looks for a newer release every six hours, takes only one signed by the
same developer, and swaps itself for it: at once while its window is closed,
otherwise when you click. Sessions run on, as the service is another program.
While the repository is private it asks `gh` for access.

To release: raise the version in `crates/gmux/Cargo.toml`, commit, push, and run
`scripts/release.sh`. It builds, signs, notarizes and publishes.

`tests/scene.py` fills a service with made-up agents; `GMUX_TEST=walk` runs the
app through them.

The app reads your Ghostty config. The service listens on `~/.gmux/gmux.sock`
(`GMUX_SOCKET` for another one), for your user only.
