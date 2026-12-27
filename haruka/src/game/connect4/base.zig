const std = @import("std");

pub const Player = enum(u1) {
    // red makes the first move
    red,
    yellow,

    pub inline fn opponent(self: Player) Player {
        return @fromBackingInt(@backingInt(self) ^ 1);
    }

    pub inline fn idx(self: Player) u1 {
        return @backingInt(self);
    }
};

/// a move is the column in which the disc is dropped
pub const Move = enum(u3) {
    a,
    b,
    c,
    d,
    e,
    f,
    g,

    pub inline fn idx(self: Move) u3 {
        return @backingInt(self);
    }

    /// length of the longest move string
    pub const max_string_len = 1;

    /// fills the buffer with the letter of the column, returns the string's slice
    pub fn toString(self: Move, buff: *[max_string_len]u8) []const u8 {
        buff[0] = @as(u8, 'a') + self.idx();
        return buff;
    }

    pub const Error = error{InvalidMove};
    /// only the notation is checked, not if the move can be made in a position
    pub fn fromString(str: []const u8) Error!Move {
        return std.meta.stringToEnum(Move, str) orelse Error.InvalidMove;
    }
};

/// a set of cells is an integer with one bit for each cell, numbered by column from the bottom:
///
///      6 13 20 27 34 41 48    not part of the board, always empty
///      5 12 19 26 33 40 47    row 5
///      4 11 18 25 32 39 46
///      3 10 17 24 31 38 45
///      2  9 16 23 30 37 44
///      1  8 15 22 29 36 43
///      0  7 14 21 28 35 42    row 0
///      a  b  c  d  e  f  g
///
/// the empty row at the top separates the columns, so that a line can't continue from the top of
/// a column to the bottom of the next one
pub const bitboard = struct {
    pub const n_columns = 7;
    pub const n_rows = 6;
    pub const n_cells = n_columns * n_rows;

    pub const bottom_row: u64 = blk: {
        var bb: u64 = 0;
        for (0..n_columns) |column| bb |= cell(column, 0);
        break :blk bb;
    };

    pub inline fn cell(column: usize, row: usize) u64 {
        return @as(u64, 1) << @intCast(column * (n_rows + 1) + row);
    }

    /// checks if there are four cells in a line
    pub inline fn hasFour(bb: u64) bool {
        // distance between two adjacent bits of a line: vertical, horizontal and the two diagonals
        inline for (.{ 1, 7, 6, 8 }) |step| {
            // first cells of all the pairs, two pairs at a distance of 2 steps are a line of four
            const pairs = bb & (bb >> step);
            if (pairs & (pairs >> 2 * step) != 0) return true;
        }
        return false;
    }
};

const testing = std.testing;

test "move strings" {
    var buff: [Move.max_string_len]u8 = undefined;
    for (std.enums.values(Move)) |move|
        try testing.expectEqual(move, try Move.fromString(move.toString(&buff)));
    for ([_][]const u8{ "", "h", "A", "1", "aa" }) |str|
        try testing.expectError(Move.Error.InvalidMove, Move.fromString(str));
}

test "four in a line" {
    // there is a line if and only if all its four cells are on the board
    const directions = [_][2]isize{ .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1 }, .{ 1, -1 } };
    for (directions) |dir| {
        for (0..bitboard.n_columns) |column| {
            for (0..bitboard.n_rows) |row| {
                var bb: u64 = 0;
                for (0..4) |i| {
                    const c = @as(isize, @intCast(column)) + dir[0] * @as(isize, @intCast(i));
                    const r = @as(isize, @intCast(row)) + dir[1] * @as(isize, @intCast(i));
                    if (c < 0 or c >= bitboard.n_columns or r < 0 or r >= bitboard.n_rows) break;
                    // three cells are not enough
                    try testing.expect(!bitboard.hasFour(bb));
                    bb |= bitboard.cell(@intCast(c), @intCast(r));
                }
                try testing.expectEqual(@popCount(bb) == 4, bitboard.hasFour(bb));
            }
        }
    }
    // the top of a column and the bottom of the next one are not a line
    const top = bitboard.cell(0, 4) | bitboard.cell(0, 5);
    const bottom = bitboard.cell(1, 0) | bitboard.cell(1, 1);
    try testing.expect(!bitboard.hasFour(top | bottom));
}
