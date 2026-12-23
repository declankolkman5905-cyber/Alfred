//! Move-generator correctness (perft) and mate-solver tests.
//!
//! Perft counts are the published reference values for these positions
//! (Chess Programming Wiki, "Perft Results"). Matching them at depth 4-5
//! exercises castling, en passant, promotion and pins.

use ultron_chess::{perft, solve_mate, MateMethod, MateOutcome, Position};

fn pos(fen: &str) -> Position {
    Position::from_fen(fen).unwrap_or_else(|e| panic!("{fen}: {e}"))
}

#[test]
fn perft_start_position() {
    let p = Position::start();
    assert_eq!(perft(&p, 1), 20);
    assert_eq!(perft(&p, 2), 400);
    assert_eq!(perft(&p, 3), 8_902);
    assert_eq!(perft(&p, 4), 197_281);
    assert_eq!(perft(&p, 5), 4_865_609);
}

#[test]
fn perft_kiwipete() {
    let p = pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1");
    assert_eq!(perft(&p, 1), 48);
    assert_eq!(perft(&p, 2), 2_039);
    assert_eq!(perft(&p, 3), 97_862);
    assert_eq!(perft(&p, 4), 4_085_603);
}

#[test]
fn perft_position_3_en_passant_and_pins() {
    let p = pos("8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1");
    assert_eq!(perft(&p, 1), 14);
    assert_eq!(perft(&p, 2), 191);
    assert_eq!(perft(&p, 3), 2_812);
    assert_eq!(perft(&p, 4), 43_238);
    assert_eq!(perft(&p, 5), 674_624);
}

#[test]
fn perft_position_4_promotions() {
    let p = pos("r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1");
    assert_eq!(perft(&p, 1), 6);
    assert_eq!(perft(&p, 2), 264);
    assert_eq!(perft(&p, 3), 9_467);
    assert_eq!(perft(&p, 4), 422_333);
}

#[test]
fn perft_position_5() {
    let p = pos("rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8");
    assert_eq!(perft(&p, 1), 44);
    assert_eq!(perft(&p, 2), 1_486);
    assert_eq!(perft(&p, 3), 62_379);
    assert_eq!(perft(&p, 4), 2_103_487);
}

#[test]
fn fen_round_trips_and_rejects_garbage() {
    for fen in [
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
    ] {
        assert_eq!(pos(fen).to_fen(), fen);
    }
    for bad in [
        "",
        "8/8/8/8/8/8/8/8 w - -", // no kings
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR x KQkq - 0 1", // side
        "rnbqkbnr/pppppppp/9/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", // 9 files
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP w KQkq - 0 1", // 7 ranks
        "k7/8/8/8/8/8/8/K6P w - - 0 1", // pawn on rank 1
        "kK6/8/8/8/8/8/8/8 w - - 0 1", // adjacent kings
        "k6R/8/8/8/8/8/8/K7 w - - 0 1", // side not to move in check
        "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkqK - 0 1", // repeated right
    ] {
        assert!(Position::from_fen(bad).is_err(), "accepted: {bad:?}");
    }
    // Impossible castling rights and en-passant squares are dropped, with a note.
    let (p, notes) = Position::from_fen_with_notes("4k3/8/8/8/8/8/8/4K3 w KQkq e6 0 1").unwrap();
    assert_eq!(p.to_fen(), "4k3/8/8/8/8/8/8/4K3 w - - 0 1");
    assert_eq!(notes.len(), 2);
}

#[test]
fn san_notation() {
    let p = Position::start();
    let e4 = p.parse_uci("e2e4").unwrap();
    assert_eq!(p.san(e4), "e4");
    assert_eq!(p.san(p.parse_uci("g1f3").unwrap()), "Nf3");
    // Two rooks reaching the same square: disambiguate by file, then rank.
    let r = pos("7k/8/8/8/8/8/8/R4R1K w - - 0 1");
    assert_eq!(r.san(r.parse_uci("a1d1").unwrap()), "Rad1");
    assert_eq!(r.san(r.parse_uci("f1d1").unwrap()), "Rfd1");
    assert_eq!(r.san(r.parse_uci("f1f8").unwrap()), "Rf8+");
    let r = pos("7k/8/8/R7/8/8/8/R6K w - - 0 1");
    assert_eq!(r.san(r.parse_uci("a1a3").unwrap()), "R1a3");
    assert_eq!(r.san(r.parse_uci("a5a3").unwrap()), "R5a3");
    let c = pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1");
    assert_eq!(c.san(c.parse_uci("e1g1").unwrap()), "O-O");
    assert_eq!(c.san(c.parse_uci("e1c1").unwrap()), "O-O-O");
    let promo = pos("8/P6k/8/8/8/8/8/K7 w - - 0 1");
    assert_eq!(promo.san(promo.parse_uci("a7a8q").unwrap()), "a8=Q");
}

/// Independent brute-force check: no transposition table, no move ordering,
/// no pruning beyond "mate needs check on the last move".
fn brute_mates_in(p: &Position, n: u8) -> bool {
    if n == 0 {
        return false;
    }
    p.legal_moves().into_iter().any(|m| {
        let q = p.make(m);
        let replies = q.legal_moves();
        if replies.is_empty() {
            return q.in_check();
        }
        n > 1
            && replies
                .into_iter()
                .all(|r| brute_mates_in(&q.make(r), n - 1))
    })
}

