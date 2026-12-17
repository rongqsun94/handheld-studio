#!/usr/bin/env python3
"""Check that the native Azahar room listens on loopback and stops on stdin EOF."""

import platform
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]


def verify(binary: Path) -> None:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    arguments = [
        str(binary), "--room-name", "Handheld Studio test",
        "--preferred-app", "UDS homebrew", "--port", str(port),
        "--max_members", "2", "--password", secrets.token_hex(16),
    ]
    with subprocess.Popen(
        arguments, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True,
    ) as process:
        try:
            for _ in range(30):
                sockets = subprocess.run(
                    ["lsof", "-nP", "-a", "-p", str(process.pid), "-iUDP"],
                    text=True, capture_output=True, check=False,
                ).stdout
                if f"127.0.0.1:{port}" in sockets:
                    break
                if process.poll() is not None:
                    raise AssertionError(process.communicate()[0])
                time.sleep(0.1)
            else:
                raise AssertionError("The room never opened a loopback UDP socket.")
            assert f"*:{port}" not in sockets and f"[::]:{port}" not in sockets, sockets
            output, _ = process.communicate(timeout=5)
            assert process.returncode == 0 and "Room is open." in output and "private room" in output, output
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    print("PASS Azahar private room uses IPv4 loopback and exits on stdin EOF.")


if __name__ == "__main__":
    room = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (
        ROOT / "Cores" / platform.machine() / "azahar-local-room"
    )
    verify(room)
