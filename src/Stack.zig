//! Stack of big integers for whitespace VM in the style of Programming without Pointers.
//! All arthmetic operations are implemented on Stack.  Memory out of stack is not used when
//! doing add, sub, mul, div, mod.  So BufferFirstAllocator is suitable for this Stack.
//!
//! Integer is represented in sentinel-encoded form on Stack.  Then sentinel indicates the
//! length of limbs.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Stack = @This();
const Limbs = @import("Limbs.zig");
const Limb = Limbs.Limb;
const SignedLimb = Limbs.SignedLimb;
const DoubleLimb = Limbs.DoubleLimb;
const SignedDoubleLimb = Limbs.SignedDoubleLimb;

pub const tag = .stack;
const log = std.log.scoped(tag);

storage: std.array_list.Managed(Limbs.Limb),

pub const Index = enum(u32) { _ };

pub const Iterator = struct {
    stack: *const Stack,
    index: usize,

    pub fn nextIndex(it: *Iterator) ?Index {
        if (it.index == 0) return null;
        it.index -= 1;
        const result: Index = @enumFromInt(it.index);
        const p = it.stack.at(result);
        if (!p.tag.isSmall()) it.index -= p.payload.len;
        return result;
    }

    fn nextInt(it: *Iterator) ?*Integer {
        return it.stack.at(it.nextIndex() orelse return null);
    }

    pub fn next(it: *Iterator) ?Limbs {
        return (it.nextInt() orelse return null).asLimbs();
    }
};

pub fn iterate(self: *const Stack) Iterator {
    return .{ .stack = self, .index = self.storage.items.len };
}

pub fn init(allocator: Allocator) Stack {
    return .{ .storage = .init(allocator) };
}

pub fn deinit(self: *Stack) void {
    self.storage.deinit();
    self.* = undefined;
}

pub fn clear(self: *Stack) void {
    self.storage.clearAndFree();
}

pub fn empty(self: Stack) bool {
    return self.storage.items.len == 0;
}

pub fn count(self: Stack) usize {
    var it = self.iterate();
    var result: usize = 0;
    while (it.nextIndex()) |_| result += 1;
    return result;
}

/// - get() for external use
/// - at() for internal use
/// get() = at() then lookup()
pub fn get(self: Stack, index: Index) Limbs {
    return self.at(index).asLimbs();
}

fn lookup(self: Stack, int: *Integer) Limbs {
    _ = self;
    return int.asLimbs();
}

/// - get() for external use
/// - at() for internal use
fn at(self: Stack, index: Index) *Integer {
    log.debug("Stack.at: limbs={f} index={}", .{
        self.lookup(@ptrCast(&self.storage.items.ptr[@intFromEnum(index)])),
        @intFromEnum(index),
    });
    // Index may be out of range of items but within capability.
    // There are valid data in capability.
    return @ptrCast(&self.storage.items.ptr[@intFromEnum(index)]);
}

pub fn getLast(self: Stack) Limbs {
    return self.get(self.lastIndex());
}

pub fn getLastTwo(self: Stack) [2]Limbs {
    const next, const last = self.lastTwoInt();
    return .{ next.asLimbs(), last.asLimbs() };
}

pub fn lastIndex(self: Stack) Index {
    return @enumFromInt(self.storage.items.len - 1);
}

pub fn push(self: *Stack, limb: SignedLimb) Allocator.Error!void {
    log.debug("Stack.push: int={} limb={}", .{ Integer, limb });
    const i: Integer = @bitCast(limb);
    if (i.tag.isSmall()) {
        return try self.storage.append(@bitCast(i));
    } else {
        return try self.pushLimbs(.init(@ptrCast(&limb)));
    }
}

/// limbs shouldn't be within storage.  Use dup() in that case.
pub fn pushLimbs(self: *Stack, limbs: Limbs) Allocator.Error!void {
    log.debug("Stack.pushLimbs: {} {f}", .{ Integer, limbs });
    try self.storage.ensureUnusedCapacity(limbs.inner.len + 1);
    const slice = self.storage.addManyAsSliceAssumeCapacity(limbs.inner.len);
    errdefer self.storage.items.len -= limbs.inner.len;
    const i: Integer = .{
        .tag = .init(limbs.signbit()),
        .payload = .{ .len = @intCast(limbs.inner.len) },
    };
    self.storage.appendAssumeCapacity(@bitCast(i));
    errdefer self.storage.items.len -= 1;
    @memcpy(slice, limbs.inner);
    self.normalizeLast();
}

pub fn dup(self: *Stack, index_from_top: usize) Allocator.Error!void {
    var it = self.iterate();
    for (0..index_from_top) |_| _ = it.next();
    const index = it.nextIndex().?;
    return try self.dupByIndex(index);
}

pub fn dupByIndex(self: *Stack, index: Index) Allocator.Error!void {
    log.debug("Stack.dup: limbs={f} index={}", .{
        self.at(index).asLimbs(),
        @intFromEnum(index),
    });
    const p = self.at(index);
    const slice = try self.storage.addManyAsSlice(p.sliceLen());
    @memcpy(slice, self.at(index).asSlice());
}

