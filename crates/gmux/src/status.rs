//! What a session is doing and whether it needs someone. Programs say so
//! themselves with OSC 7501; for those that do not, the title, notifications,
//! progress and the shell's command marks have to do.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};

/// Shorter commands finish while someone is still looking.
const LONG: Duration = Duration::from_secs(4);
const RECORDS: usize = 256;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    #[default]
    Idle,
    Done,
    Error,
    Working,
    Auth,
    Question,
    Approval,
}

impl State {
    pub fn name(self) -> &'static str {
        match self {
            State::Idle => "idle",
            State::Done => "done",
            State::Error => "error",
            State::Working => "working",
            State::Auth => "auth",
            State::Question => "question",
            State::Approval => "approval",
        }
    }

    /// Cannot go on without someone; looking at it is not enough.
    pub fn blocked(self) -> bool {
        self >= State::Auth
    }

    pub fn needs(self) -> bool {
        !matches!(self, State::Idle | State::Working)
    }
}

#[derive(Clone, PartialEq, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Record {
    pub state: State,
    pub message: String,
    pub progress: Option<u8>,
}

#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Status {
    /// By id; the program itself has an empty one.
    records: BTreeMap<String, (u64, Record)>,
    turn: u64,
    /// The program speaks OSC 7501, so nothing is guessed.
    reports: bool,
    guess: Record,
    spinning: bool,
    /// The person wants to come back to it.
    pub marked: bool,
    #[serde(skip)]
    command: Option<Instant>,
}

impl Status {
    pub fn report(&mut self, id: &str, r: Record) {
        self.reports = true;
        self.guess = Record::default();
        self.turn += 1;
        self.records.insert(id.into(), (self.turn, r));
        if self.records.len() > RECORDS {
            let oldest = self.records.iter().min_by_key(|(_, r)| r.0).map(|(k, _)| k.clone());
            self.records.remove(&oldest.unwrap());
        }
    }

    /// The record and those beneath it; all of them for an empty id.
    pub fn clear(&mut self, id: &str) {
        self.records.retain(|k, _| !id.is_empty() && k != id && !k.strip_prefix(id).is_some_and(|r| r.starts_with('/')));
    }

    /// The program that reported has ended.
    pub fn program_ended(&mut self) {
        self.records.retain(|_, r| matches!(r.1.state, State::Done | State::Error));
        self.reports = false;
        self.spinning = false;
        if self.guess.state == State::Working || self.guess.state.blocked() {
            self.guess = Record::default();
        }
    }

    pub fn command_started(&mut self) {
        self.command = Some(Instant::now());
        self.guess = Record::default();
    }

    /// `agent`: it was one, whose own report counts, not that it was closed.
    pub fn command_ended(&mut self, code: Option<i32>, agent: bool, now: Instant) {
        let long = self.command.take().is_some_and(|t| now.duration_since(t) >= LONG);
        if !long || agent || !self.records.is_empty() {
            return;
        }
        // Stopped by the person at the keyboard: no news.
        self.guess = match code {
            Some(130 | 143) => return,
            Some(0) | None => Record { state: State::Done, message: "Command finished".into(), progress: None },
            Some(c) => Record { state: State::Error, message: format!("Command failed ({c})"), progress: None },
        };
    }

    /// Whether the title shows a spinner.
    pub fn title(&mut self, spinning: bool) {
        let was = std::mem::replace(&mut self.spinning, spinning);
        if self.reports || was == spinning {
            return;
        }
        self.guess = Record { state: if spinning { State::Working } else { State::Done }, ..Default::default() };
    }

    pub fn progress(&mut self, on: bool, failed: bool, percent: Option<u8>) {
        if self.reports || (self.spinning && !failed) {
            return;
        }
        self.guess = if failed {
            Record { state: State::Error, ..Default::default() }
        } else if on {
            Record { state: State::Working, message: String::new(), progress: percent }
        } else if self.guess.state == State::Working {
            Record::default()
        } else {
            return;
        };
    }

