const std = @import("std");
const Io = std.Io;

const vaxis = @import("vaxis");
const Key = vaxis.Key;
const TextInput = vaxis.widgets.TextInput;

pub const Input = struct {
    items: []const []const u8,
};

pub const Opts = struct {
    prompt: []const u8 = "> ",
    height: ?u16 = null,
};

const Event = union(enum) {
    key_press: Key,
    winsize: vaxis.Winsize,
};

const State = struct {
    query: *TextInput,
    items: []const []const u8,
    prompt: []const u8,
    height: u16,
    offset: usize = 0,
    selection: usize = 0,

    fn itemsToDisplay(state: State) u16 {
        return @min(state.height - 1, state.items.len);
    }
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
    const height = opts.height orelse (try tty.getWinsize()).cols;

    // TODO - to get the slice from here, we will need to allocate
    // maybe create own buffer and editing operations
    var query: TextInput = .init(gpa);
    defer query.deinit();

    var state: State = .{
        .query = &query,
        .items = input.items,
        .height = height,
        .prompt = opts.prompt,
    };

    const items_to_display = state.itemsToDisplay();

    while (true) {
        const event = try loop.nextEvent();
        switch (event) {
            .winsize => |ws| try vx.resize(gpa, tty.writer(), ws),
            .key_press => |kp| {
                if (kp.matches('c', .{ .ctrl = true })) {
                    return null;
                } else if (kp.matches(Key.down, .{}) or kp.matches('n', .{ .ctrl = true })) {
                    if (items_to_display > 0 and state.selection < items_to_display - 1) {
                        state.selection += 1;
                    } else if (state.offset + items_to_display < state.items.len) {
                        state.offset += 1;
                    }
                } else if (kp.matches(Key.up, .{}) or kp.matches('p', .{ .ctrl = true })) {
                    if (state.selection > 0) {
                        state.selection -= 1;
                    } else if (state.offset > 0) {
                        state.offset -= 1;
                    }
                } else if (kp.matches(Key.enter, .{})) {
                    const idx = state.selection + state.offset;
                    return if (idx >= state.items.len) null else try gpa.dupe(u8, state.items[idx]);
                } else {
                    try query.update(.{ .key_press = kp });
                }
            },
        }

        try draw(&vx, &tty, state);
    }
}

fn draw(vx: *vaxis.Vaxis, tty: *vaxis.Tty, state: State) !void {
    const win = vx.window();
    win.clear();

    const display = win.child(.{ .height = state.height });

    const prompt = display.printSegment(.{ .text = state.prompt }, .{});
    state.query.draw(win.child(.{ .x_off = prompt.col, .height = 1 }));

    const items_to_display = state.itemsToDisplay();

    const items = display.child(.{
        .height = items_to_display,
        .y_off = 1,
    });

    for (state.items[state.offset..][0..items_to_display], 0..) |entry, row| {
        _ = items.printSegment(.{
            .text = entry,
            .style = .{ .reverse = row == state.selection },
        }, .{
            .row_offset = @intCast(row),
        });
    }

    try vx.render(tty.writer());
}

test {
    std.testing.refAllDecls(@This());
}
