//! Sentinel — the Policy Enforcement Point.
//!
//! Sentinel is the only path from an agent's request to a tool. For every
//! call it:
//!
//! 1. refuses unknown tools;
//! 2. computes the request and action digests from its own copy of the
//!    request;
//! 3. asks the PDP through a [`PdpTransport`], with a deadline;
//! 4. treats a transport error, a missing response, a late response, a
//!    malformed response, a response whose MAC fails, or a response for any
//!    other request or action as a **denial**;
//! 5. runs the registered tool only for an authenticated [`Permit`].
//!
//! Tools are registered once under a unique name; re-registering a name is
//! refused so one tool cannot impersonate another.
//!
//! [`safe_fs`] provides the TOCTOU-resistant file operations the built-in
//! file tools use: every directory on the path is opened with `O_NOFOLLOW`
//! relative to its already-opened parent, so a symlink anywhere on the path
//! is refused and nothing can be swapped between the check and the use.

use crate::aegis::{
    open, seal, Aegis, AuthorizationRequest, Decision, DenyReason, Permit, SessionKey,
};
use crate::clock::MonotonicClock;
use crate::keystone::KeystoneError;
use crate::rosetta::{validate_identifier, Action};
use std::collections::HashMap;
use std::fmt;
use std::io::{Read, Write};
use std::sync::{Arc, RwLock};

/// Failure of the channel to the PDP.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransportError(pub String);

/// The channel between Sentinel and a Policy Decision Point.
pub trait PdpTransport: Send + Sync {
    /// Delivers `request` and returns the PDP's sealed response, or `None`
    /// if none arrived. Implementations that block must give up at
    /// `deadline_nanos` (on Sentinel's monotonic clock).
    fn exchange(
        &self,
        request: &AuthorizationRequest,
        deadline_nanos: u64,
    ) -> Result<Option<Vec<u8>>, TransportError>;
}

/// In-process transport to an [`Aegis`] instance. It still seals every
/// decision, so the same verification path runs as for a remote PDP.
pub struct LocalPdp {
    aegis: Arc<Aegis>,
    key: Arc<SessionKey>,
}

impl fmt::Debug for LocalPdp {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LocalPdp").finish_non_exhaustive()
    }
}

impl PdpTransport for LocalPdp {
    fn exchange(
        &self,
        request: &AuthorizationRequest,
        _deadline_nanos: u64,
    ) -> Result<Option<Vec<u8>>, TransportError> {
        let Ok(digest) = request.digest() else {
            // Sentinel never sends an undigestable request; answer nothing,
            // which Sentinel treats as a denial.
            return Ok(None);
        };
        let decision = self.aegis.decide(request);
        Ok(Some(seal(&decision, &digest, &self.key)))
    }
}

/// What a tool receives.
#[derive(Debug)]
pub struct ToolInvocation<'a> {
    /// The authenticated permit for this call.
    pub permit: &'a Permit,
    /// The exact permitted action.
    pub action: &'a Action,
    /// The agent the call is for.
    pub subject: &'a str,
    /// Tool input (for example, the bytes to write). Not part of the
    /// authorization identity.
    pub input: &'a [u8],
}

/// A tool failure after authorization succeeded.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToolError(pub String);

impl fmt::Display for ToolError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// A tool Sentinel can dispatch to.
pub trait Tool: Send + Sync {
    /// Performs the permitted action.
    fn invoke(&self, call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError>;
}

/// Why a call did not produce output.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ExecutionError {
    /// The call was denied; the tool did not run.
    Denied(DenyReason),
    /// The tool ran and failed.
    ToolFailed(ToolError),
}

impl fmt::Display for ExecutionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ExecutionError::Denied(r) => write!(f, "denied: {r}"),
            ExecutionError::ToolFailed(e) => write!(f, "tool failed: {e}"),
        }
    }
}

impl std::error::Error for ExecutionError {}

/// Why a tool could not be registered.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RegistrationError {
    /// The name is not a valid identifier.
    InvalidName,
    /// A tool with that name already exists.
    AlreadyRegistered,
}

