//! Forced-mate search.
//!
//! `mates_in(pos, n)` answers "can the side to move force checkmate in at
//! most `n` of its own moves?" by AND/OR search: some attacker move such
//! that every defender reply still allows mate in `n - 1`. A transposition
//! table stores proven and disproven results; checks are tried first; on
//! the attacker's last move only checks are considered (only a check can
//! mate).
//!
//! The root deepens one move at a time with a full-width search, so the
//! first mate found is the shortest. If the node budget runs out, the
//! solver retries with a forcing search (attacker plays only checks), which
//! is much cheaper and still sound, and reports which method found the mate
//! and which shorter mates were ruled out.

use crate::board::{Move, Position};
use std::collections::HashMap;
use std::time::Instant;

/// Longest mate the solver accepts a request for.
pub const MAX_MATE_MOVES: u8 = 10;

/// How a mate was found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MateMethod {
    /// Every attacker move was considered: the mate is the shortest.
    FullWidth,
    /// Only checking moves were considered after the full-width budget ran
    /// out; a shorter mate with a quiet move was not ruled out.
    ForcingChecks,
}

/// Result of a solve.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MateOutcome {
    /// Forced mate in `moves`.
    Mate {
        /// Attacker moves to mate.
        moves: u8,
        /// How it was found.
        method: MateMethod,
        /// No mate in fewer than this many moves exists (proven).
        no_mate_below: u8,
    },
    /// Proven: no forced mate within the requested number of moves.
    NoMate {
        /// The requested limit.
        within: u8,
    },
    /// The budget ran out; no mate in fewer than `no_mate_below` moves.
    Unknown {
        /// Proven lower bound.
        no_mate_below: u8,
    },
    /// The side to move is already checkmated.
    AlreadyCheckmate,
    /// The side to move is stalemated.
    Stalemate,
}

/// Full report, ready to show or speak.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MateReport {
    /// Outcome.
    pub outcome: MateOutcome,
    /// Main line in UCI (attacker, best defence, attacker, ...).
    pub line_uci: Vec<String>,
    /// The same line in SAN.
    pub line_san: Vec<String>,
    /// Search nodes visited.
    pub nodes: u64,
    /// Notes about the input (for example, adjusted castling rights).
    pub notes: Vec<String>,
}

#[derive(Clone, Copy, Default)]
struct Entry {
    /// Smallest n with a proven mate in <= n (0 = none proven).
    mate_in: u8,
    best: Option<Move>,
    /// Largest n with a proven "no mate in <= n".
    no_mate_upto: u8,
}

/// Most transposition-table entries kept. The table is only a cache, so a
/// full table costs speed, never correctness; the cap keeps a large node
/// budget from exhausting memory (on iPhone the system ends apps that do).
/// 6M entries stays below the table's resize to 2^24 buckets: roughly
/// 150 MB at most.
pub const MAX_TABLE_ENTRIES: usize = 6_000_000;

/// Nodes between wall-clock checks.
const DEADLINE_CHECK_NODES: u64 = 1024;

struct Search {
    checks_only: bool,
    budget: u64,
    nodes: u64,
    exhausted: bool,
    deadline: Option<Instant>,
    timed_out: bool,
    tt: HashMap<u64, Entry>,
    max_entries: usize,
}

impl Search {
    fn new(checks_only: bool, budget: u64, max_entries: usize, deadline: Option<Instant>) -> Self {
        Self {
            checks_only,
            budget,
            nodes: 0,
            exhausted: false,
            deadline,
            timed_out: false,
            tt: HashMap::new(),
            max_entries,
        }
    }

