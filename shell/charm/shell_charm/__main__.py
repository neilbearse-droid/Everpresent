"""Run the charm bridge on the Mac the charm is plugged into.

    python -m shell_charm pair --service http://127.0.0.1:8443 --code ABCD-EFGH
    python -m shell_charm run            # finds /dev/cu.usbmodem* by itself
    python -m shell_charm ports
    python -m shell_charm status         # exit 0 ok, 2 service down, 3 not paired

The pairing token is saved to ~/ShellService/charm.json (readable only by
you), never in the repository.
"""

from __future__ import annotations

import argparse
import glob
import json
import logging
import os
import sys
import time
from pathlib import Path

from . import __version__, protocol
from .client import ApiError, ServiceClient, ServiceDown, check_url
from .session import Session

CONFIG = Path(os.environ.get("SHELL_CHARM_CONFIG", "~/ShellService/charm.json")).expanduser()
log = logging.getLogger("shell.charm")


def load_config() -> dict:
    if not CONFIG.exists():
        sys.exit(
            f"Not paired yet. Run: python -m shell_charm pair --service URL --code CODE\n({CONFIG})"
        )
    return json.loads(CONFIG.read_text(encoding="utf-8"))


def save_config(data: dict) -> None:
    CONFIG.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = CONFIG.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, CONFIG)


def find_ports() -> list[str]:
    return sorted(glob.glob("/dev/cu.usbmodem*") + glob.glob("/dev/ttyACM*"))


def cmd_ports(args) -> None:
    ports = find_ports()
    print("\n".join(ports) if ports else "No charm found. Check the USB-C cable.")


def cmd_pair(args) -> None:
    url = check_url(args.service)
    client = ServiceClient(url)
    try:
        result = client.pair(args.code.replace("-", "").replace(" ", "").upper(), args.name)
    except ServiceDown:
        sys.exit(f"Can't reach the Shell service at {url}. Is it running?")
    except ApiError as e:
        sys.exit(e.message)
    save_config({"service_url": url, "token": result["token"], "device_id": result["device_id"]})
    print(f"Paired as {args.name}. Saved to {CONFIG}.")


def cmd_status(args) -> None:
    """One line about the link to the service. Exit 0 ok, 2 service down, 3 not paired."""
    if not CONFIG.exists():
        print("Not paired yet.")
        sys.exit(3)
    cfg = json.loads(CONFIG.read_text(encoding="utf-8"))
    client = ServiceClient(cfg["service_url"], cfg["token"])
    try:
        client.health()
        agents = [a for a in client.agents().get("agents", []) if a.get("available")]
    except ServiceDown:
        print(f"Shell service not running at {cfg['service_url']}.")
        sys.exit(2)
    except ApiError as e:
        if e.status == 401:
            print("This charm's pairing is no longer valid. Pair again.")
            sys.exit(3)
        print(f"Service error: {e.message}")
        sys.exit(2)
    print(f"OK: paired with {cfg['service_url']}, {len(agents)} agents available.")


def open_port(path: str):
    import serial  # only the bridge needs pyserial; the service never imports it

    s = serial.Serial()
    s.port = path
    s.baudrate = 115200  # ignored by USB, required by the API
    s.timeout = 0.02
    # Leave DTR and RTS low: on the ESP32-S3's USB port, toggling them can
    # reset the chip or put it into its bootloader.
    s.dtr = False
    s.rts = False
    s.open()
    return s


def run(serial_port, session: Session, parser: protocol.Parser, stop=lambda: False) -> None:
    while not stop():
        data = serial_port.read(8192)
        if data:
            for frame in parser.feed(data):
                session.handle(frame)
        session.tick()


def cmd_run(args) -> None:
    cfg = load_config()
    client = ServiceClient(cfg["service_url"], cfg["token"])
    waiting = False
    while True:
        ports = [args.port] if args.port else find_ports()
        if not ports:
            if not waiting:
                print("Waiting for the charm on USB (plug it in)...")
                waiting = True
            time.sleep(2)
            continue
        waiting = False
        try:
            port = open_port(ports[0])
        except Exception as e:  # noqa: BLE001 - busy port, unplugged mid-open
            print(f"Can't open {ports[0]} ({type(e).__name__}). Is another program using it?")
            time.sleep(2)
            continue
        print(f"Charm connected on {ports[0]}. Service: {cfg['service_url']}")
        session = Session(client, port.write)
        session.send_roster()
        try:
            run(port, session, protocol.Parser())
        except Exception as e:  # noqa: BLE001 - unplugged: wait and reconnect
            print(f"Charm disconnected ({type(e).__name__}). Waiting...")
            try:
                port.close()
            except Exception:  # noqa: BLE001
                pass
            time.sleep(1)


def main(argv: list[str] | None = None) -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")
    p = argparse.ArgumentParser(prog="shell_charm", description=f"Shell charm bridge {__version__}")
    sub = p.add_subparsers(dest="cmd", required=True)
    pr = sub.add_parser("pair")
    pr.add_argument("--service", default="http://127.0.0.1:8443")
    pr.add_argument("--code", required=True)
    pr.add_argument("--name", default="Shell charm")
    r = sub.add_parser("run")
    r.add_argument("--port", default=None)
    sub.add_parser("ports")
    sub.add_parser("status")
    args = p.parse_args(argv)
    commands = {"pair": cmd_pair, "run": cmd_run, "ports": cmd_ports, "status": cmd_status}
    try:
        commands[args.cmd](args)
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
