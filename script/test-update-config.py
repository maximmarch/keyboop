#!/usr/bin/env python3
import base64
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("configure-updates.py")
FEED = "https://example.org/releases/appcast.xml"
PUBLIC_KEY = base64.b64encode(bytes(32)).decode("ascii")
RELEASE = {"KEYBOOP_RELEASE": "1", "KEYBOOP_SIGN_ID": "Developer ID Application: Example"}


class UpdateConfigurationTests(unittest.TestCase):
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

    def test_invalid_inputs(self):
        for env in ({"KEYBOOP_RELEASE": "1"}, {**RELEASE, "KEYBOOP_SIGN_ID": "-"},
                    {"KEYBOOP_FEED_URL": FEED, "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": FEED}, {**RELEASE, "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": "http://example.org", "KEYBOOP_PUBLIC_ED_KEY": PUBLIC_KEY},
                    {**RELEASE, "KEYBOOP_FEED_URL": FEED, "KEYBOOP_PUBLIC_ED_KEY": "eA=="}):
            with self.subTest(env=env):
                self.configure(env, False)


if __name__ == "__main__":
    unittest.main()