pub fn slide(self: *Stack, n: usize) void {
    log.debug("Stack.slide: n={}", .{n});
    if (n == 0) return;
    var it = self.iterate();
    const last = it.nextInt().?;
    var len: usize = 0;
    for (0..n) |_| len += it.nextInt().?.sliceLen();
    const slice = last.asSlice();
    @memmove(slice.ptr - len, slice);
    self.storage.items.len -= len;
}

pub fn reverse(self: *Stack, begin: usize, end: usize) void {
    log.debug("Stack.reverse: begin={} end={}", .{ begin, end });
    if (end - begin <= 1) return;
    var it = self.iterate();
    var begin_len: usize = 0;
    var len: usize = 0;
    for (0..begin) |_| begin_len += it.nextInt().?.sliceLen();
    for (begin..end) |_| len += it.nextInt().?.sliceLen();

    const begin_offset = self.storage.items.len - begin_len - len;
    std.mem.reverse(Limb, self.storage.items[begin_offset..][0..len]);

    var n: usize = 0;
    var i = begin_offset;
    while (i != begin_offset + len) {
        const int = self.at(@enumFromInt(i));
        std.mem.reverse(Limb, self.storage.items[i..][0..int.sliceLen()]);
        i += int.sliceLen();
        n += 1;
    }
    assert(n == end - begin);
}

pub fn swapLastTwo(self: *Stack) void {
    self.reverse(0, 2);
}

pub fn pop(self: *Stack) void {
    if (self.empty()) {
        log.debug("Stack.pop: empty", .{});
        return;
    }
    log.debug("Stack.pop: limbs={f}", .{self.at(self.lastIndex()).*});
    self.storage.items.len -= self.at(self.lastIndex()).asSlice().len;
}

fn lastTwoIndice(self: Stack) [2]Index {
    const last = self.lastIndex();
    return .{ @enumFromInt(@intFromEnum(last) - self.at(last).asSlice().len), last };
}

fn lastTwoInt(self: Stack) [2]*Integer {
    const next, const last = self.lastTwoIndice();
    return .{ self.at(next), self.at(last) };
}

/// Allocating storage will invalidate the result.  If inplace, never throw an Allocator.Error
/// since the result will use the space of lhs and rhs.
fn preserveSpaceForArithmetic(
    self: *Stack,
    lhs: *Integer,
    rhs: *Integer,
    comptime inplace: bool,
    comptime op: enum { add_sub, mul, div, mod, moddiv },
) Allocator.Error![]Limbs.Limb {
    log.debug("Stack.preserveSpaceForArithmetic: lhs={f} rhs={f} inplace={} op={t}", .{
        lhs.asLimbs(),
        rhs.asLimbs(),
        inplace,
        op,
    });
    assert(!lhs.tag.isSmall() or !rhs.tag.isSmall());
    const lhs_limbs, const rhs_limbs = .{ lhs.asLimbs(), rhs.asLimbs() };

    const preserved_len = switch (op) { // diff is the unused capability if inplace
        .add_sub => @max(lhs_limbs.inner.len, rhs_limbs.inner.len) + 1, // diff >= 1
        .mul => lhs_limbs.inner.len + rhs_limbs.inner.len, // diff >= 1
        .div => lhs_limbs.inner.len + 1, // diff >= 1
        .mod => rhs_limbs.inner.len + 1, // diff >= 1
        .moddiv => lhs_limbs.inner.len + rhs_limbs.inner.len + 1, // diff >= 0
    };

    if (inplace) {
        const a, const b = .{ lhs.asSlice(), rhs.asSlice() };
        assert(a.ptr + a.len == b.ptr);
        assert(a.len + b.len >= preserved_len);
        self.storage.items.len = a.ptr - self.storage.items.ptr + preserved_len;
        return a.ptr[0..preserved_len];
    }

    return try self.storage.addManyAsSlice(preserved_len);
}

/// Normalize and possibly convert it to Small.
fn normalizeLast(self: *Stack) void {
    const p = self.at(self.lastIndex());
    const limbs = p.asLimbs();
    const normalized_limbs = limbs.normalize();
    if (normalized_limbs.inner.len == 1) {
        const i: Integer = @bitCast(normalized_limbs.inner[0]);
        if (i.tag.isSmall()) {
            self.pop();
            self.storage.appendAssumeCapacity(@bitCast(i));
            return;
        }
    }

    const diff = limbs.inner.len - normalized_limbs.inner.len;
    self.storage.items.len -= diff;
    const new_p = self.at(self.lastIndex());
    new_p.* = p.*;
    new_p.payload.len = @intCast(normalized_limbs.inner.len);
}

