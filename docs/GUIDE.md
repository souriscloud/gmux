# How gmux works for you

The details behind the [README](../README.md). The same is in the app, under *Help*.

Spaces hold tabs and groups of tabs; a tab shows one session or a split of
several. The service keeps the arrangement in `~/.gmux/gmux.layout.json`, so
spaces and groups return after a restart. A space has a colour, an icon, a
folder and a profile: variables such as `CLAUDE_CONFIG_DIR` for its sessions.

| Keys | |
|---|---|
| ⌘K | search everything, or write it: `claude ~/x`, `claude ~/x: fix the login`, `split codex x`, `space lab`; `?` lists all |
| ⌘T | new session: type to find a folder, Tab changes the program |
| ⌘D, ⇧⌘D | split right, split down |
| ⌘W, ⇧⌘W, ⌥⌘W | end the session, the whole split, all sessions |
| ⇧⌘T | bring back what ended last; ⌘K has the last twenty |
| ⌘1–9, ⌃1–9 | tab, space |
| ⌥⌘ arrows, ⌃⌥⌘ ←→ | part of a split, space |
| ⇧⌘U, ⌥⌘U | next one that waits here, in another space |
| ⇧⌘⏎ | the part in use alone, and back |
| ⌃⌘ arrows, ⇧⌥⌘ arrows | move the divider, swap with that part |
| ⌃⇧⌘ ↑↓ | move the tab |
| ⌥⌘⏎ | answer the next one on a card or in a small window, wherever you are; finished ones too |
| ⇧⌘M | mark this session: it calls for you again until you come back to it |
| ⌘L | make this tab private, lock or unlock it |
| ⌃⌥A | in any app: the keyboard to the answer card, or put it away |
| ⌃⌥T | in any app: the quick terminal, there and gone |
| ⌘F, ⌘G, ⇧⌘G | find in this terminal; `find text` in ⌘K looks in all |
| ⌘R, ⇧⌘R | name and colour: session, split, group, space (Tab goes from one to the next, ↑↓ colour) |
| ⇧⌘O | Overview: all sessions at once |
| ⌘, | features on and off |
| ⌘+, ⌘-, ⌘0 | size of the text, for this session |
| ⇧⌘, | read your Ghostty settings again |
| ⌘ click | on a path: the file in your editor, at its line; on a link: the browser |
| ⌘Q | close to the menu bar; sessions run on |
| ⌥⌘Q | quit completely: programs, background service and app. Opened again, agents and shells come back |

Agents report what they do through OSC 7501, which the service answers and
follows: working, finished, failed, or waiting for approval, an answer or a
sign-in. `gmux send` refuses to type into one that waits. Context and limits
come from Claude's status line (sessions started here get `--settings` for it;
your own settings and status line stay) and from Codex's session files.

Your programs do not belong to the service either, but to a second, very small one
(`gmux keep`). So they run on when the service is updated or crashes: the windows
connect again within a second. Ending both, a reboot or *Stop Service* ends them.

When everything starts again after that, agents
reopen in the same conversation and shells in the same folder. What runs is
noted in `~/.gmux/gmux.sessions.json`, without your environment. Any other
command is not run a second time by itself. Work that was cut off is marked, and
goes on by itself only if you switch that on. A missing folder, conversation or
program is said and nothing else is touched; a damaged file of ours is put aside
as `*.damaged-*` and the last good one is used.

## Cards

What an agent wants comes as a card, if you are not looking at its session: over any
other app, or in the corner of gmux. An approval, a menu or a plan has the agent's own
answers. If Claude or Codex simply stops with a question in its last words, the card
shows them, with *Yes, go ahead* and a field for your own. A card never takes the
keyboard by itself; ⌃⌥A or a click gives it the keyboard. One comes after the other, what
you put away with esc does not come back by itself, and a half-written answer stays.

Shortcuts are for what came last. If a card comes over the quick terminal or the small
window, ⌘Y, ⌘⏎, ⌘T, ⌘N, ⌘D and ⌘W are the card's until it has gone, and the card sits
beside the window. What you type still goes where you were typing. The main window keeps
its own shortcuts and leaves only ⌘Y and ⌘⏎ to the card. The line at the bottom of the card always
shows its keys. Pale ones come after ⌃⌥A, which stands in front of them; the others work at
once. Afterwards the keyboard is back where it was.

An answer only goes to the words you read. If the agent has gone on since, if something
unsent stands in its field or a menu is open, nothing is typed and the card says so.
Questions with several answers to tick, and other agents, are answered in their
terminal. *Answer cards* and *Reply cards* in the settings switch both kinds off.

## Overview

⇧⌘O, or the button at the top of the sidebar, shows every session of every space in place of the terminals: who needs you, who works,
who has finished, who waits for a usage limit, and the quiet ones, each with its state, how
long already, and what it said last. Arrows choose, ⏎ goes there, Space answers on a card,
esc goes back. If you were away from gmux for more than ten minutes, the line at the top
says what happened meanwhile. A private tab shows only its name. `gmux overview` prints the
same for a script, without private tabs.

