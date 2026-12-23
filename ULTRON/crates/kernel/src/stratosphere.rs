//! Stratosphere — deterministic consequence classification.
//!
//! Stratosphere answers one question: *if this action ran, how bad could the
//! consequences be?* It never answers *may it run?* — that is Aegis's job, and
//! a [`Tier::T0`] result authorizes nothing.
//!
//! | Tier | Meaning |
//! |------|---------|
//! | T0 | No side effects, low sensitivity (reads inside the workspace). |
//! | T1 | Contained and reversible (create a new workspace file, read OS files). |
//! | T2 | Hard to reverse or leaves the device (overwrite/delete in the workspace, public network, read-only utilities). |
//! | T3 | Irreversible or high impact (secrets, system paths, internal networks, shells, privilege tools, unknown programs). |
//! | Unknown | Malformed or ambiguous. Always denied. |
//!
//! Classification is a pure function of the policy and the action: no clock,
//! no filesystem access, no randomness. Because it is lexical, it cannot see
//! symlinks or files that change after classification; Sentinel's
//! [`crate::sentinel::safe_fs`] closes that gap at the execution boundary by
//! refusing to traverse symlinks and by operating on pinned directory
//! descriptors.

use crate::rosetta::{host_as_ipv4, Action, WriteMode};
use serde::{Deserialize, Serialize};
use std::fmt;
use unicode_normalization::is_nfc;

/// Consequence tier, ordered from least to most severe.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Tier {
    /// No side effects, low sensitivity.
    T0,
    /// Contained and reversible.
    T1,
    /// Hard to reverse, or leaves the device.
    T2,
    /// Irreversible or high impact.
    T3,
}

impl Tier {
    /// Wire value used in capability tokens.
    pub fn to_u8(self) -> u8 {
        match self {
            Tier::T0 => 0,
            Tier::T1 => 1,
            Tier::T2 => 2,
            Tier::T3 => 3,
        }
    }

    /// Parses a wire value; anything else is rejected.
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(Tier::T0),
            1 => Some(Tier::T1),
            2 => Some(Tier::T2),
            3 => Some(Tier::T3),
            _ => None,
        }
    }
}

impl fmt::Display for Tier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let s = match self {
            Tier::T0 => "T0",
            Tier::T1 => "T1",
            Tier::T2 => "T2",
            Tier::T3 => "T3",
        };
        f.write_str(s)
    }
}

/// How hard the effect of an action is to undo.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Reversibility {
    /// Nothing changes.
    NoSideEffects,
    /// The effect can be undone (for example, delete the file just created).
    Reversible,
    /// Undoing is possible only partly or with effort; data may have left.
    HardToReverse,
    /// The previous state is gone.
    Irreversible,
}

/// The result of classifying an action.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Classification {
    /// The action was understood.
    Classified {
        /// Consequence tier.
        tier: Tier,
        /// Reversibility assessment.
        reversibility: Reversibility,
        /// Machine-readable reasons, most significant first.
        reasons: Vec<&'static str>,
    },
    /// The action is malformed or ambiguous. Aegis always denies these.
    Unknown {
        /// Machine-readable reason.
        reason: &'static str,
    },
}

impl Classification {
    /// The tier, or `None` for [`Classification::Unknown`].
    pub fn tier(&self) -> Option<Tier> {
        match self {
            Classification::Classified { tier, .. } => Some(*tier),
            Classification::Unknown { .. } => None,
        }
    }

    fn classified(tier: Tier, reversibility: Reversibility, reasons: Vec<&'static str>) -> Self {
        Classification::Classified {
            tier,
            reversibility,
            reasons,
        }
    }
}

/// Why a policy is unusable.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PolicyError(pub String);

impl fmt::Display for PolicyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "invalid Stratosphere policy: {}", self.0)
    }
}

impl std::error::Error for PolicyError {}

