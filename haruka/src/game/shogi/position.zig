const std = @import("std");
const assert = std.debug.assert;
const ArrayList = std.ArrayList;
const Allocator = std.mem.Allocator;

const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const Piece = base.Piece;
const bitboard = base.bitboard;
const Square = base.Square;
const Move = base.Move;

const attacks = @import("attacks.zig");
const movegen = @import("movegen.zig");

/// escape sequences for the terminal, they apply to all the text that comes after them
const ansi = struct {
    const reset = "\x1b[0m";
    const dim = "\x1b[2m";
    // black is cyan, white is red
    const players = [2][]const u8{ "\x1b[36m", "\x1b[31m" };
};

pub const ZobristKey = struct {
    key: u64 = 0,

    // struct with the random key values
    const Values = struct {
        board: [81][2][PieceType.num]u64,
        hand: [2][PieceType.num_hand][PieceType.max_hand_count + 1]u64,
        stm: u64,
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

    // xor is its own inverse, the same function adds and removes an element from the key
    inline fn togglePiece(self: *ZobristKey, piece: Piece, square: Square) void {
        self.key ^= values.board[square.idx()][piece.player.idx()][piece.piece_type.idx()];
    }
    /// count is the number of pieces in hand, without the one being toggled
    inline fn toggleHandPiece(self: *ZobristKey, player: Player, pt: PieceType, count: u8) void {
        self.key ^= values.hand[player.idx()][pt.idx()][count];
    }
    inline fn toggleStm(self: *ZobristKey) void {
        self.key ^= values.stm;
    }
};

/// history of the zobrist keys of a game, used to detect the repetitions
pub const KeyHistory = struct {
    /// number of times a position has to occur for the game to be a draw
    const max_repetitions = 4;
    // the lowest bits of the keys are used to index the counters
    const num_counts = 1 << 14;

    keys: ArrayList(ZobristKey) = .empty,
    // number of keys in the history for each index. Different keys can share a counter, so it's
    // only an upper limit to the repetitions of a key. Allocated when the first key is added
    // (u16 like n_moves, so that a counter can't overflow before the number of moves)
    counts: []u16 = &.{},

    inline fn countIdx(key: ZobristKey) usize {
        return @intCast(key.key % num_counts);
    }

    pub fn deinit(self: *KeyHistory, gpa: Allocator) void {
        self.keys.deinit(gpa);
        gpa.free(self.counts);
    }

    pub fn clone(self: *const KeyHistory, gpa: Allocator) Allocator.Error!KeyHistory {
        var keys = try self.keys.clone(gpa);
        errdefer keys.deinit(gpa);
        return .{ .keys = keys, .counts = try gpa.dupe(u16, self.counts) };
    }

    /// allocates the memory needed to add one key
    pub fn ensureUnusedCapacity(self: *KeyHistory, gpa: Allocator) Allocator.Error!void {
        try self.keys.ensureUnusedCapacity(gpa, 1);
        if (self.counts.len == 0) {
            self.counts = try gpa.alloc(u16, num_counts);
            @memset(self.counts, 0);
        }
    }

    pub fn appendAssumeCapacity(self: *KeyHistory, key: ZobristKey) void {
        self.keys.appendAssumeCapacity(key);
        self.counts[countIdx(key)] += 1;
    }

    /// removes the last keys, retaining the memory
    pub fn shrink(self: *KeyHistory, new_len: usize) void {
        for (self.keys.items[new_len..]) |key| self.counts[countIdx(key)] -= 1;
        self.keys.shrinkRetainingCapacity(new_len);
    }

    pub fn getLast(self: *const KeyHistory) ZobristKey {
        return self.keys.getLast();
    }

    /// checks if the last position has occurred enough times for a draw
    pub fn isRepetition(self: *const KeyHistory) bool {
        const last = self.getLast();
        // the counter is almost always enough to exclude a repetition without a search
        if (self.counts[countIdx(last)] < max_repetitions) return false;

        const keys = self.keys.items;
        var count: u8 = 1;
        // the side to move is part of the key, so only every other key can be equal
        var i = keys.len - 1;
        while (i >= 2) {
            i -= 2;
            if (keys[i].key == last.key) {
                count += 1;
                if (count == max_repetitions) return true;
            }
        }
        return false;
    }
};

pub const Position = struct {
    side_to_move: Player = .black,
    // repetitions are detected when making a move, but the lack of legal moves only when they are
    // generated: use isGameOver to know if the game is over
    game_over: bool = false,
    // null if the game is not over or if it's a draw. Like game_over, it's only up to date after
    // calling isGameOver or legalMoves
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
    // pieces giving check to the side to move
    checkers: u81 = 0,
    // squares from which each piece type of the player would check the opponent's king
    check_squares: [2][PieceType.num]u81 = @splat(@splat(0)),
    // pieces (of both players) that are alone between the player's king and an enemy sliding piece
    blockers: [2]u81 = @splat(0),
    // sliding pieces of the player that have a blocker in front of the opponent's king
    pinners: [2]u81 = @splat(0),
    // squares between the player's king and the enemy sliding pieces aligned with it
    line_of_sight: [2]u81 = @splat(0),

    // legal moves, generated only when they are needed: use legalMoves to get them.
    // only the length is stored, as a slice would point to the old position after a copy
    moves_buff: [movegen.max_moves]Move = undefined,
    // null if the moves of the current position haven't been generated
    moves_len: ?u16 = null,

    // history of zobrist keys, needed to check repetitions
    key_history: KeyHistory = .{},

    pub fn reset(self: *Position) void {
        self.side_to_move = .black;
        self.game_over = false;
        self.winner = null;
        self.n_moves = 0;

        self.board = @splat(Piece.no_piece);
        self.hands = @splat(@splat(0));
        self.king_sq = @splat(.no_sq);

        self.all_pieces_bb = @splat(0);
        self.pieces_bb = @splat(@splat(0));
        self.pawn_files = @splat(0);

        self.checkers = 0;
        self.check_squares = @splat(@splat(0));
        self.blockers = @splat(0);
        self.pinners = @splat(0);
        self.line_of_sight = @splat(0);

        self.clearMoves();

        self.key_history.shrink(0);
    }

    pub fn deinit(self: *Position, gpa: Allocator) void {
        self.key_history.deinit(gpa);
    }

    pub fn clone(self: *const Position, gpa: Allocator) Allocator.Error!Position {
        var pos = self.*;
        pos.key_history = try self.key_history.clone(gpa);
        return pos;
    }

    /// restores from a previous position, retaining the key_history memory.
    /// self has to come from pos: a clone of it, with any number of moves made after
    pub fn restoreFromPrevious(self: *Position, pos: *const Position) void {
        // keep the current key_history
        var history = self.key_history;
        const len = pos.key_history.keys.items.len;
        assert(len > 0 and history.keys.items.len >= len);
        assert(history.keys.items[len - 1].key == pos.key_history.getLast().key);
        // the first part of the history is in common, shrink it to the correct length
        history.shrink(len);
        // copy the struct and restore the key_history
        self.* = pos.*;
        self.key_history = history;
    }

    inline fn addPiece(self: *Position, piece: Piece, square: Square) void {
        // update mailbox
        self.board[square.idx()] = piece;
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb[piece.player.idx()] |= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] |= bb;
    }
    inline fn removePiece(self: *Position, square: Square) void {
        const piece = self.board[square.idx()];
        // update mailbox
        self.board[square.idx()] = .no_piece;
        // update bboxes
        const bb = square.bb();
        self.all_pieces_bb[piece.player.idx()] ^= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] ^= bb;
    }
    inline fn movePiece(self: *Position, from: Square, to: Square) void {
        const piece = self.board[from.idx()];
        // update mailbox
        self.board[from.idx()] = .no_piece;
        self.board[to.idx()] = piece;
        // update bitboards
        const bb = from.bb() | to.bb();
        self.all_pieces_bb[piece.player.idx()] ^= bb;
        self.pieces_bb[piece.player.idx()][piece.piece_type.idx()] ^= bb;
    }

    inline fn addHandPiece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] += 1;
    }
    inline fn removeHandPiece(self: *Position, player: Player, pt: PieceType) void {
        self.hands[player.idx()][pt.idx()] -= 1;
    }

    pub inline fn allPieces(self: *const Position) u81 {
        return self.all_pieces_bb[0] | self.all_pieces_bb[1];
    }

    pub inline fn pieces(self: *const Position, player: Player, pt: PieceType) u81 {
        return self.pieces_bb[player.idx()][pt.idx()];
    }

    /// returns the pieces of both players that attack the square
    pub fn attackersTo(self: *const Position, sq: Square, occupied: u81) u81 {
        // the attacks are generated starting from the target square, so the player of the attacks
        // is the opposite of the player of the pieces.
        // pieces that share the same movement are grouped together
        const kings = self.pieces(.black, .king) | self.pieces(.white, .king);
        const p_bishops = self.pieces(.black, .p_bishop) | self.pieces(.white, .p_bishop);
        const p_rooks = self.pieces(.black, .p_rook) | self.pieces(.white, .p_rook);
        const bishops = self.pieces(.black, .bishop) | self.pieces(.white, .bishop) | p_bishops;
        const rooks = self.pieces(.black, .rook) | self.pieces(.white, .rook) | p_rooks;

        // the non sliding attacks of promoted bishops and rooks are included in the king ones:
        // the squares in excess are the ones they already attack by sliding
        var bb = attacks.step(.black, .king, sq) & (kings | p_bishops | p_rooks);
        bb |= attacks.sliding(.black, .bishop, sq, occupied) & bishops;
        bb |= attacks.sliding(.black, .rook, sq, occupied) & rooks;

        inline for (comptime std.enums.values(Player)) |player| {
            const enemy = comptime player.opponent();
            const golds = self.pieces(player, .gold) | self.pieces(player, .p_silver) |
                self.pieces(player, .p_lance) | self.pieces(player, .p_knight) |
                self.pieces(player, .p_pawn);
            bb |= attacks.step(enemy, .gold, sq) & golds;
            bb |= attacks.step(enemy, .silver, sq) & self.pieces(player, .silver);
            bb |= attacks.step(enemy, .knight, sq) & self.pieces(player, .knight);
            bb |= attacks.step(enemy, .pawn, sq) & self.pieces(player, .pawn);
            bb |= attacks.sliding(enemy, .lance, sq, occupied) & self.pieces(player, .lance);
        }

        return bb & occupied;
    }

    fn updateLineOfSight(self: *Position, comptime player: Player) void {
        const enemy = comptime player.opponent();
        const king_sq = self.king_sq[player.idx()];

        // enemy sliding pieces that would attack the king on an empty board
        var snipers = attacks.sliding(player, .lance, king_sq, 0) & self.pieces(enemy, .lance);
        snipers |= attacks.sliding(player, .bishop, king_sq, 0) &
            (self.pieces(enemy, .bishop) | self.pieces(enemy, .p_bishop));
        snipers |= attacks.sliding(player, .rook, king_sq, 0) &
            (self.pieces(enemy, .rook) | self.pieces(enemy, .p_rook));

        var line_of_sight: u81 = 0;
        var blockers: u81 = 0;
        var pinners: u81 = 0;
        while (snipers != 0) {
            const sniper = bitboard.popLsb(&snipers);
            const between = attacks.betweenBb(sniper, king_sq);
            line_of_sight |= between;

            const pieces_between = between & self.allPieces();
            if (bitboard.oneBit(pieces_between)) {
                blockers |= pieces_between;
                pinners |= sniper.bb();
            }
        }
        self.line_of_sight[player.idx()] = line_of_sight;
        self.blockers[player.idx()] = blockers;
        self.pinners[enemy.idx()] = pinners;
    }

    // the squares from which a piece attacks the king are the ones that the same piece of the
    // opponent would attack from the king's square
    fn computeStepCheckSquares(self: *Position, comptime player: Player) void {
        const king_sq = self.king_sq[player.opponent().idx()];
        const check_squares = &self.check_squares[player.idx()];
        inline for (comptime std.enums.values(PieceType)[0..PieceType.num]) |pt| {
            // the king can't give check
            if (comptime pt == .king or pt.isSliding()) continue;
            check_squares[pt.idx()] =
                attacks.step(comptime player.opponent(), pt, king_sq);
        }
    }
    fn computeSlidingCheckSquares(self: *Position, comptime player: Player) void {
        const enemy = comptime player.opponent();
        const king_sq = self.king_sq[enemy.idx()];
        const check_squares = &self.check_squares[player.idx()];
        const occupied = self.allPieces();

        const bishop = attacks.sliding(enemy, .bishop, king_sq, occupied);
        const rook = attacks.sliding(enemy, .rook, king_sq, occupied);
        check_squares[PieceType.lance.idx()] =
            attacks.sliding(enemy, .lance, king_sq, occupied);
        check_squares[PieceType.bishop.idx()] = bishop;
        check_squares[PieceType.rook.idx()] = rook;
        check_squares[PieceType.p_bishop.idx()] =
            bishop | attacks.step(enemy, .p_bishop, king_sq);
        check_squares[PieceType.p_rook.idx()] =
            rook | attacks.step(enemy, .p_rook, king_sq);
    }

    fn computeCheckers(self: *Position) void {
        const king_sq = self.king_sq[self.side_to_move.idx()];
        self.checkers = self.attackersTo(king_sq, self.allPieces()) &
            self.all_pieces_bb[self.side_to_move.opponent().idx()];
    }

    /// computes from scratch all the data that makeMove updates incrementally
    fn computeEfficiencyData(self: *Position) void {
        self.computeCheckers();
        inline for (comptime std.enums.values(Player)) |player| {
            self.updateLineOfSight(player);
            self.computeStepCheckSquares(player);
            self.computeSlidingCheckSquares(player);
        }
    }

    /// what changed on the board with a move, needed to update the efficiency data
    const BoardChange = struct {
        // squares that could have changed occupation
        squares: u81,
        king_moved: bool = false,
        sliding_moved: bool = false,
        sliding_captured: bool = false,
    };

    /// makes a move, the move has to be legal.
    /// if the allocation fails the position is left unchanged
    pub fn makeMove(self: *Position, gpa: Allocator, move: Move) Allocator.Error!void {
        try self.key_history.ensureUnusedCapacity(gpa);

        // this needs the information from before the move
        const is_check = self.givesCheck(move);

        var key = self.key_history.getLast();
        const change = if (move.drop)
            self.applyDrop(move, &key)
        else
            self.applyBoardMove(move, &key);
        key.toggleStm();
        self.key_history.appendAssumeCapacity(key);

        switch (self.side_to_move) {
            inline else => |player| self.updateEfficiencyData(player, change),
        }

        self.side_to_move = self.side_to_move.opponent();
        self.n_moves += 1;
        if (is_check) self.computeCheckers() else self.checkers = 0;

        self.winner = null;
        self.game_over = self.key_history.isRepetition();
        self.clearMoves();
    }

    inline fn applyDrop(self: *Position, move: Move, key: *ZobristKey) BoardChange {
        const player = self.side_to_move;
        const pt = move.fromPt();
        const to = move.to_sq;
        const piece: Piece = .{ .piece_type = pt, .player = player };

        self.removeHandPiece(player, pt);
        self.addPiece(piece, to);
        if (pt == .pawn) self.pawn_files[player.idx()] |= to.fileBb();

        key.toggleHandPiece(player, pt, self.hands[player.idx()][pt.idx()]);
        key.togglePiece(piece, to);

        return .{ .squares = to.bb(), .sliding_moved = pt.isSliding() };
    }

    inline fn applyBoardMove(self: *Position, move: Move, key: *ZobristKey) BoardChange {
        const player = self.side_to_move;
        const from = move.fromSq();
        const to = move.to_sq;
        var piece = self.board[from.idx()];
        var change: BoardChange = .{
            .squares = from.bb() | to.bb(),
            .king_moved = piece.piece_type == .king,
            // a promoting lance stops sliding, so the type before the promotion is needed
            .sliding_moved = piece.piece_type.isSliding(),
        };
        key.togglePiece(piece, from);

        const captured = self.board[to.idx()];
        if (captured != Piece.no_piece) {
            const pt = captured.piece_type;
            // captured pieces go to the hand unpromoted
            const hand_pt = if (pt.isPromoted()) pt.unpromote() else pt;
            key.togglePiece(captured, to);
            key.toggleHandPiece(player, hand_pt, self.hands[player.idx()][hand_pt.idx()]);
            self.removePiece(to);
            self.addHandPiece(player, hand_pt);
            if (pt == .pawn) self.pawn_files[player.opponent().idx()] &= ~to.fileBb();
            change.sliding_captured = pt.isSliding();
        }

        if (move.promotion) {
            // pawns can be dropped on the same file of a promoted pawn
            if (piece.piece_type == .pawn) self.pawn_files[player.idx()] &= ~to.fileBb();
            piece.piece_type = piece.piece_type.promote();
            self.removePiece(from);
            self.addPiece(piece, to);
        } else self.movePiece(from, to);
        key.togglePiece(piece, to);

        if (change.king_moved) self.king_sq[player.idx()] = to;
        return change;
    }

    /// updates the efficiency data (except the checkers) after a move of the player
    fn updateEfficiencyData(self: *Position, comptime player: Player, change: BoardChange) void {
        const enemy = comptime player.opponent();
        const squares = change.squares;
        const king_moved = change.king_moved;

        // the line of sight of a king changes when the king itself moves, when an enemy sliding
        // piece is moved, dropped or captured, or when a piece enters or leaves it
        if (change.sliding_moved or self.line_of_sight[enemy.idx()] & squares != 0)
            self.updateLineOfSight(enemy);
        if (king_moved or change.sliding_captured or
            self.line_of_sight[player.idx()] & squares != 0)
            self.updateLineOfSight(player);

        // the check squares change when the king they refer to moves, the sliding ones also when a
        // piece enters or leaves them
        if (king_moved) self.computeStepCheckSquares(enemy);
        if (self.slidingCheckSquares(player) & squares != 0)
            self.computeSlidingCheckSquares(player);
        if (king_moved or self.slidingCheckSquares(enemy) & squares != 0)
            self.computeSlidingCheckSquares(enemy);
    }

    inline fn slidingCheckSquares(self: *const Position, player: Player) u81 {
        const check_squares = &self.check_squares[player.idx()];
        // the lance squares are included in the rook ones
        return check_squares[PieceType.bishop.idx()] | check_squares[PieceType.rook.idx()];
    }

    inline fn givesCheck(self: *const Position, move: Move) bool {
        const player = self.side_to_move;
        const enemy = player.opponent();
        const to_bb = move.to_sq.bb();
        var pt = if (move.drop) move.fromPt() else self.board[move.fromSq().idx()].piece_type;
        if (move.promotion) pt = pt.promote();

        // direct check
        if (self.check_squares[player.idx()][pt.idx()] & to_bb != 0) return true;
        // discovered check
        if (move.drop or self.blockers[enemy.idx()] & move.fromSq().bb() == 0) {
            return false;
        } else return attacks.lineBb(move.fromSq(), self.king_sq[enemy.idx()]) & to_bb == 0;
    }

    /// checks if a move leaves the king in check or is a checkmate by pawn drop.
    /// everything else is assumed to be correct, as it's guaranteed by the move generation
    pub fn isLegal(self: *const Position, move: Move) bool {
        const player = self.side_to_move;
        if (move.drop) {
            if (move.fromPt() != .pawn) return true;
            // only pawns dropped in front of the king give check
            if (move.to_sq.add(player.forward()) != self.king_sq[player.opponent().idx()])
                return true;
            return !self.isPawnDropMate(move.to_sq);
        }

        const from = move.fromSq();
        const king_sq = self.king_sq[player.idx()];
        // the king can't move to an attacked square.
        // it's removed from its square, as it doesn't block attacks to the squares behind it
        if (from == king_sq) {
            const attackers = self.attackersTo(move.to_sq, self.allPieces() ^ from.bb());
            return attackers & self.all_pieces_bb[player.opponent().idx()] == 0;
        }
        // a blocker has to stay on the same line wrt the king
        if (self.blockers[player.idx()] & from.bb() != 0)
            return attacks.lineBb(from, king_sq) & move.to_sq.bb() != 0;

        return true;
    }

    /// checks if a pawn dropped by the side to move in front of the enemy king is a checkmate.
    /// the check can't be blocked, so either the pawn is captured or the king has to move
    fn isPawnDropMate(self: *const Position, square: Square) bool {
        const player = self.side_to_move;
        const own_pieces = self.all_pieces_bb[player.idx()];
        const enemy_pieces = self.all_pieces_bb[player.opponent().idx()];
        const enemy_king = self.king_sq[player.opponent().idx()];
        const occupied = self.allPieces() | square.bb();

        // captures by other pieces, a blocker can capture only from the line of the pawn
        var capturers = self.attackersTo(square, occupied) & enemy_pieces & ~enemy_king.bb();
        while (capturers != 0) {
            const from = bitboard.popLsb(&capturers);
            if (self.blockers[player.opponent().idx()] & from.bb() == 0) return false;
            if (attacks.lineBb(from, enemy_king) & square.bb() != 0) return false;
        }

        // king moves, including the capture of the pawn
        var king_moves = attacks.step(.black, .king, enemy_king) & ~enemy_pieces;
        while (king_moves != 0) {
            const to = bitboard.popLsb(&king_moves);
            const attackers = self.attackersTo(to, occupied ^ enemy_king.bb());
            if (attackers & own_pieces == 0) return false;
        }
        return true;
    }

    /// returns the legal moves, generating them only the first time they are needed.
    /// the slice is empty if and only if the game is over.
    /// it points inside the position, so it's only valid until the position changes
    pub fn legalMoves(self: *Position) []const Move {
        if (self.moves_len == null) self.generateMoves();
        return self.moves_buff[0..self.moves_len.?];
    }

    /// fills the buffer with all the legal moves and updates the result of the game
    fn generateMoves(self: *Position) void {
        // the game can already be over by repetition
        if (self.game_over) {
            self.moves_len = 0;
            return;
        }
        var list: movegen.MoveList = .{ .pos = self, .buff = &self.moves_buff };
        switch (self.side_to_move) {
            inline else => |player| list.addAll(player),
        }
        self.moves_len = @intCast(list.len);
        // a player without legal moves loses
        if (list.len == 0) {
            self.game_over = true;
            self.winner = self.side_to_move.opponent();
        }
    }

    /// has to be called every time the position changes
    inline fn clearMoves(self: *Position) void {
        // in safe builds this overwrites the buffer, so that the use of an old slice is noticed
        self.moves_buff = undefined;
        self.moves_len = null;
    }

    /// the moves generated to check this are kept for legalMoves
    pub fn isGameOver(self: *Position) bool {
        return self.legalMoves().len == 0;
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
        return ZobristKey{ .key = key };
    }

    pub const SfenError = error{
        MissingField,
        InvalidBoard,
        InvalidStm,
        InvalidHands,
        InvalidNMoves,
    };
    pub const start_sfen = "lnsgkgsnl/1r5b1/ppppppppp/9/9/9/PPPPPPPPP/1B5R1/LNSGKGSNL b - 1";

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
                    self.addPiece(piece, sq);
                    if (piece.piece_type == .king) self.king_sq[piece.player.idx()] = sq;
                    if (piece.piece_type == .pawn)
                        self.pawn_files[piece.player.idx()] |= sq.fileBb();
                    file_n -|= 1;
                }
            }
            rank_n += 1;
        }
        // both kings are always needed
        for (std.enums.values(Player)) |player| {
            if (!bitboard.oneBit(self.pieces(player, .king))) return SfenError.InvalidBoard;
        }

        // set the stm
        if (stm.len != 1) return SfenError.InvalidStm;
        self.side_to_move = switch (stm[0]) {
            'b' => .black,
            'w' => .white,
            else => return SfenError.InvalidStm,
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

        self.computeEfficiencyData();

        // add the first element to the key_history with the positoin's computed key
        try self.key_history.ensureUnusedCapacity(gpa);
        self.key_history.appendAssumeCapacity(self.computeKey());
    }

    /// fills the buffer with the position's sfen, return the sfen's slice
    pub fn getSfen(self: *const Position, buff: []u8) Piece.Error![]const u8 {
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
                if (piece == Piece.no_piece) empty += 1 else {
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
        const pt_order = [_]PieceType{ .rook, .bishop, .gold, .silver, .knight, .lance, .pawn };
        for (self.hands, 0..) |hand, pl_idx| {
            for (pt_order) |pt| {
                const count = hand[pt.idx()];
                total_count += count;
                const piece = Piece{
                    .player = @fromBackingInt(@intCast(pl_idx)),
                    .piece_type = pt,
                };
                if (count > 1) i += std.fmt.printInt(buff[i..], count, 10, .lower, .{});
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

    /// prints the board with the names of files and ranks, and the hands with the letters used to
    /// drop the pieces. It's called by print("{f}", .{&pos})
    pub fn format(self: *const Position, w: *std.Io.Writer) std.Io.Writer.Error!void {
        // the board is seen from black's side, each hand is on the side of its player
        try self.formatHand(w, .white);
        // these digits are as wide as the kanji. Two characters are about as wide as a line is tall,
        // so without spaces between the pieces the board is square
        try w.writeAll("\n９８７６５４３２１\n");
        for (0..9) |rank| {
            for (0..9) |i| {
                const file = 8 - i;
                const piece = self.board[rank * 9 + file];
                const color = if (piece == Piece.no_piece)
                    ansi.dim
                else
                    ansi.players[piece.player.idx()];
                try w.print("{s}{s}{s}", .{ color, piece.piece_type.kanji(), ansi.reset });
            }
            try w.print(" {c}\n", .{"abcdefghi"[rank]});
        }
        try self.formatHand(w, .black);

        // a mate is only known after calling isGameOver, which can't be done from here
        if (self.game_over) return;
        const color = ansi.players[self.side_to_move.idx()];
        try w.print("\n{s}{t}{s} to move", .{ color, self.side_to_move, ansi.reset });
        if (self.checkers != 0) try w.writeAll(" (in check)");
    }

    /// prints the pieces in hand with their letter and count: "black: 角B 歩P×3"
    fn formatHand(self: *const Position, w: *std.Io.Writer, player: Player) std.Io.Writer.Error!void {
        const color = ansi.players[player.idx()];
        try w.print("{s}{t}{s}:", .{ color, player, ansi.reset });
        for (self.hands[player.idx()], 0..) |count, i| {
            if (count == 0) continue;
            const pt: PieceType = @fromBackingInt(@intCast(i));
            // drops are written with an uppercase letter for both players
            const piece: Piece = .{ .piece_type = pt, .player = .black };
            // only hand pieces are here, they always have a char
            const char = piece.toChar() catch unreachable;
            try w.print(" {s}{s}{s}{c}", .{ color, pt.kanji(), ansi.reset, char });
            if (count > 1) try w.print("×{d}", .{count});
        }
    }

    // game independent names

    /// sets the initial position of the game
    pub fn setStart(self: *Position, gpa: Allocator) Allocator.Error!void {
        self.setSfen(gpa, start_sfen) catch |err| switch (err) {
            error.OutOfMemory => |e| return e,
            // the start sfen is always valid
            else => unreachable,
        };
    }
    pub const setString = setSfen;
    pub const getString = getSfen;
};

const testing = std.testing;
const print = std.debug.print;

test "position" {
    print("@sizeOf(Position): {}\n", .{@sizeOf(Position)});

    const allocator = testing.allocator;

    var position: Position = .{};
    defer position.deinit(allocator);
    const sfens = [_][]const u8{
        "lnsgk2nl/1r4gs1/p1pppp1pp/1p4p2/7P1/2P6/PP1PPPP1P/1SG4R1/LN2KGSNL b Bb 56",
        "lnsgkgsnl/1r5b1/ppppppppp/9/9/2P6/PP1PPPPPP/1B5R1/LNSGKGSNL w - 2",
        "l3+Pg1nl/1+R+P1gsk2/p2psp1pp/4p1pl1/3+bS1n2/2p2B3/P3PPPPP/5GKS1/7NL w RN2Pg 70",
    };
    for (sfens) |sfen| {
        try position.setSfen(allocator, sfen);
        var buff: [256]u8 = undefined;
        const got_sfen = try position.getSfen(&buff);
        try testing.expectEqualStrings(sfen, got_sfen);
        try testing.expectEqual(1, position.key_history.keys.items.len);
    }
}

test "hand counts and invalid sfens" {
    const allocator = testing.allocator;
    var position: Position = .{};
    defer position.deinit(allocator);

    // counts with two digits
    const sfen = "4k4/9/9/9/9/9/9/9/4K4 b 2R10P2b4g8p 1";
    var buff: [256]u8 = undefined;
    try position.setSfen(allocator, sfen);
    try testing.expectEqualStrings(sfen, try position.getSfen(&buff));

    // missing king
    const no_king = "9/9/9/9/9/9/9/9/4K4 b - 1";
    try testing.expectError(error.InvalidBoard, position.setSfen(allocator, no_king));
}

test "format" {
    const allocator = testing.allocator;
    var position: Position = .{};
    defer position.deinit(allocator);
    var buff: [4096]u8 = undefined;

    // from the top left corner, white's rook is before the bishop and black's rook is after it
    try position.setStart(allocator);
    var text = try std.fmt.bufPrint(&buff, "{f}", .{&position});
    const rook = PieceType.rook.kanji();
    const bishop = PieceType.bishop.kanji();
    try testing.expect(std.mem.indexOf(u8, text, rook).? < std.mem.indexOf(u8, text, bishop).?);
    try testing.expect(
        std.mem.lastIndexOf(u8, text, bishop).? < std.mem.lastIndexOf(u8, text, rook).?,
    );
    try testing.expectEqual(18, std.mem.count(u8, text, PieceType.pawn.kanji()));

    // hands and check
    try position.setSfen(allocator, "4k4/9/9/9/9/9/9/4r4/4K4 b G12P2b 1");
    text = try std.fmt.bufPrint(&buff, "{f}", .{&position});
    for ([_][]const u8{ "G", "P×12", "B×2", "in check" }) |str|
        try testing.expect(std.mem.indexOf(u8, text, str) != null);
}

test "clone and restore" {
    const allocator = testing.allocator;
    var root: Position = .{};
    defer root.deinit(allocator);
    try root.setStart(allocator);
    try root.makeMove(allocator, try .fromString("7g7f"));

    var position = try root.clone(allocator);
    defer position.deinit(allocator);
    try testing.expect(root.key_history.keys.items.ptr != position.key_history.keys.items.ptr);

    for ([_][]const u8{ "3c3d", "8h2b+", "3a2b", "B*5e" }) |move|
        try position.makeMove(allocator, try .fromString(move));
    var buff: [256]u8 = undefined;
    const expected = "lnsgkg1nl/1r5s1/pppppp1pp/6p2/4B4/2P6/PP1PPPPPP/7R1/LNSGKGSNL w b 6";
    try testing.expectEqualStrings(expected, try position.getSfen(&buff));

    // the memory of the history has to be reused
    const history_ptr = position.key_history.keys.items.ptr;
    position.restoreFromPrevious(&root);
    try testing.expectEqual(history_ptr, position.key_history.keys.items.ptr);
    try testing.expectEqualDeep(root.key_history, position.key_history);
    inline for (comptime std.meta.fieldNames(Position)) |name| {
        // the unused part of the move buffer is undefined, so it can't be compared
        if (comptime std.mem.eql(u8, name, "key_history") or
            std.mem.eql(u8, name, "moves_buff")) continue;
        try testing.expectEqualDeep(@field(root, name), @field(position, name));
    }
}

test "legal moves of a clone" {
    const allocator = testing.allocator;
    var root: Position = .{};
    defer root.deinit(allocator);
    try root.setStart(allocator);
    const root_moves = root.legalMoves();

    // the clone has its own copy of the moves
    var position = try root.clone(allocator);
    defer position.deinit(allocator);
    const moves = position.legalMoves();
    try testing.expect(moves.ptr != root_moves.ptr);
    try testing.expectEqualSlices(u16, @ptrCast(root_moves), @ptrCast(moves));

    // changing the clone doesn't change the moves of the root
    const first_move = root_moves[0];
    try position.makeMove(allocator, first_move);
    try testing.expect(!position.isGameOver());
    try testing.expectEqual(30, root.legalMoves().len);
    try testing.expect(root.legalMoves()[0] == first_move);
}

test "incremental updates" {
    // play random games and compare the incremental data with the one computed from scratch
    const allocator = testing.allocator;
    var default_prng: std.Random.DefaultPrng = .init(0);
    const prng = default_prng.random();

    var position: Position = .{};
    defer position.deinit(allocator);
    var recomputed: Position = .{};
    defer recomputed.deinit(allocator);

    for (0..20) |_| {
        try position.setStart(allocator);
        while (!position.isGameOver() and position.n_moves < 1000) {
            const moves = position.legalMoves();
            try position.makeMove(allocator, moves[prng.uintLessThan(usize, moves.len)]);

            // setSfen computes everything from scratch
            var buff: [256]u8 = undefined;
            try recomputed.setSfen(allocator, try position.getSfen(&buff));
            inline for (comptime std.meta.fieldNames(Position)) |name| {
                // the history and the results that depend on it are not in the sfen, the moves are
                // generated only when they are needed
                if (comptime std.mem.eql(u8, name, "key_history") or
                    std.mem.eql(u8, name, "game_over") or
                    std.mem.eql(u8, name, "moves_buff") or
                    std.mem.eql(u8, name, "moves_len")) continue;
                try testing.expectEqualDeep(@field(recomputed, name), @field(position, name));
            }
            const key = recomputed.key_history.getLast();
            try testing.expectEqual(key, position.key_history.getLast());
        }
    }
}

test "repetition" {
    const allocator = testing.allocator;
    var position: Position = .{};
    defer position.deinit(allocator);
    try position.setStart(allocator);

    // the starting position occurs for the fourth time at the end of the third cycle
    for (0..3) |_| {
        for ([_][]const u8{ "2h3h", "8b7b", "3h2h", "7b8b" }) |move| {
            try testing.expect(!position.isGameOver());
            try position.makeMove(allocator, try .fromString(move));
        }
    }
    try testing.expect(position.isGameOver());
    try testing.expectEqual(null, position.winner);
}

test "end of the game" {
    const allocator = testing.allocator;
    var position: Position = .{};
    defer position.deinit(allocator);

    const cases = [_]struct { []const u8, ?Player }{
        // checkmate by a gold protected by a pawn
        .{ "4k4/4G4/4P4/9/9/9/9/9/4K4 w - 1", .black },
        // the gold is not protected
        .{ "4k4/4G4/9/9/9/9/9/9/4K4 w - 1", null },
        // no check, but there are no legal moves: the player loses
        .{ "8k/6G2/7G1/9/9/9/9/9/4K4 w - 1", .black },
    };
    for (cases) |case| {
        try position.setSfen(allocator, case[0]);
        try testing.expectEqual(case[1] != null, position.isGameOver());
        try testing.expectEqual(case[1], position.winner);
    }
}

test "pawn drop mate" {
    const allocator = testing.allocator;
    var position: Position = .{};
    defer position.deinit(allocator);

    // is P*1b legal?
    const cases = [_]struct { []const u8, bool }{
        // the king can't move and nothing can capture the pawn
        .{ "7nk/9/7G1/9/9/9/9/9/4K4 b P 1", false },
        // the king can move to 2a
        .{ "8k/9/7G1/9/9/9/9/9/4K4 b P 1", true },
        // the king can capture the pawn
        .{ "7nk/7s1/9/9/9/9/9/9/4K4 b P 1", true },
        // the rook can capture the pawn
        .{ "7nk/1r7/7G1/9/9/9/9/9/4K4 b P 1", true },
        // the gold can capture the pawn, unless it's pinned by the bishop
        .{ "7nk/7g1/7G1/9/9/9/9/9/4K4 b P 1", true },
        .{ "7nk/7g1/7G1/9/4B4/9/9/9/4K4 b P 1", false },
        // the rook is pinned by the lance, but it can capture on the same file
        .{ "7nk/9/7G1/9/9/9/9/8r/4K3L b P 1", true },
    };
    for (cases) |case| {
        try position.setSfen(allocator, case[0]);
        const moves = position.legalMoves();
        const drop: Move = .initDrop(.pawn, .sq12);
        try testing.expectEqual(case[1], std.mem.indexOfScalar(Move, moves, drop) != null);
    }
}
