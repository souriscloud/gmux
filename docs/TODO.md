# Open

## Decided for later

- A companion on the phone, off unless it is switched on.
- Voice control. Not tied to one device or setup when it comes; a session waiting
  for an approval must never be answered by dictated text.
- A Linux version.

## Decided against

- Grok support (for now).
- Git worktrees for sessions, unless they clean up after themselves.
- Compacting a context: the agents do it themselves.

## Known

- `gmux stop` within seconds of a takeover, on a Mac that is very slow just then, can leave
  the spare service of that takeover running, which then opens the sessions again.

## Never tried

- A Mac that never saw gmux, its tools or a developer's settings.
- Days of normal use, sleep and wake, changing displays.
- Private tabs with a real finger, and the password instead.
- The answer card and the quick terminal over full screen apps (`tests/focus.py` presses
  real keys over Finder); whether the card should stay away while the screen is shared.
- Usage limits for real: the words of Codex and the mark in Claude's transcript were only
  read in their programs and documentation.
- The note beside a real window of 1Password; its size, level and who asks were recorded.
- Notifications on screen, trackpad swipes, dragging by hand, Open at Login.
- Resuming Cursor sessions (it was signed out).
- What spinners cost the display with the window in front.
- Moving the window to a display with another refresh rate.
- VoiceOver by ear; the terminal has a name and its text.
- Touch ID for `sudo` with a real finger; it is available inside sessions.

## Ideas

- Questions with several answers to tick, on a card; until then they open the terminal.
- Taking over agent sessions that run in another terminal.
- Silent updates for other agents than Claude.
- Faster raw output: Ghostty alone is four times as fast, see [BENCHMARKS.md](BENCHMARKS.md).
- Ghostty with ten tabs, iTerm2, cmux and Warp in the comparison.