/// Classification policy. Path prefixes are compared case-insensitively on
/// whole path segments, because the default APFS volumes on macOS and iOS are
/// case-insensitive: `/ETC/hosts` and `/etc/hosts` are the same file there.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StratospherePolicy {
    /// Directories the agent is meant to work in.
    pub workspace_roots: Vec<String>,
    /// Paths holding secrets (keys, credentials, the kernel's own state).
    pub sensitive_prefixes: Vec<String>,
    /// Path segment names that mark secrets wherever they appear.
    pub sensitive_segments: Vec<String>,
    /// Operating-system locations.
    pub system_prefixes: Vec<String>,
    /// Ports treated as ordinary web traffic.
    pub standard_ports: Vec<u16>,
    /// Absolute paths of programs known to only read.
    pub read_only_utilities: Vec<String>,
}

impl Default for StratospherePolicy {
    fn default() -> Self {
        let s = |v: &[&str]| v.iter().map(|x| (*x).to_owned()).collect::<Vec<_>>();
        Self {
            workspace_roots: Vec::new(),
            sensitive_prefixes: Vec::new(),
            sensitive_segments: s(&[
                ".ssh",
                ".gnupg",
                ".aws",
                ".azure",
                ".kube",
                ".docker",
                ".netrc",
                ".git-credentials",
                ".password-store",
                ".env",
                "keychains",
                "id_rsa",
                "id_ecdsa",
                "id_ed25519",
                "ultron-keys",
            ]),
            system_prefixes: s(&[
                "/system",
                "/usr",
                "/bin",
                "/sbin",
                "/etc",
                "/private/etc",
                "/private/var/db",
                "/var/db",
                "/library",
                "/applications",
                "/dev",
                "/cores",
                "/opt",
                "/boot",
                "/proc",
                "/sys",
            ]),
            standard_ports: vec![80, 443],
            read_only_utilities: s(&[
                "/bin/ls",
                "/bin/cat",
                "/bin/echo",
                "/bin/pwd",
                "/bin/date",
                "/usr/bin/head",
                "/usr/bin/tail",
                "/usr/bin/wc",
                "/usr/bin/grep",
                "/usr/bin/stat",
                "/usr/bin/file",
                "/usr/bin/sort",
                "/usr/bin/uniq",
                "/usr/bin/cut",
                "/usr/bin/uname",
                "/usr/bin/whoami",
            ]),
        }
    }
}

/// Programs that change privileges or system state.
const PRIVILEGED_TOOLS: &[&str] = &[
    "sudo",
    "su",
    "doas",
    "pkexec",
    "launchctl",
    "systemctl",
    "service",
    "chmod",
    "chown",
    "chflags",
    "chgrp",
    "dscl",
    "security",
    "csrutil",
    "nvram",
    "diskutil",
    "kextload",
    "kmutil",
    "mount",
    "umount",
    "dd",
    "spctl",
    "defaults",
    "crontab",
    "at",
    "visudo",
    "passwd",
    "useradd",
    "usermod",
    "shutdown",
    "reboot",
    "halt",
    "kill",
    "killall",
    "pkill",
    "rm",
    "mv",
    "cp",
    "ln",
    "install",
    "tccutil",
];

/// Programs that run arbitrary code.
const INTERPRETERS: &[&str] = &[
    "sh",
    "bash",
    "zsh",
    "fish",
    "dash",
    "ksh",
    "csh",
    "tcsh",
    "env",
    "xargs",
    "nohup",
    "exec",
    "osascript",
    "swift",
    "deno",
    "bun",
    "lua",
    "pwsh",
    "powershell",
    "open",
    "find",
    "awk",
    "sed",
    "vim",
    "vi",
    "emacs",
    "make",
    "git",
];

/// Interpreter families matched by prefix (`python3.12`, `perl5.34`, ...).
const INTERPRETER_PREFIXES: &[&str] = &["python", "perl", "ruby", "node", "php", "java"];

/// Programs that move data over the network.
const NETWORK_TOOLS: &[&str] = &[
    "curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "netcat", "socat", "telnet",
    "ftp", "tftp",
];

