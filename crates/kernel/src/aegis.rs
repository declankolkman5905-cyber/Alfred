//! Aegis — the Policy Decision Point.
//!
//! Aegis combines the inputs of a decision — Stratosphere's classification,
//! Keystone's token verification and the mandatory policy — into a single
//! [`Decision`]. The steps run in a fixed order and the first failure denies:
//!
//! 1. request shape (identifiers, action validity);
//! 2. classification — `Unknown` is denied;
//! 3. mandatory restrictions — no token can override them;
//! 4. token format, issuer, signature and time window;
//! 5. scope — subject, tool, operation and resource must match exactly;
//! 6. consequence ceiling — the action's tier must not exceed the token's;
//! 7. **atomic consumption** — the token is marked used; only if that
//!    succeeds does a [`Permit`] exist.
//!
//! A permit is only meaningful to the Sentinel that asked for it. Decisions
//! travel to Sentinel inside an HMAC-SHA-256 *envelope* keyed with a
//! per-kernel [`SessionKey`] that never leaves Rust and is bound to the exact
//! request (id and digest) and action. Python, Swift or anything else on the
//! other side of a transport cannot mint, alter or replay a permit.

use crate::keystone::{random_bytes, Keystone, KeystoneError, MandatoryPolicy, TokenError};
use crate::rosetta::{sha256, validate_identifier, Action};
use crate::stratosphere::{Classification, PolicyError, StratospherePolicy, Tier};
use hmac::{Hmac, KeyInit, Mac};
use sha2::Sha256;
use std::fmt;
use std::sync::Arc;
use zeroize::Zeroizing;

/// Domain separation prefix for request digests.
pub const REQUEST_DOMAIN: &[u8] = b"ULTRON-4.1/AEGIS/REQUEST/v1\0";
/// Domain separation prefix for decision envelope MACs.
pub const DECISION_DOMAIN: &[u8] = b"ULTRON-4.1/AEGIS/DECISION/v1\0";
/// Domain separation prefix for decision identifiers.
const DECISION_ID_DOMAIN: &[u8] = b"ULTRON-4.1/AEGIS/DECISION-ID/v1\0";
/// Envelope format version.
pub const ENVELOPE_VERSION: u8 = 1;
/// Exact length of a sealed decision envelope.
pub const ENVELOPE_LEN: usize = 1 + 1 + 16 + 32 + 16 + 16 + 32 + 1 + 2 + 32;

/// A request for a decision.
#[derive(Clone, PartialEq, Eq)]
pub struct AuthorizationRequest {
    /// Unique per request; binds the decision to this request.
    pub request_id: [u8; 16],
    /// The agent asking. Set by the trusted host for the agent's session,
    /// never taken from model output.
    pub subject: String,
    /// The tool that would run.
    pub tool: String,
    /// The action.
    pub action: Action,
    /// The capability token, `body || signature` bytes.
    pub token: Vec<u8>,
}

impl fmt::Debug for AuthorizationRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AuthorizationRequest")
            .field("request_id", &crate::hex::encode(&self.request_id))
            .field("subject", &self.subject)
            .field("tool", &self.tool)
            .field("action", &self.action)
            .field("token_len", &self.token.len())
            .finish()
    }
}

impl AuthorizationRequest {
    /// Creates a request with a fresh random id.
    pub fn new(
        subject: &str,
        tool: &str,
        action: Action,
        token: Vec<u8>,
    ) -> Result<Self, KeystoneError> {
        let mut request_id = [0u8; 16];
        random_bytes(&mut request_id)?;
        Ok(Self {
            request_id,
            subject: subject.to_owned(),
            tool: tool.to_owned(),
            action,
            token,
        })
    }

    /// Domain-separated SHA-256 over every field of the request.
    pub fn digest(&self) -> Result<[u8; 32], DenyReason> {
        let action = self
            .action
            .canonical_bytes()
            .map_err(|_| DenyReason::MalformedRequest)?;
        let mut msg = Vec::with_capacity(REQUEST_DOMAIN.len() + 16 + 64 + action.len() + 32);
        msg.extend_from_slice(REQUEST_DOMAIN);
        msg.extend_from_slice(&self.request_id);
        for s in [&self.subject, &self.tool] {
            msg.extend_from_slice(&(s.len() as u64).to_be_bytes());
            msg.extend_from_slice(s.as_bytes());
        }
        msg.extend_from_slice(&(action.len() as u64).to_be_bytes());
        msg.extend_from_slice(&action);
        msg.extend_from_slice(&sha256(&self.token));
        Ok(sha256(&msg))
    }
}

