const std = @import("std");
const Io =std.Io;

const pluck = @import("pluck");

pub fn main(init: std.process.Init) !void {
    try Io.File.stdout().writeStreamingAll(init.io, "Hello, World!\n");
}
