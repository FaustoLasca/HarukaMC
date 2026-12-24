const std = @import("std");
const enums = std.enums;

const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const bitboard = base.bitboard;
const Square = base.Square;
const Move = base.Move;

const attacks = @import("attacks.zig");
const Position = @import("position.zig").Position;

/// size of the move buffers. The most legal moves known in a position are 593
pub const max_moves = 600;

/// fills a move buffer, discarding the illegal moves
pub const MoveList = struct {
    pos: *const Position,
    buff: *[max_moves]Move,
    len: usize = 0,

    inline fn addIfLegal(self: *MoveList, move: Move) void {
        if (!self.pos.isLegal(move)) return;
        self.buff[self.len] = move;
        self.len += 1;
    }

    /// adds the moves of a piece to all the target squares, with and without promotion
    fn splatMoves(
        self: *MoveList,
        comptime player: Player,
        comptime pt: PieceType,
        from: Square,
        targets: u81,
    ) void {
        const prom_zone = comptime bitboard.promZone(player);
        const dead_zone = comptime bitboard.deadZone(player, pt);

        var bb = targets;
        while (bb != 0) {
            const to = bitboard.popLsb(&bb);
            if (comptime pt.canPromote()) {
                if ((from.bb() | to.bb()) & prom_zone != 0) self.addIfLegal(.init(from, to, true));
            }
            if (to.bb() & dead_zone == 0) self.addIfLegal(.init(from, to, false));
        }
    }

    /// adds the board moves of all the pieces of a type
    fn addBoardMoves(
        self: *MoveList,
        comptime player: Player,
        comptime pt: PieceType,
        target: u81,
    ) void {
        var pieces = self.pos.pieces(player, pt);
        while (pieces != 0) {
            const from = bitboard.popLsb(&pieces);
            const bb = attacks.all(player, pt, from, self.pos.allPieces());
            self.splatMoves(player, pt, from, bb & target);
        }
    }

    /// adds the drops of a piece type
    fn addDrops(
        self: *MoveList,
        comptime player: Player,
        comptime pt: PieceType,
        target: u81,
    ) void {
        if (self.pos.hands[player.idx()][pt.idx()] == 0) return;

        var bb = target & ~self.pos.allPieces() & ~comptime bitboard.deadZone(player, pt);
        // pawns can't be dropped on the same file as other pawns
        if (pt == .pawn) bb &= ~self.pos.pawn_files[player.idx()];

        while (bb != 0) self.addIfLegal(.initDrop(pt, bitboard.popLsb(&bb)));
    }

    /// adds all the legal moves of the player, that has to be the side to move
    pub fn addAll(self: *MoveList, comptime player: Player) void {
        const checkers = self.pos.checkers;
        const not_own = ~self.pos.all_pieces_bb[player.idx()];

        // if there is more than one checker, there can only be king moves
        if (@popCount(checkers) < 2) {
            // when in check, the checker has to be captured or blocked
            const target = if (checkers == 0) not_own else blk: {
                const king_sq = self.pos.king_sq[player.idx()];
                break :blk checkers | attacks.betweenBb(king_sq, bitboard.lsb(checkers));
            };

            inline for (comptime enums.values(PieceType)[0..PieceType.num]) |pt| {
                if (pt != .king) self.addBoardMoves(player, pt, target);
            }
            inline for (comptime enums.values(PieceType)[0..PieceType.num_hand]) |pt| {
                self.addDrops(player, pt, target);
            }
        }

        // king moves are separate, as they are not restricted to the target when in check
        self.addBoardMoves(player, .king, not_own);
    }
};
