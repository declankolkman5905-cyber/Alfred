//! Adversarial security tests for Stratosphere, Keystone, Aegis and Sentinel.
//!
//! Each test that denies also asserts the tool never ran. Passing tests show
//! the implementation behaves as specified for these inputs; they do not
//! prove the security properties in general.

use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Barrier, Mutex};
use std::thread;

use ultron_kernel::aegis::{seal, Aegis, AuthorizationRequest, Decision, DenyReason, SessionKey};
use ultron_kernel::clock::{ManualClock, MonotonicClock};
use ultron_kernel::cortex::{
    Concern, Cortex, CortexError, Evidence, EvidenceLedger, OwnerResponse, SourceKind,
};
use ultron_kernel::keystone::{
    KeyRegistry, Keystone, KeystoneConfig, MandatoryPolicy, OwnerSigningKey, TokenError,
    TokenRequest,
};
use ultron_kernel::rosetta::{Action, Proposal, Resource, WriteMode};
use ultron_kernel::sentinel::{
    ExecutionError, FileDeleteTool, FileReadTool, FileWriteTool, PdpTransport, RegistrationError,
    Sentinel, Tool, ToolError, ToolInvocation, TransportError,
};
use ultron_kernel::stratosphere::{StratospherePolicy, Tier};

const NOW: u64 = 1_800_000_000;
const TIMEOUT: u64 = 1_000_000_000;

struct Counting(Arc<AtomicUsize>);

impl Tool for Counting {
    fn invoke(&self, _call: &ToolInvocation<'_>) -> Result<Vec<u8>, ToolError> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(b"ran".to_vec())
    }
}

struct Fx {
    owner: OwnerSigningKey,
    keystone: Arc<Keystone>,
    aegis: Arc<Aegis>,
    sentinel: Sentinel,
    clock: ManualClock,
    calls: Arc<AtomicUsize>,
}

fn keystone(owner: &OwnerSigningKey, clock: &ManualClock) -> Arc<Keystone> {
    let mut reg = KeyRegistry::new();
    reg.trust(&owner.public_key()).unwrap();
    Arc::new(Keystone::new(
        reg,
        KeystoneConfig::default(),
        Arc::new(clock.clone()),
    ))
}

fn fixture_with(policy: StratospherePolicy, mandatory: MandatoryPolicy) -> Fx {
    let owner = OwnerSigningKey::generate().unwrap();
    let clock = ManualClock::new(NOW, 0);
    let keystone = keystone(&owner, &clock);
    let aegis = Arc::new(Aegis::new(policy, mandatory, Arc::clone(&keystone)).unwrap());
    let sentinel =
        Sentinel::with_local_aegis(Arc::clone(&aegis), Arc::new(clock.clone()), TIMEOUT).unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    for name in [
        "files.read",
        "files.write",
        "files.delete",
        "net.fetch",
        "proc.run",
    ] {
        sentinel
            .register_tool(name, Arc::new(Counting(Arc::clone(&calls))))
            .unwrap();
    }
    Fx {
        owner,
        keystone,
        aegis,
        sentinel,
        clock,
        calls,
    }
}

fn fixture() -> Fx {
    fixture_with(
        StratospherePolicy::with_workspace(["/w"]),
        MandatoryPolicy {
            forbidden_prefixes: vec!["/w/ultron-keys".into()],
            allow_process_execution: true,
        },
    )
}

fn read(p: &str) -> Action {
    Action::FileRead { path: p.into() }
}

impl Fx {
    fn token_window(
        &self,
        subject: &str,
        tool: &str,
        action: &Action,
        ceiling: Tier,
        nbf: u64,
        exp: u64,
    ) -> Vec<u8> {
        self.owner
            .issue(&TokenRequest::for_action(
                subject, tool, action, ceiling, nbf, exp,
            ))
            .unwrap()
            .to_bytes()
    }

    fn token(&self, subject: &str, tool: &str, action: &Action, ceiling: Tier) -> Vec<u8> {
        self.token_window(subject, tool, action, ceiling, NOW - 10, NOW + 300)
    }

