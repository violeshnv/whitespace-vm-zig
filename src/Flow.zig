const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Code = @import("Code.zig");
const Stack = @import("Stack.zig");
const decode = @import("decode.zig");
const Limbs = @import("Limbs.zig");
const Limb = Limbs.Limb;
const SignedLimb = Limbs.SignedLimb;

const Flow = @This();

pub const tag = .flow;
const log = std.log.scoped(tag);

const Pc = @Int(
    .unsigned,
    @min(@bitSizeOf(usize), @bitSizeOf(Limbs.Small)),
);

allocator: Allocator,

pc: Pc,
codes: Codes,
/// for call and back
backtrace: std.ArrayList(Pc),
/// for jumps
label_to_location: std.AutoArrayHashMapUnmanaged(Integer, Pc),
/// holds the indices of jumps occuring before corresponding mark in the source codes
to_be_relocated: std.ArrayList(usize),

pub fn init(allcator: Allocator, prebuilt_program: ?Codes) Flow {
    return .{
        .pc = 0,
        .allocator = allcator,
        .codes = prebuilt_program orelse .empty,
        .label_to_location = .empty,
        .backtrace = .empty,
        .to_be_relocated = .empty,
    };
}

pub fn deinit(self: *Flow) void {
    self.codes.deinit(self.allocator);
    self.label_to_location.deinit(self.allocator);
    self.backtrace.deinit(self.allocator);
    self.to_be_relocated.deinit(self.allocator);
    self.* = undefined;
}

/// Since flow also takes part of the responsiblity of compilation, the API to
/// save some space is provided.
pub fn finishAppending(self: *Flow) void {
    self.codes.finishAppending(self.allocator);
    self.to_be_relocated.deinit(self.allocator);
    self.label_to_location.deinit(self.allocator);
}

/// Part of compilating whitespace program, relocating labeled jumps to actuall address.
pub fn appendCode(self: *Flow, code: Code) Allocator.Error!void {
    log.debug("Flow.appendCode: code.op={s} code.arg={f}", .{
        code.op.name(),
        code.arg,
    });

    try self.codes.append(self.allocator, code);
    const len = self.codes.code_list.len;
    const last_arg = &self.codes.code_list.items(.arg)[len - 1];
    if (code.op.group == .flow) {
        switch (code.op.action.flow) {
            .mark => { // mark must be handled before program running
                const pc: Pc = @intCast(len);
                log.debug("relocating {}", .{self.codes.lookup(last_arg)});
                try self.label_to_location.putNoClobber(self.allocator, last_arg.*, pc);
                var i: usize = 0;
                while (i != self.to_be_relocated.items.len) {
                    const index = self.to_be_relocated.items[i];
                    const slice = self.codes.code_list.slice();
                    const arg = &slice.items(.arg)[index];
                    if (arg.* == last_arg.*) {
                        arg.* = @bitCast(@as(Limb, pc));
                        _ = self.to_be_relocated.swapRemove(i);
                        log.debug(
                            "relocating {s} at {} from {f} to {}",
                            .{ slice.items(.op)[index].name(), index, self.codes.lookup(last_arg), pc },
                        );
                    } else i += 1;
                }
            },
            .call, .jump, .jump_z, .jump_n => {
                if (self.label_to_location.get(last_arg.*)) |location| {
                    log.debug(
                        "relocating {s} at {} from {f} to {}",
                        .{ code.op.name(), len - 1, self.codes.lookup(last_arg), location },
                    );
                    last_arg.* = @bitCast(@as(Limb, location));
                } else {
                    try self.to_be_relocated.append(self.allocator, len - 1);
                }
            },
            else => {},
        }
    }
}