/// If inplace, lhs and rhs will be invalidated and the result never throw an error
fn implAddSub(
    self: *Stack,
    lhs_index: Index,
    rhs_index: Index,
    comptime inplace: bool,
    comptime op: enum { add, sub },
) Allocator.Error!void {
    log.debug("Stack.implAddSub: lhs_index={} rhs_index={} inplace={} op={t}", .{
        @intFromEnum(lhs_index),
        @intFromEnum(rhs_index),
        inplace,
        op,
    });
    if (inplace) assert(std.mem.eql(Index, &self.lastTwoIndice(), &.{ lhs_index, rhs_index }));

    const lhs, const rhs = .{ self.at(lhs_index), self.at(rhs_index) };

    if (lhs.tag.isSmall() and rhs.tag.isSmall()) {
        const sum = switch (op) {
            .add => std.math.add(SignedLimb, @bitCast(lhs.*), @bitCast(rhs.*)),
            .sub => std.math.sub(SignedLimb, @bitCast(lhs.*), @bitCast(rhs.*)),
        } catch unreachable;
        if (inplace) {
            self.pop();
            self.pop();
        }
        return try self.push(sum);
    }

    const slice = try self.preserveSpaceForArithmetic(
        lhs,
        rhs,
        inplace,
        .add_sub,
    );

    const limbs_a = self.get(lhs_index);
    const limbs_b = self.get(rhs_index);
    const slice_a = limbs_a.inner;
    const slice_b = limbs_b.inner;
    const ext_a = limbs_a.signext();
    const ext_b = limbs_b.signext();

    var carry: u1 = switch (op) {
        .add => 0,
        .sub => 1,
    };
    for (slice, 0..) |*p, i| {
        // unsigned Limb is used for big integer's limb calculation
        const a = if (i < slice_a.len) slice_a[i] else ext_a;
        const b = if (i < slice_b.len) slice_b[i] else ext_b;
        const sum, const overflow = @addWithOverflow(a, switch (op) {
            .add => b,
            .sub => ~b,
        });
        p.*, carry = @addWithOverflow(sum, carry);
        assert(carry == 0 or overflow == 0);
        carry += overflow;
    }

    const i: Integer = .{
        .tag = .init(Limbs.init(slice).signbit()),
        .payload = .{ .len = @intCast(slice.len) },
    };
    try self.storage.append(@bitCast(i));
    self.normalizeLast();
}

pub fn add(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    try self.addByIndices(lhs, rhs);
}

pub fn sub(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    try self.subByIndices(lhs, rhs);
}

pub fn addByIndices(self: *Stack, lhs_index: Index, rhs_index: Index) Allocator.Error!void {
    try self.implAddSub(lhs_index, rhs_index, false, .add);
}

pub fn subByIndices(self: *Stack, lhs_index: Index, rhs_index: Index) Allocator.Error!void {
    try self.implAddSub(lhs_index, rhs_index, false, .sub);
}

pub fn addInplace(self: *Stack) void {
    const lhs, const rhs = self.lastTwoIndice();
    self.implAddSub(lhs, rhs, true, .add) catch unreachable;
}

pub fn subInplace(self: *Stack) void {
    const lhs, const rhs = self.lastTwoIndice();
    self.implAddSub(lhs, rhs, true, .sub) catch unreachable;
}

/// Only negative to positive may throw an error.
pub fn negate(
    self: *Stack,
    index: Index,
    comptime inplace: bool,
) Allocator.Error!void {
    log.debug("Stack.negate: limbs={f} index={} inplace={}", .{
        self.at(index).asLimbs(),
        @intFromEnum(index),
        inplace,
    });
    var slice = blk: {
        const int = self.at(index);
        if (int.tag.isSmall()) {
            if (inplace) self.pop();
            // the first bitCast is the same as @intCast because tag is 2 bits, there is 1 bit extra
            return try self.push(@bitCast(-@as(SignedLimb, @bitCast(int.*))));
        }
        const preserved_len = int.asLimbs().inner.len + 1;
        assert(preserved_len == int.sliceLen());
        break :blk if (inplace) self.at(index).asSlice() else try self.storage.addManyAsSlice(preserved_len);
    };

    const int = self.at(index);
    const signbit = int.tag.signbit();

    slice.len -= 1;
    var carry: u1 = 1;
    for (slice, int.asLimbs().inner) |*p, limb| {
        p.*, carry = @addWithOverflow(~limb, carry);
    }

    if (Limbs.init(slice).signbit() == signbit) {
        @branchHint(.unlikely);
        assert(signbit != 0); // else an unnormalized zero
        slice.ptr[slice.len] = 0;
        slice.len += 1;
    } else _ = self.storage.pop().?;

    const i: Integer = .{
        .tag = .pos_large,
        .payload = .{ .len = @intCast(slice.len) },
    };
    try self.storage.append(@bitCast(i));
    self.normalizeLast();
}

pub fn abs(
    self: *Stack,
    index: Index,
    comptime inplace: bool,
) Allocator.Error!void {
    log.debug("Stack.abs: limbs={f} index={} inplace={}", .{
        self.at(index).asLimbs(),
        @intFromEnum(index),
        inplace,
    });
    const int = self.at(index);
    if (int.tag.signbit() != 0) return try self.negate(index, inplace);
    if (!inplace) try self.dupByIndex(index);
}