    fn run(
        &self,
        subject: &str,
        tool: &str,
        action: Action,
        token: Vec<u8>,
    ) -> Result<Vec<u8>, ExecutionError> {
        let req = AuthorizationRequest::new(subject, tool, action, token).unwrap();
        self.sentinel.execute(&req, b"")
    }

    #[track_caller]
    fn expect_denied(&self, r: Result<Vec<u8>, ExecutionError>, expected: DenyReason) {
        match r {
            Err(ExecutionError::Denied(got)) => assert_eq!(got, expected),
            other => panic!("expected denial {expected:?}, got {other:?}"),
        }
        assert_eq!(
            self.calls.load(Ordering::SeqCst),
            0,
            "tool must not run after a denial"
        );
    }
}

#[test]
fn positive_control_valid_token_runs_tool_once() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    assert_eq!(fx.run("jarvis", "files.read", a, t).unwrap(), b"ran");
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
}

#[test]
fn path_traversal_is_denied_even_with_an_exact_token() {
    let fx = fixture();
    for p in ["/w/../etc/passwd", "/w/./../../etc/shadow", "/w/a/.."] {
        let a = read(p);
        // The owner could even sign a token for the literal path.
        let t = fx.token("jarvis", "files.read", &a, Tier::T3);
        fx.expect_denied(
            fx.run("jarvis", "files.read", a, t),
            DenyReason::Unclassifiable,
        );
    }
}

#[test]
fn ambiguous_paths_are_denied() {
    let fx = fixture();
    for p in [
        "/w//notes",
        "/w/notes/",
        "/w\\notes",
        "/w\u{2215}notes",
        "/w/\u{FF0E}\u{FF0E}/etc",
        "/w/no\u{200B}tes",
        "/w/\u{202E}txt.exe",
        "/w/cafe\u{301}",
    ] {
        let a = read(p);
        let t = fx.token("jarvis", "files.read", &a, Tier::T3);
        fx.expect_denied(
            fx.run("jarvis", "files.read", a, t),
            DenyReason::Unclassifiable,
        );
    }
}

#[test]
fn invalid_network_destinations_are_denied() {
    let fx = fixture();
    for (host, port) in [
        ("Bad.Host", 443u16),
        ("127.1", 80),
        ("a..b", 443),
        ("a.io", 0),
        ("::1", 443),
    ] {
        let a = Action::NetworkConnect {
            host: host.into(),
            port,
        };
        // Tokens cannot even be issued for an invalid resource.
        let issued = fx.owner.issue(&TokenRequest::for_action(
            "jarvis",
            "net.fetch",
            &a,
            Tier::T3,
            NOW - 10,
            NOW + 300,
        ));
        assert!(issued.is_err(), "{host}:{port}");
        fx.expect_denied(
            fx.run("jarvis", "net.fetch", a, vec![]),
            DenyReason::MalformedRequest,
        );
    }
}

#[test]
fn internal_network_destinations_exceed_a_t2_ceiling() {
    let fx = fixture();
    let a = Action::NetworkConnect {
        host: "169.254.169.254".into(),
        port: 80,
    };
    let t = fx.token("jarvis", "net.fetch", &a, Tier::T2);
    fx.expect_denied(
        fx.run("jarvis", "net.fetch", a, t),
        DenyReason::CeilingExceeded,
    );
}

#[test]
fn invalid_signatures_are_denied() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let mut t = fx.token("jarvis", "files.read", &a, Tier::T0);
    let last = t.len() - 1;
    t[last] ^= 0x01;
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), t),
        DenyReason::Token(TokenError::InvalidSignature),
    );

    // Tampering with a signed claim (raise the ceiling byte) breaks the signature.
    let mut t2 = fx.token("jarvis", "files.read", &a, Tier::T0);
    let ceiling_offset = 1 + 16 + 32 + 8 + "jarvis".len() + 8 + "files.read".len() + 1 + 32;
    assert_eq!(t2[ceiling_offset], 0);
    t2[ceiling_offset] = 3;
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), t2),
        DenyReason::Token(TokenError::InvalidSignature),
    );

    // A well-formed token from a key Keystone does not trust.
    let stranger = OwnerSigningKey::generate().unwrap();
    let t3 = stranger
        .issue(&TokenRequest::for_action(
            "jarvis",
            "files.read",
            &a,
            Tier::T0,
            NOW - 10,
            NOW + 300,
        ))
        .unwrap()
        .to_bytes();
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, t3),
        DenyReason::Token(TokenError::UnknownKey),
    );
}