/// Pop last stack item in conditional jumps.
/// If there is no more Code, returns null.
pub fn next(self: *Flow, stack: *Stack) Allocator.Error!?Code {
    log.debug("Flow.next: pc={}", .{self.pc});
    if (self.pc == self.codes.code_list.len) return null;
    assert(self.pc < self.codes.code_list.len);

    const slice = self.codes.code_list.slice();
    const op = slice.items(.op)[self.pc];
    const arg = &slice.items(.arg)[self.pc];
    self.pc += 1;

    if (op.group == .flow) {
        switch (op.action.flow) {
            .mark => {}, // already done in appendCode()
            .call => try self.call(arg.*),
            .jump => self.jump(arg.*),
            .jump_z => {
                if (stack.getLast().eql(.zero)) self.jump(arg.*);
                stack.pop();
            },
            .jump_n => {
                if (stack.getLast().signbit() != 0) self.jump(arg.*);
                stack.pop();
            },
            .back => self.back(),
            .end => {},
        }
    }

    return .{
        .op = op,
        .arg = if (op.param) self.codes.lookup(arg) else undefined,
    };
}

fn call(self: *Flow, label: Integer) Allocator.Error!void {
    log.debug("Flow.call: label={f}", .{self.codes.lookup(&label)});
    try self.backtrace.append(self.allocator, self.pc);
    self.jump(label);
}

pub fn jump(self: *Flow, label: Integer) void {
    log.debug("Flow.jump: label={f}", .{self.codes.lookup(&label)});
    self.pc = @intCast(@as(Limb, @bitCast(label)));
}

pub fn back(self: *Flow) void {
    log.debug("Flow.back: pc={} back_pc={}", .{
        self.pc,
        self.backtrace.getLast(),
    });
    self.pc = self.backtrace.pop().?;
}

pub fn format(self: Flow, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const op_width = comptime blk: {
        var max = 0;
        for (std.meta.declarations(Code.Op)) |decl| {
            const op = @field(Code.Op, decl.name);
            if (@TypeOf(op) == Code.Op and op != Code.Op.invalid) max = @max(max, op.name().len);
        }
        break :blk max;
    };

    const len = self.codes.code_list.len;
    const addr_width = std.math.log10_int(len) + 1;

    for (0..len) |i| {
        const code = self.codes.get(i);
        if (code.op.param) {
            try writer.print("{[i]: <[addr_width]} | {[op]s: <[op_width]} | {[arg]f}", .{
                .i = i,
                .addr_width = addr_width,
                .op = code.op.name(),
                .op_width = op_width,
                .arg = code.arg,
            });
        } else {
            try writer.print("{[i]: <[addr_width]} | {[op]s: <[op_width]} ", .{
                .i = i,
                .addr_width = addr_width,
                .op = code.op.name(),
                .op_width = op_width,
            });
        }
        if (code.op.group == .flow and code.op.param and code.op.action.flow != .mark) {
            // above arg is formatted in HEX, here arg is in DEC for easier lookup
            try writer.print(" // {}", .{code.arg.small().?});
        }
        try writer.writeByte('\n');
    }

    var it = self.label_to_location.iterator();
    while (it.next()) |entry| {
        const label = entry.key_ptr;
        const location = entry.value_ptr.*;
        try writer.print("{f}={}(0x{x}) ", .{ self.codes.lookup(label), location, location });
    }
    try writer.print("\npc={}", .{self.pc});
    try writer.flush();
}

