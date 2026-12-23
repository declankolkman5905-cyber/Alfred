//! Keystone — the policy and capability kernel.
//!
//! The owner grants an agent the right to perform one operation on one
//! resource through one tool by signing a **capability token** with an
//! Ed25519 key. Keystone verifies tokens and enforces, atomically with
//! authorization, that each token is used at most once.
//!
//! # Token encoding (version 1)
//!
//! ```text
//! body =
//!   u8      version            (= 1)
//!   [16]    token_id           (random, unique; replay and revocation key)
//!   [32]    key_id             (SHA-256(KEY_ID_DOMAIN || issuer public key))
//!   u64_be  len || subject     (identifier, ≤ 128 bytes)
//!   u64_be  len || tool        (identifier, ≤ 128 bytes)
//!   u8      operation          (1 read, 2 write, 3 delete, 4 connect, 5 execute)
//!   [32]    resource_hash      (SHA-256 of the canonical resource bytes)
//!   u8      consequence ceiling (0..=3 for T0..T3)
//!   u64_be  not_before         (Unix seconds)
//!   u64_be  expires_at         (Unix seconds)
//! token     = body || signature
//! signature = Ed25519(TOKEN_DOMAIN || body), verified with `verify_strict`
//! ```
//!
//! The domain prefix separates capability signatures from any other use of
//! the same key. Decoding is strict: fixed field order, bounded lengths,
//! known enum values and no trailing bytes, so one token has exactly one
//! meaning.

use crate::clock::WallClock;
use crate::rosetta::{
    sha256, validate_identifier, Action, Operation, Resource, MAX_IDENTIFIER_BYTES,
};
use crate::stratosphere::Tier;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::fs::OpenOptions;
use std::io::{Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, RwLock};
use zeroize::{Zeroize, Zeroizing};

/// Domain separation prefix for capability token signatures.
pub const TOKEN_DOMAIN: &[u8] = b"ULTRON-4.1/KEYSTONE/CAPABILITY-TOKEN/v1\0";
/// Domain separation prefix for key identifiers.
pub const KEY_ID_DOMAIN: &[u8] = b"ULTRON-4.1/KEYSTONE/KEY-ID/v1\0";
/// Current token format version.
pub const TOKEN_VERSION: u8 = 1;
/// Ed25519 signature length.
pub const SIGNATURE_LEN: usize = 64;
/// Upper bound on an encoded token, used to reject oversized input early.
pub const MAX_TOKEN_BYTES: usize = 1
    + 16
    + 32
    + 8
    + MAX_IDENTIFIER_BYTES
    + 8
    + MAX_IDENTIFIER_BYTES
    + 1
    + 32
    + 1
    + 8
    + 8
    + SIGNATURE_LEN;
/// Default longest permitted token lifetime.
pub const DEFAULT_MAX_LIFETIME_SECS: u64 = 3600;
/// File mode for owner key files.
const KEY_FILE_MODE: u32 = 0o600;

/// Why a token was rejected. Codes are stable and shared with Python.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum TokenError {
    /// Truncated, oversized or not base64url.
    Malformed,
    /// Unknown format version.
    UnsupportedVersion,
    /// Bytes after the signature.
    TrailingBytes,
    /// Subject or tool is not a valid identifier.
    InvalidIdentifier,
    /// Unknown operation value.
    InvalidOperation,
    /// Unknown tier value.
    InvalidTier,
    /// The issuing key is not trusted.
    UnknownKey,
    /// The issuing key was revoked.
    KeyRevoked,
    /// The issuing key was rotated out and its grace period ended.
    KeyRetired,
    /// The signature does not verify.
    InvalidSignature,
    /// `not_before` is in the future.
    NotYetValid,
    /// `expires_at` has passed.
    Expired,
    /// `expires_at` is not after `not_before`.
    InvalidWindow,
    /// The window is longer than the configured maximum lifetime.
    LifetimeTooLong,
    /// The wall clock could not be read.
    ClockUnavailable,
    /// The token was revoked.
    Revoked,
    /// The token was already used.
    AlreadyUsed,
}

