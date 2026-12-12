#!/usr/bin/env python3
import base64
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("configure-updates.py")
FEED = "https://example.org/releases/appcast.xml"
PUBLIC_KEY = base64.b64encode(bytes(32)).decode("ascii")
RELEASE = {"KEYBOOP_RELEASE": "1", "KEYBOOP_SIGN_ID": "Developer ID Application: Example"}


class UpdateConfigurationTests(unittest.TestCase):
    probe = None

    def configure(self, env, expected_success):
        base_env = {k: v for k, v in os.environ.items() if not k.startswith("KEYBOOP_")}
        with tempfile.TemporaryDirectory() as tmp:
            plist = Path(tmp) / "Info.plist"
            plist.write_bytes(plistlib.dumps({"SUFeedURL": "old", "SUPublicEDKey": "old", "CFBundleVersion": "1"}))
            result = subprocess.run([sys.executable, SCRIPT, plist], env={**base_env, **env}, capture_output=True)
            self.assertEqual(result.returncode == 0, expected_success, result.stderr)
            result_plist = plistlib.loads(plist.read_bytes())
            self.assertEqual(result_plist["CFBundleVersion"], "1")
            if not expected_success:
                self.assertEqual(result_plist["SUFeedURL"], "old")
            return result_plist

    def test_feed_disabled(self):
        for env in ({}, RELEASE):
            with self.subTest(env=env):
                self.assertEqual(self.configure(env, True), {"CFBundleVersion": "1"})

    def test_configured_release(self):
        plist = self.configure({**RELEASE, "KEYBOOP_FEED_URL": FEED, "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY}, True)
        self.assertEqual(plist["SUFeedURL"], FEED)
        self.assertEqual(plist["SUPublicEDKey"], PUBLIC_KEY)

    def test_feed_scheme_and_port(self):
        def check_feed(url, expected, key=PUBLIC_KEY):
            # The Sparkle suite supplies the CLI built from the app's real UpdaterController.
            if self.probe:
                with tempfile.TemporaryDirectory() as tmp:
                    contents = Path(tmp) / "Update.app" / "Contents"
                    binary = contents / "MacOS" / "update"
                    binary.parent.mkdir(parents=True)
                    shutil.copy2(self.probe, binary)
                    plist = {"CFBundleExecutable": "update", "SUFeedURL": url, "SUPublicEDKey": key}
                    (contents / "Info.plist").write_bytes(plistlib.dumps(plist))
                    result = subprocess.check_output([binary, "--check-feed"], text=True)
                    self.assertEqual(result.strip(), "enabled" if expected else "disabled")
            self.configure({**RELEASE, "KEYBOOP_FEED_URL": url, "KEYBOOP_PUBLIC_ED_KEY": key}, expected)

        for url in ("HTTPS://example.org/releases/appcast.xml", "https://example.org:1/a",
                    "https://[::1]:65535/appcast.xml", "https://example.org:0443/a%20b/feed?name=x:y",
                    "https://updates.example.org/releases?source=mac"):
            with self.subTest(url=url):
                check_feed(url, True)
        for host in ("example.org:", "example.org:bogus", "example.org:0", "example.org:65536",
                     "example.org:99999999999999999999999", "[::1]:-1", "user@example.org",
                     "example.org:+443", "example.org:１２３", "[::1]x:443", "[::1]x", "[x:y]:23",
                     "[127.0.0.1]:443", "%FF:443", "%:443", "example.org\\:443", "example.org:3:4"):
            with self.subTest(host=host):
                check_feed(f"https://{host}/appcast.xml", False)
        for url in ("http://example.org", "https://example.org/feed#frag", "https://example.org/a b"):
            with self.subTest(url=url):
                check_feed(url, False)
        check_feed(FEED, False, "eA==")

    def test_invalid_inputs(self):
        for env in ({"KEYBOOP_RELEASE": "1"}, {**RELEASE, "KEYBOOP_SIGN_ID": "-"},
                    {"KEYBOOP_FEED_URL": FEED, "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": FEED}, {**RELEASE, "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": "http://example.org", "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": FEED, "KEYBOOP_PUBLIC_ED_KEY": "eA=="}):
            with self.subTest(env=env):
                self.configure(env, False)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--probe"]:
        UpdateConfigurationTests.probe = sys.argv[2]
        del sys.argv[1:3]
    unittest.main()
