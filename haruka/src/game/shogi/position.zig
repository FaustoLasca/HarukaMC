const std = @import("std");
const ArrayList = std.ArrayList;
const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const Piece = base.Piece;
const Square = base.Square;
const Move = base.Move;


pub const Position = struct {
    side_to_move: Player = .black,
    game_over: bool = false,
    winner: Player = undefined,
    game_ply: u16 = 0,

    // mailbox bord representation
    board: [81]Piece = @splat(Piece.noPiece()),
    hands: [2][PieceType.num_hand]u8 = @splat(@splat(0)),
    king_sq: [2]Square = @splat(.no_sq),

    // bitboard representation
    all_pieces_bb: [2]u81 = @splat(0),
    pieces_bb: [2][PieceType.num]u81 = @splat(@splat(0)),

    // data for efficiency
    pawn_files: [2][9]bool = @splat(@splat(false)),
    checkers: u81 = 0,
    checkSquares: [2][PieceType.num]u81 = @splat(@splat(0)),
    blockers: [2]u81,
    pinners: [2]u81,
    lineOfSight: [2]u81,

    // history of zobrist keys, needed to check repetitions
    key_history: ArrayList(u64) = .empty,
};


const testing = std.testing;
const print = std.debug.print;

test "position" {
    print("{}\n", .{@sizeOf(Position)});
}
