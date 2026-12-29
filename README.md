# pluck

zig package for running a simple fuzzy picker

## usage

first add the dependency to your `build.zig.zon`:

```sh
zig fetch --save git+https://github.com/estevesnp/pluck.git
```

then add it to `build.zig`:

```zig
const pluck = b.dependency("pluck", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("pluck", pluck.module("pluck"));
```

finally, import and use it:

```zig
const pluck = @import("pluck");

const selection = try pluck.run(io, gpa, .{ .slice = &.{ "foo", "bar", "baz" } }, .{});
std.debug.print("got selection: {?s}\n", .{selection});
```

## dependencies

- [zig](https://ziglang.org/) 0.17.1
- [libvaxis](https://github.com/rockorager/libvaxis) for the tui
- [zf](https://github.com/natecraddock/zf) for fuzzy matching, ranking and highlighting

much of the matching and highlighting logic is adapted from zf's cli
