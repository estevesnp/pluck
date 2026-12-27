const std = @import("std");
const Io = std.Io;

const assert = std.debug.assert;

const vaxis = @import("vaxis");
const Key = vaxis.Key;
const TextInput = vaxis.widgets.TextInput;

const zf = @import("zf");

pub const Input = struct {
    items: []const []const u8,
};

pub const Opts = struct {
    prompt: []const u8 = "> ",
    height: u16 = 10,
};

const Event = union(enum) {
    key_press: Key,
    winsize: vaxis.Winsize,
};

const State = struct {
    query: TextInput,
    filtered: std.ArrayList(Haystack) = .empty,
    prompt: []const u8,
    height: u16,
    offset: usize,
    selection: usize,

    fn init(gpa: std.mem.Allocator, height: u16, prompt: []const u8) State {
        return .{
            .query = .init(gpa),
            .filtered = .empty,

            .height = height,
            .prompt = prompt,

            .offset = 0,
            .selection = 0,
        };
    }

    fn deinit(self: *State, gpa: std.mem.Allocator) void {
        self.query.deinit();
        self.filtered.deinit(gpa);
    }

    fn itemsToDisplay(state: State) u16 {
        return @min(state.height -| 1, state.filtered.items.len);
    }

    fn normalizeOffset(self: *State) void {
        const visible = self.itemsToDisplay();
        if (visible == 0) return;

        if (self.selection < self.offset) {
            self.offset = self.selection;
        } else if (self.selection >= self.offset + visible) {
            self.offset = self.selection - visible + 1;
        }

        // handle resizes
        self.offset = @min(self.offset, self.filtered.items.len - visible);
    }
};

