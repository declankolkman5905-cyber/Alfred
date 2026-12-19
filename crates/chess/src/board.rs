//! Board representation, FEN parsing, legal move generation and SAN.
//!
//! Squares are numbered `rank * 8 + file`, so a1 = 0, h1 = 7, a8 = 56,
//! h8 = 63. Positions are small `Copy` values; making a move returns a new
//! position (copy-make), which keeps the code simple and obviously correct.
//! Correctness is checked with perft node counts in the tests.

use std::fmt;
use std::sync::OnceLock;

/// Side.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Color {
    /// White.
    White,
    /// Black.
    Black,
}

impl Color {
    /// The other side.
    pub fn opponent(self) -> Color {
        match self {
            Color::White => Color::Black,
            Color::Black => Color::White,
        }
    }

    fn index(self) -> usize {
        self as usize
    }
}

/// Piece type.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum PieceKind {
    /// Pawn.
    Pawn,
    /// Knight.
    Knight,
    /// Bishop.
    Bishop,
    /// Rook.
    Rook,
    /// Queen.
    Queen,
    /// King.
    King,
}

impl PieceKind {
    fn value(self) -> u8 {
        match self {
            PieceKind::Pawn => 1,
            PieceKind::Knight | PieceKind::Bishop => 3,
            PieceKind::Rook => 5,
            PieceKind::Queen => 9,
            PieceKind::King => 0,
        }
    }

    fn san_letter(self) -> &'static str {
        match self {
            PieceKind::Pawn => "",
            PieceKind::Knight => "N",
            PieceKind::Bishop => "B",
            PieceKind::Rook => "R",
            PieceKind::Queen => "Q",
            PieceKind::King => "K",
        }
    }

    fn index(self) -> usize {
        self as usize
    }
}

/// A coloured piece.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Piece {
    /// Owner.
    pub color: Color,
    /// Type.
    pub kind: PieceKind,
}

/// A move in coordinate form. Castling is the king's two-square move.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Move {
    /// Origin square.
    pub from: u8,
    /// Destination square.
    pub to: u8,
    /// Promotion piece, for pawn moves to the last rank.
    pub promotion: Option<PieceKind>,
}

impl Move {
    /// UCI notation, for example `e2e4` or `e7e8q`.
    pub fn uci(&self) -> String {
        let mut s = format!("{}{}", square_name(self.from), square_name(self.to));
        if let Some(p) = self.promotion {
            s.push(match p {
                PieceKind::Knight => 'n',
                PieceKind::Bishop => 'b',
                PieceKind::Rook => 'r',
                _ => 'q',
            });
        }
        s
    }
}

impl fmt::Display for Move {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.uci())
    }
}

/// Square name such as `e4`.
pub fn square_name(sq: u8) -> String {
    format!("{}{}", (b'a' + sq % 8) as char, (b'1' + sq / 8) as char)
}

fn parse_square(s: &str) -> Option<u8> {
    let b = s.as_bytes();
    if b.len() != 2 || !(b'a'..=b'h').contains(&b[0]) || !(b'1'..=b'8').contains(&b[1]) {
        return None;
    }
    Some((b[1] - b'1') * 8 + (b[0] - b'a'))
}

fn file_of(sq: u8) -> i8 {
    (sq % 8) as i8
}

fn rank_of(sq: u8) -> i8 {
    (sq / 8) as i8
}

fn offset(sq: u8, df: i8, dr: i8) -> Option<u8> {
    let (f, r) = (file_of(sq) + df, rank_of(sq) + dr);
    ((0..8).contains(&f) && (0..8).contains(&r)).then(|| (r * 8 + f) as u8)
}

