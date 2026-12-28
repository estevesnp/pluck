const std = @import("std");
const Io = std.Io;

pub const std_options: std.Options = .{
    .log_scope_levels = &.{
        .{ .scope = .vaxis, .level = .warn },
    },
};

const pluck = @import("pluck");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const env_map = init.environ_map;

    var queue_buf: [256][]const u8 = undefined;
    var queue: Io.Queue([]const u8) = .init(&queue_buf);

    var fut = try io.concurrent(publish, .{ io, init.arena.allocator(), &queue });
    defer fut.cancel(io) catch {};

    const input: pluck.Input = .{
        // .queue = &queue,
        .slice = &.{ "foo", "bar", "baz", "foobar", "foobaz", "barbaz", "foobarbaz" },
    };

    const res = try pluck.run(io, gpa, env_map, input, .{});
    std.debug.print("{?q}\n", .{res});
}

fn publish(io: Io, arena: std.mem.Allocator, queue: *Io.Queue([]const u8)) !void {
    var count: usize = 0;
    while (count < 10) : (count += 1) {
        const str = try arena.print("entry-{d}", .{count});
        try queue.putOne(io, str);
        try io.sleep(.fromSeconds(1), .real);
    }
}