pub const Codes = struct {
    code_list: CodeList,
    arg_storage: Storage,
    /// Integers that aren't small; redundant integers point to the same storage space.
    arg_set: Set,

    pub const empty: Codes = .{
        .code_list = .empty,
        .arg_storage = .empty,
        .arg_set = .empty,
    };

    const CodeList = std.MultiArrayList(struct { op: Code.Op, arg: Integer });
    const Storage = std.ArrayList(Limb);
    const Set = std.HashMapUnmanaged(Integer, void, Context, std.hash_map.default_max_load_percentage);

    const Context = struct {
        codes: *const Codes,
        pub fn hash(ctx: Context, int: Integer) u64 {
            return ctx.codes.lookup(&int).hash();
        }
        pub fn eql(ctx: Context, lhs: Integer, rhs: Integer) bool {
            return ctx.codes.lookup(&lhs).eql(ctx.codes.lookup(&rhs));
        }
    };

    const Adapter = struct {
        codes: *const Codes,
        pub fn hash(_: Adapter, limbs: Limbs) u64 {
            return limbs.hash();
        }
        pub fn eql(ctx: Adapter, limbs: Limbs, int: Integer) bool {
            return limbs.eql(ctx.codes.lookup(&int));
        }
    };

    pub fn deinit(self: *Codes, allocator: Allocator) void {
        self.code_list.deinit(allocator);
        self.arg_storage.deinit(allocator);
        self.arg_set.deinit(allocator);
        self.* = undefined;
    }

    pub fn get(self: Codes, index: usize) Code {
        const slice = self.code_list.slice();
        const op = slice.items(.op)[index];
        return .{
            .op = op,
            .arg = if (op.param)
                self.lookup(&slice.items(.arg)[index])
            else
                undefined,
        };
    }

    /// The result may be int itself, so the argument must be passed by pointer to avoid copying.
    fn lookup(self: Codes, int: *const Integer) Limbs {
        if (int.tag.isSmall()) return .init(@ptrCast(int));
        return .init(self.arg_storage.items[int.payload.slice.offset..][0..int.payload.slice.len]);
    }

    pub fn append(self: *Codes, allocator: Allocator, code: Code) Allocator.Error!void {
        if (!code.op.param) {
            return try self.code_list.append(
                allocator,
                .{ .op = code.op, .arg = .impossible },
            );
        }

        if (code.arg.small()) |small| {
            return try self.code_list.append(
                allocator,
                .{ .op = code.op, .arg = @bitCast(small) },
            );
        }

        const adapter: Adapter = .{ .codes = self };
        const int = self.arg_set.getKeyAdapted(code.arg, adapter) orelse blk: {
            const offset = self.arg_storage.items.len;
            const len = code.arg.inner.len;
            try self.arg_storage.appendSlice(allocator, code.arg.inner);
            errdefer self.arg_storage.items.len -= len;
            const int: Integer = .{
                .tag = .init(code.arg.signbit()),
                .payload = .{ .slice = .{
                    .offset = @intCast(offset),
                    .len = @intCast(len),
                } },
            };
            try self.arg_set.putNoClobberContext(allocator, int, {}, .{ .codes = self });
            break :blk int;
        };

        try self.code_list.append(allocator, .{ .op = code.op, .arg = int });
    }

    pub fn finishAppending(self: *Codes, allocator: Allocator) void {
        self.arg_storage.shrinkToLen(allocator) catch {};
        self.code_list.shrinkAndFree(allocator, self.code_list.len);
        self.arg_set.deinit(allocator);
    }

    const Header = struct {
        magic: [10]u8 = "WHITESPACE".*,
        bitwidth: u16 = @bitSizeOf(Limb),

        fn dump(self: Header, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.writeAll(&self.magic);
            try writer.writeInt(u16, self.bitwidth, endian);
            try writer.flush();
        }

        fn load(reader: *std.Io.Reader) std.Io.Reader.Error!Header {
            var result: Header = .{};
            try reader.readSliceAll(&result.magic);
            result.bitwidth = try reader.takeInt(u16, endian);
            return result;
        }

        fn eql(self: Header, other: Header) bool {
            return std.mem.eql(u8, &self.magic, &other.magic) and
                self.bitwidth == other.bitwidth;
        }
    };

    const endian = decode.endian;
    const header: Header = .{};

    pub fn dump(self: Codes, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try header.dump(writer);
        { // code_list
            const slice = self.code_list.slice();
            try writer.writeInt(u32, @intCast(slice.len), endian);
            try writer.writeSliceEndian(Code.Op, slice.items(.op), endian);
            try writer.writeSliceEndian(Integer, slice.items(.arg), endian);
        }
        { // arg_storage
            try writer.writeInt(u32, @intCast(self.arg_storage.items.len), endian);
            try writer.writeSliceEndian(Limb, self.arg_storage.items, endian);
        }
        try writer.flush();
    }

    pub fn load(
        reader: *std.Io.Reader,
        allocator: Allocator,
    ) (std.Io.Reader.ReadAllocError || error{InvalidFormat})!Codes {
        if (!header.eql(try .load(reader))) return error.InvalidFormat;

        var list: CodeList = .empty;
        errdefer list.deinit(allocator);
        {
            const len = try reader.takeInt(u32, endian);
            try list.resize(allocator, len);

            const slice = list.slice();
            try reader.readSliceEndian(Code.Op, slice.items(.op), endian);
            try reader.readSliceEndian(Integer, slice.items(.arg), endian);
        }
        var storage: Storage = .empty;
        errdefer storage.deinit(allocator);
        {
            const len = try reader.takeInt(u32, endian);
            const slice = try storage.addManyAsSlice(allocator, len);
            try reader.readSliceEndian(Limb, slice, endian);
        }
        return .{
            .code_list = list,
            .arg_storage = storage,
            .arg_set = .empty, // precompiled program doesn't use set
        };
    }
};

