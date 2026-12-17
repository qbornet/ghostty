const std = @import("std");
pub const Options = struct {
    id: ?u64 = null,
    class: ?[:0]const u8 = null,
};

/// Focus a pane by ID, selecting its tab and presenting its window.
///
/// Usage: ghostty +focus-pane --id=<nonzero u64> [--class=<application id>]
///
/// Accepts decimal or 0x-prefixed IDs. Unknown IDs return a nonzero exit
/// status. Requires a running patched GTK instance on the same D-Bus session.
pub fn run(alloc: std.mem.Allocator) !u8 {
    return @import("pane.zig").run(alloc, .focus);
}
