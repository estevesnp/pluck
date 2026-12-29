const std = @import("std");
const Io = std.Io;

const assert = std.debug.assert;

const vaxis = @import("vaxis");
const Key = vaxis.Key;
const TextInput = vaxis.widgets.TextInput;

const zf = @import("zf");

/// suppress libvaxis debug and info logs
pub const std_options: std.Options = .{
    .log_scope_levels = &.{
        .{ .scope = .vaxis, .level = .warn },
    },
};

/// picker options
pub const Opts = struct {
    prompt: []const u8 = "> ",
    /// query the picker starts with
    query: []const u8 = "",
    /// picker layout
    layout: Layout = .{ .sized = 10 },
    /// make the fuzzy algorithm respect casing
    case_sensitive: bool = true,
    /// treat the picker options as filepaths for the fuzzy matcher
    filepath: bool = false,
    /// terminal color index for matched characters (e.g.: 2 = green)
    highlight_color: u8 = 2,
};

/// picker layout
pub const Layout = union(enum) {
    /// sets the max height for the picker, including the prompt
    /// asserts that `sized` >= 2
    sized: u16,
    /// uses the full screen height, creating an alt screen
    fullscreen,
};

/// input source for the picker
pub const Input = union(enum) {
    slice: []const []const u8,
    queue: *Io.Queue([]const u8),
};

const Source = union(enum) {
    slice: []const []const u8,
    queue: struct {
        queue: *Io.Queue([]const u8),
        list: std.ArrayList([]const u8) = .empty,
    },

    fn init(input: Input) Source {
        return switch (input) {
            .slice => |s| .{ .slice = s },
            .queue => |q| .{ .queue = .{ .queue = q } },
        };
    }

    fn deinit(self: *Source, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .slice => {},
            .queue => |*q| q.list.deinit(gpa),
        }
    }

    fn items(self: *const Source) []const []const u8 {
        return switch (self.*) {
            .slice => |s| s,
            .queue => |q| q.list.items,
        };
    }

    // should only be called if Source is of type `queue`
    fn addItem(self: *Source, gpa: std.mem.Allocator, item: []const u8) !void {
        try self.queue.list.append(gpa, item);
    }
};

const Event = union(enum) {
    key_press: Key,
    winsize: vaxis.Winsize,
    new_item: []const u8,
};

