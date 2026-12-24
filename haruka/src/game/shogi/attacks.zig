const std = @import("std");
const enums = std.enums;

const base = @import("base.zig");
const Player = base.Player;
const PieceType = base.PieceType;
const bitboard = base.bitboard;
const Direction = base.Direction;
const Square = base.Square;

/// directions of the non sliding moves of a piece
fn stepDirs(player: Player, pt: PieceType) []const Direction {
    return switch (player) {
        .black => switch (pt) {
            .king => &.{ .n, .ne, .e, .se, .s, .sw, .w, .nw },
            .gold, .p_silver, .p_lance, .p_knight, .p_pawn => &.{ .n, .ne, .e, .s, .w, .nw },
            .silver => &.{ .n, .ne, .se, .sw, .nw },
            .knight => &.{ .nne, .nnw },
            .pawn => &.{.n},
            .p_bishop => &.{ .n, .e, .s, .w },
            .p_rook => &.{ .ne, .se, .sw, .nw },
            .lance, .bishop, .rook, .no_piece => &.{},
        },
        // the white pieces are the black ones rotated by 180 degrees
        .white => init: {
            const b_dirs = stepDirs(.black, pt);
            var dirs: [b_dirs.len]Direction = undefined;
            for (&dirs, b_dirs) |*dir, b_dir| dir.* = b_dir.opposite();
            const w_dirs = dirs;
            break :init &w_dirs;
        },
    };
}

/// directions of the sliding moves of a piece
fn slidingDirs(player: Player, pt: PieceType) []const Direction {
    return switch (pt) {
        .lance => &.{player.forward()},
        .bishop, .p_bishop => &.{ .ne, .se, .sw, .nw },
        .rook, .p_rook => &.{ .n, .e, .s, .w },
        else => &.{},
    };
}

// precomputed data structures, all initialized at compile time

// non sliding attacks of each piece
const step_table = init: {
    @setEvalBranchQuota(1_000_000);
    var table: [2][PieceType.num][81]u81 = @splat(@splat(@splat(0)));
    for (enums.values(Player)) |player| {
        for (enums.values(PieceType)[0..PieceType.num]) |pt| {
            for (stepDirs(player, pt)) |dir| {
                for (Square.all) |from| {
                    const to = from.add(dir);
                    if (to != .no_sq) table[player.idx()][pt.idx()][from.idx()] |= to.bb();
                }
            }
        }
    }
    break :init table;
};

// the first 8 directions are the ones pieces can slide to
const slide_dirs = enums.values(Direction)[0..8];

// all the squares from a square (excluded) to the end of the board, in each direction.
// used for the sliding attacks: slightly slower than pext tables, but they work on every cpu and
// board size, and are small enough to be generated at compile time
const ray_table = init: {
    @setEvalBranchQuota(1_000_000);
    var table: [8][81]u81 = @splat(@splat(0));
    for (slide_dirs, &table) |dir, *rays| {
        for (Square.all) |from| {
            var to = from.add(dir);
            while (to != .no_sq) : (to = to.add(dir)) rays[from.idx()] |= to.bb();
        }
    }
    break :init table;
};

const LineTables = struct {
    between: [81][81]u81 = @splat(@splat(0)),
    line: [81][81]u81 = @splat(@splat(0)),
};
const line_tables = init: {
    @setEvalBranchQuota(1_000_000);
    var tables: LineTables = .{};
    for (slide_dirs, ray_table) |dir, rays| {
        const opposite_rays = ray_table[@backingInt(dir.opposite())];
        for (Square.all) |from| {
            const line = rays[from.idx()] | opposite_rays[from.idx()] | from.bb();
            var between: u81 = 0;
            var to = from.add(dir);
            while (to != .no_sq) : (to = to.add(dir)) {
                tables.between[from.idx()][to.idx()] = between;
                tables.line[from.idx()][to.idx()] = line;
                between |= to.bb();
            }
        }
    }
    break :init tables;
};

/// squares between two squares (both excluded), empty if they are not aligned
pub inline fn betweenBb(from: Square, to: Square) u81 {
    return line_tables.between[from.idx()][to.idx()];
}