const KNIGHT: [(i8, i8); 8] = [
    (1, 2),
    (2, 1),
    (2, -1),
    (1, -2),
    (-1, -2),
    (-2, -1),
    (-2, 1),
    (-1, 2),
];
const KING: [(i8, i8); 8] = [
    (1, 0),
    (1, 1),
    (0, 1),
    (-1, 1),
    (-1, 0),
    (-1, -1),
    (0, -1),
    (1, -1),
];
/// Directions 0–3 are diagonal (bishop), 4–7 orthogonal (rook).
const DIRS: [(i8, i8); 8] = [
    (1, 1),
    (1, -1),
    (-1, 1),
    (-1, -1),
    (1, 0),
    (-1, 0),
    (0, 1),
    (0, -1),
];

struct Tables {
    knight: Vec<Vec<u8>>,
    king: Vec<Vec<u8>>,
    rays: Vec<[Vec<u8>; 8]>,
    zobrist_pieces: Vec<[u64; 12]>,
    zobrist_black: u64,
    zobrist_castling: [u64; 16],
    zobrist_ep_file: [u64; 8],
}

fn tables() -> &'static Tables {
    static T: OnceLock<Tables> = OnceLock::new();
    T.get_or_init(|| {
        let mut seed = 0x9E37_79B9_7F4A_7C15u64;
        let mut next = || {
            // splitmix64: deterministic, so hashes are stable across runs.
            seed = seed.wrapping_add(0x9E37_79B9_7F4A_7C15);
            let mut z = seed;
            z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
            z ^ (z >> 31)
        };
        let targets = |deltas: &[(i8, i8)]| -> Vec<Vec<u8>> {
            (0..64u8)
                .map(|sq| {
                    deltas
                        .iter()
                        .filter_map(|&(df, dr)| offset(sq, df, dr))
                        .collect()
                })
                .collect()
        };
        let rays = (0..64u8)
            .map(|sq| {
                DIRS.map(|(df, dr)| {
                    let mut v = Vec::new();
                    let mut cur = sq;
                    while let Some(n) = offset(cur, df, dr) {
                        v.push(n);
                        cur = n;
                    }
                    v
                })
            })
            .collect();
        let zobrist_pieces = (0..64).map(|_| std::array::from_fn(|_| next())).collect();
        let zobrist_black = next();
        let zobrist_castling = std::array::from_fn(|_| next());
        let zobrist_ep_file = std::array::from_fn(|_| next());
        Tables {
            knight: targets(&KNIGHT),
            king: targets(&KING),
            rays,
            zobrist_pieces,
            zobrist_black,
            zobrist_castling,
            zobrist_ep_file,
        }
    })
}

const WHITE_KINGSIDE: u8 = 1;
const WHITE_QUEENSIDE: u8 = 2;
const BLACK_KINGSIDE: u8 = 4;
const BLACK_QUEENSIDE: u8 = 8;

fn castle_mask(sq: u8) -> u8 {
    match sq {
        0 => !WHITE_QUEENSIDE,
        4 => !(WHITE_KINGSIDE | WHITE_QUEENSIDE),
        7 => !WHITE_KINGSIDE,
        56 => !BLACK_QUEENSIDE,
        60 => !(BLACK_KINGSIDE | BLACK_QUEENSIDE),
        63 => !BLACK_KINGSIDE,
        _ => 0x0F,
    }
}

/// Why a FEN string was rejected.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FenError(pub String);

impl fmt::Display for FenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "invalid FEN: {}", self.0)
    }
}

impl std::error::Error for FenError {}

fn fen_err<T>(msg: &str) -> Result<T, FenError> {
    Err(FenError(msg.to_owned()))
}

/// A chess position.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct Position {
    board: [Option<Piece>; 64],
    side: Color,
    castling: u8,
    ep: Option<u8>,
    halfmove: u16,
    fullmove: u16,
    kings: [u8; 2],
}

impl fmt::Debug for Position {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.to_fen())
    }
}

/// Maximum accepted FEN length.
pub const MAX_FEN_BYTES: usize = 128;

impl Position {
    /// The standard starting position.
    pub fn start() -> Self {
        Self::from_fen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
            .expect("valid start FEN")
    }

