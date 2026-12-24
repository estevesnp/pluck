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
    height: ?u16 = null,
};

const Event = union(enum) {
    key_press: Key,
    winsize: vaxis.Winsize,
};

const State = struct {
    query: *TextInput,
    haystacks: *std.ArrayList(Haystack),
    prompt: []const u8,
    height: u16,
    offset: usize = 0,
    selection: usize = 0,

    fn itemsToDisplay(state: State) u16 {
        return @min(state.height - 1, state.haystacks.items.len);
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

    // TODO - is this what we want? maybe measure from cursor to bottom instead? or use a default?
    const height = opts.height orelse (try tty.getWinsize()).rows;
    assert(height > 0);

    // TODO - to get the slice from here, we will need to allocate
    // maybe create own buffer and editing operations
    var query: TextInput = .init(gpa);
    defer query.deinit();

    var query_buf: std.ArrayList(u8) = .empty;
    defer query_buf.deinit(gpa);

    var needle_buf: std.ArrayList([]const u8) = .empty;
    defer needle_buf.deinit(gpa);

    var haystack_buf: std.ArrayList(Haystack) = try .initCapacity(gpa, input.items.len);
    defer haystack_buf.deinit(gpa);

    for (input.items) |item|
        try haystack_buf.append(gpa, .{ .str = item, .rank = 0 });

    var state: State = .{
        .query = &query,
        .haystacks = &haystack_buf,
        .height = height,
        .prompt = opts.prompt,
    };

    while (true) {
        const query_init_len = query.buf.realLength();

        const event = try loop.nextEvent();
        switch (event) {
            .winsize => |ws| try vx.resize(gpa, tty.writer(), ws),
            .key_press => |kp| {
                const items_to_display = state.itemsToDisplay();
                if (kp.matches('c', .{ .ctrl = true }) or kp.matches(Key.escape, .{})) {
                    return null;
                } else if (kp.matches(Key.down, .{}) or kp.matches('n', .{ .ctrl = true })) {
                    if (items_to_display > 0 and state.selection < items_to_display - 1) {
                        state.selection += 1;
                    } else if (state.offset + items_to_display < state.haystacks.items.len) {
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
                    if (idx >= state.haystacks.items.len) return null;
                    return try gpa.dupe(u8, state.haystacks.items[idx].str);
                } else {
                    try query.update(.{ .key_press = kp });
                }
            },
        }

        if (query_init_len != query.buf.realLength()) {
            state.offset = 0;
            state.selection = 0;
            try rankAndSortHaystacks(gpa, input.items, &haystack_buf, &needle_buf, &query_buf, query);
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

    for (state.haystacks.items[state.offset..][0..items_to_display], 0..) |entry, row| {
        // TODO - hightlight
        _ = items.printSegment(.{
            .text = entry.str,
            .style = .{ .reverse = row == state.selection },
        }, .{
            .row_offset = @intCast(row),
            .wrap = .none,
        });
    }

    try vx.render(tty.writer());
}

/// ranks `items` into `haystacks` from `query`
fn rankAndSortHaystacks(
    gpa: std.mem.Allocator,
    items: []const []const u8,
    haystacks: *std.ArrayList(Haystack),
    needle_buf: *std.ArrayList([]const u8),
    query_buf: *std.ArrayList(u8),
    query: TextInput,
) !void {
    haystacks.clearRetainingCapacity();
    query_buf.clearRetainingCapacity();
    needle_buf.clearRetainingCapacity();

    const query_len = query.buf.realLength();
    if (query_len == 0) {
        for (items) |item|
            try haystacks.append(gpa, .{ .str = item, .rank = 0 });
        return;
    }

    try query_buf.ensureTotalCapacity(gpa, query_len);
    try query_buf.appendSlice(gpa, query.buf.firstHalf());
    try query_buf.appendSlice(gpa, query.buf.secondHalf());

    var needle_it = std.mem.tokenizeScalar(u8, query_buf.items, ' ');
    while (needle_it.next()) |needle| {
        try needle_buf.append(gpa, needle);
    }

    for (items) |haystack| {
        // TODO - check for case sensitivity and plain (opts?)
        const rank = zf.rank(haystack, needle_buf.items, .{});
        if (rank) |r| try haystacks.append(gpa, .{ .str = haystack, .rank = r });
    }
    std.sort.block(Haystack, haystacks.items, {}, Haystack.sort);
}

test {
    std.testing.refAllDecls(@This());
}
