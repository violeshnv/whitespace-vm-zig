const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const tag = .arg;
const log = std.log.scoped(tag);

pub const Boolean = Value(bool);
pub const Signed = Value(i64);
pub const Unsigned = Value(u64);
pub const String = Value([]const u8);

pub const Help = struct {
    long: []const u8 = "--help",
    short: u8 = 0,
    value: bool = false,
    /// If message is empty, it will be generated when calling parse().
    message: []const u8 = &.{},

    fn match(self: Help, arg: []const u8) bool {
        return std.mem.eql(u8, self.long, arg) or
            (self.short != 0 and std.mem.eql(u8, &.{ '-', self.short }, arg));
    }

    pub fn defaultMessage(Container: type) []const u8 {
        inline for (std.meta.fields(Container)) |field| {
            if (comptime field.type == Help) {
                const help: Help = field.defaultValue() orelse break;
                if (comptime help.message.len == 0) break;
                return help.message;
            }
        }
        return &(comptime @as(
            *const [messageHelper(Container).len]u8,
            @ptrCast(messageHelper(Container)),
        ).*);
    }

    fn messageHelper(Container: type) []const u8 {
        comptime {
            var i = 1024;
            while (true) : (i *= 4) {
                var buf: [i]u8 = undefined;
                var fba: std.heap.FixedBufferAllocator = .init(&buf);
                const a = fba.allocator();

                var allocating: std.Io.Writer.Allocating = .init(a);
                allocating.writer.writeAll("Common arguments:\n") catch continue;

                var positional_allocating: std.Io.Writer.Allocating = .init(a);
                var has_positional = false;
                positional_allocating.writer.writeAll("Positional arguments:\n") catch continue;

                var named_allocating: std.Io.Writer.Allocating = .init(a);
                var has_named = false;
                named_allocating.writer.writeAll("Named arguments:\n") catch continue;

                for (@typeInfo(Container).@"struct".fields) |field| {
                    switch (field.type) {
                        Help => {
                            allocating.writer.writeAll("  --help\n") catch break;
                            continue;
                        },
                        else => if (!isArgValue(field.type)) continue,
                    }

                    const arg = field.defaultValue().?;
                    const Type = @field(field.type, "Type");
                    const info: Info = arg.info;
                    const writer = if (info.isPositional()) blk: {
                        has_positional = true;
                        break :blk &positional_allocating.writer;
                    } else if (info.isNamed()) blk: {
                        has_named = true;
                        break :blk &named_allocating.writer;
                    } else unreachable;

                    writer.writeAll("  ") catch break;

                    writer.print("{s}", .{info.long}) catch break;

                    if (info.short != 0) {
                        writer.print(", -{c}", .{info.short}) catch break;
                    }

                    if (info.needs_value) switch (@typeInfo(Type)) {
                        .@"enum" => |e| {
                            writer.writeAll("    <") catch break;
                            var first = true;
                            for (e.fields) |f| {
                                if (!first) writer.writeAll("|") catch break;
                                writer.print("{s}", .{f.name}) catch break;
                                first = false;
                            }
                            writer.writeAll(">") catch break;
                        },
                        .@"union" => |u| {
                            writer.writeAll("    <") catch break;
                            var first = true;
                            for (u.fields) |f| {
                                if (!first) writer.writeAll("|") catch break;
                                writer.print("{s}", .{f.name}) catch break;
                                first = false;
                            }
                            writer.writeAll("> [subcommand args...]") catch break;
                        },
                        else => writer.print(" <{}>", .{Type}) catch break,
                    };

                    if (!info.required) {
                        writer.writeAll(" (optional)") catch break;
                    }

                    if (info.description.len != 0) {
                        writer.writeAll("    ") catch break;
                        writer.splatByteAll(' ', 50 -| countBeforeLastNewline(writer.buffered())) catch break;
                        const padding = "\n" ++ " " ** countBeforeLastNewline(writer.buffered());
                        var it = std.mem.splitScalar(u8, info.description, '\n');
                        var first = true;
                        while (it.next()) |line| {
                            if (!first) writer.writeAll(padding) catch break;
                            writer.writeAll(line) catch break;
                            first = false;
                        }
                    }

                    writer.writeByte('\n') catch break;
                } else {
                    if (has_positional) {
                        allocating.writer.writeByte('\n') catch continue;
                        allocating.writer.writeAll(positional_allocating.written()) catch continue;
                    }
                    if (has_named) {
                        allocating.writer.writeByte('\n') catch continue;
                        allocating.writer.writeAll(named_allocating.written()) catch continue;
                    }
                    return allocating.writer.buffered();
                }
            }
        }
    }

    fn countBeforeLastNewline(s: []const u8) usize {
        return if (std.mem.findScalarLast(u8, s, '\n')) |index|
            s.len - 1 - index
        else
            s.len;
    }
};

