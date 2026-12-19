//! Rosetta IR — the typed action representation, and the canonical
//! cross-language resource identity that capabilities are bound to.
//!
//! # Canonical resource encoding (frozen, shared with Python)
//!
//! ```text
//! FILE:    0x01 || u64_be(path_length)       || UTF8(path)
//! NETWORK: 0x02 || u64_be(host_length)       || UTF8(host) || u16_be(port)
//! PROCESS: 0x03 || u64_be(executable_length) || UTF8(executable)
//! UNKNOWN: rejected — there is no encoding for it.
//!
//! resource_hash = SHA-256(canonical_resource_bytes)
//! ```
//!
//! Lengths are UTF-8 **byte** lengths. Strings are encoded exactly as given:
//! no Unicode normalization, case folding or path cleanup is applied, so two
//! spellings of the same file (for example NFC and NFD forms of "café")
//! deliberately get different identities. A capability for one spelling never
//! authorizes the other; Stratosphere additionally refuses to classify
//! non-NFC paths at all.
//!
//! Validation happens *before* encoding and is identical in Rust and Python
//! (`python/ultron_harness/contracts.py`), including the order of checks, so
//! the same invalid input yields the same error code in both languages. The
//! fixed vectors in `testvectors/canonical_resources.json` pin this contract.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fmt;

/// Tag byte for a filesystem resource.
pub const TAG_FILE: u8 = 0x01;
/// Tag byte for a network destination.
pub const TAG_NETWORK: u8 = 0x02;
/// Tag byte for an executable.
pub const TAG_PROCESS: u8 = 0x03;

/// Maximum UTF-8 length of a file path or executable path.
pub const MAX_PATH_BYTES: usize = 4096;
/// Maximum length of a DNS host name (RFC 1035).
pub const MAX_HOST_BYTES: usize = 253;
/// Maximum length of one DNS label (RFC 1035).
pub const MAX_LABEL_BYTES: usize = 63;
/// Maximum length of a subject or tool identifier.
pub const MAX_IDENTIFIER_BYTES: usize = 128;
/// Maximum number of process arguments in one action.
pub const MAX_PROCESS_ARGS: usize = 64;
/// Maximum UTF-8 length of one process argument.
pub const MAX_ARG_BYTES: usize = 4096;

/// Why a resource could not be canonically encoded. The string codes are the
/// cross-language contract; Python raises the same codes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum CanonicalError {
    /// The path, host or executable was empty.
    EmptyValue,
    /// The value exceeds its maximum byte length.
    TooLong,
    /// The value contains a C0 control, DEL or C1 control character.
    ControlCharacter,
    /// A path or executable did not start with `/`.
    NotAbsolute,
    /// A host contains a character outside `a-z 0-9 - .`.
    InvalidHostCharacter,
    /// A host has an empty label, a label over 63 bytes, or a label that
    /// starts or ends with `-`.
    InvalidHostLabel,
    /// A numeric host is not a strict dotted-quad IPv4 address.
    InvalidIpv4Literal,
    /// The port is 0.
    InvalidPort,
}

impl CanonicalError {
    /// Stable machine-readable code, identical in Rust and Python.
    pub fn code(self) -> &'static str {
        match self {
            CanonicalError::EmptyValue => "empty_value",
            CanonicalError::TooLong => "too_long",
            CanonicalError::ControlCharacter => "control_character",
            CanonicalError::NotAbsolute => "not_absolute",
            CanonicalError::InvalidHostCharacter => "invalid_host_character",
            CanonicalError::InvalidHostLabel => "invalid_host_label",
            CanonicalError::InvalidIpv4Literal => "invalid_ipv4_literal",
            CanonicalError::InvalidPort => "invalid_port",
        }
    }
}

impl fmt::Display for CanonicalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for CanonicalError {}

/// A resource an action touches. Deserialization rejects unknown kinds and
/// unknown fields, so "UNKNOWN" resources cannot be expressed at all.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Resource {
    /// A filesystem path.
    File {
        /// Absolute path.
        path: String,
    },
    /// A network destination.
    Network {
        /// Lowercase DNS name or dotted-quad IPv4 address.
        host: String,
        /// TCP/UDP port, 1–65535.
        port: u16,
    },
    /// An executable.
    Process {
        /// Absolute path of the executable.
        executable: String,
    },
}