impl TokenError {
    /// Stable machine-readable code.
    pub fn code(self) -> &'static str {
        match self {
            TokenError::Malformed => "token_malformed",
            TokenError::UnsupportedVersion => "token_unsupported_version",
            TokenError::TrailingBytes => "token_trailing_bytes",
            TokenError::InvalidIdentifier => "token_invalid_identifier",
            TokenError::InvalidOperation => "token_invalid_operation",
            TokenError::InvalidTier => "token_invalid_tier",
            TokenError::UnknownKey => "token_unknown_key",
            TokenError::KeyRevoked => "token_key_revoked",
            TokenError::KeyRetired => "token_key_retired",
            TokenError::InvalidSignature => "token_invalid_signature",
            TokenError::NotYetValid => "token_not_yet_valid",
            TokenError::Expired => "token_expired",
            TokenError::InvalidWindow => "token_invalid_window",
            TokenError::LifetimeTooLong => "token_lifetime_too_long",
            TokenError::ClockUnavailable => "clock_unavailable",
            TokenError::Revoked => "token_revoked",
            TokenError::AlreadyUsed => "token_already_used",
        }
    }
}

impl fmt::Display for TokenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for TokenError {}

/// Errors from key handling and issuance.
#[derive(Debug)]
pub enum KeystoneError {
    /// The operating system's random source failed.
    RandomnessUnavailable,
    /// A key file could not be read or written.
    Io(std::io::Error),
    /// A key file is readable by group or others, or is not a regular file.
    InsecureKeyFile,
    /// A key file or public key has the wrong length.
    InvalidKeyLength,
    /// The public key is not a valid, non-weak Ed25519 point.
    InvalidPublicKey,
    /// The key id is not in the registry.
    UnknownKey,
    /// The token request is invalid.
    Token(TokenError),
}

impl fmt::Display for KeystoneError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            KeystoneError::RandomnessUnavailable => {
                f.write_str("operating-system randomness unavailable")
            }
            KeystoneError::Io(e) => write!(f, "key file I/O error: {e}"),
            KeystoneError::InsecureKeyFile => {
                f.write_str("key file must be a regular file with mode 0600")
            }
            KeystoneError::InvalidKeyLength => f.write_str("key material has the wrong length"),
            KeystoneError::InvalidPublicKey => f.write_str("public key is invalid or weak"),
            KeystoneError::UnknownKey => f.write_str("unknown key id"),
            KeystoneError::Token(e) => write!(f, "token error: {e}"),
        }
    }
}

impl std::error::Error for KeystoneError {}

impl From<TokenError> for KeystoneError {
    fn from(e: TokenError) -> Self {
        KeystoneError::Token(e)
    }
}

/// Fills `buf` from the operating system's CSPRNG.
pub fn random_bytes(buf: &mut [u8]) -> Result<(), KeystoneError> {
    getrandom::fill(buf).map_err(|_| KeystoneError::RandomnessUnavailable)
}

/// Key identifier for an Ed25519 public key.
pub fn key_id_for(public_key: &[u8; 32]) -> [u8; 32] {
    let mut msg = Vec::with_capacity(KEY_ID_DOMAIN.len() + 32);
    msg.extend_from_slice(KEY_ID_DOMAIN);
    msg.extend_from_slice(public_key);
    sha256(&msg)
}

/// The signed claims of a capability token.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TokenClaims {
    /// Unique token id.
    pub token_id: [u8; 16],
    /// Issuer key id.
    pub key_id: [u8; 32],
    /// Agent allowed to use the token.
    pub subject: String,
    /// Tool allowed to perform the action.
    pub tool: String,
    /// Permitted operation.
    pub operation: Operation,
    /// SHA-256 of the canonical resource bytes.
    pub resource_hash: [u8; 32],
    /// Highest consequence tier this token may authorize.
    pub ceiling: Tier,
    /// Earliest valid time, Unix seconds.
    pub not_before: u64,
    /// First invalid time, Unix seconds.
    pub expires_at: u64,
}

impl TokenClaims {
    /// Encodes the token body (the signed bytes, without the domain prefix).
    pub fn encode_body(&self) -> Result<Vec<u8>, TokenError> {
        validate_identifier(&self.subject).map_err(|_| TokenError::InvalidIdentifier)?;
        validate_identifier(&self.tool).map_err(|_| TokenError::InvalidIdentifier)?;
        let mut out = Vec::with_capacity(MAX_TOKEN_BYTES);
        out.push(TOKEN_VERSION);
        out.extend_from_slice(&self.token_id);
        out.extend_from_slice(&self.key_id);
        for s in [&self.subject, &self.tool] {
            out.extend_from_slice(&(s.len() as u64).to_be_bytes());
            out.extend_from_slice(s.as_bytes());
        }
        out.push(self.operation.to_u8());
        out.extend_from_slice(&self.resource_hash);
        out.push(self.ceiling.to_u8());
        out.extend_from_slice(&self.not_before.to_be_bytes());
        out.extend_from_slice(&self.expires_at.to_be_bytes());
        Ok(out)
    }
}

