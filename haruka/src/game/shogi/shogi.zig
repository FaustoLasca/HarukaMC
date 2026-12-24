//! Entry point of the game: the only file that should be imported from outside this directory.
//!
//! All the games have to declare the same names, so that an engine can take the game as a compile
//! time parameter. These are the ones available here:
//!
//! - `Player`: enum with the two players
//!     - `opponent()`
//!     - `idx()`: to index arrays by player
//! - `Move`: small value type, moves can be compared with `==`
//!     - `max_string_len`, `toString(buff)`, `fromString(str)`
//! - `max_moves`: size of the buffer needed by `generateMoves`
//! - `Position`: state of a game, `.{}` is a valid value to call the setters on
//!     - `setStart(gpa)`, `setString(gpa, str)`, `getString(buff)`, `deinit(gpa)`
//!     - `clone(gpa)`, `restoreFromPrevious(pos)`
//!     - `generateMoves(buff)`: legal moves, there are none if and only if the game is over
//!     - `makeMove(gpa, move)`
//!     - `isGameOver()`
//!     - `side_to_move`, `n_moves`
//!     - `winner`: after the end of the game, null if it's a draw

const base = @import("base.zig");
const movegen = @import("movegen.zig");
const position = @import("position.zig");

pub const Player = base.Player;
pub const Move = base.Move;
pub const Position = position.Position;
pub const max_moves = movegen.max_moves;

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;

test {
    _ = base;
    _ = @import("attacks.zig");
    _ = movegen;
    _ = position;
}

// the following tests only use the external interface, without depending on the game

/// counts the leaves of the game tree at the given depth
fn perft(comptime Game: type, gpa: Allocator, pos: *Game.Position, depth: usize) !u64 {
    var buff: [Game.max_moves]Game.Move = undefined;
    if (depth == 0) return 1;
    const moves = pos.generateMoves(&buff);
    // finished games are leaves
    if (moves.len == 0) return 1;
    if (depth == 1) return moves.len;

    var child = try pos.clone(gpa);
    defer child.deinit(gpa);
    var count: u64 = 0;
    for (moves) |move| {
        try child.makeMove(gpa, move);
        count += try perft(Game, gpa, &child, depth - 1);
        child.restoreFromPrevious(pos);
    }
    return count;
}

test "perft" {
    const Game = @This();
    const cases = [_]struct { []const u8, usize, u64 }{
        .{ "lnsgkgsnl/1r5b1/ppppppppp/9/9/9/PPPPPPPPP/1B5R1/LNSGKGSNL b - 1", 3, 25470 },
        .{ "l6nl/5+P1gk/2np1S3/p1p4Pp/3P2Sp1/1PPb2P1P/P5GS1/R8/LN4bKL w GR5pnsg 1", 2, 28684 },
        .{ "R8/2K1S1SSk/4B4/9/9/9/9/9/1L1L1L3 b RBGSNLP3g3n17p 1", 1, 593 },
    };
    var pos: Game.Position = .{};
    defer pos.deinit(testing.allocator);
    for (cases) |case| {
        try pos.setString(testing.allocator, case[0]);
        try testing.expectEqual(case[2], try perft(Game, testing.allocator, &pos, case[1]));
    }
}

test "random playouts" {
    const Game = @This();
    const gpa = testing.allocator;
    var default_prng: std.Random.DefaultPrng = .init(0);
    const prng = default_prng.random();

    var root: Game.Position = .{};
    defer root.deinit(gpa);
    try root.setStart(gpa);
    var pos = try root.clone(gpa);
    defer pos.deinit(gpa);

    var buff: [Game.max_moves]Game.Move = undefined;
    for (0..20) |_| {
        while (true) {
            const moves = pos.generateMoves(&buff);
            if (moves.len == 0) break;
            try pos.makeMove(gpa, moves[prng.uintLessThan(usize, moves.len)]);
        }
        try testing.expect(pos.isGameOver());
        pos.restoreFromPrevious(&root);
        try testing.expect(!pos.isGameOver());
    }
}
