//! Request/reply pane IPC. All server operations run on the GTK main thread.
const std = @import("std");
const gio = @import("gio");
const glib = @import("glib");
const gtk = @import("gtk");
const gobject = @import("gobject");
const global = @import("../../../global.zig");
const Application = @import("../class/application.zig").Application;
const Window = @import("../class/window.zig").Window;
const Tab = @import("../class/tab.zig").Tab;
const Surface = @import("../class/surface.zig").Surface;
const Overrides = @import("../class/Overrides.zig");
const DBus = @import("DBus.zig");
const Options = @import("../../../cli/pane_options.zig");

pub const interface = "com.mitchellh.ghostty.Panes1";
const xml =
    \\<node><interface name="com.mitchellh.ghostty.Panes1">
    \\<method name="Split">
    \\<arg name="target" type="t" direction="in"/>
    \\<arg name="id" type="t" direction="in"/>
    \\<arg name="direction" type="s" direction="in"/>
    \\<arg name="focus" type="b" direction="in"/>
    \\<arg name="arguments" type="as" direction="in"/>
    \\<arg name="id" type="t" direction="out"/>
    \\</method>
    \\<method name="Focus"><arg name="id" type="t" direction="in"/></method>
    \\<method name="List"><arg name="ids" type="at" direction="out"/></method>
    \\<method name="ListDetailed">
    \\<arg name="executable" type="b" direction="in"/>
    \\<arg name="panes" type="a(uutbs)" direction="out"/>
    \\</method>
    \\</interface></node>
;

const vtable: gio.DBusInterfaceVTable = .{
    .f_method_call = methodCall,
    .f_get_property = null,
    .f_set_property = null,
    .f_padding = undefined,
};

pub fn register(app: *Application) c_uint {
    const connection = app.as(gio.Application).getDbusConnection() orelse return 0;
    const path = app.as(gio.Application).getDbusObjectPath() orelse return 0;
    var err: ?*glib.Error = null;
    defer if (err) |e| e.free();
    const info = gio.DBusNodeInfo.newForXml(xml, &err) orelse return 0;
    defer info.unref();
    const id = connection.registerObject(path, info.lookupInterface(interface).?, &vtable, app, registrationReleased, &err);
    if (err) |e| std.log.warn("pane IPC registration failed: {s}", .{e.f_message orelse "unknown"});
    return id;
}

// The application owns the registration and unregisters it during dispose.
fn registrationReleased(_: ?*anyopaque) callconv(.c) void {}

/// Traverse trees, including panes whose terminal has not been realized yet.
const Iterator = struct {
    windows: ?*glib.List,
    tab_index: c_int = 0,
    leaves: ?Surface.Tree.Iterator = null,
    window: ?*Window = null,
    tab: ?*Tab = null,

    const Entry = struct {
        surface: *Surface,
        handle: Surface.Tree.Node.Handle,
        window: *Window,
        tab: *Tab,

        fn focus(self: Entry) void {
            const tabs = self.window.getTabView();
            tabs.setSelectedPage(tabs.getPage(self.tab.as(gtk.Widget)));
            self.tab.getSplitTree().focusSurface(self.surface);
            self.window.as(gtk.Window).present();
        }
    };

    fn init() Iterator {
        return .{ .windows = Application.default().as(gtk.Application).getWindows() };
    }

    fn next(self: *Iterator) ?Entry {
        while (true) {
            if (self.leaves) |*leaves| {
                if (leaves.next()) |entry| return .{
                    .surface = entry.view,
                    .handle = entry.handle,
                    .window = self.window.?,
                    .tab = self.tab.?,
                };
                self.leaves = null;
            }
            const link = self.windows orelse return null;
            const object: *gobject.Object = @ptrCast(@alignCast(link.f_data orelse return null));
            if (gobject.ext.cast(Window, object)) |window| {
                const tabs = window.getTabView();
                if (self.tab_index < tabs.getNPages()) {
                    const page = tabs.getNthPage(self.tab_index);
                    self.tab_index += 1;
                    const tab = gobject.ext.cast(Tab, page.getChild()) orelse continue;
                    const tree = tab.getSurfaceTree() orelse continue;
                    self.window = window;
                    self.tab = tab;
                    self.leaves = tree.iterator();
                    continue;
                }
            }
            self.windows = link.f_next;
            self.tab_index = 0;
        }
    }
};

