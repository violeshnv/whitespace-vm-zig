const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const Limbs = @import("Limbs.zig");
const Code = @This();

op: Op,
arg: Limbs,

pub const Token = enum(u8) { space = ' ', tab = '\t', line_feed = '\n' };

pub fn tokenByteToBit(c: u8) ?u1 {
    return switch (c) {
        @intFromEnum(Token.space) => 0,
        @intFromEnum(Token.tab) => 1,
        else => null,
    };
}

pub const Op = packed struct {
    group: enum(u3) { stack, arithmetic, heap, flow, io },
    action: packed union {
        stack: enum(u3) { push, dup, swap, discard, copy, slide },
        arithmetic: enum(u3) { add, sub, mul, div, mod },
        heap: enum(u3) { store, retrieve },
        flow: enum(u3) { mark, call, jump, jump_z, jump_n, back, end },
        io: enum(u3) { in_char, in_int, out_char, out_int },
    },
    param: bool = false,
    _: u1 = 0,

    pub fn name(self: Op) [:0]const u8 {
        return switch (self.group) {
            inline else => |group| switch (@field(self.action, @tagName(group))) {
                inline else => |action| @tagName(action),
            },
        };
    }

    comptime {
        assert(@bitSizeOf(Op) == @bitSizeOf(u8));
        assert(@alignOf(Op) == @alignOf(u8));

        for (std.meta.declarations(Op)) |decl| {
            const op = @field(Op, decl.name);
            if (@TypeOf(op) != Op) continue;
            if (op == invalid) continue;
            assert(std.mem.eql(u8, decl.name, op.name()));
        }
    }

    pub const invalid: Op = @bitCast(~@as(u8, 0));

    pub const push: Op = .{ .group = .stack, .action = .{ .stack = .push }, .param = true };
    pub const dup: Op = .{ .group = .stack, .action = .{ .stack = .dup } };
    pub const swap: Op = .{ .group = .stack, .action = .{ .stack = .swap } };
    pub const discard: Op = .{ .group = .stack, .action = .{ .stack = .discard } };
    pub const copy: Op = .{ .group = .stack, .action = .{ .stack = .copy }, .param = true };
    pub const slide: Op = .{ .group = .stack, .action = .{ .stack = .slide }, .param = true };

    pub const add: Op = .{ .group = .arithmetic, .action = .{ .arithmetic = .add } };
    pub const sub: Op = .{ .group = .arithmetic, .action = .{ .arithmetic = .sub } };
    pub const mul: Op = .{ .group = .arithmetic, .action = .{ .arithmetic = .mul } };
    pub const div: Op = .{ .group = .arithmetic, .action = .{ .arithmetic = .div } };
    pub const mod: Op = .{ .group = .arithmetic, .action = .{ .arithmetic = .mod } };

    pub const store: Op = .{ .group = .heap, .action = .{ .heap = .store } };
    pub const retrieve: Op = .{ .group = .heap, .action = .{ .heap = .retrieve } };

    pub const mark: Op = .{ .group = .flow, .action = .{ .flow = .mark }, .param = true };
    pub const call: Op = .{ .group = .flow, .action = .{ .flow = .call }, .param = true };
    pub const jump: Op = .{ .group = .flow, .action = .{ .flow = .jump }, .param = true };
    pub const jump_z: Op = .{ .group = .flow, .action = .{ .flow = .jump_z }, .param = true };
    pub const jump_n: Op = .{ .group = .flow, .action = .{ .flow = .jump_n }, .param = true };
    pub const back: Op = .{ .group = .flow, .action = .{ .flow = .back } };
    pub const end: Op = .{ .group = .flow, .action = .{ .flow = .end } };

    pub const in_char: Op = .{ .group = .io, .action = .{ .io = .in_char } };
    pub const in_int: Op = .{ .group = .io, .action = .{ .io = .in_int } };
    pub const out_char: Op = .{ .group = .io, .action = .{ .io = .out_char } };
    pub const out_int: Op = .{ .group = .io, .action = .{ .io = .out_int } };
};

pub const SeqToOp = struct { []const u8, Op };

const stack_manipulation = " ";
const arithmetic = "\t ";
const heap_access = "\t\t";
const flow_control = "\n";
const io = "\t\n";

pub const paths: []const SeqToOp = &.{
    .{ "", .invalid },

    .{ stack_manipulation ++ " ", .push },
    .{ stack_manipulation ++ "\n ", .dup },
    .{ stack_manipulation ++ "\n\t", .swap },
    .{ stack_manipulation ++ "\n\n", .discard },
    .{ stack_manipulation ++ "\t ", .copy },
    .{ stack_manipulation ++ "\t\n", .slide },

    .{ arithmetic ++ "  ", .add },
    .{ arithmetic ++ " \t", .sub },
    .{ arithmetic ++ " \n", .mul },
    .{ arithmetic ++ "\t ", .div },
    .{ arithmetic ++ "\t\t", .mod },

    .{ heap_access ++ " ", .store },
    .{ heap_access ++ "\t", .retrieve },

    .{ flow_control ++ "  ", .mark },
    .{ flow_control ++ " \t", .call },
    .{ flow_control ++ " \n", .jump },
    .{ flow_control ++ "\t ", .jump_z },
    .{ flow_control ++ "\t\t", .jump_n },
    .{ flow_control ++ "\t\n", .back },
    .{ flow_control ++ "\n\n", .end },

    .{ io ++ "\t ", .in_char },
    .{ io ++ "\t\t", .in_int },
    .{ io ++ "  ", .out_char },
    .{ io ++ " \t", .out_int },
};