impl Resource {
    /// Validates the resource and returns its canonical bytes.
    pub fn canonical_bytes(&self) -> Result<Vec<u8>, CanonicalError> {
        match self {
            Resource::File { path } => {
                validate_absolute_path(path)?;
                Ok(encode_string(TAG_FILE, path, &[]))
            }
            Resource::Network { host, port } => {
                validate_host(host)?;
                if *port == 0 {
                    return Err(CanonicalError::InvalidPort);
                }
                Ok(encode_string(TAG_NETWORK, host, &port.to_be_bytes()))
            }
            Resource::Process { executable } => {
                validate_absolute_path(executable)?;
                Ok(encode_string(TAG_PROCESS, executable, &[]))
            }
        }
    }

    /// SHA-256 of the canonical bytes.
    pub fn canonical_hash(&self) -> Result<[u8; 32], CanonicalError> {
        let bytes = self.canonical_bytes()?;
        Ok(sha256(&bytes))
    }
}

/// SHA-256 helper returning a plain array.
pub fn sha256(data: &[u8]) -> [u8; 32] {
    let digest = Sha256::digest(data);
    let mut out = [0u8; 32];
    out.copy_from_slice(digest.as_slice());
    out
}

fn encode_string(tag: u8, value: &str, suffix: &[u8]) -> Vec<u8> {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(1 + 8 + bytes.len() + suffix.len());
    out.push(tag);
    // usize -> u64 is lossless on every supported (32/64-bit) target.
    out.extend_from_slice(&(bytes.len() as u64).to_be_bytes());
    out.extend_from_slice(bytes);
    out.extend_from_slice(suffix);
    out
}

/// True for C0 controls (U+0000–U+001F), DEL (U+007F) and C1 controls
/// (U+0080–U+009F).
pub fn is_forbidden_control(c: char) -> bool {
    let u = u32::from(c);
    u <= 0x1F || (0x7F..=0x9F).contains(&u)
}

/// Validates an absolute path or executable. Check order (shared with
/// Python): empty, too long, control character, not absolute.
pub fn validate_absolute_path(path: &str) -> Result<(), CanonicalError> {
    if path.is_empty() {
        return Err(CanonicalError::EmptyValue);
    }
    if path.len() > MAX_PATH_BYTES {
        return Err(CanonicalError::TooLong);
    }
    if path.chars().any(is_forbidden_control) {
        return Err(CanonicalError::ControlCharacter);
    }
    if !path.starts_with('/') {
        return Err(CanonicalError::NotAbsolute);
    }
    Ok(())
}

/// Validates a host. Check order (shared with Python): empty, too long,
/// character set, labels, strict IPv4 when the last label is numeric.
///
/// Uppercase is rejected rather than folded, so the signed identity and the
/// executed destination can never differ by a silent transformation. IPv6
/// literals and internationalized names in Unicode form are rejected; use the
/// ASCII (punycode) form for the latter.
pub fn validate_host(host: &str) -> Result<(), CanonicalError> {
    if host.is_empty() {
        return Err(CanonicalError::EmptyValue);
    }
    if host.len() > MAX_HOST_BYTES {
        return Err(CanonicalError::TooLong);
    }
    if !host
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'.')
    {
        return Err(CanonicalError::InvalidHostCharacter);
    }
    let labels: Vec<&str> = host.split('.').collect();
    for label in &labels {
        if label.is_empty()
            || label.len() > MAX_LABEL_BYTES
            || label.starts_with('-')
            || label.ends_with('-')
        {
            return Err(CanonicalError::InvalidHostLabel);
        }
    }
    let last_is_numeric = labels
        .last()
        .is_some_and(|l| l.bytes().all(|b| b.is_ascii_digit()));
    if last_is_numeric {
        validate_ipv4_labels(&labels)?;
    }
    Ok(())
}

/// Strict dotted quad: exactly four all-digit labels, each 0–255, no leading
/// zeros. Rejects forms like `127.1`, `0x7f.0.0.1` and `010.0.0.1` that some
/// resolvers interpret in surprising ways.
fn validate_ipv4_labels(labels: &[&str]) -> Result<(), CanonicalError> {
    if labels.len() != 4 {
        return Err(CanonicalError::InvalidIpv4Literal);
    }
    for label in labels {
        if !label.bytes().all(|b| b.is_ascii_digit())
            || label.len() > 3
            || (label.len() > 1 && label.starts_with('0'))
        {
            return Err(CanonicalError::InvalidIpv4Literal);
        }
        let value: u16 = label
            .parse()
            .map_err(|_| CanonicalError::InvalidIpv4Literal)?;
        if value > 255 {
            return Err(CanonicalError::InvalidIpv4Literal);
        }
    }
    Ok(())
}