/// The Policy Enforcement Point.
pub struct Sentinel {
    transport: Arc<dyn PdpTransport>,
    session_key: Arc<SessionKey>,
    tools: RwLock<HashMap<String, Arc<dyn Tool>>>,
    clock: Arc<dyn MonotonicClock>,
    timeout_nanos: u64,
}

impl fmt::Debug for Sentinel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let tools = self.tools.read().unwrap_or_else(|e| e.into_inner());
        let mut names: Vec<&String> = tools.keys().collect();
        names.sort();
        f.debug_struct("Sentinel")
            .field("tools", &names)
            .field("timeout_nanos", &self.timeout_nanos)
            .finish_non_exhaustive()
    }
}

impl Sentinel {
    /// Creates a Sentinel that talks to `transport`, authenticating decisions
    /// with `session_key`.
    pub fn new(
        transport: Arc<dyn PdpTransport>,
        session_key: Arc<SessionKey>,
        clock: Arc<dyn MonotonicClock>,
        timeout_nanos: u64,
    ) -> Self {
        Self {
            transport,
            session_key,
            tools: RwLock::new(HashMap::new()),
            clock,
            timeout_nanos,
        }
    }

    /// Creates a Sentinel wired to an in-process Aegis with a fresh session
    /// key that exists only inside this Sentinel and its transport.
    pub fn with_local_aegis(
        aegis: Arc<Aegis>,
        clock: Arc<dyn MonotonicClock>,
        timeout_nanos: u64,
    ) -> Result<Self, KeystoneError> {
        let key = Arc::new(SessionKey::generate()?);
        let transport = Arc::new(LocalPdp {
            aegis,
            key: Arc::clone(&key),
        });
        Ok(Self::new(transport, key, clock, timeout_nanos))
    }

    /// Registers a tool under a unique name.
    pub fn register_tool(&self, name: &str, tool: Arc<dyn Tool>) -> Result<(), RegistrationError> {
        validate_identifier(name).map_err(|_| RegistrationError::InvalidName)?;
        let mut tools = self.tools.write().unwrap_or_else(|e| e.into_inner());
        if tools.contains_key(name) {
            return Err(RegistrationError::AlreadyRegistered);
        }
        tools.insert(name.to_owned(), tool);
        Ok(())
    }

    /// True if a tool is registered under `name`.
    pub fn has_tool(&self, name: &str) -> bool {
        self.tools
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .contains_key(name)
    }

    /// Authorizes and, only on an authenticated permit, runs the tool.
    pub fn execute(
        &self,
        request: &AuthorizationRequest,
        input: &[u8],
    ) -> Result<Vec<u8>, ExecutionError> {
        let deny = |r| Err(ExecutionError::Denied(r));
        let tool = {
            let tools = self.tools.read().unwrap_or_else(|e| e.into_inner());
            match tools.get(&request.tool) {
                Some(t) => Arc::clone(t),
                None => return deny(DenyReason::UnknownTool),
            }
        };
        let Ok(request_digest) = request.digest() else {
            return deny(DenyReason::MalformedRequest);
        };
        let Ok(action_digest) = request.action.digest() else {
            return deny(DenyReason::MalformedRequest);
        };
        let deadline = self.clock.now_nanos().saturating_add(self.timeout_nanos);
        let response = match self.transport.exchange(request, deadline) {
            Err(_) => return deny(DenyReason::TransportFailure),
            Ok(None) => return deny(DenyReason::MissingResponse),
            Ok(Some(bytes)) => bytes,
        };
        if self.clock.now_nanos() > deadline {
            return deny(DenyReason::Timeout);
        }
        let decision = match open(
            &response,
            &request.request_id,
            &request_digest,
            &action_digest,
            &self.session_key,
        ) {
            Ok(d) => d,
            Err(e) => return deny(e.into()),
        };
        match decision {
            Decision::Deny { reason, .. } => deny(reason),
            Decision::Permit(permit) => {
                let call = ToolInvocation {
                    permit: &permit,
                    action: &request.action,
                    subject: &request.subject,
                    input,
                };
                tool.invoke(&call).map_err(ExecutionError::ToolFailed)
            }
        }
    }
}

