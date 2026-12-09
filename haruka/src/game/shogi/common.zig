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
};


pub const Piece = packed struct(u5) {
    piece_type: PieceType,
    player: Player,

    pub inline fn noPiece() Piece {
        return Piece{.piece_type = .no_piece, .player = .black};
    }
};


const std = @import("std");
const testing = std.testing;
const print = std.debug.print;


test "player" {
    var player = Player.black;
    try testing.expectEqual(.white, player.opponent());
    player = .white;
    try testing.expectEqual(.black, player.opponent());
}

test "piece" {
    try testing.expectEqual(1, @sizeOf(Piece));
    const piece: Piece = .noPiece();
    try testing.expectEqual(0, @backingInt(piece));
}