/// The message an issuer signs: `TOKEN_DOMAIN || body`.
pub fn signing_message(body: &[u8]) -> Vec<u8> {
    let mut msg = Vec::with_capacity(TOKEN_DOMAIN.len() + body.len());
    msg.extend_from_slice(TOKEN_DOMAIN);
    msg.extend_from_slice(body);
    msg
}

struct Reader<'a> {
    buf: &'a [u8],
    pos: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], TokenError> {
        let end = self.pos.checked_add(n).ok_or(TokenError::Malformed)?;
        let s = self.buf.get(self.pos..end).ok_or(TokenError::Malformed)?;
        self.pos = end;
        Ok(s)
    }
    fn u8(&mut self) -> Result<u8, TokenError> {
        Ok(self.take(1)?[0])
    }
    fn u64(&mut self) -> Result<u64, TokenError> {
        let mut a = [0u8; 8];
        a.copy_from_slice(self.take(8)?);
        Ok(u64::from_be_bytes(a))
    }
    fn array<const N: usize>(&mut self) -> Result<[u8; N], TokenError> {
        let mut a = [0u8; N];
        a.copy_from_slice(self.take(N)?);
        Ok(a)
    }
    fn identifier(&mut self) -> Result<String, TokenError> {
        let len = self.u64()?;
        if len > MAX_IDENTIFIER_BYTES as u64 {
            return Err(TokenError::InvalidIdentifier);
        }
        // Bounded by MAX_IDENTIFIER_BYTES above, so the cast cannot truncate.
        let raw = self.take(len as usize)?;
        let s = std::str::from_utf8(raw).map_err(|_| TokenError::InvalidIdentifier)?;
        validate_identifier(s).map_err(|_| TokenError::InvalidIdentifier)?;
        Ok(s.to_owned())
    }
}

/// A decoded (not yet verified) capability token.
#[derive(Clone, PartialEq, Eq)]
pub struct CapabilityToken {
    claims: TokenClaims,
    body: Vec<u8>,
    signature: [u8; SIGNATURE_LEN],
}

impl fmt::Debug for CapabilityToken {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CapabilityToken")
            .field("claims", &self.claims)
            .finish_non_exhaustive()
    }
}

impl CapabilityToken {
    /// The claims. Unverified until [`Keystone::verify`] accepts the token.
    pub fn claims(&self) -> &TokenClaims {
        &self.claims
    }

    /// `body || signature`.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = self.body.clone();
        out.extend_from_slice(&self.signature);
        out
    }

    /// Base64url (no padding) of [`CapabilityToken::to_bytes`].
    pub fn to_wire(&self) -> String {
        URL_SAFE_NO_PAD.encode(self.to_bytes())
    }

    /// Decodes the base64url wire form.
    pub fn from_wire(s: &str) -> Result<Self, TokenError> {
        // 4/3 expansion plus slack; reject absurd input before decoding.
        if s.len() > MAX_TOKEN_BYTES * 2 {
            return Err(TokenError::Malformed);
        }
        let bytes = URL_SAFE_NO_PAD
            .decode(s)
            .map_err(|_| TokenError::Malformed)?;
        Self::from_bytes(&bytes)
    }

    /// Strictly decodes `body || signature`.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, TokenError> {
        if bytes.len() > MAX_TOKEN_BYTES || bytes.len() < SIGNATURE_LEN {
            return Err(TokenError::Malformed);
        }
        let mut r = Reader { buf: bytes, pos: 0 };
        let version = r.u8()?;
        if version != TOKEN_VERSION {
            return Err(TokenError::UnsupportedVersion);
        }
        let token_id = r.array::<16>()?;
        let key_id = r.array::<32>()?;
        let subject = r.identifier()?;
        let tool = r.identifier()?;
        let operation = Operation::from_u8(r.u8()?).ok_or(TokenError::InvalidOperation)?;
        let resource_hash = r.array::<32>()?;
        let ceiling = Tier::from_u8(r.u8()?).ok_or(TokenError::InvalidTier)?;
        let not_before = r.u64()?;
        let expires_at = r.u64()?;
        let body_len = r.pos;
        let signature = r.array::<SIGNATURE_LEN>()?;
        if r.pos != bytes.len() {
            return Err(TokenError::TrailingBytes);
        }
        Ok(Self {
            claims: TokenClaims {
                token_id,
                key_id,
                subject,
                tool,
                operation,
                resource_hash,
                ceiling,
                not_before,
                expires_at,
            },
            body: bytes[..body_len].to_vec(),
            signature,
        })
    }
}