/// Why an action was denied, by Aegis or by Sentinel.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DenyReason {
    /// Invalid identifiers or malformed action.
    MalformedRequest,
    /// Stratosphere could not classify the action.
    Unclassifiable,
    /// A mandatory restriction applies.
    MandatoryRestriction,
    /// The token failed verification or consumption.
    Token(TokenError),
    /// The token is for a different subject.
    SubjectMismatch,
    /// The token is for a different tool.
    ToolMismatch,
    /// The token is for a different operation.
    OperationMismatch,
    /// The token is for a different resource.
    ResourceMismatch,
    /// The action's tier exceeds the token's ceiling.
    CeilingExceeded,
    /// Sentinel: no tool is registered under that name.
    UnknownTool,
    /// Sentinel: the decision transport failed.
    TransportFailure,
    /// Sentinel: no decision arrived.
    MissingResponse,
    /// Sentinel: the decision arrived after the deadline.
    Timeout,
    /// Sentinel: the decision could not be parsed.
    MalformedResponse,
    /// Sentinel: the decision's MAC did not verify.
    ForgedResponse,
    /// Sentinel: the decision is for a different request or action.
    MismatchedResponse,
}

const TOKEN_ERRORS: [TokenError; 18] = [
    TokenError::Malformed,
    TokenError::UnsupportedVersion,
    TokenError::TrailingBytes,
    TokenError::InvalidIdentifier,
    TokenError::InvalidOperation,
    TokenError::InvalidTier,
    TokenError::UnknownKey,
    TokenError::KeyRevoked,
    TokenError::KeyRetired,
    TokenError::InvalidSignature,
    TokenError::NotYetValid,
    TokenError::Expired,
    TokenError::InvalidWindow,
    TokenError::LifetimeTooLong,
    TokenError::ClockUnavailable,
    TokenError::Revoked,
    TokenError::AlreadyUsed,
    TokenError::StateUnavailable,
];

impl DenyReason {
    /// Stable machine-readable code, shared with Python and Swift.
    pub fn code(self) -> &'static str {
        match self {
            DenyReason::MalformedRequest => "malformed_request",
            DenyReason::Unclassifiable => "unclassifiable",
            DenyReason::MandatoryRestriction => "mandatory_restriction",
            DenyReason::Token(e) => e.code(),
            DenyReason::SubjectMismatch => "subject_mismatch",
            DenyReason::ToolMismatch => "tool_mismatch",
            DenyReason::OperationMismatch => "operation_mismatch",
            DenyReason::ResourceMismatch => "resource_mismatch",
            DenyReason::CeilingExceeded => "consequence_exceeds_ceiling",
            DenyReason::UnknownTool => "unknown_tool",
            DenyReason::TransportFailure => "transport_failure",
            DenyReason::MissingResponse => "missing_response",
            DenyReason::Timeout => "timeout",
            DenyReason::MalformedResponse => "malformed_response",
            DenyReason::ForgedResponse => "forged_response",
            DenyReason::MismatchedResponse => "mismatched_response",
        }
    }

    fn to_u16(self) -> u16 {
        match self {
            DenyReason::MalformedRequest => 1,
            DenyReason::Unclassifiable => 2,
            DenyReason::MandatoryRestriction => 3,
            DenyReason::SubjectMismatch => 4,
            DenyReason::ToolMismatch => 5,
            DenyReason::OperationMismatch => 6,
            DenyReason::ResourceMismatch => 7,
            DenyReason::CeilingExceeded => 8,
            DenyReason::UnknownTool => 9,
            DenyReason::TransportFailure => 10,
            DenyReason::MissingResponse => 11,
            DenyReason::Timeout => 12,
            DenyReason::MalformedResponse => 13,
            DenyReason::ForgedResponse => 14,
            DenyReason::MismatchedResponse => 15,
            DenyReason::Token(e) => {
                // TOKEN_ERRORS lists every variant, so the position exists.
                let idx = TOKEN_ERRORS.iter().position(|x| *x == e).unwrap_or(0);
                0x0100 + idx as u16
            }
        }
    }

    fn from_u16(v: u16) -> Option<Self> {
        Some(match v {
            1 => DenyReason::MalformedRequest,
            2 => DenyReason::Unclassifiable,
            3 => DenyReason::MandatoryRestriction,
            4 => DenyReason::SubjectMismatch,
            5 => DenyReason::ToolMismatch,
            6 => DenyReason::OperationMismatch,
            7 => DenyReason::ResourceMismatch,
            8 => DenyReason::CeilingExceeded,
            9 => DenyReason::UnknownTool,
            10 => DenyReason::TransportFailure,
            11 => DenyReason::MissingResponse,
            12 => DenyReason::Timeout,
            13 => DenyReason::MalformedResponse,
            14 => DenyReason::ForgedResponse,
            15 => DenyReason::MismatchedResponse,
            0x0100..=0x01ff => DenyReason::Token(*TOKEN_ERRORS.get(usize::from(v - 0x0100))?),
            _ => return None,
        })
    }
}

