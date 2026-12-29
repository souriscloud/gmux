# gmux next to other terminals

Measured on 29 December 2026 on a MacBook Air M1 with 16 GB and macOS 27.2 that did
nothing else, with `tests/bench.py`: every terminal in turn, in changing order, the middle
of three rounds (two with ten sessions). gmux was 0.10.5. Each had a window of about 120x36,
its own defaults and 10,000 lines of history or more (Terminal: its default; gmux: 50,000).

## One session

| | answers a program in | plain text | colours | Unicode | memory | idle | window after |
|---|--:|--:|--:|--:|--:|--:|--:|
| **gmux** | 0.29 ms | 60 MB/s | 47 MB/s | 59 MB/s | 105 MB | 0.6 % | 0.41 s |
| Ghostty 1.4.0 | 0.20 ms | 254 MB/s | 144 MB/s | 307 MB/s | 84 MB | 0.6 % | 0.40 s |
| Ghostty with zellij 0.46.2 | 0.25 ms | 54 MB/s | 54 MB/s | 53 MB/s | 140 MB | 0.8 % | 0.40 s |
| Terminal 2.15 | 0.19 ms | 30 MB/s | 19 MB/s | 26 MB/s | 228 MB | 0.0 % | 0.47 s |
| kitty 0.51.1 | 0.23 ms | 121 MB/s | 91 MB/s | 103 MB/s | 147 MB | 0.1 % | 0.56 s |
| Alacritty 0.17.0 | 0.21 ms | 72 MB/s | 64 MB/s | 76 MB/s | 96 MB | 0.0 % | 0.35 s |
| WezTerm 20240203 | 4.65 ms | 32 MB/s | 34 MB/s | 36 MB/s | 108 MB | 0.0 % | 0.37 s |

## Ten sessions, 10,000 lines each

| | memory | what they are |
|---|--:|---|
| **gmux** | 106 MB | sessions, one of them on the screen |
| WezTerm | 147 MB | tabs |
| **gmux** | 195 MB | each of them looked at once |
| Terminal | 197 MB | windows |
| Ghostty with zellij | 273 MB | tabs of zellij |
| kitty | 502 MB | tabs |
| Alacritty | 754 MB | windows, as it has no tabs |

## What that says

- gmux costs as much as Ghostty plus a little, and hardly more with every session. For the
  same job, sessions that outlive the window, it needs less than Ghostty with zellij.
- It is not the fastest with raw output. The service reads everything too, to know what an
  agent does and to have the screen when the window is gone. Ghostty alone is four times as
  fast.
- Idle, it uses what Ghostty uses. Terminal, Alacritty and WezTerm use less.

## How, and what is missing

*Answers a program in*: a program asks where the cursor is and waits for the answer, 600
times. That is the way there and back, not the time until something is seen; key to picture
between programs would need a camera. *Output*: 40 MB, until the terminal has worked
through them. *Memory*: the footprint that Activity Monitor shows, of all processes of the
terminal, 8 seconds later. *Idle*: percent of one core over 20 seconds, with the window in
front.

- **Ghostty with ten tabs** is missing: it cannot be told from outside to open them.
- **iTerm2** wanted clicks at its first start, and **cmux** and **Warp** were not measured.
- Features are not in any table: who waits for you, answers on cards, sessions through
  crashes and updates. For that see the [README](../README.md).

Do it yourself, on a Mac nobody works on, as windows open and close: the terminals in
`<folder>/apps`, zellij in `<folder>/zellij`, then `tests/bench.py <folder> --rounds 3` and
`--many 10`. What gmux costs in real use is in `gmux stats`.