fn implMul(
    self: *Stack,
    lhs_index: Index,
    rhs_index: Index,
) Allocator.Error!void {
    log.debug("Stack.implMul: lhs_index={} rhs_index={}", .{
        @intFromEnum(lhs_index),
        @intFromEnum(rhs_index),
    });
    const inplace = true;
    if (inplace) assert(std.mem.eql(Index, &self.lastTwoIndice(), &.{ lhs_index, rhs_index }));

    const lhs, const rhs = .{ self.at(lhs_index), self.at(rhs_index) };
    if (lhs.tag.isSmall() and rhs.tag.isSmall()) {
        const prod = std.math.mulWide(SignedLimb, @bitCast(lhs.*), @bitCast(rhs.*));
        if (inplace) {
            self.pop();
            self.pop();
        }
        const p: DoubleLimb = @bitCast(prod);
        return try self.pushLimbs(.init(&.{ @truncate(p), @intCast(p >> @bitSizeOf(Limb)) }));
    }

    const signbit = lhs.tag.signbit() ^ rhs.tag.signbit();
    try self.abs(lhs_index, false);
    const lhs_abs_index = self.lastIndex();
    try self.abs(rhs_index, false);
    const rhs_abs_index = self.lastIndex();

    const slice = try self.preserveSpaceForArithmetic(
        self.at(lhs_index),
        self.at(rhs_index),
        inplace,
        .mul,
    );

    const lhs_abs_limbs = self.get(lhs_abs_index).inner;
    const rhs_abs_limbs = self.get(rhs_abs_index).inner;

    assert(@intFromPtr(slice.ptr + slice.len) <= @intFromPtr(lhs_abs_limbs.ptr));
    @memset(slice, 0);

    for (lhs_abs_limbs, 0..) |a, i| for (rhs_abs_limbs, 0..) |b, j| {
        if (a == 0 or b == 0) continue; // including the signext for minInt(signed), so k is within range
        var k = i + j;
        const value = std.math.mulWide(Limb, a, b);
        slice[k], var carry: Limb = @addWithOverflow(slice[k], @as(Limb, @truncate(value)));
        carry += @intCast(value >> @bitSizeOf(Limb));
        while (carry != 0) {
            k += 1;
            assert(k < slice.len); // otherwise carry is 0
            slice[k], carry = @addWithOverflow(slice[k], carry);
        }
        assert(carry == 0);
    };

    const i: Integer = .{
        .tag = .pos_large,
        .payload = .{ .len = @intCast(slice.len) },
    };
    try self.storage.append(@bitCast(i));
    self.normalizeLast(); // looks like only 0 will be normalized
    if (signbit != 0) self.negate(self.lastIndex(), true) catch unreachable;
}

pub fn mulInplace(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    // multipling two smalls may throw an error
    try self.implMul(lhs, rhs);
}

/// Semantically same as @divTrunc and @rem.  The div and mod result is the last and the
/// next to last, respectively.
///
/// TODO the implementation is very slow, refactor to Knuth D
fn implModDiv(
    self: *Stack,
    lhs_index: Index,
    rhs_index: Index,
) Allocator.Error!void {
    log.debug("Stack.implModDiv: lhs_index={} rhs_index={}", .{
        @intFromEnum(lhs_index),
        @intFromEnum(rhs_index),
    });
    const inplace = true;
    if (inplace) assert(std.mem.eql(Index, &self.lastTwoIndice(), &.{ lhs_index, rhs_index }));

    const lhs, const rhs = .{ self.at(lhs_index), self.at(rhs_index) };
    if (lhs.tag.isSmall() and rhs.tag.isSmall()) {
        const lhs_limb: SignedLimb = @bitCast(lhs.*);
        const rhs_limb: SignedLimb = @bitCast(rhs.*);
        const div = @divTrunc(lhs_limb, rhs_limb);
        const mod = @rem(lhs_limb, rhs_limb);
        if (inplace) {
            self.pop();
            self.pop();
        }
        try self.push(mod);
        try self.push(div);
        return;
    }

    const r_len = rhs.sliceLen();

    const lhs_signbit = lhs.tag.signbit();
    const rhs_signbit = rhs.tag.signbit();
    const signbit = lhs_signbit ^ rhs_signbit;
    try self.abs(lhs_index, false);
    const lhs_abs_index = self.lastIndex();
    try self.abs(rhs_index, false);
    const rhs_abs_index = self.lastIndex();

    const slice = try self.preserveSpaceForArithmetic(
        self.at(lhs_index),
        self.at(rhs_index),
        inplace,
        .moddiv,
    );

    @memset(slice, 0);

    // Different from other arithmetic operations, the mod's Integer is in the middle of slice.
    // However, during the calculation, one extra bit is used by R.
    const r = slice[0..r_len];
    const q = slice[r_len..];
    // r.len - rhs_limbs.len = 0(small) or 1(large)
    // rhs_abs_limbs.len - rhs_limbs.len = 0 or 1(positive signext, less than @bitSizeOf(Limb))
    // r.len - rhs_abs_limbs.len = 0 or 1 (but one extra bit for sure)
    // So, r has at least one extra bit, whether it comes from large's Integer or small's tag.

    const lhs_abs_limbs = self.get(lhs_abs_index);
    const rhs_abs_limbs = self.get(rhs_abs_index);

    const r_limbs: Limbs = .init(r);
    const r_result = r[0..rhs_abs_limbs.inner.len];

    // for i = bitlen(A)..0:
    //     j = i - 1
    //     R <<= 1
    //     if A[j] == 1:
    //         R[0] |= 1
    //     if R >= B:
    //         R -= B
    //         Q[j] = 1
    //     else:
    //         Q[j] = 0

    var i: usize = lhs_abs_limbs.inner.len;
    while (i != 0) {
        i -= 1;
        const a = lhs_abs_limbs.inner[i];
        var bit: u16 = if (i == lhs_abs_limbs.inner.len - 1) @bitSizeOf(Limb) - @clz(a) else @bitSizeOf(Limb);
        while (bit != 0) {
            bit -= 1;

            // R <<= 1
            var carry: u1 = 0;
            for (r) |*p| {
                p.*, const overflow = @shlWithOverflow(p.*, 1);
                p.* |= carry;
                carry = overflow;
            }

            // R[0] |= 1
            if ((a >> @intCast(bit)) & 1 != 0) r[0] |= 1;
            carry = 0;

            // R -= B
            if (r_limbs.normalize().order(rhs_abs_limbs).compare(.gte)) {
                for (r_result, rhs_abs_limbs.inner) |*p, b| {
                    const sum, carry = @addWithOverflow(carry, b);
                    p.*, const overflow = @subWithOverflow(p.*, sum);
                    assert(carry == 0 or overflow == 0);
                    carry += overflow;
                }
                // there is one extra bit and this bit is bound to be 1, because R >= B
                if (carry != 0) r_result.ptr[r_result.len] -= 1;
                // Q[j] = 1
                q[i] |= @as(Limb, 1) << @intCast(bit);
            }
        }
    }

    // r has one possible extra bit than r_result, thus one possible limb.
    // After computation, the one extra limb is bound to be 0 (if there is one)
    assert(r[r.len - 1] == 0 or r.len == 1);

    // if lhs < 0, rem = -rem
    if (lhs_signbit != 0 and !Limbs.init(r_result).normalize().eql(.zero)) {
        var carry: u1 = 1;
        for (r_result) |*p| {
            p.*, carry = @addWithOverflow(~p.*, carry);
        }
        assert(carry == 0);
    }

    if (r.len == 1) {
        assert(@as(Integer, @bitCast(r[0])).tag.isSmall());
    } else {
        assert(r.len != 0);
        const r_i: Integer = .{
            .tag = .pos_large,
            .payload = .{ .len = @intCast(r.len - 1) },
        };
        // haven't normalized
        r[r.len - 1] = @bitCast(r_i);
    }

    const q_i: Integer = .{
        .tag = .pos_large,
        .payload = .{ .len = @intCast(q.len) },
    };

    try self.storage.append(@bitCast(q_i));
    self.normalizeLast(); // looks like only 0 will be normalized
    if (signbit != 0) self.negate(self.lastIndex(), true) catch unreachable;
}

