//! Injectable clocks.
//!
//! Security decisions depend on two different notions of time:
//!
//! * [`WallClock`] — Unix seconds, used for capability `not_before` /
//!   `expires_at` windows, which are signed by the owner in wall-clock time.
//! * [`MonotonicClock`] — nanoseconds since an arbitrary origin, used for
//!   timeouts and the Throttle's rolling spend window.
//!
//! Both are traits so tests can drive time deterministically with
//! [`ManualClock`] instead of sleeping.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

/// Wall-clock time in whole Unix seconds.
pub trait WallClock: Send + Sync {
    /// Current Unix time in seconds. Returns `None` if the system clock is
    /// before the Unix epoch, which callers must treat as a failure.
    fn unix_seconds(&self) -> Option<u64>;
}

/// Monotonic time in nanoseconds since an arbitrary, fixed origin.
pub trait MonotonicClock: Send + Sync {
    /// Nanoseconds since this clock's origin.
    fn now_nanos(&self) -> u64;
}

/// The operating system's clocks.
#[derive(Debug, Clone)]
pub struct SystemClock {
    origin: Instant,
}

impl SystemClock {
    /// Creates a system clock whose monotonic origin is "now".
    pub fn new() -> Self {
        Self {
            origin: Instant::now(),
        }
    }
}

impl Default for SystemClock {
    fn default() -> Self {
        Self::new()
    }
}

impl WallClock for SystemClock {
    fn unix_seconds(&self) -> Option<u64> {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .map(|d| d.as_secs())
    }
}

impl MonotonicClock for SystemClock {
    fn now_nanos(&self) -> u64 {
        // Saturate rather than wrap: 2^64 ns is ~584 years of uptime.
        u64::try_from(self.origin.elapsed().as_nanos()).unwrap_or(u64::MAX)
    }
}

/// A clock that only moves when told to. Implements both clock traits, so a
/// test can control wall time (seconds) and monotonic time (nanoseconds)
/// independently. It can also be moved backwards to exercise clock-regression
/// handling.
#[derive(Debug, Clone, Default)]
pub struct ManualClock {
    wall_seconds: Arc<AtomicU64>,
    mono_nanos: Arc<AtomicU64>,
}

impl ManualClock {
    /// Creates a manual clock at the given wall time and monotonic time.
    pub fn new(wall_seconds: u64, mono_nanos: u64) -> Self {
        Self {
            wall_seconds: Arc::new(AtomicU64::new(wall_seconds)),
            mono_nanos: Arc::new(AtomicU64::new(mono_nanos)),
        }
    }

    /// Sets wall time (Unix seconds). May move backwards.
    pub fn set_wall(&self, seconds: u64) {
        self.wall_seconds.store(seconds, Ordering::SeqCst);
    }

    /// Sets monotonic time (nanoseconds). May move backwards, to simulate a
    /// faulty clock source.
    pub fn set_mono(&self, nanos: u64) {
        self.mono_nanos.store(nanos, Ordering::SeqCst);
    }

    /// Advances monotonic time by `nanos`, saturating at `u64::MAX`.
    pub fn advance_mono(&self, nanos: u64) {
        let mut current = self.mono_nanos.load(Ordering::SeqCst);
        loop {
            let next = current.saturating_add(nanos);
            match self.mono_nanos.compare_exchange_weak(
                current,
                next,
                Ordering::SeqCst,
                Ordering::SeqCst,
            ) {
                Ok(_) => break,
                Err(actual) => current = actual,
            }
        }
    }
}

impl WallClock for ManualClock {
    fn unix_seconds(&self) -> Option<u64> {
        Some(self.wall_seconds.load(Ordering::SeqCst))
    }
}

impl MonotonicClock for ManualClock {
    fn now_nanos(&self) -> u64 {
        self.mono_nanos.load(Ordering::SeqCst)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn manual_clock_moves_only_when_told() {
        let c = ManualClock::new(100, 5);
        assert_eq!(c.unix_seconds(), Some(100));
        assert_eq!(c.now_nanos(), 5);
        c.advance_mono(10);
        assert_eq!(c.now_nanos(), 15);
        c.set_mono(1);
        assert_eq!(c.now_nanos(), 1);
        c.advance_mono(u64::MAX);
        assert_eq!(c.now_nanos(), u64::MAX);
    }

    #[test]
    fn system_clock_is_monotonic_and_after_epoch() {
        let c = SystemClock::new();
        let a = c.now_nanos();
        let b = c.now_nanos();
        assert!(b >= a);
        assert!(c.unix_seconds().unwrap() > 1_600_000_000);
    }
}
