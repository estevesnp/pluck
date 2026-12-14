const std = @import("std");
const Io = std.Io;

const pluck = @import("pluck");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    const res = try pluck.run(io, gpa, .{});
    std.debug.print("{?s}\n", .{res});
}
