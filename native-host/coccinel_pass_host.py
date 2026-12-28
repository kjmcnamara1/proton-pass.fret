#!/usr/bin/env python3
"""Native messaging host bridging Coccinel's companion WebExtension to `pass-cli`.

Uses standard WebExtension 32-bit little-endian length-prefixed JSON over stdin/stdout.
"""

import json
import os
import struct
import subprocess
import sys
from typing import Any


def read_message(stream=None) -> dict[str, Any] | None:
    stream = stream or sys.stdin.buffer
    header = stream.read(4)
    if len(header) < 4:
        return None
    (length,) = struct.unpack("<I", header)
    body = stream.read(length)
    if len(body) < length:
        return None
    return json.loads(body.decode("utf-8"))


def write_message(payload: dict[str, Any], stream=None) -> None:
    stream = stream or sys.stdout.buffer
    encoded = json.dumps(payload).encode("utf-8")
    stream.write(struct.pack("<I", len(encoded)))
    stream.write(encoded)
    stream.flush()


def run_pass_cli(args: list[str], pass_cli: str | None = None) -> dict[str, Any]:
    cmd = [pass_cli or os.environ.get("COCCINEL_PASS_CLI", "pass-cli"), *args]
    env = {**os.environ, "NO_COLOR": "1"}
    proc = subprocess.run(cmd, capture_output=True, text=True, env=env, check=False)
    if proc.returncode != 0:
        raise RuntimeError((proc.stderr or f"pass-cli exited with {proc.returncode}").strip())
    return json.loads(proc.stdout)


def handle_message(msg: dict[str, Any], pass_cli: str | None = None) -> dict[str, Any]:
    kind = msg.get("type")
    if kind == "ping":
        return {"ok": True, "version": "0.1.0"}
    if kind in ("webauthn_get", "webauthn_create"):
        # pass-cli does not currently expose raw passkey private-key signing.
        return {
            "ok": False,
            "fallback": True,
            "error": "pass-cli does not expose passkey signing yet; falling back to browser WebAuthn",
        }
    if kind == "list_vaults":
        try:
            return {"ok": True, "data": run_pass_cli(["vault", "list", "--output", "json"], pass_cli)}
        except Exception as exc:
            return {"ok": False, "error": str(exc)}
    if kind == "totp":
        share_id = msg.get("share_id", "")
        item_id = msg.get("item_id", "")
        if not share_id or not item_id:
            return {"ok": False, "error": "share_id and item_id are required"}
        try:
            return {
                "ok": True,
                "data": run_pass_cli(
                    ["item", "totp", "--share-id", share_id, "--item-id", item_id, "--output", "json"],
                    pass_cli,
                ),
            }
        except Exception as exc:
            return {"ok": False, "error": str(exc)}
    return {"ok": False, "error": f"unsupported message type: {kind}"}


def main() -> int:
    while True:
        msg = read_message()
        if msg is None:
            break
        write_message(handle_message(msg))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