    /// Parses FEN. The move counters may be omitted. Castling rights that
    /// the piece placement makes impossible, and an en-passant square no
    /// pawn could capture on, are dropped (vision models often emit
    /// `KQkq -` by default); [`Position::from_fen_with_notes`] reports this.
    pub fn from_fen(fen: &str) -> Result<Self, FenError> {
        Self::from_fen_with_notes(fen).map(|(p, _)| p)
    }

    /// Like [`Position::from_fen`], also returning notes about adjustments.
    pub fn from_fen_with_notes(fen: &str) -> Result<(Self, Vec<String>), FenError> {
        if fen.len() > MAX_FEN_BYTES {
            return fen_err("too long");
        }
        let fields: Vec<&str> = fen.split_whitespace().collect();
        if !(4..=6).contains(&fields.len()) {
            return fen_err("expected 4 to 6 fields");
        }
        let mut board = [None; 64];
        let ranks: Vec<&str> = fields[0].split('/').collect();
        if ranks.len() != 8 {
            return fen_err("expected 8 ranks");
        }
        for (i, row) in ranks.iter().enumerate() {
            let rank = 7 - i as u8;
            let mut file = 0u8;
            for c in row.chars() {
                if let Some(d) = c.to_digit(10) {
                    if !(1..=8).contains(&d) {
                        return fen_err("bad empty-square count");
                    }
                    file += d as u8;
                } else {
                    let color = if c.is_ascii_uppercase() {
                        Color::White
                    } else {
                        Color::Black
                    };
                    let kind = match c.to_ascii_lowercase() {
                        'p' => PieceKind::Pawn,
                        'n' => PieceKind::Knight,
                        'b' => PieceKind::Bishop,
                        'r' => PieceKind::Rook,
                        'q' => PieceKind::Queen,
                        'k' => PieceKind::King,
                        _ => return fen_err("unknown piece letter"),
                    };
                    if file >= 8 {
                        return fen_err("rank has more than 8 files");
                    }
                    board[(rank * 8 + file) as usize] = Some(Piece { color, kind });
                    file += 1;
                }
                if file > 8 {
                    return fen_err("rank has more than 8 files");
                }
            }
            if file != 8 {
                return fen_err("rank does not have 8 files");
            }
        }
        let side = match fields[1] {
            "w" => Color::White,
            "b" => Color::Black,
            _ => return fen_err("side to move must be w or b"),
        };
        let mut castling = 0u8;
        if fields[2] != "-" {
            for c in fields[2].chars() {
                let bit = match c {
                    'K' => WHITE_KINGSIDE,
                    'Q' => WHITE_QUEENSIDE,
                    'k' => BLACK_KINGSIDE,
                    'q' => BLACK_QUEENSIDE,
                    _ => return fen_err("bad castling field"),
                };
                if castling & bit != 0 {
                    return fen_err("repeated castling right");
                }
                castling |= bit;
            }
        }
        let ep = match fields[3] {
            "-" => None,
            s => Some(parse_square(s).ok_or_else(|| FenError("bad en-passant square".into()))?),
        };
        let number = |i: usize, default: u16| -> Result<u16, FenError> {
            match fields.get(i) {
                None => Ok(default),
                Some(s) => s.parse().map_err(|_| FenError("bad move counter".into())),
            }
        };
        let halfmove = number(4, 0)?;
        let fullmove = number(5, 1)?.max(1);

        let mut kings = [64u8; 2];
        for (sq, p) in board.iter().enumerate() {
            if let Some(p) = p {
                if p.kind == PieceKind::King {
                    if kings[p.color.index()] != 64 {
                        return fen_err("more than one king of a colour");
                    }
                    kings[p.color.index()] = sq as u8;
                }
                if p.kind == PieceKind::Pawn && !(8..56).contains(&sq) {
                    return fen_err("pawn on the first or last rank");
                }
            }
        }
        if kings.contains(&64) {
            return fen_err("each side needs exactly one king");
        }
        let mut notes = Vec::new();
        let mut pos = Position {
            board,
            side,
            castling,
            ep,
            halfmove,
            fullmove,
            kings,
        };
        // Drop castling rights the placement contradicts.
        let piece_at = |sq: u8, color: Color, kind: PieceKind| {
            board[sq as usize] == Some(Piece { color, kind })
        };
        let mut valid = 0u8;
        for (bit, king_sq, rook_sq, color) in [
            (WHITE_KINGSIDE, 4, 7, Color::White),
            (WHITE_QUEENSIDE, 4, 0, Color::White),
            (BLACK_KINGSIDE, 60, 63, Color::Black),
            (BLACK_QUEENSIDE, 60, 56, Color::Black),
        ] {
            if castling & bit != 0
                && piece_at(king_sq, color, PieceKind::King)
                && piece_at(rook_sq, color, PieceKind::Rook)
            {
                valid |= bit;
            }
        }
        if valid != castling {
            notes.push(
                "castling rights not supported by the piece placement were removed".to_owned(),
            );
        }
        pos.castling = valid;
        // Keep an en-passant square only if a pawn just double-pushed past it
        // and a pawn of the side to move can capture there.
        if let Some(e) = ep {
            let (rank, pusher, capture_from) = match side {
                Color::White => (5, e.wrapping_sub(8), [offset(e, -1, -1), offset(e, 1, -1)]),
                Color::Black => (2, e + 8, [offset(e, -1, 1), offset(e, 1, 1)]),
            };
            let them = side.opponent();
            let ok = rank_of(e) == rank
                && pos.board[e as usize].is_none()
                && piece_at(pusher, them, PieceKind::Pawn)
                && capture_from
                    .iter()
                    .flatten()
                    .any(|&s| piece_at(s, side, PieceKind::Pawn));
            if !ok {
                pos.ep = None;
                notes.push("an en-passant square that cannot be used was removed".to_owned());
            }
        }
        let (wk, bk) = (kings[0], kings[1]);
        if (file_of(wk) - file_of(bk)).abs() <= 1 && (rank_of(wk) - rank_of(bk)).abs() <= 1 {
            return fen_err("kings are adjacent");
        }
        if pos.is_attacked(pos.kings[side.opponent().index()], side) {
            return fen_err("the side not to move is in check");
        }
        Ok((pos, notes))
    }