impl fmt::Display for DenyReason {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

/// Proof that Aegis permitted one specific request. Fields are private and
/// the type has no public constructor: it can only come from Aegis or from
/// an envelope Sentinel has authenticated.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Permit {
    request_id: [u8; 16],
    decision_id: [u8; 16],
    token_id: [u8; 16],
    tier: Tier,
    action_digest: [u8; 32],
}

impl Permit {
    /// The request this permit answers.
    pub fn request_id(&self) -> [u8; 16] {
        self.request_id
    }
    /// Unique id of this decision, for audit logs.
    pub fn decision_id(&self) -> [u8; 16] {
        self.decision_id
    }
    /// The capability token that was consumed.
    pub fn token_id(&self) -> [u8; 16] {
        self.token_id
    }
    /// The classified tier of the permitted action.
    pub fn tier(&self) -> Tier {
        self.tier
    }
    /// Digest of the exact permitted action.
    pub fn action_digest(&self) -> [u8; 32] {
        self.action_digest
    }
}

/// A decision.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Decision {
    /// The action may run.
    Permit(Permit),
    /// The action must not run.
    Deny {
        /// The request this answers.
        request_id: [u8; 16],
        /// Why.
        reason: DenyReason,
    },
}

/// The Policy Decision Point.
pub struct Aegis {
    policy: StratospherePolicy,
    mandatory: MandatoryPolicy,
    keystone: Arc<Keystone>,
}

impl fmt::Debug for Aegis {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Aegis")
            .field("policy", &self.policy)
            .field("mandatory", &self.mandatory)
            .finish_non_exhaustive()
    }
}

impl Aegis {
    /// Creates Aegis, rejecting an unsafe classification policy.
    pub fn new(
        policy: StratospherePolicy,
        mandatory: MandatoryPolicy,
        keystone: Arc<Keystone>,
    ) -> Result<Self, PolicyError> {
        policy.validate()?;
        Ok(Self {
            policy,
            mandatory,
            keystone,
        })
    }

    /// The classification policy.
    pub fn policy(&self) -> &StratospherePolicy {
        &self.policy
    }

    /// The capability kernel.
    pub fn keystone(&self) -> &Arc<Keystone> {
        &self.keystone
    }

    /// Decides a request. See the module documentation for the order of
    /// checks. A token is consumed only when the result is a permit.
    pub fn decide(&self, req: &AuthorizationRequest) -> Decision {
        let deny = |reason| Decision::Deny {
            request_id: req.request_id,
            reason,
        };
        if validate_identifier(&req.subject).is_err() || validate_identifier(&req.tool).is_err() {
            return deny(DenyReason::MalformedRequest);
        }
        let Ok(request_digest) = req.digest() else {
            return deny(DenyReason::MalformedRequest);
        };
        let Ok(action_digest) = req.action.digest() else {
            return deny(DenyReason::MalformedRequest);
        };
        let tier = match self.policy.classify(&req.action) {
            Classification::Classified { tier, .. } => tier,
            Classification::Unknown { .. } => return deny(DenyReason::Unclassifiable),
        };
        if self.mandatory.violation(&req.action).is_some() {
            return deny(DenyReason::MandatoryRestriction);
        }
        let verified = match self.keystone.verify(&req.token) {
            Ok(v) => v,
            Err(e) => return deny(DenyReason::Token(e)),
        };
        let claims = verified.claims();
        if claims.subject != req.subject {
            return deny(DenyReason::SubjectMismatch);
        }
        if claims.tool != req.tool {
            return deny(DenyReason::ToolMismatch);
        }
        if claims.operation != req.action.operation() {
            return deny(DenyReason::OperationMismatch);
        }
        match req.action.resource().canonical_hash() {
            Ok(h) if h == claims.resource_hash => {}
            _ => return deny(DenyReason::ResourceMismatch),
        }
        if tier > claims.ceiling {
            return deny(DenyReason::CeilingExceeded);
        }
        // Final step: consume. Consumption and the permit are one decision.
        if let Err(e) = self.keystone.consume(&verified) {
            return deny(DenyReason::Token(e));
        }
        let mut id_msg = DECISION_ID_DOMAIN.to_vec();
        id_msg.extend_from_slice(&request_digest);
        id_msg.extend_from_slice(&claims.token_id);
        let mut decision_id = [0u8; 16];
        decision_id.copy_from_slice(&sha256(&id_msg)[..16]);
        Decision::Permit(Permit {
            request_id: req.request_id,
            decision_id,
            token_id: claims.token_id,
            tier,
            action_digest,
        })
    }
}

