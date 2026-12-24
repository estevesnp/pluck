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

    const res = try pluck.run(io, gpa, env_map, .{ .items = &.{
        // "foo",
        // "bar",
        // "baz",
        // "foobar",
        // "foobaz",
        // "barbaz",
        // "foobarbaz",
    } }, .{
        .height = 5,
    });
    defer if (res) |r| gpa.free(r);
    std.debug.print("{?q}\n", .{res});
}
