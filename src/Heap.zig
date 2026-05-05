const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Heap = @This();

const Limbs = @import("Limbs.zig");
const Limb = Limbs.Limb;

const Value = union {
    limbs: [limb_count]Limb,
    pair_list: PairList,

    const PairList = std.ArrayList(struct { Limbs, Limbs });
    const limb_count = @bitSizeOf(PairList) / @bitSizeOf(Limb);
    comptime {
        assert(limb_count >= 1);
    }
};

map: std.AutoHashMap(Integer, Value),

pub fn init(allocator: Allocator) Heap {
    return .{ .map = .init(allocator) };
}

pub fn deinit(self: *Heap) void {
    self.map.deinit();
    self.* = undefined;
}

/// There is a corresponding key
pub fn retrieve(self: *Heap, limbs: Limbs) Limbs {
    const int: Integer = .init(limbs);
    if (int.tag.isSmall()) if (self.map.getPtr(int)) |value| {
        return .normalize(.init(&value.limbs));
    };

    const large: Integer = if (int.tag.isSmall()) .initLimbs(limbs) else int;
    const value = self.map.get(large) orelse return .zero;
    for (value.pair_list.items) |kv| {
        const k, const v = kv;
        if (limbs.eql(k)) return v;
    }
    return .zero;
}

pub fn store(self: *Heap, key: Limbs, value: Limbs) Allocator.Error!void {
    if (value.inner.len <= Value.limb_count and key.isSmall()) {
        var v: Value = .{ .limbs = @splat(value.signext()) };
        @memcpy(v.limbs[0..value.inner.len], value.inner);
        return try self.map.put(@bitCast(key.inner[0]), v);
    }

    const allocator = self.map.allocator;
    const k = try allocator.dupe(Limb, key.inner);
    errdefer allocator.free(k);
    const v = try allocator.dupe(Limb, value.inner);
    errdefer allocator.free(v);

    const index: Integer = .initLimbs(key);
    const result = try self.map.getOrPut(index);
    errdefer if (!result.found_existing) self.map.removeByPtr(result.key_ptr);
    if (!result.found_existing) result.value_ptr.pair_list = .empty;
    try result.value_ptr.pair_list.append(allocator, .{ .init(k), .init(v) });
}

const Hash = @Int(.unsigned, @bitSizeOf(Limbs.Small));

/// I have many designed for heap integer
///
/// id_generator: bitset, stack
/// hash
///
const Integer = packed struct {
    payload: packed union { _: Limbs.Small, hash: Hash },
    tag: Limbs.Tag,

    fn init(limbs: Limbs) Integer {
        assert(limbs.inner.len != 0);
        if (limbs.inner.len == 1) {
            const i: Integer = @bitCast(limbs.inner[0]);
            if (i.tag.isSmall()) return i;
        }
        return .initLimbs(limbs);
    }

    fn initLimbs(limbs: Limbs) Integer {
        return .{
            .tag = switch (limbs.signbit()) {
                0 => .pos_large,
                1 => .neg_large,
            },
            .payload = .{
                .hash = @truncate(limbs.hash()),
            },
        };
    }
};