/// Per-kernel secret shared by Aegis and Sentinel to authenticate decisions.
/// Never serialized, never exported across the FFI or Python boundary, and
/// wiped on drop.
pub struct SessionKey(Zeroizing<[u8; 32]>);

impl fmt::Debug for SessionKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("SessionKey(<redacted>)")
    }
}

impl SessionKey {
    /// Generates a fresh key from the operating system's CSPRNG.
    pub fn generate() -> Result<Self, KeystoneError> {
        let mut k = Zeroizing::new([0u8; 32]);
        random_bytes(k.as_mut())?;
        Ok(Self(k))
    }

    fn mac(&self) -> Hmac<Sha256> {
        // HMAC accepts keys of any length, so this cannot fail.
        let mut m = <Hmac<Sha256> as KeyInit>::new_from_slice(self.0.as_ref())
            .expect("HMAC accepts any key length");
        m.update(DECISION_DOMAIN);
        m
    }
}

/// Why an envelope was rejected.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EnvelopeError {
    /// Wrong length, version, kind or field values.
    Malformed,
    /// The MAC did not verify.
    Forged,
    /// Authentic, but for another request or action.
    Mismatched,
}

impl From<EnvelopeError> for DenyReason {
    fn from(e: EnvelopeError) -> Self {
        match e {
            EnvelopeError::Malformed => DenyReason::MalformedResponse,
            EnvelopeError::Forged => DenyReason::ForgedResponse,
            EnvelopeError::Mismatched => DenyReason::MismatchedResponse,
        }
    }
}

/// Seals a decision for the request with digest `request_digest`.
pub fn seal(decision: &Decision, request_digest: &[u8; 32], key: &SessionKey) -> Vec<u8> {
    let mut out = Vec::with_capacity(ENVELOPE_LEN);
    out.push(ENVELOPE_VERSION);
    match decision {
        Decision::Permit(p) => {
            out.push(1);
            out.extend_from_slice(&p.request_id);
            out.extend_from_slice(request_digest);
            out.extend_from_slice(&p.decision_id);
            out.extend_from_slice(&p.token_id);
            out.extend_from_slice(&p.action_digest);
            out.push(p.tier.to_u8());
            out.extend_from_slice(&0u16.to_be_bytes());
        }
        Decision::Deny { request_id, reason } => {
            out.push(2);
            out.extend_from_slice(request_id);
            out.extend_from_slice(request_digest);
            out.extend_from_slice(&[0u8; 16 + 16 + 32]);
            out.push(0xff);
            out.extend_from_slice(&reason.to_u16().to_be_bytes());
        }
    }
    let mut mac = key.mac();
    mac.update(&out);
    out.extend_from_slice(&mac.finalize().into_bytes());
    out
}