    /// A mating move if the side to move forces mate in at most `n` moves.
    /// `None` means "no" unless `self.exhausted` is set.
    fn mates_in(&mut self, pos: &Position, n: u8) -> Option<Move> {
        if n == 0 || self.exhausted {
            return None;
        }
        let key = pos.hash();
        if let Some(e) = self.tt.get(&key) {
            if e.mate_in != 0 && e.mate_in <= n {
                return e.best;
            }
            if e.no_mate_upto >= n {
                return None;
            }
        }
        self.nodes += 1;
        if self.nodes > self.budget {
            self.exhausted = true;
            return None;
        }
        // Wall-clock limit: looked at on the first node and every 1024th.
        if (self.nodes - 1) % DEADLINE_CHECK_NODES == 0
            && self.deadline.is_some_and(|d| Instant::now() >= d)
        {
            self.exhausted = true;
            self.timed_out = true;
            return None;
        }
        // Order: checks, then captures by value, then quiet moves.
        let mut candidates: Vec<(Move, Position, bool, u8)> = pos
            .legal_moves()
            .into_iter()
            .map(|m| {
                let next = pos.make(m);
                let check = next.in_check();
                (m, next, check, pos.capture_value(m))
            })
            .filter(|c| c.2 || (n > 1 && !self.checks_only))
            .collect();
        candidates.sort_by_key(|c| std::cmp::Reverse((c.2, c.3)));
        for (m, next, check, _) in candidates {
            let mut replies = next.legal_moves();
            if replies.is_empty() {
                if check {
                    self.store_mate(key, 1, m);
                    return Some(m);
                }
                continue; // stalemate is not a win
            }
            if n == 1 {
                continue;
            }
            // Defender: try likely refutations first (captures, king moves).
            replies.sort_by_key(|&r| std::cmp::Reverse(next.capture_value(r)));
            let mut refuted = false;
            for r in replies {
                if self.mates_in(&next.make(r), n - 1).is_none() {
                    refuted = true;
                    break;
                }
            }
            if self.exhausted {
                return None;
            }
            if !refuted {
                self.store_mate(key, n, m);
                return Some(m);
            }
        }
        if !self.exhausted {
            if let Some(e) = self.slot(key) {
                e.no_mate_upto = e.no_mate_upto.max(n);
            }
        }
        None
    }

    /// The entry for `key`, unless the table is full and `key` is new.
    fn slot(&mut self, key: u64) -> Option<&mut Entry> {
        if self.tt.len() >= self.max_entries && !self.tt.contains_key(&key) {
            return None;
        }
        Some(self.tt.entry(key).or_default())
    }

    fn store_mate(&mut self, key: u64, n: u8, m: Move) {
        if let Some(e) = self.slot(key) {
            if e.mate_in == 0 || n < e.mate_in {
                e.mate_in = n;
                e.best = Some(m);
            }
        }
    }

    /// Smallest k <= n with a forced mate, if any.
    fn shortest(&mut self, pos: &Position, n: u8) -> Option<(u8, Move)> {
        (1..=n).find_map(|k| self.mates_in(pos, k).map(|m| (k, m)))
    }

    /// Main line: fastest mate for the attacker, longest resistance for the
    /// defender.
    fn principal_variation(&mut self, root: &Position, n: u8) -> Vec<Move> {
        let mut line = Vec::new();
        let mut pos = *root;
        let mut k = n;
        while let Some((_, m)) = self.shortest(&pos, k) {
            line.push(m);
            pos = pos.make(m);
            let replies = pos.legal_moves();
            if replies.is_empty() || k <= 1 {
                break;
            }
            let mut best: Option<(u8, Move)> = None;
            for r in replies {
                let len = self.shortest(&pos.make(r), k - 1).map_or(0, |(j, _)| j);
                if self.exhausted {
                    return line;
                }
                if best.is_none_or(|(b, _)| len > b) {
                    best = Some((len, r));
                }
            }
            let Some((len, r)) = best else { break };
            if len == 0 {
                break; // cannot happen for a proven mate; stop rather than loop
            }
            line.push(r);
            pos = pos.make(r);
            k = len;
        }
        line
    }
}

fn render(root: &Position, line: &[Move]) -> (Vec<String>, Vec<String>) {
    let mut pos = *root;
    let mut uci = Vec::new();
    let mut san = Vec::new();
    for &m in line {
        uci.push(m.uci());
        san.push(pos.san(m));
        pos = pos.make(m);
    }
    (uci, san)
}

/// Looks for a forced mate for the side to move in at most `max_moves`
/// moves, visiting at most about `node_budget` positions per search phase.
pub fn solve_mate(root: &Position, max_moves: u8, node_budget: u64) -> MateReport {
    solve_mate_until(root, max_moves, node_budget, None)
}

/// Like [`solve_mate`], and also stops once `deadline` has passed (checked at
/// least every 1024 nodes). It then reports what an exhausted node budget
/// reports, with the note "stopped at the time limit".
pub fn solve_mate_until(
    root: &Position,
    max_moves: u8,
    node_budget: u64,
    deadline: Option<Instant>,
) -> MateReport {
    solve(root, max_moves, node_budget, MAX_TABLE_ENTRIES, deadline)
}

