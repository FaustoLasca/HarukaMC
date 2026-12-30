const std = @import("std");
const ArrayList = std.ArrayList;
const Allocator = std.mem.Allocator;
const Random = std.Random;
const math = std.math;

const interface = @import("../game/interface.zig");

pub fn Node(comptime G: type) type {
    return struct{
        const Game = interface.check(G);
        const Move = Game.Move;
        const Self = @This();

        // parameters used to compute UCT
        q: f32 = 0, // Q(s, a) from the point of view of the parent
        n: u32 = 0,
        in_flight: u32 = 0, // virtual visits for batched mcts
        // flags
        terminal: bool = false,
        // move to update the position
        move: Move = undefined,
        // children are kept in a contiguous array allocated on expansion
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

        /// returns the root node of the subtree connected to the given move
        /// deinits the rest of the tree
        pub fn extractSubtree(self: *Self, move: Move) Self {
            var node: Self = .{};
            for (self.children) |*child| {
                if (child.move == move) {
                    node = child.*; // copy child node
                    child.children = &.{}; // disconnect self from subtree
                    break;
                }
            }
            return node;
        }

        pub fn isLeaf(self: *const Self) bool {
            // node is a leaf when it doesn't have results backed up
            return self.n == 0 or self.terminal;
        }
    };
}

/// data structure containing pointers to heap allocated data for the batch.
/// each element is contiguous for the entire batch
pub fn BatchData(comptime G: type) type {
    return struct {
        const Game = interface.check(G);
        const Self = @This();
        const Position = Game.Position;

        // data needed for rollout, set up during select
        pos: []Position,
        // node stacks for backup, set up during select
        nodes: []ArrayList(*Node(Game)),
        // rollout results
        val: []f32,
        // current len of the batch, can't grow above batch size
        len: usize,

        pub fn init(gpa: Allocator, bs: usize) Allocator.Error!Self {
            const nodes = try gpa.alloc(ArrayList(*Node(Game)), bs);
            var init_nodes: usize = 0;
            errdefer {
                for (nodes[0..init_nodes]) |*node| node.deinit(gpa);
                gpa.free(nodes);
            }
            for (nodes) |*node| {
                node.* = try .initCapacity(gpa, 32);
                init_nodes += 1;
            }
            // TODO: initialize pos slots (e.g. clone root_pos once here or on search start) instead
            // of leaving them undefined; otherwise deinit crashes on unreached slots (e.g. Shogi)
            const pos = try gpa.alloc(Position, bs);
            errdefer gpa.free(pos);
            const val = try gpa.alloc(f32, bs);
            return Self{
                .pos = pos,
                .nodes = nodes,
                .val = val,
                .len = 0,
            };
        }

        pub fn deinit(self: *Self, gpa: Allocator) void {
            for (self.pos) |*pos| pos.deinit(gpa);
            gpa.free(self.pos);
            for (self.nodes) |*node| node.deinit(gpa);
            gpa.free(self.nodes);
            gpa.free(self.val);
        }

        pub fn reset(self: *Self) void {
            self.len = 0;
        }

        pub inline fn getBatchSize(self: *Self) usize {
            return self.val.len;
        }
    };
}

