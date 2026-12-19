# Pane IPC (GTK)

These commands control a **running instance built with this patch**, over the
user's D-Bus session. They are supported by the GTK runtime (Linux/FreeBSD).
They do not start a new Ghostty instance when no matching instance is running.
The server must use `gtk-single-instance=true` to own its D-Bus application name.
For example, launch `ghostty --gtk-single-instance=true`. The ordinary GUI
launch typically enables this automatically. Launching the application itself
with `ghostty -e ...` disables single-instance mode in upstream Ghostty; use
`--command=...` for that initial launch instead. This restriction does not apply
to `ghostty +split -e ...`.

```sh
# Create a pane without moving focus; stdout contains its decimal ID.
pane_id=$(ghostty +split --direction=right --working-directory="$PWD" -e nvim)

# Focus that pane, selecting its tab and presenting its window.
ghostty +focus-pane --id="$pane_id"

# Choose the NEW pane's ID and focus it immediately.
ghostty +split --direction=down --id=123 --focus=true \
  --working-directory="$PWD" -e nvim

# List all current pane IDs across all windows and tabs, one per line.
ghostty +list-panes

# Group panes by window and tab. Mark the initial pane with an asterisk.
ghostty +list-panes --tree
ghostty +list-panes --tree --executable

# Select an editor in tab 2 of window 1 by its exact decimal ID.
ghostty +list-panes --json --executable |
  jq -r '.[] | select(.window == 1 and .tab == 2 and .executable == "/usr/bin/nvim") | .id'

# Split a specific pane, even when it is not the active pane.
ghostty +split --surface-id=123 --direction=left -e sh
```

`--direction` accepts `right` (default), `left`, `up`, and `down`.
`--focus` accepts `true` or `false` and defaults to `false`.
`--id` assigns the newly created pane's ID. IDs are nonzero unsigned 64-bit
integers; decimal and `0x` hexadecimal input are accepted. Duplicate live IDs
are rejected, including when concurrent clients request the same ID.
Without `--id`, Ghostty generates a unique ID.

`--surface-id` selects the parent pane. If omitted, the CLI uses
`GHOSTTY_SURFACE_ID` from its environment, or the last focused surface if the
variable is absent. `--surface-id=0` explicitly selects the last focused
surface. An explicit unknown parent ID is an error, never a fallback to an
unrelated pane.

The working directory defaults to the CLI process's current directory.
Explicit relative paths and `~/` are resolved by the CLI before transmission.
Arguments after `-e` are passed literally as argv, including spaces, `+` and
`--` arguments. `--command`, `--title`, and `--shell-integration` are also
supported as surface configuration overrides.

All three commands accept `--class=<application ID>`, as existing `+new-tab`
and `+new-window` commands do. Use this when the running instance has a custom
class. The default destination differs between Debug and release builds;
use matching binaries or an explicit class.

IDs are assigned when panes are added to the layout, before terminal
initialization. The same ID is available inside the child process through
`GHOSTTY_SURFACE_ID` (hexadecimal). Listing includes pending/hidden panes;
closing a pane removes it. IDs last for that pane's lifetime, not across
application restarts. A successful split reply means the pane was added to
the layout; GTK terminal initialization and command startup happen
asynchronously. It does not report whether the child command later succeeds.

Successful `+split` and plain `+list-panes` write only decimal IDs to stdout;
`+focus-pane` writes nothing. Errors go to stderr with nonzero exit status.

## Detailed listings

`--tree` and `--json` are mutually exclusive. Window numbers are GTK window
IDs. Tab numbers start at 1 in each window and reflect the current tab order.
Use the pane ID with `+focus-pane --id` or `+split --surface-id` after selecting
a pane. The asterisk marks the pane created with the tab, even after a left
or upward split. Closing it leaves the remaining panes unmarked.

`--executable` implies `--tree` unless combined with `--json`. It queries the
foreground process group leader at listing time. This can be the shell,
an interpreter, or one member of a pipeline. The OS may resolve symlinks.
Pending panes and unavailable paths display `?` in the tree and `null` in JSON.
Without this flag the executable field is omitted and no process lookup runs.

JSON returns an array with one record per pane. IDs are decimal strings
to preserve all 64 bits in clients such as JavaScript.

```json
[{"window":1,"tab":1,"id":"123","initial":true,"executable":"/usr/bin/zsh"}]
```

## Build and verification

Build with `zig build` in the repository's dependency environment. On Nix,
use the flake to isolate the build from older system GTK libraries.

```sh
nix build . --out-link zig-out/pane-result
```

Restart Ghostty using `zig-out/bin/ghostty` (or `zig-out/pane-result/bin/ghostty`
for the Nix build) before using the new
commands. Do not mix the patched CLI with an unpatched running instance.

```sh
zig test src/cli/pane_options.zig
zig test src/cli/pane_listing.zig
zig test src/cli/action.zig
zig build test -Dtest-filter='pane IPC'

# Isolated D-Bus session and X server; requires xvfb-run and software OpenGL.
dbus-run-session --config-file=test/pane-ipc-bus.conf -- xvfb-run -a python3 test/pane-ipc.py ./zig-out/bin/ghostty
```

The integration test creates its own application class and temporary files. It
checks creation, all directions, command argv, working directory, child ID,
focus preservation, explicit focus, cross-tab focus, listing, duplicate IDs,
concurrent requests, unknown IDs, and removal on close. It also checks grouping
across windows and tabs, initial pane markers after splits and closure, JSON
IDs, and Linux executable paths.

## D-Bus protocol

The interface `com.mitchellh.ghostty.Panes1` is exported at the normal
GApplication object path. Methods execute on the GTK main thread:

- `Split(t target, t id, s direction, b focus, as arguments) -> (t id)`
- `Focus(t id) -> ()`
- `List() -> (at ids)`
- `ListDetailed(b executable) -> (a(uutbs) panes)` with window ID, tab number,
  pane ID, initial flag, and executable path (empty when unavailable or omitted).

Zero `target` selects the focused surface; zero `id` requests generation.
Server errors use `com.mitchellh.ghostty.Panes1.Error`. Requests are serialized
by the GTK main loop, so ID validation and insertion are atomic relative to
other IPC requests. The client uses a ten-second timeout. If a timeout occurs,
the caller should inspect `+list-panes` before retrying with a chosen ID,
since the server may already have applied the request.