/// TOCTOU-resistant filesystem operations for the execution boundary.
pub mod safe_fs {
    use crate::rosetta::{validate_absolute_path, WriteMode};
    use crate::stratosphere::path_ambiguity;
    use rustix::fs::{fstat, openat, statat, unlinkat, AtFlags, FileType, Mode, OFlags, CWD};
    use rustix::io::Errno;
    use std::fmt;
    use std::fs::File;
    use std::os::fd::OwnedFd;

    /// Why a safe filesystem operation was refused or failed.
    #[derive(Debug)]
    pub enum SafeFsError {
        /// The path is not a clean absolute path.
        InvalidPath,
        /// A component of the path is a symlink.
        SymlinkInPath,
        /// The target is not a regular file.
        NotRegularFile,
        /// Any other operating-system error.
        Io(std::io::Error),
    }

    impl fmt::Display for SafeFsError {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                SafeFsError::InvalidPath => f.write_str("invalid or ambiguous path"),
                SafeFsError::SymlinkInPath => f.write_str("symlink in path refused"),
                SafeFsError::NotRegularFile => f.write_str("not a regular file"),
                SafeFsError::Io(e) => write!(f, "{e}"),
            }
        }
    }

    impl std::error::Error for SafeFsError {}

    fn io(e: Errno) -> SafeFsError {
        SafeFsError::Io(std::io::Error::from_raw_os_error(e.raw_os_error()))
    }

    fn is_symlink(dir: &OwnedFd, name: &str) -> bool {
        statat(dir, name, AtFlags::SYMLINK_NOFOLLOW)
            .map(|st| FileType::from_raw_mode(st.st_mode as _) == FileType::Symlink)
            .unwrap_or(false)
    }

    /// Maps an `openat` failure, reporting symlinks explicitly. `O_NOFOLLOW`
    /// yields `ELOOP` for a symlink on macOS and Linux; some systems report
    /// `ENOTDIR` when combined with `O_DIRECTORY`, so check directly.
    fn open_error(dir: &OwnedFd, name: &str, e: Errno) -> SafeFsError {
        if e == Errno::LOOP || ((e == Errno::NOTDIR || e == Errno::MLINK) && is_symlink(dir, name))
        {
            SafeFsError::SymlinkInPath
        } else {
            io(e)
        }
    }

    /// Opens every directory of `path` without following symlinks and
    /// returns the parent directory descriptor and the final name.
    fn open_parent(path: &str) -> Result<(OwnedFd, &str), SafeFsError> {
        if validate_absolute_path(path).is_err() || path_ambiguity(path).is_some() {
            return Err(SafeFsError::InvalidPath);
        }
        let mut segments: Vec<&str> = path.split('/').skip(1).collect();
        let name = segments.pop().ok_or(SafeFsError::InvalidPath)?;
        let dir_flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
        let mut dir = openat(
            CWD,
            "/",
            OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .map_err(io)?;
        for seg in segments {
            let next = openat(&dir, seg, dir_flags, Mode::empty())
                .map_err(|e| open_error(&dir, seg, e))?;
            dir = next;
        }
        Ok((dir, name))
    }

    fn require_regular(fd: &OwnedFd) -> Result<(), SafeFsError> {
        let st = fstat(fd).map_err(io)?;
        if FileType::from_raw_mode(st.st_mode as _) != FileType::RegularFile {
            return Err(SafeFsError::NotRegularFile);
        }
        Ok(())
    }

    /// Opens a regular file for reading. `O_NONBLOCK` prevents a FIFO from
    /// hanging the kernel; non-regular files are then refused.
    pub fn open_read(path: &str) -> Result<File, SafeFsError> {
        let (dir, name) = open_parent(path)?;
        let flags = OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK;
        let fd = openat(&dir, name, flags, Mode::empty()).map_err(|e| open_error(&dir, name, e))?;
        require_regular(&fd)?;
        Ok(File::from(fd))
    }

    /// Opens a file for writing. `CreateNew` fails if the file exists;
    /// `Overwrite` and `Append` require an existing regular file. New files
    /// get mode 0600.
    pub fn open_write(path: &str, mode: WriteMode) -> Result<File, SafeFsError> {
        let (dir, name) = open_parent(path)?;
        let base = OFlags::WRONLY | OFlags::NOFOLLOW | OFlags::CLOEXEC | OFlags::NONBLOCK;
        let flags = match mode {
            WriteMode::CreateNew => base | OFlags::CREATE | OFlags::EXCL,
            WriteMode::Overwrite => base,
            WriteMode::Append => base | OFlags::APPEND,
        };
        let fd = openat(&dir, name, flags, Mode::RUSR | Mode::WUSR)
            .map_err(|e| open_error(&dir, name, e))?;
        require_regular(&fd)?;
        if mode == WriteMode::Overwrite {
            // Truncate only after confirming a regular file, so a device or
            // FIFO is never truncated.
            rustix::fs::ftruncate(&fd, 0).map_err(io)?;
        }
        Ok(File::from(fd))
    }

    /// Deletes a regular file. Symlinks and directories are refused.
    pub fn delete_file(path: &str) -> Result<(), SafeFsError> {
        let (dir, name) = open_parent(path)?;
        let st = statat(&dir, name, AtFlags::SYMLINK_NOFOLLOW).map_err(io)?;
        match FileType::from_raw_mode(st.st_mode as _) {
            FileType::RegularFile => {}
            FileType::Symlink => return Err(SafeFsError::SymlinkInPath),
            _ => return Err(SafeFsError::NotRegularFile),
        }
        // If the entry is swapped between statat and unlinkat, unlinkat
        // removes the directory entry itself and never follows a link, and
        // it refuses directories without AT_REMOVEDIR.
        unlinkat(&dir, name, AtFlags::empty()).map_err(io)
    }
}

