const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const arg = @import("arg.zig");
const decode = @import("decode.zig");
const Tree = @import("tree.zig").WhiteSpaceTree;
const Flow = @import("Flow.zig");
const VM = @import("VM.zig");
const BufferFirstAllocator = @import("BufferFirstAllocator.zig");

const log = std.log.scoped(.cli);

pub fn parseAndRun(init: std.process.Init, args: []const []const u8) !void {
    const command = arg.parse(Command, args) catch |e| {
        var buf: [64]u8 = undefined;
        var stderr: std.Io.File.Writer = .init(.stderr(), init.io, &buf);
        try stderr.interface.print("Failed to parse arguments: {}\n", .{e});
        try stderr.interface.writeAll(comptime arg.Help.defaultMessage(Command));
        try stderr.interface.flush();
        return;
    };
    try command.run(init);
}

pub const Command = struct {
    help: arg.Help = .{},
    command: arg.Value(union(enum) {
        run: Run,
        interpret: Interpret,
        execute: Execute,
        debug: Debug,
    }) = .{
        .info = .{
            .long = "command",
            .description =
            \\the command to run, can be 'run', 'interpret', 'execute' or 'debug'
            \\pass --help to subcommand for more information
            ,
        },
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

fn intepretSource(
    io: std.Io,
    allocator: Allocator,
    source_file: []const u8,
    human_readable: bool,
) !Flow {
    const cwd = std.Io.Dir.cwd();

    const source = if (source_file.len == 0)
        std.Io.File.stdin()
    else blk: {
        errdefer log.err("failed to open {s}", .{source_file});
        break :blk try cwd.openFile(
            io,
            source_file,
            .{ .mode = .read_only },
        );
    };
    defer if (source_file.len != 0) source.close(io);

    var buf: [256]u8 = undefined;
    var source_reader = source.reader(io, &buf);
    var convert_buf: [64]u8 = undefined;
    var converter: decode.HumanReadableConverter = .init(
        &source_reader.interface,
        &convert_buf,
    );

    const reader = if (human_readable)
        &converter.interface
    else
        &source_reader.interface;

    var tree: Tree = .init;
    var flow: Flow = .init(allocator, null);
    errdefer flow.deinit();

    while (try decode.readCode(reader, &tree, allocator)) |code| {
        defer if (code.op.param) allocator.free(code.arg.inner);
        try flow.appendCode(code);
    }

    return flow;
}

const Run = struct {
    help: arg.Help = .{},

    source: arg.String = .{
        .info = .{
            .description = "the source file to run",
            .long = "source",
        },
    },

    human_readable: arg.Boolean = .{
        .value = false,
        .info = .{
            .description = "the source code replaces ' ' with [Space], '\\t' with [Tab], and '\\n' with [LF]",
            .long = "--human-readable",
            .needs_value = false,
            .required = false,
            .short = 'h',
        },
    },

    fn run(self: Run, init: std.process.Init) !void {
        assert(!self.help.value);
        var reader_buf: [64]u8 = undefined;
        var stdin: std.Io.File.Reader = .init(.stdin(), init.io, &reader_buf);

        var writer_buf: [256]u8 = undefined;
        var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &writer_buf);

        var bfa_buf: [1024]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&bfa_buf, init.gpa);

        var vm: VM = .{
            .input = &stdin.interface,
            .output = &stdout.interface,
            .stack = .init(bfa.allocator()),
            .heap = .init(init.gpa),
            .flow = try intepretSource(
                init.io,
                init.gpa,
                self.source.value,
                self.human_readable.value,
            ),
        };
        defer vm.deinit();

        while (vm.step()) {} else |e| switch (e) {
            error.EndOfProgram => {},
            else => |err| return err,
        }
    }
};

