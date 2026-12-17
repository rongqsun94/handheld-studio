#!/usr/bin/env python3
"""Check that Eden's room stays on loopback and exits if Studio's pipe closes."""

from pathlib import Path
import secrets
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


def verify(helper: Path, eden: Path) -> None:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    arguments = [
        str(helper), str(eden), "--room", "--room-name", "Handheld Studio test",
        "--preferred-game", "Switchbrew LDN", "--bind-address", "127.0.0.1",
        "--port", str(port), "--max-members", "2", "--password", secrets.token_hex(10),
    ]
    with TemporaryDirectory(prefix="handheld-eden-room-") as directory:
        with subprocess.Popen(
            arguments, cwd=directory, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True,
        ) as process:
            try:
                for _ in range(40):
                    children = subprocess.run(
                        ["pgrep", "-P", str(process.pid)], capture_output=True, text=True,
                    ).stdout.split()
                    if children:
                        [child] = children
                        sockets = subprocess.run(
                            ["lsof", "-nP", "-a", "-p", child, "-iUDP"],
                            capture_output=True, text=True,
                        ).stdout
                        if f"127.0.0.1:{port}" in sockets:
                            break
                    if process.poll() is not None:
                        raise AssertionError(process.communicate()[0])
                    time.sleep(0.1)
                else:
                    raise AssertionError("Eden never opened its loopback UDP socket.")
                assert f"*:{port}" not in sockets and f"[::]:{port}" not in sockets, sockets
                output, _ = process.communicate(timeout=6)
                assert process.returncode == 0 and "Room is open." in output, output
                command = subprocess.run(["ps", "-p", child, "-o", "pid="], capture_output=True, text=True)
                assert not command.stdout.strip(), "Eden room survived the loss of the parent pipe."
            finally:
                if process.poll() is None:
                    process.stdin.close()
                    process.wait(timeout=6)
    print("PASS Eden private room listens on IPv4 loopback and both processes stop on stdin EOF.")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(f"Usage: {sys.argv[0]} ROOM_HELPER EDEN_EXECUTABLE")
    verify(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
