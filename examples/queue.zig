const std = @import("std");
const Io = std.Io;
const pluck = @import("pluck");

/// suppress libvaxis debug and info logs
pub const std_options = pluck.std_options;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var queue_buf: [256][]const u8 = undefined;
    var queue: Io.Queue([]const u8) = .init(&queue_buf);

    var fut = try io.concurrent(publish, .{ io, init.arena.allocator(), &queue });
    defer fut.cancel(io) catch {};

    const res = try pluck.run(io, gpa, .{ .queue = &queue }, .{});
    std.debug.print("{?q}\n", .{res});
}

fn publish(io: Io, arena: std.mem.Allocator, queue: *Io.Queue([]const u8)) !void {
    var count: usize = 0;
    while (count < 10) : (count += 1) {
        const str = try arena.print("entry-{d}", .{count});
        try queue.putOne(io, str);
        try io.sleep(.fromMilliseconds(500), .real);
    }
}
