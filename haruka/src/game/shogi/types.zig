const std = @import("std");
const assert = std.debug.assert;

pub const Player = enum(u1) {
    black,
    white,

    pub inline fn opponent(self: Player) Player {
        return @fromBackingInt(@backingInt(self)^1);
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

    pub inline fn isPromoted(self: PieceType) bool {
        return @backingInt(self) >= @backingInt(PieceType.p_silver);
    }

    pub inline fn canPromote(self: PieceType) bool {
        return (@backingInt(self) >= @backingInt(PieceType.silver)) and 
               (@backingInt(self) < @backingInt(PieceType.p_silver));
    }

    pub inline fn promote(self: PieceType) PieceType {
        assert(self.canPromote()); // disappeart in release fast and small
        return @fromBackingInt(@backingInt(self) + 6);
    }

    pub inline fn unpromote(self: PieceType) PieceType {
        assert(self.isPromoted()); // disappears in release fast and small
        return @fromBackingInt(@backingInt(self) - 6);
    }
};


pub const Piece = packed struct(u5) {
    piece_type: PieceType,
    player: Player,

    pub inline fn noPiece() Piece {
        return Piece{.piece_type = .no_piece, .player = .black};
    }
};


pub const Bitboard = struct {
    pub const file1: u81 = brk: {
        var bb: u81 = 0;
        for (0..9) |i| {
            bb |= 1 << i*9;
        }
        break :brk bb;
    };
    pub const file9: u81 = file1 << 8;

    pub const b_promzone: u81 = brk: {
        var bb: u81 = 0;
        for (0..27) |i| {
            bb += 1 << i;
        }
        break :brk bb;
    };
    pub const w_promzone: u81 = b_promzone << (9*6);
};


pub const Direction = enum(i6) {
    n = -9,
    ne = -10,
    e = -1,
    se = 8,
    s = 9,
    sw = 10,
    w = 1,
    nw = -8,
    nne = -19,
    nnw = -17,
    sse = 17,
    ssw = 19,

    no_dir = 0,

    /// returns the bitboard of the forbidden squares
    /// after making the move
    pub inline fn forbiddenBB(self: Direction) u81 {
        return switch (self) {
            .e, .ne, .se, .nne, .sse => Bitboard.file9,
            .w, .nw, .sw, .nnw, .ssw => Bitboard.file1,
            .no_dir => unreachable,
            else => 0
        };
    }
};


pub const Square = enum(u7) {
    sq11, sq21, sq31, sq41, sq51, sq61, sq71, sq81, sq91,
    sq12, sq22, sq32, sq42, sq52, sq62, sq72, sq82, sq92,
    sq13, sq23, sq33, sq43, sq53, sq63, sq73, sq83, sq93,
    sq14, sq24, sq34, sq44, sq54, sq64, sq74, sq84, sq94,
    sq15, sq25, sq35, sq45, sq55, sq65, sq75, sq85, sq95,
    sq16, sq26, sq36, sq46, sq56, sq66, sq76, sq86, sq96,
    sq17, sq27, sq37, sq47, sq57, sq67, sq77, sq87, sq97,
    sq18, sq28, sq38, sq48, sq58, sq68, sq78, sq88, sq98,
    sq19, sq29, sq39, sq49, sq59, sq69, sq79, sq89, sq99,

    no_sq,

    pub inline fn bb(self: Square) u81 {
        assert(self != .no_sq);
        return 1 << @backingInt(self);
    }

    pub inline fn add(self: Square, dir: Direction) Square {
        const sq: i8 = @backingInt(self);
        const d: i8 = @backingInt(dir);
        const r = sq + d;
        if (r<0 or r>=81) return .no_sq;
        const r_sq: Square = @fromBackingInt(@intCast(r));
        return if (r_sq.bb() & dir.forbiddenBB() == 0) r_sq else .no_sq;
    }

    pub inline fn sub(self: Square, dir: Direction) Square {
        return self.add(@fromBackingInt(-@backingInt(dir)));
    }
};


pub const Move =  packed struct(u16) {
    from: packed union(u7) {
        sq: Square,
        drop: packed struct(u7) {
            pt: PieceType,
            _pad: u3 = 0,
        }
    },
    drop: bool,
    to_sq: Square,
    promotion: bool,
    
   pub inline fn fromSq(self: Move) Square {
        assert(!self.drop);
        return self.from.sq;
    }

    pub inline fn fromPt(self: Move) PieceType {
        assert(self.drop);
        return self.from.drop.pt;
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

test "squares and directions" {
    try testing.expectEqual(Square.sq55, Square.sq56.add(.n));
    try testing.expectEqual(Square.sq55, Square.sq56.sub(.s));
    try testing.expectEqual(Square.no_sq, Square.sq51.add(.n));
    try testing.expectEqual(Square.no_sq, Square.sq15.add(.e));
    try testing.expectEqual(Square.no_sq, Square.sq59.add(.s));
    try testing.expectEqual(Square.no_sq, Square.sq95.add(.w));
    try testing.expectEqual(Square.no_sq, Square.sq59.add(.sse));
    try testing.expectEqual(Square.no_sq, Square.sq51.add(.nne));
}

test "move" {
    var move: Move = .{
        .drop = false,
        .from = .{ .sq = .sq55 },
        .to_sq = .sq54,
        .promotion = false
    };

    try testing.expectEqual(16, @bitSizeOf(Move));
    try testing.expectEqual(Square.sq55, move.fromSq());

    move.drop = true;
    move.from = .{ .drop = .{.pt = .rook} };

    try testing.expectEqual(PieceType.rook, move.fromPt());
}
