const std = @import("std");
const assert = std.debug.assert;

pub const Player = enum(u1) {
    black,
    white,

    pub inline fn opponent(self: *const Player) Player {
        return @fromBackingInt(@backingInt(self.*)^1);
    }
};


pub const PieceType = enum(u4) {
    no_piece,

    king,
    gold,
    silver,
    lance,
    knight,
    bishop,
    rook,
    pawn,

    p_silver,
    p_lance,
    p_knight,
    p_bishop,
    p_rook,
    p_pawn,

    pub inline fn isPromoted(self: *const PieceType) bool {
        return @backingInt(self.*) >= @backingInt(PieceType.p_silver);
    }

    pub inline fn canPromote(self: *const PieceType) bool {
        return (@backingInt(self.*) >= @backingInt(PieceType.silver)) and 
               (@backingInt(self.*) < @backingInt(PieceType.p_silver));
    }

    pub inline fn promote(self: *const PieceType) PieceType {
        assert(self.canPromote()); // disappeart in release fast and small
        return @fromBackingInt(@backingInt(self.*) + 6);
    }

    pub inline fn unpromote(self: *const PieceType) PieceType {
        assert(self.isPromoted()); // disappears in release fast and small
        return @fromBackingInt(@backingInt(self.*) - 6);
    }
};


pub const Piece = packed struct(u5) {
    piece_type: PieceType,
    player: Player,

    pub inline fn noPiece() Piece {
        return Piece{.piece_type = .no_piece, .player = .black};
    }
};


const testing = std.testing;
const print = std.debug.print;


test "player" {
    var player = Player.black;
    try testing.expectEqual(.white, player.opponent());
    player = .white;
    try testing.expectEqual(.black, player.opponent());
}

test "piece type" {
    try testing.expect(!PieceType.king.isPromoted());
    try testing.expect(PieceType.pawn.canPromote());
    try testing.expect(!PieceType.gold.canPromote());
    try testing.expect(PieceType.p_silver.isPromoted());
    try testing.expectEqual(PieceType.p_silver, PieceType.silver.promote());
    try testing.expectEqual(PieceType.p_pawn, PieceType.pawn.promote());
    try testing.expectEqual(PieceType.silver, PieceType.p_silver.unpromote());
    try testing.expectEqual(PieceType.pawn, PieceType.p_pawn.unpromote());
}

test "piece" {
    try testing.expectEqual(1, @sizeOf(Piece));
    const piece: Piece = .noPiece();
    try testing.expectEqual(0, @backingInt(piece));
}