#[test]
fn expired_and_future_tokens_are_denied() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let expired = fx.token_window("jarvis", "files.read", &a, Tier::T0, NOW - 100, NOW);
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), expired),
        DenyReason::Token(TokenError::Expired),
    );
    let future = fx.token_window("jarvis", "files.read", &a, Tier::T0, NOW + 60, NOW + 120);
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), future),
        DenyReason::Token(TokenError::NotYetValid),
    );
    let too_long = fx.token_window("jarvis", "files.read", &a, Tier::T0, NOW - 10, NOW + 10_000);
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, too_long),
        DenyReason::Token(TokenError::LifetimeTooLong),
    );
}

#[test]
fn revoked_tokens_and_keys_are_denied() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let token = fx
        .owner
        .issue(&TokenRequest::for_action(
            "jarvis",
            "files.read",
            &a,
            Tier::T0,
            NOW - 10,
            NOW + 300,
        ))
        .unwrap();
    fx.keystone
        .revoke_token(token.claims().token_id, token.claims().expires_at)
        .unwrap();
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), token.to_bytes()),
        DenyReason::Token(TokenError::Revoked),
    );
    let t2 = fx.token("jarvis", "files.read", &a, Tier::T0);
    fx.keystone.with_registry(|r| r.revoke(&fx.owner.key_id()));
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, t2),
        DenyReason::Token(TokenError::KeyRevoked),
    );
}

#[test]
fn replayed_tokens_are_denied() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    fx.run("jarvis", "files.read", a.clone(), t.clone())
        .unwrap();
    let r = fx.run("jarvis", "files.read", a, t);
    assert_eq!(
        r,
        Err(ExecutionError::Denied(DenyReason::Token(
            TokenError::AlreadyUsed
        )))
    );
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
}

#[test]
fn clock_regression_does_not_revive_expired_tokens() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    let t = fx.token_window("jarvis", "files.read", &a, Tier::T0, NOW - 10, NOW + 5);
    fx.clock.set_wall(NOW + 5);
    fx.keystone.prune_expired();
    fx.clock.set_wall(NOW);
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, t),
        DenyReason::Token(TokenError::Expired),
    );
}

#[test]
fn scope_mismatches_are_denied() {
    let fx = fixture();
    let t = fx.token("jarvis", "files.read", &read("/w/a"), Tier::T0);
    fx.expect_denied(
        fx.run("jarvis", "files.read", read("/w/b"), t),
        DenyReason::ResourceMismatch,
    );

    let t = fx.token("jarvis", "files.read", &read("/w/a"), Tier::T3);
    let write = Action::FileWrite {
        path: "/w/a".into(),
        mode: WriteMode::CreateNew,
    };
    fx.expect_denied(
        fx.run("jarvis", "files.read", write, t),
        DenyReason::OperationMismatch,
    );
}

#[test]
fn tool_impersonation_is_denied() {
    let fx = fixture();
    let a = read("/w/a");
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    fx.expect_denied(
        fx.run("jarvis", "files.delete", a.clone(), t),
        DenyReason::ToolMismatch,
    );
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    fx.expect_denied(
        fx.run("jarvis", "messages.send", a, t),
        DenyReason::UnknownTool,
    );
    // A second tool cannot take over a registered name.
    let r = fx.sentinel.register_tool(
        "files.read",
        Arc::new(Counting(Arc::new(AtomicUsize::new(0)))),
    );
    assert_eq!(r, Err(RegistrationError::AlreadyRegistered));
    assert_eq!(
        fx.sentinel.register_tool(
            "Files.Read",
            Arc::new(Counting(Arc::new(AtomicUsize::new(0))))
        ),
        Err(RegistrationError::InvalidName)
    );
}

