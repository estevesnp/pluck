const std = @import("std");
const pluck = @import("pluck");

/// suppress libvaxis debug and info logs
pub const std_options = pluck.std_options;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    const res = try pluck.run(io, gpa, .{ .slice = &.{ "foo", "bar", "baz" } }, .{});
    std.debug.print("{?q}\n", .{res});
}
