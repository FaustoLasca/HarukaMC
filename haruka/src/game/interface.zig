//! The interface of the games. `Example` lists everything that a game has to declare, and what it
//! should do.
//!
//! The engine takes the game as a comptime parameter, so zls can't know what it contains and has no
//! completions for it. `check` gives it `Example` to look at. Every generic struct has to call it:
//!
//!     pub fn Mcts(comptime G: type) type {
//!         return struct {
//!             const Game = interface.check(G);

const std = @import("std");
const Allocator = std.mem.Allocator;

/// returns the same game it receives, it's a compile error if something from Example is missing
pub fn check(comptime Game: type) type {
    @setEvalBranchQuota(10_000);
    checkMembers(Game, Example);
    // the compiler only takes the first branch, but zls looks at both of them
    return if (true) Game else Example;
}

/// checks that Actual has all the fields and declarations of Expected, and the same for the types
/// declared inside of it
fn checkMembers(comptime Actual: type, comptime Expected: type) void {
    for (std.meta.fieldNames(Expected)) |name| {
        if (!@hasField(Actual, name)) missing(Actual, name);
    }
    for (std.meta.declarations(Expected)) |name| {
        if (!@hasDecl(Actual, name)) missing(Actual, name);
        // this can't be asked to Expected, because its functions don't compile
        const is_type = @TypeOf(@field(Actual, name)) == type;
        if (is_type) checkMembers(@field(Actual, name), @field(Expected, name));
    }
}

fn missing(comptime T: type, comptime name: []const u8) noreturn {
    @compileError(@typeName(T) ++ " doesn't have '" ++ name ++ "', see Example in interface.zig");
}

/// not a real game, it can't be used: with extern the functions are declared without a body
const Example = struct {
    /// the two players
    pub const Player = enum(u1) {
        _,

        pub extern fn opponent(self: Player) Player;
        /// returns the index of the player, for the arrays with one element for each of them
        pub extern fn idx(self: Player) u1;
    };

    /// small value type, moves can be compared with ==
    pub const Move = struct {
        /// length of the longest move string
        pub const max_string_len: usize = undefined;

        /// fills the buffer with the move's string, returns the string's slice
        pub extern fn toString(self: Move, buff: *[max_string_len]u8) []const u8;
        /// only the notation is checked, not if the move can be made in a position
        pub extern fn fromString(str: []const u8) error{InvalidMove}!Move;
    };

    /// state of a game. It can be initialized with `.{}`, but then it has to be set with setStart
    /// or setString before using it
    pub const Position = struct {
        side_to_move: Player,
        /// goes up by one with every move, the starting value depends on the game
        n_moves: u16,
        /// null if it's a draw. Only valid after isGameOver returns true
        winner: ?Player,

        /// sets the initial position of the game
        pub extern fn setStart(self: *Position, gpa: Allocator) Allocator.Error!void;
        /// sets the position from a string, the notation depends on the game. If the string is not
        /// valid, the position has to be set again before using it
        pub extern fn setString(self: *Position, gpa: Allocator, str: []const u8) anyerror!void;
        /// fills the buffer with the position's string, returns the string's slice.
        /// the buffer has to be long enough, 256 bytes are enough for all the games
        pub extern fn getString(self: *const Position, buff: []u8) anyerror![]const u8;
        /// prints the board for a person, it's called by print("{f}", .{&pos})
        pub extern fn format(self: *const Position, w: *std.Io.Writer) std.Io.Writer.Error!void;

        pub extern fn deinit(self: *Position, gpa: Allocator) void;
        /// the copy owns its memory, so it needs its own deinit
        pub extern fn clone(self: *const Position, gpa: Allocator) Allocator.Error!Position;
        /// goes back to a previous position, without allocating.
        /// self has to come from pos: a clone of it, with any number of moves made after
        pub extern fn restoreFromPrevious(self: *Position, pos: *const Position) void;

        /// returns the legal moves, there are none if and only if the game is over.
        /// the slice can point inside the position, so it's only valid until the position changes
        pub extern fn legalMoves(self: *Position) []const Move;
        /// makes a move, the move has to be legal.
        /// if the allocation fails the position is left unchanged
        pub extern fn makeMove(self: *Position, gpa: Allocator, move: Move) Allocator.Error!void;
        /// calling legalMoves after this doesn't repeat any work
        pub extern fn isGameOver(self: *Position) bool;
    };
};
