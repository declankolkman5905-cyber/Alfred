//! Cortex — reasoning and orchestration, including the **Human
//! Reconsideration Protocol**.
//!
//! When ULTRON has a material concern about an instruction, it may challenge
//! the owner — with evidence — before acting:
//!
//! 1. ULTRON receives an instruction (a [`Proposal`]).
//! 2. It identifies a material concern and explains it ([`Concern`]).
//! 3. It supports the concern with evidence, separated into verified facts,
//!    inferences and uncertainties ([`Evidence`]).
//! 4. The owner responds; ULTRON considers the response and may challenge
//!    again.
//! 5. After the **third** exchange ULTRON stops debating and records the
//!    owner's final position.
//!
//! # Rules the code enforces
//!
//! * **No invented evidence.** A verified fact must be a verbatim quote from
//!   an entry in the [`EvidenceLedger`], which only Cortex writes (from real
//!   tool output, owner statements, screen observations and classification
//!   results). A quote that does not appear in its cited source, or a cited
//!   source that does not exist, is rejected. Inferences must name the ledger
//!   entries they rest on. Anything else is an uncertainty.
//! * **Unavailable evidence is stated.** A concern without evidence is
//!   allowed, and its rendering says so explicitly.
//! * **The limit controls debate, not security.** The outcome of a
//!   deliberation is only the owner's decision. Carrying it out still goes
//!   through Sentinel with the owner's capability token: invalid signatures,
//!   revoked or missing capabilities and mandatory restrictions are enforced
//!   regardless of what the owner said.

use crate::aegis::AuthorizationRequest;
use crate::rosetta::Proposal;
use crate::sentinel::{ExecutionError, Sentinel};
use crate::stratosphere::{Classification, StratospherePolicy};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fmt;
use std::sync::Arc;

/// Maximum number of challenge exchanges per instruction.
pub const MAX_EXCHANGES: u8 = 3;

/// Where a ledger entry came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceKind {
    /// Output of a tool that actually ran.
    ToolOutput,
    /// Something the owner said.
    OwnerStatement,
    /// A screen or camera observation.
    Observation,
    /// A Stratosphere classification.
    Classification,
    /// A document the owner provided.
    Document,
}

/// One recorded piece of source material.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct LedgerEntry {
    /// Id the reasoner cites.
    pub source_id: String,
    /// Origin.
    pub kind: SourceKind,
    /// The recorded content.
    pub content: String,
}

/// Source material Cortex has actually observed. Reasoners can cite entries
/// but cannot add them.
#[derive(Clone, Debug, Default)]
pub struct EvidenceLedger {
    entries: BTreeMap<String, LedgerEntry>,
    next: u64,
}

impl EvidenceLedger {
    /// An empty ledger.
    pub fn new() -> Self {
        Self::default()
    }

    /// Records material and returns its source id.
    pub fn record(&mut self, kind: SourceKind, content: impl Into<String>) -> String {
        self.next += 1;
        let source_id = format!("src-{}", self.next);
        self.entries.insert(
            source_id.clone(),
            LedgerEntry {
                source_id: source_id.clone(),
                kind,
                content: content.into(),
            },
        );
        source_id
    }

    /// Looks up an entry.
    pub fn get(&self, source_id: &str) -> Option<&LedgerEntry> {
        self.entries.get(source_id)
    }

    /// Records the classification of a proposal, so it can be cited.
    pub fn record_classification(&mut self, c: &Classification) -> String {
        let text = match c {
            Classification::Classified {
                tier,
                reversibility,
                reasons,
            } => format!(
                "Stratosphere classified the action as {tier} ({reversibility:?}); reasons: {}",
                reasons.join(", ")
            ),
            Classification::Unknown { reason } => {
                format!("Stratosphere could not classify the action: {reason}")
            }
        };
        self.record(SourceKind::Classification, text)
    }
}

/// One item of support for a concern.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Evidence {
    /// A verbatim quote from a ledger entry.
    VerifiedFact {
        /// Exact text, which must occur in the cited entry.
        quote: String,
        /// Cited ledger entry.
        source_id: String,
    },
    /// A conclusion drawn from ledger entries; not itself verified.
    Inference {
        /// The conclusion.
        statement: String,
        /// Ledger entries it rests on (at least one).
        based_on: Vec<String>,
    },
    /// Something ULTRON does not know.
    Uncertainty {
        /// What is uncertain.
        statement: String,
    },
}

/// A material concern about an instruction.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Concern {
    /// One-paragraph explanation.
    pub summary: String,
    /// Supporting evidence; may be empty.
    pub evidence: Vec<Evidence>,
}

