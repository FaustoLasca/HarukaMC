const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const base = @import("base.zig");
const Player = base.Player;
const Move = base.Move;
const bitboard = base.bitboard;

/// the allocators are not used, they are only there because other games need them
pub const Position = struct {
    side_to_move: Player = .red,
    // null if the game is not over or if it's a draw
    winner: ?Player = null,
    n_moves: u8 = 0,

    // cells occupied by the discs of each player
    discs: [2]u64 = @splat(0),

    // memory for the slice returned by legalMoves
    moves_buff: [bitboard.n_columns]Move = undefined,

    pub fn deinit(_: *Position, _: Allocator) void {}

    pub fn clone(self: *const Position, _: Allocator) Allocator.Error!Position {
        return self.*;
    }

    pub fn restoreFromPrevious(self: *Position, pos: *const Position) void {
        self.* = pos.*;
    }

    inline fn occupied(self: *const Position) u64 {
        return self.discs[0] | self.discs[1];
    }

    /// makes a move, the move has to be legal
    pub fn makeMove(self: *Position, _: Allocator, move: Move) Allocator.Error!void {
        const player = self.side_to_move;
        const discs = &self.discs[player.idx()];
        assert(!self.isGameOver());
        assert(self.occupied() & bitboard.cell(move.idx(), bitboard.n_rows - 1) == 0);

        // adding 1 at the bottom of a column carries over all of its discs, and ends up in the
        // first empty cell: 000111 + 1 = 001000
        const sum = self.occupied() + bitboard.cell(move.idx(), 0);
        discs.* |= sum & ~self.occupied();

        if (bitboard.hasFour(discs.*)) self.winner = player;
        self.side_to_move = player.opponent();
        self.n_moves += 1;
    }

    pub fn isGameOver(self: *const Position) bool {
        return self.winner != null or self.n_moves == bitboard.n_cells;
    }

    /// returns the columns that are not full, or an empty slice if the game is over.
    /// it points inside the position, so it's only valid until the position changes
    pub fn legalMoves(self: *Position) []const Move {
        if (self.isGameOver()) return &.{};
        var len: usize = 0;
        for (std.enums.values(Move)) |move| {
            const top_cell = bitboard.cell(move.idx(), bitboard.n_rows - 1);
            if (self.occupied() & top_cell == 0) {
                self.moves_buff[len] = move;
                len += 1;
            }
        }
        return self.moves_buff[0..len];
    }

    /// sets the initial position of the game
    pub fn setStart(self: *Position, _: Allocator) Allocator.Error!void {
        self.* = .{};
    }

    // the string of a position has the rows from the top to the bottom, separated by '/'. The cells
    // are 'r', 'y' or '.' if empty, the side to move depends on the number of discs:
    // "......./......./......./......./...y.../..rry.."
    const row_len = bitboard.n_columns + 1;
    pub const string_len = row_len * bitboard.n_rows - 1;

    pub const StringError = error{InvalidBoard};
    pub fn setString(
        self: *Position,
        _: Allocator,
        str: []const u8,
    ) (StringError || Allocator.Error)!void {
        self.* = .{};
        if (str.len != string_len) return StringError.InvalidBoard;
        for (str, 0..) |char, i| {
            const column = i % row_len;
            const row = bitboard.n_rows - 1 - i / row_len;
            const is_separator = column == bitboard.n_columns;
            if (is_separator != (char == '/')) return StringError.InvalidBoard;
            switch (char) {
                'r' => self.discs[0] |= bitboard.cell(column, row),
                'y' => self.discs[1] |= bitboard.cell(column, row),
                '.', '/' => {},
                else => return StringError.InvalidBoard,
            }
        }

        // there can't be empty cells below a disc: with 000101 + 1 = 000110 a disc is still there,
        // while with 000111 + 1 = 001000 there are none
        if (self.occupied() & (self.occupied() + bitboard.bottom_row) != 0)
            return StringError.InvalidBoard;

        // the players alternate, starting from red
        const n_red = @popCount(self.discs[0]);
        const n_yellow = @popCount(self.discs[1]);
        if (n_red != n_yellow and n_red != n_yellow + 1) return StringError.InvalidBoard;
        self.side_to_move = if (n_red == n_yellow) .red else .yellow;
        self.n_moves = n_red + n_yellow;

        // only the player that made the last move can have a line
        const last_player = self.side_to_move.opponent();
        if (bitboard.hasFour(self.discs[self.side_to_move.idx()])) return StringError.InvalidBoard;
        if (bitboard.hasFour(self.discs[last_player.idx()])) self.winner = last_player;
    }

    /// fills the buffer with the position's string, returns the string's slice
    pub fn getString(self: *const Position, buff: []u8) error{NoSpaceLeft}![]const u8 {
        if (buff.len < string_len) return error.NoSpaceLeft;
        for (buff[0..string_len], 0..) |*char, i| {
            const column = i % row_len;
            const cell = bitboard.cell(column, bitboard.n_rows - 1 - i / row_len);
            char.* = if (column == bitboard.n_columns)
                '/'
            else if (self.discs[0] & cell != 0)
                'r'
            else if (self.discs[1] & cell != 0)
                'y'
            else
                '.';
        }
        return buff[0..string_len];
    }
};

const testing = std.testing;

test "moves and strings" {
    const gpa = testing.allocator;
    var pos: Position = .{};
    for ("dddeca") |column| try pos.makeMove(gpa, try .fromString(&.{column}));

    const expected = "......./......./......./...r.../...y.../y.rry..";
    var buff: [Position.string_len]u8 = undefined;
    try testing.expectEqualStrings(expected, try pos.getString(&buff));

    var from_string: Position = .{};
    try from_string.setString(gpa, expected);
    try testing.expectEqual(pos.discs, from_string.discs);
    try testing.expectEqual(pos.side_to_move, from_string.side_to_move);
    try testing.expectEqual(pos.n_moves, from_string.n_moves);
}

test "invalid strings" {
    const cases = [_][]const u8{
        "",
        // missing row, wrong separator, wrong char
        "......./......./......./......./.......",
        "......./......./......./......./......../......",
        "......./......./......./......./......./...x...",
        // floating disc
        "......./......./......./......./...r.../.......",
        // wrong number of discs
        "......./......./......./......./......./...y...",
        "......./......./......./......./......./..rr...",
        // yellow kept playing after red won
        "......./......./......./......./yyyy.../rrrr...",
    };
    var pos: Position = .{};
    for (cases) |str|
        try testing.expectError(error.InvalidBoard, pos.setString(testing.allocator, str));
}

test "end of the game" {
    const gpa = testing.allocator;
    var pos: Position = .{};

    // red wins with the last move
    try pos.setString(gpa, "......./......./......./......./yyy..../rrr....");
    try testing.expect(!pos.isGameOver());
    try pos.makeMove(gpa, .d);
    try testing.expect(pos.isGameOver());
    try testing.expectEqual(.red, pos.winner);
    try testing.expectEqual(0, pos.legalMoves().len);

    // the last cell is in the last column, filling it is a draw
    try pos.setString(gpa, "yyrryy./rryyrry/yyrryyr/rryyrry/yyrryyr/rryyrrr");
    try testing.expect(!pos.isGameOver());
    try testing.expectEqualSlices(Move, &.{.g}, pos.legalMoves());
    try pos.makeMove(gpa, .g);
    try testing.expect(pos.isGameOver());
    try testing.expectEqual(null, pos.winner);
}