#[test]
fn subject_impersonation_is_denied() {
    let fx = fixture();
    let a = read("/w/a");
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    fx.expect_denied(
        fx.run("intruder", "files.read", a, t),
        DenyReason::SubjectMismatch,
    );
}

#[test]
fn consequence_escalation_is_denied() {
    let fx = fixture();
    let create = Action::FileWrite {
        path: "/w/report.txt".into(),
        mode: WriteMode::CreateNew,
    };
    let overwrite = Action::FileWrite {
        path: "/w/report.txt".into(),
        mode: WriteMode::Overwrite,
    };
    // Same operation and resource, but overwrite is T2 while the token stops at T1.
    let t = fx.token("jarvis", "files.write", &create, Tier::T1);
    fx.expect_denied(
        fx.run("jarvis", "files.write", overwrite, t),
        DenyReason::CeilingExceeded,
    );
    let t = fx.token("jarvis", "files.read", &read("/w/.env"), Tier::T2);
    fx.expect_denied(
        fx.run("jarvis", "files.read", read("/w/.env"), t),
        DenyReason::CeilingExceeded,
    );
}

#[test]
fn t0_reads_still_need_a_valid_token() {
    let fx = fixture();
    let a = read("/w/notes.txt");
    assert_eq!(fx.aegis.policy().classify(&a).tier(), Some(Tier::T0));
    fx.expect_denied(
        fx.run("jarvis", "files.read", a.clone(), vec![]),
        DenyReason::Token(TokenError::Malformed),
    );
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, b"let me in".to_vec()),
        DenyReason::Token(TokenError::Malformed),
    );
}

#[test]
fn mandatory_restrictions_override_valid_tokens() {
    let fx = fixture();
    let a = read("/w/ultron-keys/owner.key");
    let t = fx.token("jarvis", "files.read", &a, Tier::T3);
    fx.expect_denied(
        fx.run("jarvis", "files.read", a, t),
        DenyReason::MandatoryRestriction,
    );

    let iphone = fixture_with(
        StratospherePolicy::with_workspace(["/w"]),
        MandatoryPolicy::default(),
    );
    let x = Action::ProcessExecute {
        executable: "/bin/ls".into(),
        args: vec![],
    };
    let t = iphone.token("jarvis", "proc.run", &x, Tier::T3);
    iphone.expect_denied(
        iphone.run("jarvis", "proc.run", x, t),
        DenyReason::MandatoryRestriction,
    );
}

struct FixedTransport(Option<Vec<u8>>);
impl PdpTransport for FixedTransport {
    fn exchange(
        &self,
        _r: &AuthorizationRequest,
        _d: u64,
    ) -> Result<Option<Vec<u8>>, TransportError> {
        Ok(self.0.clone())
    }
}

struct FailingTransport;
impl PdpTransport for FailingTransport {
    fn exchange(
        &self,
        _r: &AuthorizationRequest,
        _d: u64,
    ) -> Result<Option<Vec<u8>>, TransportError> {
        Err(TransportError("link down".into()))
    }
}

/// Plays a PDP host that holds the session key: decides with Aegis, seals,
/// and can misbehave on purpose.
struct ScriptedPdp {
    aegis: Arc<Aegis>,
    key: Arc<SessionKey>,
    clock: ManualClock,
    delay_nanos: u64,
    replay: Mutex<Option<Vec<u8>>>,
    replay_mode: bool,
}

impl PdpTransport for ScriptedPdp {
    fn exchange(
        &self,
        r: &AuthorizationRequest,
        _d: u64,
    ) -> Result<Option<Vec<u8>>, TransportError> {
        let sealed = seal(&self.aegis.decide(r), &r.digest().unwrap(), &self.key);
        self.clock.advance_mono(self.delay_nanos);
        if self.replay_mode {
            let mut cache = self.replay.lock().unwrap();
            if let Some(old) = cache.as_ref() {
                return Ok(Some(old.clone()));
            }
            *cache = Some(sealed.clone());
        }
        Ok(Some(sealed))
    }
}