const State = struct {
    query: TextInput,
    filtered: std.ArrayList(Haystack) = .empty,
    height: u16,
    offset: usize,
    selection: usize,
    opts: Opts,

    fn init(gpa: std.mem.Allocator, opts: Opts) State {
        return .{
            .query = .init(gpa),
            .filtered = .empty,

            .height = 0, // populated on the first resize event
            .offset = 0,
            .selection = 0,

            .opts = opts,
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

    fn rankOpts(self: State) zf.RankOptions {
        return .{
            .case_sensitive = self.opts.case_sensitive,
            .plain = !self.opts.filepath,
        };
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

/// run an interactive fuzzy picker
/// `null` is returned when the picker is closed or no selection is made
/// the returned entry borrows from the input
/// requires `io` to have concurrent capabilities
pub fn run(io: Io, gpa: std.mem.Allocator, input: Input, opts: Opts) !?[]const u8 {
    var tty_buf: [1024]u8 = undefined;
    var tty: vaxis.Tty = try .init(io, &tty_buf);
    defer tty.deinit();

    // we don't need any special capabilities, so we can use an empty env map
    var empty_env: std.process.Environ.Map = .init(gpa);
    defer empty_env.deinit();

    var vx = try vaxis.init(io, gpa, &empty_env, .{});
    defer vx.deinit(gpa, tty.writer());

    switch (opts.layout) {
        .fullscreen => try vx.enterAltScreen(tty.writer()),
        .sized => |s| assert(s >= 2),
    }

    var loop: vaxis.Loop(Event) = .init(io, &tty, &vx);
    try loop.start();
    defer loop.stop();

    try loop.installResizeHandler();
    defer loop.uninstallResizeHandler();

    var source: Source = .init(input);
    defer source.deinit(gpa);

    var fut = switch (source) {
        .slice => null,
        .queue => |q| try io.concurrent(pipe, .{ io, q.queue, &loop.queue }),
    };
    defer if (fut) |*f| f.cancel(io) catch {};

    var query_buf: std.ArrayList(u8) = .empty;
    defer query_buf.deinit(gpa);

    var needle_buf: std.ArrayList([]const u8) = .empty;
    defer needle_buf.deinit(gpa);

    var state: State = .init(gpa, opts);
    defer state.deinit(gpa);

    if (opts.query.len > 0)
        try state.query.insertSliceAtCursor(opts.query);

    try rankAndSortHaystacks(gpa, &state, source.items(), &needle_buf, &query_buf);

    while (true) {
        const event = try loop.nextEvent();
        switch (event) {
            .winsize => |ws| {
                var size = ws;
                if (opts.layout == .sized)
                    size.rows = @min(opts.layout.sized, ws.rows);

                try vx.resize(gpa, tty.writer(), size);

                state.height = size.rows;
                state.normalizeOffset();
            },
            .key_press => |kp| {
                const query_init_len = state.query.buf.realLength();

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
                    return state.filtered.items[state.selection].str;
                } else {
                    try state.query.update(.{ .key_press = kp });
                }

                const query_updated = query_init_len != state.query.buf.realLength();
                if (query_updated) {
                    state.offset = 0;
                    state.selection = 0;
                    try rankAndSortHaystacks(gpa, &state, source.items(), &needle_buf, &query_buf);
                } else {
                    // selection might have moved
                    state.normalizeOffset();
                }
            },
            .new_item => |i| {
                try source.addItem(gpa, i);
                if (state.query.buf.realLength() == 0) {
                    try state.filtered.append(gpa, .{ .str = i, .rank = 0 });
                } else {
                    try rankAndSortHaystacks(gpa, &state, source.items(), &needle_buf, &query_buf);
                }
            },
        }

        try draw(&vx, &tty, &state, needle_buf.items);
    }
}

fn draw(vx: *vaxis.Vaxis, tty: *vaxis.Tty, state: *State, needles: []const []const u8) !void {
    const win = vx.window();
    win.clear();

    const display = win.child(.{ .height = state.height });

    const prompt = display.printSegment(.{ .text = state.opts.prompt }, .{});
    state.query.draw(win.child(.{ .x_off = prompt.col, .height = 1 }));

    const items_to_display = state.itemsToDisplay();

    const items = display.child(.{
        .height = items_to_display,
        .y_off = 1,
    });

    for (state.filtered.items[state.offset..][0..items_to_display], 0..) |haystack, row| {
        var matches_buf: [2048]usize = undefined;
        const matches = zf.highlight(haystack.str, needles, &matches_buf, state.rankOpts());

        const is_selection = row + state.offset == state.selection;

        var col: u16 = 0;
        var iter: HighlightIter = .init(haystack.str, matches);
        while (iter.next()) |slice| {
            const fg: vaxis.Color = if (slice.highlight) .{ .index = state.opts.highlight_color } else .default;
            const res = items.printSegment(.{
                .text = slice.str,
                .style = .{ .reverse = is_selection, .fg = fg },
            }, .{
                .row_offset = @intCast(row),
                .col_offset = col,
                .wrap = .none,
            });
            col = res.col;

            if (res.overflow) break;
        }
    }

    try vx.render(tty.writer());
}

const HighlightIter = struct {
    haystack: []const u8,
    matches: []const usize,
    highlight: bool,
    idx: usize = 0,

    const Slice = struct {
        str: []const u8,
        highlight: bool,
    };

    fn init(haystack: []const u8, matches: []const usize) HighlightIter {
        const highlight = matches.len > 0 and matches[0] == 0;
        return .{
            .haystack = haystack,
            .matches = matches,
            .highlight = highlight,
        };
    }

    fn next(self: *HighlightIter) ?Slice {
        if (self.idx >= self.haystack.len) return null;

        if (self.matches.len == 0) {
            const rest = self.haystack[self.idx..];
            self.idx = self.haystack.len;
            return .{ .str = rest, .highlight = false };
        }

        var idx = self.idx;
        while (idx < self.haystack.len) : (idx += 1) {
            const hl = self.matches.len > 0 and self.matches[0] == idx;
            if (hl != self.highlight) break;
            if (hl) self.matches = self.matches[1..];
        }

        const slice: Slice = .{
            .str = self.haystack[self.idx..idx],
            .highlight = self.highlight,
        };

        self.idx = idx;
        self.highlight = !self.highlight;

        return slice;
    }
};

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
        try state.filtered.ensureTotalCapacity(gpa, items.len);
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
        const rank = zf.rank(haystack, needle_buf.items, state.rankOpts());
        if (rank) |r| try state.filtered.append(gpa, .{ .str = haystack, .rank = r });
    }
    std.sort.block(Haystack, state.filtered.items, {}, Haystack.sort);
}

fn pipe(io: Io, in: *Io.Queue([]const u8), out: *vaxis.Queue(Event, 512)) !void {
    while (true) {
        const item = try in.getOne(io);
        try out.push(.{ .new_item = item });
    }
}

test "State.normalizeOffset" {
    const gpa = std.testing.allocator;

    var state: State = .init(gpa, .{});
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