const Info = struct {
    long: []const u8,
    description: []const u8 = &.{},
    short: u8 = 0,
    required: bool = true,
    /// for flag, needs_value = false
    needs_value: bool = true,

    fn isPositional(info: Info) bool {
        return !std.mem.startsWith(u8, info.long, "-");
    }

    fn isNamed(info: Info) bool {
        return std.mem.startsWith(u8, info.long, "--");
    }

    fn hasShort(info: Info) bool {
        return info.short != 0;
    }

    const MatchResult = struct {
        index: usize,
        value: []const u8,
    };

    /// Positional info always returns false, because the position of key is unknown.
    /// For flag (needs_value=false), matched result returns "1"
    fn match(info: Info, arg: []const u8) !?[]const u8 {
        if (!std.mem.startsWith(u8, arg, "-")) return null;
        inline for ([_][]const u8{ info.long, &.{ '-', info.short } }) |key| {
            if (std.mem.startsWith(u8, arg, key)) {
                if (info.needs_value) {
                    // --key
                    if (arg.len == key.len) return error.MissingValue;
                    // --key=value
                    if (arg[key.len] == '=') return arg[key.len + 1 ..];
                    // key is the prefix, don't match
                } else {
                    // --key, flag
                    if (arg.len == key.len) return &.{'1'};
                }
            }
        }
        return null;
    }
};

pub fn Value(T: type) type {
    return struct {
        info: Info,
        /// populated by parse(), could assign a default value by user
        value: Type = undefined,
        /// used by parse()
        pub const Type = T;
        /// identify this type is an instance of Value, see isArg()
        const Constructor = Value;
    };
}

fn isArgValue(T: type) bool {
    return @hasDecl(T, "Constructor") and
        @field(T, "Constructor") == Value;
}

fn staticCheck(Container: type) void {
    comptime {
        // Only the order in Container. Arguments passed to cmdline do not have to
        // be the same order.
        const OrderSeen = enum(usize) {
            help,
            positional_required,
            positional_optional,
            positional_short,
            named,
            var_arg,
        };

        var order_seen: [std.meta.fields(OrderSeen).len]bool = @splat(false);

        for (@typeInfo(Container).@"struct".fields) |field| {
            const seen: OrderSeen = switch (field.type) {
                Help => blk: {
                    break :blk .help;
                },
                else => |Arg| if (!isArgValue(Arg)) continue else blk: {
                    const info: Info = field.defaultValue().?.info;
                    if (!info.isPositional() and !info.isNamed()) {
                        @compileError(std.fmt.comptimePrint(
                            "invalid argument type: {s}",
                            .{info},
                        ));
                    }

                    if (info.isPositional()) {
                        break :blk if (info.required)
                            .positional_required
                        else if (info.short == 0)
                            .positional_optional
                        else
                            .positional_short;
                    }
                    if (info.isNamed()) break :blk .named;
                    unreachable;
                },
            };

            const seen_index: usize = @intFromEnum(seen);
            order_seen[seen_index] = true;
            for (order_seen[seen_index + 1 ..], seen_index + 1..) |s, j| {
                if (s) @compileError(std.fmt.comptimePrint(
                    "{t} argument occurs after {s} argument",
                    .{ seen, std.meta.fieldNames(OrderSeen)[j] },
                ));
            }
        }
    }
}

const Error = error{};

