const std = @import("std");
const ArrayList = std.ArrayList;
const Allocator =  std.mem.Allocator;

const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const Piece = base.Piece;
const Square = base.Square;
const Move = base.Move;


pub const ZobristKey = struct {
    key: u64 = 0,

    // struct with the random key values
    const Values = struct {
        board: [81][2][PieceType.num]u64,
        hand: [2][PieceType.num_hand][PieceType.max_hand_count]u64,
        stm: u64
    };
    // initialized at compile time
    pub const values = init: {
        var v: Values = undefined;
        const default_prng: std.Random.DefaultPrng = .init(42);
        const prng = default_prng.random();
        prng.bytes(std.mem.asBytes(&v.board));
        prng.bytes(std.mem.asBytes(&v.hand));
        prng.bytes(std.mem.asBytes(&v.stm));
        break :init v;
    };
};


pub const Position = struct {
    side_to_move: Player = .black,
    game_over: bool = false,
    winner: ?Player = null,
    n_moves: u16 = 0,

    // mailbox bord representation
    board: [81]Piece = @splat(Piece.noPiece()),
    hands: [2][PieceType.num_hand]u8 = @splat(@splat(0)),
    king_sq: [2]Square = @splat(.no_sq),

    // bitboard representation
    all_pieces_bb: [2]u81 = @splat(0),
    pieces_bb: [2][PieceType.num]u81 = @splat(@splat(0)),
    pawn_files: [2]u81 = @splat(0),

    // data for efficiency
    checkers: u81 = 0,
    checkSquares: [2][PieceType.num]u81 = @splat(@splat(0)),
    blockers: [2]u81 = @splat(0),
    pinners: [2]u81 = @splat(0),
    lineOfSight: [2]u81 = @splat(0),

    // history of zobrist keys, needed to check repetitions
    key_history: ArrayList(u64) = .empty,


    pub fn reset(self: *Position) void {
        self.side_to_move = .black;
        self.game_over = false;
        self.winner = null;
        self.n_moves = 0;

        self.board = @splat(Piece.noPiece());
        self.hands = @splat(@splat(0));

        self.all_pieces_bb = @splat(0);
        self.pieces_bb = @splat(@splat(0));
        self.pawn_files = @splat(0);

        self.checkers = 0;
        self.checkSquares = @splat(@splat(0));
        self.blockers = @splat(0);
        self.pinners = @splat(0);
        self.lineOfSight = @splat(0);

        self.key_history.shrinkRetainingCapacity(0);
    }


    pub fn clone(self: *const Position, gpa: Allocator) Allocator.Error!Position {
        var pos: Position = self;
        try pos.key_history.clone(gpa);
        return pos;
    }


    /// restores from a previous position, retaining the key_history arraylist memory
    pub fn restoreFromPrevious(self: *Position, pos: *const Position) void {
        // keep the current key_history
        const history = self.key_history;
        // copy the struct
        self = pos.*;
        // restore the key_history and shrink it to the correct length
        self.key_history = history;
        self.key_history.shrinkRetainingCapacity(pos.key_history.items.len);
    }
};


const testing = std.testing;
const print = std.debug.print;

test "position" {
    print("{}\n", .{@sizeOf(Position)});
}