fn solve(
    root: &Position,
    max_moves: u8,
    node_budget: u64,
    max_entries: usize,
    deadline: Option<Instant>,
) -> MateReport {
    let max_moves = max_moves.clamp(1, MAX_MATE_MOVES);
    let report = |outcome, line: &[Move], nodes, timed_out: bool| {
        let (line_uci, line_san) = render(root, line);
        let mut notes = Vec::new();
        if matches!(outcome, MateOutcome::Mate { .. })
            && !line_san.last().is_some_and(|m| m.ends_with('#'))
        {
            notes.push("main line truncated: the budget ran out while extracting it; the first move is proven".to_owned());
        }
        if timed_out {
            notes.push("stopped at the time limit".to_owned());
        }
        MateReport {
            outcome,
            line_uci,
            line_san,
            nodes,
            notes,
        }
    };
    if root.legal_moves().is_empty() {
        let outcome = if root.in_check() {
            MateOutcome::AlreadyCheckmate
        } else {
            MateOutcome::Stalemate
        };
        return report(outcome, &[], 0, false);
    }
    let mut full = Search::new(false, node_budget, max_entries, deadline);
    for n in 1..=max_moves {
        if full.mates_in(root, n).is_some() {
            full.budget = full.budget.saturating_add(node_budget);
            let line = full.principal_variation(root, n);
            let outcome = MateOutcome::Mate {
                moves: n,
                method: MateMethod::FullWidth,
                no_mate_below: n,
            };
            return report(outcome, &line, full.nodes, full.timed_out);
        }
        if full.exhausted {
            let mut forcing = Search::new(true, node_budget, max_entries, deadline);
            for k in n..=max_moves {
                if forcing.mates_in(root, k).is_some() {
                    forcing.budget = forcing.budget.saturating_add(node_budget);
                    let line = forcing.principal_variation(root, k);
                    let outcome = MateOutcome::Mate {
                        moves: k,
                        method: MateMethod::ForcingChecks,
                        no_mate_below: n,
                    };
                    return report(
                        outcome,
                        &line,
                        full.nodes + forcing.nodes,
                        full.timed_out || forcing.timed_out,
                    );
                }
                if forcing.exhausted {
                    break;
                }
            }
            return report(
                MateOutcome::Unknown { no_mate_below: n },
                &[],
                full.nodes + forcing.nodes,
                full.timed_out || forcing.timed_out,
            );
        }
    }
    report(
        MateOutcome::NoMate { within: max_moves },
        &[],
        full.nodes,
        false,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(crate) const MIDDLEGAME: &str =
        "r1bq1rk1/pp2bppp/2n1pn2/2pp4/3P1B2/2PBPN2/PP1N1PPP/R2QK2R w KQ - 0 9";

    #[test]
    fn a_full_table_costs_speed_not_correctness() {
        for (fen, n) in [
            ("k7/8/2K5/8/8/8/8/7R w - - 0 1", 3u8),
            ("8/8/8/8/8/8/1k6/3K3R w - - 0 1", 5),
            ("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", 3),
            ("8/8/8/3k4/8/8/8/R3K3 w - - 0 1", 3),
        ] {
            let p = Position::from_fen(fen).unwrap();
            let roomy = solve(&p, n, 50_000_000, MAX_TABLE_ENTRIES, None);
            let tiny = solve(&p, n, 50_000_000, 16, None);
            assert_eq!(roomy.outcome, tiny.outcome, "{fen}");
            assert_eq!(roomy.line_uci.len(), tiny.line_uci.len(), "{fen}");
        }
    }

    #[test]
    fn a_passed_deadline_stops_the_search_as_unknown() {
        let p = Position::from_fen(MIDDLEGAME).unwrap();
        let past = Instant::now();
        let r = solve_mate_until(&p, 5, u64::MAX / 4, Some(past));
        assert!(
            matches!(r.outcome, MateOutcome::Unknown { .. }),
            "{:?}",
            r.outcome
        );
        assert!(r.notes.iter().any(|n| n == "stopped at the time limit"));
        assert!(r.nodes <= 2048, "{}", r.nodes);
    }

    #[test]
    fn no_deadline_means_no_time_note() {
        let p = Position::from_fen("k7/8/2K5/8/8/8/8/7R w - - 0 1").unwrap();
        let r = solve_mate_until(&p, 3, 1_000_000, None);
        assert!(r.notes.is_empty(), "{:?}", r.notes);
    }

    #[test]
    fn the_table_never_grows_past_its_cap() {
        let p = Position::from_fen("8/8/8/8/8/8/1k6/3K3R w - - 0 1").unwrap();
        let mut s = Search::new(false, 50_000_000, 16, None);
        assert!(s.mates_in(&p, 5).is_some());
        assert!(s.tt.len() <= 16, "{}", s.tt.len());
    }
}
