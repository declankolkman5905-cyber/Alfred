//! ULTRON chess: legal move generation and a forced-mate solver.
//!
//! This is the engine behind the "find checkmate in N moves" capability:
//! the screen-vision step (outside this crate) turns a screenshot of a
//! board into FEN; [`solve_mate`] then proves or refutes a forced mate.
//!
//! The solver is **sound**: every mate it reports was proven against every
//! legal defence. It is complete only within its node budget: when the
//! budget runs out it says so instead of guessing. Solving is a pure
//! computation with no side effects, so it is not an action and does not
//! pass through Sentinel.

#![forbid(unsafe_code)]

mod board;
mod mate;

pub use board::{
    perft, square_name, Color, FenError, Move, Piece, PieceKind, Position, MAX_FEN_BYTES,
};
pub use mate::{solve_mate, solve_mate_until, MateMethod, MateOutcome, MateReport, MAX_MATE_MOVES};