pub fn Mcts(comptime G: type) type {
    return struct {
        const Game = interface.check(G);
        const Self = @This();
        const Position = Game.Position;
        const Player = Game.Player;
        const Move = Game.Move;

        root_pos: Position = .{},
        root_node: Node(Game) = .{},
        rng: Random, //needs to be passed
        depth: u16 = 0,

        const c: f32 = 2 * math.sqrt2;

        pub fn deinit(self: *Self, gpa: Allocator) void {
            self.root_node.deinit(gpa);
            self.root_pos.deinit(gpa);
        }

        pub const StringError = error {
            InvalidString
        };
        pub const SetStringError = StringError || Allocator.Error;
        pub fn setPosString(self: *Self, gpa: Allocator, str: []const u8) SetStringError!void {
            self.root_pos.setString(gpa, str) catch |err| {
                switch (err) {
                    Allocator.Error.OutOfMemory => return Allocator.Error.OutOfMemory,
                    else => return StringError.InvalidString,
                }
            };
            self.root_node.reset(gpa);
        }

        pub fn setPosStart(self: *Self, gpa: Allocator) Allocator.Error!void {
            try self.root_pos.setStart(gpa);
            self.root_node.reset(gpa);
        }

        /// select the leaf node using uct at every move.
        /// pos is updated following the selection.
        fn select(
            self: *Self,
            gpa: Allocator,
            pos: *Position,
            nodes: *ArrayList(*Node(Game)),
        ) Allocator.Error!bool {
            var node = &self.root_node;
            node.in_flight += 1; // add virtual visit to root node, skipped in loop
            try nodes.append(gpa, node); // root as first node in the stack
            while (!node.isLeaf()) {
                var max: f32 = -math.inf(f32);
                var max_node: *Node(Game) = undefined;
                // used to compute uct for all children, with virtual visits
                const log_n = @log(@as(f32, @floatFromInt(node.n + node.in_flight)));
                for (node.children) |*child| {
                    // with basic mcts, nodes with no visits are explored first
                    if (child.n + child.in_flight == 0) {
                        max_node = child;
                        break;
                    }
                    // compute uct, using virtual visits for n
                    const child_n: f32 = @floatFromInt(child.n + child.in_flight);
                    const uct = child.q + c * @sqrt(log_n/child_n);
                    if (uct > max) {
                        max = uct;
                        max_node = child;
                    }
                }
                try nodes.append(gpa, max_node);
                max_node.in_flight += 1;
                node = max_node;
                try pos.makeMove(gpa, node.move);
            }
            // if node was already selected by other nodes too, return false (collision)
            // check is >1 as current search already adds 1
            if (node.in_flight > 1) return false;
            // expand the leaf: generate the moves and allocate nodes
            // TODO: skip pos.isGameOver() when node.terminal is already true to avoid redundant movegen
            if (pos.isGameOver()) {
                node.terminal = true;
            } else {
                const moves = pos.legalMoves();
                node.children = try gpa.alloc(Node(Game), moves.len);
                for (moves, 0..) |move, i| {
                    node.children[i] = .{};
                    node.children[i].move = move;
                }
            }
            // no collision
            return true;
        }

        /// performs random rollout from the position and returns the result
        /// from the pov of the stm
        fn rollout(self: *Self, gpa: Allocator, pos: *Position) Allocator.Error!f32 {
            const stm = pos.side_to_move;
            var n_moves: u16 = 0;
            while (!pos.isGameOver() and n_moves < 1000) {
                const moves = pos.legalMoves();
                const move = moves[self.rng.uintLessThan(usize, moves.len)];
                try pos.makeMove(gpa, move);
                n_moves += 1;
            }
            if (pos.winner) |winner| {
                return if (winner == stm) 1 else -1;
            } else return 0; // draw
        }

        /// backup the value of the rollout
        fn backup(value: f32, nodes: ArrayList(*Node(Game))) void {
            const in_flight = nodes.items[nodes.items.len - 1].in_flight;
            // backup the n and q values for all the nodes visited
            for (1..nodes.items.len + 1) |i| {
                const node = nodes.items[nodes.items.len - i];
                node.n += 1;
                node.in_flight -= in_flight;
                const n: f32 = @floatFromInt(node.n);
                // invert value for every node
                // each node contains Q(s, a) for the parent, so the value stored
                // is for the opponent of the current node
                const v = if (i % 2 == 1) -value else value;
                node.q += (v - node.q)/n;
            }
        }

        /// runs a batch of simulations
        pub fn runBatch(
            self: *Self,
            gpa: Allocator,
            batch_data: *BatchData(Game), // pass it to avoid allocating every batch
            max_retries: u16
        ) Allocator.Error!void {
            // reset the batch_data
            batch_data.reset();
            const batch_size = batch_data.getBatchSize();
            // run selections
            var retries: u16 = 0;
            outer: for (0..batch_size) |i| {
                // TODO: replace clone with restoreFromPrevious(&self.root_pos) once BatchData.pos
                // is initialized from root_pos; overwriting here leaks Position memory across batches
                batch_data.pos[i] = try self.root_pos.clone(gpa); // set position to root
                batch_data.nodes[i].shrinkRetainingCapacity(0); // reset nodes stack
                while (!try self.select(gpa, &batch_data.pos[i], &batch_data.nodes[i])) {
                    batch_data.pos[i].restoreFromPrevious(&self.root_pos);
                    batch_data.nodes[i].shrinkRetainingCapacity(0);
                    retries += 1;
                    // if max numbers of retries is reached stop selection
                    if (retries > max_retries) break :outer;
                }
                // sample successfully added, increase len
                batch_data.len += 1;
            }
            // run rollouts

            // run backups
            // TODO: assert(self.root_node.in_flight == 0) after backups to catch any virtual visit leaks
        }

        /// runs a search with n simulations
        pub fn search(
            self: *Self,
            gpa: Allocator,
            n_batches: u32,
            batch_size: u16,
            max_retries: u16,
        ) Allocator.Error!void {
       }

        pub fn bestMove(self: *const Self) Move {
            // method can't be called when no moves are available
            std.debug.assert(self.root_node.children.len != 0);
            var move: Move = undefined;
            var max_visits: u32 = 0;
            for (self.root_node.children) |child| {
                if (child.n > max_visits) {
                    max_visits = child.n;
                    move = child.move;
                }
            }
            return move;
        }

        pub fn makeMove(self: *Self, gpa: Allocator, move: Move) Allocator.Error!void {
            try self.root_pos.makeMove(gpa, move);
            const subtree = self.root_node.extractSubtree(move);
            self.root_node.deinit(gpa);
            self.root_node = subtree;
            self.depth -|= 1;
        }
    };
}

const testing = std.testing;

test "mcts consistent results" {
    const games = @import("../game/games.zig");

    const all = testing.allocator;
    var default_rng: Random.DefaultPrng = .init(42);
    const prng = default_rng.random();
    var mcts: Mcts(games.connect4) = .{.rng = prng};
    defer mcts.deinit(all);
    try mcts.setPosStart(all);

    const n_sims = 100;
    try mcts.search(all, n_sims);
    std.debug.print("simulations: {} - depth: {}\n", .{n_sims, mcts.depth});

    var sum_n: u32 = 0;
    var sum_q: f32 = 0;
    for (mcts.root_node.children) |child| {
        sum_n += child.n;
        const n: f32 = @floatFromInt(child.n);
        sum_q += child.q * n;
    }
    const fl_sum_n: f32 = @floatFromInt(sum_n);
    const mean_q = sum_q / fl_sum_n;
    _ = mean_q;
    try testing.expectEqual(n_sims, mcts.root_node.n);
    try testing.expectEqual(n_sims - 1, sum_n);

    // test that the subtree is returned correctly
    const idx = 0;
    const move = mcts.root_node.children[idx].move;
    try mcts.makeMove(all, move);
}
