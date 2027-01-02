//! How sessions are arranged: spaces hold tabs and groups of tabs, and a tab
//! shows one session or several side by side. Kept on disk, so the spaces are
//! there again after a restart. Nothing here ever ends a session.

use crate::status::State;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};

fn is_false(b: &bool) -> bool {
    !b
}

fn is_zero(n: &usize) -> bool {
    *n == 0
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Layout {
    next: u32,
    pub spaces: Vec<Space>,
    /// Features switched off or on; what is missing is as it comes.
    pub options: BTreeMap<String, bool>,
    /// Lines kept above the screen; 0 is as it comes.
    #[serde(skip_serializing_if = "is_zero")]
    pub history: usize,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Space {
    pub id: u32,
    pub name: String,
    pub icon: String,
    pub color: String,
    /// Where new sessions start unless told otherwise.
    pub folder: String,
    /// Added to the environment of its sessions, e.g. another CLAUDE_CONFIG_DIR.
    pub env: BTreeMap<String, String>,
    /// `done`: only what blocks still calls; `all`: nothing does.
    pub mute: String,
    /// Holds the quick terminals: not shown among the spaces, always last, and
    /// gone with the last of them.
    #[serde(skip_serializing_if = "is_false")]
    pub quick: bool,
    pub items: Vec<Item>,
}

/// A tab, which has a `root`, or a group, which has `tabs`.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Item {
    pub id: u32,
    pub group: bool,
    /// Empty: named after what it holds.
    pub name: String,
    pub color: String,
    pub mute: String,
    pub collapsed: bool,
    /// Only for tabs: the app hides it until the person shows who they are.
    pub private: bool,
    pub tabs: Vec<Item>,
    pub root: Option<Node>,
}

/// A session, or two parts next to each other.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Node {
    pub id: u32,
    pub session: Option<u32>,
    /// Second part below the first, not to its right.
    pub down: bool,
    pub ratio: f64,
    pub parts: Vec<Node>,
}

/// Where a new session goes.
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Place {
    pub space: Option<u32>,
    pub group: Option<u32>,
    /// Next to this session, in the same tab.
    pub split: Option<u32>,
    pub down: bool,
    /// In the same space as this session.
    pub near: Option<u32>,
    /// Of the new tab: nobody may see what is in it, not even for a moment.
    pub private: bool,
    pub color: String,
}

