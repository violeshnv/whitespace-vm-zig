const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const arg = @import("arg.zig");
const io = @import("io.zig");
const Tree = @import("tree.zig").WhiteSpaceTree;
const Flow = @import("Flow.zig");
const VM = @import("VM.zig");
const BufferFirstAllocator = @import("BufferFirstAllocator.zig");

pub const Command = struct {
    help: arg.Help = .{},
    command: arg.String = .{
        .info = .{ .long = "command" },
    },
    remaining: arg.VarArg,

    pub fn parse(allocator: Allocator, args: []const []const u8) !Command {
        return try arg.parse(
            Command,
            .{
                .remaining = .{
                    .allocator = allocator,
                    .collecting = .all,
                },
            },
            args,
        );
    }

    pub fn deinit(self: Command) void {
        self.remaining.allocator.free(self.remaining.value);
    }

    pub fn run(self: Command, init: std.process.Init) !void {
        const map = .{
            .interpret = Interpret,
            .execute = Execute,
            .debug = Debug,
        };

        inline for (std.meta.fields(@TypeOf(map))) |field| {
            const SubCommand = @field(map, field.name);
            if (std.mem.eql(u8, field.name, self.command.value)) {
                const sub = arg.parse(
                    SubCommand,
                    .{},
                    self.remaining.value,
                ) catch |e| switch (e) {
                    error.Help => return std.debug.print( // TODO to stderr
                        "{s}",
                        .{self.help.message},
                    ),
                    else => return e,
                };
                return try sub.run(init);
            }
        }
    }
};

const Interpret = struct {
    help: arg.Help = .{},

    source: arg.String = .{
        .value = &.{},
        .info = .{ .long = "source", .required = false },
    },

    output: arg.String = .{
        .value = &.{},
        .info = .{ .long = "output", .required = false },
    },

    human_readable: arg.Boolean = .{
        .value = false,
        .info = .{
            .description = "the source codes replace ' ' with [Space], '\\t' with [Tab], and '\\n' with [LF]",
            .long = "--human-readable",
            .needs_value = false,
            .required = false,
            .short = 'h',
        },
    },

    fn run(self: Interpret, init: std.process.Init) !void {
        const cwd = std.Io.Dir.cwd();
        const source = if (self.source.value.len == 0)
            std.Io.File.stdin()
        else
            try cwd.openFile(
                init.io,
                self.source.value,
                .{ .mode = .read_only },
            );
        defer if (self.source.value.len != 0) source.close(init.io);

        var buf: [256]u8 = undefined;
        var source_reader = source.reader(init.io, &buf);
        var convert_buf: [64]u8 = undefined;
        var converter: io.HumanReadableConverter = .init(
            &source_reader.interface,
            &convert_buf,
        );
        const reader = if (self.human_readable.value)
            &converter.interface
        else
            &source_reader.interface;

        const allocator = init.arena.allocator();
        var tree: Tree = .init;
        var flow: Flow = .init(allocator, null);

        while (try io.readCode(
            reader,
            &tree,
            allocator,
        )) |code| {
            try flow.appendCode(code);
        }

        const output = if (self.output.value.len == 0)
            std.Io.File.stdout()
        else
            try cwd.createFile(
                init.io,
                self.output.value,
                .{ .exclusive = false },
            );
        defer if (self.output.value.len != 0) output.close(init.io);

        var output_writer = output.writer(init.io, &buf);
        try flow.codes.dump(&output_writer.interface);
    }
};

const Execute = struct {
    help: arg.Help = .{},

    binary: arg.String = .{
        .info = .{ .long = "binary" },
    },

    input: arg.String = .{
        .info = .{ .long = "input", .required = false },
        .value = &.{}, // default to stdin
    },

    output: arg.String = .{
        .info = .{ .long = "output", .required = false },
        .value = &.{}, // default to stdout
    },

    const log = std.log.scoped(.execute);

    fn run(self: Execute, init: std.process.Init) !void {
        const cwd = std.Io.Dir.cwd();

        log.debug("binary: {s}", .{self.binary.value});
        const binary = try cwd.openFile(
            init.io,
            self.binary.value,
            .{ .mode = .read_only },
        );
        defer binary.close(init.io);
        var binary_buf: [64]u8 = undefined;
        var binary_reader = binary.reader(init.io, &binary_buf);

        log.debug("input: {s}", .{self.input.value});
        const input = if (self.input.value.len == 0)
            std.Io.File.stdin()
        else
            try cwd.openFile(
                init.io,
                self.input.value,
                .{ .mode = .read_only },
            );
        defer if (self.input.value.len != 0) input.close(init.io);
        var reader_buf: [64]u8 = undefined;
        var input_reader = input.reader(init.io, &reader_buf);

        log.debug("output: {s}", .{self.output.value});
        const output = if (self.output.value.len == 0)
            std.Io.File.stdin()
        else
            try cwd.openFile(
                init.io,
                self.output.value,
                .{ .mode = .write_only },
            );
        defer if (self.output.value.len != 0) output.close(init.io);
        var writer_buf: [64]u8 = undefined;
        var output_writer = output.writer(init.io, &writer_buf);

        var bfa_buf: [1024]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&bfa_buf, init.gpa);

        var vm: VM = .{
            .allocator = init.gpa,
            .tree = .init,
            .input = &input_reader.interface,
            .output = &output_writer.interface,
            .stack = .init(bfa.allocator()),
            .heap = .init(init.gpa),
            .flow = .init(
                init.gpa,
                try .load(&binary_reader.interface, init.gpa),
            ),
        };
        defer vm.deinit();

        while (vm.step()) {} else |e| switch (e) {
            error.EndOfProgram => {},
            else => |err| return err,
        }
    }
};

const Debug = struct {
    help: arg.Help = .{},

    binary: arg.String = .{
        .info = .{ .long = "binary" },
        .value = &.{},
    },

    fn run(self: Debug, init: std.process.Init) !void {
        _ = self;
        _ = init;
    }
};