    pub fn notification(&mut self, title: &str, body: &str) {
        if self.reports {
            return;
        }
        let all = format!("{title} {body}").to_lowercase();
        let has = |w: &[&str]| w.iter().any(|w| all.contains(w));
        let state = if has(&["permission", "approv", "allow"]) {
            State::Approval
        } else if has(&["question", "input", "waiting for you", "answer"]) {
            State::Question
        } else if has(&["error", "failed"]) {
            State::Error
        } else {
            State::Done
        };
        self.guess = Record { state, message: if body.is_empty() { title } else { body }.into(), progress: None };
    }

    pub fn bell(&mut self) {
        if !self.reports && self.guess.state < State::Working {
            self.guess = Record { state: State::Done, message: "Rang the bell".into(), progress: None };
        }
    }

    /// Someone looked: what is finished needs no one any more.
    pub fn seen(&mut self) {
        self.marked = false;
        for r in self.records.values_mut().map(|r| &mut r.1).chain([&mut self.guess]) {
            if matches!(r.state, State::Done | State::Error) {
                *r = Record::default();
            }
        }
    }

    /// Someone typed. A guess that it waited is over; a program that reports says so itself.
    pub fn typed(&mut self) {
        if self.guess.state.blocked() {
            self.guess = Record::default();
        }
    }

    /// The most urgent of it all, the program's own word first among equals.
    pub fn now(&self) -> Record {
        let mut best = &self.guess;
        for (_, r) in self.records.values() {
            if r.state > best.state || (best.message.is_empty() && r.state == best.state) {
                best = r;
            }
        }
        if self.marked && best.state == State::Idle {
            return Record { state: State::Done, ..best.clone() };
        }
        best.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rec(state: State) -> Record {
        Record { state, ..Default::default() }
    }

    #[test]
    fn records() {
        let mut s = Status::default();
        s.report("", rec(State::Working));
        s.report("a", rec(State::Done));
        s.report("a/b", rec(State::Approval));
        s.report("ab", rec(State::Idle));
        assert_eq!(s.now().state, State::Approval);
        s.seen();
        assert_eq!(s.now().state, State::Approval, "looking does not approve anything");
        s.clear("a");
        assert_eq!((s.now().state, s.records.len()), (State::Working, 2));
        s.report("", rec(State::Error));
        s.program_ended();
        assert_eq!(s.now().state, State::Error, "an error outlives the program");
        s.seen();
        assert_eq!(s.now().state, State::Idle);
        s.clear("");
        assert!(s.records.is_empty());
        for i in 0..300 {
            s.report(&i.to_string(), rec(State::Idle));
        }
        assert_eq!(s.records.len(), RECORDS);
    }

    #[test]
    fn guesses() {
        let mut s = Status::default();
        s.title(false);
        assert_eq!(s.now().state, State::Idle, "never worked, so not done");
        s.title(true);
        assert_eq!(s.now().state, State::Working);
        s.notification("Cursor", "Needs approval to run a command");
        assert_eq!(s.now().state, State::Approval);
        s.typed();
        assert_eq!(s.now().state, State::Idle);
        s.title(false);
        assert_eq!(s.now().state, State::Done);
        // A program that reports is believed over all of that.
        s.report("", rec(State::Idle));
        s.title(true);
        s.title(false);
        s.bell();
        s.notification("x", "permission");
        assert_eq!(s.now().state, State::Idle);
    }

    #[test]
    fn commands() {
        let run = |code, agent, secs| {
            let mut s = Status::default();
            s.command_started();
            s.command_ended(code, agent, Instant::now() + Duration::from_secs(secs));
            s.now().state
        };
        assert_eq!(run(Some(0), false, 9), State::Done);
        assert_eq!(run(Some(2), false, 9), State::Error);
        assert_eq!(run(Some(130), false, 9), State::Idle);
        assert_eq!(run(Some(2), false, 1), State::Idle);
        assert_eq!(run(Some(0), true, 9), State::Idle);
        let mut s = Status::default();
        s.command_ended(Some(1), false, Instant::now());
        assert_eq!(s.now().state, State::Idle, "an empty line is no command");
    }
}
