const std = @import("std");
pub const Options = @import("pane_options.zig");

/// Create a split in a running GTK Ghostty instance and print its ID.
///
/// Usage: ghostty +split [--direction=right|left|up|down] [--id=<nonzero u64>]
///   [--focus=true|false] [--surface-id=<parent id>] [--class=<application id>]
///   [--working-directory=<path>] [-e <command> [args...]]
///
/// Focus defaults to false. The parent defaults to GHOSTTY_SURFACE_ID, then
/// the focused surface. --surface-id=0 explicitly uses the focused surface.
/// The working directory defaults to the caller's current directory. Relative
/// paths and ~/ are resolved by the caller. --command, --title and
/// --shell-integration overrides are also supported. All arguments after -e
/// belong to the child command. --id assigns the NEW pane's ID; duplicates
/// are rejected. Without --id the server generates a unique nonzero u64.
///
/// IDs last for the lifetime of a pane and are exposed as GHOSTTY_SURFACE_ID
/// inside its process. Success prints the decimal ID followed by a newline.
/// Success means the pane was added; terminal/process startup is asynchronous.
/// Requires a running patched GTK instance on the same D-Bus session.
pub fn run(alloc: std.mem.Allocator) !u8 {
    return @import("pane.zig").run(alloc, .split);
}