/// Authenticates and parses an envelope, checking it answers exactly the
/// expected request and action. The MAC is checked (in constant time) before
/// any field is interpreted.
pub fn open(
    bytes: &[u8],
    expected_request_id: &[u8; 16],
    expected_request_digest: &[u8; 32],
    expected_action_digest: &[u8; 32],
    key: &SessionKey,
) -> Result<Decision, EnvelopeError> {
    if bytes.len() != ENVELOPE_LEN {
        return Err(EnvelopeError::Malformed);
    }
    let (body, tag) = bytes.split_at(ENVELOPE_LEN - 32);
    let mut mac = key.mac();
    mac.update(body);
    mac.verify_slice(tag).map_err(|_| EnvelopeError::Forged)?;

    let field = |start: usize, len: usize| &body[start..start + len];
    if body[0] != ENVELOPE_VERSION {
        return Err(EnvelopeError::Malformed);
    }
    let kind = body[1];
    let mut request_id = [0u8; 16];
    request_id.copy_from_slice(field(2, 16));
    if &request_id != expected_request_id || field(18, 32) != expected_request_digest {
        return Err(EnvelopeError::Mismatched);
    }
    let mut decision_id = [0u8; 16];
    decision_id.copy_from_slice(field(50, 16));
    let mut token_id = [0u8; 16];
    token_id.copy_from_slice(field(66, 16));
    let mut action_digest = [0u8; 32];
    action_digest.copy_from_slice(field(82, 32));
    let tier_byte = body[114];
    let reason = u16::from_be_bytes([body[115], body[116]]);
    match kind {
        1 => {
            let tier = Tier::from_u8(tier_byte).ok_or(EnvelopeError::Malformed)?;
            if reason != 0 {
                return Err(EnvelopeError::Malformed);
            }
            if &action_digest != expected_action_digest {
                return Err(EnvelopeError::Mismatched);
            }
            Ok(Decision::Permit(Permit {
                request_id,
                decision_id,
                token_id,
                tier,
                action_digest,
            }))
        }
        2 => {
            let reason = DenyReason::from_u16(reason).ok_or(EnvelopeError::Malformed)?;
            Ok(Decision::Deny { request_id, reason })
        }
        _ => Err(EnvelopeError::Malformed),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deny_reason_codes_round_trip() {
        let mut all = vec![
            DenyReason::MalformedRequest,
            DenyReason::Unclassifiable,
            DenyReason::MandatoryRestriction,
            DenyReason::SubjectMismatch,
            DenyReason::ToolMismatch,
            DenyReason::OperationMismatch,
            DenyReason::ResourceMismatch,
            DenyReason::CeilingExceeded,
            DenyReason::UnknownTool,
            DenyReason::TransportFailure,
            DenyReason::MissingResponse,
            DenyReason::Timeout,
            DenyReason::MalformedResponse,
            DenyReason::ForgedResponse,
            DenyReason::MismatchedResponse,
        ];
        all.extend(TOKEN_ERRORS.iter().map(|e| DenyReason::Token(*e)));
        for r in all {
            assert_eq!(DenyReason::from_u16(r.to_u16()), Some(r), "{r:?}");
        }
        assert_eq!(DenyReason::from_u16(0), None);
        assert_eq!(DenyReason::from_u16(0x0100 + 17), None);
    }

    #[test]
    fn envelope_round_trip_and_tamper_detection() {
        let key = SessionKey::generate().unwrap();
        let rid = [1u8; 16];
        let rd = [2u8; 32];
        let ad = [3u8; 32];
        let permit = Decision::Permit(Permit {
            request_id: rid,
            decision_id: [4u8; 16],
            token_id: [5u8; 16],
            tier: Tier::T1,
            action_digest: ad,
        });
        let sealed = seal(&permit, &rd, &key);
        assert_eq!(sealed.len(), ENVELOPE_LEN);
        assert_eq!(open(&sealed, &rid, &rd, &ad, &key), Ok(permit));

        for i in 0..sealed.len() {
            let mut t = sealed.clone();
            t[i] ^= 0x01;
            assert_eq!(
                open(&t, &rid, &rd, &ad, &key),
                Err(EnvelopeError::Forged),
                "byte {i}"
            );
        }
        let other = SessionKey::generate().unwrap();
        assert_eq!(
            open(&sealed, &rid, &rd, &ad, &other),
            Err(EnvelopeError::Forged)
        );
        assert_eq!(
            open(&sealed, &[9u8; 16], &rd, &ad, &key),
            Err(EnvelopeError::Mismatched)
        );
        assert_eq!(
            open(&sealed, &rid, &rd, &[9u8; 32], &key),
            Err(EnvelopeError::Mismatched)
        );
        assert_eq!(
            open(&sealed[..10], &rid, &rd, &ad, &key),
            Err(EnvelopeError::Malformed)
        );
    }

    #[test]
    fn deny_envelope_round_trip() {
        let key = SessionKey::generate().unwrap();
        let d = Decision::Deny {
            request_id: [7u8; 16],
            reason: DenyReason::Token(TokenError::AlreadyUsed),
        };
        let sealed = seal(&d, &[8u8; 32], &key);
        assert_eq!(
            open(&sealed, &[7u8; 16], &[8u8; 32], &[0u8; 32], &key),
            Ok(d)
        );
    }
}
