# What's new

Shown in the app and on the release. Each version needs its section before
`scripts/release.sh` runs. Written for whoever uses gmux, not for its makers.

## 0.10.11

- **⌘⏎ on a card goes there**, also while you are in the main window. Until now the terminal below got it and made gmux full screen. Without a card it still does that, as in Ghostty.
- **Full screen is solid.** With a see-through background it turned grey, and blurred what was behind it all the while it grew. Now it has the plain colour of your theme, as Ghostty does it.

## 0.10.10

- **No overlaps and holes in see-through terminals.** With a see-through background in Ghostty's settings, going back to a split after a few minutes showed two terminals through each other for a moment, and a new part beside another began as a hole in the window. Now the old picture stays until all of the new one is there, and a terminal that still loads has its background from the start.
- **The line between the parts of a split** has the background of the terminals too; it was a slit one could look through.

## 0.10.9

- **Stopped is stopped.** Who quit gmux completely, or stopped its service, within half a second of an update of the service, got the service back with all sessions. Now it stays away until you open gmux again.

## 0.10.8

- **Overview.** ⇧⌘O, or its button at the top of the sidebar, shows every session of every space at once: who needs you, who works, who has finished, who waits for a usage limit, and the last words of each. Arrows and ⏎ go there, Space answers on a card, esc goes back. After a while away it also says what happened meanwhile. Private tabs show only their name.
- **Who asks 1Password.** When an agent runs `op` or signs a commit with it, 1Password's window only names gmux. Now a note beside it says which session it is, what Claude says it does, and what is to be read. It can be switched off in the settings.
- **Usage limits.** A session that stopped at its limit says so, and until when, instead of "Finished". Claude goes on by itself after that, but gmux could end its waiting by moving it to a new Claude version at that time; it no longer does.
- **Go on after a usage limit**, in the settings and off at first, does the same for Codex, and for Claude if the Mac slept over the reset. It writes only into an empty field, once for each stop.

## 0.10.7

- **Cards show their shortcuts again.** Since 0.10.6 they were gone unless the card had the keyboard or lay over the quick terminal. Now they are always there: *⌃⌥A then* T, N, ⌘⏎, esc, a little paler while another window has the keyboard.

## 0.10.6

- **Shortcuts go to what came last.** If a card comes while you are in the quick terminal, ⌘Y, ⌘⏎, ⌘T, ⌘N, ⌘D and ⌘W are for the card. Before, the quick terminal took them all, and ⌘W ended its session. What you type stays in the terminal.
- **A card says what works.** It shows only the shortcuts that reach it at that moment. In the main window ⌘T and ⌘D stay what they are.
- **The keyboard comes back.** After an answer you go on typing where you were, also in the quick terminal, which no longer goes away when the card opens a terminal.
- **Beside, not on top.** A card no longer covers the quick terminal you are writing in.
- **⌥⌘⏎ in the quick terminal** opens the next question, and no longer keeps the terminal as a tab.
- **What gmux costs.** `gmux stats`, or *What gmux Costs* in ⌘K, shows memory, processor time and standstills day by day, and what happened last. Only numbers, only on your Mac, and it can be switched off.

## 0.10.5

