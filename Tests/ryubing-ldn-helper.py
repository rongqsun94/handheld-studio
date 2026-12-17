#!/usr/bin/env python3
"""Check the local Ryubing relay's bind, readiness and shutdown contract."""

import argparse
import os
from pathlib import Path
import selectors
import signal
import socket
import subprocess
import tempfile
import time


DEFAULT_HELPER = (
    Path(__file__).resolve().parents[1]
    / ".build/ryubing-ldn-server/package/ryubing-ldn"
)


def sockets(process):
    return subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", "-a", "-p", str(process.pid), "-iTCP"],
        text=True,
    ).splitlines()


def check_helper(helper, work, use_signal):
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]

    env = os.environ | {"LDN_PORT": str(port), "LDN_HOST": "0.0.0.0"}
    with subprocess.Popen(
        [helper],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        cwd=work,
        env=env,
    ) as process:
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(process.stdout, selectors.EVENT_READ)
                assert ready.select(6), "The relay never announced readiness."
            assert process.stdout.readline().strip() == "Room is open."

            listening = sockets(process)
            assert len(listening) == 2 and f"127.0.0.1:{port} (LISTEN)" in listening[1]
            with socket.create_connection(("127.0.0.1", port), timeout=2) as peer:
                deadline = time.monotonic() + 3
                while not any("(ESTABLISHED)" in line for line in sockets(process)):
                    assert time.monotonic() < deadline, "The relay did not accept the client."
                    time.sleep(0.02)
                duplicate = subprocess.run(
                    [helper], input="", capture_output=True, text=True,
                    cwd=work, env=env, timeout=6,
                )
                assert duplicate.returncode != 0 and "Room is open." not in duplicate.stdout

                if use_signal:
                    process.send_signal(signal.SIGTERM)
                else:
                    process.stdin.close()
                assert process.wait(timeout=6) == 0, process.stderr.read()
                assert peer.recv(1) == b"", "The accepted client did not receive EOF."

                reopened = subprocess.run(
                    [helper], input="", capture_output=True, text=True,
                    cwd=work, env=env, timeout=6,
                )
                assert reopened.returncode == 0 and "Room is open." in reopened.stdout, reopened.stderr

            assert not list(Path(work).iterdir())
            print("PASS loopback-only, exclusive port, immediate restart and exit on "
                  + ("SIGTERM" if use_signal else "stdin EOF"))
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", nargs="?", type=Path, default=DEFAULT_HELPER)
    helper = parser.parse_args().helper.resolve()
    with tempfile.TemporaryDirectory(prefix="hhs-ryubing-relay-") as work:
        for use_signal in (False, True):
            check_helper(helper, work, use_signal)


if __name__ == "__main__":
    main()
