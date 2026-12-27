//! Entry point of the game: the only file that should be imported from outside this directory.
//! The names declared here are the same for all the games, they are described in shogi.zig.

const base = @import("base.zig");
const position = @import("position.zig");

pub const Player = base.Player;
pub const Move = base.Move;
pub const Position = position.Position;

const std = @import("std");
const testing = std.testing;

test {
    _ = base;
    _ = position;
}

/// counts the leaves of the game tree at the given depth, finished games are leaves
fn perft(pos: *Position, depth: usize) !u64 {
    if (depth == 0 or pos.isGameOver()) return 1;
    var count: u64 = 0;
    for (pos.legalMoves()) |move| {
        var child = pos.*;
        try child.makeMove(testing.allocator, move);
        count += try perft(&child, depth - 1);
    }
    return count;
}

test "perft" {
    // the expected values come from a separate implementation, without bitboards
    const cases = [_]struct { []const u8, usize, u64 }{
        .{ "......./......./......./......./......./.......", 7, 823536 },
        .{ "..r.y../..yry../.yrry../.rryr../.yyryr./yrryyr.", 8, 15093 },
    };
    var pos: Position = .{};
    for (cases) |case| {
        try pos.setString(testing.allocator, case[0]);
        try testing.expectEqual(case[2], try perft(&pos, case[1]));
    }
}
