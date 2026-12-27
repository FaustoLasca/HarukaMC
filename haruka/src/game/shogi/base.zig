const std = @import("std");
const assert = std.debug.assert;
const EnumArray = std.EnumArray;
const EnumSet = std.EnumSet;

pub const Player = enum(u1) {
    black,
    white,

    pub inline fn opponent(self: Player) Player {
        return @fromBackingInt(@backingInt(self) ^ 1);
    }

    pub inline fn idx(self: Player) u1 {
        return @backingInt(self);
    }

    /// direction the player's pawns move to
    pub inline fn forward(self: Player) Direction {
        return if (self == .black) .n else .s;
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

    const promoted_set: EnumSet(PieceType) = .initMany(&.{
        .p_silver, .p_lance, .p_knight, .p_bishop, .p_rook, .p_pawn,
    });
    pub inline fn isPromoted(self: PieceType) bool {
        assert(self != .no_piece);
        return promoted_set.contains(self);
    }

    const can_promote_set: EnumSet(PieceType) = .initMany(&.{
        .silver, .lance, .knight, .bishop, .rook, .pawn,
    });
    pub inline fn canPromote(self: PieceType) bool {
        return can_promote_set.contains(self);
    }

    const sliding_set: EnumSet(PieceType) = .initMany(&.{
        .lance, .bishop, .rook, .p_bishop, .p_rook,
    });
    pub inline fn isSliding(self: PieceType) bool {
        return sliding_set.contains(self);
    }

    pub inline fn promote(self: PieceType) PieceType {
        assert(self.canPromote()); // disappeart in release fast and small
        return @fromBackingInt(@backingInt(self) + 7);
    }

    pub inline fn unpromote(self: PieceType) PieceType {
        assert(self.isPromoted()); // disappears in release fast and small
        return @fromBackingInt(@backingInt(self) - 7);
    }

    /// returns the symbol of the piece, or a dot for no_piece. All of them take the space of two
    /// normal characters in a terminal
    pub fn kanji(self: PieceType) []const u8 {
        return switch (self) {
            .gold => "金",
            .silver => "銀",
            .lance => "香",
            .knight => "桂",
            .bishop => "角",
            .rook => "飛",
            .pawn => "歩",
            .king => "玉",
            .p_silver => "全",
            .p_lance => "杏",
            .p_knight => "圭",
            .p_bishop => "馬",
            .p_rook => "龍",
            .p_pawn => "と",
            .no_piece => "・",
        };
    }
};

pub const Piece = packed struct(u5) {
    piece_type: PieceType,
    player: Player,

    pub const no_piece = Piece{ .piece_type = .no_piece, .player = .black };

    pub const Error = error{ InvalidChar, InvalidPiece };
    pub fn toChar(self: Piece) Error!u8 {
        var char: u8 = switch (self.piece_type) {
            .gold => 'g',
            .silver => 's',
            .lance => 'l',
            .knight => 'n',
            .bishop => 'b',
            .rook => 'r',
            .pawn => 'p',
            .king => 'k',
            else => return Error.InvalidPiece,
        };
        if (self.player == .black) char = std.ascii.toUpper(char);
        return char;
    }
    pub fn fromChar(char: u8) Error!Piece {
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
            else => return Error.InvalidChar,
        };
        return Piece{ .player = player, .piece_type = pt };
    }
};

pub const bitboard = struct {
    pub const file1: u81 = brk: {
        var bb: u81 = 0;
        for (0..9) |i| {
            bb |= 1 << i * 9;
        }
        break :brk bb;
    };
    pub const file9: u81 = file1 << 8;

    pub const b_prom_zone: u81 = brk: {
        var bb: u81 = 0;
        for (0..27) |i| {
            bb += 1 << i;
        }
        break :brk bb;
    };
    pub const w_prom_zone: u81 = b_prom_zone << (9 * 6);

    pub inline fn promZone(player: Player) u81 {
        return if (player == .black) b_prom_zone else w_prom_zone;
    }

    /// returns the squares from which the unpromoted piece could never move again,
    /// it can't be dropped there and it can only move there by promoting
    pub inline fn deadZone(comptime player: Player, comptime pt: PieceType) u81 {
        const n_ranks = switch (pt) {
            .pawn, .lance => 1,
            .knight => 2,
            else => return 0,
        };
        const b_zone: u81 = (1 << 9 * n_ranks) - 1;
        return if (player == .black) b_zone else b_zone << (9 * (9 - n_ranks));
    }

    pub inline fn oneBit(bb: u81) bool {
        return @popCount(bb) == 1;
    }

    pub inline fn lsb(bb: u81) Square {
        assert(bb != 0);
        return @fromBackingInt(@ctz(bb));
    }

    pub inline fn popLsb(bb: *u81) Square {
        const sq = lsb(bb.*);
        bb.* &= bb.* - 1;
        return sq;
    }
};

