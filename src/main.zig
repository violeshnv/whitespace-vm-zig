const std = @import("std");
const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    try cli.parseAndRun(init, args[1..]);
}

test {
    std.testing.refAllDecls(@This());
}
