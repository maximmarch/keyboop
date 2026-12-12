#!/usr/bin/env python3
"""Validate the build's updater configuration and write an optional signed feed."""
import argparse
import base64
import binascii
import ipaddress
import os
from pathlib import Path
import plistlib
import re
from urllib.parse import urlsplit


def update_configuration(env):
    release = env.get("KEYBOOP_RELEASE") == "1"
    if release and env.get("KEYBOOP_SIGN_ID", "").strip() in ("", "-"):
        raise ValueError("KEYBOOP_RELEASE=1 requires KEYBOOP_SIGN_ID for a Developer ID Application identity")
    feed = env.get("KEYBOOP_FEED_URL", "")
    key = env.get("KEYBOOP_PUBLIC_ED_KEY", "")
    if not feed and not key:
        return {}
    if not release or not feed or not key:
        raise ValueError("Supply KEYBOOP_FEED_URL and KEYBOOP_PUBLIC_ED_KEY together in a release build")
    try:
        url = urlsplit(feed)
        port = url.port  # urlsplit defers numeric and range validation until this access.
        # Older system Python versions also accept "+443", non-ASCII digits,
        # or extra characters after an IPv6 literal. Match UpdaterController.
        if not re.fullmatch(r"(?:\[[a-fA-F0-9:.]+\]|[^\[\]:@%\\]+)(?::[0-9]+)?", url.netloc):
            raise ValueError
        if url.netloc.startswith("["):
            ipaddress.IPv6Address(url.hostname)
    except ValueError:
        raise ValueError("KEYBOOP_FEED_URL must have a valid host and port") from None
    if (url.scheme != "https" or not url.hostname or url.username is not None or "#" in feed
            or port == 0 or any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in feed)):
        raise ValueError("KEYBOOP_FEED_URL must be an absolute HTTPS URL without credentials or fragments")
    try:
        decoded = base64.b64decode(key, validate=True)
    except (ValueError, binascii.Error):
        decoded = b""
    if len(decoded) != 32:
        raise ValueError("KEYBOOP_PUBLIC_ED_KEY must encode a 32-byte public Ed25519 key in base64")
    return {"SUFeedURL": feed, "SUPublicEDKey": key}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("plist", type=Path, nargs="?")
    args = parser.parse_args()
    try:
        values = update_configuration(os.environ)
    except ValueError as error:
        parser.error(str(error))
    if args.plist:
        with args.plist.open("rb") as source:
            plist = plistlib.load(source)
        for field in ("SUFeedURL", "SUPublicEDKey"):
            plist.pop(field, None)
        plist.update(values)
        with args.plist.open("wb") as destination:
            plistlib.dump(plist, destination, sort_keys=False)
