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
const decode = @import("decode.zig");
const arg = @import("arg.zig");

const Limb = Limbs.Limb;

/// initialze every field by user
const VM = @This();

pub const tag = .vm;
const log = std.log.scoped(tag);

/// runtime input
input: *std.Io.Reader,
/// runtime output
output: *std.Io.Writer,

flow: Flow,
stack: Stack,
heap: Heap,

pub fn deinit(self: *VM) void {
    self.flow.deinit();
    self.stack.deinit();
    self.heap.deinit();
    self.* = undefined;
}

const Error = error{EndOfProgram};

pub fn restart(self: *VM) void {
    self.flow.pc = 0;
    self.stack.clear();
    self.heap.clear();
}

/// Execute one instruction. Returns error.EndOfProgram if the program has ended, whether
/// by reaching the end of the code or by executing an end instruction.
pub fn step(self: *VM) !void {
    log.debug("pc={}", .{self.flow.pc});

    const code = try self.flow.next(&self.stack) orelse return error.EndOfProgram;

    if (code.op.param) {
        log.debug("{s} {f}", .{ code.op.name(), code.arg });
    } else {
        log.debug("{s}", .{code.op.name()});
    }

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
                self.stack.pop();
                self.stack.pop();
            },
            .retrieve => {
                const key = self.stack.getLast();
                const value = self.heap.retrieve(key);
                self.stack.pop();
                try self.stack.pushLimbs(value);
            },
        },

        .flow => switch (code.op.action.flow) {
            .end => return error.EndOfProgram,
            else => {}, // handled inside flow
        },

        .io => switch (code.op.action.io) {
            .in_char => {
                const byte: Limb = try self.input.takeByte();
                const key = self.stack.getLast();
                try self.heap.store(key, .init(&.{byte}));
                self.stack.pop();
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
                const key, const value = self.stack.getLastTwo();
                try self.heap.store(key, value);
                self.stack.pop();
                self.stack.pop();
            },
            .out_int => {
                try self.stack.outLast(self.output);
                self.stack.pop();
            },
        },
    }
}