/// Parses a host that passed [`validate_host`] as an IPv4 address, if it is
/// one.
pub fn host_as_ipv4(host: &str) -> Option<[u8; 4]> {
    let labels: Vec<&str> = host.split('.').collect();
    if labels.len() != 4 || validate_ipv4_labels(&labels).is_err() {
        return None;
    }
    let mut out = [0u8; 4];
    for (slot, label) in out.iter_mut().zip(labels) {
        *slot = label.parse().ok()?;
    }
    Some(out)
}

/// What an action does to its resource. Values are part of the capability
/// token encoding and must not be renumbered.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Operation {
    /// Read a file.
    Read,
    /// Create, overwrite or append to a file.
    Write,
    /// Delete a file.
    Delete,
    /// Open a network connection.
    Connect,
    /// Execute a program.
    Execute,
}

impl Operation {
    /// Wire value used in capability tokens.
    pub fn to_u8(self) -> u8 {
        match self {
            Operation::Read => 1,
            Operation::Write => 2,
            Operation::Delete => 3,
            Operation::Connect => 4,
            Operation::Execute => 5,
        }
    }

    /// Parses a wire value; unknown values are rejected.
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            1 => Some(Operation::Read),
            2 => Some(Operation::Write),
            3 => Some(Operation::Delete),
            4 => Some(Operation::Connect),
            5 => Some(Operation::Execute),
            _ => None,
        }
    }
}

/// How a file write treats existing content. It changes the consequence
/// tier, so it is part of the action, not a tool detail.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WriteMode {
    /// Create a new file; fail if it exists.
    CreateNew,
    /// Replace the existing content.
    Overwrite,
    /// Append to the existing content.
    Append,
}

impl WriteMode {
    fn to_u8(self) -> u8 {
        match self {
            WriteMode::CreateNew => 1,
            WriteMode::Overwrite => 2,
            WriteMode::Append => 3,
        }
    }
}

/// A typed action. This is the only form in which an agent can ask the
/// kernel to do anything.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Action {
    /// Read a file.
    FileRead {
        /// Absolute path.
        path: String,
    },
    /// Write a file.
    FileWrite {
        /// Absolute path.
        path: String,
        /// Create, overwrite or append.
        mode: WriteMode,
    },
    /// Delete a file.
    FileDelete {
        /// Absolute path.
        path: String,
    },
    /// Connect to a network destination.
    NetworkConnect {
        /// Lowercase DNS name or dotted-quad IPv4 address.
        host: String,
        /// Port, 1–65535.
        port: u16,
    },
    /// Execute a program directly (never through a shell).
    ProcessExecute {
        /// Absolute path of the executable.
        executable: String,
        /// Arguments, passed verbatim.
        args: Vec<String>,
    },
}

/// Why an action is malformed.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ActionError {
    /// The resource failed canonical validation.
    Canonical(CanonicalError),
    /// More than [`MAX_PROCESS_ARGS`] arguments.
    TooManyArguments,
    /// One argument exceeds [`MAX_ARG_BYTES`].
    ArgumentTooLong,
    /// An argument contains a NUL byte, which `execve` cannot carry.
    ArgumentContainsNul,
}

impl ActionError {
    /// Stable machine-readable code.
    pub fn code(self) -> &'static str {
        match self {
            ActionError::Canonical(e) => e.code(),
            ActionError::TooManyArguments => "too_many_arguments",
            ActionError::ArgumentTooLong => "argument_too_long",
            ActionError::ArgumentContainsNul => "argument_contains_nul",
        }
    }
}

impl fmt::Display for ActionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for ActionError {}

impl From<CanonicalError> for ActionError {
    fn from(e: CanonicalError) -> Self {
        ActionError::Canonical(e)
    }
}

impl Action {
    /// The operation this action performs.
    pub fn operation(&self) -> Operation {
        match self {
            Action::FileRead { .. } => Operation::Read,
            Action::FileWrite { .. } => Operation::Write,
            Action::FileDelete { .. } => Operation::Delete,
            Action::NetworkConnect { .. } => Operation::Connect,
            Action::ProcessExecute { .. } => Operation::Execute,
        }
    }