#[derive(Serialize, Deserialize, Debug)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Edit {
    AddSpace { name: String, #[serde(default)] icon: String, #[serde(default)] color: String, #[serde(default)] quick: bool },
    /// Also for tabs and groups; what is left out stays.
    Set {
        id: u32,
        name: Option<String>,
        color: Option<String>,
        icon: Option<String>,
        folder: Option<String>,
        collapsed: Option<bool>,
        mute: Option<String>,
        private: Option<bool>,
    },
    /// See `Layout::history`.
    History { lines: usize },
    Option { key: String, on: bool },
    /// An empty value removes the variable.
    Env { id: u32, key: String, value: String },
    MoveSpace { id: u32, to: usize },
    /// What is in it moves to the space before it.
    DeleteSpace { id: u32 },
    /// A new group in place of the first of these tabs.
    Group { tabs: Vec<u32>, #[serde(default)] name: String, #[serde(default)] color: String },
    /// A new, empty group.
    AddGroup { space: u32, name: String },
    Ungroup { id: u32 },
    /// A tab or a group. `at` counts without the thing being moved; left out, it goes last.
    Move { id: u32, space: u32, group: Option<u32>, at: Option<usize> },
    /// Shows a session next to another one, taking it from where it was.
    Join { session: u32, with: u32, down: bool, #[serde(default)] before: bool },
    /// Every session of a tab next to another one.
    JoinTab { id: u32, with: u32, down: bool, #[serde(default)] before: bool },
    /// Two sessions change places, wherever they are.
    Swap { a: u32, b: u32 },
    /// A session out of its split, into a tab of its own.
    Break { session: u32 },
    /// A split into a group with a tab for each session.
    SplitToGroup { id: u32 },
    /// A group into one tab that shows all of it.
    GroupToSplit { id: u32 },
    Ratio { id: u32, ratio: f64 },
    /// All parts of a tab the same size.
    Even { id: u32 },
}

/// Every feature that can be switched; all of them matter to the app as well.
pub const OPTIONS: [(&str, &str); 25] = [
    ("resume", "reopen sessions after a restart"),
    ("carry_on", "continue interrupted work by itself"),
    ("after_limit", "Codex, and Claude after sleep, go on when their usage limit has reset"),
    ("unlock", "which session asks 1Password"),
    ("fresh", "update Claude in the background"),
    ("agents_answer", "agents may answer approvals, questions and passwords"),
    ("agents_end", "agents may end all sessions, stop or restart gmux"),
    ("ssh", "ssh installs Ghostty's terminfo on other machines"),
    ("notify", "notifications"),
    ("cards", "a card with the question when an agent waits"),
    ("replies", "a card when an agent's last words are a question"),
    ("git", "branch and changed files"),
    ("update", "gmux updates by itself"),
    ("stats", "a record of what gmux itself costs"),
    ("finished", "finished work calls for the person"),
    ("elsewhere", "banner for other spaces"),
    ("animation", "animations"),
    ("context", "context gauge"),
    ("limits", "usage limits"),
    ("claude_meter", "read Claude's numbers"),
    ("dock", "count on the Dock icon"),
    ("menubar", "count in the menu bar"),
    ("swipe", "swipe between spaces"),
    ("wash", "space colour in the sidebar"),
    ("confirm", "ask before ending a program"),
];

const PANES: usize = 12;

impl Node {
    fn leaf(session: u32) -> Node {
        Node { session: Some(session), ..Default::default() }
    }

    pub fn sessions(&self) -> Vec<u32> {
        self.session.into_iter().chain(self.parts.iter().flat_map(|p| p.sessions())).collect()
    }

    fn find(&mut self, session: u32) -> Option<&mut Node> {
        if self.session == Some(session) {
            return Some(self);
        }
        self.parts.iter_mut().find_map(|p| p.find(session))
    }

    fn by_id(&mut self, id: u32) -> Option<&mut Node> {
        if self.id == id && !self.parts.is_empty() {
            return Some(self);
        }
        self.parts.iter_mut().find_map(|p| p.by_id(id))
    }

    /// What is left without these sessions.
    fn without(mut self, gone: &dyn Fn(u32) -> bool) -> Option<Node> {
        if let Some(s) = self.session {
            return (!gone(s)).then_some(self);
        }
        let mut left: Vec<Node> = std::mem::take(&mut self.parts).into_iter().filter_map(|p| p.without(gone)).collect();
        if left.len() < 2 {
            return left.pop();
        }
        self.parts = left;
        Some(self)
    }

    /// Sizes parts by how many sessions lie in the same direction.
    fn even(&mut self) {
        fn along(n: &Node, down: bool) -> usize {
            if n.parts.is_empty() || n.down != down { 1 } else { n.parts.iter().map(|p| along(p, down)).sum() }
        }
        if self.parts.len() == 2 {
            let (a, b) = (along(&self.parts[0], self.down), along(&self.parts[1], self.down));
            self.ratio = a as f64 / (a + b) as f64;
            self.parts.iter_mut().for_each(Node::even);
        }
    }
}

impl Item {
    fn sessions(&self) -> Vec<u32> {
        self.root.iter().flat_map(|r| r.sessions()).chain(self.tabs.iter().flat_map(|t| t.sessions())).collect()
    }
}

type Done = Result<Option<u32>, String>;

impl Layout {
    /// Takes any JSON that has the right shape and makes it hold together.
    pub fn load(text: &str, alive: &HashSet<u32>) -> Result<Layout, String> {
        let mut l: Layout = serde_json::from_str(text).map_err(|e| e.to_string())?;
        l.mend();
        l.keep(alive);
        for s in &mut l.spaces {
            // As the app made it before 0.10.4.
            s.quick |= s.name == "Quick" && s.icon == "bolt.fill";
        }
        l.spaces.retain(|s| !s.quick || !s.items.is_empty());
        l.at_least_one();
        l.spaces.sort_by_key(|s| s.quick);
        Ok(l)
    }

    pub fn new() -> Layout {
        let mut l = Layout::default();
        l.at_least_one();
        l
    }

    /// Someone may have edited the file: no number twice, no half splits.
    fn mend(&mut self) {
        fn sound(mut n: Node, seen: &mut HashSet<u32>) -> Option<Node> {
            if let Some(s) = n.session {
                return seen.insert(s).then(|| Node::leaf(s));
            }
            let mut parts: Vec<Node> = n.parts.drain(..).filter_map(|p| sound(p, seen)).collect();
            if parts.len() < 2 {
                return parts.pop();
            }
            parts.truncate(2);
            n.ratio = if n.ratio.is_finite() { n.ratio.clamp(0.08, 0.92) } else { 0.5 };
            Some(Node { parts, ..n })
        }
        let mut seen = HashSet::new();
        for i in self.spaces.iter_mut().flat_map(|s| s.items.iter_mut()) {
            i.root = if i.group { None } else { i.root.take().and_then(|r| sound(r, &mut seen)) };
            i.tabs.retain(|t| i.group && !t.group);
            for t in &mut i.tabs {
                t.root = t.root.take().and_then(|r| sound(r, &mut seen));
            }
        }
        let (mut next, mut ids) = (self.next, HashSet::new());
        self.each_id(&mut |id| next = next.max(*id));
        self.each_id(&mut |id| {
            if *id == 0 || !ids.insert(*id) {
                next += 1;
                *id = next;
            }
        });
        self.next = next;
    }

    fn each_id(&mut self, f: &mut dyn FnMut(&mut u32)) {
        fn splits(n: &mut Node, f: &mut dyn FnMut(&mut u32)) {
            if n.session.is_none() {
                f(&mut n.id);
                n.parts.iter_mut().for_each(|p| splits(p, f));
            }
        }
        for s in &mut self.spaces {
            f(&mut s.id);
            for i in &mut s.items {
                f(&mut i.id);
                i.root.iter_mut().for_each(|r| splits(r, f));
                for t in &mut i.tabs {
                    f(&mut t.id);
                    t.root.iter_mut().for_each(|r| splits(r, f));
                }
            }
        }
    }

    fn at_least_one(&mut self) {
        if self.spaces.iter().all(|s| s.quick) {
            let id = self.id();
            self.spaces.insert(0, Space { id, name: "Home".into(), icon: "house.fill".into(), color: "blue".into(), ..Default::default() });
        }
    }

    fn id(&mut self) -> u32 {
        self.next += 1;
        self.next
    }

    fn tab(&mut self, session: u32) -> Item {
        Item { id: self.id(), root: Some(Node::leaf(session)), ..Default::default() }
    }

    fn space(&mut self, id: u32) -> Result<&mut Space, String> {
        self.spaces.iter_mut().find(|s| s.id == id).ok_or_else(|| format!("no space {id}"))
    }

    fn items(&mut self) -> impl Iterator<Item = &mut Item> {
        self.spaces.iter_mut().flat_map(|s| s.items.iter_mut())
    }

    fn item(&mut self, id: u32) -> Result<&mut Item, String> {
        for i in self.items() {
            if i.id == id {
                return Ok(i);
            }
            if let Some(t) = i.tabs.iter_mut().find(|t| t.id == id) {
                return Ok(t);
            }
        }
        Err(format!("no tab or group {id}"))
    }

    /// One that is nowhere does not count as public.
    pub fn is_private(&self, session: u32) -> bool {
        let mut tabs = self.spaces.iter().flat_map(|s| &s.items).flat_map(|i| if i.group { i.tabs.iter().collect() } else { vec![i] });
        tabs.find(|t| t.sessions().contains(&session)).is_none_or(|t| t.private)
    }

    fn tab_of(&mut self, session: u32) -> Result<&mut Item, String> {
        self.items()
            .flat_map(|i| if i.group { i.tabs.iter_mut().collect::<Vec<_>>() } else { vec![i] })
            .find(|t| t.sessions().contains(&session))
            .ok_or_else(|| format!("no session {session}"))
    }

    /// Space, group and position of a tab or group.
    fn where_is(&self, id: u32) -> Result<(u32, Option<u32>, usize), String> {
        for s in &self.spaces {
            for (n, i) in s.items.iter().enumerate() {
                if i.id == id {
                    return Ok((s.id, None, n));
                }
                if let Some(m) = i.tabs.iter().position(|t| t.id == id) {
                    return Ok((s.id, Some(i.id), m));
                }
            }
        }
        Err(format!("no tab or group {id}"))
    }

    fn list(&mut self, space: u32, group: Option<u32>) -> Result<&mut Vec<Item>, String> {
        let s = self.space(space)?;
        match group {
            None => Ok(&mut s.items),
            Some(g) => s.items.iter_mut().find(|i| i.id == g && i.group).map(|i| &mut i.tabs).ok_or_else(|| format!("no group {g} in that space")),
        }
    }

    fn take(&mut self, id: u32) -> Result<Item, String> {
        let (s, g, n) = self.where_is(id)?;
        Ok(self.list(s, g)?.remove(n))
    }

    fn put(&mut self, item: Item, space: u32, group: Option<u32>, at: Option<usize>) -> Result<(), String> {
        let l = self.list(space, group)?;
        let at = at.unwrap_or(usize::MAX).min(l.len());
        l.insert(at, item);
        Ok(())
    }

    /// Drops sessions that are not in `alive`. Groups stay, like folders.
    pub fn keep(&mut self, alive: &HashSet<u32>) {
        let gone = |s: u32| !alive.contains(&s);
        let prune = |tabs: &mut Vec<Item>| {
            tabs.retain_mut(|t| {
                if let Some(r) = t.root.take() {
                    t.root = r.without(&gone);
                }
                t.group || t.root.is_some()
            })
        };
        for s in &mut self.spaces {
            prune(&mut s.items);
            s.items.iter_mut().for_each(|i| prune(&mut i.tabs));
        }
    }

    pub fn sessions(&self) -> HashSet<u32> {
        self.spaces.iter().flat_map(|s| s.items.iter()).flat_map(|i| i.sessions()).collect()
    }

    fn drop_session(&mut self, session: u32) {
        let mut alive = self.sessions();
        alive.remove(&session);
        self.keep(&alive);
    }

    /// How many lines are kept above a screen.
    pub fn lines(&self) -> usize {
        if self.history == 0 { 50_000 } else { self.history }
    }

    pub fn on(&self, option: &str) -> bool {
        // These cost money or decide something for the person, so only when asked to.
        self.options.get(option).copied().unwrap_or(!["carry_on", "after_limit", "agents_answer", "agents_end"].contains(&option))
    }

    /// Whether a session's state may call for someone, by the strictest of
    /// its tab, group and space.
    pub fn may_call(&self, session: u32, state: State) -> bool {
        if !state.needs() || (state == State::Done && !self.on("finished")) {
            return false;
        }
        for s in &self.spaces {
            for i in s.items.iter().filter(|i| i.sessions().contains(&session)) {
                let tab = i.tabs.iter().find(|t| t.sessions().contains(&session)).unwrap_or(i);
                let mutes = [&s.mute, &i.mute, &tab.mute];
                return !mutes.iter().any(|m| *m == "all") && (state != State::Done || mutes.iter().all(|m| m.is_empty()));
            }
        }
        true
    }

    pub fn ended(&mut self, session: u32) {
        let used = self.used();
        self.drop_session(session);
        self.sweep(used);
    }

    /// Those for quick terminals with something in them. One that was only just
    /// made is empty too, until its first session is there.
    fn used(&self) -> Vec<u32> {
        self.spaces.iter().filter(|s| s.quick && !s.items.is_empty()).map(|s| s.id).collect()
    }

    fn sweep(&mut self, used: Vec<u32>) {
        self.spaces.retain(|s| !(s.items.is_empty() && used.contains(&s.id)));
    }

    fn ordinary(&self) -> usize {
        self.spaces.iter().filter(|s| !s.quick).count()
    }

    /// The space a new session would land in.
    pub fn target(&mut self, p: &Place) -> Result<&Space, String> {
        let near = p.split.or(p.near);
        let id = match (near.and_then(|s| self.tab_of(s).ok().map(|t| t.id)), p.space) {
            (Some(tab), _) => self.where_is(tab)?.0,
            (None, Some(s)) => s,
            _ => self.spaces[0].id,
        };
        self.space(id).map(|s| &*s)
    }

    pub fn started(&mut self, session: u32, p: &Place) -> Result<(), String> {
        let space = self.target(p)?.id;
        let tab = Item { private: p.private, color: p.color.clone(), ..self.tab(session) };
        if let Some(w) = p.split {
            return self.beside(tab.root.unwrap(), w, p.down, false);
        }
        self.put(tab, space, p.group, None)
    }

    /// Where a session is, to bring it back there; and whether that is a
    /// quick terminal, which is not worth it.
    pub fn place(&mut self, session: u32) -> (Place, bool) {
        let Ok(tab) = self.tab_of(session).cloned() else { return Default::default() };
        let Ok((space, group, _)) = self.where_is(tab.id) else { return Default::default() };
        let quick = self.space(space).is_ok_and(|s| s.quick);
        (Place { space: Some(space), group, private: tab.private, color: tab.color, ..Default::default() }, quick)
    }

    fn beside(&mut self, node: Node, with: u32, down: bool, before: bool) -> Result<(), String> {
        let id = self.id();
        let tab = self.tab_of(with)?;
        if tab.sessions().len() + node.sessions().len() > PANES {
            return Err(format!("a tab holds up to {PANES} sessions"));
        }
        let old = tab.root.as_mut().unwrap().find(with).unwrap();
        let parts = if before { vec![node, old.clone()] } else { vec![old.clone(), node] };
        *old = Node { id, session: None, down, ratio: 0.5, parts };
        Ok(())
    }

    /// Either all of the edit happens or none of it.
    pub fn edit(&mut self, e: Edit) -> Done {
        let mut l = self.clone();
        let r = l.apply(e)?;
        l.sweep(self.used());
        *self = l;
        Ok(r)
    }

    fn apply(&mut self, e: Edit) -> Done {
        match e {
            Edit::AddSpace { name, icon, color, quick } => {
                let id = self.id();
                let icon = if icon.is_empty() { "circle.fill".into() } else { icon };
                let color = if color.is_empty() {
                    // One that is not in use yet.
                    let all = ["blue", "purple", "pink", "orange", "green", "teal", "red", "yellow", "indigo", "mint"];
                    all.iter().find(|c| !self.spaces.iter().any(|s| s.color == **c)).unwrap_or(&"blue").to_string()
                } else {
                    color
                };
                let at = if quick { self.spaces.len() } else { self.ordinary() };
                self.spaces.insert(at, Space { id, name, icon, color, quick, ..Default::default() });
                return Ok(Some(id));
            }
            Edit::Set { id, name, color, icon, folder, collapsed, mute, private } => {
                if mute.as_ref().is_some_and(|m| !["", "done", "all"].contains(&m.as_str())) {
                    return Err("mute is empty, done or all".into());
                }
                if private.is_some() && self.item(id).map_or(true, |i| i.group) {
                    return Err("only a tab can be private".into());
                }
                if let Ok(s) = self.space(id) {
                    s.name = name.filter(|n| !n.is_empty()).unwrap_or(std::mem::take(&mut s.name));
                    s.color = color.unwrap_or(std::mem::take(&mut s.color));
                    s.icon = icon.filter(|n| !n.is_empty()).unwrap_or(std::mem::take(&mut s.icon));
                    s.mute = mute.unwrap_or(std::mem::take(&mut s.mute));
                    s.folder = folder.unwrap_or(std::mem::take(&mut s.folder));
                } else {
                    let i = self.item(id)?;
                    i.name = name.unwrap_or(std::mem::take(&mut i.name));
                    i.color = color.unwrap_or(std::mem::take(&mut i.color));
                    i.mute = mute.unwrap_or(std::mem::take(&mut i.mute));
                    i.collapsed = collapsed.unwrap_or(i.collapsed);
                    i.private = private.unwrap_or(i.private);
                }
            }
            Edit::History { lines } => self.history = if lines == 0 { 0 } else { lines.clamp(100, 1_000_000) },
            Edit::Option { key, on } => drop(self.options.insert(key, on)),
            Edit::Swap { a, b } => {
                if a == b {
                    return Ok(None);
                }
                let private = self.tab_of(a)?.private || self.tab_of(b)?.private;
                (self.tab_of(a)?.private, self.tab_of(b)?.private) = (private, private);
                // By way of a number no session has.
                for (from, to) in [(a, u32::MAX), (b, a), (u32::MAX, b)] {
                    self.tab_of(from)?.root.as_mut().unwrap().find(from).unwrap().session = Some(to);
                }
            }
            Edit::Env { id, key, value } => {
                let ok = !key.is_empty() && !key.starts_with(|c: char| c.is_ascii_digit()) && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
                if !ok || value.contains('\0') {
                    return Err(format!("{key:?} is not a name for a variable"));
                }
                let s = self.space(id)?;
                if value.is_empty() { s.env.remove(&key) } else { s.env.insert(key, value) };
            }
            Edit::MoveSpace { id, to } => {
                let n = self.spaces.iter().position(|s| s.id == id).ok_or("no such space")?;
                let s = self.spaces.remove(n);
                let at = if s.quick { self.spaces.len() } else { to.min(self.ordinary()) };
                self.spaces.insert(at, s);
            }
            Edit::DeleteSpace { id } => {
                let n = self.spaces.iter().position(|s| s.id == id).ok_or("no such space")?;
                if !self.spaces[n].quick && self.ordinary() == 1 {
                    return Err("this is the only space".into());
                }
                let s = self.spaces.remove(n);
                self.spaces[n.saturating_sub(1)].items.extend(s.items);
            }
            Edit::Group { tabs, name, color } => {
                let first = *tabs.first().ok_or("no tabs to group")?;
                let (space, group, at) = self.where_is(first)?;
                let at = match group {
                    Some(g) => self.where_is(g)?.2 + 1,
                    None => at,
                };
                let id = self.id();
                let mut g = Item { id, group: true, name: if name.is_empty() { "Group".into() } else { name }, color, ..Default::default() };
                for t in tabs {
                    if self.item(t)?.group {
                        return Err("a group cannot go into a group".into());
                    }
                    g.tabs.push(self.take(t)?);
                }
                self.put(g, space, None, Some(at))?;
                return Ok(Some(id));
            }
            Edit::AddGroup { space, name } => {
                let id = self.id();
                self.put(Item { id, group: true, name, ..Default::default() }, space, None, None)?;
                return Ok(Some(id));
            }
            Edit::Ungroup { id } => {
                if !self.item(id)?.group {
                    return Err("that is not a group".into());
                }
                let (space, _, at) = self.where_is(id)?;
                let g = self.take(id)?;
                self.list(space, None)?.splice(at..at, g.tabs);
            }
            Edit::Move { id, space, group, at } => {
                let item = self.take(id)?;
                if item.group && group.is_some() {
                    return Err("a group cannot go into a group".into());
                }
                self.put(item, space, group, at)?;
            }
            Edit::Join { session, with, down, before } => {
                if session == with {
                    return Err("a session cannot be next to itself".into());
                }
                let private = self.tab_of(session)?.private;
                self.tab_of(with)?.private |= private;
                self.drop_session(session);
                self.beside(Node::leaf(session), with, down, before)?;
            }
            Edit::JoinTab { id, with, down, before } => {
                if self.item(id)?.group {
                    return Err("open the group first".into());
                }
                if self.tab_of(with)?.id == id {
                    return Err("that is the same tab".into());
                }
                let private = self.item(id)?.private;
                self.tab_of(with)?.private |= private;
                let node = self.take(id)?.root.ok_or("that tab is empty")?;
                self.beside(node, with, down, before)?;
            }
            Edit::Break { session } => {
                let old = self.tab_of(session)?.clone();
                if old.sessions().len() < 2 {
                    return Err("it already has a tab of its own".into());
                }
                let (space, group, at) = self.where_is(old.id)?;
                self.drop_session(session);
                let mut tab = self.tab(session);
                tab.color = old.color;
                tab.private = old.private;
                let id = tab.id;
                self.put(tab, space, group, Some(at + 1))?;
                return Ok(Some(id));
            }
            Edit::SplitToGroup { id } => {
                let (space, group, at) = self.where_is(id)?;
                let old = self.take(id)?;
                let tabs: Vec<Item> = old.sessions().into_iter().map(|s| Item { private: old.private, ..self.tab(s) }).collect();
                if old.group || tabs.len() < 2 {
                    return Err("that tab is not split".into());
                }
                if let Some(g) = group {
                    // Already in a group: its tabs simply join it.
                    self.list(space, Some(g))?.splice(at..at, tabs);
                } else {
                    let name = if old.name.is_empty() { "Group".into() } else { old.name };
                    let g = Item { id, group: true, name, color: old.color, tabs, ..Default::default() };
                    self.put(g, space, None, Some(at))?;
                }
            }
            Edit::GroupToSplit { id } => {
                let (space, _, at) = self.where_is(id)?;
                let old = self.take(id)?;
                let all = old.sessions();
                if !old.group || all.is_empty() {
                    return Err("there is nothing in that group".into());
                }
                if all.len() > PANES {
                    return Err(format!("a tab holds up to {PANES} sessions"));
                }
                let private = old.tabs.iter().any(|t| t.private);
                let mut parts: Vec<Node> = old.tabs.into_iter().filter_map(|t| t.root).collect();
                let mut root = parts.pop().unwrap();
                while let Some(p) = parts.pop() {
                    root = Node { id: self.id(), parts: vec![p, root], ..Default::default() };
                }
                root.even();
                self.put(Item { id, name: old.name, color: old.color, private, root: Some(root), ..Default::default() }, space, None, Some(at))?;
            }
            Edit::Ratio { id, ratio } => {
                let n = self.items().flat_map(|i| i.root.iter_mut().chain(i.tabs.iter_mut().filter_map(|t| t.root.as_mut()))).find_map(|r| r.by_id(id));
                n.ok_or("no such split")?.ratio = if ratio.is_finite() { ratio.clamp(0.08, 0.92) } else { 0.5 };
            }
            Edit::Even { id } => {
                if let Some(r) = &mut self.item(id)?.root {
                    r.even();
                }
            }
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn with(n: u32) -> Layout {
        let mut l = Layout::new();
        for s in 1..=n {
            l.started(s + 100, &Place::default()).unwrap();
        }
        l
    }

    /// `Home[101 {Group: 102 103|104}]`; `|` right, `/` below.
    fn show(l: &Layout) -> String {
        fn node(n: &Node) -> String {
            match n.session {
                Some(s) => s.to_string(),
                None => format!("({}{}{})", node(&n.parts[0]), if n.down { "/" } else { "|" }, node(&n.parts[1])),
            }
        }
        fn item(i: &Item) -> String {
            match &i.root {
                Some(r) => node(r),
                None => format!("{{{}: {}}}", i.name, i.tabs.iter().map(item).collect::<Vec<_>>().join(" ")),
            }
        }
        l.spaces.iter().map(|s| format!("{}[{}]", s.name, s.items.iter().map(item).collect::<Vec<_>>().join(" "))).collect::<Vec<_>>().join(" ")
    }

    fn tab(l: &mut Layout, s: u32) -> u32 {
        l.tab_of(s).unwrap().id
    }

    #[test]
    fn private_stays_private() {
        fn hide(l: &mut Layout, s: u32) {
            let id = tab(l, s);
            l.edit(serde_json::from_str(&format!(r#"{{"op":"set","id":{id},"private":true}}"#)).unwrap()).unwrap();
        }
        fn is(l: &mut Layout, s: u32) -> bool { l.tab_of(s).unwrap().private }
        let mut l = with(5);
        hide(&mut l, 101);
        assert!(is(&mut l, 101) && !is(&mut l, 102));
        // Whatever it is put next to, and wherever it is taken.
        l.edit(Edit::Join { session: 101, with: 102, down: false, before: false }).unwrap();
        assert!(is(&mut l, 102));
        l.edit(Edit::Break { session: 101 }).unwrap();
        assert!(is(&mut l, 101) && is(&mut l, 102));
        let t = tab(&mut l, 102);
        l.edit(Edit::JoinTab { id: t, with: 103, down: false, before: false }).unwrap();
        assert!(is(&mut l, 103));
        let t = tab(&mut l, 103);
        l.edit(Edit::SplitToGroup { id: t }).unwrap();
        assert!(is(&mut l, 102) && is(&mut l, 103));
        l.edit(Edit::Swap { a: 103, b: 104 }).unwrap();
        assert!(is(&mut l, 103) && is(&mut l, 104) && !is(&mut l, 105));
        l.started(106, &Place { split: Some(104), ..Default::default() }).unwrap();
        assert!(is(&mut l, 106));
        let (a, b) = (tab(&mut l, 105), tab(&mut l, 101));
        let g = l.edit(Edit::Group { tabs: vec![a, b], name: "".into(), color: "".into() }).unwrap().unwrap();
        l.edit(Edit::GroupToSplit { id: g }).unwrap();
        assert!(is(&mut l, 105));
        // On disk too, and not for what is no tab.
        let text = serde_json::to_string(&l).unwrap();
        assert!(is(&mut Layout::load(&text, &l.sessions()).unwrap(), 101));
        let home = l.spaces[0].id;
        assert!(l.edit(serde_json::from_str(&format!(r#"{{"op":"set","id":{home},"private":true}}"#)).unwrap()).is_err());
    }

    #[test]
    fn spaces() {
        let mut l = with(3);
        assert_eq!(show(&l), "Home[101 102 103]");
        let w = l.edit(Edit::AddSpace { name: "Work".into(), icon: "".into(), color: "".into(), quick: false }).unwrap().unwrap();
        assert_ne!(l.spaces[1].color, l.spaces[0].color);
        let t = tab(&mut l, 102);
        l.edit(Edit::Move { id: t, space: w, group: None, at: None }).unwrap();
        l.started(104, &Place { near: Some(102), ..Default::default() }).unwrap();
        assert_eq!(show(&l), "Home[101 103] Work[102 104]");
        let t = tab(&mut l, 101);
        let g = l.edit(Edit::Group { tabs: vec![t], name: "G".into(), color: "".into() }).unwrap().unwrap();
        l.edit(Edit::Move { id: g, space: w, group: None, at: Some(1) }).unwrap();
        assert_eq!(show(&l), "Home[103] Work[102 {G: 101} 104]");
        l.edit(Edit::DeleteSpace { id: w }).unwrap();
        assert_eq!(show(&l), "Home[103 102 {G: 101} 104]");
        let home = l.spaces[0].id;
        assert!(l.edit(Edit::DeleteSpace { id: home }).is_err());
    }

    #[test]
    fn splits() {
        let mut l = with(3);
        l.edit(Edit::Join { session: 102, with: 101, down: false, before: false }).unwrap();
        l.edit(Edit::Join { session: 103, with: 102, down: true, before: false }).unwrap();
        assert_eq!(show(&l), "Home[(101|(102/103))]");
        // Rearranging within the same tab.
        l.edit(Edit::Join { session: 101, with: 103, down: false, before: false }).unwrap();
        assert_eq!(show(&l), "Home[(102/(103|101))]");
        assert!(l.edit(Edit::Join { session: 101, with: 101, down: false, before: false }).is_err());
        l.edit(Edit::Break { session: 103 }).unwrap();
        assert_eq!(show(&l), "Home[(102/101) 103]");
        l.ended(102);
        assert_eq!(show(&l), "Home[101 103]");
        l.started(104, &Place { split: Some(103), down: true, ..Default::default() }).unwrap();
        assert_eq!(show(&l), "Home[101 (103/104)]");
        let (a, b) = (tab(&mut l, 101), tab(&mut l, 103));
        assert!(l.edit(Edit::JoinTab { id: b, with: 103, down: false, before: false }).is_err());
        l.edit(Edit::JoinTab { id: b, with: 101, down: false, before: false }).unwrap();
        assert_eq!(show(&l), "Home[(101|(103/104))]");
        l.edit(Edit::Even { id: a }).unwrap();
        assert_eq!(l.spaces[0].items[0].root.as_ref().unwrap().ratio, 0.5);
    }

    #[test]
    fn groups() {
        let mut l = with(4);
        let ids: Vec<u32> = (101..=103).map(|s| tab(&mut l, s)).collect();
        let g = l.edit(Edit::Group { tabs: ids[..2].to_vec(), name: "".into(), color: "red".into() }).unwrap().unwrap();
        assert_eq!(show(&l), "Home[{Group: 101 102} 103 104]");
        let home = l.spaces[0].id;
        l.edit(Edit::Move { id: ids[2], space: home, group: Some(g), at: Some(0) }).unwrap();
        assert_eq!(show(&l), "Home[{Group: 103 101 102} 104]");
        l.edit(Edit::GroupToSplit { id: g }).unwrap();
        assert_eq!(show(&l), "Home[(103|(101|102)) 104]");
        assert!((l.spaces[0].items[0].root.as_ref().unwrap().ratio - 1.0 / 3.0).abs() < 1e-9);
        l.edit(Edit::SplitToGroup { id: g }).unwrap();
        assert_eq!(show(&l), "Home[{Group: 103 101 102} 104]");
        assert_eq!(l.spaces[0].items[0].color, "red");
        for s in 101..=103 {
            l.ended(s);
        }
        assert_eq!(show(&l), "Home[{Group: } 104]");
        l.edit(Edit::Ungroup { id: g }).unwrap();
        assert_eq!(show(&l), "Home[104]");
    }

    #[test]
    fn swap_and_sides() {
        let mut l = with(3);
        l.edit(Edit::Join { session: 102, with: 101, down: false, before: true }).unwrap();
        assert_eq!(show(&l), "Home[(102|101) 103]");
        l.edit(Edit::Swap { a: 102, b: 103 }).unwrap();
        assert_eq!(show(&l), "Home[(103|101) 102]");
        l.edit(Edit::Swap { a: 101, b: 103 }).unwrap();
        assert_eq!(show(&l), "Home[(101|103) 102]");
        assert!(l.edit(Edit::Swap { a: 101, b: 9 }).is_err());
        assert_eq!(show(&l), "Home[(101|103) 102]");
    }

    #[test]
    fn muting() {
        let mut l = with(2);
        let (home, t) = (l.spaces[0].id, tab(&mut l, 101));
        let g = l.edit(Edit::Group { tabs: vec![t], name: "".into(), color: "".into() }).unwrap().unwrap();
        let mute = |l: &mut Layout, id, m: &str| {
            l.edit(Edit::Set { id, name: None, color: None, icon: None, folder: None, collapsed: None, mute: Some(m.into()), private: None })
        };
        assert!(l.may_call(101, State::Done) && !l.may_call(101, State::Working));
        mute(&mut l, g, "done").unwrap();
        assert!(!l.may_call(101, State::Done) && l.may_call(101, State::Approval) && l.may_call(102, State::Done));
        mute(&mut l, home, "all").unwrap();
        assert!(!l.may_call(101, State::Approval) && !l.may_call(102, State::Error));
        mute(&mut l, home, "").unwrap();
        mute(&mut l, t, "all").unwrap();
        assert!(!l.may_call(101, State::Approval));
        l.edit(Edit::Option { key: "finished".into(), on: false }).unwrap();
        assert!(!l.may_call(102, State::Done) && l.may_call(102, State::Error));
        assert!(mute(&mut l, t, "loud").is_err());
    }

    #[test]
    fn a_failed_edit_changes_nothing() {
        let mut l = with(2);
        let g = tab(&mut l, 101);
        let g = l.edit(Edit::Group { tabs: vec![g], name: "G".into(), color: "".into() }).unwrap().unwrap();
        let before = l.clone();
        assert!(l.edit(Edit::Move { id: g, space: 9999, group: None, at: None }).is_err());
        let home = l.spaces[0].id;
        assert!(l.edit(Edit::Move { id: g, space: home, group: Some(g), at: None }).is_err());
        assert!(l.edit(Edit::Env { id: home, key: "A B".into(), value: "x".into() }).is_err());
        assert!(l.edit(Edit::Group { tabs: vec![g], name: "".into(), color: "".into() }).is_err());
        assert_eq!(l, before);
    }

    #[test]
    fn spaces_and_groups_come_back_without_sessions() {
        let mut l = with(2);
        let t = tab(&mut l, 101);
        l.edit(Edit::Group { tabs: vec![t], name: "Api".into(), color: "".into() }).unwrap();
        let home = l.spaces[0].id;
        l.edit(Edit::Env { id: home, key: "X".into(), value: "1".into() }).unwrap();
        let back = Layout::load(&serde_json::to_string(&l).unwrap(), &HashSet::new()).unwrap();
        assert_eq!(show(&back), "Home[{Api: }]");
        assert_eq!(back.spaces[0].env["X"], "1");
        assert!(Layout::load("rubbish", &HashSet::new()).is_err());
        let back = Layout::load(&serde_json::to_string(&l).unwrap(), &[101].into()).unwrap();
        assert_eq!(show(&back), "Home[{Api: 101}]");
    }

    #[test]
    fn quick_terminals_leave_nothing_behind() {
        let mut l = Layout::new();
        l.started(1, &Place::default()).unwrap();
        let add = |l: &mut Layout, quick| l.edit(Edit::AddSpace { name: "Q".into(), icon: "".into(), color: "".into(), quick }).unwrap().unwrap();
        let q = add(&mut l, true);
        let w = add(&mut l, false);
        // Always last, and there until its first session comes.
        l.edit(Edit::MoveSpace { id: l.spaces[0].id, to: 9 }).unwrap();
        assert_eq!(l.spaces.iter().map(|s| s.quick).collect::<Vec<_>>(), [false, false, true]);
        for s in [2, 3] {
            l.started(s, &Place { space: Some(q), ..Default::default() }).unwrap();
        }
        l.ended(2);
        assert!(l.space(q).is_ok());
        // The last one, kept as an ordinary tab.
        let t = l.tab_of(3).unwrap().id;
        l.edit(Edit::Move { id: t, space: w, group: None, at: None }).unwrap();
        assert!(l.space(q).is_err() && l.sessions().contains(&3));
        let q = add(&mut l, true);
        l.started(4, &Place { space: Some(q), ..Default::default() }).unwrap();
        l.ended(4);
        assert!(l.space(q).is_err());
        // One from before, empty.
        let mut old = l.clone();
        old.spaces.insert(0, Space { id: 99, name: "Quick".into(), icon: "bolt.fill".into(), ..Default::default() });
        let l = Layout::load(&serde_json::to_string(&old).unwrap(), &old.sessions()).unwrap();
        assert!(l.spaces.iter().all(|s| !s.quick && s.id != 99));
    }

    #[test]
    fn mends_what_someone_edited() {
        let text = r#"{"spaces":[{"id":4,"name":"A","items":[
            {"id":4,"root":{"parts":[{"session":1},{"parts":[{"session":1},{"session":2}]}],"ratio":7}},
            {"id":9,"root":{"parts":[]}}, {"id":9,"group":true,"tabs":[{"root":{"session":3}},{"group":true}]}]}]}"#;
        let l = Layout::load(text, &[1, 2, 3].into()).unwrap();
        assert_eq!(show(&l), "A[(1|2) {: 3}]");
        let mut ids = Vec::new();
        l.clone().each_id(&mut |i| ids.push(*i));
        let all: HashSet<_> = ids.iter().copied().collect();
        assert_eq!((all.len(), all.contains(&0)), (ids.len(), false));
    }
}
