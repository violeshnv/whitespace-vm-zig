const std = @import("std");

const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !void {
    std.debug.print("{s}\n", .{init.minimal.args.vector[0]});

    const command: cli.Command = try .parse(init.gpa, &.{
        "interpret",
        "src/count.ws",
        "count.ws_binary",
    });
    defer command.deinit();

    try command.run(init);
}
