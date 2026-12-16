"""Command line: serve, pair, devices, revoke, cleanup, openapi, bench.

python -m shell_service serve --config ~/ShellService/config.toml
python -m shell_service pair  --config ~/ShellService/config.toml
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import sys
from pathlib import Path

from . import auth
from .config import FIXTURES_DIR, Settings, default_settings, load_settings
from .service import build, configure_logging

DEFAULT_CONFIG = Path(os.environ.get("SHELL_CONFIG", "~/ShellService/config.toml")).expanduser()


def _settings(args) -> Settings:
    path = Path(args.config).expanduser()
    if args.demo:  # demo means demo, even when a real config exists
        s = default_settings(Path(args.data_dir or "./var").resolve())
        if args.any_audio:
            s.transcriber.fixture_transcripts = FIXTURES_DIR / "transcripts-live-demo.json"
        return s
    if path.exists():
        return load_settings(path)
    if args.cmd in {"serve", "pair", "devices", "revoke", "cleanup"} and not args.demo:
        sys.exit(f"No config at {path}. Copy service/config.example.toml there, or pass --demo.")
    return default_settings(Path(args.data_dir or "./var").resolve())


def _is_loopback(host: str) -> bool:
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return host == "localhost"


def cmd_serve(args) -> None:
    import uvicorn

    s = _settings(args)
    tls = s.tls.certfile and s.tls.keyfile
    if not tls and not _is_loopback(s.host):
        sys.exit(
            "Refusing to listen beyond this Mac without TLS. Set [tls] certfile and keyfile "
            "(see docs/network.md), or use host = 127.0.0.1 for simulator-only testing."
        )
    configure_logging()
    svc = build(s)
    t = svc.jobs.transcriber
    if hasattr(t, "start"):
        print("Loading the Whisper model into whisper-server...")
        if not t.start():
            print("whisper-server isn't answering. Clips will use whisper-cli (slower).")
    svc.worker.start()
    print(f"Shell service: transcriber={svc.jobs.transcriber.name} llm={svc.jobs.llm.name}")
    print(f"Listening on {'https' if tls else 'http'}://{s.host}:{s.port} (hostname {s.hostname})")
    if s.public_url:
        print(f"Watch address: {s.public_url}")
    try:
        uvicorn.run(
            svc.app,
            host=s.host,
            port=s.port,
            ssl_certfile=str(s.tls.certfile) if tls else None,
            ssl_keyfile=str(s.tls.keyfile) if tls else None,
            access_log=False,
            log_level="info",
        )
    finally:
        svc.worker.stop()
        if hasattr(t, "stop"):
            t.stop()


def cmd_pair(args) -> None:
    s = _settings(args)
    svc = build(s)
    code = auth.create_pairing_code(svc.db, s.pairing_code_ttl_seconds)
    if s.public_url:
        print(f"Watch address: {s.public_url}")
    print(f"Pairing code: {code[:4]}-{code[4:]}")
    print(
        f"Enter it on the watch within {s.pairing_code_ttl_seconds // 60} minutes. It works once."
    )


def cmd_devices(args) -> None:
    svc = build(_settings(args))
    for d in auth.list_devices(svc.db):
        status = f"revoked {d['revoked_at']}" if d["revoked_at"] else "active"
        print(f"{d['id']}  {d['name']}  paired {d['created_at']}  {status}")


def cmd_revoke(args) -> None:
    svc = build(_settings(args))
    print(
        "Revoked."
        if auth.revoke_device(svc.db, args.device_id)
        else "No active device with that ID."
    )


def cmd_cleanup(args) -> None:
    svc = build(_settings(args))
    print(json.dumps(svc.jobs.cleanup()))


def cmd_openapi(args) -> None:
    import tempfile

    with tempfile.TemporaryDirectory() as tmp:
        svc = build(default_settings(Path(tmp)))
        spec = svc.app.openapi()
    text = json.dumps(spec, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    else:
        sys.stdout.write(text)


def cmd_bench(args) -> None:
    from .bench import run_benchmark

    s = _settings(args)
    report = run_benchmark(
        s, Path(args.manifest), Path(args.out), compare_hints=not args.no_compare
    )
    print(report)


def main(argv: list[str] | None = None) -> None:
    p = argparse.ArgumentParser(prog="shell_service")
    p.add_argument("--config", default=str(DEFAULT_CONFIG))
    p.add_argument("--demo", action="store_true", help="No config: fixtures and mocks in ./var")
    p.add_argument("--data-dir", default=None)
    p.add_argument(
        "--any-audio",
        action="store_true",
        help="With --demo: any recording gets a sample transcript (for a real microphone)",
    )
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("serve")
    sub.add_parser("pair")
    sub.add_parser("devices")
    r = sub.add_parser("revoke")
    r.add_argument("device_id")
    sub.add_parser("cleanup")
    o = sub.add_parser("openapi")
    o.add_argument("--out", default=None)
    b = sub.add_parser("bench")
    b.add_argument("--manifest", default=str(FIXTURES_DIR / "benchmark" / "manifest.example.json"))
    b.add_argument("--out", default="./bench-out")
    b.add_argument("--no-compare", action="store_true")
    args = p.parse_args(argv)
    {
        "serve": cmd_serve,
        "pair": cmd_pair,
        "devices": cmd_devices,
        "revoke": cmd_revoke,
        "cleanup": cmd_cleanup,
        "openapi": cmd_openapi,
        "bench": cmd_bench,
    }[args.cmd](args)


if __name__ == "__main__":
    main()