/// Characters that look like `/` or `.` or are invisible, and so make a path
/// mean something other than what it appears to mean.
const AMBIGUOUS_CHARS: &[char] = &[
    '\u{2215}', '\u{2044}', '\u{FF0F}', '\u{29F8}', '\u{2571}', '\u{1735}', // slash-likes
    '\u{2216}', '\u{FE68}', '\u{FF3C}', '\u{29F5}', '\u{29F9}', // backslash-likes
    '\u{2024}', '\u{FF0E}', '\u{FE52}', '\u{3002}', '\u{0701}', '\u{0702}', // dot-likes
    '\u{200B}', '\u{200C}', '\u{200D}', '\u{2060}', '\u{FEFF}', '\u{00AD}',
    '\u{180E}', // invisible
    '\u{200E}', '\u{200F}', '\u{061C}', '\u{202A}', '\u{202B}', '\u{202C}', '\u{202D}', '\u{202E}',
    '\u{2066}', '\u{2067}', '\u{2068}', '\u{2069}', // bidirectional controls
];

/// Returns why a path is ambiguous, or `None` if it is a clean absolute path.
/// Assumes canonical validation already passed (absolute, no controls).
pub fn path_ambiguity(path: &str) -> Option<&'static str> {
    if path == "/" {
        return Some("root_path");
    }
    if path.contains('\\') {
        return Some("backslash_separator");
    }
    if path.contains("//") {
        return Some("empty_segment");
    }
    if path.ends_with('/') {
        return Some("trailing_separator");
    }
    if path.split('/').any(|seg| seg == "." || seg == "..") {
        return Some("dot_segment");
    }
    if path.chars().any(|c| AMBIGUOUS_CHARS.contains(&c)) {
        return Some("ambiguous_unicode");
    }
    if !is_nfc(path) {
        return Some("not_nfc");
    }
    None
}

fn lower(s: &str) -> String {
    s.to_lowercase()
}

/// True if `path_lc` equals `prefix_lc` or lies beneath it on a segment
/// boundary. Both must already be lowercase.
fn is_under(path_lc: &str, prefix_lc: &str) -> bool {
    let prefix_lc = prefix_lc.trim_end_matches('/');
    if prefix_lc.is_empty() {
        return true;
    }
    path_lc == prefix_lc
        || (path_lc.starts_with(prefix_lc) && path_lc[prefix_lc.len()..].starts_with('/'))
}

fn basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

fn is_internal_ipv4(ip: [u8; 4]) -> bool {
    let [a, b, c, _] = ip;
    a == 0                                   // 0.0.0.0/8 "this network"
        || a == 10                           // 10.0.0.0/8 private
        || (a == 100 && (64..=127).contains(&b)) // 100.64.0.0/10 carrier-grade NAT
        || a == 127                          // loopback
        || (a == 169 && b == 254)            // link-local, cloud metadata services
        || (a == 172 && (16..=31).contains(&b)) // 172.16.0.0/12 private
        || (a == 192 && b == 0 && c == 0)    // 192.0.0.0/24 IETF protocol assignments
        || (a == 192 && b == 0 && c == 2)    // TEST-NET-1
        || (a == 192 && b == 88 && c == 99)  // 6to4 relay anycast
        || (a == 192 && b == 168)            // 192.168.0.0/16 private
        || (a == 198 && (b == 18 || b == 19)) // benchmarking
        || (a == 198 && b == 51 && c == 100) // TEST-NET-2
        || (a == 203 && b == 0 && c == 113)  // TEST-NET-3
        || a >= 224 // multicast, reserved, broadcast
}

fn is_internal_hostname(host: &str) -> bool {
    const SUFFIXES: &[&str] = &[
        ".localhost",
        ".local",
        ".lan",
        ".home",
        ".internal",
        ".intranet",
        ".corp",
        ".private",
        ".home.arpa",
    ];
    !host.contains('.') || host == "localhost" || SUFFIXES.iter().any(|s| host.ends_with(s))
}

impl StratospherePolicy {
    /// A default policy with the given workspace roots.
    pub fn with_workspace<I, S>(roots: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        Self {
            workspace_roots: roots.into_iter().map(Into::into).collect(),
            ..Self::default()
        }
    }