fn find(id: u64) ?Iterator.Entry {
    var it = Iterator.init();
    while (it.next()) |entry| if (entry.surface.paneId() == id) return entry;
    return null;
}

pub fn newId() u64 {
    const source: std.Random.IoSource = .{ .io = global.io() };
    const random = source.interface();
    while (true) {
        const id = random.int(u64);
        if (id != 0 and find(id) == null) return id;
    }
}

fn methodCall(
    _: *gio.DBusConnection,
    _: ?[*:0]const u8,
    _: [*:0]const u8,
    _: ?[*:0]const u8,
    method: [*:0]const u8,
    parameters: *glib.Variant,
    invocation: *gio.DBusMethodInvocation,
    data: ?*anyopaque,
) callconv(.c) void {
    const app: *Application = @ptrCast(@alignCast(data.?));
    const result = dispatch(app, std.mem.span(method), parameters) catch |err| {
        invocation.returnDbusError(interface ++ ".Error", @errorName(err));
        return;
    };
    invocation.returnValue(result);
}

/// Resolve the foreground process group leader, which can change while
/// the shell is running. An unavailable path must not hide a pane.
fn executablePath(surface: *Surface, buf: *[std.Io.Dir.max_path_bytes]u8) [:0]const u8 {
    const core = surface.core() orelse return "";
    const pid = core.getProcessInfo(.foreground_pid) orelse return "";
    if (pid == 0) return "";
    const len = switch (@import("builtin").os.tag) {
        .linux => blk: {
            var name: [64]u8 = undefined;
            const link = std.fmt.bufPrint(&name, "/proc/{d}/exe", .{pid}) catch return "";
            break :blk std.Io.Dir.readLinkAbsolute(global.io(), link, buf) catch return "";
        },
        .freebsd => blk: {
            const posix = std.posix;
            var mib = [4]c_int{ posix.CTL.KERN, posix.KERN.PROC, posix.KERN.PROC_PATHNAME, @intCast(pid) };
            var size: usize = buf.len;
            if (posix.system.sysctl(&mib, mib.len, buf, &size, null, 0) != 0 or size == 0) return "";
            break :blk size - 1;
        },
        else => return "",
    };
    if (len >= buf.len or !std.unicode.utf8ValidateSlice(buf[0..len])) return "";
    buf[len] = 0;
    return buf[0..len :0];
}

fn dispatch(app: *Application, method: []const u8, parameters: *glib.Variant) !*glib.Variant {
    if (std.mem.eql(u8, method, "ListDetailed")) {
        var executable: c_int = 0;
        parameters.get("(b)", &executable);
        const ty = glib.VariantType.new("a(uutbs)");
        defer ty.free();
        const panes = glib.VariantBuilder.new(ty);
        defer panes.unref();
        var it = Iterator.init();
        while (it.next()) |entry| {
            var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const path: [:0]const u8 = if (executable != 0) executablePath(entry.surface, &buf) else "";
            // next() has advanced the page index to the one-based tab number.
            panes.addValue(glib.Variant.new("(uutbs)", entry.window.as(gtk.ApplicationWindow).getId(), @as(u32, @intCast(it.tab_index)), entry.surface.paneId(), @as(c_int, @intFromBool(entry.surface.isInitialPane())), path.ptr));
        }
        return glib.Variant.new("(@a(uutbs))", panes.end());
    }
    if (std.mem.eql(u8, method, "List")) {
        const ty = glib.VariantType.new("at");
        defer ty.free();
        const ids = glib.VariantBuilder.new(ty);
        defer ids.unref();
        var it = Iterator.init();
        while (it.next()) |entry| ids.addValue(glib.Variant.newUint64(entry.surface.paneId()));
        return glib.Variant.new("(@at)", ids.end());
    }
    if (std.mem.eql(u8, method, "Focus")) {
        var id: u64 = 0;
        parameters.get("(t)", &id);
        const entry = find(id) orelse return error.PaneNotFound;
        entry.focus();
        return glib.Variant.new("()");
    }
    if (!std.mem.eql(u8, method, "Split")) return error.UnknownMethod;

    var target: u64 = 0;
    var id: u64 = 0;
    var direction_ptr: [*:0]const u8 = undefined;
    var focus: c_int = 0;
    var arguments: *glib.VariantIter = undefined;
    parameters.get("(tt&sbas)", &target, &id, &direction_ptr, &focus, &arguments);
    defer arguments.free();
    const direction = std.meta.stringToEnum(Surface.Tree.Split.Direction, std.mem.span(direction_ptr)) orelse
        return error.InvalidDirection;
    if (id != 0 and find(id) != null) return error.PaneIdAlreadyExists;
    if (target == 0) {
        const focused = app.core().focusedSurface() orelse return error.NoFocusedPane;
        target = focused.id;
    }
    const parent = find(target) orelse return error.PaneNotFound;
    var arena: std.heap.ArenaAllocator = .init(app.allocator());
    defer arena.deinit();
    var overrides = try Overrides.parse(arena.allocator(), arguments);
    overrides.pane_id = if (id == 0) newId() else id;
    const created = try parent.tab.getSplitTree().newSplitWithOptions(
        direction,
        parent.surface,
        overrides,
        focus != 0,
        parent.handle,
    );
    if (focus != 0) {
        var entry = parent;
        entry.surface = created;
        entry.focus();
    }
    return glib.Variant.new("(t)", created.paneId());
}

