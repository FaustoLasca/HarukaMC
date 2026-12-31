const std = @import("std");
const games = @import("game/games.zig");
const Mcts = @import("search/batched-mcts.zig").Mcts;

pub fn main(init: std.process.Init) !void {
    var out_buff: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &out_buff);
    const out = &stdout.interface;
    var in_buff: [256]u8 = undefined;
    var stdin: std.Io.File.Reader = .init(.stdin(), init.io, &in_buff);
    const in = &stdin.interface;
    
    const gpa = init.gpa;

    var default_prng: std.Random.DefaultPrng = .init(blk: {
        var seed: u64 = undefined;
        init.io.random(std.mem.asBytes(&seed));
        break :blk seed;
    });
    const rng = default_prng.random();

    const game = games.connect4;
    var mcts: Mcts(game) = .{.rng = rng};
    defer mcts.deinit(gpa);
    try mcts.setPosStart(gpa);

    try out.print("{f}\n", .{&mcts.root_pos});
    try out.flush();

    const n_simulations = 1_000_000;
    const batch_size = 256;
    const max_retries = 1000;
    while (!mcts.root_pos.isGameOver()) {
        var move: game.Move = undefined;
        // if (mcts.root_pos.side_to_move.idx() == 0) {
        if (false) {
            const legal = mcts.root_pos.legalMoves();
            move = while(true) {
                try out.writeAll("your move: ");
                try out.flush();
                const line = in.takeDelimiter('\n') catch |err| switch (err) {
                    error.StreamTooLong => {
                        _ = try in.discardDelimiterInclusive('\n');
                        continue;
                    },
                    else => return err,
                } orelse @panic("AAAAAAAAAAAAAAAAAA FREAK THE FUCK OUT!!!!!\n");
                const str = std.mem.trim(u8, line, " \r\t");
                if (game.Move.fromString(str)) |m| {
                    if (std.mem.indexOfScalar(game.Move, legal, m) != null) break m; 
                } else |_| {}
                try out.print("\"{s}\" is not a legal move, try again.\n", .{str});
            };
        } else {
            // player 1 is mcts search
            try mcts.search(gpa, n_simulations, batch_size, max_retries);
            move = mcts.bestMove();
        }

        // update the search and print the move
        try mcts.makeMove(gpa, move);
        try out.print("{f}\n", .{&mcts.root_pos});
        try out.flush();
    }

    if (mcts.root_pos.winner) |winner| {
        try out.print("{} wins!\n", .{winner});
    } else try out.writeAll("It's a tie!\n");
    try out.flush();
}

test {
    _ = @import("game/games.zig");
    _ = @import("search/mcts.zig");
    _ = @import("search/batched-mcts.zig");
}