fn expect_mate(fen: &str, moves: u8, first_san: &[&str]) {
    let p = pos(fen);
    let r = solve_mate(&p, moves, 50_000_000);
    match r.outcome {
        MateOutcome::Mate {
            moves: got,
            method,
            no_mate_below,
        } => {
            assert_eq!(got, moves, "{fen}: {r:?}");
            assert_eq!(method, MateMethod::FullWidth);
            assert_eq!(no_mate_below, moves);
        }
        other => panic!("{fen}: expected mate in {moves}, got {other:?}"),
    }
    assert_eq!(r.line_san.len(), 2 * moves as usize - 1, "{:?}", r.line_san);
    assert!(
        r.line_san.last().unwrap().ends_with('#'),
        "{:?}",
        r.line_san
    );
    if !first_san.is_empty() {
        assert!(
            first_san.contains(&r.line_san[0].as_str()),
            "{:?}",
            r.line_san
        );
    }
    // Replay the main line: it must end in checkmate.
    let mut q = p;
    for u in &r.line_uci {
        q = q.make(
            q.parse_uci(u)
                .unwrap_or_else(|| panic!("illegal move {u} in line")),
        );
    }
    assert!(q.is_checkmate());
}

#[test]
fn mate_in_one_classics() {
    // Fool's mate.
    expect_mate(
        "rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq - 0 2",
        1,
        &["Qh4#"],
    );
    // Scholar's mate.
    expect_mate(
        "r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4",
        1,
        &["Qxf7#"],
    );
    // Back-rank mate.
    expect_mate("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1", 1, &["Rd8#"]);
}

#[test]
fn mate_in_two_needs_a_quiet_move() {
    // 1. Kb6 Kb8 2. Rh8# or 1. Kc7 Ka7 2. Ra1#; no mate in one exists.
    expect_mate("k7/8/2K5/8/8/8/8/7R w - - 0 1", 2, &["Kb6", "Kc7"]);
}

#[test]
fn solver_agrees_with_brute_force() {
    for fen in [
        "k7/8/2K5/8/8/8/8/7R w - - 0 1",
        "k7/8/1K6/8/8/8/8/7R w - - 0 1",
        "7k/8/5K2/8/8/8/8/6Q1 w - - 0 1",
        "8/8/8/4k3/8/8/8/R3K2R w KQ - 0 1",
        "6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1",
        "8/8/8/8/8/2k5/8/K6Q w - - 0 1",
    ] {
        let p = pos(fen);
        for n in 1..=3u8 {
            let fast = matches!(
                solve_mate(&p, n, 50_000_000).outcome,
                MateOutcome::Mate { moves, .. } if moves <= n
            );
            assert_eq!(fast, brute_mates_in(&p, n), "{fen} mate in {n}");
        }
    }
}

#[test]
fn solver_agrees_with_brute_force_in_crowded_positions() {
    for fen in [
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
        "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8",
        "r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4",
        "rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR b KQkq - 0 2",
    ] {
        let p = pos(fen);
        for n in 1..=2u8 {
            let fast = matches!(
                solve_mate(&p, n, 50_000_000).outcome,
                MateOutcome::Mate { moves, .. } if moves <= n
            );
            assert_eq!(fast, brute_mates_in(&p, n), "{fen} mate in {n}");
        }
    }
}

#[test]
fn mate_in_five() {
    // King and rook against king, found by scanning positions with the
    // solver: 1. Rh3 Kb1 2. Rb3+ Ka1 3. Kd2 Ka2 4. Kc2 Ka1 5. Ra3# (or an
    // equally long line). The "no mate in four" half of the claim is
    // cross-checked by brute force.
    let fen = "8/8/8/8/8/8/1k6/3K3R w - - 0 1";
    expect_mate(fen, 5, &[]);
    assert!(!brute_mates_in(&pos(fen), 4), "a shorter mate exists");
}

#[test]
fn no_mate_is_proven_when_there_is_none() {
    // A centralised king against king and rook needs more than ten moves.
    let p = pos("8/8/8/3k4/8/8/8/R3K3 w - - 0 1");
    assert_eq!(
        solve_mate(&p, 10, 50_000_000).outcome,
        MateOutcome::NoMate { within: 10 }
    );
    assert!(!brute_mates_in(&p, 4));
}

#[test]
fn game_over_and_stalemate_are_not_mates() {
    let p = pos("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1");
    assert_eq!(solve_mate(&p, 3, 1_000_000).outcome, MateOutcome::Stalemate);
    let p = pos("7k/6Q1/6K1/8/8/8/8/8 b - - 0 1");
    assert_eq!(
        solve_mate(&p, 3, 1_000_000).outcome,
        MateOutcome::AlreadyCheckmate
    );
    // Lone kings: proven no mate.
    let p = pos("8/8/3k4/8/8/3K4/8/8 w - - 0 1");
    assert_eq!(
        solve_mate(&p, 2, 1_000_000).outcome,
        MateOutcome::NoMate { within: 2 }
    );
}

#[test]
fn tiny_budget_reports_unknown_instead_of_guessing() {
    let p = Position::start();
    let r = solve_mate(&p, 5, 50);
    assert!(
        matches!(r.outcome, MateOutcome::Unknown { .. }),
        "got {:?}",
        r.outcome
    );
    assert!(r.line_uci.is_empty());
}