/// Built-in tool: read a file (up to `max_bytes`).
#[derive(Debug, Clone)]
pub struct FileReadTool {
    /// Largest file the tool returns.
    pub max_bytes: u64,
}

impl Tool for FileReadTool {
    fn invoke(&self, call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError> {
        let Action::FileRead { path } = call.action else {
            return Err(ToolError(
                "file read tool received a non-read action".into(),
            ));
        };
        let file = safe_fs::open_read(path).map_err(|e| ToolError(e.to_string()))?;
        let mut out = Vec::new();
        file.take(self.max_bytes.saturating_add(1))
            .read_to_end(&mut out)
            .map_err(|e| ToolError(e.to_string()))?;
        if out.len() as u64 > self.max_bytes {
            return Err(ToolError("file exceeds the size limit".into()));
        }
        Ok(out)
    }
}

/// Built-in tool: write a file with the invocation input as content.
#[derive(Debug, Clone, Default)]
pub struct FileWriteTool;

impl Tool for FileWriteTool {
    fn invoke(&self, call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError> {
        let Action::FileWrite { path, mode } = call.action else {
            return Err(ToolError(
                "file write tool received a non-write action".into(),
            ));
        };
        let mut file = safe_fs::open_write(path, *mode).map_err(|e| ToolError(e.to_string()))?;
        file.write_all(call.input)
            .map_err(|e| ToolError(e.to_string()))?;
        file.sync_all().map_err(|e| ToolError(e.to_string()))?;
        Ok(Vec::new())
    }
}

/// Built-in tool: delete a file.
#[derive(Debug, Clone, Default)]
pub struct FileDeleteTool;

impl Tool for FileDeleteTool {
    fn invoke(&self, call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError> {
        let Action::FileDelete { path } = call.action else {
            return Err(ToolError(
                "file delete tool received a non-delete action".into(),
            ));
        };
        safe_fs::delete_file(path).map_err(|e| ToolError(e.to_string()))?;
        Ok(Vec::new())
    }
}
