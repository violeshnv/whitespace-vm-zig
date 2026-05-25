const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Code = @import("Code.zig");
const Stack = @import("Stack.zig");
const Tree = @import("tree.zig").WhiteSpaceTree;
const Limbs = @import("Limbs.zig");
const Limb = Limbs.Limb;
const SignedLimb = Limbs.SignedLimb;

pub const tag = .io;
const log = std.log.scoped(tag);

pub const endian: std.builtin.Endian = .little;

const ReadIntegerError = error{ReadInteger};
const ReadCommandError = error{ReadCommand};

pub fn readCode(
    reader: *std.Io.Reader,
    tree: *Tree,
    allocator: Allocator,
) !?Code {
    log.debug("decode.readCode: start", .{});
    defer log.debug("decode.readCode: end", .{});

    const op = try readOp(reader, tree) orelse return null;
    const limbs: Limbs = if (!op.param)
        undefined
    else if (op.group == .flow)
        try readLabel(reader, allocator)
    else
        try readInteger(reader, allocator);
    return .{ .op = op, .arg = limbs };
}

pub fn readOp(
    reader: *std.Io.Reader,
    tree: *Tree,
) (ReadCommandError || std.Io.Reader.Error)!?Code.Op {
    log.debug("decode.readOp: start", .{});
    defer log.debug("decode.readOp: end", .{});

    while (reader.takeByte()) |byte| {
        const token = std.enums.fromInt(Code.Token, byte) orelse continue;
        const node = tree.update(token) orelse {
            log.err("failed to parse path '{x}'..{t}", .{ tree.path(), token });
            return error.ReadCommand;
        };
        if (node.leaf != Code.Op.invalid) {
            tree.reset();
            return node.leaf;
        }
    } else |e| switch (e) {
        error.ReadFailed => return error.ReadFailed,
        error.EndOfStream => return if (tree.curr.eql(Tree.init.curr)) null else error.ReadCommand,
    }
}

pub fn readInteger(
    reader: *std.Io.Reader,
    allocator: Allocator,
) !Limbs {
    return try readLimbs(
        reader,
        allocator,
        &.{},
        Code.tokenByteToBit,
        @intFromEnum(Code.Token.line_feed),
    );
}

/// Same as readLimbs() - 1 to allow 0 and -0 to be different
pub fn readLabel(
    reader: *std.Io.Reader,
    allocator: Allocator,
) !Limbs {
    const zero, const one = comptime blk: {
        var zero: ?u8 = null;
        var one: ?u8 = null;
        for (0..std.math.maxInt(u8) + 1) |c| {
            if (Code.tokenByteToBit(c)) |t| {
                switch (t) {
                    0 => zero = c,
                    1 => one = c,
                }
                if (zero != null and one != null) break :blk .{ zero.?, one.? };
            }
        } else unreachable;
    };

    return try readLimbs(
        reader,
        allocator,
        &.{ zero, one },
        Code.tokenByteToBit,
        @intFromEnum(Code.Token.line_feed),
    );
}

/// Read limbs from reader until delimiter is found. `prepend` is used to prepend bits
/// before the first bit read from reader.  Then the bits are stored in twos complement
/// in result.
pub fn readLimbs(
    reader: *std.Io.Reader,
    allocator: Allocator,
    prepend: []const u8,
    comptime transform: fn (u8) ?u1,
    comptime delimiter: u8,
) !Limbs {
    log.debug("decode.readLimbs: start prepend={x}", .{prepend});
    defer log.debug("decode.readLimbs: end", .{});
    comptime assert(transform(delimiter) == null);

    var allocating: std.Io.Writer.Allocating = .init(allocator);
    defer allocating.deinit();
    try allocating.writer.writeAll(prepend);

    _ = try reader.streamDelimiter(&allocating.writer, delimiter);
    reader.toss(1);
    const buf = allocating.written();

    var bit_count: usize = 0;
    for (buf) |byte| {
        bit_count += @intFromBool(transform(byte) != null);
    }
    if (bit_count == 0) return .zero;

    const limbs = try allocator.alloc(
        Limb,
        1 + (bit_count - 1) / @bitSizeOf(Limb),
    );
    errdefer allocator.free(limbs);

    const sign, const magnitude = for (buf, 0..) |byte, i| {
        if (transform(byte)) |bit| break .{ bit, buf[i + 1 ..] };
    } else unreachable;

    // highest limb may be not fully populated by following process
    limbs[limbs.len - 1] = 0;

    // magnitude is in big-endian, but limbs need little-endian
    var it = std.mem.reverseIterator(magnitude);
    var i: usize = 0;
    while (it.next()) |byte| {
        const bit = transform(byte) orelse continue;
        const limb_idx = i / @bitSizeOf(Limb);
        const bit_idx = i % @bitSizeOf(Limb);

        switch (bit) {
            0 => limbs[limb_idx] &= ~(@as(Limb, 1) << @intCast(bit_idx)),
            1 => limbs[limb_idx] |= @as(Limb, 1) << @intCast(bit_idx),
        }

        i += 1;
    }

    if (sign != 0) {
        var carry: u1 = 1;
        for (limbs) |*limb| {
            limb.*, carry = @addWithOverflow(~limb.*, carry);
        }
        // negating 0 gets carry == 1
        if (carry != 0) assert(std.mem.allEqual(Limb, limbs, 0));
    }

    return .init(limbs);
}