/// The owner's reply to a challenge.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "decision", rename_all = "snake_case", deny_unknown_fields)]
pub enum OwnerResponse {
    /// Go ahead as instructed.
    Proceed {
        /// The owner's reasoning, recorded in the ledger.
        reason: String,
    },
    /// Do not do it.
    Cancel {
        /// The owner's reasoning.
        reason: String,
    },
}

/// The owner's final position.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum OwnerPosition {
    /// Carry out the instruction (still subject to Sentinel).
    Proceed,
    /// Do not carry it out.
    Cancel,
}

/// Protocol violations.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProtocolError {
    /// The concern has no explanation.
    EmptyConcern,
    /// A verified fact cites a source that is not in the ledger.
    UnknownSource(String),
    /// A verified fact's quote is empty or does not occur in its source.
    QuoteNotInSource(String),
    /// An inference cites no sources, or unknown ones.
    UnsupportedInference(String),
    /// The three exchanges are used up; the debate is closed.
    DebateClosed,
    /// A challenge is already waiting for the owner.
    AwaitingOwner,
    /// No challenge is waiting for a response.
    NoOpenChallenge,
}

impl fmt::Display for ProtocolError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ProtocolError::EmptyConcern => f.write_str("concern has no explanation"),
            ProtocolError::UnknownSource(s) => write!(f, "evidence cites unknown source {s}"),
            ProtocolError::QuoteNotInSource(s) => write!(f, "quote does not appear in source {s}"),
            ProtocolError::UnsupportedInference(s) => write!(f, "inference is not grounded: {s}"),
            ProtocolError::DebateClosed => f.write_str("debate closed after three exchanges"),
            ProtocolError::AwaitingOwner => f.write_str("waiting for the owner's response"),
            ProtocolError::NoOpenChallenge => f.write_str("no challenge is open"),
        }
    }
}

impl std::error::Error for ProtocolError {}

/// A validated challenge, ready to show or speak to the owner.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Challenge {
    /// 1, 2 or 3.
    pub exchange: u8,
    /// The concern.
    pub summary: String,
    /// Verified facts as (quote, source id, source kind).
    pub facts: Vec<(String, String, SourceKind)>,
    /// Inferences as (statement, sources).
    pub inferences: Vec<(String, Vec<String>)>,
    /// Uncertainties.
    pub uncertainties: Vec<String>,
    /// True when no evidence supports the concern.
    pub evidence_unavailable: bool,
}

impl Challenge {
    /// Plain-text rendering that keeps facts, inferences and uncertainty
    /// visibly separate.
    pub fn render(&self) -> String {
        let mut s = format!(
            "Concern ({} of {MAX_EXCHANGES}): {}\n",
            self.exchange, self.summary
        );
        if !self.facts.is_empty() {
            s.push_str("Verified facts:\n");
            for (quote, id, kind) in &self.facts {
                s.push_str(&format!("  - \"{quote}\" [{id}, {kind:?}]\n"));
            }
        }
        if !self.inferences.is_empty() {
            s.push_str("Inferences (not verified):\n");
            for (st, ids) in &self.inferences {
                s.push_str(&format!("  - {st} [based on {}]\n", ids.join(", ")));
            }
        }
        if !self.uncertainties.is_empty() {
            s.push_str("Uncertain:\n");
            for u in &self.uncertainties {
                s.push_str(&format!("  - {u}\n"));
            }
        }
        if self.evidence_unavailable {
            s.push_str("No supporting evidence is available for this concern.\n");
        }
        s
    }
}

/// One line of the deliberation record.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "by", rename_all = "snake_case")]
pub enum TranscriptEntry {
    /// ULTRON challenged.
    Ultron {
        /// The challenge.
        challenge: Challenge,
    },
    /// The owner answered.
    Owner {
        /// The answer.
        response: OwnerResponse,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Phase {
    Open,
    AwaitingOwner,
    Closed(OwnerPosition),
}

/// The result of a deliberation.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct DebateOutcome {
    /// What the owner decided.
    pub final_position: OwnerPosition,
    /// Exchanges used (0–3).
    pub exchanges: u8,
    /// True if the debate ended because the limit was reached.
    pub closed_by_limit: bool,
    /// Full record.
    pub transcript: Vec<TranscriptEntry>,
}

/// The reconsideration protocol for one instruction.
#[derive(Clone, Debug)]
pub struct Deliberation {
    proposal: Proposal,
    exchanges: u8,
    phase: Phase,
    transcript: Vec<TranscriptEntry>,
}

impl Deliberation {
    /// Starts deliberating on an instruction.
    pub fn new(proposal: Proposal) -> Self {
        Self {
            proposal,
            exchanges: 0,
            phase: Phase::Open,
            transcript: Vec::new(),
        }
    }