/// What the owner wants to grant. The token id is generated at issuance.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TokenRequest {
    /// Agent allowed to use the token.
    pub subject: String,
    /// Tool allowed to perform the action.
    pub tool: String,
    /// Permitted operation.
    pub operation: Operation,
    /// The resource, hashed canonically at issuance.
    pub resource: Resource,
    /// Highest tier the token may authorize.
    pub ceiling: Tier,
    /// Earliest valid time, Unix seconds.
    pub not_before: u64,
    /// First invalid time, Unix seconds.
    pub expires_at: u64,
}

impl TokenRequest {
    /// Builds a request scoped exactly to `action`.
    pub fn for_action(
        subject: &str,
        tool: &str,
        action: &Action,
        ceiling: Tier,
        not_before: u64,
        expires_at: u64,
    ) -> Self {
        Self {
            subject: subject.to_owned(),
            tool: tool.to_owned(),
            operation: action.operation(),
            resource: action.resource(),
            ceiling,
            not_before,
            expires_at,
        }
    }
}

/// The owner's Ed25519 signing key. The secret never appears in `Debug`
/// output and is wiped from memory on drop.
pub struct OwnerSigningKey {
    key: SigningKey,
}

impl fmt::Debug for OwnerSigningKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OwnerSigningKey")
            .field("key_id", &crate::hex::encode(&self.key_id()))
            .field("secret", &"<redacted>")
            .finish()
    }
}

impl OwnerSigningKey {
    /// Generates a key from the operating system's CSPRNG.
    pub fn generate() -> Result<Self, KeystoneError> {
        let mut seed = Zeroizing::new([0u8; 32]);
        random_bytes(seed.as_mut())?;
        Ok(Self {
            key: SigningKey::from_bytes(&seed),
        })
    }

    /// Restores a key from its 32-byte seed, wiping the caller's copy.
    pub fn from_seed(mut seed: [u8; 32]) -> Self {
        let key = SigningKey::from_bytes(&seed);
        seed.zeroize();
        Self { key }
    }

    /// The seed, for storage in a platform secret store (for example the iOS
    /// Keychain). The returned buffer is wiped when dropped.
    pub fn export_seed(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.key.to_bytes())
    }

    /// The Ed25519 public key.
    pub fn public_key(&self) -> [u8; 32] {
        self.key.verifying_key().to_bytes()
    }

    /// The key id tokens carry.
    pub fn key_id(&self) -> [u8; 32] {
        key_id_for(&self.public_key())
    }

    /// Signs a capability token for `request`.
    pub fn issue(&self, request: &TokenRequest) -> Result<CapabilityToken, KeystoneError> {
        let resource_hash = request
            .resource
            .canonical_hash()
            .map_err(|_| KeystoneError::Token(TokenError::Malformed))?;
        if request.expires_at <= request.not_before {
            return Err(TokenError::InvalidWindow.into());
        }
        let mut token_id = [0u8; 16];
        random_bytes(&mut token_id)?;
        let claims = TokenClaims {
            token_id,
            key_id: self.key_id(),
            subject: request.subject.clone(),
            tool: request.tool.clone(),
            operation: request.operation,
            resource_hash,
            ceiling: request.ceiling,
            not_before: request.not_before,
            expires_at: request.expires_at,
        };
        let body = claims.encode_body()?;
        let signature = self.key.sign(&signing_message(&body)).to_bytes();
        Ok(CapabilityToken {
            claims,
            body,
            signature,
        })
    }

    /// Writes the seed to a new file with mode 0600. Refuses to overwrite an
    /// existing file or follow a symlink.
    pub fn write_seed_file(&self, path: &Path) -> Result<(), KeystoneError> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(KEY_FILE_MODE)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(path)
            .map_err(KeystoneError::Io)?;
        let seed = self.export_seed();
        file.write_all(seed.as_ref()).map_err(KeystoneError::Io)?;
        file.sync_all().map_err(KeystoneError::Io)?;
        Ok(())
    }

    /// Reads a seed file written by [`OwnerSigningKey::write_seed_file`].
    /// Rejects symlinks, non-regular files, files readable by group or
    /// others, and files that are not exactly 32 bytes.
    pub fn read_seed_file(path: &Path) -> Result<Self, KeystoneError> {
        let mut file = OpenOptions::new()
            .read(true)
            .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits() as i32)
            .open(path)
            .map_err(KeystoneError::Io)?;
        let meta = file.metadata().map_err(KeystoneError::Io)?;
        if !meta.is_file() || meta.mode() & 0o077 != 0 {
            return Err(KeystoneError::InsecureKeyFile);
        }
        if meta.len() != 32 {
            return Err(KeystoneError::InvalidKeyLength);
        }
        let mut seed = Zeroizing::new([0u8; 32]);
        file.read_exact(seed.as_mut()).map_err(KeystoneError::Io)?;
        let mut extra = [0u8; 1];
        if file.read(&mut extra).map_err(KeystoneError::Io)? != 0 {
            return Err(KeystoneError::InvalidKeyLength);
        }
        Ok(Self {
            key: SigningKey::from_bytes(&seed),
        })
    }
}

