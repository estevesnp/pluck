const std = @import("std");
const Io = std.Io;

const vaxis = @import("vaxis");

const TextInput = vaxis.widgets.TextInput;

pub const Input = struct {
    items: []const []const u8,
};

pub const Opts = struct {
    height: ?u16 = null,
};

const Event = union(enum) {
    key_press: vaxis.Key,
    winsize: vaxis.Winsize,
};

pub fn run(
    io: Io,
    gpa: std.mem.Allocator,
    env_map: *std.process.Environ.Map,
    input: Input,
    opts: Opts,
) !?[]const u8 {
    var tty_buf: [1024]u8 = undefined;
    var tty: vaxis.Tty = try .init(io, &tty_buf);
    defer tty.deinit();

    var vx = try vaxis.init(io, gpa, env_map, .{});
    defer vx.deinit(gpa, tty.writer());

    var loop: vaxis.Loop(Event) = .init(io, &tty, &vx);

    try loop.start();
    defer loop.stop();

    // TODO - is this what we want? maybe measure from cursor to bottom instead?
    const height = opts.height orelse blk: {
        const size = try tty.getWinsize();
        break :blk size.cols - 1;
    };

    // TODO - to get the slice from here, we will need to allocate. maybe create your own buffer
    var query: TextInput = .init(gpa);
    defer query.deinit();

    while (true) {
        const event = try loop.nextEvent();
        switch (event) {
            .winsize => |ws| try vx.resize(gpa, tty.writer(), ws),
            .key_press => |kp| {
                if (kp.matches('c', .{ .ctrl = true })) {
                    return null;
                }
                try query.update(.{ .key_press = kp });
            },
        }

        const win = vx.window();
        win.clear();

        const prompt = win.printSegment(.{ .text = "> " }, .{});
        query.draw(win.child(.{ .x_off = prompt.col, .height = 1 }));

        const items = win.child(.{
            .height = height,
        });

        const items_to_draw = std.math.clamp(input.items.len, 0, height);
        for (input.items[0..items_to_draw], 1..) |entry, row| {
            _ = items.printSegment(.{ .text = entry }, .{ .row_offset = @intCast(row) });
        }

        try vx.render(tty.writer());
    }

    return try query.toOwnedSlice(gpa);
}

test {
    std.testing.refAllDecls(@This());
}
