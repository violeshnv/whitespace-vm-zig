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

const log = std.log.scoped(.cli);

pub fn parseAndRun(init: std.process.Init, args: []const []const u8) !void {
    const command = try arg.parse(Command, args);
    try command.run(init);
}

pub const Command = struct {
    help: arg.Help = .{},
    command: arg.Value(union(enum) {
        interpret: Interpret,
        execute: Execute,
        debug: Debug,
    }) = .{
        .info = .{ .long = "command" },
    },

    fn run(self: Command, init: std.process.Init) !void {
        var buf: [128]u8 = undefined;
        var stderr: std.Io.File.Writer = .init(.stderr(), init.io, &buf);

        if (self.help.value) {
            try stderr.interface.writeAll(self.help.message);
            try stderr.flush();
            return;
        }

        switch (self.command.value) {
            inline else => |c| {
                if (c.help.value) {
                    try stderr.interface.writeAll(c.help.message);
                    try stderr.flush();
                    return;
                }
                try c.run(init);
            },
        }
    }
};

const Interpret = struct {
    help: arg.Help = .{},

    source: arg.String = .{
        .value = &.{},
        .info = .{
            .long = "source",
            .required = false,
        },
    },

    output: arg.String = .{
        .value = &.{},
        .info = .{
            .long = "output",
            .required = false,
        },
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
        assert(!self.help.value);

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
        .info = .{
            .long = "binary",
        },
    },

    input: arg.String = .{
        .info = .{
            .long = "input",
            .required = false,
        },
        .value = &.{}, // default to stdin
    },

    output: arg.String = .{
        .value = &.{}, // default to stdout
        .info = .{
            .long = "output",
            .required = false,
        },
    },

    fn run(self: Execute, init: std.process.Init) !void {
        assert(!self.help.value);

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

    const DebugCommand = struct {
        help: arg.Help = .{
            .long = "help",
            .message =
            \\Commands for debug:
            \\    step [<int>]
            \\    input <string>
            \\    show <stack|heap|flow>
            \\
            ,
        },
        command: arg.Value(union(enum) {
            step: struct {
                n: arg.Unsigned = .{
                    .value = 1,
                    .info = .{
                        .long = "n",
                        .required = false,
                    },
                },
            },
            input: struct {
                string: arg.String = .{
                    .info = .{
                        .long = "string",
                    },
                },
            },
            show: struct {
                what: arg.Value(enum { stack, heap, flow }) = .{
                    .info = .{
                        .long = "what",
                    },
                },
            },
        }) = .{
            .info = .{ .long = "command" },
        },
    };

    fn run(self: Debug, init: std.process.Init) !void {
        assert(!self.help.value);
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

        var backing: std.Io.Writer.Allocating = .init(init.gpa);
        defer backing.deinit();
        var backing_reader: std.Io.Reader = .fixed(backing.written());

        var bfa_buf: [1024]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&bfa_buf, init.gpa);

        var writer_buf: [256]u8 = undefined;
        var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &writer_buf);

        var vm: VM = .{
            .allocator = init.gpa,
            .tree = .init,
            .input = &backing_reader,
            .output = &stdout.interface,
            .stack = .init(bfa.allocator()),
            .heap = .init(init.gpa),
            .flow = .init(
                init.gpa,
                try .load(&binary_reader.interface, init.gpa),
            ),
        };
        defer vm.deinit();

        var reader_buf: [64]u8 = undefined;
        var stdin: std.Io.File.Reader = .init(.stdin(), init.io, &reader_buf);

        var remain_step: u64 = 0;

        while (true) {
            try stdout.interface.writeAll("::> ");
            try stdout.interface.flush();

            const raw_input = try stdin.interface.takeDelimiter('\n') orelse break;
            var it = std.mem.tokenizeAny(
                u8,
                raw_input,
                &std.ascii.whitespace,
            );

            var arg_list: std.ArrayList([]const u8) = .empty;
            defer arg_list.deinit(init.gpa);
            while (it.next()) |item| try arg_list.append(init.gpa, item);

            const dc = arg.parse(DebugCommand, arg_list.items) catch {
                try stdout.interface.writeAll("type 'help' to get help\n");
                try stdout.flush();
                continue;
            };
            if (dc.help.value) {
                try stdout.interface.writeAll(dc.help.message);
                try stdout.flush();
                continue;
            }

            sw: switch (dc.command.value) {
                .step => |step| {
                    for (0..step.n.value) |i| vm.step() catch |e| switch (e) {
                        error.EndOfStream => {
                            remain_step += step.n.value - i;
                        },
                        error.EndOfProgram => break,
                        else => return e,
                    };
                },
                .input => |input| {
                    try backing.writer.writeAll(input.string.value);
                    backing_reader = .fixed(backing.written());
                    continue :sw .{
                        .step = .{
                            .n = .{
                                .info = undefined,
                                .value = remain_step,
                            },
                        },
                    };
                },
                .show => |show| switch (show.what.value) {
                    .stack => {
                        try stdout.interface.print("{f}\n", .{vm.stack});
                    },
                    .heap => {
                        try stdout.interface.print("{f}\n", .{vm.heap});
                    },
                    .flow => {
                        try stdout.interface.print("{f}\n", .{vm.flow});
                    },
                },
            }

            try stdout.interface.flush();
        }
    }
};
