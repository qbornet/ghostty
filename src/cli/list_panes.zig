const std = @import("std");
pub const Options = struct {
    class: ?[:0]const u8 = null,
};

/// List all pane IDs in a running GTK Ghostty instance, one decimal ID per line.
///
/// Usage: ghostty +list-panes [--class=<application id>]
///
/// Includes panes in every window and tab, including panes awaiting terminal
/// initialization. Closed panes are omitted. Order is unspecified. Requires
/// a running patched GTK instance on the same D-Bus session.
pub fn run(alloc: std.mem.Allocator) !u8 {
    return @import("pane.zig").run(alloc, .list);
}
