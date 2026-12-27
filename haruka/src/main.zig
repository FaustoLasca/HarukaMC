const std = @import("std");
const print = std.debug.print;

pub fn main() void {
    print("H E L P ! ! !\n", .{});
}

test {
    _ = @import("game/games.zig");
    _ = @import("search/mcts.zig");
}
