const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Heap = @This();

const Limbs = @import("Limbs.zig");
const Limb = Limbs.Limb;

const tag = .heap;
const log = std.log.scoped(tag);

const Value = union {
    limbs: [limb_count]Limb,
    pair_list: PairList,

    const PairList = std.ArrayList(struct { Limbs, Limbs });
    const limb_count = @sizeOf(PairList) / @sizeOf(Limb);
    comptime {
        assert(limb_count >= 1);
    }
};

/// small -> limbs
/// large -> pair_list
map: std.AutoHashMap(Integer, Value),

pub fn init(allocator: Allocator) Heap {
    return .{ .map = .init(allocator) };
}

pub fn deinit(self: *Heap) void {
    self.map.deinit();
    self.* = undefined;
}

pub fn clear(self: *Heap) void {
    self.map.clearAndFree();
}

/// If there isn't a corresponding key, returns .zero.
pub fn retrieve(self: *Heap, limbs: Limbs) Limbs {
    log.debug("Heap.retrieve: key={f}", .{limbs});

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
    log.debug("Heap.store: key={f} value={f}", .{ key, value });

    if (value.inner.len <= Value.limb_count) if (key.small()) |small_key| {
        var v: Value = .{ .limbs = @splat(value.signext()) };
        @memcpy(v.limbs[0..value.inner.len], value.inner);
        return try self.map.put(@bitCast(small_key), v);
    };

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

pub fn format(self: Heap, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    if (self.map.count() == 0) {
        try writer.writeAll("----- empty heap ------");
    } else {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            const k, const v = .{ entry.key_ptr.*, entry.value_ptr.* };
            if (k.tag.isSmall()) {
                const int: Limbs.SignedLimb = @bitCast(k);
                try writer.print("{}: {f}\n", .{ int, Limbs.init(&v.limbs).normalize() });
            } else {
                for (v.pair_list.items) |kv| {
                    try writer.print("{f}: {f}\n", kv);
                }
            }
        }
    }
    try writer.flush();
}

/// Different from other Integer types, this Integer type needs no storage and is completely
/// derived from limbs, but it's not unique for every limbs.
const Integer = packed struct {
    payload: packed union { _: Limbs.Small, hash: Hash },
    tag: Limbs.Tag,

    const Hash = @Int(.unsigned, @bitSizeOf(Limbs.Small));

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
            .tag = .init(limbs.signbit()),
            .payload = .{
                .hash = @truncate(limbs.hash()),
            },
        };
    }
};
