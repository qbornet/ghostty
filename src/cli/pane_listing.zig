//! Streaming output for the GTK ListDetailed reply.
const std = @import("std");
const Listing = @This();

out: *std.Io.Writer,
json: bool,
executable: bool,
window: ?u32 = null,
tab: ?u32 = null,

pub fn add(self: *Listing, window: u32, tab: u32, id: u64, initial: bool, path: []const u8) !void {
    const out = self.out;
    if (self.json) {
        try out.writeByte(if (self.window == null) '[' else ',');
        try out.print("{{\"window\":{d},\"tab\":{d},\"id\":\"{d}\",\"initial\":{}", .{ window, tab, id, initial });
        if (self.executable) {
            try out.writeAll(",\"executable\":");
            try std.json.Stringify.value(if (path.len == 0) null else path, .{}, out);
        }
        try out.writeByte('}');
    } else {
        if (self.window != window) try out.print("Window {d}\n", .{window});
        if (self.window != window or self.tab != tab) try out.print("  Tab {d}\n", .{tab});
        try out.print("    ├─ Pane {d}{s}", .{ id, if (initial) " *" else "" });
        if (self.executable) {
            try out.writeAll("  ");
            if (path.len == 0) {
                try out.writeAll("?");
            } else {
                for (path) |byte| try out.writeByte(if (std.ascii.isControl(byte)) '?' else byte);
            }
        }
        try out.writeByte('\n');
    }
    self.window = window;
    self.tab = tab;
}

pub fn finish(self: *Listing) !void {
    if (self.json) try self.out.writeAll(if (self.window == null) "[]\n" else "]\n");
}

test "pane IPC tree repeats tab numbers across windows" {
    var buf: [512]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var listing: Listing = .{ .out = &out, .json = false, .executable = true };
    try listing.add(1, 1, 7, false, "/bin/nvim");
    try listing.add(1, 1, 9, true, "/bin/zsh");
    try listing.add(1, 2, 8, true, "");
    try listing.add(2, 1, 6, true, "/tmp/a\nb");
    try listing.finish();
    try std.testing.expectEqualStrings(
        \\Window 1
        \\  Tab 1
        \\    ├─ Pane 7  /bin/nvim
        \\    ├─ Pane 9 *  /bin/zsh
        \\  Tab 2
        \\    ├─ Pane 8 *  ?
        \\Window 2
        \\  Tab 1
        \\    ├─ Pane 6 *  /tmp/a?b
        \\
    , out.buffered());
}

test "pane IPC JSON preserves IDs and escapes paths" {
    var buf: [512]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var listing: Listing = .{ .out = &out, .json = true, .executable = true };
    try listing.finish();
    try std.testing.expectEqualStrings("[]\n", out.buffered());
    out.end = 0;
    try listing.add(1, 1, std.math.maxInt(u64), true, "/a\"b");
    try listing.add(1, 1, 2, false, "");
    try listing.finish();
    try std.testing.expectEqualStrings(
        \\[{"window":1,"tab":1,"id":"18446744073709551615","initial":true,"executable":"/a\"b"},{"window":1,"tab":1,"id":"2","initial":false,"executable":null}]
        \\
    , out.buffered());
}
