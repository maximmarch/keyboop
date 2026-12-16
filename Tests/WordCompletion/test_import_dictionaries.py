#!/usr/bin/env python3
"""TDD tests for tools/import-prediction-dictionaries.py weighted dictionary import."""
import gzip
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[2]
IMPORTER_PATH = REPO_ROOT / "tools" / "import-prediction-dictionaries.py"
PHRASES_PATH = REPO_ROOT / "tools" / "next-word-phrases.json"

spec = importlib.util.spec_from_file_location("import_prediction_dictionaries", IMPORTER_PATH)
importer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(importer)


def write_gz(path: Path, lines: list[str]) -> None:
    with gzip.open(path, "wt", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")


class WeightedImportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.source = self.root / "src"
        self.source.mkdir()

        (self.source / "ru_50k.txt").write_text(
            "привет 500\nспасибо 400\nдороги 100\n", encoding="utf-8"
        )
        (self.source / "en_50k.txt").write_text(
            "hello 500\nthanks 400\n", encoding="utf-8"
        )
        write_gz(
            self.source / "ru_bigrams.txt.gz",
            [
                # Confident leader with >5 raw rows (including invalid 1-char & repeat word)
                "добрый день 80",
                "добрый вечер 15",
                "добрый путь 10",
                "добрый совет 8",
                "добрый человек 7",
                "добрый друг 5",
                "добрый я 4",
                "добрый добрый 3",
                # Exact tie
                "выбрать режим 50",
                "выбрать вариант 50",
                # Single published row (missing 2nd-place data -> margin must be absent!)
                "качественные дороги 40",
                # Conflict with 2-word context "за обратную"
                "обратную реакцию 60",
                "обратную сторону 40",
                # Below min_one threshold (should be dropped when min_one=25)
                "редкое слово 5",
            ],
        )
        write_gz(
            self.source / "ru_trigrams.txt.gz",
            [
                # Corpus backs manual phrase "за обратную" -> "связь" with real freq 90
                "за обратную связь 90",
                "за обратную сторону 10",
                # Corpus has "буду на" without manual word "связи"
                "буду на месте 45",
                "буду на работе 30",
            ],
        )
        write_gz(
            self.source / "en_bigrams.txt.gz",
            [
                "thank you 100",
                "thank goodness 20",
            ],
        )
        write_gz(
            self.source / "en_trigrams.txt.gz",
            [
                "in order to 80",
                "in order that 20",
            ],
        )

    def tearDown(self):
        self.tmp.cleanup()

    def test_pinned_sources_documented(self):
        self.assertTrue(hasattr(importer, "PINNED_SOURCES"))
        self.assertEqual(set(importer.PINNED_SOURCES.keys()), set(importer.CHECKSUMS.keys()))
        for name, meta in importer.PINNED_SOURCES.items():
            self.assertEqual(meta["sha256"], importer.CHECKSUMS[name])
            self.assertTrue(meta["url"].startswith("https://"))

    def test_cli_rejects_unverified_checksums(self):
        out = self.root / "out-cli"
        out.mkdir()
        proc = subprocess.run(
            [sys.executable, str(IMPORTER_PATH), str(self.source), str(out)],
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Unexpected source version", proc.stderr)

    def test_weighted_import_semantics_and_determinism(self):
        out1 = self.root / "out1"
        out2 = self.root / "out2"
        out1.mkdir()
        out2.mkdir()

        importer.import_dictionaries(self.source, out1, verify_checksums=False)
        importer.import_dictionaries(self.source, out2, verify_checksums=False)

        # Byte-for-byte determinism across repeated runs
        for filename in [
            "word_frequencies.json",
            "next_words.json",
            "infill_words.json",
            "next_words_weighted.json",
        ]:
            bytes1 = (out1 / filename).read_bytes()
            bytes2 = (out2 / filename).read_bytes()
            self.assertEqual(
                hashlib.sha256(bytes1).hexdigest(),
                hashlib.sha256(bytes2).hexdigest(),
                f"Non-deterministic output for {filename}",
            )

        weighted = json.loads((out1 / "next_words_weighted.json").read_text(encoding="utf-8"))
        self.assertEqual(weighted["version"], 1)
        self.assertEqual(weighted["maxCandidates"], 5)
        self.assertEqual(weighted["sharesNote"], "published_combinations_only")

        one = weighted["one"]
        two = weighted["two"]

        # Confident leader truncated to top 5; total & observed reflect ALL 8 raw rows (sum 132)
        dobry = one["добрый"]
        self.assertEqual(dobry["total"], 132)
        self.assertEqual(dobry["observed"], 8)
        self.assertEqual(dobry["margin"], 65)
        self.assertEqual(len(dobry["candidates"]), 5)
        self.assertEqual(
            [(c["word"], c["freq"], c.get("manual", False)) for c in dobry["candidates"]],
            [
                ("день", 80, False),
                ("вечер", 15, False),
                ("путь", 10, False),
                ("совет", 8, False),
                ("человек", 7, False),
            ],
        )

        # Exact tie: deterministic alphabetical tie-breaking, margin == 0
        tie = one["выбрать"]
        self.assertEqual(tie["total"], 100)
        self.assertEqual(tie["observed"], 2)
        self.assertEqual(tie["margin"], 0)
        self.assertEqual([c["word"] for c in tie["candidates"]], ["вариант", "режим"])

        # Missing 2nd-place data: observed == 1, NO margin field!
        single = one["качественные"]
        self.assertEqual(single["total"], 40)
        self.assertEqual(single["observed"], 1)
        self.assertNotIn("margin", single)
        self.assertEqual(single["candidates"], [{"word": "дороги", "freq": 40}])

        # Below minimum threshold excluded
        self.assertNotIn("редкое", one)

        # Conflict between 1-word and 2-word preserved cleanly
        self.assertEqual(one["обратную"]["candidates"][0]["word"], "реакцию")
        self.assertEqual(two["за обратную"]["candidates"][0]["word"], "связь")
        self.assertEqual(two["за обратную"]["candidates"][0]["freq"], 90)
        self.assertTrue(two["за обратную"]["candidates"][0]["manual"])
        self.assertEqual(two["за обратную"]["margin"], 80)

        # Manual-only phrase from tools/next-word-phrases.json: NO synthetic freq!
        manual_only = two["отправлю на"]
        self.assertEqual(manual_only["total"], 0)
        self.assertEqual(manual_only["observed"], 0)
        self.assertNotIn("margin", manual_only)
        self.assertEqual(manual_only["candidates"], [{"word": "согласование", "manual": True}])
        self.assertNotIn("freq", manual_only["candidates"][0])

        # Manual phrase merged onto corpus key where manual word wasn't in corpus:
        # manual word first with NO freq, corpus competitors preserved with real freqs & total!
        merged = two["буду на"]
        self.assertEqual(merged["total"], 75)
        self.assertEqual(merged["observed"], 2)
        self.assertEqual(merged["margin"], 15)
        self.assertEqual(
            merged["candidates"],
            [
                {"word": "связи", "manual": True},
                {"word": "месте", "freq": 45},
                {"word": "работе", "freq": 30},
            ],
        )

        # All manual phrases from tools/next-word-phrases.json are preserved
        phrases = json.loads(PHRASES_PATH.read_text(encoding="utf-8"))
        for bucket in ("one", "two"):
            for ctx, expected_word in phrases[bucket].items():
                self.assertIn(ctx, weighted[bucket])
                first = weighted[bucket][ctx]["candidates"][0]
                self.assertEqual(first["word"], expected_word)
                self.assertTrue(first["manual"])


if __name__ == "__main__":
    unittest.main()
