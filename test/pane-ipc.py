#!/usr/bin/env python3
"""Exercise pane IPC against an isolated GTK instance.

    dbus-run-session --config-file=test/pane-ipc-bus.conf -- xvfb-run -a python3 test/pane-ipc.py ./zig-out/bin/ghostty

Requires GTK/OpenGL support (software rendering is sufficient). The test starts
its own application class, uses temporary files, and terminates only its own
Ghostty process. It also serves as the child process used to inspect pane state.
"""

import concurrent.futures
import json
import os
from pathlib import Path
import select
import shlex
import subprocess
import sys
import tempfile
import time
import tty


def wait_for(predicate, description, timeout=20):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.05)
    raise AssertionError(f"Timed out: {description}")


def child():
    directory, name = Path(sys.argv[2]), sys.argv[3]
    tty.setraw(sys.stdin.fileno())
    (directory / f"{name}.json").write_text(json.dumps({
        "id": int(os.environ["GHOSTTY_SURFACE_ID"], 0),
        "cwd": os.getcwd(),
        "argv": sys.argv[4:],
    }))
    sys.stdout.write("\x1b[?1004h")  # focus reporting
    sys.stdout.flush()
    with (directory / f"{name}.focus").open("ab", buffering=0) as events:
        while not (directory / f"{name}.close").exists():
            if select.select([sys.stdin], [], [], 0.05)[0]:
                events.write(os.read(sys.stdin.fileno(), 4096))