const Integer = packed struct {
    payload: packed union { _: Limbs.Small, slice: packed struct { offset: Offset, len: Len } },
    tag: Limbs.Tag,

    const Offset = @Int(.unsigned, @bitSizeOf(Limbs.Small) - @bitSizeOf(Len));
    const Len = @Int(.unsigned, @bitSizeOf(Limbs.Small) / 2);

    /// used for ops without a parameter in storage
    const impossible: Integer = .{
        .tag = .init(1),
        .payload = .{
            .slice = .{
                .offset = 0,
                .len = 0, // a large Integer's len always > 0
            },
        },
    };
};

test "range 1 to 10" {
    const program =
        \\[Space][Space][Space][Tab][LF]
        \\[LF][Space][Space][Space][Tab][Space][Space] [Space][Space][Tab][Tab][LF]
        \\[Space][LF][Space]
        \\[Tab][LF][Space][Tab]
        \\[Space][Space][Space][Tab][Space][Tab][Space][LF]
        \\[Tab][LF][Space][Space]
        \\[Space][Space][Space][Tab][LF]
        \\[Tab][Space][Space][Space]
        \\[Space][LF][Space]
        \\[Space][Space][Space][Tab][Space][Tab][Tab][LF]
        \\[Tab][Space][Space][Tab]
        \\[LF][Tab][Space][Space][Tab][Space][Space] [Space][Tab][Space][Tab][LF]
        \\[LF][Space][LF][Space][Tab][Space] [Space][Space][Space][Tab][Tab][LF]
        \\[LF][Space][Space][Space][Tab][Space] [Space][Space][Tab][Space][Tab][LF]
        \\[Space][LF][LF]
        \\[LF][LF][LF]
    ;

    const codes = [_]struct { Code.Op, Limb }{
        .{ .push, 0x1 },
        .{ .mark, 0x43 },
        .{ .dup, undefined },
        .{ .out_int, undefined },
        .{ .push, 0xa },
        .{ .out_char, undefined },
        .{ .push, 0x1 },
        .{ .add, undefined },
        .{ .dup, undefined },
        .{ .push, 0xb },
        .{ .sub, undefined },
        .{ .jump_z, 0x45 },
        .{ .jump, 0x43 },
        .{ .mark, 0x45 },
        .{ .discard, undefined },
        .{ .end, undefined },
    };

    var fixed: std.Io.Reader = .fixed(program);
    var buf: [8]u8 = undefined;
    var converter: decode.HumanReadableConverter = .init(&fixed, &buf);
    const reader = &converter.interface;
    var tree: @import("tree.zig").WhiteSpaceTree = .init;

    var i: usize = 0;
    while (true) : (i += 1) {
        const code = try decode.readCode(reader, &tree, std.testing.allocator) orelse break;
        defer if (code.op.param) std.testing.allocator.free(code.arg.inner);
        try std.testing.expectEqual(codes[i].@"0", code.op);
        if (code.op.param) {
            try std.testing.expectEqual(1, code.arg.inner.len);
            try std.testing.expectEqual(codes[i].@"1", code.arg.inner[0]);
        }
    }
    try std.testing.expectEqual(codes.len, i);
}