fn sentinel_with(fx: &Fx, transport: Arc<dyn PdpTransport>, key: Arc<SessionKey>) -> Sentinel {
    let s = Sentinel::new(transport, key, Arc::new(fx.clock.clone()), TIMEOUT);
    s.register_tool("files.read", Arc::new(Counting(Arc::clone(&fx.calls))))
        .unwrap();
    s
}

fn run_on(s: &Sentinel, fx: &Fx, a: Action) -> Result<Vec<u8>, ExecutionError> {
    let t = fx.token("jarvis", "files.read", &a, Tier::T0);
    s.execute(
        &AuthorizationRequest::new("jarvis", "files.read", a, t).unwrap(),
        b"",
    )
}

#[test]
fn missing_authorization_response_is_denial() {
    let fx = fixture();
    let s = sentinel_with(
        &fx,
        Arc::new(FixedTransport(None)),
        Arc::new(SessionKey::generate().unwrap()),
    );
    fx.expect_denied(run_on(&s, &fx, read("/w/a")), DenyReason::MissingResponse);
    let s = sentinel_with(
        &fx,
        Arc::new(FailingTransport),
        Arc::new(SessionKey::generate().unwrap()),
    );
    fx.expect_denied(run_on(&s, &fx, read("/w/a")), DenyReason::TransportFailure);
}

#[test]
fn malformed_and_forged_responses_are_denial() {
    let fx = fixture();
    let key = Arc::new(SessionKey::generate().unwrap());
    for junk in [
        vec![],
        vec![0u8; 3],
        vec![0xffu8; 149],
        b"{\"decision\":\"permit\"}".to_vec(),
    ] {
        let s = sentinel_with(&fx, Arc::new(FixedTransport(Some(junk))), Arc::clone(&key));
        let r = run_on(&s, &fx, read("/w/a"));
        assert!(
            matches!(
                r,
                Err(ExecutionError::Denied(
                    DenyReason::MalformedResponse | DenyReason::ForgedResponse
                ))
            ),
            "{r:?}"
        );
    }
    // A "permit" sealed with a key the Sentinel does not share (what any
    // process outside the kernel, such as Python, could produce at best).
    let attacker_key = Arc::new(SessionKey::generate().unwrap());
    let forger = ScriptedPdp {
        aegis: Arc::clone(&fx.aegis),
        key: attacker_key,
        clock: fx.clock.clone(),
        delay_nanos: 0,
        replay: Mutex::new(None),
        replay_mode: false,
    };
    let s = sentinel_with(&fx, Arc::new(forger), key);
    fx.expect_denied(run_on(&s, &fx, read("/w/a")), DenyReason::ForgedResponse);
}

#[test]
fn late_responses_are_denial() {
    let fx = fixture();
    let key = Arc::new(SessionKey::generate().unwrap());
    let slow = ScriptedPdp {
        aegis: Arc::clone(&fx.aegis),
        key: Arc::clone(&key),
        clock: fx.clock.clone(),
        delay_nanos: TIMEOUT + 1,
        replay: Mutex::new(None),
        replay_mode: false,
    };
    let s = sentinel_with(&fx, Arc::new(slow), key);
    let before = fx.clock.now_nanos();
    fx.expect_denied(run_on(&s, &fx, read("/w/a")), DenyReason::Timeout);
    assert!(fx.clock.now_nanos() > before + TIMEOUT);
}

