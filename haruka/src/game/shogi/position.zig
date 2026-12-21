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
        hand: [2][PieceType.num_hand][PieceType.max_hand_count + 1]u64,
        stm: u64
    };
    // initialized at compile time
    pub const values = init: {
        // default 1000 branch quota is exceded in this block
        @setEvalBranchQuota(100_000);
        var v: Values = undefined;
        var default_prng: std.Random.DefaultPrng = .init(42);
        const prng = default_prng.random();
        for (std.mem.bytesAsSlice(u64, std.mem.asBytes(&v.board))) |*k| k.* = prng.int(u64);
        for (std.mem.bytesAsSlice(u64, std.mem.asBytes(&v.hand))) |*k| k.* = prng.int(u64);
        v.stm = prng.int(u64);
        break :init v;
    };
};


pub const Position = struct {
    side_to_move: Player = .black,
    game_over: bool = false,
    winner: ?Player = null,
    n_moves: u16 = 0,

    // mailbox bord representation
    board: [81]Piece = @splat(Piece.no_piece),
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
    key_history: ArrayList(ZobristKey) = .empty,


    pub fn reset(self: *Position) void {
        self.side_to_move = .black;
        self.game_over = false;
        self.winner = null;
        self.n_moves = 0;

        self.board = @splat(Piece.no_piece);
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

    pub fn deinit(self: *Position, gpa: Allocator) void {
        self.key_history.deinit(gpa);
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
        self.board[square.idx()] = piece;
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb[piece.player.idx()] |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }
    inline fn remove_piece(self: *Position, square: Square) void {
        const piece = self.board[square.idx()];
        // update mailbox
        self.board[square.idx()] = .no_piece;
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb[piece.player.idx()] |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }
    inline fn move_piece(self: *Position, from: Square, to: Square) void {
        const piece = self.board[from.idx()];
        // update mailbox
        self.board[from.idx()] = .no_piece;
        self.board[to.idx()] = piece;
        // update bitboards
        const bb = from.bb() | to.bb();
        self.all_pieces_bb[piece.player.idx()] |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }

    inline fn add_hand_piece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] += 1;
    }
    inline fn remove_hand_piece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] -= 1;
    }


    pub fn computeKey(self: *const Position) ZobristKey {
        var key: u64 = 0;
        // board
        for (self.board, 0..) |piece, sq_idx| {
            if (piece != Piece.no_piece) {
                key ^= ZobristKey.values.board[sq_idx][piece.player.idx()][piece.piece_type.idx()];
            }
        }
        // hand
        for (self.hands, 0..) |hand, pl_idx| {
            for (hand, 0..) |count, pt_idx| {
                for (0..count) |c| key ^= ZobristKey.values.hand[pl_idx][pt_idx][c];
            }
        }
        // stm
        if (self.side_to_move == .black) key ^= ZobristKey.values.stm;
        return ZobristKey{.key = key};
    }

    
    pub const SfenError = error {
        MissingField,
        InvalidBoard,
        InvalidSTM,
        InvalidHands,
        InvalidNMoves,
    };
    const SetSfenError = SfenError || Allocator.Error;
    /// sets the position from a sfen string
    pub fn setSfen(self: *Position, gpa: Allocator, sfen: []const u8) SetSfenError!void {
        self.reset();
        
        // get the fields with a TokenIterator
        var fields = std.mem.tokenizeScalar(u8, sfen, ' ');
        const board = fields.next() orelse return SfenError.MissingField;
        const stm = fields.next() orelse return SfenError.MissingField;
        const hands = fields.next() orelse return SfenError.MissingField;
        const n_moves = fields.next() orelse return SfenError.MissingField;

        // set the board
        var ranks = std.mem.splitScalar(u8, board, '/');
        var rank_n: u7 = 0;
        while (ranks.next()) |rank| {
            var file_n: u7 = 8;
            var promote: bool = false;
            for (rank) |char| {
                // digit skips files
                if (std.ascii.isDigit(char)) {
                    file_n -|= @intCast(char - '0');
                // '+' means the next charachter is promoted
                } else if (char == '+') {
                    promote = true;
                // otherwise it's the next charachter
                } else {
                    // assing the piece to the board
                    const sq: Square = @fromBackingInt(rank_n * 9 + file_n);
                    var piece = Piece.fromChar(char) catch return SfenError.InvalidBoard;
                    if (promote) {
                        piece.piece_type = piece.piece_type.promote();
                        promote = false;
                    }
                    self.add_piece(piece, sq);
                    file_n -|= 1;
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
            var count: u8 = 0;
            for (hands) |char| {
                if (std.ascii.isDigit(char)) {
                    // pawns could be >= 10, two digits, solve it with this trick
                    count = count * 10 + char - '0';
                } else {
                    const piece = Piece.fromChar(char) catch return SfenError.InvalidHands;
                    count = if (count > 0) count else 1;
                    self.hands[piece.player.idx()][piece.piece_type.idx()] += count;
                    count = 0;
                }
            }
        }

        //set n_moves
        self.n_moves = std.fmt.parseInt(u16, n_moves, 10) catch return SfenError.InvalidNMoves;

        // add the first element to the key_history with the positoin's computed key
        try self.key_history.append(gpa, self.computeKey());
    }

    /// fills the buffer with the position's sfen, return the sfen's slice
    pub fn getSfen(self: *const Position, buff: []u8) Piece.PieceError![]const u8 {
        var i: usize = 0;
        // board field
        var rank_n: isize = 0;
        while (rank_n < 9) : (rank_n += 1) {
            var empty: u8 = 0;
            var file_n: isize = 8;
            while (file_n >= 0) : (file_n -= 1) {
                const square: Square = @fromBackingInt(@intCast(rank_n * 9 + file_n));
                var piece = self.board[square.idx()];
                // if the square is empty, add to empty
                if (piece == Piece.no_piece) empty += 1
                else {
                    // add empty 
                    if (empty > 0) {
                        buff[i] = '0' + empty;
                        i += 1;
                        empty = 0;
                    }
                    // if the piece is promoted, add '+'
                    if (piece.piece_type.isPromoted()) {
                        piece.piece_type = piece.piece_type.unpromote();
                        buff[i] = '+';
                        i += 1;
                    }
                    // add the piece char
                    buff[i] = try piece.toChar();
                    i += 1;
                }
            }
            if (empty > 0) {
                buff[i] = '0' + empty;
                i += 1;
            } 
            if (rank_n != 8) {
                buff[i] = '/';
                i += 1;
            }
        }

        buff[i] = ' ';
        i += 1;

        // stm field
        buff[i] = if (self.side_to_move == .black) 'b' else 'w';
        i += 1;
        buff[i] = ' ';
        i += 1;

        // hands field
        var total_count: u8 = 0;
        const pt_order = [_]PieceType{.rook, .bishop, .gold, .silver, .knight, .lance, .pawn};
        for (self.hands, 0..) |hand, pl_idx| {
            for (pt_order) |pt| {
                const count = hand[pt.idx()];
                total_count += count;
                const piece = Piece{
                    .player = @fromBackingInt(@intCast(pl_idx)),
                    .piece_type = pt
                };
                if (count > 1) {
                    buff[i] = '0' + count;
                    i += 1;
                }
                if (count > 0) {
                    buff[i] = try piece.toChar();
                    i += 1;
                }
            }
        }
        // if there are no hand pieces, add '-'
        if (total_count == 0) {
            buff[i] = '-';
            i += 1;
        }
        buff[i] = ' ';
        i += 1;

        // move count field
        const n_len = std.fmt.printInt(buff[i..], self.n_moves, 10, .lower, .{});
        i += n_len;

        // return the slice
        return buff[0..i];
    }
};


const testing = std.testing;
const print = std.debug.print;

test "position" {
    print("{}\n", .{@sizeOf(Position)});

    const allocator = testing.allocator;

    var position: Position = .{};
    defer position.deinit(allocator);
    const sfens = [_][]const u8 {
        "lnsgk2nl/1r4gs1/p1pppp1pp/1p4p2/7P1/2P6/PP1PPPP1P/1SG4R1/LN2KGSNL b Bb 56",
        "lnsgkgsnl/1r5b1/ppppppppp/9/9/2P6/PP1PPPPPP/1B5R1/LNSGKGSNL w - 2",
        "l3+Pg1nl/1+R+P1gsk2/p2psp1pp/4p1pl1/3+bS1n2/2p2B3/P3PPPPP/5GKS1/7NL w RN2Pg 70",
    };
    for (sfens) |sfen| {
        try position.setSfen(allocator, sfen);
        var buff: [256]u8 = undefined;
        const got_sfen = try position.getSfen(&buff);
        try testing.expectEqualStrings(sfen, got_sfen);
        try testing.expectEqual(1, position.key_history.items.len);
    }
}