    /// FEN of this position.
    pub fn to_fen(&self) -> String {
        let mut s = String::new();
        for rank in (0..8).rev() {
            let mut empty = 0;
            for file in 0..8 {
                match self.board[rank * 8 + file] {
                    None => empty += 1,
                    Some(p) => {
                        if empty > 0 {
                            s.push_str(&empty.to_string());
                            empty = 0;
                        }
                        let c = match p.kind {
                            PieceKind::Pawn => 'p',
                            PieceKind::Knight => 'n',
                            PieceKind::Bishop => 'b',
                            PieceKind::Rook => 'r',
                            PieceKind::Queen => 'q',
                            PieceKind::King => 'k',
                        };
                        s.push(if p.color == Color::White {
                            c.to_ascii_uppercase()
                        } else {
                            c
                        });
                    }
                }
            }
            if empty > 0 {
                s.push_str(&empty.to_string());
            }
            if rank > 0 {
                s.push('/');
            }
        }
        s.push_str(if self.side == Color::White {
            " w "
        } else {
            " b "
        });
        if self.castling == 0 {
            s.push('-');
        }
        for (bit, c) in [
            (WHITE_KINGSIDE, 'K'),
            (WHITE_QUEENSIDE, 'Q'),
            (BLACK_KINGSIDE, 'k'),
            (BLACK_QUEENSIDE, 'q'),
        ] {
            if self.castling & bit != 0 {
                s.push(c);
            }
        }
        s.push(' ');
        s.push_str(&self.ep.map(square_name).unwrap_or_else(|| "-".into()));
        s.push_str(&format!(" {} {}", self.halfmove, self.fullmove));
        s
    }