pub fn divInplace(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    // multipling two smalls may throw an error
    try self.implModDiv(lhs, rhs);
    self.slide(1);
}

pub fn modInplace(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    // multipling two smalls may throw an error
    try self.implModDiv(lhs, rhs);
    self.pop();
    self.normalizeLast();
}

fn modDiv(self: *Stack) Allocator.Error!void {
    const lhs, const rhs = self.lastTwoIndice();
    // multipling two smalls may throw an error
    try self.implModDiv(lhs, rhs);
}

pub fn format(self: Stack, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    if (self.empty()) {
        _ = try writer.write("----- empty stack -----");
        return try writer.flush();
    }

    _ = try writer.write("----- stack top -----\n");
    const width = std.math.log10_int(self.count()) + 1;
    var it = self.iterate();
    var i: usize = 0;
    while (it.next()) |limbs| : (i += 1) {
        try writer.print(
            "{[i]: >[width]}: {[limbs]f}\n",
            .{ .i = i, .width = width, .limbs = limbs },
        );
    }
    _ = try writer.write("---- stack bottom ---");
    try writer.flush();
}

/// Input an Integer in base 10.
pub fn inInt(self: *Stack, reader: *std.Io.Reader) !void {
    log.debug("Stack.inInt: start", .{});
    defer log.debug("Stack.inInt: end", .{});

    const max10, const width = comptime blk: {
        var i = 1;
        var width = 0;
        while (true) {
            const j = std.math.mul(SignedLimb, i, 10) catch break;
            if (!@as(Integer, @bitCast(j)).tag.isSmall()) break;
            i = j;
            width += 1;
        }
        break :blk .{ i, width };
    };

    var signbit: u1 = undefined;
    while (reader.peekByte()) |byte| switch (byte) {
        ' ', '\t', '\n' => reader.toss(1),
        '-' => {
            signbit = 1;
            reader.toss(1);
            break;
        },
        '0'...'9' => {
            signbit = 0;
            break;
        },
        else => {
            log.err("inInt: invalid character {c}", .{byte});
            return error.InvalidInteger;
        },
    } else |e| return e;

    var push_count: usize = 0;
    var w: std.math.IntFittingRange(0, width) = 0;
    var number: SignedLimb = 0;
    while (reader.takeByte()) |byte| switch (byte) {
        '0'...'9' => |c| {
            number = number * 10 + (c - '0');
            w += 1;
            if (w == width) {
                try self.push(number);
                push_count += 1;
                number = 0;
                w = 0;
            }
        },
        else => break,
    } else |e| switch (e) {
        error.ReadFailed => return error.ReadFailed,
        error.EndOfStream => {},
    }

    const mul_diff = std.math.powi(SignedLimb, 10, width - w) catch unreachable;
    number *= mul_diff;
    try self.push(number);
    push_count += 1;

    self.reverse(0, push_count);

    for (1..push_count) |_| {
        try self.push(max10);
        try self.mulInplace();
        self.addInplace();
    }

    try self.push(mul_diff);
    try self.divInplace();

    if (signbit != 0) self.negate(self.lastIndex(), true) catch unreachable;
}

