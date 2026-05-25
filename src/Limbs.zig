//! Limbs are represented in twos complement.

const std = @import("std");
const config = @import("config");
const assert = std.debug.assert;

pub const Limbs = @This();

/// For large integer storage
pub const Limb = @Int(.unsigned, config.limb_bitwidth);
/// For small integer calculation
pub const SignedLimb = @Int(.signed, @bitSizeOf(Limb));
pub const SignedLimbs = []const SignedLimb;
pub const DoubleLimb = @Int(.unsigned, @bitSizeOf(Limb) * 2);
pub const SignedDoubleLimb = @Int(.signed, @bitSizeOf(DoubleLimb));

inner: []const Limb,

pub const zero: Limbs = .init(&.{0});

/// Assert limbs is not empty
pub fn init(inner: []const Limb) Limbs {
    assert(inner.len != 0);
    return .{ .inner = inner };
}

pub fn asSigned(self: Limbs) SignedLimbs {
    return @ptrCast(self.inner);
}

pub fn hash(self: Limbs) u64 {
    return std.hash_map.hashString(std.mem.sliceAsBytes(self.inner));
}

/// Assume both are normalized.
pub fn eql(lhs: Limbs, rhs: Limbs) bool {
    return std.mem.eql(Limb, lhs.inner, rhs.inner);
}

pub fn signext(self: Limbs) Limb {
    return switch (self.signbit()) {
        0 => 0,
        1 => ~@as(Limb, 0),
    };
}

pub fn signedSignext(self: Limbs) SignedLimb {
    return @bitCast(self.signext());
}

pub fn signbit(self: Limbs) u1 {
    const highest: SignedLimb = @bitCast(self.inner[self.inner.len - 1]);
    return @intFromBool(highest < 0);
}

pub fn bitsize(self: Limbs) usize {
    const highest: SignedLimb = @bitCast(self.inner[self.inner.len - 1]);
    return self.inner.len * @bitSizeOf(Limb) - // signext
        @clz(if (highest < 0) ~highest else highest) + // signbit
        1;
}

/// If T isn't big enough to hold limbs without losing accuracy, returns null.
pub fn cast(self: Limbs, T: type) ?T {
    const info = @typeInfo(T).int;
    const bit_size = self.bitsize() - switch (info.signedness) {
        .unsigned => if (self.signbit() != 0) return null else 1,
        .signed => 0,
    };
    if (info.bits < bit_size) return null;

    const ext = self.signext();
    const U = @Int(.unsigned, info.bits);
    var result: U = 0;
    for (0..1 + (info.bits - 1) / @bitSizeOf(Limb)) |i| {
        // @truncate won't break because we've tested bit_size
        const v: U = @truncate(if (i < self.inner.len) self.inner[i] else ext);
        result |= v << @intCast(i * @bitSizeOf(Limb));
    }
    return @bitCast(result);
}

/// Assume limbs are normalized
pub fn order(lhs: Limbs, rhs: Limbs) std.math.Order {
    return std.math.order(rhs.signbit(), lhs.signbit()).differ() orelse {
        const sign_bit = lhs.signbit();
        const o = std.math.order(lhs.inner.len, rhs.inner.len);

        return (if (sign_bit != 0) o.invert() else o).differ() orelse {
            var i = lhs.inner.len;
            while (i != 0) {
                i -= 1;
                return std.math.order(lhs.inner[i], rhs.inner[i]).differ() orelse continue;
            } else return .eq;
        };
    };
}

pub fn normalize(self: Limbs) Limbs {
    const sign_ext = self.signedSignext();
    var i = self.inner.len - 1;
    while (i != 0) : (i -= 1) {
        if (self.asSigned()[i] != sign_ext) break;
        if ((self.asSigned()[i - 1] < 0) != (sign_ext < 0)) break;
    }
    return .init(self.inner[0 .. i + 1]);
}

pub fn format(self: Limbs, writer: *std.Io.Writer) !void {
    var it = std.mem.reverseIterator(self.inner);
    _ = try writer.write("0x");
    while (it.next()) |i| {
        try writer.print("{[0]x:0>[1]}", .{ i, @sizeOf(Limb) * 2 });
    }
    try writer.flush();
}

comptime {
    assert(@bitSizeOf(Limb) != 0);
    assert(@bitSizeOf(Limb) % 8 == 0);
    // TODO It is possible to support Limb bigger than usize, and the code already supports it.
    // TODO It just needs some more @intCast to downcast to usize for indexing and bit manipulation.
    // TODO So, it is an unimplemented feature for now.
    assert(std.math.isPowerOfTwo(@sizeOf(Limb)));
}

pub const Tag = enum(u2) {
    pos_small = 0b00,
    pos_large = 0b01,
    neg_large = 0b10,
    neg_small = 0b11,

    /// Only large Integer needs explicit init, small Integers just @bitCast
    pub fn init(sign_bit: u1) Tag {
        return switch (sign_bit) {
            0 => .pos_large,
            1 => .neg_large,
        };
    }

    pub fn isSmall(self: Tag) bool {
        return switch (self) {
            .pos_small, .neg_small => true,
            .pos_large, .neg_large => false,
        };
    }

    pub fn signbit(self: Tag) u1 {
        return switch (self) {
            .pos_small, .pos_large => 0,
            .neg_small, .neg_large => 1,
        };
    }
};

/// Do not use small directly, since
/// @as(SignedLimb, @intCast(small)) is not always equal to @as(SignedLimb, @bitCast(int))
pub const Small = @Int(.signed, @bitSizeOf(Limb) - @bitSizeOf(Tag));

pub fn isSmall(self: Limbs) bool {
    const TaggedSmall = packed struct { _: Small, tag: Tag };
    return self.inner.len == 1 and @as(TaggedSmall, @bitCast(self.inner[0])).tag.isSmall();
}

pub fn small(self: Limbs) ?SignedLimb {
    return if (self.isSmall()) @bitCast(self.inner[0]) else null;
}