    /// The instruction under deliberation.
    pub fn proposal(&self) -> &Proposal {
        &self.proposal
    }

    /// Exchanges completed so far.
    pub fn exchanges(&self) -> u8 {
        self.exchanges
    }

    /// Raises a concern. Every verified fact and inference is checked
    /// against the ledger before the challenge is accepted.
    pub fn challenge(
        &mut self,
        concern: &Concern,
        ledger: &EvidenceLedger,
    ) -> Result<Challenge, ProtocolError> {
        match self.phase {
            Phase::Closed(_) => return Err(ProtocolError::DebateClosed),
            Phase::AwaitingOwner => return Err(ProtocolError::AwaitingOwner),
            Phase::Open => {}
        }
        if self.exchanges >= MAX_EXCHANGES {
            return Err(ProtocolError::DebateClosed);
        }
        if concern.summary.trim().is_empty() {
            return Err(ProtocolError::EmptyConcern);
        }
        let mut facts = Vec::new();
        let mut inferences = Vec::new();
        let mut uncertainties = Vec::new();
        for e in &concern.evidence {
            match e {
                Evidence::VerifiedFact { quote, source_id } => {
                    let entry = ledger
                        .get(source_id)
                        .ok_or_else(|| ProtocolError::UnknownSource(source_id.clone()))?;
                    if quote.trim().is_empty() || !entry.content.contains(quote.as_str()) {
                        return Err(ProtocolError::QuoteNotInSource(source_id.clone()));
                    }
                    facts.push((quote.clone(), source_id.clone(), entry.kind));
                }
                Evidence::Inference {
                    statement,
                    based_on,
                } => {
                    if based_on.is_empty() {
                        return Err(ProtocolError::UnsupportedInference(statement.clone()));
                    }
                    if let Some(missing) = based_on.iter().find(|id| ledger.get(id).is_none()) {
                        return Err(ProtocolError::UnsupportedInference(missing.clone()));
                    }
                    inferences.push((statement.clone(), based_on.clone()));
                }
                Evidence::Uncertainty { statement } => uncertainties.push(statement.clone()),
            }
        }
        let challenge = Challenge {
            exchange: self.exchanges + 1,
            summary: concern.summary.clone(),
            evidence_unavailable: facts.is_empty() && inferences.is_empty(),
            facts,
            inferences,
            uncertainties,
        };
        self.transcript.push(TranscriptEntry::Ultron {
            challenge: challenge.clone(),
        });
        self.phase = Phase::AwaitingOwner;
        Ok(challenge)
    }

    /// Records the owner's response to the open challenge. The response is
    /// also recorded in the ledger so later challenges can cite it. After
    /// the third exchange the debate closes on this response.
    pub fn respond(
        &mut self,
        response: OwnerResponse,
        ledger: &mut EvidenceLedger,
    ) -> Result<Option<DebateOutcome>, ProtocolError> {
        if self.phase != Phase::AwaitingOwner {
            return Err(ProtocolError::NoOpenChallenge);
        }
        let (position, reason) = match &response {
            OwnerResponse::Proceed { reason } => (OwnerPosition::Proceed, reason),
            OwnerResponse::Cancel { reason } => (OwnerPosition::Cancel, reason),
        };
        ledger.record(SourceKind::OwnerStatement, reason.clone());
        self.transcript.push(TranscriptEntry::Owner {
            response: response.clone(),
        });
        self.exchanges += 1;
        if self.exchanges >= MAX_EXCHANGES || position == OwnerPosition::Cancel {
            let closed_by_limit = self.exchanges >= MAX_EXCHANGES;
            self.phase = Phase::Closed(position.clone());
            return Ok(Some(self.outcome(position, closed_by_limit)));
        }
        self.phase = Phase::Open;
        Ok(None)
    }

    /// ULTRON accepts the owner's latest position (or, with no challenge
    /// raised, the instruction as given) and stops debating.
    pub fn accept(&mut self) -> Result<DebateOutcome, ProtocolError> {
        match &self.phase {
            Phase::AwaitingOwner => Err(ProtocolError::AwaitingOwner),
            Phase::Closed(p) => Ok(self.outcome(p.clone(), self.exchanges >= MAX_EXCHANGES)),
            Phase::Open => {
                self.phase = Phase::Closed(OwnerPosition::Proceed);
                Ok(self.outcome(OwnerPosition::Proceed, false))
            }
        }
    }

