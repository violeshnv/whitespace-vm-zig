const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Stack = @import("Stack.zig");
const Heap = @import("Heap.zig");
const Flow = @import("Flow.zig");
const Code = @import("Code.zig");
const Limbs = @import("Limbs.zig");
const Tree = @import("tree.zig").WhiteSpaceTree;
const io = @import("io.zig");
const arg = @import("arg.zig");

const Limb = Limbs.Limb;

pub const tag = .vm;
const log = std.log.scoped(tag);

// TODO extract a Compiler struct from Flow and VM

pub const VirtualMachine = struct {
    allocator: Allocator,

    source: *std.Io.Reader,
    input: *std.Io.Reader,
    output: *std.Io.Writer,

    flow: Flow,
    stack: Stack,
    heap: Heap,
    tree: Tree,

    pub fn init(source: *std.Io.Reader, input: *std.Io.Reader, output: *std.Io.Writer, allocator: Allocator) VirtualMachine {
        return .{
            .allocator = allocator,
            .source = source,
            .input = input,
            .output = output,
            .flow = .init(allocator),
            .stack = .init(allocator),
            .heap = .init(allocator),
            .tree = .init,
        };
    }

    pub fn deinit(self: *VirtualMachine) void {
        self.flow.deinit();
        self.stack.deinit();
        self.heap.deinit();
        self.* = undefined;
    }

    pub fn compile(self: *VirtualMachine) !void {
        while (try io.readCode(self.source, &self.tree, self.allocator)) |code| {
            defer if (code.op.param) self.allocator.free(code.arg.inner);
            try self.flow.appendCode(code);
        }
    }

    pub fn explain(self: VirtualMachine) !void {
        try self.output.print("{f}", .{self.flow});
        try self.output.flush();
    }

    pub fn loadBinary(self: *VirtualMachine) !void {
        self.flow.codes = try .load(self.source, self.flow.allocator);
    }

    pub fn run(self: *VirtualMachine) !void {
        log.debug("pc={}", .{self.flow.pc});
        while (try self.flow.next(&self.stack)) |code| {
            log.debug("{f}", .{self.stack});
            log.debug("{s} {f}", .{ code.op.name(), code.arg });

            switch (code.op.group) {
                .stack => switch (code.op.action.stack) {
                    .push => try self.stack.pushLimbs(code.arg),
                    .dup => try self.stack.dup(0),
                    .swap => self.stack.swapLastTwo(),
                    .discard => self.stack.pop(),
                    .copy => try self.stack.dup(@intCast(code.arg.small().?)),
                    .slide => self.stack.slide(@intCast(code.arg.small().?)),
                },

                .arithmetic => switch (code.op.action.arithmetic) {
                    .add => self.stack.addInplace(),
                    .sub => self.stack.subInplace(),
                    .mul => try self.stack.mulInplace(),
                    .div => try self.stack.divInplace(),
                    .mod => try self.stack.modInplace(),
                },

                .heap => switch (code.op.action.heap) {
                    .store => {
                        const key, const value = self.stack.getLastTwo();
                        try self.heap.store(key, value);
                    },
                    .retrieve => {
                        const key = self.stack.getLast();
                        const value = self.heap.retrieve(key);
                        try self.stack.pushLimbs(value);
                    },
                },

                .flow => switch (code.op.action.flow) {
                    .end => break,
                    else => unreachable,
                },

                .io => switch (code.op.action.io) {
                    .in_char => {
                        const byte = try self.input.takeByte();
                        try self.stack.push(byte);
                    },
                    .out_char => {
                        const last = self.stack.getLast();
                        if (last.cast(u21)) |u| {
                            try self.output.printUnicodeCodepoint(u);
                        } else for (last.inner) |limb| {
                            const little = std.mem.nativeToLittle(Limb, limb);
                            _ = try self.output.write(std.mem.asBytes(&little));
                        }
                        try self.output.flush();
                        self.stack.pop();
                    },
                    .in_int => {
                        try self.stack.inInt(self.input);
                    },
                    .out_int => {
                        try self.stack.outLast(self.output);
                        self.stack.pop();
                    },
                },
            }
        }
    }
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
    var converter: io.HumanReadableConverter = .init(&fixed, &buf);
    const reader = &converter.interface;
    var tree: Tree = .init;

    var i: usize = 0;
    while (true) : (i += 1) {
        const code = try io.readCode(reader, &tree, testing.allocator) orelse break;
        defer if (code.op.param) testing.allocator.free(code.arg.inner);
        try testing.expectEqual(codes[i].@"0", code.op);
        if (code.op.param) {
            try testing.expectEqual(1, code.arg.inner.len);
            try testing.expectEqual(codes[i].@"1", code.arg.inner[0]);
        }
    }
    try testing.expectEqual(codes.len, i);
}

test "count.ws" {
    const program = @embedFile("count.ws");

    var fixed: std.Io.Reader = .fixed(program);
    const reader = &fixed;

    var buf: [64]u8 = undefined;
    var stderr: std.Io.File.Writer = .init(.stderr(), testing.io, &buf);

    var vm: VirtualMachine = .init(
        reader,
        undefined,
        &stderr.interface,
        testing.allocator,
    );
    defer vm.deinit();

    try vm.compile();
    try vm.explain();

    try vm.run();
}

const Command = union(enum) {
    compile: struct {
        input: arg.String = .{ .info = .{ .long = "input" } },
        output: arg.String = .{ .info = .{ .long = "output" } },
    },

    execute: struct {
        binary: arg.String = .{
            .info = .{ .long = "binary" },
        },
        stdin: arg.String = .{
            .info = .{ .long = "stdin", .required = false },
            .value = &.{},
        },
        explain: arg.Boolean = .{
            .info = .{ .long = "--explain", .required = false, .needs_value = false },
            .value = false,
        },
    },

    explain,

    pub fn name(self: Command) [:0]const u8 {
        return @tagName(self);
    }

    pub fn run(self: Command) !void {
        switch (self) {
            .compile => {},
        }
    }
};