    /// Side to move.
    pub fn side_to_move(&self) -> Color {
        self.side
    }

    /// The piece on a square.
    pub fn piece_at(&self, sq: u8) -> Option<Piece> {
        self.board.get(sq as usize).copied().flatten()
    }

    /// Whether `sq` is attacked by any piece of `by`.
    pub fn is_attacked(&self, sq: u8, by: Color) -> bool {
        let t = tables();
        let has = |s: u8, kinds: &[PieceKind]| matches!(self.board[s as usize], Some(p) if p.color == by && kinds.contains(&p.kind));
        let pawn_rank = if by == Color::White { -1 } else { 1 };
        for df in [-1, 1] {
            if let Some(s) = offset(sq, df, pawn_rank) {
                if has(s, &[PieceKind::Pawn]) {
                    return true;
                }
            }
        }
        if t.knight[sq as usize]
            .iter()
            .any(|&s| has(s, &[PieceKind::Knight]))
        {
            return true;
        }
        if t.king[sq as usize]
            .iter()
            .any(|&s| has(s, &[PieceKind::King]))
        {
            return true;
        }
        for (d, ray) in t.rays[sq as usize].iter().enumerate() {
            let sliders: &[PieceKind] = if d < 4 {
                &[PieceKind::Bishop, PieceKind::Queen]
            } else {
                &[PieceKind::Rook, PieceKind::Queen]
            };
            for &s in ray {
                if self.board[s as usize].is_some() {
                    if has(s, sliders) {
                        return true;
                    }
                    break;
                }
            }
        }
        false
    }

    /// Whether the side to move is in check.
    pub fn in_check(&self) -> bool {
        self.is_attacked(self.kings[self.side.index()], self.side.opponent())
    }

