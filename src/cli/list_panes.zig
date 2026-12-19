const std = @import("std");
pub const Options = struct {
    class: ?[:0]const u8 = null,
    tree: bool = false,
    json: bool = false,
    executable: bool = false,
};

/// List panes in a running GTK Ghostty instance, one decimal ID per line by default.
///
/// Usage: ghostty +list-panes [--class=<application id>] [--tree | --json] [--executable]
///
/// --tree groups panes by window and tab and marks the initial pane with *.
/// --json returns the same information as an array with decimal string IDs.
/// --executable adds the foreground executable path and implies --tree
/// unless --json is specified.
///
/// Includes panes in every window and tab, including panes awaiting terminal
/// initialization. Closed panes are omitted. Order is unspecified. Requires
/// a running patched GTK instance on the same D-Bus session.
pub fn run(alloc: std.mem.Allocator) !u8 {
    return @import("pane.zig").run(alloc, .list);
}
