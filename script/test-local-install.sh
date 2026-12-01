#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import importlib.util
from pathlib import Path
import plistlib
import tempfile
from unittest import mock

spec = importlib.util.spec_from_file_location("installer", "script/install-dev-bundle.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)

def fixture(path, bundle_id, marker):
    (path / "Contents").mkdir(parents=True)
    (path / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id}))
    (path / "marker").write_text(marker)
    return path

with tempfile.TemporaryDirectory() as root:
    root = Path(root)
    target = root / "Applications"
    target.mkdir()
    release = fixture(target / "Keyboop.app", "ru.keyboop.app", "release")
    source = fixture(root / "candidate.app", installer.DEV_ID, "first")
    dev = target / "Keyboop Dev.app"
    with mock.patch.object(installer, "verify", side_effect=installer.require_dev), \
         mock.patch.object(installer, "quit_installed") as quit_app, \
         mock.patch.object(installer, "launch") as launch:
        assert installer.install(source, target) == dev and (dev / "marker").read_text() == "first"
        quit_app.assert_not_called()
        (source / "marker").write_text("second")
        launch.side_effect = [OSError("launch failure"), None]
        try:
            installer.install(source, target)
        except OSError:
            pass
        else:
            raise AssertionError("launch failure accepted")
        assert (dev / "marker").read_text() == "first"
        assert (release / "marker").read_text() == "release"
        quit_app.assert_called_once_with(dev)
        launch.side_effect = None
        installer.install(source, target)
        assert (dev / "marker").read_text() == "second"
        (dev / "Contents/Info.plist").write_bytes((release / "Contents/Info.plist").read_bytes())
        try:
            installer.install(source, target)
        except ValueError:
            pass
        else:
            raise AssertionError("foreign destination accepted")
        assert (dev / "marker").read_text() == "second"
        assert (release / "marker").read_text() == "release"
    stage = root / "stage"
    stage.mkdir()
    artifact = fixture(stage / "candidate.app", installer.DEV_ID, "candidate")
    fixed = root / "fixed.app"
    installer.publish_build(artifact, fixed)
    assert (fixed / "marker").read_text() == "candidate"
    newer = fixture(artifact, installer.DEV_ID, "newer")
    with mock.patch.object(installer, "rename", side_effect=OSError("swap failed")):
        try:
            installer.publish_build(newer, fixed)
        except OSError:
            pass
        else:
            raise AssertionError("swap failure ignored")
    assert (fixed / "marker").read_text() == "candidate"
    installer.publish_build(newer, fixed)
    assert (fixed / "marker").read_text() == "newer"
    assert (artifact / "marker").read_text() == "candidate"
print("PASS failed build publication preserves previous bundle")
print("PASS isolated development install, replacement, rollback and production protection")
PY

# Native build tools can print non-UTF-8 diagnostics after the fresh bundle path.
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/script" "$fixture/Fresh Dev.app"
cp install-local.sh "$fixture/"
cat > "$fixture/build-app.sh" <<'BUILD'
printf 'Fresh development bundle: %s/Fresh Dev.app\n' "$PWD"
printf '\377\n'
BUILD
cat > "$fixture/script/install-dev-bundle.py" <<'CHECK'
from pathlib import Path
import sys
assert Path(sys.argv[1]).resolve() == (Path.cwd() / "Fresh Dev.app").resolve()
CHECK
LC_ALL=en_US.UTF-8 bash "$fixture/install-local.sh" > "$fixture/output"
echo "PASS fresh bundle path from native build output"