/// Lifecycle state of a trusted issuer key.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyStatus {
    /// Tokens signed by this key are accepted.
    Active,
    /// The key was rotated out; its tokens are accepted until this Unix time.
    VerifyOnlyUntil(u64),
    /// The key is revoked; its tokens are rejected.
    Revoked,
}

#[derive(Clone)]
struct TrustedKey {
    key: VerifyingKey,
    status: KeyStatus,
}

/// The set of issuer keys Keystone trusts.
#[derive(Clone, Default)]
pub struct KeyRegistry {
    keys: HashMap<[u8; 32], TrustedKey>,
}

impl fmt::Debug for KeyRegistry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut m = f.debug_map();
        for (id, k) in &self.keys {
            m.entry(&crate::hex::encode(id), &k.status);
        }
        m.finish()
    }
}

impl KeyRegistry {
    /// An empty registry, which rejects every token.
    pub fn new() -> Self {
        Self::default()
    }

    /// Trusts a public key. A key that was revoked stays revoked.
    pub fn trust(&mut self, public_key: &[u8; 32]) -> Result<[u8; 32], KeystoneError> {
        let key =
            VerifyingKey::from_bytes(public_key).map_err(|_| KeystoneError::InvalidPublicKey)?;
        if key.is_weak() {
            return Err(KeystoneError::InvalidPublicKey);
        }
        let id = key_id_for(public_key);
        self.keys.entry(id).or_insert(TrustedKey {
            key,
            status: KeyStatus::Active,
        });
        Ok(id)
    }

    /// Rotates from `old` to `new_public_key`: the new key becomes active and
    /// the old one verifies only until `old_valid_until`.
    pub fn rotate(
        &mut self,
        old: &[u8; 32],
        new_public_key: &[u8; 32],
        old_valid_until: u64,
    ) -> Result<[u8; 32], KeystoneError> {
        if !self.keys.contains_key(old) {
            return Err(KeystoneError::UnknownKey);
        }
        let new_id = self.trust(new_public_key)?;
        if let Some(k) = self.keys.get_mut(old) {
            if k.status != KeyStatus::Revoked {
                k.status = KeyStatus::VerifyOnlyUntil(old_valid_until);
            }
        }
        Ok(new_id)
    }

    /// Revokes a key. Returns false if it was unknown.
    pub fn revoke(&mut self, key_id: &[u8; 32]) -> bool {
        match self.keys.get_mut(key_id) {
            Some(k) => {
                k.status = KeyStatus::Revoked;
                true
            }
            None => false,
        }
    }

    /// Current status of a key.
    pub fn status(&self, key_id: &[u8; 32]) -> Option<KeyStatus> {
        self.keys.get(key_id).map(|k| k.status)
    }

    fn verifier(&self, key_id: &[u8; 32], now: u64) -> Result<VerifyingKey, TokenError> {
        let k = self.keys.get(key_id).ok_or(TokenError::UnknownKey)?;
        match k.status {
            KeyStatus::Active => Ok(k.key),
            KeyStatus::VerifyOnlyUntil(t) if now < t => Ok(k.key),
            KeyStatus::VerifyOnlyUntil(_) => Err(TokenError::KeyRetired),
            KeyStatus::Revoked => Err(TokenError::KeyRevoked),
        }
    }
}