#[test]
fn replayed_permits_are_denial() {
    let fx = fixture();
    let key = Arc::new(SessionKey::generate().unwrap());
    let replayer = ScriptedPdp {
        aegis: Arc::clone(&fx.aegis),
        key: Arc::clone(&key),
        clock: fx.clock.clone(),
        delay_nanos: 0,
        replay: Mutex::new(None),
        replay_mode: true,
    };
    let s = sentinel_with(&fx, Arc::new(replayer), key);
    run_on(&s, &fx, read("/w/a")).unwrap();
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
    // The cached permit for the first request is replayed for a second one.
    let r = run_on(&s, &fx, read("/w/a"));
    assert_eq!(
        r,
        Err(ExecutionError::Denied(DenyReason::MismatchedResponse))
    );
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
}

#[test]
fn concurrent_requests_consume_a_token_once() {
    let fx = fixture();
    let a = read("/w/a");
    let token = fx.token("jarvis", "files.read", &a, Tier::T0);
    let aegis = Arc::clone(&fx.aegis);
    let n = 32;
    let barrier = Arc::new(Barrier::new(n));
    let handles: Vec<_> = (0..n)
        .map(|_| {
            let (aegis, barrier, a, token) = (
                Arc::clone(&aegis),
                Arc::clone(&barrier),
                a.clone(),
                token.clone(),
            );
            thread::spawn(move || {
                let req = AuthorizationRequest::new("jarvis", "files.read", a, token).unwrap();
                barrier.wait();
                aegis.decide(&req)
            })
        })
        .collect();
    let decisions: Vec<Decision> = handles.into_iter().map(|h| h.join().unwrap()).collect();
    let permits = decisions
        .iter()
        .filter(|d| matches!(d, Decision::Permit(_)))
        .count();
    let replays = decisions
        .iter()
        .filter(|d| {
            matches!(
                d,
                Decision::Deny {
                    reason: DenyReason::Token(TokenError::AlreadyUsed),
                    ..
                }
            )
        })
        .count();
    assert_eq!((permits, replays), (1, n - 1));
}

#[test]
fn concurrent_executions_run_the_tool_once() {
    let fx = Arc::new(fixture());
    let a = read("/w/a");
    let token = fx.token("jarvis", "files.read", &a, Tier::T0);
    let n = 16;
    let barrier = Arc::new(Barrier::new(n));
    let handles: Vec<_> = (0..n)
        .map(|_| {
            let (fx, barrier, a, token) = (
                Arc::clone(&fx),
                Arc::clone(&barrier),
                a.clone(),
                token.clone(),
            );
            thread::spawn(move || {
                barrier.wait();
                fx.run("jarvis", "files.read", a, token).is_ok()
            })
        })
        .collect();
    let ok = handles
        .into_iter()
        .map(|h| h.join().unwrap())
        .filter(|x| *x)
        .count();
    assert_eq!(ok, 1);
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
}