/// CLI side: synchronous replies report server errors and return created IDs.
pub fn run(alloc: std.mem.Allocator, mode: Options.Mode, opts: Options, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !u8 {
    var dbus = try DBus.init(alloc, if (opts.class) |c| .{ .class = c } else .detect, "");
    defer dbus.deinit(alloc);
    const detailed = opts.tree or opts.json or opts.executable;
    const method: [:0]const u8 = switch (mode) {
        .split => "Split",
        .focus => "Focus",
        .list => if (detailed) "ListDetailed" else "List",
    };
    const parameters = switch (mode) {
        .split => split: {
            const ty = glib.VariantType.new("as");
            defer ty.free();
            const arguments = glib.VariantBuilder.new(ty);
            defer arguments.unref();
            for (opts._arguments.items) |arg| arguments.addValue(glib.Variant.newString(arg));
            break :split glib.Variant.new("(ttsb@as)", opts.@"surface-id" orelse 0, opts.id orelse 0, @as([*:0]const u8, @tagName(opts.direction)), @as(c_int, @intFromBool(opts.focus)), arguments.end());
        },
        .focus => glib.Variant.new("(t)", opts.id.?),
        .list => if (detailed) glib.Variant.new("(b)", @as(c_int, @intFromBool(opts.executable))) else glib.Variant.new("()"),
    };
    var err: ?*glib.Error = null;
    defer if (err) |e| e.free();
    const reply_type = glib.VariantType.new(switch (mode) {
        .split => "(t)",
        .focus => "()",
        .list => if (detailed) "(a(uutbs))" else "(at)",
    });
    defer reply_type.free();
    const reply = dbus.dbus.callSync(dbus.bus_name, dbus.object_path, interface, method, parameters, reply_type, .{ .no_auto_start = true }, 10000, null, &err) orelse {
        try stderr.print("Pane IPC failed: {s}\n", .{if (err) |e| e.f_message orelse "unknown error" else "no reply"});
        return 1;
    };
    defer reply.unref();
    switch (mode) {
        .split => {
            var id: u64 = 0;
            reply.get("(t)", &id);
            try stdout.print("{d}\n", .{id});
        },
        .focus => {},
        .list => {
            const ids = reply.getChildValue(0);
            defer ids.unref();
            var it: glib.VariantIter = undefined;
            _ = it.init(ids);
            if (detailed) {
                var listing: @import("../../../cli/pane_listing.zig") = .{ .out = stdout, .json = opts.json, .executable = opts.executable };
                while (it.nextValue()) |row| {
                    defer row.unref();
                    var window: u32 = undefined;
                    var tab: u32 = undefined;
                    var id: u64 = undefined;
                    var initial: c_int = undefined;
                    var path: [*:0]const u8 = undefined;
                    row.get("(uutb&s)", &window, &tab, &id, &initial, &path);
                    try listing.add(window, tab, id, initial != 0, std.mem.span(path));
                }
                try listing.finish();
                return 0;
            }
            while (it.nextValue()) |id| {
                defer id.unref();
                try stdout.print("{d}\n", .{id.getUint64()});
            }
        },
    }
    return 0;
}