/// Assume every arg.Value of Container is initialized at comptime.
pub fn parse(Container: type, args: []const []const u8) !Container {
    comptime staticCheck(Container);

    const fields = @typeInfo(Container).@"struct".fields;
    var container: Container = .{};

    var set_fields: [fields.len]bool = @splat(false);
    var nth_positional_arg: usize = 0;
    var nth_postional_field: usize = 0;

    outer: for (args, 0..) |arg, i| {
        log.debug("parsing '{s}'", .{arg});

        if ((Info{ .long = arg }).isPositional()) {
            nth_positional_arg += 1;
        }

        errdefer |e| log.err("failed to parse '{s}': {}", .{ arg, e });

        // break :mock_break is a workaround for break inside inline for. There are some
        // bugs in compiler when facing unlabeled break inside inline for.
        mock_break: {
            // break :mock_continue is a workaround for continue inside inline for, otherwise
            // "error: comptime control flow inside runtime block"
            inline for (fields, 0..) |field, j| mock_continue: {
                if (set_fields[j]) break :mock_continue;

                const Arg = field.type;
                switch (Arg) {
                    Help => {
                        const field_ptr: *Help = &@field(container, field.name);
                        if (field_ptr.match(arg)) {
                            if (field_ptr.message.len == 0) {
                                field_ptr.message = Help.defaultMessage(Container);
                            }
                            field_ptr.value = true;
                            return container;
                        }
                    },
                    else => {},
                }

                if (comptime !isArgValue(Arg)) break :mock_continue;
                const Type: type = @field(Arg, "Type");
                const info: Info = comptime field.defaultValue().?.info;

                const field_ptr: *Value(Type) = &@field(container, field.name);

                const value = blk: {
                    if (info.isPositional()) {
                        nth_postional_field += 1;
                        if (nth_postional_field == nth_positional_arg) {
                            break :blk arg;
                        } else {
                            break :mock_continue;
                        }
                    } else if (try info.match(arg)) |value| {
                        break :blk value;
                    } else break :mock_continue;
                };

                field_ptr.value = if (Type == []const u8) value else switch (@typeInfo(Type)) {
                    .int => try std.fmt.parseInt(Type, value, 10),
                    .bool => inline for (.{ "true", "yes", "y", "1" }) |yes| {
                        if (std.ascii.eqlIgnoreCase(yes, value)) break true;
                    } else false,
                    .@"enum" => std.meta.stringToEnum(Type, value) orelse
                        return error.UnmatchedEnum,
                    .@"union" => |u| inline for (u.fields) |uf| {
                        // union is treated as subcommand
                        if (std.mem.eql(u8, value, uf.name)) {
                            field_ptr.value = @unionInit(
                                Type,
                                uf.name,
                                try parse(uf.type, args[i + 1 ..]),
                            );
                            @memset(set_fields[i + 1 ..], true);
                            break :outer;
                        }
                    } else return error.UnmatchedUnion,
                    else => @compileError(std.fmt.comptimePrint(
                        "unsupported type: {}",
                        .{Type},
                    )),
                };

                set_fields[j] = true;
                break :mock_break;
            }

            return error.UnusedArgument;
        }
    }

    inline for (fields, set_fields) |field, set| mock_continue: {
        const Arg = field.type;
        if (comptime !isArgValue(Arg)) break :mock_continue;
        const info: Info = comptime field.defaultValue().?.info;
        if (info.required and !set) return error.MissingArgument;
    }

    return container;
}

test "arg input output" {
    const Args = struct {
        help: Help = .{},
        input: String = .{ .info = .{ .long = "input" } },
        output: String = .{ .info = .{ .long = "output" } },
        log_level: Unsigned = .{
            .info = .{ .long = "--level", .required = false },
            .value = 3,
        },
    };

    {
        const args = try parse(Args, &.{ "abc", "123" });
        try std.testing.expectEqualStrings("abc", args.input.value);
        try std.testing.expectEqualStrings("123", args.output.value);
        try std.testing.expectEqual(3, args.log_level.value);
    }

    {
        const args = try parse(Args, &.{ "abc", "123", "--level=100" });
        try std.testing.expectEqualStrings("abc", args.input.value);
        try std.testing.expectEqualStrings("123", args.output.value);
        try std.testing.expectEqual(100, args.log_level.value);
    }

    {
        const args = try parse(Args, &.{ "abc", "123", "--level=100", "--help" });
        try std.testing.expectEqual(true, args.help.value);
    }
}
