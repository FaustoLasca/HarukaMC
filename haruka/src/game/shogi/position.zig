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


    inline fn add_piece(self: *Position, piece: Piece, square: Square) void {
        // update mailbox
        self.board[square.idx()] = Piece;
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }
    inline fn remove_piece(self: *Position, square: Square) void {
        const piece = self.board[square.idx()];
        // update mailbox
        self.board[square.idx()] = .noPiece();
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }
    inline fn move_piece(self: *Position, from: Square, to: Square) void {
        const piece = self.board[from.idx()];
        // update mailbox
        self.board[from.idx()] = .noPiece();
        self.board[to.idx()] = piece;
        // update bitboards
        const bb = from.bb() | to.bb();
        self.all_pieces_bb |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }

    inline fn add_hand_piece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] += 1;
    }
    inline fn remove_hand_piece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] -= 1;
    }

    
    pub const SfenError = error {
        MissingField,
        InvalidBoard,
        InvalidSTM,
        InvalidHands,
        InvalidNMoves,
    };
    /// sets the position from a sfen string
    pub fn set(self: *Position, sfen: []const u8) SfenError!void {
        self.reset();
        
        // get the fields with a TokenIterator
        var fields = std.mem.tokenizeScalar(u8, sfen, " ");
        const board = fields.next() orelse return SfenError.MissingField;
        const stm = fields.next() orelse return SfenError.MissingField;
        const hands = fields.next() orelse return SfenError.MissingField;
        const n_moves = fields.next() orelse return SfenError.MissingField;

        // set the board
        const ranks = std.mem.splitScalar(u8, board, "/");
        var rank_n: u8 = 0;
        while (ranks.next()) |rank| {
            var file_n: u8 = 8;
            var promote: bool = false;
            for (rank) |char| {
                // digit skips files
                if (std.ascii.isDigit(char)) {
                    file_n -= char - '0';
                // '+' means the next charachter is promoted
                } else if (char == '+') {
                    promote = true;
                // otherwise it's the next charachter
                } else {
                    // assing the piece to the board
                    const sq: Square = @fromBackingInt(rank_n * 9 + file_n);
                    const piece = Piece.fromChar(char) catch return SfenError.InvalidBoard;
                    self.add_piece(piece, sq);
                }
            }
            rank_n += 1;
        }
        
        // set the stm
        if (stm.len != 1) return SfenError.InvalidSTM;
        self.side_to_move = switch (stm[0]) {
            'b' => .black,
            'w' => .white,
            else => return SfenError.InvalidSTM,
        };

        //set the hands
        if (hands[0] != '-') {
            for (hands) |char| {
                const piece = Piece.fromChar(char) catch SfenError.InvalidHands;
                self.add_hand_piece(piece.player, piece.piece_type);
            }
        }

        //set n_moves
        self.n_moves = std.fmt.parseInt(u16, n_moves, 10) catch return SfenError.InvalidNMoves;
    }
};


const testing = std.testing;
const print = std.debug.print;

test "position" {
    print("{}\n", .{@sizeOf(Position)});
}