## Usage limits

A Claude or Codex session that stopped at its usage limit says until when. Claude goes on by
itself then, and gmux leaves it alone meanwhile: no silent update ends its waiting.
*Go on after a usage limit* in the settings, off at first, does the same for Codex, and for
Claude if the Mac slept over the reset: two minutes after it the session is told to check
what is done and to go on. Only if its field is empty and no menu is open, once for each
stop, and at most three times a day in a row.

## Who asks 1Password

1Password's window names gmux, not the session. While an agent works, gmux looks which of them
started `op`, a signature or an `ssh`, and as long as 1Password's window is there a note
beside it names the session, what Claude says it is doing, and what is to be read, such as
`deploy.sh → op read op://…`. Other arguments are never shown, as they can be secret. An `ssh` started
in the last two minutes is only a guess: most of them never ask. The note
takes no clicks; the decision stays in 1Password's window. *Who asks 1Password* in the
settings switches it off.

## What gmux costs

`gmux stats`, or *What gmux Costs* in ⌘K: memory and processor time of the window, the
service and the keeper, now and for each day, how often the window stood still for more
than a quarter of a second, and the last starts, updates and troubles. Every five minutes
one line of numbers goes to `~/.gmux/gmux.stats`, events to `~/.gmux/gmux.log`. No names,
folders or texts are in either, nothing leaves your Mac, and both stay below a few
megabytes. *Record of what gmux costs* in the settings switches it off.

## For agents and scripts

`gmux` is there in every session, and `gmux help agent` explains it to an agent:
what is in each session and on its screen (`ls`, `overview`, `screen`, `text`, `events`), work in
them (`new`, `send`, `reply`, `key`, `wait`, `mark`, `fork`, `reopen`, `kill`), spaces, groups and splits
(`edit`), features (`option`), and the window with all of ⌘K (`app`). So "start
three Claudes for these issues, side by side, and tell me when they are done" is
something you can ask of the one you talk to.

What waits for an approval, an answer or a password waits for you: from inside a
session `gmux` refuses to answer it. *Settings… → Agents may answer for you* allows
it. That keeps agents honest; it is no wall against a program that means harm, which
could do as much without gmux.

Nor can what runs in a session end all of them, stop or restart gmux, or quit the app,
unless *Agents may end everything* is on. So you can work on gmux in gmux.

So that agents know of it by themselves, *Help → Agents Use gmux* (or `gmux skill
install`) puts a small skill where Claude, Codex, Antigravity and Cursor look for them;
`gmux skill remove` takes it away.

To have it as a tool rather than a command, in any agent that takes MCP servers:

```sh
claude mcp add -s user gmux -- /Applications/gmux.app/Contents/MacOS/gmux mcp
codex mcp add gmux -- /Applications/gmux.app/Contents/MacOS/gmux mcp
```

## SSH

`ssh` in a session installs Ghostty's terminfo on the other machine the first time, in
`~/.terminfo` and over the same login, and is plain ssh from then on. Where that does
not work, the session is `xterm-256color`. An `ssh` function, alias or `SetEnv TERM` of
your own stays. For `sudo` on a server, once over there:
`infocmp -x xterm-ghostty | sudo tic -x -o /etc/terminfo -`. *Settings… → Terminfo over
SSH* switches it off, `gmux ssh --forget` asks all machines anew.

## Updates

The app looks for a newer release every six hours, takes only one signed by the
same developer, and swaps itself for it: at once while its window is closed,
otherwise when you say so. *About gmux* shows each step and what is new. Sessions
run on, and the new version's service takes them over.
It asks GitHub for that and nothing else; there is no account and no telemetry.

When Claude has installed a new version, sessions that wait get it by themselves:
the old one is asked to stop and the new one opens the conversation, with the
options and the mode it had. The window shows the old picture until the new one
is there, and keys pressed meanwhile are passed on. Left alone are sessions in
use in the last minutes, with a text not sent, a question, something running in
the background, a start that cannot be repeated for certain, or one like
`claude; deploy` or `X=1 claude`, where the shell would go on or a variable be lost. `gmux refresh`
does it at once and says which and why.

Permissions such as microphone or Documents are given to gmux and hold for all
sessions, whether the app is open or not. Touch ID works for `sudo` as in any
terminal. While a program asks for a password, other apps cannot listen to the
keyboard, and `gmux send` refuses.

Each session keeps 50,000 lines to scroll back to; *Settings… → Scrollback* in ⌘K
changes that for the service and the window. Lines nobody looks at are packed, so a
full session takes a few megabytes.

Files dropped on a terminal, or copied in Finder and pasted, are written as paths.

The app reads your Ghostty config; of a theme with a light and a dark side it takes
the dark one. The service listens on `~/.gmux/gmux.sock`
(`GMUX_SOCKET` for another one), for your user only. Any program of yours can read
and control the sessions through it.