pub const Direction = enum {
    // zig fmt: off
    n, ne, e, se, s, sw, w, nw, nne, nnw, sse, ssw,
    // zig fmt: on
    no_dir,

    const delta_table: [12]i6 = .{ -9, -10, -1, 8, 9, 10, 1, -8, -19, -17, 17, 19 };
    pub inline fn delta(self: Direction) i6 {
        return delta_table[@backingInt(self)];
    }

    const opposite_table: [12]Direction = .{
        .s, .sw, .w, .nw, .n, .ne, .e, .se, .ssw, .sse, .nnw, .nne,
    };
    pub inline fn opposite(self: Direction) Direction {
        return opposite_table[@backingInt(self)];
    }

    const forbidden_bb_table = init: {
        var table: [12]u81 = undefined;
        for (&table, 0..) |*el, i| {
            const dir: Direction = @fromBackingInt(i);
            el.* = switch (dir) {
                .e, .ne, .se, .nne, .sse => bitboard.file9,
                .w, .nw, .sw, .nnw, .ssw => bitboard.file1,
                .no_dir => unreachable,
                else => 0,
            };
        }
        break :init table;
    };
    /// returns the bitboard of the forbidden squares
    /// after making the move
    pub inline fn forbiddenBb(self: Direction) u81 {
        return forbidden_bb_table[@backingInt(self)];
    }
};

pub const Square = enum(u7) {
    // zig fmt: off
    sq11, sq21, sq31, sq41, sq51, sq61, sq71, sq81, sq91,
    sq12, sq22, sq32, sq42, sq52, sq62, sq72, sq82, sq92,
    sq13, sq23, sq33, sq43, sq53, sq63, sq73, sq83, sq93,
    sq14, sq24, sq34, sq44, sq54, sq64, sq74, sq84, sq94,
    sq15, sq25, sq35, sq45, sq55, sq65, sq75, sq85, sq95,
    sq16, sq26, sq36, sq46, sq56, sq66, sq76, sq86, sq96,
    sq17, sq27, sq37, sq47, sq57, sq67, sq77, sq87, sq97,
    sq18, sq28, sq38, sq48, sq58, sq68, sq78, sq88, sq98,
    sq19, sq29, sq39, sq49, sq59, sq69, sq79, sq89, sq99,
    // zig fmt: on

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

    /// returns the bitboard of the whole file of the square
    pub inline fn fileBb(self: Square) u81 {
        return bitboard.file1 << (self.idx() % 9);
    }

    pub inline fn add(self: Square, dir: Direction) Square {
        const sq: i8 = @backingInt(self);
        const r = sq + dir.delta();
        if (r < 0 or r >= 81) return .no_sq;
        const r_sq: Square = @fromBackingInt(@intCast(r));
        return if (r_sq.bb() & dir.forbiddenBb() == 0) r_sq else .no_sq;
    }

    pub inline fn sub(self: Square, dir: Direction) Square {
        return self.add(dir.opposite());
    }

    pub const Error = error{InvalidSquare};
    /// writes the square in the buffer (file number, rank letter, e.g. "7f")
    pub fn toString(self: Square, buff: *[2]u8) []const u8 {
        buff[0] = '1' + @as(u8, self.idx() % 9);
        buff[1] = 'a' + @as(u8, self.idx() / 9);
        return buff;
    }
    pub fn fromString(str: *const [2]u8) Error!Square {
        if (str[0] < '1' or str[0] > '9') return Error.InvalidSquare;
        if (str[1] < 'a' or str[1] > 'i') return Error.InvalidSquare;
        return @fromBackingInt(@intCast((str[1] - 'a') * 9 + (str[0] - '1')));
    }
};