- **Cards for most of what agents want.** When Claude or Codex stops with a question in its own words, such as "Shall I push it?", a card comes with what it wrote and a field for your answer: *Yes, go ahead* with a click or ⌘Y, or your own words and ⏎. Before, only approvals and menus got a card, and only while you were in another app.
- **Cards in gmux too.** They come in the corner of the window for every session you are not looking at, without a sound and without taking the keyboard. What you are writing in one is never taken away by the next.
- **Answer from the banner.** A click on the banner for other spaces opens the card instead of going there, and so does ⌥⌘⏎. Finished work never pops up, but can be read and answered the same way. *Reply cards* in the settings switches the new ones off.
- **⇧⌘T brings back what you ended.** Agents come back in their conversation, shells in their folder, each where it was. ⌘K lists the last twenty.
- **Fork a conversation.** A second Claude or Codex beside the first one that knows everything so far.
- **Mark as waiting.** ⇧⌘M makes a session call for you again until you come back to it.
- **How long already.** "Needs approval · 12 min" and "Working · 50 min" in the header, the sidebar and ⌘K.
- **Start with a task.** Write `claude ~/shop: fix the login` in ⌘K, or `gmux new --agent claude "fix the login"`.
- **⌘-click on a path** opens the file in your editor, at the line that is written behind it. Scripts and programs are only shown, never started. *Settings… → Editor for Files* chooses the editor.
- **Show Changes** also shows what is in new files, and works before the first commit.
- **Ghostty's settings at once.** ⇧⌘, reads them again without a restart. Text size (⌘+, ⌘-, ⌘0) is in the menu and stays with its session. Your Ghostty keys for splits, tabs and full screen work.
- **More in ⌘K:** Show in Finder, copy the folder's path, fold a group, Open at Login, the service, and a space without a folder.
- **Codex, Cursor and Antigravity keep their options** when they are opened again, and gmux says so if one could not be kept.

## 0.10.4

- **The cut-off picture, now for good.** 0.10.3 only fixed half of it: Claude does not notice a size that changes and is back at once, and went on drawing into what was left. gmux now has it draw itself again after every change of size and after every update, which also repairs what is broken already.
- **Quick terminals leave nothing behind.** They have no space among yours any more, and nothing stays once the last one ends. One that still runs comes back with ⌃⌥T, or from ⌘K.

## 0.10.3

- **No more cut-off picture after an update.** Claude could stay drawn too small, with lines cut off on the right and what you typed below its field, when the window got its size just while gmux's service changed.

## 0.10.2

- **gmux is public**, as a beta and under the AGPL-3.0: https://github.com/souriscloud/gmux. Problems and wishes are welcome there.
- **Updates need nothing else any more.** Before, they asked GitHub's own tool for a sign-in.
- **Licences** of everything built in are in *About gmux*.

## 0.10.1

- **Private tabs.** ⌘L blurs the tab you are in, and only your finger on Touch ID, or your Mac password, shows it again. It locks by itself when you go to another tab, close or hide the window, or when the Mac sleeps or locks. Its title and messages stay out of the sidebar, ⌘K, notifications and the answer card.
- **⌃⌥A always answers.** When nobody waits it says so, instead of only beeping. With the card in view a number counts at once, also with ⌃⌥ still held or after a click into the text.
- **Safe to work on gmux in gmux.** From inside a session, `gmux stop`, `gmux restart`, ending all sessions and quitting the app are refused, unless you switch on *Agents may end everything* in the settings.
- **Splits resize as in Ghostty.** ⌃⌘ and the arrows move the divider. Going to the next or previous space is now ⌃⌥⌘ with → or ←.
- **Menus on glass.** A right click on a tab, group, space, title bar or part of a split brings a menu that looks like the rest of gmux: whose it is at the top, shortcuts beside, and what ends something last.
- **A closed group shows the tab you are in**, and only that one, until you go elsewhere.
- **The window stays where you went.** A space that took a moment to be made could pull it away from the session you had chosen since.

## 0.10.0

- **Answer from anywhere.** When Claude or Codex asks for something while you are in another app, a glass card comes down with the question: the command, the change in colour or the whole plan, and the agent's own answers. Click one, or press ⌃⌥A and its number.
- **Nothing by accident.** The card does not take your keyboard, ignores clicks in its first moment, and answers only what is asked right now. What it cannot show whole opens as a terminal instead.
- **A quick terminal.** ⌃⌥T brings a shell down over any app and puts it away again, while it runs on. ⌘⏎ keeps it as a tab.
- **Your shortcuts.** Both can be changed or switched off in Settings, and so can the cards.
- **For scripts.** `gmux ask` says what an agent wants to know, `gmux answer` answers it. Agents themselves may not, unless you allow it.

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
