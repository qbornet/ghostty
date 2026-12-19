//! Shared, platform-independent parsing for the pane IPC commands.
const std = @import("std");
const Options = @This();

pub const Mode = enum { split, focus, list };
pub const Direction = enum { right, left, up, down };
class: ?[:0]const u8 = null,
id: ?u64 = null,
@"surface-id": ?u64 = null,
direction: Direction = .right,
focus: bool = false,
tree: bool = false,
json: bool = false,
executable: bool = false,
_arguments: std.ArrayList([:0]const u8) = .empty,
_working_directory: ?[:0]const u8 = null,

/// The allocator is an arena owned by the caller. Arguments following -e are
/// passed through byte-for-byte, including options and +commands.
pub fn parse(alloc: std.mem.Allocator, mode: Mode, iter: anytype) !Options {
    var result: Options = .{};
    while (iter.next()) |arg| {
        // Action discovery has already rejected extra actions. Remove only
        // this command's action marker; -e below switches to raw passthrough.
        const action = switch (mode) {
            .split => "+split",
            .focus => "+focus-pane",
            .list => "+list-panes",
        };
        if (std.mem.eql(u8, arg, action)) continue;
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return error.ActionHelpRequested;
        if (std.mem.eql(u8, arg, "-e")) {
            if (mode != .split) return error.InvalidOption;
            const command = iter.next() orelse return error.MissingCommand;
            if (command.len == 0) return error.MissingCommand;
            try result._arguments.append(alloc, "-e");
            try result._arguments.append(alloc, try alloc.dupeSentinel(u8, command, 0));
            while (iter.next()) |value| try result._arguments.append(alloc, try alloc.dupeSentinel(u8, value, 0));
            break;
        }
        if (std.mem.cutPrefix(u8, arg, "--class=")) |value| {
            if (value.len == 0) return error.InvalidClass;
            result.class = try alloc.dupeSentinel(u8, value, 0);
        } else if (std.mem.cutPrefix(u8, arg, "--id=")) |value| {
            if (mode == .list) return error.InvalidOption;
            result.id = try parseId(value);
        } else if (mode == .list) {
            if (std.mem.eql(u8, arg, "--tree")) {
                result.tree = true;
            } else if (std.mem.eql(u8, arg, "--json")) {
                result.json = true;
            } else if (std.mem.eql(u8, arg, "--executable")) {
                result.executable = true;
            } else return error.InvalidOption;
            if (result.tree and result.json) return error.InvalidOption;
        } else if (mode == .split) {
            if (std.mem.cutPrefix(u8, arg, "--surface-id=")) |value| {
                result.@"surface-id" = try std.fmt.parseUnsigned(u64, value, 0);
            } else if (std.mem.cutPrefix(u8, arg, "--direction=")) |value| {
                result.direction = std.meta.stringToEnum(Direction, value) orelse return error.InvalidDirection;
            } else if (std.mem.cutPrefix(u8, arg, "--focus=")) |value| {
                result.focus = if (std.mem.eql(u8, value, "true")) true else if (std.mem.eql(u8, value, "false")) false else return error.InvalidFocus;
            } else if (std.mem.cutPrefix(u8, arg, "--working-directory=")) |value| {
                if (value.len == 0) return error.InvalidWorkingDirectory;
                result._working_directory = try alloc.dupeSentinel(u8, value, 0);
            } else if (std.mem.startsWith(u8, arg, "--command=") or std.mem.startsWith(u8, arg, "--title=") or std.mem.startsWith(u8, arg, "--shell-integration=")) {
                try result._arguments.append(alloc, try alloc.dupeSentinel(u8, arg, 0));
            } else return error.InvalidOption;
        } else return error.InvalidOption;
    }
    if (mode == .focus and result.id == null) return error.MissingId;
    return result;
}

fn parseId(value: []const u8) !u64 {
    const id = try std.fmt.parseUnsigned(u64, value, 0);
    if (id == 0) return error.InvalidId;
    return id;
}