/// Output last Integer in base 10.
pub fn outLast(self: *Stack, writer: *std.Io.Writer) (Allocator.Error || std.Io.Writer.Error)!void {
    log.debug("Stack.inInt: start", .{});
    defer log.debug("Stack.inInt: end", .{});

    const max10, const width: usize = comptime blk: {
        var i = 1;
        var width = 0;
        while (true) {
            const j = std.math.mul(SignedLimb, i, 10) catch break;
            if (!@as(Integer, @bitCast(j)).tag.isSmall()) break;
            i = j;
            width += 1;
        }
        break :blk .{ i, width };
    };

    const last_index = self.lastIndex();
    if (self.at(last_index).tag.signbit() != 0) try writer.writeByte('-');
    try self.abs(last_index, false);

    while (!self.getLast().isSmall()) {
        try self.push(max10);
        try self.modDiv();
    }

    var first = true;
    while (true) {
        const last = self.getLast().small().?;
        try writer.print("{[0]:0>[1]}", .{
            @as(Limb, @bitCast(last)), // bitCast to unsigned type to avoid sign in filling format
            if (first) null else width,
        });
        first = false;

        self.pop();
        if (self.lastIndex() == last_index) break;
    }

    try writer.flush();
}

const endian = @import("decode.zig").endian;

pub fn dump(self: Stack, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeInt(u32, @intCast(self.storage.items.len), endian);
    try writer.writeSliceEndian(Limb, self.storage.items, endian);
    try writer.flush();
}

pub fn load(reader: *std.Io.Reader, allocator: Allocator) std.Io.Reader.ReadAllocError!Stack {
    const len = try reader.takeInt(u32, endian);
    const slice = try reader.readSliceEndianAlloc(allocator, Limb, len, endian);
    return .{ .storage = .fromOwnedSlice(slice) };
}

comptime {
    assert(@bitSizeOf(Integer) == @bitSizeOf(Limb));
    assert(@alignOf(Integer) == @alignOf(Limb));
}

/// The sentinel on Stack.  Memory before the Integer is the payload for large Integer.
const Integer = packed struct {
    payload: packed union { _: Limbs.Small, len: Len },
    /// highest two bits
    tag: Limbs.Tag,

    const Len = @Int(.unsigned, @bitSizeOf(Limbs.Small));
    const TooManyIntegers = error{TooManyIntegers};

    /// Integer must be in storage
    fn asLimbs(i: *const Integer) Limbs {
        if (i.tag.isSmall()) return .init(@ptrCast(i[0..1]));
        const p: [*]const Limb = @ptrCast(i);
        return .init((p - i.payload.len)[0..i.payload.len]);
    }

    /// including Integer itself for large
    fn asSlice(i: *Integer) []Limb {
        if (i.tag.isSmall()) return @ptrCast(i[0..1]);
        const p: [*]Limb = @ptrCast(i);
        return (p - i.payload.len)[0 .. i.payload.len + 1];
    }

    fn sliceLen(i: *Integer) usize {
        if (i.tag.isSmall()) return 1;
        return i.payload.len + 1;
    }

    pub fn format(self: Integer, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.tag.isSmall()) {
            const signed: SignedLimb = @bitCast(self);
            try writer.print("small({})", .{signed});
        } else {
            try writer.print("len({})", .{self.payload.len});
        }
        try writer.flush();
    }
};

test "double repeatedly" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    try stack.push(1);

    for (1..10000) |i| {
        try stack.dup(0);
        stack.addInplace();
        const a = stack.getLast();

        const slice = a.inner;
        const idx = i / @bitSizeOf(Limbs.Limb);
        try testing.expect(slice[idx] == @as(Limbs.Limb, 1) << @intCast(i % @bitSizeOf(Limbs.Limb)));
        try testing.expect(std.mem.allEqual(Limbs.Limb, slice[0..idx], 0));
        try testing.expect(std.mem.allEqual(Limbs.Limb, slice[idx + 1 ..], 0));
    }
}

test "edge cases" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    const cases = [_]SignedLimb{
        0,
        1,
        -1,
        std.math.maxInt(SignedLimb),
        std.math.minInt(SignedLimb),
        std.math.maxInt(SignedLimb) - 1,
        std.math.minInt(SignedLimb) + 1,
    };

    for (cases) |a| for (cases) |b| {
        {
            try stack.push(a);
            const a_index = stack.lastIndex();
            try stack.push(b);
            const b_index = stack.lastIndex();

            try stack.addByIndices(a_index, b_index);
            const sum_index = stack.lastIndex();
            try testing.expectEqual(
                @as(SignedDoubleLimb, a) + b,
                stack.get(sum_index).cast(SignedDoubleLimb).?,
            );
            stack.pop();

            try stack.subByIndices(a_index, b_index);
            const diff_index = stack.lastIndex();
            try testing.expectEqual(
                @as(SignedDoubleLimb, a) - b,
                stack.get(diff_index).cast(SignedDoubleLimb).?,
            );
            stack.pop();

            try stack.mulInplace();
            try testing.expectEqual(
                @as(SignedDoubleLimb, a) * b,
                stack.getLast().cast(SignedDoubleLimb).?,
            );
        }

        if (b == 0) continue;

        {
            try stack.push(a);
            try stack.push(b);

            try stack.divInplace();
            try testing.expectEqual(
                @divTrunc(@as(SignedDoubleLimb, a), b),
                stack.getLast().cast(SignedDoubleLimb).?,
            );
        }

        {
            try stack.push(a);
            try stack.push(b);

            try stack.modInplace();
            try testing.expectEqual(
                @rem(@as(SignedDoubleLimb, a), b),
                stack.getLast().cast(SignedDoubleLimb).?,
            );
        }
    };
}