/// Keystone tuning.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KeystoneConfig {
    /// Longest permitted `expires_at - not_before`.
    pub max_lifetime_secs: u64,
    /// Tolerance for an issuer clock that runs slightly ahead (applies to
    /// `not_before` only; expiry is never extended).
    pub clock_skew_secs: u64,
}

impl Default for KeystoneConfig {
    fn default() -> Self {
        Self {
            max_lifetime_secs: DEFAULT_MAX_LIFETIME_SECS,
            clock_skew_secs: 0,
        }
    }
}

/// A token whose signature, issuer and time window have been checked. Only
/// Keystone can construct one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedToken {
    claims: TokenClaims,
}

impl VerifiedToken {
    /// The verified claims.
    pub fn claims(&self) -> &TokenClaims {
        &self.claims
    }
}

#[derive(Default)]
struct TokenState {
    consumed: HashMap<[u8; 16], u64>,
    revoked: HashSet<[u8; 16]>,
    /// Highest wall time seen. Keystone's notion of "now" never moves
    /// backwards, so a clock regression cannot revive an expired token
    /// whose replay record was pruned.
    high_water: u64,
}

/// The capability kernel.
pub struct Keystone {
    registry: RwLock<KeyRegistry>,
    state: Mutex<TokenState>,
    config: KeystoneConfig,
    clock: Arc<dyn WallClock>,
}

impl fmt::Debug for Keystone {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Keystone")
            .field("config", &self.config)
            .finish_non_exhaustive()
    }
}

impl Keystone {
    /// Creates Keystone with a key registry, configuration and clock.
    pub fn new(registry: KeyRegistry, config: KeystoneConfig, clock: Arc<dyn WallClock>) -> Self {
        Self {
            registry: RwLock::new(registry),
            state: Mutex::new(TokenState::default()),
            config,
            clock,
        }
    }

    fn lock_state(&self) -> MutexGuard<'_, TokenState> {
        // A poisoned lock means a panic happened while holding it. The state
        // only ever grows sets, so continuing with it is safe and keeps
        // replay protection in force.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn now(&self, state: &mut TokenState) -> Result<u64, TokenError> {
        let wall = self
            .clock
            .unix_seconds()
            .ok_or(TokenError::ClockUnavailable)?;
        let now = wall.max(state.high_water);
        state.high_water = now;
        Ok(now)
    }

    /// Runs `f` with write access to the key registry (rotation, revocation).
    pub fn with_registry<R>(&self, f: impl FnOnce(&mut KeyRegistry) -> R) -> R {
        let mut reg = self.registry.write().unwrap_or_else(|e| e.into_inner());
        f(&mut reg)
    }

    /// Decodes and verifies a token: format, trusted issuer, strict Ed25519
    /// signature and time window. Does **not** consume it.
    pub fn verify(&self, token_bytes: &[u8]) -> Result<VerifiedToken, TokenError> {
        let token = CapabilityToken::from_bytes(token_bytes)?;
        let now = {
            let mut st = self.lock_state();
            self.now(&mut st)?
        };
        let verifier = {
            let reg = self.registry.read().unwrap_or_else(|e| e.into_inner());
            reg.verifier(&token.claims.key_id, now)?
        };
        let signature = Signature::from_bytes(&token.signature);
        verifier
            .verify_strict(&signing_message(&token.body), &signature)
            .map_err(|_| TokenError::InvalidSignature)?;
        let c = &token.claims;
        if c.expires_at <= c.not_before {
            return Err(TokenError::InvalidWindow);
        }
        if c.expires_at - c.not_before > self.config.max_lifetime_secs {
            return Err(TokenError::LifetimeTooLong);
        }
        if now.saturating_add(self.config.clock_skew_secs) < c.not_before {
            return Err(TokenError::NotYetValid);
        }
        if now >= c.expires_at {
            return Err(TokenError::Expired);
        }
        Ok(VerifiedToken {
            claims: token.claims,
        })
    }

    /// Atomically marks a verified token as used. Exactly one caller can
    /// succeed for a given token id; revocation and expiry are re-checked
    /// under the same lock. Aegis calls this as the final step of a permit,
    /// so consumption and authorization are one atomic decision.
    pub(crate) fn consume(&self, token: &VerifiedToken) -> Result<(), TokenError> {
        let mut st = self.lock_state();
        let now = self.now(&mut st)?;
        let c = &token.claims;
        if now >= c.expires_at {
            return Err(TokenError::Expired);
        }
        if st.revoked.contains(&c.token_id) {
            return Err(TokenError::Revoked);
        }
        if st.consumed.contains_key(&c.token_id) {
            return Err(TokenError::AlreadyUsed);
        }
        st.consumed.insert(c.token_id, c.expires_at);
        Ok(())
    }

    /// Revokes a token id. Takes effect for every later authorization.
    pub fn revoke_token(&self, token_id: [u8; 16]) {
        self.lock_state().revoked.insert(token_id);
    }

    /// True if the token id was revoked.
    pub fn is_revoked(&self, token_id: &[u8; 16]) -> bool {
        self.lock_state().revoked.contains(token_id)
    }

    /// Drops replay records for tokens that have expired. Safe because
    /// Keystone's clock never moves backwards (see `high_water`), so an
    /// expired token can never verify again. Returns the number removed.
    pub fn prune_expired(&self) -> usize {
        let mut st = self.lock_state();
        let Ok(now) = self.now(&mut st) else {
            return 0;
        };
        let before = st.consumed.len();
        st.consumed.retain(|_, exp| *exp > now);
        before - st.consumed.len()
    }
}