const Interpret = struct {
    help: arg.Help = .{},

    source: arg.String = .{
        .info = .{
            .long = "source",
            .description = "the source file to interpret",
        },
    },

    output: arg.String = .{
        .value = &.{},
        .info = .{
            .long = "output",
            .description = "the file to write the interpreted codes, if not provided, write to stdout",
            .required = false,
        },
    },

    human_readable: arg.Boolean = .{
        .value = false,
        .info = .{
            .description = "the source code replaces ' ' with [Space], '\\t' with [Tab], and '\\n' with [LF]",
            .long = "--human-readable",
            .needs_value = false,
            .required = false,
            .short = 'h',
        },
    },

    fn run(self: Interpret, init: std.process.Init) !void {
        assert(!self.help.value);
        const cwd = std.Io.Dir.cwd();

        var flow = try intepretSource(
            init.io,
            init.gpa,
            self.source.value,
            self.human_readable.value,
        );
        defer flow.deinit();

        const output = if (self.output.value.len == 0)
            std.Io.File.stdout()
        else blk: {
            errdefer log.err("failed to create {s}", .{self.output.value});
            break :blk try cwd.createFile(
                init.io,
                self.output.value,
                .{},
            );
        };
        defer if (self.output.value.len != 0) output.close(init.io);
        var writer_buf: [64]u8 = undefined;
        var output_writer = output.writer(init.io, &writer_buf);
        try flow.codes.dump(&output_writer.interface);
    }
};