const Haystack = struct {
    str: []const u8,
    rank: f64,

    fn sort(_: void, a: Haystack, b: Haystack) bool {
        // first by rank
        if (a.rank < b.rank) return true;
        if (a.rank > b.rank) return false;

        // then by length
        if (a.str.len < b.str.len) return true;
        if (a.str.len > b.str.len) return false;

        // then alphabetically
        for (a.str, 0..) |c, i| {
            if (c < b.str[i]) return true;
            if (c > b.str[i]) return false;
        }
        return false;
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

    try loop.installResizeHandler();
    defer loop.uninstallResizeHandler();

    var query_buf: std.ArrayList(u8) = .empty;
    defer query_buf.deinit(gpa);

    var needle_buf: std.ArrayList([]const u8) = .empty;
    defer needle_buf.deinit(gpa);

    var state: State = .init(gpa, opts.height, opts.prompt);
    defer state.deinit(gpa);

    try state.filtered.ensureTotalCapacity(gpa, input.items.len);
    for (input.items) |item|
        try state.filtered.append(gpa, .{ .str = item, .rank = 0 });

    while (true) {
        const query_init_len = state.query.buf.realLength();

        const event = try loop.nextEvent();
        switch (event) {
            .winsize => |ws| {
                try vx.resize(gpa, tty.writer(), ws);
                state.height = @min(opts.height, ws.rows);
            },
            .key_press => |kp| {
                if (kp.matches('c', .{ .ctrl = true }) or kp.matches(Key.escape, .{})) {
                    return null;
                } else if (kp.matches(Key.down, .{}) or kp.matches('n', .{ .ctrl = true })) {
                    if (state.selection + 1 < state.filtered.items.len) {
                        state.selection += 1;
                    }
                } else if (kp.matches(Key.up, .{}) or kp.matches('p', .{ .ctrl = true })) {
                    state.selection -|= 1;
                } else if (kp.matches(Key.enter, .{})) {
                    if (state.filtered.items.len == 0) return null;
                    return try gpa.dupe(u8, state.filtered.items[state.selection].str);
                } else {
                    try state.query.update(.{ .key_press = kp });
                }
            },
        }

        state.normalizeOffset();

        if (query_init_len != state.query.buf.realLength()) {
            state.offset = 0;
            state.selection = 0;
            try rankAndSortHaystacks(gpa, &state, input.items, &needle_buf, &query_buf);
        }

        try draw(&vx, &tty, &state);
    }
}

fn draw(vx: *vaxis.Vaxis, tty: *vaxis.Tty, state: *State) !void {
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

    for (state.filtered.items[state.offset..][0..items_to_display], 0..) |entry, row| {
        // TODO - hightlight
        _ = items.printSegment(.{
            .text = entry.str,
            .style = .{ .reverse = row + state.offset == state.selection },
        }, .{
            .row_offset = @intCast(row),
            .wrap = .none,
        });
    }

    try vx.render(tty.writer());
}

fn rankAndSortHaystacks(
    gpa: std.mem.Allocator,
    state: *State,
    items: []const []const u8,
    needle_buf: *std.ArrayList([]const u8),
    query_buf: *std.ArrayList(u8),
) !void {
    state.filtered.clearRetainingCapacity();
    query_buf.clearRetainingCapacity();
    needle_buf.clearRetainingCapacity();

    const query_len = state.query.buf.realLength();
    if (query_len == 0) {
        for (items) |item|
            try state.filtered.append(gpa, .{ .str = item, .rank = 0 });
        return;
    }

    try query_buf.ensureTotalCapacity(gpa, query_len);
    try query_buf.appendSlice(gpa, state.query.buf.firstHalf());
    try query_buf.appendSlice(gpa, state.query.buf.secondHalf());

    var needle_it = std.mem.tokenizeScalar(u8, query_buf.items, ' ');
    while (needle_it.next()) |needle| {
        try needle_buf.append(gpa, needle);
    }

    for (items) |haystack| {
        // TODO - check for case sensitivity and plain (opts?)
        const rank = zf.rank(haystack, needle_buf.items, .{});
        if (rank) |r| try state.filtered.append(gpa, .{ .str = haystack, .rank = r });
    }
    std.sort.block(Haystack, state.filtered.items, {}, Haystack.sort);
}

test "State.normalizeOffset" {
    const gpa = std.testing.allocator;

    var state: State = .init(gpa, 0, "> ");
    defer state.deinit(gpa);

    // no change
    {
        try testInitState(gpa, &state, .{
            .items = 5,
            .height = 3,
            .offset = 0,
            .selection = 0,
        });
        state.normalizeOffset();
        try std.testing.expectEqual(0, state.offset);
    }

    // scroll down
    {
        try testInitState(gpa, &state, .{
            .items = 10,
            .height = 4,
            .offset = 0,
            .selection = 4,
        });
        state.normalizeOffset();
        try std.testing.expectEqual(2, state.offset);
    }

    // scroll up
    {
        try testInitState(gpa, &state, .{
            .items = 10,
            .height = 4,
            .offset = 7,
            .selection = 4,
        });
        state.normalizeOffset();
        try std.testing.expectEqual(4, state.offset);
    }

    // window resize
    {
        try testInitState(gpa, &state, .{
            .items = 10,
            .height = 4,
            .offset = 7,
            .selection = 9,
        });
        state.normalizeOffset();
        try std.testing.expectEqual(7, state.offset);

        // grow the window while scrolled to the bottom.
        state.height = 7;
        state.normalizeOffset();
        try std.testing.expectEqual(4, state.offset);

        // shrink the window and keep the last entry visible.
        state.height = 4;
        state.normalizeOffset();
        try std.testing.expectEqual(7, state.offset);
    }
}

fn testInitState(
    gpa: std.mem.Allocator,
    state: *State,
    opts: struct { items: usize, height: u16, offset: usize, selection: usize },
) !void {
    state.height = opts.height;
    state.offset = opts.offset;
    state.selection = opts.selection;

    state.filtered.clearRetainingCapacity();
    for (0..opts.items) |_|
        try state.filtered.append(gpa, .{ .str = "", .rank = 0 });
}

test {
    std.testing.refAllDecls(@This());
}
