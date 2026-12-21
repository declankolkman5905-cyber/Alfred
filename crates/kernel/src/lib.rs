//! ULTRON AI 4.1 — Sovereign Kernel (Refined).
//!
//! The kernel is the trusted computing base of ULTRON. It owns the
//! authorization and dispatch sequence for every tool call made by an agent:
//!
//! ```text
//!  Cortex ──► Rosetta IR ──► Stratosphere ──► Aegis PDP ──► Sentinel PEP ──► tool
//!  (orchestration) (typed action) (consequence)  (decision)    (enforcement)
//!                                                   ▲
//!                                               Keystone
//!                               (Ed25519 capabilities, revocation, replay)
//! ```
//!
//! Supporting subsystems:
//! * [`aether_bus`] — shared-memory SPSC IPC between the kernel and harnesses.
//! * [`throttle`] — hard limits on context tokens, VRAM, agent slots and spend.
//!
//! Classification and authorization are deliberately separate: a low
//! [`stratosphere::Tier`] never authorizes anything on its own. Only a
//! [`aegis::Decision::Permit`] produced by Aegis, sealed for the requesting
//! Sentinel and checked by it, lets a tool run. Everything unknown, ambiguous
//! or malformed fails closed.

pub mod aegis;
pub mod aether_bus;
pub mod clock;
pub mod cortex;
pub mod hex;
pub mod keystone;
pub mod rosetta;
pub mod sentinel;
mod spend_store;
pub mod stratosphere;
pub mod throttle;

/// Kernel version string, reported by the iPhone bridge and the harness.
pub const KERNEL_VERSION: &str = "ULTRON AI 4.1 (Sovereign Kernel Refined)";
