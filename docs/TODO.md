# Open

## Decided for later

- Voice control. Not tied to one device or setup when it comes; a session waiting
  for an approval must never be answered by dictated text.
- A Linux or public version. Mac and private first.

- A keeper process that only holds the terminals, so that a crash or an update of
  the service costs a redraw and not the running programs. About 300 lines; would
  also replace the kept copy of an old app.
- One option for the length of the scrollback, for the service (10 MB a session,
  5,600 to 9,400 lines) and the window alike.

## Decided against

- Grok support (for now).
- Git worktrees for sessions, unless they clean up after themselves.
- Compacting a context: the agents do it themselves.

## Never tried

- Days of normal use, sleep and wake, changing displays.
- Notifications on screen, trackpad swipes, dragging by hand, Open at Login.
- Resuming Cursor sessions (it was signed out).
- What spinners cost the display with the window in front.
- Moving the window to a display with another refresh rate.
- VoiceOver by ear; the terminal has a name and its text.
- Touch ID for `sudo` with a real finger; it is available inside sessions.

## Ideas

- Taking over agent sessions that run in another terminal.
- Silent updates for other agents than Claude.
