#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/keyboop-morphology-tests.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

# 1. Verify OpenCorpora rev 417150 XML extractor mode (pinned revision check + parsing + Swift load compatibility).
cat > "$test_dir/sample_417150.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<dictionary version="0.92" revision="417150">
  <lemmata>
    <lemma id="1" rev="1">
      <l t="сталь"><g v="NOUN"/><g v="inan"/><g v="femn"/></l>
      <f t="сталь"><g v="sing"/><g v="nomn"/></f>
      <f t="стали"><g v="sing"/><g v="gent"/></f>
      <f t="стали"><g v="sing"/><g v="datv"/></f>
      <f t="стали"><g v="sing"/><g v="loct"/></f>
    </lemma>
    <lemma id="2" rev="2">
      <l t="стать"><g v="VERB"/><g v="perf"/><g v="intr"/></l>
      <f t="стали"><g v="plur"/><g v="past"/><g v="indc"/></f>
    </lemma>
    <lemma id="3" rev="3">
      <l t="иванов"><g v="NOUN"/><g v="anim"/><g v="masc"/><g v="Surn"/></l>
      <f t="иванов"><g v="sing"/><g v="nomn"/></f>
    </lemma>
  </lemmata>
</dictionary>
XML

cat > "$test_dir/sample_wrong_rev.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<dictionary version="0.92" revision="999999"><lemmata/></dictionary>
XML

python3 tools/build-morphology-index.py --source opencorpora-xml --xml "$test_dir/sample_417150.xml" --output "$test_dir/xml_morph.json" >/dev/null
if python3 tools/build-morphology-index.py --source opencorpora-xml --xml "$test_dir/sample_wrong_rev.xml" --output "$test_dir/bad.json" >/dev/null 2>&1; then
  echo "FAIL: OpenCorpora XML mode accepted wrong revision" >&2
  exit 1
fi
python3 - "$test_dir/xml_morph.json" <<'PY'
import json, sys
d = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert d["version"] == 1
assert d["openCorporaRevision"] == "417150"
assert d["source"] == "opencorpora-417150-xml"
entries = {line.split("\t")[0]: line.split("\t")[1].split(",") for line in d["entries"].split("\n") if line}
assert "стали" in entries and len(entries["стали"]) == 2, f"Expected 2 parses for стали, got {entries.get('стали')}"
assert "иванов" in entries
# Verify Surn tag set FLAG_PROPER (bit 24)
tbits = d["tagBits"]
tmask = (1 << tbits) - 1
code = int(entries["иванов"][0], 36)
tag = d["tags"][code & tmask]
assert (tag >> 23) & 0x2, "Expected FLAG_PROPER on Surn lemma from OpenCorpora XML"
PY

# 2. Compile and run Swift RussianMorphology TDD suite + performance measurements.
swiftc -O -swift-version 5 -module-cache-path "$test_dir/modules" \
  Sources/Keyboop/RussianMorphology.swift \
  Tests/RussianMorphology/main.swift \
  -o "$test_dir/tests"

KEYBOOP_DATA_DIR="$PWD/Sources/Keyboop/Resources" "$test_dir/tests"
