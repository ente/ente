import os
import pty
import select
import signal
import sys
import time

binary, action, mode = sys.argv[1:]
done = {"approve": "Approved", "reject": "Rejected"}[action]
pid, fd = pty.fork()
if pid == 0:
    os.execv(binary, [binary, "photos", "album", "pending", action, "Party"])
output = b""
cursor = 0
deadline = time.monotonic() + 60


def read_output():
    global output
    if select.select([fd], [], [], 0.1)[0]:
        try:
            output += os.read(fd, 65536)
        except OSError:
            pass


def expect(text):
    global cursor
    expected = text.encode()
    while expected not in output[cursor:]:
        assert time.monotonic() < deadline, output.decode(errors="replace")
        read_output()
    cursor = output.index(expected, cursor) + len(expected)


try:
    expect("Select uploads")
    os.write(fd, b"\r" if mode == "none" else b" \r")
    if mode == "none":
        expect(f"{done} 0 uploads in")
    else:
        expect(f"{action.capitalize()} 1 upload in")
        os.write(fd, b"\r" if mode == "decline" else b"y\r")
        expect("cancelled" if mode == "decline" else f"{done} 1 upload in")
    while time.monotonic() < deadline:
        done, status = os.waitpid(pid, os.WNOHANG)
        if done:
            assert os.waitstatus_to_exitcode(status) == (
                1 if mode == "decline" else 0
            ), output.decode(errors="replace")
            break
        read_output()
    else:
        raise AssertionError(output.decode(errors="replace"))
finally:
    os.close(fd)
    try:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
    except ProcessLookupError:
        pass