    /// The resource this action touches.
    pub fn resource(&self) -> Resource {
        match self {
            Action::FileRead { path }
            | Action::FileWrite { path, .. }
            | Action::FileDelete { path } => Resource::File { path: path.clone() },
            Action::NetworkConnect { host, port } => Resource::Network {
                host: host.clone(),
                port: *port,
            },
            Action::ProcessExecute { executable, .. } => Resource::Process {
                executable: executable.clone(),
            },
        }
    }

    /// Checks that the action is well formed.
    pub fn validate(&self) -> Result<(), ActionError> {
        self.resource().canonical_bytes()?;
        if let Action::ProcessExecute { args, .. } = self {
            if args.len() > MAX_PROCESS_ARGS {
                return Err(ActionError::TooManyArguments);
            }
            for arg in args {
                if arg.len() > MAX_ARG_BYTES {
                    return Err(ActionError::ArgumentTooLong);
                }
                if arg.contains('\0') {
                    return Err(ActionError::ArgumentContainsNul);
                }
            }
        }
        Ok(())
    }

    /// Unambiguous binary encoding of the whole action (operation, resource,
    /// write mode and arguments), used to bind decisions to exactly the
    /// action that was authorized.
    pub fn canonical_bytes(&self) -> Result<Vec<u8>, ActionError> {
        self.validate()?;
        let mut out = vec![self.operation().to_u8()];
        out.extend_from_slice(&self.resource().canonical_bytes()?);
        match self {
            Action::FileWrite { mode, .. } => out.push(mode.to_u8()),
            Action::ProcessExecute { args, .. } => {
                out.extend_from_slice(&(args.len() as u64).to_be_bytes());
                for arg in args {
                    out.extend_from_slice(&(arg.len() as u64).to_be_bytes());
                    out.extend_from_slice(arg.as_bytes());
                }
            }
            Action::FileRead { .. } | Action::FileDelete { .. } | Action::NetworkConnect { .. } => {
            }
        }
        Ok(out)
    }

    /// SHA-256 of [`Action::canonical_bytes`].
    pub fn digest(&self) -> Result<[u8; 32], ActionError> {
        Ok(sha256(&self.canonical_bytes()?))
    }
}

/// Why a subject or tool identifier is invalid.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum IdentifierError {
    /// Empty identifier.
    Empty,
    /// Longer than [`MAX_IDENTIFIER_BYTES`].
    TooLong,
    /// Contains characters outside `a-z 0-9 . _ -`, or does not start with a
    /// letter or digit.
    InvalidCharacter,
}

impl IdentifierError {
    /// Stable machine-readable code.
    pub fn code(self) -> &'static str {
        match self {
            IdentifierError::Empty => "identifier_empty",
            IdentifierError::TooLong => "identifier_too_long",
            IdentifierError::InvalidCharacter => "identifier_invalid_character",
        }
    }
}

impl fmt::Display for IdentifierError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for IdentifierError {}

/// Validates a subject (agent) or tool identifier:
/// `^[a-z0-9][a-z0-9._-]{0,127}$`. Restricting the alphabet removes
/// homoglyph and case tricks from identity comparisons.
pub fn validate_identifier(id: &str) -> Result<(), IdentifierError> {
    if id.is_empty() {
        return Err(IdentifierError::Empty);
    }
    if id.len() > MAX_IDENTIFIER_BYTES {
        return Err(IdentifierError::TooLong);
    }
    let bytes = id.as_bytes();
    let first_ok = bytes[0].is_ascii_lowercase() || bytes[0].is_ascii_digit();
    let rest_ok = bytes
        .iter()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'.' | b'_' | b'-'));
    if !first_ok || !rest_ok {
        return Err(IdentifierError::InvalidCharacter);
    }
    Ok(())
}

