const std = @import("std");
const assert = std.debug.assert;
const EnumArray = std.EnumArray;
const EnumSet = std.EnumSet;

pub const Player = enum(u1) {
    black,
    white,

    pub inline fn opponent(self: Player) Player {
        return @fromBackingInt(@backingInt(self)^1);
    }

    pub inline fn idx(self: Player) u1 {
        return @backingInt(self);
    }
};


pub const PieceType = enum(u4) {
    // unpromoted, hand pieces
    // at the beginning to index hands easily
    gold,
    silver,
    lance,
    knight,
    bishop,
    rook,
    pawn,

    // king
    king,

    // promoted pieces
    p_silver,
    p_lance,
    p_knight,
    p_bishop,
    p_rook,
    p_pawn,

    // last no_piece
    no_piece,


    // constants
    pub const num = 14;
    pub const num_hand = 7;
    pub const max_hand_count = 18;

    pub inline fn idx(self: PieceType) u4 {
        assert(self != .no_piece);
        return @backingInt(self);
    }

    const promotedSet: EnumSet(PieceType) = .initMany(&.{
        .p_silver, .p_lance, .p_knight, .p_bishop, .p_rook, .p_pawn
    });
    pub inline fn isPromoted(self: PieceType) bool {
        assert(self != .no_piece);
        return promotedSet.contains(self);
    }

    const canPromoteSet: EnumSet(PieceType) = .initMany(&.{
        .silver, .lance, .knight, .bishop, .rook, .pawn
    });
    pub inline fn canPromote(self: PieceType) bool {
        return canPromoteSet.contains(self);
    }

    pub inline fn promote(self: PieceType) PieceType {
        assert(self.canPromote()); // disappeart in release fast and small
        return @fromBackingInt(@backingInt(self) + 7);
    }

    pub inline fn unpromote(self: PieceType) PieceType {
        assert(self.isPromoted()); // disappears in release fast and small
        return @fromBackingInt(@backingInt(self) - 7);
    }
};


pub const Piece = packed struct(u5) {
    piece_type: PieceType,
    player: Player,

    pub const no_piece = Piece{.piece_type = .no_piece, .player = .black};

    pub const PieceError = error {
        InvalidChar,
        InvalidPiece
    };
    pub fn toChar(self: Piece) PieceError!u8 {
        var char: u8 = switch (self.piece_type) {
            .gold => 'g',
            .silver => 's',
            .lance => 'l',
            .knight => 'n',
            .bishop => 'b',
            .rook => 'r',
            .pawn => 'p',
            .king => 'k',
            else => return PieceError.InvalidPiece
        };
        if (self.player == .black) char = std.ascii.toUpper(char);
        return char;
    }
    pub fn fromChar(char: u8) PieceError!Piece {
        var player: Player = .white;
        var c = char;
        if (std.ascii.isUpper(char)) {
            player = .black;
            c = std.ascii.toLower(char);
        }
        const pt: PieceType = switch (c) {
            'g' => .gold,
            's' => .silver,
            'l' => .lance,
            'n' => .knight,
            'b' => .bishop,
            'r' => .rook,
            'p' => .pawn,
            'k' => .king,
            else => return PieceError.InvalidChar
        };
        return Piece{.player = player, .piece_type = pt};
    }
};


pub const Bitboard = struct {
    pub const file1: u81 = brk: {
        var bb: u81 = 0;
        for (0..9) |i| {
            bb |= 1 << i * 9;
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


pub const Direction = enum {
    n, ne, e, se, s, sw, w, nw, nne, nnw, sse, ssw,
    no_dir,

    const deltaTable: [12]i6 = .{
        -9, -10, -1, 8, 9, 10, 1, -8, -19, -17, 17, 19
    };
    pub inline fn delta(self: Direction) i6 {
        return deltaTable[@backingInt(self)];
    }

    const forbiddenBBTable = init: {
        var table: [12]u81 = undefined;
        for (&table, 0..) |*el, i| {
            const dir: Direction = @fromBackingInt(i);
            el.* = switch(dir) {
                .e, .ne, .se, .nne, .sse => Bitboard.file9,
                .w, .nw, .sw, .nnw, .ssw => Bitboard.file1,
                .no_dir => unreachable,
                else => 0
            };
        }
        break :init table;
    };
    /// returns the bitboard of the forbidden squares
    /// after making the move
    pub inline fn forbiddenBB(self: Direction) u81 {
        return forbiddenBBTable[@backingInt(self)];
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

    pub const all = std.enums.values(Square)[0..81];

    pub inline fn idx(self: Square) u7 {
        assert(self != .no_sq);
        return @backingInt(self);
    }

    pub inline fn bb(self: Square) u81 {
        assert(self != .no_sq);
        return @as(u81, 1) << @backingInt(self);
    }

    pub inline fn add(self: Square, dir: Direction) Square {
        const sq: i8 = @backingInt(self);
        const r = sq + dir.delta();
        if (r<0 or r>=81) return .no_sq;
        const r_sq: Square = @fromBackingInt(@intCast(r));
        return if (r_sq.bb() & dir.forbiddenBB() == 0) r_sq else .no_sq;
    }

    pub inline fn sub(self: Square, dir: Direction) Square {
        const sq: i8 = @backingInt(self);
        const r = sq - dir.delta();
        if (r<0 or r>=81) return .no_sq;
        const r_sq: Square = @fromBackingInt(@intCast(r));
        return if (r_sq.bb() & dir.forbiddenBB() == 0) r_sq else .no_sq;
    }
};


pub const Move =  packed struct(u16) {
    from: packed union(u7) {
        sq: Square,
        drop: packed struct(u7) {
            pt: PieceType,
            _pad: u3 = undefined,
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
    // test char conversions
    const players = [_]Player{.black, .white};
    for (players) |player| {
        const pts = [_]PieceType{.gold, .silver, .lance, .knight, .bishop, .rook,.pawn, .king};
        for (pts) |pt| {
            const piece: Piece = .{.piece_type = pt, .player = player};
            const char: u8 = try piece.toChar();
            try testing.expectEqual(piece, Piece.fromChar(char));
        }
    }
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
    move.from.drop.pt = .rook; 

    try testing.expectEqual(PieceType.rook, move.fromPt());
}