    fn pseudo_moves(&self, out: &mut Vec<Move>) {
        let t = tables();
        let us = self.side;
        let own = |s: u8| matches!(self.board[s as usize], Some(p) if p.color == us);
        let enemy = |s: u8| matches!(self.board[s as usize], Some(p) if p.color != us);
        for from in 0..64u8 {
            let Some(p) = self.board[from as usize] else {
                continue;
            };
            if p.color != us {
                continue;
            }
            match p.kind {
                PieceKind::Pawn => {
                    let dir = if us == Color::White { 1 } else { -1 };
                    let start_rank = if us == Color::White { 1 } else { 6 };
                    let last_rank = if us == Color::White { 7 } else { 0 };
                    let push = |to: u8, out: &mut Vec<Move>| {
                        if rank_of(to) == last_rank {
                            for k in [
                                PieceKind::Queen,
                                PieceKind::Rook,
                                PieceKind::Bishop,
                                PieceKind::Knight,
                            ] {
                                out.push(Move {
                                    from,
                                    to,
                                    promotion: Some(k),
                                });
                            }
                        } else {
                            out.push(Move {
                                from,
                                to,
                                promotion: None,
                            });
                        }
                    };
                    if let Some(one) = offset(from, 0, dir) {
                        if self.board[one as usize].is_none() {
                            push(one, out);
                            if rank_of(from) == start_rank {
                                if let Some(two) = offset(from, 0, 2 * dir) {
                                    if self.board[two as usize].is_none() {
                                        push(two, out);
                                    }
                                }
                            }
                        }
                    }
                    for df in [-1, 1] {
                        if let Some(to) = offset(from, df, dir) {
                            if enemy(to) || self.ep == Some(to) {
                                push(to, out);
                            }
                        }
                    }
                }
                PieceKind::Knight | PieceKind::King => {
                    let targets = if p.kind == PieceKind::Knight {
                        &t.knight
                    } else {
                        &t.king
                    };
                    for &to in &targets[from as usize] {
                        if !own(to) {
                            out.push(Move {
                                from,
                                to,
                                promotion: None,
                            });
                        }
                    }
                    if p.kind == PieceKind::King {
                        self.castling_moves(from, out);
                    }
                }
                PieceKind::Bishop | PieceKind::Rook | PieceKind::Queen => {
                    let dirs = match p.kind {
                        PieceKind::Bishop => 0..4,
                        PieceKind::Rook => 4..8,
                        _ => 0..8,
                    };
                    for d in dirs {
                        for &to in &t.rays[from as usize][d] {
                            if own(to) {
                                break;
                            }
                            out.push(Move {
                                from,
                                to,
                                promotion: None,
                            });
                            if enemy(to) {
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    fn castling_moves(&self, king_from: u8, out: &mut Vec<Move>) {
        let us = self.side;
        let (base, kside, qside) = match us {
            Color::White => (0u8, WHITE_KINGSIDE, WHITE_QUEENSIDE),
            Color::Black => (56u8, BLACK_KINGSIDE, BLACK_QUEENSIDE),
        };
        if king_from != base + 4 || self.in_check() {
            return;
        }
        let empty = |s: u8| self.board[s as usize].is_none();
        let them = us.opponent();
        if self.castling & kside != 0
            && empty(base + 5)
            && empty(base + 6)
            && !self.is_attacked(base + 5, them)
        {
            out.push(Move {
                from: king_from,
                to: base + 6,
                promotion: None,
            });
        }
        if self.castling & qside != 0
            && empty(base + 1)
            && empty(base + 2)
            && empty(base + 3)
            && !self.is_attacked(base + 3, them)
        {
            out.push(Move {
                from: king_from,
                to: base + 2,
                promotion: None,
            });
        }
    }

    /// Plays a move (assumed pseudo-legal for this position).
    pub fn make(&self, m: Move) -> Position {
        let mut p = *self;
        let piece = self.board[m.from as usize].expect("move from an empty square");
        let captured = self.board[m.to as usize];
        p.board[m.from as usize] = None;
        if piece.kind == PieceKind::Pawn
            && Some(m.to) == self.ep
            && captured.is_none()
            && file_of(m.from) != file_of(m.to)
        {
            let victim = if piece.color == Color::White {
                m.to - 8
            } else {
                m.to + 8
            };
            p.board[victim as usize] = None;
        }
        if piece.kind == PieceKind::King && (file_of(m.to) - file_of(m.from)).abs() == 2 {
            let base = m.from - 4;
            let (rook_from, rook_to) = if file_of(m.to) == 6 {
                (base + 7, base + 5)
            } else {
                (base, base + 3)
            };
            p.board[rook_to as usize] = p.board[rook_from as usize].take();
        }
        p.board[m.to as usize] = Some(match m.promotion {
            Some(kind) => Piece {
                color: piece.color,
                kind,
            },
            None => piece,
        });
        if piece.kind == PieceKind::King {
            p.kings[piece.color.index()] = m.to;
        }
        p.castling &= castle_mask(m.from) & castle_mask(m.to);
        p.ep = (piece.kind == PieceKind::Pawn && (rank_of(m.to) - rank_of(m.from)).abs() == 2)
            .then(|| (m.from + m.to) / 2);
        p.halfmove = if piece.kind == PieceKind::Pawn || captured.is_some() {
            0
        } else {
            self.halfmove.saturating_add(1)
        };
        if piece.color == Color::Black {
            p.fullmove = self.fullmove.saturating_add(1);
        }
        p.side = self.side.opponent();
        p
    }

    /// All legal moves.
    pub fn legal_moves(&self) -> Vec<Move> {
        let mut pseudo = Vec::with_capacity(48);
        self.pseudo_moves(&mut pseudo);
        pseudo
            .into_iter()
            .filter(|&m| {
                let next = self.make(m);
                !next.is_attacked(next.kings[self.side.index()], next.side)
            })
            .collect()
    }

    /// Checkmate: in check with no legal move.
    pub fn is_checkmate(&self) -> bool {
        self.in_check() && self.legal_moves().is_empty()
    }

    /// Stalemate: not in check, no legal move.
    pub fn is_stalemate(&self) -> bool {
        !self.in_check() && self.legal_moves().is_empty()
    }

    /// Whether a move captures something (including en passant).
    pub fn is_capture(&self, m: Move) -> bool {
        self.board[m.to as usize].is_some()
            || (self.board[m.from as usize].map(|p| p.kind) == Some(PieceKind::Pawn)
                && Some(m.to) == self.ep)
    }

    /// Value of the captured piece (0 for none), for move ordering.
    pub(crate) fn capture_value(&self, m: Move) -> u8 {
        match self.board[m.to as usize] {
            Some(p) => p.kind.value(),
            None if self.is_capture(m) => 1,
            None => 0,
        }
    }

    /// Zobrist hash.
    pub fn hash(&self) -> u64 {
        let t = tables();
        let mut h = 0u64;
        for (sq, p) in self.board.iter().enumerate() {
            if let Some(p) = p {
                h ^= t.zobrist_pieces[sq][p.color.index() * 6 + p.kind.index()];
            }
        }
        if self.side == Color::Black {
            h ^= t.zobrist_black;
        }
        h ^= t.zobrist_castling[self.castling as usize];
        if let Some(e) = self.ep {
            h ^= t.zobrist_ep_file[(e % 8) as usize];
        }
        h
    }

    /// Finds the legal move written in UCI notation.
    pub fn parse_uci(&self, s: &str) -> Option<Move> {
        self.legal_moves().into_iter().find(|m| m.uci() == s)
    }

    /// Standard Algebraic Notation for a legal move, with `+` or `#`.
    pub fn san(&self, m: Move) -> String {
        let piece = self.board[m.from as usize].expect("move from an empty square");
        let mut s = String::new();
        if piece.kind == PieceKind::King && (file_of(m.to) - file_of(m.from)).abs() == 2 {
            s.push_str(if file_of(m.to) == 6 { "O-O" } else { "O-O-O" });
        } else {
            s.push_str(piece.kind.san_letter());
            if piece.kind == PieceKind::Pawn {
                if self.is_capture(m) {
                    s.push((b'a' + m.from % 8) as char);
                }
            } else {
                let rivals: Vec<Move> = self
                    .legal_moves()
                    .into_iter()
                    .filter(|o| {
                        o.to == m.to
                            && o.from != m.from
                            && self.board[o.from as usize].map(|p| p.kind) == Some(piece.kind)
                    })
                    .collect();
                if !rivals.is_empty() {
                    if rivals.iter().all(|o| file_of(o.from) != file_of(m.from)) {
                        s.push((b'a' + m.from % 8) as char);
                    } else if rivals.iter().all(|o| rank_of(o.from) != rank_of(m.from)) {
                        s.push((b'1' + m.from / 8) as char);
                    } else {
                        s.push_str(&square_name(m.from));
                    }
                }
            }
            if self.is_capture(m) {
                s.push('x');
            }
            s.push_str(&square_name(m.to));
            if let Some(k) = m.promotion {
                s.push('=');
                s.push_str(k.san_letter());
            }
        }
        let next = self.make(m);
        if next.in_check() {
            s.push(if next.legal_moves().is_empty() {
                '#'
            } else {
                '+'
            });
        }
        s
    }
}

/// Counts leaf nodes of the legal move tree to `depth` (move-generator test).
pub fn perft(pos: &Position, depth: u32) -> u64 {
    if depth == 0 {
        return 1;
    }
    let moves = pos.legal_moves();
    if depth == 1 {
        return moves.len() as u64;
    }
    moves.iter().map(|&m| perft(&pos.make(m), depth - 1)).sum()
}