/// A proposal from an agent: "subject wants tool to perform action".
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Proposal {
    /// Caller-chosen identifier for correlation and audit.
    pub proposal_id: String,
    /// The agent making the request.
    pub subject: String,
    /// The tool that would perform the action.
    pub tool: String,
    /// The action itself.
    pub action: Action,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hex;

    fn file(p: &str) -> Resource {
        Resource::File { path: p.into() }
    }

    #[test]
    fn file_encoding_matches_spec_layout() {
        let bytes = file("/a").canonical_bytes().unwrap();
        assert_eq!(hex::encode(&bytes), "0100000000000000022f61");
    }

    #[test]
    fn network_encoding_appends_big_endian_port() {
        let r = Resource::Network {
            host: "a.io".into(),
            port: 443,
        };
        assert_eq!(
            hex::encode(&r.canonical_bytes().unwrap()),
            "020000000000000004612e696f01bb"
        );
    }

    #[test]
    fn length_is_utf8_bytes_not_chars() {
        let bytes = file("/é").canonical_bytes().unwrap();
        // '/' is 1 byte, 'é' (U+00E9) is 2 bytes.
        assert_eq!(&bytes[1..9], &3u64.to_be_bytes());
    }

    #[test]
    fn rejects_invalid_resources_in_documented_order() {
        assert_eq!(file("").canonical_bytes(), Err(CanonicalError::EmptyValue));
        assert_eq!(
            file("rel").canonical_bytes(),
            Err(CanonicalError::NotAbsolute)
        );
        // Control character wins over "not absolute": check order is fixed.
        assert_eq!(
            file("rel\n").canonical_bytes(),
            Err(CanonicalError::ControlCharacter)
        );
        let long = format!("/{}", "a".repeat(MAX_PATH_BYTES));
        assert_eq!(file(&long).canonical_bytes(), Err(CanonicalError::TooLong));
    }

    #[test]
    fn host_validation() {
        assert!(validate_host("api.anthropic.com").is_ok());
        assert!(validate_host("192.168.1.20").is_ok());
        assert_eq!(
            validate_host("Example.com"),
            Err(CanonicalError::InvalidHostCharacter)
        );
        assert_eq!(validate_host("a..b"), Err(CanonicalError::InvalidHostLabel));
        assert_eq!(validate_host("-a.b"), Err(CanonicalError::InvalidHostLabel));
        assert_eq!(
            validate_host("127.1"),
            Err(CanonicalError::InvalidIpv4Literal)
        );
        assert_eq!(
            validate_host("010.0.0.1"),
            Err(CanonicalError::InvalidIpv4Literal)
        );
        assert_eq!(
            validate_host("256.0.0.1"),
            Err(CanonicalError::InvalidIpv4Literal)
        );
        assert_eq!(
            validate_host("::1"),
            Err(CanonicalError::InvalidHostCharacter)
        );
        assert_eq!(host_as_ipv4("10.0.0.255"), Some([10, 0, 0, 255]));
        assert_eq!(host_as_ipv4("example.com"), None);
    }

    #[test]
    fn port_zero_is_invalid() {
        let r = Resource::Network {
            host: "a.io".into(),
            port: 0,
        };
        assert_eq!(r.canonical_bytes(), Err(CanonicalError::InvalidPort));
    }

    #[test]
    fn unknown_resource_kind_does_not_deserialize() {
        assert!(serde_json::from_str::<Resource>(r#"{"kind":"unknown","path":"/x"}"#).is_err());
        assert!(
            serde_json::from_str::<Resource>(r#"{"kind":"file","path":"/x","extra":1}"#).is_err()
        );
        assert!(serde_json::from_str::<Resource>(r#"{"kind":"file","path":"/x"}"#).is_ok());
    }

    #[test]
    fn action_digest_binds_write_mode_and_args() {
        let a = Action::FileWrite {
            path: "/w/x".into(),
            mode: WriteMode::CreateNew,
        };
        let b = Action::FileWrite {
            path: "/w/x".into(),
            mode: WriteMode::Overwrite,
        };
        assert_ne!(a.digest().unwrap(), b.digest().unwrap());
        let p1 = Action::ProcessExecute {
            executable: "/bin/ls".into(),
            args: vec!["a b".into()],
        };
        let p2 = Action::ProcessExecute {
            executable: "/bin/ls".into(),
            args: vec!["a".into(), "b".into()],
        };
        assert_ne!(p1.digest().unwrap(), p2.digest().unwrap());
    }

    #[test]
    fn identifiers() {
        assert!(validate_identifier("jarvis-agent.1").is_ok());
        assert_eq!(validate_identifier(""), Err(IdentifierError::Empty));
        assert_eq!(
            validate_identifier("Jarvis"),
            Err(IdentifierError::InvalidCharacter)
        );
        assert_eq!(
            validate_identifier("-x"),
            Err(IdentifierError::InvalidCharacter)
        );
        assert_eq!(
            validate_identifier(&"a".repeat(129)),
            Err(IdentifierError::TooLong)
        );
    }
}