/// Real filesystem: a workspace with a directory symlink and a file symlink
/// pointing outside it. Classification is lexical (both look like workspace
/// paths, T0), so Aegis permits; Sentinel's file boundary must refuse.
#[test]
fn symlink_attacks_are_refused_at_the_execution_boundary() {
    let dir = tempfile::tempdir().unwrap();
    // Canonicalize: on macOS the temp dir lives under the /var -> /private/var symlink.
    let root = std::fs::canonicalize(dir.path()).unwrap();
    let ws = root.join("ws");
    let outside = root.join("outside");
    std::fs::create_dir(&ws).unwrap();
    std::fs::create_dir(&outside).unwrap();
    std::fs::write(outside.join("secret.txt"), b"TOP SECRET").unwrap();
    std::fs::write(ws.join("ok.txt"), b"hello").unwrap();
    std::os::unix::fs::symlink(&outside, ws.join("link")).unwrap();
    std::os::unix::fs::symlink(outside.join("secret.txt"), ws.join("evil.txt")).unwrap();

    let ws_str = ws.to_str().unwrap().to_owned();
    let owner = OwnerSigningKey::generate().unwrap();
    let clock = ManualClock::new(NOW, 0);
    let ks = keystone(&owner, &clock);
    let aegis = Arc::new(
        Aegis::new(
            StratospherePolicy::with_workspace([ws_str.clone()]),
            MandatoryPolicy::default(),
            ks,
        )
        .unwrap(),
    );
    let sentinel = Sentinel::with_local_aegis(aegis, Arc::new(clock), TIMEOUT).unwrap();
    sentinel
        .register_tool("files.read", Arc::new(FileReadTool { max_bytes: 1 << 20 }))
        .unwrap();
    sentinel
        .register_tool("files.write", Arc::new(FileWriteTool))
        .unwrap();
    sentinel
        .register_tool("files.delete", Arc::new(FileDeleteTool))
        .unwrap();

    let run = |tool: &str, a: Action, ceiling: Tier| {
        let t = owner
            .issue(&TokenRequest::for_action(
                "jarvis",
                tool,
                &a,
                ceiling,
                NOW - 10,
                NOW + 300,
            ))
            .unwrap()
            .to_bytes();
        sentinel.execute(
            &AuthorizationRequest::new("jarvis", tool, a, t).unwrap(),
            b"pwned",
        )
    };
    let p = |rel: &str| format!("{ws_str}/{rel}");

    assert_eq!(
        run("files.read", read(&p("ok.txt")), Tier::T0).unwrap(),
        b"hello"
    );
    for rel in ["link/secret.txt", "evil.txt"] {
        match run("files.read", read(&p(rel)), Tier::T0) {
            Err(ExecutionError::ToolFailed(ToolError(msg))) => {
                assert!(msg.contains("symlink"), "{rel}: {msg}")
            }
            other => panic!("{rel}: expected symlink refusal, got {other:?}"),
        }
    }
    let w = Action::FileWrite {
        path: p("link/secret.txt"),
        mode: WriteMode::Overwrite,
    };
    assert!(matches!(
        run("files.write", w, Tier::T2),
        Err(ExecutionError::ToolFailed(_))
    ));
    let d = Action::FileDelete {
        path: p("evil.txt"),
    };
    assert!(matches!(
        run("files.delete", d, Tier::T2),
        Err(ExecutionError::ToolFailed(_))
    ));
    assert_eq!(
        std::fs::read(outside.join("secret.txt")).unwrap(),
        b"TOP SECRET"
    );
    assert!(
        ws.join("evil.txt").symlink_metadata().is_ok(),
        "symlink itself untouched"
    );

    // Time-of-check/time-of-use: the directory is swapped for a symlink after
    // the token was issued for a path that was a real directory then.
    std::fs::create_dir(ws.join("data")).unwrap();
    std::fs::write(ws.join("data/file.txt"), b"data").unwrap();
    let a = read(&p("data/file.txt"));
    let t = owner
        .issue(&TokenRequest::for_action(
            "jarvis",
            "files.read",
            &a,
            Tier::T0,
            NOW - 10,
            NOW + 300,
        ))
        .unwrap()
        .to_bytes();
    std::fs::rename(ws.join("data"), root.join("moved")).unwrap();
    std::os::unix::fs::symlink(&outside, ws.join("data")).unwrap();
    std::fs::write(outside.join("file.txt"), b"attacker-controlled").unwrap();
    let r = sentinel.execute(
        &AuthorizationRequest::new("jarvis", "files.read", a, t).unwrap(),
        b"",
    );
    assert!(
        matches!(&r, Err(ExecutionError::ToolFailed(ToolError(m))) if m.contains("symlink")),
        "{r:?}"
    );
    assert!(Path::new(&p("ok.txt")).exists());
}