    fn outcome(&self, final_position: OwnerPosition, closed_by_limit: bool) -> DebateOutcome {
        DebateOutcome {
            final_position,
            exchanges: self.exchanges,
            closed_by_limit,
            transcript: self.transcript.clone(),
        }
    }
}

/// Why Cortex did not carry out an instruction.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CortexError {
    /// The owner cancelled.
    CancelledByOwner,
    /// Sentinel refused or the tool failed.
    Execution(ExecutionError),
    /// Request ids could not be generated.
    Internal(String),
}

impl fmt::Display for CortexError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CortexError::CancelledByOwner => f.write_str("cancelled by the owner"),
            CortexError::Execution(e) => write!(f, "{e}"),
            CortexError::Internal(e) => write!(f, "internal error: {e}"),
        }
    }
}

impl std::error::Error for CortexError {}

/// The orchestrator.
pub struct Cortex {
    policy: StratospherePolicy,
    sentinel: Arc<Sentinel>,
}

impl fmt::Debug for Cortex {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Cortex")
            .field("sentinel", &self.sentinel)
            .finish_non_exhaustive()
    }
}

impl Cortex {
    /// Creates Cortex over a Sentinel. `policy` must be the one Aegis uses,
    /// so previews match decisions.
    pub fn new(policy: StratospherePolicy, sentinel: Arc<Sentinel>) -> Self {
        Self { policy, sentinel }
    }

    /// Classifies a proposal for display and for the ledger. This is a
    /// preview only; it authorizes nothing.
    pub fn preview(&self, proposal: &Proposal) -> Classification {
        self.policy.classify(&proposal.action)
    }

    /// Starts the reconsideration protocol for a proposal.
    pub fn deliberate(&self, proposal: Proposal) -> Deliberation {
        Deliberation::new(proposal)
    }

    /// Carries out a deliberation's outcome. `Cancel` stops here. `Proceed`
    /// goes through Sentinel with the owner's token, exactly as if there had
    /// been no debate: the outcome grants no authority of its own.
    pub fn carry_out(
        &self,
        deliberation: &Deliberation,
        outcome: &DebateOutcome,
        token: Vec<u8>,
        input: &[u8],
    ) -> Result<Vec<u8>, CortexError> {
        if outcome.final_position == OwnerPosition::Cancel {
            return Err(CortexError::CancelledByOwner);
        }
        let p = deliberation.proposal();
        let request = AuthorizationRequest::new(&p.subject, &p.tool, p.action.clone(), token)
            .map_err(|e| CortexError::Internal(e.to_string()))?;
        self.sentinel
            .execute(&request, input)
            .map_err(CortexError::Execution)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rosetta::Action;

    fn proposal() -> Proposal {
        Proposal {
            proposal_id: "p1".into(),
            subject: "jarvis".into(),
            tool: "files.delete".into(),
            action: Action::FileDelete {
                path: "/w/report.txt".into(),
            },
        }
    }

    #[test]
    fn fabricated_evidence_is_rejected() {
        let mut ledger = EvidenceLedger::new();
        let src = ledger.record(
            SourceKind::ToolOutput,
            "report.txt was modified 2 minutes ago",
        );
        let mut d = Deliberation::new(proposal());
        let fake = Concern {
            summary: "This file is recent.".into(),
            evidence: vec![Evidence::VerifiedFact {
                quote: "report.txt is the only copy".into(),
                source_id: src.clone(),
            }],
        };
        assert_eq!(
            d.challenge(&fake, &ledger),
            Err(ProtocolError::QuoteNotInSource(src))
        );
        let missing = Concern {
            summary: "x".into(),
            evidence: vec![Evidence::VerifiedFact {
                quote: "anything".into(),
                source_id: "src-99".into(),
            }],
        };
        assert_eq!(
            d.challenge(&missing, &ledger),
            Err(ProtocolError::UnknownSource("src-99".into()))
        );
    }

    #[test]
    fn missing_evidence_is_stated() {
        let ledger = EvidenceLedger::new();
        let mut d = Deliberation::new(proposal());
        let c = d
            .challenge(
                &Concern {
                    summary: "Deleting is irreversible.".into(),
                    evidence: vec![Evidence::Uncertainty {
                        statement: "I do not know whether a backup exists.".into(),
                    }],
                },
                &ledger,
            )
            .unwrap();
        assert!(c.evidence_unavailable);
        assert!(c.render().contains("No supporting evidence is available"));
    }
}
