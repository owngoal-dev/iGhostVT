"""Run the client against a private tmux server and verify its actual wire."""
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import sys
import tempfile
import time


def exercise(socket, wire):
    tmux = ["tmux", "-S", str(socket), "-f", "/dev/null"]
    subprocess.run(tmux + ["new-session", "-d", "-s", "wire-test", "stty -echo; exec /bin/cat"], check=True)
    master, slave = pty.openpty()
    try:
        client = subprocess.Popen(
            tmux + ["-CC", "attach", "-t", "wire-test"],
            stdin=slave,
            stdout=slave,
            stderr=slave,
        )
    finally:
        os.close(slave)

    transcript = bytearray()

    def read_until(pattern, start=None):
        start = len(transcript) if start is None else start
        deadline = time.monotonic() + 5
        while not re.search(pattern, transcript[start:]):
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([master], [], [], remaining)[0]:
                raise AssertionError(f"Timed out waiting for {pattern!r}: {transcript[start:]!r}")
            transcript.extend(os.read(master, 65536))

    def command(line):
        start = len(transcript)
        os.write(master, line + b"\n")
        read_until(rb"(?m)^%end \d+ \d+ 1\r?$", start)

    try:
        read_until(rb"%session-changed")
        command(b"refresh-client -C 71x17")
        command(b"new-window -n native-tab /bin/cat")
        command(b"split-window -h -t @1 /bin/cat")
        start = len(transcript)
        command(b"list-panes -t @1 -F '#{pane_id}'")
        assert re.search(rb"(?m)^%1\r?\n%2\r?$", transcript[start:])
        # Both pane switches may be queued before the first is acknowledged.
        start = len(transcript)
        os.write(master, b"select-pane -t %1\nselect-pane -t %2\n"
                 b"list-panes -t @1 -F '#{pane_id} #{pane_active}'\n")
        read_until(rb"(?m)^%1 0\r?\n%2 1\r?\n%end \d+ \d+ 1\r?$", start)
        command(b"kill-pane -t %2")
        start = len(transcript)
        command(b"list-panes -t @1 -F '#{pane_id}'")
        assert re.search(rb"(?m)^%1\r?$", transcript[start:])
        assert not re.search(rb"(?m)^%2\r?$", transcript[start:])
        command(b"select-window -t @0")
        command(b"kill-window -t @1")
        start = len(transcript)
        command(b"list-windows -F '#{window_id} #{window_active}'")
        assert re.search(rb"(?m)^@0 1\r?$", transcript[start:])
        assert not re.search(rb"(?m)^@1 ", transcript[start:])
        start = len(transcript)
        command(b"send-keys -H -t %0 54 4d 55 58 2d 4c 49 56 45 d")
        read_until(rb"%output %0 [^\r\n]*TMUX-LIVE", start)
        start = len(transcript)
        title_line = b"\x1bkHIDDEN-WINDOW-TITLE\x1b\\VISIBLE-PANE-LINE\r"
        command(b"send-keys -H -t %0 " + b" ".join(f"{byte:02x}".encode() for byte in title_line))
        read_until(rb"%output %0 \\033kHIDDEN-WINDOW-TITLE\\033\\134VISIBLE-PANE-LINE", start)
        screen_metadata = (
            b"display-message -p -t %0 '#{pane_width} #{pane_height} #{cursor_x} #{cursor_y} #{alternate_on}"
            b" #{?mouse_standard_flag,1,0} #{?mouse_button_flag,1,0} #{?mouse_all_flag,1,0}"
            b" #{?mouse_utf8_flag,1,0} #{?mouse_sgr_flag,1,0}'"
        )
        start = len(transcript)
        alternate_screen = b"\x1b[?1049h\x1b[?1003h\x1b[?1006hTMUX-ALTERNATE\r"
        command(b"send-keys -H -t %0 " + b" ".join(f"{byte:02x}".encode() for byte in alternate_screen))
        read_until(rb"%output %0 [^\r\n]*TMUX-ALTERNATE", start)
        command(screen_metadata)
        command(b"capture-pane -p -e -t %0")
        start = len(transcript)
        primary_screen = b"\x1b[?1049l\x1b[?1003l\x1b[?1006l\r"
        command(b"send-keys -H -t %0 " + b" ".join(f"{byte:02x}".encode() for byte in primary_screen))
        read_until(rb"%output %0 \\033\[\?1049l", start)
        command(screen_metadata)
        command(b"capture-pane -p -e -t %0")
        # Simulate showing and hiding the keyboard while the process is idle.
        # Screen contents must be retrievable after each resize without a write to the PTY.
        start = len(transcript)
        for rows in (9, 17):
            command(f"refresh-client -C 71x{rows}".encode())
            command(screen_metadata)
            command(b"capture-pane -p -e -t %0")
        assert not re.search(rb"(?m)^%(?:extended-)?output %0 ", transcript[start:])
        start = len(transcript)
        os.write(master, b"\n")
        read_until(rb"%exit[^\n]*\n\x1b\\", start)
        wire.write_bytes(transcript)
    finally:
        os.close(master)
        subprocess.run(tmux + ["kill-server"], capture_output=True)
        client.wait(timeout=5)


def failed_startup(socket, wire, arguments):
    master, slave = pty.openpty()
    try:
        client = subprocess.Popen(
            ["tmux", "-S", str(socket), "-f", "/dev/null", "-CC"] + arguments,
            stdin=slave, stdout=slave, stderr=slave,
        )
    finally:
        os.close(slave)
    transcript = bytearray()
    deadline = time.monotonic() + 5
    acknowledged = False
    try:
        while b"\x1b\\" not in transcript:
            remaining = deadline - time.monotonic()
            assert remaining > 0 and select.select([master], [], [], remaining)[0]
            transcript.extend(os.read(master, 65536))
            if b"%exit" in transcript and not acknowledged:
                os.write(master, b"\n")
                acknowledged = True
        wire.write_bytes(transcript)
    finally:
        os.close(master)
        assert client.wait(timeout=5) != 0


def main():
    test = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="live-", dir=test.parent) as directory:
        root = Path(directory)
        wire = root / "tmux.wire"
        exercise(root / "tmux.sock", wire)
        subprocess.run([str(test), str(wire)], check=True)
        failed_startup(root / "missing.sock", wire, ["attach", "-t", "missing"])
        subprocess.run([str(test), str(wire), "no sessions"], check=True)
        socket = root / "unknown.sock"
        tmux = ["tmux", "-S", str(socket), "-f", "/dev/null"]
        subprocess.run(tmux + ["new-session", "-d", "-s", "probe", "/bin/cat"], check=True)
        try:
            failed_startup(socket, wire, ["bogus-command"])
            subprocess.run([str(test), str(wire), "unknown command: bogus-command"], check=True)
        finally:
            subprocess.run(tmux + ["kill-server"], check=True)


if __name__ == "__main__":
    main()