test "long carry propagation" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    // 0xffff...ffff
    const limbs: [64]Limb = @splat(~@as(Limb, 0));
    _ = try stack.pushLimbs(.init(&limbs));

    _ = try stack.push(1);
    stack.addInplace();
    const result = stack.getLast();

    try testing.expectEqual(1, result.inner.len);
    try testing.expectEqual(0, result.inner[0]);
    try testing.expectEqual(.eq, result.order(.zero));
}

test "normalization preserves sign" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    const z: Limbs.Limb = 0;
    // ffff...ffff000...000
    var limbs = [_]Limbs.Limb{ 0, ~z, ~z, ~z };

    try stack.pushLimbs(.init(&limbs));

    const slice = stack.getLast().inner;
    try testing.expectEqualSlices(Limbs.Limb, &.{ 0, ~z }, slice);
}

test "random fuzz add/sub" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const r = prng.random();

    for (0..10_000) |_| {
        const a = r.int(Limbs.SignedLimb);
        const b = r.int(Limbs.SignedLimb);

        try stack.push(a);
        defer stack.pop();
        try stack.push(b);
        defer stack.pop();

        try stack.add();
        const sum = stack.getLast();
        try testing.expectEqual(@as(i128, a) + b, sum.cast(i128).?);
        stack.pop();

        try stack.sub();
        const diff = stack.getLast();
        try testing.expectEqual(@as(i128, a) - b, diff.cast(i128).?);
        stack.pop();
    }
    try testing.expect(stack.empty());
}

fn bigIntToArray(a: anytype) [@sizeOf(@TypeOf(a)) / @sizeOf(Limbs.Limb)]Limbs.Limb {
    const T = @TypeOf(a);
    if (@typeInfo(T).int.signedness != .signed) @compileError("only signed type is allowed");
    var limb: [@sizeOf(T) / @sizeOf(Limbs.Limb)]Limbs.Limb = undefined;
    var b: @Int(.unsigned, @bitSizeOf(T)) = @bitCast(a);
    for (&limb) |*p| {
        p.* = @truncate(b);
        b >>= @bitSizeOf(Limbs.Limb);
    }
    return limb;
}

fn uniformInt(rng: std.Random, T: type) T {
    var x: T = 0;
    rng.bytes(std.mem.asBytes(&x));
    return x;
}

test "random fuzz add/sub, but larger" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        const DoubleInt = @Int(.signed, 2 * @bitSizeOf(SingleInt));
        for (0..10_000) |_| {
            const a = uniformInt(rand, SingleInt);
            const b = uniformInt(rand, SingleInt);

            const limb_a = bigIntToArray(a);
            const limb_b = bigIntToArray(b);

            try stack.pushLimbs(.init(&limb_a));
            defer stack.pop();
            try stack.pushLimbs(.init(&limb_b));
            defer stack.pop();

            try stack.add();
            const sum = stack.getLast();
            try testing.expectEqual(@as(DoubleInt, a) + b, sum.cast(DoubleInt).?);
            stack.pop();

            try stack.sub();
            const diff = stack.getLast();
            try testing.expectEqual(@as(DoubleInt, a) - b, diff.cast(DoubleInt).?);
            stack.pop();
        }
        try testing.expect(stack.empty());
    }
}

test "inplace correctness" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        for (0..10_000) |_| {
            const a = uniformInt(rand, SingleInt);
            const b = uniformInt(rand, SingleInt);

            const limb_a = bigIntToArray(a);
            const limb_b = bigIntToArray(b);

            {
                try stack.pushLimbs(.init(&limb_a));
                try stack.pushLimbs(.init(&limb_b));
                stack.addInplace();
                const index = stack.lastIndex();
                defer stack.pop();

                try stack.pushLimbs(.init(&limb_a));
                defer stack.pop();
                try stack.pushLimbs(.init(&limb_b));
                defer stack.pop();
                try stack.add();
                const sum = stack.getLast();
                defer stack.pop();
                try testing.expectEqual(.eq, sum.order(stack.get(index)));
            }
            try testing.expect(stack.empty());

            {
                try stack.pushLimbs(.init(&limb_a));
                try stack.pushLimbs(.init(&limb_b));
                stack.subInplace();
                const index = stack.lastIndex();
                defer stack.pop();

                try stack.pushLimbs(.init(&limb_a));
                defer stack.pop();
                try stack.pushLimbs(.init(&limb_b));
                defer stack.pop();
                try stack.sub();
                const diff = stack.getLast();
                defer stack.pop();
                try testing.expectEqual(.eq, diff.order(stack.get(index)));
            }
            try testing.expect(stack.empty());
        }
    }
}