fn parseTest(alloc: std.mem.Allocator, mode: Mode, argv: []const []const u8) !Options {
    var iter: struct {
        argv: []const []const u8,
        i: usize = 0,
        fn next(self: *@This()) ?[]const u8 {
            if (self.i == self.argv.len) return null;
            defer self.i += 1;
            return self.argv[self.i];
        }
    } = .{ .argv = argv };
    return parse(alloc, mode, &iter);
}

test "pane IPC defaults and command argument boundaries" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const opts = try parseTest(arena.allocator(), .split, &.{ "--id=123", "--direction=left", "--working-directory=/a path", "-e", "nvim", "+split", "--id=456", "--help", "a b" });
    try std.testing.expectEqual(@as(?u64, 123), opts.id);
    try std.testing.expectEqual(Direction.left, opts.direction);
    try std.testing.expect(!opts.focus);
    try std.testing.expectEqualStrings("/a path", opts._working_directory.?);
    try std.testing.expectEqual(@as(usize, 6), opts._arguments.items.len);
    try std.testing.expectEqualStrings("+split", opts._arguments.items[2]);
    try std.testing.expectEqualStrings("--id=456", opts._arguments.items[3]);
    try std.testing.expectEqualStrings("--help", opts._arguments.items[4]);
    try std.testing.expectEqualStrings("a b", opts._arguments.items[5]);
    const defaults = try parseTest(arena.allocator(), .split, &.{});
    try std.testing.expectEqual(Direction.right, defaults.direction);
    try std.testing.expectEqual(@as(?u64, null), defaults.id);
}

test "pane IPC detailed listing" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const opts = try parseTest(alloc, .list, &.{ "+list-panes", "--tree", "--executable" });
    try std.testing.expect(opts.tree and opts.executable and !opts.json);
    try std.testing.expect((try parseTest(alloc, .list, &.{"--json"})).json);
    try std.testing.expectError(error.InvalidOption, parseTest(alloc, .list, &.{ "--json", "--tree" }));
    try std.testing.expectError(error.InvalidOption, parseTest(alloc, .split, &.{"--executable"}));
}

test "pane IPC target and explicit focus" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const opts = try parseTest(arena.allocator(), .split, &.{ "--surface-id=0x10", "--focus=true" });
    try std.testing.expectEqual(@as(?u64, 16), opts.@"surface-id");
    try std.testing.expect(opts.focus);
    const focus = try parseTest(arena.allocator(), .focus, &.{"--id=18446744073709551615"});
    try std.testing.expectEqual(@as(?u64, std.math.maxInt(u64)), focus.id);
}

test "pane IPC rejects malformed and inapplicable options" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try std.testing.expectError(error.InvalidId, parseTest(alloc, .split, &.{"--id=0"}));
    try std.testing.expectError(error.Overflow, parseTest(alloc, .split, &.{"--id=18446744073709551616"}));
    try std.testing.expectError(error.InvalidDirection, parseTest(alloc, .split, &.{"--direction=diagonal"}));
    try std.testing.expectError(error.InvalidFocus, parseTest(alloc, .split, &.{"--focus=yes"}));
    try std.testing.expectError(error.MissingCommand, parseTest(alloc, .split, &.{"-e"}));
    try std.testing.expectError(error.MissingId, parseTest(alloc, .focus, &.{}));
    try std.testing.expectError(error.InvalidOption, parseTest(alloc, .focus, &.{ "--id=1", "--focus=true" }));
    try std.testing.expectError(error.InvalidOption, parseTest(alloc, .list, &.{"--id=1"}));
    try std.testing.expectError(error.InvalidOption, parseTest(alloc, .split, &.{"--typo=value"}));
    try std.testing.expectError(error.ActionHelpRequested, parseTest(alloc, .split, &.{"--help"}));
}
