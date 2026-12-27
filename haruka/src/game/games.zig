// games are imported here as constants
// they are accessed in the codebase as games.connect4
pub const shogi = @import("shogi/shogi.zig");
pub const connect4 = @import("connect4/connect4.zig");

// run the tests for each game
test {
    _ = shogi;
    _ = connect4;
}

// a game that doesn't implement the interface doesn't compile
test "interface" {
    const interface = @import("interface.zig");
    _ = interface.check(shogi);
    _ = interface.check(connect4);
}
