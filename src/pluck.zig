const std = @import("std");
const Io = std.Io;

pub const Opts = struct {};

pub fn run(io: Io, gpa: std.mem.Allocator, opts: Opts) !?[]const u8 {
    _ = io;
    _ = gpa;
    _ = opts;
    return null;
}

test {
    std.testing.refAllDecls(@This());
}
