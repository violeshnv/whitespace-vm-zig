const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const tag = .cli;
const log = std.log.scoped(tag);

const Boolean = Value(bool);
const Signed = Value(i64);
const Unsigned = Value(u64);
const String = Value([]const u8);

const Info = struct {
    long: []const u8,
    description: []const u8 = &.{},
    short: u8 = 0,
    required: bool = true,
    /// for flag, needs_value = false
    needs_value: bool = true,

    fn isPositional(info: Info) bool {
        return !info.isNamed() and !info.isShort();
    }

    fn isNamed(info: Info) bool {
        return std.mem.startsWith(u8, info.long, "--");
    }

    fn isShort(info: Info) bool {
        return std.mem.startsWith(u8, info.long, "-") and
            info.long["-".len..].len == 1 and
            info.long["-".len] != '-';
    }

    fn match(info: Info, key: []const u8) bool {
        const fake: Info = .{ .long = key };
        if (fake.isNamed()) return std.mem.eql(u8, info.long, key);
        if (fake.isShort()) return key["-".len] == info.short;
        return false;
    }
};

pub fn Value(comptime T: type) type {
    return struct {
        // TODO add support for positional parameter
        info: Info,
        /// populated by parse(), could assign a default value by user
        value: Type = undefined,

        const Type = T;
        const Self = @This();
    };
}

fn staticCheck(comptime Container: type) void {
    comptime {
        const OrderSeen = enum {
            positional_required,
            positional_optional,
            positional_short,
            named,
        };

        var order_seen: std.EnumArray(OrderSeen, bool) = .initFill(false);

        const container: Container = .{};
        const names = std.meta.fieldNames(Container);
        for (names) |name| {
            const arg = @field(container, name);
            if (!arg.info.isPositional() and !arg.info.isNamed()) {
                @compileError(std.fmt.comptimePrint(
                    "invalid argument type: {s}",
                    .{arg.info},
                ));
            }

            const seen: OrderSeen = blk: {
                if (arg.info.isPositional()) {
                    if (arg.info.required) {
                        break :blk .positional_required;
                    } else if (arg.info.short == 0) {
                        break :blk .positional_optional;
                    } else {
                        break :blk .positional_short;
                    }
                }
                if (arg.info.isNamed()) break :blk .named;
                unreachable;
            };

            const seen_index: usize = @intFromEnum(seen);
            order_seen.values[seen_index] = true;
            for (order_seen.values[seen_index + 1 ..], seen_index + 1..) |s, i| {
                if (s) @compileError(std.fmt.comptimePrint(
                    "{t} argument ({s}) occurs after {s} argument",
                    .{ seen, arg.info.long, std.meta.fieldNames(OrderSeen)[i] },
                ));
            }
        }
    }
}

pub fn parse(comptime Container: type, args: []const []const u8) !Container {
    staticCheck(Container);
    var result: Container = .{};

    const names = comptime std.meta.fieldNames(Container);
    const positional_args = args[0..for (args, 0..) |arg, i| {
        if (!(Info{ .long = arg }).isPositional()) break i;
    } else args.len];
    const named_args = args[positional_args.len..];

    inline for (names, 0..) |name, i| outer: {
        const arg_ptr = &@field(result, name);
        log.debug("parsing {s}", .{arg_ptr.info.long});

        const value = blk: {
            if (arg_ptr.info.isPositional()) {
                if (i < positional_args.len) break :blk positional_args[i];
            }

            // named or positional_short
            for (named_args, 0..) |arg, j| {
                if (arg_ptr.info.match(arg)) {
                    if (!arg_ptr.info.needs_value) break :blk "1";
                    if (j + 1 >= named_args.len) return error.MissingValue;
                    break :blk named_args[j + 1];
                }
            }

            if (arg_ptr.info.required) return error.MissingArgument;
            // break :outer is the workaround for continue, otherwise
            // "error: comptime control flow inside runtime block"
            break :outer;
        };

        log.debug("parsed {s}={s}", .{ arg_ptr.info.long, value });
        // every field is an instance of Arg
        const Type = @TypeOf(arg_ptr.*).Type;
        arg_ptr.value = if (Type == []const u8) value else switch (@typeInfo(Type)) {
            .int => try std.fmt.parseInt(Type, value, 10),
            .bool => for ([_][]const u8{ "true", "yes", "1" }) |yes| {
                if (std.ascii.eqlIgnoreCase(yes, value)) break true;
            } else false,
            else => @compileError(std.fmt.comptimePrint("unsupported type: {}", .{Type})),
        };
    }

    return result;
}

test "arg input output" {
    const Args = struct {
        input: String = .{ .info = .{ .long = "input" } },
        output: String = .{ .info = .{ .long = "output" } },
        log_level: Unsigned = .{
            .info = .{ .long = "--level", .required = false },
            .value = 3,
        },
    };

    {
        const args = try parse(Args, &.{ "abc", "123" });
        try testing.expectEqualStrings("abc", args.input.value);
        try testing.expectEqualStrings("123", args.output.value);
        try testing.expectEqual(3, args.log_level.value);
    }

    {
        const args = try parse(Args, &.{ "abc", "123", "--level", "100" });
        try testing.expectEqualStrings("abc", args.input.value);
        try testing.expectEqualStrings("123", args.output.value);
        try testing.expectEqual(100, args.log_level.value);
    }

    {
        try testing.expectError(
            error.MissingArgument,
            parse(Args, &.{ "abc", "--level", "100", "123" }),
        );
    }
}
