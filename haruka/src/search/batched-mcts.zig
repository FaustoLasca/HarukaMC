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
        const Position = Game.Position;
        const Self = @This();

        pub const Type = enum{
            unproven,
            win,
            draw,
            loss,

            /// helper to return Type from a given position
            /// position must be game over
            pub inline fn fromGameOver(pos: *Position) Type {
                std.debug.assert(pos.isGameOver());
                if (pos.winner) |winner| {
                    if (winner == pos.side_to_move) return .win else return .loss;
                } else return .draw;
            }
        };

        // parameters used to compute UCT
        q: f32 = 0, // Q(s, a) from the point of view of the parent
        n: u32 = 0,
        in_flight: u32 = 0, // virtual visits for batched mcts
        // move to update the position
        move: Move = undefined,
        // children are kept in a contiguous array allocated on expansion
        children: []Node(Game) = &.{},
        // node type and distance to game over (for MCTS-Solver)
        type: Type = .unproven,
        gameover_dist: u16 = 0,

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
            // node is a leaf when it doesn't have results backed up or it isn't proven
            return self.n == 0 or self.type != .unproven;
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

        pub fn init(gpa: Allocator, bs: usize, root_pos: *Position) Allocator.Error!Self {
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
            const pos = try gpa.alloc(Position, bs);
            var init_pos: usize = 0;
            errdefer {
                for (pos[0..init_pos]) |*p| p.deinit(gpa);
                gpa.free(pos);
            }
            for (pos) |*p| {
                p.* = try root_pos.clone(gpa);
                init_pos += 1;
            }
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
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return StringError.InvalidString,
                }
            };
            self.root_node.reset(gpa);
        }

        pub fn setPosStart(self: *Self, gpa: Allocator) Allocator.Error!void {
            try self.root_pos.setStart(gpa);
            self.root_node.reset(gpa);
        }

        const SelectResult = enum{
            eval,
            proven,
            collision
        };

        /// select the leaf node using uct at every move.
        /// pos is updated following the selection.
        fn select(
            self: *Self,
            gpa: Allocator,
            pos: *Position,
            nodes: *ArrayList(*Node(Game)),
        ) Allocator.Error!SelectResult {
            var node = &self.root_node;
            try nodes.append(gpa, node); // root as first node in the stack
            var depth: u16 = 1;
            while (!node.isLeaf()) : (depth += 1) {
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
                // add the virtual visit to the node before updating, after the computations
                node.in_flight += 1;
                try nodes.append(gpa, max_node);
                node = max_node;
                try pos.makeMove(gpa, node.move);
            }
            // add virtual visit to last node (skipped in loop)
            node.in_flight += 1;
            // update max depth
            if (self.depth < depth) self.depth = depth;
            // if node was already selected by other nodes too, return collision
            // check is >1 as current search already adds 1
            if (node.in_flight > 1) return .collision
            // if node is already proven, return proven
            else if (node.type != .unproven) return .proven
            // if game is over, update node and return proven
            else if (pos.isGameOver()) {
                    node.type = Node(Game).Type.fromGameOver(pos);
                    node.gameover_dist = 0;
                    node.q = switch (node.type) {
                        .win => 1,
                        .draw => 0,
                        .loss => -1,
                        .unproven => unreachable
                    };
                    return .proven;
            // otherwise expand the node and return return eval
            } else {
                const moves = pos.legalMoves();
                node.children = try gpa.alloc(Node(Game), moves.len);
                for (moves, 0..) |move, i| {
                    node.children[i] = .{};
                    node.children[i].move = move;
                }
                return .eval;
            }
        }

        /// returns the position's eval from the give pov
        inline fn evalPosition(pos: *Position, pov: Player) f32 {
            if (pos.winner) |winner| {
                return if (winner == pov) 1 else -1;
            } else return 0; // draw (or game unfinished)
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
            return Self.evalPosition(pos, stm);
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

        /// runs a batch of simulations, returns the number rollouts done
        pub fn runBatch(
            self: *Self,
            gpa: Allocator,
            batch_data: *BatchData(Game), // pass it to avoid allocating every batch
            sim_budget: usize,
            max_retries: u16
        ) Allocator.Error!usize {
            // reset the batch_data
            batch_data.reset();
            const batch_size = batch_data.getBatchSize();
            // run selections to fill the batch,
            // terminal nodes are backed up right away
            var sims: usize = 0;
            var retries: u16 = 0;
            outer: for (0..batch_size) |i| {
                batch_data.pos[i].deinit(gpa);  // deinit before replacing to avoid leaking memory
                batch_data.pos[i] = try self.root_pos.clone(gpa); // set position to root
                batch_data.nodes[i].shrinkRetainingCapacity(0); // reset nodes stack
                var result = try self.select(gpa, &batch_data.pos[i], &batch_data.nodes[i]);
                while (result != .eval) {
                    switch (result) {
                        .collision => {
                            retries += 1;
                            if (retries > max_retries) break :outer;
                        },
                        .proven => {
                            const p: *Position = &batch_data.pos[i];
                            const value = Self.evalPosition(p, p.side_to_move);
                            Self.backup(value, batch_data.nodes[i]);
                            sims += 1;
                            if (sims >= sim_budget) break :outer;
                        },
                        else => unreachable,
                    }
                    batch_data.pos[i].restoreFromPrevious(&self.root_pos);
                    batch_data.nodes[i].shrinkRetainingCapacity(0);
                    result = try self.select(gpa, &batch_data.pos[i], &batch_data.nodes[i]);
                }
                // sample successfully added
                batch_data.len += 1;
                sims += 1;
                // if budget has beed reatched, stop selection
                if (sims >= sim_budget) break :outer;
            }
            // run rollouts
            for (0..batch_data.len) |i| {
                batch_data.val[i] = try self.rollout(gpa, &batch_data.pos[i]);
            }
            // run backups
            for (0..batch_data.len) |i| {
                Self.backup(batch_data.val[i], batch_data.nodes[i]);
            }
            std.debug.assert(self.root_node.in_flight == 0);
            return sims;
        }

        /// runs a search with n simulations
        pub fn search(
            self: *Self,
            gpa: Allocator,
            simulations: u32,
            batch_size: u16,
            max_retries: u16,
        ) Allocator.Error!void {
            var total_sims: u32 = 0;
            var batch: BatchData(Game) = try .init(gpa, batch_size, &self.root_pos);
            defer batch.deinit(gpa);
            while (total_sims < simulations) {
                const budget: usize = simulations - total_sims;
                total_sims += @intCast(try self.runBatch(gpa, &batch, budget, max_retries));
            }
        }

        pub fn bestMove(self: *const Self) Move {
            // method can't be called when no moves are available
            std.debug.assert(self.root_node.children.len != 0);
            var move: Move = undefined;
            switch (self.root_node.type) {
                // if node is unproven, choose most visits that isn't a loss
                // (a nove can have a lot of visits and then be proven a loss)
                .unproven => {
                    var max_visits: u32 = 0;
                    for (self.root_node.children) |child| {
                        if (child.type != .win and child.n > max_visits) {
                            max_visits = child.n;
                            move = child.move;
                        }
                    }
                },
                // if node is a proven win, choose shortest loss child
                .win => {
                    var dist: u16 = math.maxInt(u16);
                    for (self.root_node.children) |child| {
                        if (child.type == .loss and child.gameover_dist < dist) {
                            dist = child.gameover_dist;
                            move = child.move;
                        }
                    }
                },
                // if the node is a draw, choose a draw child
                .draw => {
                    for (self.root_node.children) |child| {
                        std.debug.assert(child.type != .loss and child.type != .unproven);
                        if (child.type == .draw) {
                            move = child.move;
                            break;
                        }
                    }
                },
                // if node is a proven loss, choose the longest child (all children are losses)
                .loss => {
                    var dist: u16 = 0;
                    for (self.root_node.children) |child| {
                        std.debug.assert(child.type == .win);
                        if (child.gameover_dist >= dist) { // >= to avoid undefined move
                            dist = child.gameover_dist;
                            move = child.move;
                        }
                    }
                },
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
    const batch_size = 10;
    try mcts.search(all, n_sims, batch_size, 20);
    std.debug.print(
        "simulations: {} - actual simulations: {} - depth: {}\n",
        .{n_sims, mcts.root_node.n, mcts.depth});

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
    try testing.expectEqual(mcts.root_node.n, sum_n + 1);

    // test that the subtree is returned correctly
    const idx = 0;
    const move = mcts.root_node.children[idx].move;
    try mcts.makeMove(all, move);
}

fn expectTreesEqual(comptime G: type, plain: *const @import("mcts.zig").Node(G), batched: *const Node(G)) !void {
    try testing.expectEqual(plain.n, batched.n);
    try testing.expectEqual(plain.q, batched.q);
    try testing.expectEqual(plain.children.len, batched.children.len);
    for (plain.children, batched.children) |*p_child, *b_child| {
        try testing.expectEqual(p_child.move, b_child.move);
        try expectTreesEqual(G, p_child, b_child);
    }
}

test "batched mcts with batch size 1 equals plain mcts" {
    const games = @import("../game/games.zig");
    const plain_mcts = @import("mcts.zig");

    const all = testing.allocator;
    const n_sims = 500;

    var plain_rng: Random.DefaultPrng = .init(42);
    var plain: plain_mcts.Mcts(games.connect4) = .{ .rng = plain_rng.random() };
    defer plain.deinit(all);
    try plain.setPosStart(all);
    try plain.search(all, n_sims);

    var batched_rng: Random.DefaultPrng = .init(42);
    var batched: Mcts(games.connect4) = .{ .rng = batched_rng.random() };
    defer batched.deinit(all);
    try batched.setPosStart(all);
    try batched.search(all, n_sims, 1, 0);

    try testing.expectEqual(plain.depth, batched.depth);
    try testing.expectEqual(plain.bestMove(), batched.bestMove());
    try expectTreesEqual(games.connect4, &plain.root_node, &batched.root_node);
}
