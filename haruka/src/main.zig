const std = @import("std");
const games = @import("game/games.zig");
const Mcts = @import("search/mcts.zig").Mcts;

pub fn main(init: std.process.Init) !void {
    var out_buff: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &out_buff);
    const out = &stdout.interface;
    
    const gpa = init.gpa;

    var default_prng: std.Random.DefaultPrng = .init(42);
    const rng = default_prng.random();

    const game = games.connect4;
    var mcts: Mcts(game) = .{.rng = rng};
    defer mcts.deinit(gpa);
    try mcts.setPosStart(gpa);

    try out.print("{f}\n", .{&mcts.root_pos});
    try out.flush();
}

test {
    _ = @import("game/games.zig");
    _ = @import("search/mcts.zig");
}
