#!/usr/bin/env python3
"""Tests for the WebExtension native messaging host framing and handlers."""
import io
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "native-host"))
import coccinel_pass_host as host  # noqa: E402

FAKE_CLI = os.path.join(os.path.dirname(__file__), "bin", "fake-pass-cli")


def round_trip(msg: dict) -> dict:
    buf = io.BytesIO()
    host.write_message(msg, buf)
    buf.seek(0)
    raw = buf.read()
    (length,) = struct.unpack("<I", raw[:4])
    assert length == len(raw) - 4
    buf.seek(0)
    return host.read_message(buf)


assert round_trip({"type": "ping"}) == {"type": "ping"}
assert host.handle_message({"type": "ping"})["ok"] is True

wa = host.handle_message({"type": "webauthn_get"})
assert wa["ok"] is False and wa["fallback"] is True

vaults = host.handle_message({"type": "list_vaults"}, FAKE_CLI)
assert vaults["ok"] is True and vaults["data"]["vaults"][0]["share_id"] == "s1"

totp = host.handle_message({"type": "totp", "share_id": "s1", "item_id": "login-1"}, FAKE_CLI)
assert totp["ok"] is True and totp["data"]["totp"] == "123456"

bad = host.handle_message({"type": "unknown"})
assert bad["ok"] is False

print("ALL coccinel-proton-pass native host tests passed!")
