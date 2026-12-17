#!/usr/bin/env python3
"""Verify DS DHCP, loopback UDP, and a custom WFC DNS resolver."""

import argparse
import ctypes as C
import hashlib
import os
from pathlib import Path
import runpy
import select
import socket
import struct
import tempfile
from contextlib import ExitStack


ROOT = Path(__file__).resolve().parents[1]
CARTRIDGE = runpy.run_path(str(Path(__file__).with_name("ds-cartridge-behavior.py")))
SLOT2 = runpy.run_path(str(Path(__file__).with_name("slot2-behavior.py")))
CORES = ROOT / "dist/Handheld Studio.app/Contents/Resources/Cores" / os.uname().machine
ROMS = ROOT / ".build/ds-wfc-fixture"
RAM_SIZE = 4 * 1024 * 1024
RAM_OFFSET = 0x003E0000
PROBE_MAGIC = 0x31504357
PORT = 46785
DNS_PORT = 46786
DNS_SERVER = "10.64.0.1"
DNS_TEST_ANSWER = "192.0.2.41"
DNS_QUESTION = b"\x0chandheld-wfc\x04test\0\0\x01\0\x01"
REQUEST = b"HHS DS WFC request 3ed1"
REJECTED = b"HHS Mac WFC reply xx00"
RESPONSE = b"HHS Mac WFC reply ed32"


def ip(value):
    return socket.inet_ntoa(struct.pack("<I", value))


class LoopbackResponder(ExitStack):
    def __init__(self):
        super().__init__()
        self.listeners = {}
        self.sent_rejection = False
        self.sent_response = False
        self.dns_replies = 0

    def listen(self, port):
        listener = self.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
        listener.bind(("127.0.0.1", port))
        listener.setblocking(False)
        self.listeners[listener] = port

    def respond(self, timeout=0):
        for listener in select.select(self.listeners, [], [], timeout)[0]:
            payload, peer = listener.recvfrom(512)
            assert peer[0] == "127.0.0.1", peer
            if self.listeners[listener] == PORT:
                assert payload == REQUEST, (peer, payload)
                if not self.sent_rejection:
                    listener.sendto(REJECTED, peer)
                    self.sent_rejection = True
                else:
                    listener.sendto(RESPONSE, peer)
                    self.sent_response = True
            else:
                query_id, flags, questions, answers, authorities, additional = struct.unpack_from("!6H", payload)
                assert flags & 0x8000 == 0 and (questions, answers, authorities, additional) == (1, 0, 0, 0)
                assert payload[12:] == DNS_QUESTION, payload
                header = struct.pack("!6H", query_id, 0x8180, 1, 1, 0, 0)
                address = struct.pack("!HHHIH4s", 0xC00C, 1, 1, 60, 4, socket.inet_aton(DNS_TEST_ANSWER))
                listener.sendto(header + DNS_QUESTION + address, peer)
                self.dns_replies += 1
                print(f"PASS loopback DNS response for handheld-wfc.test -> {DNS_TEST_ANSWER}", flush=True)


def serve_dns():
    with LoopbackResponder() as responder:
        responder.listen(PORT)
        responder.listen(DNS_PORT)
        print(f"READY loopback UDP ports {PORT} and {DNS_PORT}", flush=True)
        while True:
            responder.respond(timeout=1)


def start(bridge, core, rom, work, dns, opengl):
    if not dns:
        return CARTRIDGE["start"](bridge, core, rom, work)
    create = bridge.rb_create_ds_with_dns
    create.argtypes = [C.c_char_p] * 6 + [C.c_bool, C.c_uint, C.c_char_p, C.c_void_p, C.c_size_t]
    create.restype = C.c_void_p
    error = C.create_string_buffer(1024)
    session = create(os.fsencode(core), os.fsencode(rom), None, None, os.fsencode(work), os.fsencode(work),
                     False, 3 if opengl else 1, DNS_SERVER.encode(), error, len(error))
    return session, error.value.decode(errors="replace")


def verify(core, rom, work, *, dns=False, opengl=False):
    assert core.is_file(), core
    assert rom.is_file(), "Build the guest with bash Tests/build-ds-wfc-fixture.sh first."
    bridge = SLOT2["bridge_at"](work, opengl=True) if opengl else CARTRIDGE["bridge_at"](work)
    bridge.rb_error.argtypes, bridge.rb_error.restype = (C.c_void_p,), C.c_char_p
    ram = C.create_string_buffer(RAM_SIZE)
    with LoopbackResponder() as responder:
        responder.listen(PORT)
        if dns:
            responder.listen(DNS_PORT)
        session, error = start(bridge, core, rom, work, dns, opengl)
        assert session, error
        try:
            for frame in range(1800 if dns else 1000):
                assert bridge.rb_run(session), bridge.rb_error(session).decode(errors="replace")
                responder.respond()
                if frame % 5 == 0:
                    assert bridge.rb_read_memory(session, 2, ram, RAM_SIZE)
                    magic, phase, association, address, gateway, initial_dns = struct.unpack_from("<6I", ram, RAM_OFFSET)
                    if magic == PROBE_MAGIC and phase >= 4:
                        break
            else:
                raise AssertionError(f"Timeout at guest phase {phase}, association {association}, IP {ip(address)}")

            if dns:
                primary, secondary, result = map(ip, struct.unpack_from("<3I", ram, RAM_OFFSET + 24))
                assert (primary, secondary, result) == (DNS_SERVER, DNS_SERVER, DNS_TEST_ANSWER), (
                    phase, primary, secondary, result)
                assert responder.dns_replies > 0, "The DS resolver must send a query to the host's loopback listener."
                print(f"PASS DS guest read both firmware DNS fields ({primary}) and resolved the name to {result}")
            assert (magic, phase, association) == (PROBE_MAGIC, 4, 5), (magic, phase, association)
            assert responder.sent_rejection and responder.sent_response, "The guest must reject the wrong reply."
            assert ip(address) == "10.64.0.16" and ip(gateway) == "10.64.0.1", (ip(address), ip(gateway))
            print(f"PASS DS firmware AP association and DHCP: guest {ip(address)}, router {ip(gateway)}, DNS {ip(initial_dns)}")
            print(f"PASS DS guest requested UDP on Mac loopback port {PORT}, rejected the wrong payload, and accepted the correct reply")
        finally:
            bridge.rb_destroy(session)
    print("PASS closed the DS session and the loopback responder")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path)
    parser.add_argument("--rom", type=Path)
    parser.add_argument("--dns", action="store_true", help="launch the guest with custom firmware DNS")
    parser.add_argument("--opengl", action="store_true", help="run the DNS test in 3x OpenGL mode")
    parser.add_argument("--serve-dns", action="store_true", help="serve the isolated guest launched by the app")
    args = parser.parse_args()
    if args.serve_dns:
        serve_dns()
        return
    if args.opengl and not args.dns:
        parser.error("--opengl requires --dns")
    rom = (args.rom or ROMS / ("wfc-dns.nds" if args.dns else "wfc.nds")).resolve()
    core_name = "melondsds_opengl_libretro.dylib" if args.opengl else "melondsds_libretro.dylib"
    core = (args.core or CORES / core_name).resolve()
    with tempfile.TemporaryDirectory(prefix="hhs-ds-wfc-") as folder:
        verify(core, rom, Path(folder), dns=args.dns, opengl=args.opengl)
    for path in (core, rom):
        print(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(ROOT) if path.is_relative_to(ROOT) else path.name}")


if __name__ == "__main__":
    main()