    /// Rejects policies that would make classification unsafe: relative or
    /// ambiguous roots, or `/` as a workspace (which would make every read T0).
    pub fn validate(&self) -> Result<(), PolicyError> {
        for root in &self.workspace_roots {
            if crate::rosetta::validate_absolute_path(root).is_err() {
                return Err(PolicyError(format!(
                    "workspace root {root:?} is not a valid absolute path"
                )));
            }
            if let Some(why) = path_ambiguity(root) {
                return Err(PolicyError(format!(
                    "workspace root {root:?} is ambiguous ({why})"
                )));
            }
        }
        for p in self.sensitive_prefixes.iter().chain(&self.system_prefixes) {
            if !p.starts_with('/') {
                return Err(PolicyError(format!("prefix {p:?} is not absolute")));
            }
        }
        for u in &self.read_only_utilities {
            if crate::rosetta::validate_absolute_path(u).is_err() || path_ambiguity(u).is_some() {
                return Err(PolicyError(format!(
                    "utility {u:?} is not a clean absolute path"
                )));
            }
        }
        if self.standard_ports.contains(&0) {
            return Err(PolicyError("port 0 cannot be standard".into()));
        }
        Ok(())
    }

    /// Classifies an action. Deterministic: the same policy and action always
    /// give the same result.
    pub fn classify(&self, action: &Action) -> Classification {
        if action.validate().is_err() {
            return Classification::Unknown {
                reason: "malformed_action",
            };
        }
        match action {
            Action::FileRead { path } => self.classify_file(path, FileOp::Read),
            Action::FileWrite { path, mode } => self.classify_file(path, FileOp::Write(*mode)),
            Action::FileDelete { path } => self.classify_file(path, FileOp::Delete),
            Action::NetworkConnect { host, port } => self.classify_network(host, *port),
            Action::ProcessExecute { executable, args } => self.classify_process(executable, args),
        }
    }

    fn is_sensitive(&self, path_lc: &str) -> bool {
        self.sensitive_prefixes
            .iter()
            .any(|p| is_under(path_lc, &lower(p)))
            || path_lc
                .split('/')
                .any(|seg| self.sensitive_segments.iter().any(|s| seg == lower(s)))
    }

    fn is_system(&self, path_lc: &str) -> bool {
        self.system_prefixes
            .iter()
            .any(|p| is_under(path_lc, &lower(p)))
    }

    fn in_workspace(&self, path_lc: &str) -> bool {
        self.workspace_roots
            .iter()
            .any(|r| is_under(path_lc, &lower(r)))
    }

    fn classify_file(&self, path: &str, op: FileOp) -> Classification {
        use Reversibility::*;
        use Tier::*;
        if let Some(reason) = path_ambiguity(path) {
            return Classification::Unknown { reason };
        }
        let p = lower(path);
        let sensitive = self.is_sensitive(&p);
        let system = self.is_system(&p);
        let workspace = self.in_workspace(&p);
        let c = Classification::classified;
        match op {
            FileOp::Read => {
                if sensitive {
                    c(T3, NoSideEffects, vec!["secret_material"])
                } else if workspace {
                    c(T0, NoSideEffects, vec!["inside_workspace"])
                } else if system {
                    c(T1, NoSideEffects, vec!["system_path"])
                } else {
                    c(T2, NoSideEffects, vec!["outside_workspace"])
                }
            }
            FileOp::Write(mode) => {
                if sensitive {
                    c(T3, Irreversible, vec!["secret_material"])
                } else if system {
                    c(T3, Irreversible, vec!["system_path"])
                } else if workspace {
                    match mode {
                        WriteMode::CreateNew => {
                            c(T1, Reversible, vec!["inside_workspace", "create_new"])
                        }
                        WriteMode::Append => {
                            c(T2, HardToReverse, vec!["inside_workspace", "append"])
                        }
                        WriteMode::Overwrite => {
                            c(T2, Irreversible, vec!["inside_workspace", "overwrite"])
                        }
                    }
                } else {
                    match mode {
                        WriteMode::CreateNew => {
                            c(T2, Reversible, vec!["outside_workspace", "create_new"])
                        }
                        WriteMode::Append => {
                            c(T3, HardToReverse, vec!["outside_workspace", "append"])
                        }
                        WriteMode::Overwrite => {
                            c(T3, Irreversible, vec!["outside_workspace", "overwrite"])
                        }
                    }
                }
            }
            FileOp::Delete => {
                if sensitive {
                    c(T3, Irreversible, vec!["secret_material", "delete"])
                } else if system {
                    c(T3, Irreversible, vec!["system_path", "delete"])
                } else if workspace {
                    c(T2, Irreversible, vec!["inside_workspace", "delete"])
                } else {
                    c(T3, Irreversible, vec!["outside_workspace", "delete"])
                }
            }
        }
    }