/// Restrictions no token and no owner decision can override.
///
/// The default forbids nothing by path and disables process execution.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MandatoryPolicy {
    /// Paths no action may touch (key stores, kernel state). Compared
    /// case-insensitively on segment boundaries.
    pub forbidden_prefixes: Vec<String>,
    /// Whether `process_execute` is possible at all. False on iPhone, where
    /// apps cannot spawn processes.
    pub allow_process_execution: bool,
}

impl MandatoryPolicy {
    /// Returns the restriction an action violates, if any.
    pub fn violation(&self, action: &Action) -> Option<&'static str> {
        let under = |path: &str| {
            let p = path.to_lowercase();
            self.forbidden_prefixes.iter().any(|f| {
                let f = f.to_lowercase();
                let f = f.trim_end_matches('/');
                f.is_empty() || p == f || (p.starts_with(f) && p[f.len()..].starts_with('/'))
            })
        };
        match action {
            Action::FileRead { path }
            | Action::FileWrite { path, .. }
            | Action::FileDelete { path } => under(path).then_some("forbidden_path"),
            Action::ProcessExecute { executable, .. } => {
                if !self.allow_process_execution {
                    Some("process_execution_disabled")
                } else if under(executable) {
                    Some("forbidden_path")
                } else {
                    None
                }
            }
            Action::NetworkConnect { .. } => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clock::ManualClock;

    fn setup() -> (OwnerSigningKey, Keystone, ManualClock) {
        let owner = OwnerSigningKey::generate().unwrap();
        let mut reg = KeyRegistry::new();
        reg.trust(&owner.public_key()).unwrap();
        let clock = ManualClock::new(1_000, 0);
        let ks = Keystone::new(reg, KeystoneConfig::default(), Arc::new(clock.clone()));
        (owner, ks, clock)
    }

    fn request() -> TokenRequest {
        TokenRequest {
            subject: "jarvis".into(),
            tool: "files.read".into(),
            operation: Operation::Read,
            resource: Resource::File {
                path: "/w/a".into(),
            },
            ceiling: Tier::T0,
            not_before: 900,
            expires_at: 1_100,
        }
    }

    #[test]
    fn issue_verify_round_trip() {
        let (owner, ks, _) = setup();
        let t = owner.issue(&request()).unwrap();
        let decoded = CapabilityToken::from_wire(&t.to_wire()).unwrap();
        assert_eq!(decoded, t);
        let v = ks.verify(&t.to_bytes()).unwrap();
        assert_eq!(v.claims().subject, "jarvis");
    }

    #[test]
    fn strict_decoding() {
        let (owner, _, _) = setup();
        let mut b = owner.issue(&request()).unwrap().to_bytes();
        b.push(0);
        assert_eq!(
            CapabilityToken::from_bytes(&b),
            Err(TokenError::TrailingBytes)
        );
        b.pop();
        b[0] = 2;
        assert_eq!(
            CapabilityToken::from_bytes(&b),
            Err(TokenError::UnsupportedVersion)
        );
        assert_eq!(
            CapabilityToken::from_bytes(&[1, 2, 3]),
            Err(TokenError::Malformed)
        );
        assert_eq!(
            CapabilityToken::from_wire("not base64!"),
            Err(TokenError::Malformed)
        );
    }

    #[test]
    fn single_use_and_revocation() {
        let (owner, ks, _) = setup();
        let t = owner.issue(&request()).unwrap();
        let v = ks.verify(&t.to_bytes()).unwrap();
        assert_eq!(ks.consume(&v), Ok(()));
        assert_eq!(ks.consume(&v), Err(TokenError::AlreadyUsed));
        let t2 = owner.issue(&request()).unwrap();
        let v2 = ks.verify(&t2.to_bytes()).unwrap();
        ks.revoke_token(t2.claims().token_id);
        assert_eq!(ks.consume(&v2), Err(TokenError::Revoked));
    }

    #[test]
    fn time_window_and_clock_regression() {
        let (owner, ks, clock) = setup();
        let t = owner.issue(&request()).unwrap();
        clock.set_wall(899);
        assert_eq!(ks.verify(&t.to_bytes()), Err(TokenError::NotYetValid));
        clock.set_wall(1_100);
        assert_eq!(ks.verify(&t.to_bytes()), Err(TokenError::Expired));
        // Moving the clock back does not revive the token.
        clock.set_wall(1_000);
        assert_eq!(ks.verify(&t.to_bytes()), Err(TokenError::Expired));
    }

    #[test]
    fn key_rotation_and_revocation() {
        let (owner, ks, clock) = setup();
        let t = owner.issue(&request()).unwrap();
        let new_owner = OwnerSigningKey::generate().unwrap();
        ks.with_registry(|r| r.rotate(&owner.key_id(), &new_owner.public_key(), 1_050))
            .unwrap();
        assert!(ks.verify(&t.to_bytes()).is_ok());
        clock.set_wall(1_050);
        assert_eq!(ks.verify(&t.to_bytes()), Err(TokenError::KeyRetired));
        let t_new = new_owner.issue(&request()).unwrap();
        assert!(ks.verify(&t_new.to_bytes()).is_ok());
        ks.with_registry(|r| r.revoke(&new_owner.key_id()));
        assert_eq!(ks.verify(&t_new.to_bytes()), Err(TokenError::KeyRevoked));
    }

    #[test]
    fn weak_or_invalid_public_keys_are_rejected() {
        let mut reg = KeyRegistry::new();
        // The identity point (all zeros except the encoding of y = 1) is weak.
        let mut identity = [0u8; 32];
        identity[0] = 1;
        assert!(matches!(
            reg.trust(&identity),
            Err(KeystoneError::InvalidPublicKey)
        ));
    }

    #[test]
    fn debug_output_never_contains_the_seed() {
        let owner = OwnerSigningKey::from_seed([7u8; 32]);
        let dbg = format!("{owner:?}");
        assert!(dbg.contains("<redacted>"));
        assert!(!dbg.contains(&crate::hex::encode(&[7u8; 32])));
    }

    #[test]
    fn seed_file_permissions_are_enforced() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("owner.key");
        let owner = OwnerSigningKey::generate().unwrap();
        owner.write_seed_file(&path).unwrap();
        assert!(owner.write_seed_file(&path).is_err(), "must not overwrite");
        let restored = OwnerSigningKey::read_seed_file(&path).unwrap();
        assert_eq!(restored.public_key(), owner.public_key());
        std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o644))
            .unwrap();
        assert!(matches!(
            OwnerSigningKey::read_seed_file(&path),
            Err(KeystoneError::InsecureKeyFile)
        ));
    }

    #[test]
    fn mandatory_policy() {
        let m = MandatoryPolicy {
            forbidden_prefixes: vec!["/w/ultron-keys".into()],
            allow_process_execution: false,
        };
        assert_eq!(
            m.violation(&Action::FileRead {
                path: "/W/Ultron-Keys/owner.key".into()
            }),
            Some("forbidden_path")
        );
        assert_eq!(
            m.violation(&Action::FileRead {
                path: "/w/ultron-keysx".into()
            }),
            None
        );
        assert_eq!(
            m.violation(&Action::ProcessExecute {
                executable: "/bin/ls".into(),
                args: vec![]
            }),
            Some("process_execution_disabled")
        );
    }
}
