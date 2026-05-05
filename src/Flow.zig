const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Flow = @This();
const Code = @import("Code.zig");
const Stack = @import("Stack.zig");
const Limbs = @import("Limbs.zig");
const io = @import("io.zig");

const Limb = Limbs.Limb;

pub const tag = .flow;
const log = std.log.scoped(tag);

const Pc = @Int(.unsigned, @bitSizeOf(Limbs.Small));

allocator: Allocator,

pc: Pc,
codes: Codes,
/// for jump
label_to_location: std.AutoArrayHashMapUnmanaged(Integer, Pc),
/// for call and back
backtrace: std.ArrayList(Pc),
to_be_relocated: std.ArrayList(usize),

pub fn init(allcator: Allocator) Flow {
    return .{
        .pc = 0,
        .allocator = allcator,
        .codes = .empty,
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

pub fn appendCode(self: *Flow, code: Code) Allocator.Error!void {
    try self.codes.append(self.allocator, code);
    const len = self.codes.code_list.len;
    const last_arg = &self.codes.code_list.items(.arg)[len - 1];
    if (code.op.group == .flow) {
        switch (code.op.action.flow) {
            .mark => { // mark must be handled before program running
                const pc: Pc = @intCast(len);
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

pub fn next(self: *Flow, stack: *Stack) !?Code {
    while (true) {
        if (self.pc == self.codes.code_list.len) return null;
        assert(self.pc < self.codes.code_list.len);
        const slice = self.codes.code_list.slice();
        const op = slice.items(.op)[self.pc];
        const arg = &slice.items(.arg)[self.pc];
        self.pc += 1;

        if (op.group != .flow or op.action.flow == .end) return .{
            // TODO figure out when to use .zero, when undefined
            .op = op,
            .arg = if (op.param) self.codes.lookup(arg) else .zero,
        };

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
            .end => unreachable,
        }
    }
}

fn call(self: *Flow, label: Integer) Allocator.Error!void {
    try self.backtrace.append(self.allocator, self.pc);
    self.jump(label);
}

pub fn jump(self: *Flow, label: Integer) void {
    self.pc = @intCast(@as(Limb, @bitCast(label)));
}

pub fn back(self: *Flow) void {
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
        const code = self.codes.at(i);
        try writer.print("{[i]: <[addr_width]} | {[op]s: <[op_width]} | {[arg]f}", .{
            .i = i,
            .addr_width = addr_width,
            .op = code.op.name(),
            .op_width = op_width,
            .arg = code.arg,
        });
        if (code.op.group == .flow and code.op.param and code.op.action.flow != .mark) {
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
    try writer.print("\npc={}\n", .{self.pc});
    try writer.flush();
}

pub const Codes = struct {
    code_list: CodeList,
    arg_storage: Storage,
    /// Integers that aren't small
    arg_set: Set,

    pub const empty: Codes = .{
        .code_list = .empty,
        .arg_storage = .empty,
        .arg_set = .empty,
    };

    const CodeList = std.MultiArrayList(struct { op: Code.Op, arg: Integer });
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

    pub fn append(self: *Codes, allocator: Allocator, code: Code) Allocator.Error!void {
        if (!code.op.param) {
            return try self.code_list.append(
                allocator,
                .{ .op = code.op, .arg = @bitCast(@as(Limb, 0)) },
            );
        }

        if (code.arg.isSmall()) {
            return try self.code_list.append(
                allocator,
                .{ .op = code.op, .arg = @bitCast(code.arg.inner[0]) },
            );
        }

        const adapter: Adapter = .{ .codes = self };
        const int = self.arg_set.getKeyAdapted(code.arg, adapter) orelse blk: {
            const offset = self.arg_storage.items.len;
            const len = code.arg.inner.len;
            try self.arg_storage.appendSlice(allocator, code.arg.inner);
            errdefer self.arg_storage.items.len -= len;
            const int: Integer = .{
                .tag = switch (code.arg.signbit()) {
                    0 => .pos_large,
                    1 => .neg_large,
                },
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

    pub fn at(self: Codes, index: usize) Code {
        const slice = self.code_list.slice();
        return .{
            .op = slice.items(.op)[index],
            .arg = self.lookup(&slice.items(.arg)[index]),
        };
    }

    fn lookup(self: Codes, int: *const Integer) Limbs {
        if (int.tag.isSmall()) return .init(@ptrCast(int));
        return .init(self.arg_storage.items[int.payload.slice.offset..][0..int.payload.slice.len]);
    }

    const endian = @import("io.zig").endian;

    pub fn dump(self: Codes, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        {
            const slice = self.code_list.slice();
            try writer.writeInt(u32, @intCast(slice.len), endian);
            try writer.writeSliceEndian(Code.Op, slice.items(.op), endian);
            try writer.writeSliceEndian(Stack.Index, slice.items(.arg), endian);
        }
        {
            try writer.writeInt(u32, @bitCast(self.arg_storage.items.len), endian);
            try writer.writeSliceEndian(Limb, self.arg_storage.items, endian);
        }
        try writer.flush();
    }

    pub fn load(reader: *std.Io.Reader, allocator: Allocator) std.Io.Reader.ReadAllocError!Codes {
        var list: CodeList = .empty;
        errdefer list.deinit(allocator);
        {
            const len = try reader.takeInt(u32, endian);
            try list.resize(allocator, len);

            const slice = list.slice();
            try reader.readSliceEndian(allocator, Code.Op, slice.items(.op), endian);
            try reader.readSliceEndian(allocator, Stack.Index, slice.items(.arg), endian);
        }
        var storage: Storage = .empty;
        errdefer storage.deinit(allocator);
        {
            const len = try reader.takeInt(u32, endian);
            const slice = try storage.addManyAsSlice(allocator, len);
            try reader.readSliceEndian(allocator, Limb, slice, endian);
        }
        var set: Set = .empty;
        errdefer set.deinit(allocator);
        for (list.items(.arg)) |arg| {
            if (arg.tag.isSmall()) continue;
            try set.put(allocator, arg, {});
        }
        return .{
            .code_list = list,
            .arg_storage = storage,
            .arg_set = set,
        };
    }
};

const Storage = std.ArrayList(Limb);

const Integer = packed struct {
    payload: packed union { _: Limbs.Small, slice: packed struct { offset: Offset, len: Len } },
    tag: Limbs.Tag,

    const Offset = @Int(.unsigned, @bitSizeOf(Limbs.Small) - @bitSizeOf(Len));
    const Len = @Int(.unsigned, @bitSizeOf(Limbs.Small) / 2);
};