test "order correctness" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        for (0..100_000) |_| {
            const a = uniformInt(rand, SingleInt);
            const b = uniformInt(rand, SingleInt);

            const limb_a = bigIntToArray(a);
            const limb_b = bigIntToArray(b);

            try stack.pushLimbs(.init(&limb_a));
            const a_index = stack.lastIndex();
            try stack.pushLimbs(.init(&limb_b));
            const b_index = stack.lastIndex();

            try testing.expectEqual(
                std.math.order(a, b),
                stack.get(a_index).order(stack.get(b_index)),
            );
        }
    }
}

test "random fuzz mul" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const r = prng.random();

    for (0..10_000) |_| {
        const a = r.int(SignedLimb);
        const b = r.int(SignedLimb);

        try stack.push(a);
        try stack.push(b);

        try stack.mulInplace();
        const prod = stack.getLast();
        try testing.expectEqual(
            std.math.mulWide(SignedLimb, a, b),
            prod.cast(SignedDoubleLimb).?,
        );
        stack.pop();
    }
    try testing.expect(stack.empty());
}

test "random fuzz div" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const r = prng.random();

    for (0..10_000) |_| {
        const a = r.int(SignedLimb);
        const b = while (true) {
            const bb = r.int(SignedLimb);
            if (bb != 0) break bb;
        };

        try stack.push(a);
        try stack.push(b);

        try stack.divInplace();
        const div = stack.getLast();
        try testing.expectEqual(
            @divTrunc(@as(SignedDoubleLimb, a), b),
            div.cast(SignedDoubleLimb).?,
        );
        stack.pop();
    }
    try testing.expect(stack.empty());
}

test "random fuzz mod" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const r = prng.random();

    for (0..10_000) |_| {
        const a = r.int(SignedLimb);
        const b = while (true) {
            const bb = r.int(SignedLimb);
            if (bb != 0) break bb;
        };

        try stack.push(a);
        try stack.push(b);

        try stack.modInplace();
        const mod = stack.getLast();
        try testing.expectEqual(
            @rem(@as(SignedDoubleLimb, a), b),
            mod.cast(SignedDoubleLimb).?,
        );
        stack.pop();
    }
    try testing.expect(stack.empty());
}

test "random fuzz mul/div/mod, but larger" {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        const DoubleInt = @Int(.signed, 2 * @bitSizeOf(SingleInt));
        for (0..10_000) |_| {
            const a = uniformInt(rand, SingleInt);
            const b = while (true) {
                const bb = uniformInt(rand, SingleInt);
                if (bb != 0) break bb;
            };

            const limb_a = bigIntToArray(a);
            const limb_b = bigIntToArray(b);

            {
                try stack.pushLimbs(.init(&limb_a));
                try stack.pushLimbs(.init(&limb_b));
                try stack.mulInplace();
                const result = stack.getLast();
                try testing.expectEqual(std.math.mulWide(SingleInt, a, b), result.cast(DoubleInt).?);
                stack.pop();
            }

            {
                try stack.pushLimbs(.init(&limb_a));
                try stack.pushLimbs(.init(&limb_b));
                try stack.divInplace();
                const result = stack.getLast();
                try testing.expectEqual(@divTrunc(a, b), result.cast(DoubleInt).?);
                stack.pop();
            }

            {
                try stack.pushLimbs(.init(&limb_a));
                try stack.pushLimbs(.init(&limb_b));
                try stack.modInplace();
                const result = stack.getLast();
                try testing.expectEqual(@rem(a, b), result.cast(DoubleInt).?);
                stack.pop();
            }
        }
        try testing.expect(stack.empty());
    }
}

test outLast {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        for (0..10) |_| {
            const a = uniformInt(rand, SingleInt);

            const limb_a = bigIntToArray(a);
            try stack.pushLimbs(.init(&limb_a));

            var allocating: std.Io.Writer.Allocating = .init(testing.allocator);
            defer allocating.deinit();

            try allocating.writer.print("{}", .{a});
            const std_fmt_out = try allocating.toOwnedSlice();
            defer testing.allocator.free(std_fmt_out);

            try stack.outLast(&allocating.writer);
            const stack_out = try allocating.toOwnedSlice();
            defer testing.allocator.free(stack_out);

            try testing.expectEqualStrings(std_fmt_out, stack_out);
        }
    }
}

test inInt {
    const allocator = testing.allocator;
    var stack: Stack = .init(allocator);
    defer stack.deinit();

    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const rand = prng.random();
    inline for (1..8) |i| {
        const SingleInt = @Int(
            .signed,
            @bitSizeOf(Limbs.Limb) * (1 << i),
        );
        for (0..10) |_| {
            const a = uniformInt(rand, SingleInt);

            const limb_a = bigIntToArray(a);
            try stack.pushLimbs(.init(&limb_a));

            var allocating: std.Io.Writer.Allocating = .init(testing.allocator);
            defer allocating.deinit();
            try allocating.writer.print("{}", .{a});
            var reader: std.Io.Reader = .fixed(allocating.written());

            try stack.inInt(&reader);
            try testing.expectEqual(a, stack.getLast().cast(SingleInt));
        }
    }
}