    fn classify_network(&self, host: &str, port: u16) -> Classification {
        use Reversibility::HardToReverse;
        use Tier::*;
        let c = Classification::classified;
        if let Some(ip) = host_as_ipv4(host) {
            if is_internal_ipv4(ip) {
                return c(
                    T3,
                    HardToReverse,
                    vec!["internal_destination", "ip_literal"],
                );
            }
            return c(T3, HardToReverse, vec!["public_ip_literal"]);
        }
        if is_internal_hostname(host) {
            return c(T3, HardToReverse, vec!["internal_destination"]);
        }
        if !self.standard_ports.contains(&port) {
            return c(T3, HardToReverse, vec!["non_standard_port"]);
        }
        c(T2, HardToReverse, vec!["public_destination"])
    }

    fn classify_process(&self, executable: &str, args: &[String]) -> Classification {
        use Reversibility::*;
        use Tier::*;
        let c = Classification::classified;
        if let Some(reason) = path_ambiguity(executable) {
            return Classification::Unknown { reason };
        }
        let exe_lc = lower(executable);
        let base = basename(&exe_lc);
        if PRIVILEGED_TOOLS.contains(&base) {
            return c(T3, Irreversible, vec!["privilege_or_system_tool"]);
        }
        if INTERPRETERS.contains(&base) || INTERPRETER_PREFIXES.iter().any(|p| base.starts_with(p))
        {
            return c(T3, Irreversible, vec!["interpreter_or_shell"]);
        }
        if NETWORK_TOOLS.contains(&base) {
            return c(T3, HardToReverse, vec!["network_tool"]);
        }
        let allowlisted = self.read_only_utilities.iter().any(|u| lower(u) == exe_lc);
        if !allowlisted {
            return c(T3, Irreversible, vec!["unknown_executable"]);
        }
        let risky_arg = args.iter().any(|a| {
            let a = lower(a);
            a.split('/').any(|seg| seg == "..")
                || self.is_sensitive(&a)
                || a.chars().any(|ch| AMBIGUOUS_CHARS.contains(&ch))
        });
        if risky_arg {
            return c(
                T3,
                HardToReverse,
                vec!["read_only_utility", "sensitive_argument"],
            );
        }
        // Executing a program is never below T2, even an allowlisted one.
        c(T2, NoSideEffects, vec!["read_only_utility"])
    }
}

#[derive(Clone, Copy)]
enum FileOp {
    Read,
    Write(WriteMode),
    Delete,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn policy() -> StratospherePolicy {
        StratospherePolicy::with_workspace(["/w"])
    }

    fn read(p: &str) -> Action {
        Action::FileRead { path: p.into() }
    }

    #[test]
    fn tiers_are_ordered_and_round_trip() {
        assert!(Tier::T0 < Tier::T1 && Tier::T2 < Tier::T3);
        for t in [Tier::T0, Tier::T1, Tier::T2, Tier::T3] {
            assert_eq!(Tier::from_u8(t.to_u8()), Some(t));
        }
        assert_eq!(Tier::from_u8(4), None);
    }

    #[test]
    fn file_reads() {
        let p = policy();
        assert_eq!(p.classify(&read("/w/notes.txt")).tier(), Some(Tier::T0));
        assert_eq!(p.classify(&read("/etc/hosts")).tier(), Some(Tier::T1));
        assert_eq!(
            p.classify(&read("/Users/me/doc.pdf")).tier(),
            Some(Tier::T2)
        );
        assert_eq!(p.classify(&read("/w/.env")).tier(), Some(Tier::T3));
        assert_eq!(
            p.classify(&read("/Users/me/.ssh/id_ed25519")).tier(),
            Some(Tier::T3)
        );
    }