const Execute = struct {
    help: arg.Help = .{},

    binary: arg.String = .{
        .info = .{
            .description = "the binary file to execute",
            .long = "binary",
        },
    },

    input: arg.String = .{
        .value = &.{}, // default to stdin
        .info = .{
            .long = "input",
            .description = "the file to read the runtime input, if not provided, read from stdin",
            .required = false,
        },
    },

    output: arg.String = .{
        .value = &.{}, // default to stdout
        .info = .{
            .long = "output",
            .description = "the file to write the runtime output, if not provided, write to stdout",
            .required = false,
        },
    },

    fn run(self: Execute, init: std.process.Init) !void {
        assert(!self.help.value);

        const cwd = std.Io.Dir.cwd();

        log.debug("binary: {s}", .{self.binary.value});
        const binary = blk: {
            errdefer log.err("failed to open {s}", .{self.binary.value});
            break :blk try cwd.openFile(
                init.io,
                self.binary.value,
                .{ .mode = .read_only },
            );
        };
        defer binary.close(init.io);
        var binary_buf: [64]u8 = undefined;
        var binary_reader = binary.reader(init.io, &binary_buf);

        log.debug("input: {s}", .{self.input.value});
        const input = if (self.input.value.len == 0)
            std.Io.File.stdin()
        else blk: {
            errdefer log.err("failed to open {s}", .{self.input.value});
            break :blk try cwd.openFile(
                init.io,
                self.input.value,
                .{ .mode = .read_only },
            );
        };
        defer if (self.input.value.len != 0) input.close(init.io);
        var reader_buf: [64]u8 = undefined;
        var input_reader = input.reader(init.io, &reader_buf);

        log.debug("output: {s}", .{self.output.value});
        const output = if (self.output.value.len == 0)
            std.Io.File.stdout()
        else blk: {
            errdefer log.err("failed to open {s}", .{self.output.value});
            break :blk try cwd.openFile(
                init.io,
                self.output.value,
                .{ .mode = .write_only },
            );
        };
        defer if (self.output.value.len != 0) output.close(init.io);
        var writer_buf: [64]u8 = undefined;
        var output_writer = output.writer(init.io, &writer_buf);

        var bfa_buf: [1024]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&bfa_buf, init.gpa);

        var vm: VM = .{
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
        .info = .{
            .long = "binary",
            .description = "the binary file to execute",
        },
        .value = &.{},
    },

    const DebugCommand = struct {
        help: arg.Help = .{
            .long = "help",
            .message =
            \\Commands for debug:
            \\    step [<int>]              Run n steps, default n is 1, if n is 0, run until the program
            \\                              finishes or waiting for input.
            \\    restart                   Restart the program. Input will be cleared.
            \\    input "<string>"          Input something to the program, the qoutes are required.
            \\                              Must input at once, e.g., you cannot input "1" and then input "2" to
            \\                              make the program receive "12", you have to input "12" at once.
            \\                              Next input will overwrite the previous input.
            \\                              To input ", just place it in the string and make sure it
            \\                              is not the first or last quote.
            \\                              To input \, use \\; to input newline, use \n.
            \\    show <stack|heap|flow>    show the content of stack, heap or flow.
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
            restart: struct {},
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

        // Construct VM

        log.debug("binary: {s}", .{self.binary.value});
        const binary = blk: {
            errdefer log.err("failed to open {s}", .{self.binary.value});
            break :blk try cwd.openFile(
                init.io,
                self.binary.value,
                .{ .mode = .read_only },
            );
        };
        defer binary.close(init.io);
        var binary_buf: [64]u8 = undefined;
        var binary_reader = binary.reader(init.io, &binary_buf);

        var backing_reader: std.Io.Reader = .fixed(&.{});
        defer init.gpa.free(backing_reader.buffer);

        var reader_buf: [64]u8 = undefined;
        var stdin: std.Io.File.Reader = .init(.stdin(), init.io, &reader_buf);

        var writer_buf: [256]u8 = undefined;
        var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &writer_buf);

        var bfa_buf: [1024]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&bfa_buf, init.gpa);

        var vm: VM = .{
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

        // Read debug commands from stdin

        while (true) {
            try stdout.interface.writeAll("::> ");
            try stdout.interface.flush();

            // parse input

            const raw_input = try stdin.interface.takeDelimiter('\n') orelse break;
            var it = std.mem.tokenizeAny(
                u8,
                raw_input,
                &std.ascii.whitespace,
            );

            const first = it.next() orelse continue;

            const dc = arg.parse(
                DebugCommand,
                if (it.peek()) |_| &.{ first, it.rest() } else &.{first},
            ) catch {
                try stdout.interface.writeAll("type 'help' to get help\n");
                try stdout.flush();
                continue;
            };
            if (dc.help.value) {
                try stdout.interface.writeAll(dc.help.message);
                try stdout.flush();
                continue;
            }

            // execute command

            switch (dc.command.value) {
                .step => |step| {
                    const n = if (step.n.value == 0)
                        std.math.maxInt(arg.Unsigned.Type)
                    else
                        step.n.value;
                    for (0..n) |_| vm.step() catch |e| switch (e) {
                        error.EndOfStream => {
                            // step back to the instruction that causes EndOfStream, only io
                            // command can cause EndOfStream, so use -= 1 to stepping back.
                            vm.flow.pc -= 1;
                            try stdout.interface.writeAll("waiting for input...\n");
                            break;
                        },
                        error.EndOfProgram => {
                            try stdout.interface.writeAll("end of program...\n");
                            break;
                        },
                        else => return e,
                    };
                },
                .restart => {
                    vm.restart();
                    backing_reader = .fixed(&.{});
                },
                .input => |input| {
                    const raw_string = try init.gpa.dupe(u8, input.string.value);
                    init.gpa.free(backing_reader.buffer);
                    backing_reader = .fixed(transcriptInput(raw_string));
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

/// Convert \\ and \n inside the quotes.
/// The result is part of raw_input.
fn transcriptInput(raw_string: []u8) []const u8 {
    // TODO missing quotes causes error
    const string = blk: {
        const begin = std.mem.findScalar(u8, raw_string, '"') orelse
            return raw_string;
        const end = std.mem.findScalarLast(u8, raw_string, '"') orelse
            return raw_string;
        if (begin == end) return raw_string;
        break :blk raw_string[begin + 1 .. end];
    };

    var escape = false;
    var write_index: usize = 0;
    for (string) |c| {
        string[write_index] = if (escape) switch (c) {
            '\\' => '\\',
            'n' => '\n',
            else => c,
        } else if (c == '\\') {
            escape = true;
            continue;
        } else c;

        escape = false;
        write_index += 1;
    }

    return string[0..write_index];
}