def main():
    binary = str(Path(sys.argv[1]).resolve())
    script = str(Path(__file__).resolve())
    app_class = f"com.mitchellh.ghostty.PaneTest.p{os.getpid()}"
    env = dict(os.environ, GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1",
               GIO_USE_VFS="local", GTK_A11Y="none", GSETTINGS_BACKEND="memory")
    env.pop("GHOSTTY_SURFACE_ID", None)
    with tempfile.TemporaryDirectory(prefix="ghostty-pane-ipc-") as temp:
        root = Path(temp)
        workdir = root / "working directory"
        workdir.mkdir()
        env["XDG_CONFIG_HOME"] = str(root / "config")

        def command(name, *extra):
            return ["-e", sys.executable, script, "--child", str(root), name, *extra]

        def cli(action, *args, ok=True, child_env=None):
            result = subprocess.run(
                [binary, action, f"--class={app_class}", *args],
                env=child_env or env, capture_output=True, text=True, timeout=15,
            )
            assert (result.returncode == 0) == ok, (action, args, result.stdout, result.stderr)
            return result.stdout.strip()

        def ids():
            return set(map(int, cli("+list-panes").splitlines()))

        def state(name):
            path = root / f"{name}.json"
            def read():
                try:
                    return json.loads(path.read_text())
                except (FileNotFoundError, json.JSONDecodeError):
                    return None
            return wait_for(read, f"{name} command startup")

        def focused(name):
            path = root / f"{name}.focus"
            return path.exists() and path.read_bytes().endswith(b"\x1b[I")

        with (root / "ghostty.log").open("w+") as log:
            process = subprocess.Popen([
                binary, f"--class={app_class}", "--gtk-single-instance=true",
                "--config-default-files=false", "--shell-integration=none", "--linux-cgroup=never",
                "--window-save-state=never",
                "--command=" + shlex.join(command("initial")[1:]),
            ], env=env, stdout=log, stderr=log)
            try:
                initial = state("initial")["id"]
                assert ids() == {initial}
                # Explicit focus, ID and working directory; passthrough must
                # retain both +actions and --options as child arguments.
                chosen = 123 if initial != 123 else 124
                output = cli("+split", f"--surface-id={initial}", f"--id={chosen}",
                             "--direction=right", "--focus=true",
                             f"--working-directory={workdir}",
                             *command("chosen", "+split", "--help", "a b"))
                assert output == str(chosen)
                received = state("chosen")
                assert received == {"id": chosen, "cwd": str(workdir),
                                    "argv": ["+split", "--help", "a b"]}, received
                assert ids() == {initial, chosen}
                cli("+focus-pane", f"--id={initial}")
                wait_for(lambda: focused("initial"), "focus initial pane")
                auto = int(cli("+split", f"--surface-id={chosen}", "--direction=down",
                               *command("background")))
                assert auto not in {0, initial, chosen}
                assert state("background")["id"] == auto
                time.sleep(0.3)  # allow GTK rebuild/focus restoration
                # GTK may emit focus-out/in while rebuilding the widget tree;
                # the active pane must still be the original one afterwards.
                assert focused("initial"), ("default split stole focus", (root / "initial.focus").read_bytes())
                assert not focused("background"), "background pane received focus"
                cli("+focus-pane", f"--id={auto}")
                wait_for(lambda: focused("background"), "focus generated ID")
                assert ids() == {initial, chosen, auto}
                cli("+split", f"--surface-id={initial}", f"--id={chosen}", ok=False)
                cli("+focus-pane", "--id=0", ok=False)
                cli("+focus-pane", "--id=18446744073709551615", ok=False)
                cli("+split", "--surface-id=18446744073709551615", ok=False)
                cli("+split", "--direction=diagonal", ok=False)
                assert ids() == {initial, chosen, auto}
                # Concurrent clients requesting the same ID: exactly one wins.
                requested = 456
                def compete(_):
                    return subprocess.run([
                        binary, "+split", f"--class={app_class}",
                        f"--surface-id={initial}", f"--id={requested}",
                        "--direction=left", *command("concurrent"),
                    ], env=env, capture_output=True, text=True, timeout=15)
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    results = list(pool.map(compete, range(2)))
                assert sorted(r.returncode for r in results) == [0, 1]
                assert state("concurrent")["id"] == requested
                # Environment targeting and default cwd, plus the fourth direction.
                target_env = dict(env, GHOSTTY_SURFACE_ID=hex(auto))
                up = int(cli("+split", "--direction=up", *command("up"), child_env=target_env))
                assert state("up")["cwd"] == os.getcwd()
                assert ids() == {initial, chosen, auto, requested, up}
                # New tabs also receive stable IDs and are listed.
                cli("+new-tab", f"--surface-id={initial}", *command("tab"))
                tab = state("tab")["id"]
                assert tab in ids()
                second = int(cli("+split", f"--surface-id={tab}", "--direction=left",
                                 *command("second")))
                assert state("second")["id"] == second

                def details(*args):
                    rows = json.loads(cli("+list-panes", "--json", *args))
                    assert all(isinstance(row["id"], str) for row in rows)
                    assert len(rows) == len(ids())
                    return {int(row["id"]): row for row in rows}

                panes = details()
                assert set(panes) == ids()
                assert all("executable" not in p for p in panes.values())
                assert len({p["window"] for p in panes.values()}) == 1
                assert {i for i, p in panes.items() if p["initial"]} == {initial, tab}
                assert {i for i, p in panes.items() if p["tab"] == 2} == {tab, second}
                assert all(panes[i]["tab"] == 1 for i in (initial, chosen, auto, requested, up))
                tree = cli("+list-panes", "--tree")
                assert f"Pane {tab} *" in tree.split("Tab 2\n")[1]
                assert tree.count(" *") == 2
                if sys.platform.startswith("linux"):
                    path = str(Path(sys.executable).resolve())
                    assert details("--executable")[second]["executable"] == path
                    assert path in cli("+list-panes", "--executable")
                (root / "tab.close").touch()
                wait_for(lambda: tab not in ids(), "initial pane closed")
                remaining = details()[second]
                assert remaining["tab"] == 2 and not remaining["initial"]
                cli("+new-window", *command("other-window"))
                other = state("other-window")["id"]
                windows = details()
                assert windows[other]["window"] != windows[initial]["window"]
                assert windows[other]["tab"] == 1 and windows[other]["initial"]
                assert cli("+list-panes", "--tree").count("Window ") == 2
                cli("+focus-pane", f"--id={auto}")
                wait_for(lambda: focused("background"), "focus across tabs")
                (root / "background.close").touch()
                wait_for(lambda: auto not in ids(), "closed pane removed from list")
                cli("+focus-pane", f"--id={auto}", ok=False)
                print("Pane IPC integration checks passed.")
            except BaseException:
                log.flush()
                log.seek(0)
                print(log.read()[-12000:], file=sys.stderr)
                raise
            finally:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--child":
        child()
    else:
        main()
