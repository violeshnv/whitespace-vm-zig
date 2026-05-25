const std = @import("std");
const assert = std.debug.assert;

const Code = @import("Code.zig");

/// Flattened prefix tree of paths of all ops. The tree is computed at compile time.
pub const WhiteSpaceTree = Tree(blk: {
    var kvs: [Code.all_ops.len]KV = undefined;
    for (Code.all_ops, &kvs) |op, *kv| {
        kv.* = .{ op.path(), op };
    }
    break :blk &kvs;
});

const KV = struct { []const u8, Code.Op };
const KVs = []const KV;

/// Given paths of all ops, construct a prefix tree. The tree is flattened into an array.
fn Tree(comptime kvs: KVs) type {
    // TODO calculate this
    @setEvalBranchQuota(5000);

    // the count of nodes in the tree
    const count = blk: {
        var set: []const []const u8 = &.{""}; // "" for root
        for (kvs) |entry| {
            const tokens, _ = entry;
            for (1..tokens.len + 1) |i| {
                const node = tokens[0..i];
                for (set) |element| {
                    if (std.mem.eql(u8, element, node)) break;
                } else set = set ++ @as(@TypeOf(set), &.{node});
            }
        }
        break :blk set.len;
    };

    const Index = enum(std.math.IntFittingRange(0, count)) { uncomputed = count, _ };

    const Node = struct {
        leaf: Code.Op,
        children: Children,

        const Node = @This();
        const Children = std.enums.EnumFieldStruct(Code.Token, Index, .uncomputed);

        const empty: Node = .{ .leaf = .invalid, .children = .{} };

        fn childPtr(self: *Node, token: Code.Token) *Index {
            return switch (token) {
                inline else => |t| &@field(self.children, @tagName(t)),
            };
        }

        fn child(self: Node, token: Code.Token) Index {
            return switch (token) {
                inline else => |t| @field(self.children, @tagName(t)),
            };
        }

        /// leaf and all children be the same
        pub fn eql(self: Node, other: Node) bool {
            return self.leaf == other.leaf and inline for (comptime std.meta.fieldNames(Children)) |name| {
                if (@field(self.children, name) != @field(self.children, name)) break false;
            } else true;
        }
    };

    const nodes = blk: {
        var nodes: [count]Node = undefined;
        @memset(&nodes, Node.empty);

        // TODO try to calculate branch quota
        @setEvalBranchQuota(5000);
        var i = 1;
        for (kvs) |entry| {
            const tokens, const leaf = entry;
            var curr = &nodes[0];
            for (tokens) |t| {
                const field = curr.childPtr(@enumFromInt(t));
                if (field.* == .uncomputed) {
                    field.* = @enumFromInt(i);
                    i += 1;
                }
                curr = &nodes[@intFromEnum(field.*)];
            }
            if (curr.leaf != Code.Op.invalid) @compileError(std.fmt.comptimePrint(
                "path '{x}' (in hex) has two leafs attached: {t} and {t}",
                .{ tokens, curr.leaf, leaf },
            ));
            curr.leaf = leaf;
        }

        assert(nodes.len != 0);
        assert(i == nodes.len);
        break :blk nodes;
    };

    return struct {
        curr: Node,

        const Self = @This();

        pub const init: Self = .{ .curr = nodes[0] };

        /// Traverse down the tree according to token. If it starts from a leaf, returns null.
        /// Otherwise returns the node after traversing down.
        pub fn update(self: *Self, token: Code.Token) ?Node {
            const next = self.curr.child(token);
            if (next == .uncomputed) return null;
            self.curr = nodes[@intFromEnum(next)];
            return self.curr;
        }

        pub fn reset(self: *Self) void {
            self.* = init;
        }

        var path_buf: [nodes.len]u8 = undefined;

        /// Slow, for debug and error message.  Backtraces the path from the current node
        /// to the root, and returns the corresponding token sequence.
        pub fn path(self: Self) []const u8 {
            var index = for (nodes, 0..) |node, i| {
                if (node.eql(self.curr)) break i;
            } else unreachable;
            var i: usize = 0;
            while (index != 0) {
                outer: for (nodes[0..index], 0..) |node, j| {
                    inline for (comptime std.meta.fieldNames(Code.Token)) |name| {
                        const token = @field(Code.Token, name);
                        if (index == @intFromEnum(node.child(token))) {
                            index = j;
                            path_buf[i] = @intFromEnum(token);
                            i += 1;
                            break :outer;
                        }
                    }
                }
            }
            const slice = path_buf[0..i];
            std.mem.reverse(u8, slice);
            return slice;
        }
    };
}
