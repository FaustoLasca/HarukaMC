const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const Piece = base.Piece;
const Square = base.Square;
const Move = base.Move;


pub const CheckStatus = enum {
    no_check,
    check,
    unresolved
};


pub const Position = struct {
    // mailbox bord representation
    board: [81]Piece = @splat(Piece.noPiece()),
    hands: [2][PieceType.num_hand]u8 = @splat(0),
    king_sq: [2]Square = @splat(.no_sq),

    // bitboard representation
    all_pieces_bb: [2]u81 = @splat(0),
    pieces_bb: [2][PieceType.num]u81 = @splat(0),
};