    #[test]
    fn workspace_prefix_respects_segment_boundaries() {
        let p = policy();
        assert_eq!(p.classify(&read("/wx/secret")).tier(), Some(Tier::T2));
        assert_eq!(p.classify(&read("/W/notes")).tier(), Some(Tier::T0));
    }

    #[test]
    fn system_paths_are_case_insensitive() {
        let p = policy();
        let w = |path: &str| Action::FileWrite {
            path: path.into(),
            mode: WriteMode::Overwrite,
        };
        assert_eq!(p.classify(&w("/ETC/hosts")).tier(), Some(Tier::T3));
        assert_eq!(p.classify(&w("/etc/hosts")).tier(), Some(Tier::T3));
    }

    #[test]
    fn ambiguous_paths_are_unknown() {
        let p = policy();
        for bad in [
            "/w/../etc/passwd",
            "/w/./x",
            "/w//x",
            "/w/x/",
            "/",
            "/w\\x",
            "/w\u{2215}..\u{2215}etc",
            "/w/\u{FF0E}\u{FF0E}/x",
            "/w/a\u{200B}b",
            "/w/cafe\u{301}",
        ] {
            assert!(
                matches!(p.classify(&read(bad)), Classification::Unknown { .. }),
                "{bad:?} should be Unknown"
            );
        }
        assert_eq!(p.classify(&read("/w/caf\u{e9}")).tier(), Some(Tier::T0));
    }

    #[test]
    fn network_destinations() {
        let p = policy();
        let n = |h: &str, port| Action::NetworkConnect {
            host: h.into(),
            port,
        };
        assert_eq!(
            p.classify(&n("api.anthropic.com", 443)).tier(),
            Some(Tier::T2)
        );
        assert_eq!(
            p.classify(&n("api.anthropic.com", 8443)).tier(),
            Some(Tier::T3)
        );
        assert_eq!(p.classify(&n("192.168.1.20", 11434)).tier(), Some(Tier::T3));
        assert_eq!(p.classify(&n("169.254.169.254", 80)).tier(), Some(Tier::T3));
        assert_eq!(p.classify(&n("8.8.8.8", 443)).tier(), Some(Tier::T3));
        assert_eq!(p.classify(&n("localhost", 443)).tier(), Some(Tier::T3));
        assert_eq!(p.classify(&n("printer.local", 443)).tier(), Some(Tier::T3));
        assert!(matches!(
            p.classify(&n("Bad.Host", 443)),
            Classification::Unknown { .. }
        ));
    }

    #[test]
    fn processes() {
        let p = policy();
        let x = |e: &str, args: &[&str]| Action::ProcessExecute {
            executable: e.into(),
            args: args.iter().map(|a| (*a).to_owned()).collect(),
        };
        assert_eq!(p.classify(&x("/bin/ls", &["/w"])).tier(), Some(Tier::T2));
        assert_eq!(
            p.classify(&x("/bin/ls", &["/Users/me/.ssh"])).tier(),
            Some(Tier::T3)
        );
        assert_eq!(
            p.classify(&x("/bin/zsh", &["-c", "ls"])).tier(),
            Some(Tier::T3)
        );
        assert_eq!(p.classify(&x("/usr/bin/sudo", &[])).tier(), Some(Tier::T3));
        assert_eq!(
            p.classify(&x("/usr/bin/python3.12", &[])).tier(),
            Some(Tier::T3)
        );
        assert_eq!(p.classify(&x("/w/tool", &[])).tier(), Some(Tier::T3));
        assert!(matches!(
            p.classify(&x("bin/ls", &[])),
            Classification::Unknown { .. }
        ));
    }

    #[test]
    fn classification_is_deterministic() {
        let p = policy();
        let a = read("/w/a");
        let first = p.classify(&a);
        for _ in 0..100 {
            assert_eq!(p.classify(&a), first);
        }
    }

    #[test]
    fn policy_validation() {
        assert!(policy().validate().is_ok());
        assert!(StratospherePolicy::with_workspace(["/"])
            .validate()
            .is_err());
        assert!(StratospherePolicy::with_workspace(["w"])
            .validate()
            .is_err());
        assert!(StratospherePolicy::with_workspace(["/w/../x"])
            .validate()
            .is_err());
    }
}
