const std = @import("std");
const global = @import("../global.zig");
const build_config = @import("../build_config.zig");
const homedir = @import("../os/homedir.zig");
const Options = @import("pane_options.zig");

pub fn run(alloc_gpa: std.mem.Allocator, mode: Options.Mode) !u8 {
    var arena: std.heap.ArenaAllocator = .init(alloc_gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    // Use the raw iterator: +arguments after -e belong to the child command.
    var iter = try global.args().iterateAllocator(alloc);
    defer iter.deinit();
    _ = iter.next(); // executable
    var out_buffer: [1024]u8 = undefined;
    var err_buffer: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(global.io(), &out_buffer);
    var err = std.Io.File.stderr().writer(global.io(), &err_buffer);
    defer err.interface.flush() catch {};
    var opts = Options.parse(alloc, mode, &iter) catch |e| switch (e) {
        error.ActionHelpRequested => return e,
        else => {
            try err.interface.print("Invalid pane arguments: {s}\n", .{@errorName(e)});
            return 1;
        },
    };
    if (build_config.app_runtime != .gtk) {
        try err.interface.writeAll("Pane IPC is only supported by the GTK runtime.\n");
        return 1;
    }
    if (mode == .split) {
        var env = try global.environMap();
        defer env.deinit();
        if (opts.@"surface-id" == null) {
            if (env.get("GHOSTTY_SURFACE_ID")) |value| {
                opts.@"surface-id" = std.fmt.parseUnsigned(u64, value, 0) catch null;
            }
        }
        const path = opts._working_directory orelse ".";
        var home_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const expanded = try homedir.expandHome(global.io(), &env, path, &home_buf);
        var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const cwd: std.Io.Dir = .cwd();
        const resolved = path_buf[0 .. cwd.realPathFile(global.io(), expanded, &path_buf) catch |e| {
            try err.interface.print("Invalid working directory: {s}\n", .{@errorName(e)});
            return 1;
        }];
        try opts._arguments.insert(alloc, 0, try alloc.printSentinel("--working-directory={s}", .{resolved}, 0));
    }
    const code = @import("../apprt/gtk/ipc/panes.zig").run(alloc, mode, opts, &out.interface, &err.interface) catch |e| {
        try err.interface.print("Pane IPC failed: {s}\n", .{@errorName(e)});
        return 1;
    };
    try out.interface.flush();
    return code;
}
