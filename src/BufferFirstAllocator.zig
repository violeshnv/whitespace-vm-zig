const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// Same as std.heap.StackFallbackAllocator, except API changes
const BufferFirstAllocator = @This();

first: std.heap.FixedBufferAllocator,
second: Allocator,

pub fn init(buffer: []u8, second: Allocator) BufferFirstAllocator {
    return .{
        .first = .init(buffer),
        .second = second,
    };
}

pub fn allocator(self: *BufferFirstAllocator) Allocator {
    return .{
        .ptr = self,
        .vtable = &.{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        },
    };
}

pub fn owningAllocator(self: *BufferFirstAllocator, memory: []u8) Allocator {
    return if (self.first.ownsPtr(memory.ptr)) self.first.allocator() else self.second;
}

fn alloc(ptr: *anyopaque, len: usize, alignment: Alignment, ret_addr: usize) ?[*]u8 {
    const self: *BufferFirstAllocator = @ptrCast(@alignCast(ptr));
    return self.first.allocator().rawAlloc(len, alignment, ret_addr) orelse
        self.second.rawAlloc(len, alignment, ret_addr);
}

fn resize(ptr: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) bool {
    const self: *BufferFirstAllocator = @ptrCast(@alignCast(ptr));
    return self.owningAllocator(memory).rawResize(memory, alignment, new_len, ret_addr);
}

fn remap(ptr: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    const self: *BufferFirstAllocator = @ptrCast(@alignCast(ptr));
    return self.owningAllocator(memory).rawRemap(memory, alignment, new_len, ret_addr);
}

fn free(ptr: *anyopaque, memory: []u8, alignment: Alignment, ret_addr: usize) void {
    const self: *BufferFirstAllocator = @ptrCast(@alignCast(ptr));
    return self.owningAllocator(memory).rawFree(memory, alignment, ret_addr);
}

test BufferFirstAllocator {
    inline for (.{ 0, 2, 8, 64, 1024, 4096 }) |len| {
        var buf: [len]u8 = undefined;
        var bfa: BufferFirstAllocator = .init(&buf, testing.allocator);
        try std.heap.testAllocator(bfa.allocator());
    }
}