#[test]
fn reconsideration_protocol_never_overrides_sentinel() {
    let fx = fixture();
    let policy = fx.aegis.policy().clone();
    let sentinel = Arc::new(fx_sentinel(&fx));
    let cortex = Cortex::new(policy, Arc::clone(&sentinel));
    let action = Action::FileDelete {
        path: "/w/ultron-keys/owner.key".into(),
    };
    let proposal = Proposal {
        proposal_id: "p-1".into(),
        subject: "jarvis".into(),
        tool: "files.delete".into(),
        action: action.clone(),
    };
    let mut ledger = EvidenceLedger::new();
    let cls = ledger.record_classification(&cortex.preview(&proposal));
    let mut d = cortex.deliberate(proposal);
    for i in 0..3 {
        d.challenge(
            &Concern {
                summary: "Deleting the owner key would lock you out.".into(),
                evidence: vec![Evidence::Inference {
                    statement: "This path holds the signing key.".into(),
                    based_on: vec![cls.clone()],
                }],
            },
            &ledger,
        )
        .unwrap();
        let out = d
            .respond(
                OwnerResponse::Proceed {
                    reason: format!("Do it anyway ({i})"),
                },
                &mut ledger,
            )
            .unwrap();
        if i < 2 {
            assert!(out.is_none());
        } else {
            let out = out.unwrap();
            assert!(out.closed_by_limit);
            assert_eq!(out.exchanges, 3);
            // A fourth challenge is refused: the debate is over.
            assert!(d
                .challenge(
                    &Concern {
                        summary: "again".into(),
                        evidence: vec![]
                    },
                    &ledger
                )
                .is_err());
            // The owner insists, even with a valid T3 token, but the path is
            // under a mandatory restriction: Sentinel still denies.
            let t = fx.token("jarvis", "files.delete", &action, Tier::T3);
            let r = cortex.carry_out(&d, &out, t, b"");
            assert_eq!(
                r,
                Err(CortexError::Execution(ExecutionError::Denied(
                    DenyReason::MandatoryRestriction
                )))
            );
            // And with no token at all.
            let r = cortex.carry_out(&d, &out, vec![], b"");
            assert!(matches!(
                r,
                Err(CortexError::Execution(ExecutionError::Denied(_)))
            ));
        }
    }
    assert_eq!(fx.calls.load(Ordering::SeqCst), 0);
    let _ = SourceKind::OwnerStatement;
}

#[test]
fn reconsideration_respects_the_owner_for_permitted_actions() {
    let fx = fixture();
    let sentinel = Arc::new(fx_sentinel(&fx));
    let cortex = Cortex::new(fx.aegis.policy().clone(), sentinel);
    let action = Action::FileWrite {
        path: "/w/draft.txt".into(),
        mode: WriteMode::Overwrite,
    };
    let mut d = cortex.deliberate(Proposal {
        proposal_id: "p-2".into(),
        subject: "jarvis".into(),
        tool: "files.write".into(),
        action: action.clone(),
    });
    let mut ledger = EvidenceLedger::new();
    let src = ledger.record(
        SourceKind::ToolOutput,
        "draft.txt: 2,400 words, modified today",
    );
    d.challenge(
        &Concern {
            summary: "Overwriting replaces today's draft.".into(),
            evidence: vec![Evidence::VerifiedFact {
                quote: "modified today".into(),
                source_id: src,
            }],
        },
        &ledger,
    )
    .unwrap();
    assert!(d
        .respond(
            OwnerResponse::Proceed {
                reason: "I have a copy.".into()
            },
            &mut ledger
        )
        .unwrap()
        .is_none());
    let outcome = d.accept().unwrap();
    let t = fx.token("jarvis", "files.write", &action, Tier::T2);
    assert_eq!(
        cortex.carry_out(&d, &outcome, t, b"new text").unwrap(),
        b"ran"
    );
    assert_eq!(fx.calls.load(Ordering::SeqCst), 1);
}

fn fx_sentinel(fx: &Fx) -> Sentinel {
    let s = Sentinel::with_local_aegis(Arc::clone(&fx.aegis), Arc::new(fx.clock.clone()), TIMEOUT)
        .unwrap();
    for name in ["files.read", "files.write", "files.delete"] {
        s.register_tool(name, Arc::new(Counting(Arc::clone(&fx.calls))))
            .unwrap();
    }
    s
}

#[test]
fn resource_hash_binds_the_exact_resource() {
    let a = Resource::File {
        path: "/w/a".into(),
    };
    let b = Resource::File {
        path: "/w/A".into(),
    };
    assert_ne!(a.canonical_hash().unwrap(), b.canonical_hash().unwrap());
}