fn transform01(b: u8) ?u1 {
    return switch (b) {
        '0' => 0,
        '1' => 1,
        else => null,
    };
}

/// Using this, the source codes can be written in [Space] [Tab] [LF] instead of ' ' '\t' '\n'.
pub const HumanReadableConverter = struct {
    source: *std.Io.Reader,
    interface: std.Io.Reader,

    const map: std.StaticStringMapWithEql(u8, std.ascii.eqlIgnoreCase) = .initComptime(.{
        .{ "space", ' ' },
        .{ "tab", '\t' },
        .{ "lf", '\n' },
    });

    pub fn init(reader: *std.Io.Reader, buffer: []u8) HumanReadableConverter {
        assert(reader.buffer.len >= comptime blk: {
            var max = 0;
            for (map.keys()) |k| max = @max(max, k.len);
            break :blk max + 1;
        });
        return .{
            .source = reader,
            .interface = .{
                .vtable = &.{
                    .stream = stream,
                },
                .buffer = buffer,
                .seek = 0,
                .end = 0,
            },
        };
    }

    fn stream(
        interface: *std.Io.Reader,
        writer: *std.Io.Writer,
        limit: std.Io.Limit,
    ) std.Io.Reader.StreamError!usize {
        _ = .{ writer, limit };
        const self: *HumanReadableConverter = @fieldParentPtr("interface", interface);

        for (interface.buffer[interface.end..]) |*p| {
            p.* = while (true) {
                _ = self.source.discardDelimiterInclusive('[') catch |e| switch (e) {
                    error.ReadFailed, error.EndOfStream => return if (interface.bufferedLen() != 0) 0 else e,
                };
                const token = self.source.takeDelimiterExclusive(']') catch |e| switch (e) {
                    error.ReadFailed => return error.ReadFailed,
                    error.EndOfStream => return error.EndOfStream,
                    error.StreamTooLong => unreachable,
                };
                log.debug("read {s} from reader", .{token});
                break map.get(token) orelse continue;
            };
            interface.end += 1;
        }
        return 0;
    }
};

test "readLimbs: small number" {
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(0xdeadbeaf);
    const r = prng.random();
    for (0..1000) |_| {
        // Don't use undefined since we ignore 0xaa in transform01
        var array: [@bitSizeOf(Limb) + 1]u8 = @splat('0');
        array[0] = if (r.boolean()) '1' else '0';
        array[array.len - 1] = ';';
        var set: SignedLimb = 0;
        for (0..@bitSizeOf(Limb) - 1) |i| {
            if (!r.boolean()) continue;
            array[array.len - i - 2] = '1';
            switch (array[0]) {
                '0' => set += @as(SignedLimb, 1) << @intCast(i),
                '1' => set -= @as(SignedLimb, 1) << @intCast(i),
                else => unreachable,
            }
        }

        var reader: std.Io.Reader = .fixed(&array);

        const limbs = try readLimbs(
            &reader,
            allocator,
            transform01,
            ';',
        );
        defer allocator.free(limbs);

        try testing.expectEqual(1, limbs.len);
        try testing.expectEqual(set, @as(SignedLimb, @bitCast(limbs[0])));
    }
}

test "readLimbs: zero" {
    {
        var reader: std.Io.Reader = .fixed("00000000000;");

        const limbs = try readLimbs(&reader, testing.allocator, transform01, ';');
        defer testing.allocator.free(limbs);

        try testing.expectEqual(0, limbs[0]);
    }

    {
        var reader: std.Io.Reader = .fixed("1000000000000000000000000000000000000;");

        const limbs = try readLimbs(&reader, testing.allocator, transform01, ';');
        defer testing.allocator.free(limbs);

        try testing.expectEqual(0, limbs[0]);
    }
}

test "readLimbs: ignores non-bit characters" {
    var reader: std.Io.Reader = .fixed(" 0 1 x 0 1 ;");

    const limbs = try readLimbs(&reader, testing.allocator, transform01, ';');
    defer testing.allocator.free(limbs);

    // same as "0101"
    try testing.expectEqual(5, limbs[0]);
}

test "readLimbs: crosses limb boundary" {
    var buf: [@bitSizeOf(Limb) + 2]u8 = ("0" ++ "1" ** @bitSizeOf(Limb) ++ ";").*;

    var reader: std.Io.Reader = .fixed(&buf);

    const limbs = try readLimbs(&reader, testing.allocator, transform01, ';');
    defer testing.allocator.free(limbs);

    try testing.expectEqual(2, limbs.len);

    // lower limb == all 1s
    try testing.expectEqual(~@as(Limb, 0), limbs[0]);
}
