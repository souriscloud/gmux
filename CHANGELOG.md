# What's new

Shown in the app and on the release. Each version needs its section before
`scripts/release.sh` runs. Written for whoever uses gmux, not for its makers.

## 0.9.0

- **Agents can run all of gmux.** Start, read, type into, wait for and arrange sessions, press any key, and use everything in ⌘K. Tell one to look at `gmux help agent`.
- **Everything that pops up is glass.** ⌘K, naming, the small window for answers and the search share one look, in the colour of your space, with shortcuts as key caps.
- **What waits for you stays yours.** Agents cannot answer approvals, questions or passwords in other sessions, unless you switch that on in the settings.
- **Agents that know it by themselves.** Help, *Agents Use gmux*, has a button that teaches Claude, Codex, Antigravity and Cursor what gmux is. `gmux mcp` offers the same as an MCP server.
- **SSH just works.** Connecting to a machine for the first time installs Ghostty's terminfo there, from fish, zsh and bash. Where that is not possible it is plain `xterm-256color`. No more "unknown terminal type".
- **Help.** A window of its own (⌘?) with everything gmux can do.
- **Keyboard shortcuts as a keyboard.** ⌘/ shows what every key does while you hold ⌘, ⇧, ⌥ or ⌃, all of them as a list, and lets you practise them.
- **Asks before more things end.** A program you started directly, without a shell, now counts as running.

## 0.8.3

- **A new About window.** Glass, light, and everything about updates in one place.
- **Updates you can watch.** Checking, downloading, verifying, ready: each step is shown as it happens.
- **What's new.** Every version now says what it brings, before and after you install it.

## 0.8.2

- **Quit completely.** ⌥⌘Q ends your programs, the background service and the app. Agents and shells come back when you open gmux again.
- **An installer.** gmux.dmg, which can also install or update by itself.
- **No nameless sessions.** One that had just started could lose its name and conversation if the service ended at that moment.

## 0.8.1

- **Programs outlive a crash.** They also go on while gmux updates its background service.
- **50,000 lines to scroll back.** Up to a million in the settings, and with less memory than before.

## 0.8.0

- **Claude updates unseen.** Sessions that wait get a new version by themselves.
- **A title bar that tells.** Agent, state, folder, branch, context and limits of the tab.