pub const Move = packed struct(u16) {
    from: packed union(u7) {
        sq: Square,
        drop: packed struct(u7) {
            pt: PieceType,
            // always 0, so that equal moves have equal bits
            padding: u3 = 0,
        },
    },
    drop: bool,
    to_sq: Square,
    promotion: bool,

    pub inline fn init(from: Square, to: Square, promotion: bool) Move {
        return .{ .from = .{ .sq = from }, .drop = false, .to_sq = to, .promotion = promotion };
    }

    pub inline fn initDrop(pt: PieceType, to: Square) Move {
        return .{
            .from = .{ .drop = .{ .pt = pt } },
            .drop = true,
            .to_sq = to,
            .promotion = false,
        };
    }

    pub inline fn fromSq(self: Move) Square {
        assert(!self.drop);
        return self.from.sq;
    }

    pub inline fn fromPt(self: Move) PieceType {
        assert(self.drop);
        return self.from.drop.pt;
    }

    /// length of the longest move string
    pub const max_string_len = 5;

    /// fills the buffer with the move's string, returns the string's slice
    /// (USI notation: "7g7f", "8h2b+", "P*5e")
    pub fn toString(self: Move, buff: *[max_string_len]u8) []const u8 {
        if (self.drop) {
            const piece = Piece{ .piece_type = self.fromPt(), .player = .black };
            // only hand pieces can be dropped, they always have a char
            buff[0] = piece.toChar() catch unreachable;
            buff[1] = '*';
        } else _ = self.fromSq().toString(buff[0..2]);
        _ = self.to_sq.toString(buff[2..4]);

        if (!self.promotion) return buff[0..4];
        buff[4] = '+';
        return buff[0..5];
    }

    pub const Error = error{InvalidMove};
    /// only the notation is checked, not if the move can be made in a position
    pub fn fromString(str: []const u8) Error!Move {
        if (str.len != 4 and str.len != 5) return Error.InvalidMove;
        const to = Square.fromString(str[2..4]) catch return Error.InvalidMove;

        if (str[1] == '*') {
            const piece = Piece.fromChar(str[0]) catch return Error.InvalidMove;
            if (str.len != 4 or piece.player != .black or piece.piece_type == .king)
                return Error.InvalidMove;
            return .initDrop(piece.piece_type, to);
        }

        const from = Square.fromString(str[0..2]) catch return Error.InvalidMove;
        if (str.len == 5 and str[4] != '+') return Error.InvalidMove;
        return .init(from, to, str.len == 5);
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
    const players = [_]Player{ .black, .white };
    for (players) |player| {
        const pts = [_]PieceType{ .gold, .silver, .lance, .knight, .bishop, .rook, .pawn, .king };
        for (pts) |pt| {
            const piece: Piece = .{ .piece_type = pt, .player = player };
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
    // sub must not wrap around the board
    try testing.expectEqual(Square.no_sq, Square.sq91.sub(.e));
    try testing.expectEqual(Square.sq91, Square.sq81.sub(.e));
    // add and sub are inverse
    for (Square.all) |sq| {
        for (std.enums.values(Direction)[0..12]) |dir| {
            try testing.expectEqual(-dir.delta(), dir.opposite().delta());
            const to = sq.add(dir);
            if (to != .no_sq) try testing.expectEqual(sq, to.sub(dir));
        }
    }
}

test "bitboard" {
    try testing.expectEqual(Square.sq91.bb() | Square.sq99.bb(), Square.sq95.fileBb() &
        (bitboard.deadZone(.black, .pawn) | bitboard.deadZone(.white, .lance)));
    try testing.expectEqual(18, @popCount(bitboard.deadZone(.black, .knight)));
    try testing.expect(bitboard.deadZone(.white, .knight) & Square.sq18.bb() != 0);
    try testing.expectEqual(0, bitboard.deadZone(.black, .silver));

    var bb = Square.sq11.bb() | Square.sq99.bb();
    try testing.expect(!bitboard.oneBit(bb));
    try testing.expectEqual(Square.sq11, bitboard.popLsb(&bb));
    try testing.expect(bitboard.oneBit(bb));
    try testing.expectEqual(Square.sq99, bitboard.popLsb(&bb));
    try testing.expectEqual(0, bb);
}

test "move" {
    var move: Move = .{
        .drop = false,
        .from = .{ .sq = .sq55 },
        .to_sq = .sq54,
        .promotion = false,
    };

    try testing.expectEqual(16, @bitSizeOf(Move));
    try testing.expectEqual(Square.sq55, move.fromSq());

    move.drop = true;
    move.from.drop.pt = .rook;

    try testing.expectEqual(PieceType.rook, move.fromPt());
}

test "move strings" {
    const cases = [_]struct { []const u8, Move }{
        .{ "7g7f", .init(.sq77, .sq76, false) },
        .{ "8h2b+", .init(.sq88, .sq22, true) },
        .{ "P*5e", .initDrop(.pawn, .sq55) },
    };
    for (cases) |case| {
        var buff: [Move.max_string_len]u8 = undefined;
        try testing.expectEqualStrings(case[0], case[1].toString(&buff));
        try testing.expect(case[1] == try Move.fromString(case[0]));
    }
    const invalid = [_][]const u8{ "", "7g7", "7g7f-", "0g7f", "7g7j", "K*5e", "p*5e", "P*5e+" };
    for (invalid) |str| try testing.expectError(error.InvalidMove, Move.fromString(str));
}