/// the full line passing through two squares, empty if they are not aligned
pub inline fn lineBb(from: Square, to: Square) u81 {
    return line_tables.line[from.idx()][to.idx()];
}

/// attacks along a direction, up to the first occupied square (included)
inline fn rayAttacks(comptime dir: Direction, from: Square, occupied: u81) u81 {
    const rays = &ray_table[@backingInt(dir)];
    const ray = rays[from.idx()];
    const blockers = ray & occupied;
    // the last square in the direction is always added to the blockers to avoid a branch:
    // its ray is empty, so nothing is removed if there are no real blockers
    const blocker = if (comptime dir.delta() > 0)
        @ctz(blockers | comptime Square.sq99.bb())
    else
        80 - @clz(blockers | comptime Square.sq11.bb());
    return ray ^ rays[blocker];
}

/// sliding part of the attacks of a piece
pub inline fn sliding(
    comptime player: Player,
    comptime pt: PieceType,
    from: Square,
    occupied: u81,
) u81 {
    var bb: u81 = 0;
    inline for (comptime slidingDirs(player, pt)) |dir| bb |= rayAttacks(dir, from, occupied);
    return bb;
}

/// non sliding part of the attacks of a piece
pub inline fn step(comptime player: Player, comptime pt: PieceType, from: Square) u81 {
    return step_table[comptime player.idx()][comptime pt.idx()][from.idx()];
}

/// all the attacks of a piece
pub inline fn all(
    comptime player: Player,
    comptime pt: PieceType,
    from: Square,
    occupied: u81,
) u81 {
    return step(player, pt, from) | sliding(player, pt, from, occupied);
}

const testing = std.testing;

fn squaresBb(squares: []const Square) u81 {
    var bb: u81 = 0;
    for (squares) |sq| bb |= sq.bb();
    return bb;
}

test "step attacks" {
    const b_gold = squaresBb(&.{ .sq54, .sq44, .sq64, .sq45, .sq65, .sq56 });
    try testing.expectEqual(b_gold, step(.black, .gold, .sq55));
    const w_gold = squaresBb(&.{ .sq56, .sq46, .sq66, .sq45, .sq65, .sq54 });
    try testing.expectEqual(w_gold, step(.white, .p_pawn, .sq55));
    try testing.expectEqual(squaresBb(&.{.sq87}), step(.black, .knight, .sq99));
    try testing.expectEqual(squaresBb(&.{.sq23}), step(.white, .knight, .sq11));
    try testing.expectEqual(0, step(.black, .pawn, .sq51));
    try testing.expectEqual(0, step(.black, .lance, .sq55));
}

test "sliding attacks" {
    // compare every square with a slow reference, on random occupied squares
    var default_prng: std.Random.DefaultPrng = .init(0);
    const prng = default_prng.random();
    for (0..100) |_| {
        const occupied = prng.int(u81) & prng.int(u81);
        for (Square.all) |from| {
            inline for (comptime enums.values(Player)) |player| {
                inline for (.{ .lance, .bishop, .rook, .p_bishop, .p_rook, .gold }) |pt| {
                    var expected: u81 = 0;
                    for (comptime slidingDirs(player, pt)) |dir| {
                        var to = from.add(dir);
                        while (to != .no_sq) : (to = to.add(dir)) {
                            expected |= to.bb();
                            if (occupied & to.bb() != 0) break;
                        }
                    }
                    try testing.expectEqual(expected, sliding(player, pt, from, occupied));
                }
            }
        }
    }
}

test "lines" {
    try testing.expectEqual(squaresBb(&.{ .sq44, .sq33 }), betweenBb(.sq55, .sq22));
    try testing.expectEqual(betweenBb(.sq22, .sq55), betweenBb(.sq55, .sq22));
    try testing.expectEqual(0, betweenBb(.sq55, .sq54));
    try testing.expectEqual(0, betweenBb(.sq55, .sq43));
    try testing.expectEqual(Square.sq55.fileBb(), lineBb(.sq57, .sq52));
    try testing.expectEqual(0, lineBb(.sq55, .sq43));
}
