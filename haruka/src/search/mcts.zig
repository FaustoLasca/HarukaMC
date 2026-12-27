const std = @import("std");
const Allocator = std.mem.Allocator;
const Random = std.Random;
const math = std.math;

pub fn Node(comptime Game: type) type {
    return struct{
        const Move = Game.Move;
        const Self = @This();

        // parameters used to compute UCT
        q: f32 = 0,
        n: u32 = 0,
        // flags
        terminal: bool = false,
        // move to update the position
        move: Game.Move = undefined,
        // children are kept in a contiguous array allocated on expantion
        children: []Node(Game) = &.{},

        pub fn deinit(self: *Self, gpa: Allocator) void {
            if (self.children.len > 0) {
                for (self.children) |*child| {
                    child.deinit(gpa);
                }
                gpa.free(self.children);
            }
        }

        pub fn reset(self: *Self, gpa: Allocator) void {
            // deallocate all memory
            self.deinit(gpa);
            // set all values to default
            self.* = .{};
        }

        pub fn isLeaf(self: *const Self) bool {
            // node is a leaf when it has no children (terminal or not initialized)
            return self.children.len == 0;
        }
    };
}

pub fn Mcts(comptime Game: type) type {
    return struct {
        const Self = @This();
        const Position = Game.Position;
        const Player = Game.Player;
        const Move = Game.Move;

        root_pos: Position = .{},
        root_node: Node(Game) = .{},
        depth: u8 = 0,

        const c: f32 = math.sqrt2;

        pub const StringError = error {
            InvalidString
        };
        pub const SetStringError = StringError | Allocator.Error;
        pub fn setPosString(self: *Self, gpa: Allocator, str: []const u8) SetStringError!void {
            try self.root_pos.setString(gpa, str) catch |err| {
                switch (err) {
                    Allocator.Error.OutOfMemory => return err,
                    else => return StringError.InvalidString,
                }
            };
            self.root_node.reset(gpa);
        }

        /// select the leaf node node using uct at every move.
        /// pos is updated following the selection.
        pub fn select(self: *Self, gpa: Allocator, node_buff: []*Node(Game), pos: *Position) 
            Allocator.Error![]const *Node(Game)
        {
            var node = &self.root_node;
            node_buff[0] = node; // root as first node in the stack
            var depth: usize = 1;
            while (!node.isLeaf()) {
                var max: f32 = -math.inf(f32);
                var max_node: *Node(Game) = undefined;
                for (node.children) |*child| {
                    // with basic mcts, nodes with no visits are explored first
                    if (child.n == 0) {
                        max_node = child;
                        break;
                    }
                    const uct = child.q + c * math.sqrt(math.log(f32, math.e, node.n)/child.n);
                    if (uct > max) {
                        max = uct;
                        max_node = child;
                    }
                }
                node_buff[depth] = max_node;
                node = max_node;
                try pos.makeMove(gpa, node.move);
                depth += 1;
            }
            return node_buff[0..depth];
        }

        /// performs random rollout from the position and returns the result
        pub fn rollout(gpa: Allocator, rng: Random, pos: *Position) Allocator.Error!f32 {
            const stm = pos.side_to_move;
            var n_moves: u16 = 0;
            while (!pos.isGameOver() and n_moves < 2000) {
                const moves = pos.legalMoves();
                const move = moves[rng.uintLessThan(usize, moves.len)];
                try pos.makeMove(gpa, move);
                n_moves += 1;
            }
            if (pos.winner) |winner| {
                return if (winner == stm) 1 else 0;
            } else return 0.5; // draw
        }

        /// backup the value of the rollout and expands the leaf
        pub fn backup(gpa: Allocator, nodes: []const*Node(Game)) void {

        }
    };
}
