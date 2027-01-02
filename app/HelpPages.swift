import AppKit

extension Help {
    static let catalog: [Topic] = [
        Topic(id: "welcome", title: "Welcome", symbol: "sparkles", line: "A home for long-running coding agents.", also: "start overview intro", blocks: [
            .note("Sessions live in the background. Close the window, update gmux or let it crash: what runs in them goes on. The sidebar shows who works, who is done and who waits for you."),
            .cards(["sessions", "spaces", "splits", "palette", "waiting", "quick", "keys", "ssh", "agents", "background"]),
        ]),
        Topic(id: "sessions", title: "Sessions", symbol: "terminal", line: "One program, one folder, for as long as you want.", also: "tab start new end rename colour drag folder claude codex cursor antigravity shell", blocks: [
            .steps("Start one", ["Press ⌘T and type a few letters of the folder; the ones you use often come first.", "Choose the program with ⇥: Claude, Codex, Cursor, Antigravity or a shell.", "Press ⏎. With → you look into a folder first."]),
            .points([
                ("pencil", "Name and colour", "⌘R for the session, its split, group or space. It can be double-clicked in the sidebar as well."),
                ("gauge.with.needle", "Context gauge", "How full the agent's memory is, in the header and under its icon. Usage limits are next to it."),
                ("magnifyingglass", "Find", "⌘F in this terminal; ⌘K and “find something” in all of them."),
                ("clock.arrow.circlepath", "After a restart of the Mac", "Agents come back in their conversation, shells in their folder."),
                ("xmark", "End", "⌘W ends the session and asks first if something runs in it. ⌘Q only closes the window."),
                ("arrow.uturn.backward", "Bring it back", "⇧⌘T opens what ended last: an agent in its conversation, a shell in its folder. “Reopen Another One…” in ⌘K has the last twenty."),
                ("arrow.triangle.branch", "Fork a conversation", "In ⌘K or with a right click: a second Claude or Codex beside it that knows everything so far."),
                ("doc.text", "Paths and links", "⌘ and a click opens a file in your editor, at its line. Programs are only shown in Finder. The editor is chosen in Settings (⌘,)."),
            ]),
        ]),
        Topic(id: "spaces", title: "Spaces & Groups", symbol: "square.stack.3d.up", line: "Work here, private there, each with its look.", also: "private lock blur touch id secure hide profile icon environment variables swipe mute folder arrange", blocks: [
            .points([
                ("plus.square.on.square", "Spaces", "⇧⌘N makes one, with a name, an icon and a colour. ⌃1 to ⌃9, ⌃⌥⌘ with ← or →, or a swipe with two fingers over the sidebar goes there."),
                ("folder", "Groups", "Drag a tab onto another, or write “group name” in ⌘K. A click folds it, and only the tab you are in stays in view. It can be shown as a split as well."),
                ("hand.draw", "Drag anything", "Tabs up and down, into groups, onto a space icon, or into the terminal to make a split."),
                ("person.crop.square", "Profile", "A space can have its own folder and environment, such as another account for an agent. New sessions in it get them."),
                ("lock", "Private tab", "⌘L blurs the tab you are in. Touch ID or your Mac password shows it, and it locks again when you go elsewhere, hide the window or lock the Mac. Its sessions run on. It keeps out eyes, not programs: a command line on this Mac can still read it. “No Longer Private” in ⌘K ends it."),
                ("bell.slash", "Mute", "A tab, group or space can stay quiet when it finishes, or always."),
            ]),
        ]),
        Topic(id: "splits", title: "Splits", symbol: "rectangle.split.2x1", line: "Sessions side by side in one tab.", also: "pane divider zoom swap resize", blocks: [
            .points([
                ("rectangle.split.2x1", "Split", "⌘D to the right, ⇧⌘D down. “Split With…” in ⌘K takes an agent or a session that is there."),
                ("arrow.up.left.and.arrow.down.right", "Zoom", "⇧⌘⏎ shows one part alone, and again brings the others back."),
                ("arrow.left.and.right", "Size", "Drag the divider, use ⌃⌘ and the arrows, or write “size 60” in ⌘K."),
                ("arrow.left.arrow.right", "Swap", "⇧⌥⌘ and the arrows, or drag a part by its title."),
            ]),
        ]),
        Topic(id: "palette", title: "⌘K", symbol: "command", line: "Everything gmux can do, by typing.", also: "command palette search verbs", blocks: [
            .note("Type what you want in a few letters. Everything that can be done with the mouse is in here, with its shortcut next to it."),
            .code("Or write it out", ["claude ~/work/shop          start Claude there", "claude shop: fix the login  and with a first task", "split codex api             start Codex to the right", "go orbit                    switch to a session", "tell api run the tests      type into a session from here", "space Work                  go to a space, or make it", "color pink   rename Shop    for what is open", "find some text              in every session", "set animations              switch a feature"]),
            .button("Show All of Them", "The commands that can be written, in ⌘K itself.") { $0.present(nil); $0.written() },
        ]),
        Topic(id: "waiting", title: "When Agents Need You", symbol: "bell.badge", line: "Nobody waits unseen.", also: "approval question notification next attention menu bar dock small window answer card allow deny overview dashboard usage limit 1password touch id fingerprint op", blocks: [
            .points([
                ("arrow.turn.down.right", "Go there", "⇧⌘U to the next one waiting in this space, ⌥⌘U to one in another space."),
                ("rectangle.on.rectangle", "The answer card", "When Claude or Codex asks and you are not looking at it, the question comes as a card: the command, the change or the plan, and its answers. Click one, or press ⌃⌥A and its number. Esc is for later. If nobody waits, ⌃⌥A says so."),
                ("text.bubble", "Reply to its last words", "If it just stops with a question, the card shows what it wrote. ⌃⌥A, then ⌘Y for “Yes, go ahead” or your own words and ⏎. ⌘D if there is nothing to say. Finished work does not pop up; ⌥⌘⏎ and the banner for other spaces open it on a card."),
                ("square.grid.2x2", "Overview", "⇧⌘O, or the button at the top of the sidebar, shows every session of every space by what it needs, with its last words, and what happened while you were away. Arrows and ⏎ go there, Space answers on a card, esc goes back."),
                ("hourglass", "Usage limits", "A session that stopped at its limit says until when. Claude goes on by itself then. “Go on after a usage limit” in Settings does it for Codex too, and for Claude if the Mac slept."),
                ("touchid", "Who asks 1Password", "While 1Password wants your finger for an agent, a note beside its window names the session, what it does and what it wants to read."),
                ("bell.badge", "Not now, but do not forget", "⇧⌘M marks the session you are in. It calls for you again until you come back to it."),
                ("keyboard", "Over the quick terminal", "⌘ shortcuts are for the card as long as it is there, and typing stays in the terminal. Elsewhere the card's keys are pale: press ⌃⌥A first. Afterwards the keyboard is back where it was."),
                ("text.cursor", "Say what instead", "Answers that want words, such as “No” or “Type something else”, open a field. ⏎ sends them."),
                ("terminal", "When a card is not enough", "What cannot be shown whole, and every other agent, opens its terminal in a small window. T on the card does that too, and ⌥⌘⏎ goes to the next one that waits."),
                ("menubar.rectangle", "Menu bar", "The icon counts who waits, and its menu leads there, with the window closed as well."),
                ("app.badge", "Notifications", "Only while gmux is not in front. Every kind of sign can be switched off in Settings (⌘,)."),
            ]),
        ]),
        Topic(id: "quick", title: "Quick Terminal", symbol: "bolt.fill", line: "A shell over any app, and gone again.", also: "hotkey global drop down quake popup shortcut", blocks: [
            .points([
                ("keyboard", "⌃⌥T, anywhere", "It comes down in the folder you used last. The same again, or a click elsewhere, puts it away; what runs in it goes on."),
                ("plus", "More than one", "⌘T opens another, ⌘1 to ⌘9 go between them, ⌘W ends one."),
                ("arrow.down.right.and.arrow.up.left", "Keep it", "⌘⏎ turns it into an ordinary tab in the space you are in. The others are not among your tabs, and gone once they end."),
                ("switch.2", "Another shortcut", "Both shortcuts that work in every app can be changed or switched off in Settings (⌘,)."),
            ]),
        ]),
        Topic(id: "keys", title: "Keyboard Shortcuts", symbol: "keyboard", line: "Hold a modifier and see what the keys do.", also: "keys hotkeys map cheat sheet practice learn list", blocks: []),
        Topic(id: "ssh", title: "SSH", symbol: "network", line: "Other machines know this terminal by themselves.", also: "terminfo xterm-ghostty server remote sudo tmux unknown terminal type", blocks: [
            .points([
                ("arrow.up.circle", "Nothing to set up", "The first time you connect, gmux puts Ghostty's terminfo into ~/.terminfo there, over the same login. After that it is plain ssh."),
                ("arrow.uturn.down", "If that does not work", "The session is xterm-256color, which every machine knows. So are scripts, containers and sudo on this Mac."),
                ("switch.2", "Your own way", "An ssh function or alias of yours stays, and so does a TERM from your ssh config. “Terminfo over SSH” in Settings switches it off."),
            ]),
            .code("With sudo on a server, once, over there", ["infocmp -x xterm-ghostty | sudo tic -x -o /etc/terminfo -"]),
            .code("Ask all machines anew", ["gmux ssh --forget"]),
        ]),
        Topic(id: "agents", title: "Agents Use gmux", symbol: "wand.and.sparkles", line: "Ask the one you talk to; it can do everything you can.", also: "automation command line cli mcp script api json control programmatic", blocks: [
            .note("“Start three Claudes for these issues, side by side, and tell me when they are done.” In a session of gmux an agent can start others, read them, type into them, wait for them and arrange the window."),
            .agents,
            .points([
                ("book", "All of it, for agents", "gmux help agent explains every command. gmux help is the short list."),
                ("hand.raised", "What waits for you", "Approvals, questions and passwords in other sessions are yours. “Agents may answer for you” in Settings changes that. It keeps honest agents from it; it is no wall."),
                ("stop.circle", "What they cannot end", "From inside a session nothing ends all sessions, stops gmux or restarts it. “Agents may end everything” in Settings changes that."),
            ]),
            .code("As an MCP server instead", ["claude mcp add -s user gmux -- \(Service.tool.path) mcp", "codex mcp add gmux -- \(Service.tool.path) mcp"]),
        ]),
        Topic(id: "background", title: "Background & Updates", symbol: "moon.stars", line: "What goes on when the window is closed.", also: "quit service memory update version restart crash scrollback", blocks: [
            .points([
                ("macwindow", "Close", "⌘Q closes to the menu bar, and everything runs on."),
                ("power", "Quit completely", "⌥⌘Q ends every session and the service, after asking."),
                ("textformat.size", "Your Ghostty settings", "gmux looks as your Ghostty does. ⇧⌘, reads its settings again. ⌘+, ⌘- and ⌘0 change the text of one session."),
                ("arrow.down.circle", "Updates", "gmux updates itself and your sessions keep running. Claude is updated too, in sessions that wait."),
                ("text.alignleft", "Scrollback", "50,000 lines for each session, or as many as you like in Settings."),
            ]),
            .button("About gmux and Updates", "The version, what is new, and a check for updates.") { $0.about() },
        ]),
    ]
}
