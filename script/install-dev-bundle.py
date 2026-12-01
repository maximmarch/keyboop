#!/usr/bin/env python3
"""Install a verified dev bundle into its own macOS application slot."""
import ctypes
import fcntl
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time

DEV_ID = "ru.keyboop.app.dev"
PROJECT = Path(__file__).resolve().parents[1]
RENAME_SWAP = 2
RENAME_EXCL = 4


def require_dev(bundle):
    if bundle.is_symlink() or not bundle.is_dir():
        raise ValueError(f"Ожидался каталог dev-сборки: {bundle}")
    with (bundle / "Contents/Info.plist").open("rb") as file:
        if plistlib.load(file).get("CFBundleIdentifier") != DEV_ID:
            raise ValueError(f"В каталоге находится другое приложение: {bundle}")


def verify(bundle):
    require_dev(bundle)
    arches = subprocess.check_output(["lipo", "-archs", bundle / "Contents/MacOS/Keyboop"], text=True).split()
    mode = "universal" if "x86_64" in arches else "arm64"
    subprocess.run(["bash", PROJECT / "script/check-app-bundle.sh", bundle, mode], check=True)


def rename(src, dst, flags):
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(os.fsencode(src), os.fsencode(dst), flags) != 0:
        number = ctypes.get_errno()
        raise OSError(number, os.strerror(number), str(dst))


def quit_installed(bundle):
    # Request a normal AppKit termination only for this bundle URL.
    script = """ObjC.import('AppKit');
function run(argv) {
    const apps = $.NSWorkspace.sharedWorkspace.runningApplications;
    for (let i = 0; i < apps.count; i++) {
        const app = apps.objectAtIndex(i);
        if (app.bundleURL && ObjC.unwrap(app.bundleURL.path.stringByResolvingSymlinksInPath) === argv[0]) {
            app.terminate;
        }
    }
}"""
    subprocess.run(["osascript", "-l", "JavaScript", "-e", script, str(bundle.resolve())], check=True)
    expected = os.fsencode((bundle / "Contents/MacOS/Keyboop").resolve())
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    for _ in range(40):
        found = subprocess.run(["pgrep", "-x", "Keyboop"], capture_output=True, text=True)
        if found.returncode not in (0, 1) or found.stderr.strip():
            raise RuntimeError("Не удалось проверить работающие процессы Keyboop.")
        active = False
        for pid in map(int, found.stdout.split()):
            buf = ctypes.create_string_buffer(4096)
            if libproc.proc_pidpath(pid, buf, len(buf)) <= 0:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    continue
                raise RuntimeError("Не удалось определить путь работающего процесса Keyboop.")
            if os.path.realpath(buf.value) == expected:
                active = True
        if not active:
            return
        time.sleep(0.25)
    raise RuntimeError("Dev-копия или её помощник ещё работает. Исходная установка сохранена.")


def launch(bundle):
    subprocess.run(["open", "-n", bundle], check=True)


def install(source, directory):
    destination = directory / "Keyboop Dev.app"
    verify(source)
    lock = os.open(directory / ".keyboop-dev-install.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock, "r+") as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        existed = os.path.lexists(destination)
        if existed:
            require_dev(destination)
        stage = Path(tempfile.mkdtemp(prefix=".keyboop-dev-", dir=directory))
        peer = stage / "Keyboop Dev.app"
        remove_stage = True
        try:
            subprocess.run(["ditto", source, peer], check=True)
            verify(peer)
            if existed:
                quit_installed(destination)
                require_dev(destination)
            # Once swapped, the stage holds the previous bundle until verification and Launch Services succeed.
            remove_stage = False
            rename(peer, destination, RENAME_SWAP if existed else RENAME_EXCL)
            try:
                verify(destination)
                launch(destination)
            except BaseException:
                if existed:
                    rename(peer, destination, RENAME_SWAP)
                else:
                    rename(destination, peer, RENAME_EXCL)
                remove_stage = True
                if existed:
                    try:
                        launch(destination)
                    except Exception as error:
                        print(f"Предыдущая dev-сборка восстановлена. Запуск не удался: {error}", file=sys.stderr)
                raise
            remove_stage = True
        finally:
            if remove_stage:
                shutil.rmtree(stage)
            else:
                print(f"Предыдущая копия сохранена для восстановления в {stage}", file=sys.stderr)
    return destination


def publish_build(staged, destination):
    # Build and sign in a private sibling directory; swap only complete bundles.
    if destination.is_symlink() or staged.parent.parent != destination.parent:
        raise ValueError("Invalid build destination")
    if destination.exists():
        with (destination / "Contents/Info.plist").open("rb") as file:
            if plistlib.load(file).get("CFBundleIdentifier") not in (DEV_ID, "ru.keyboop.app"):
                raise ValueError(f"В каталоге находится другое приложение: {destination}")
        rename(staged, destination, RENAME_SWAP)
    else:
        rename(staged, destination, RENAME_EXCL)


if __name__ == "__main__" and sys.argv[1:2] == ["--publish-build"]:
    if len(sys.argv) != 4:
        sys.exit("Usage: --publish-build STAGED DESTINATION")
    publish_build(Path(sys.argv[2]), Path(sys.argv[3]))
elif __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: install-dev-bundle.py /path/to/Keyboop.app")
    print(f"Установлена dev-сборка: {install(Path(sys.argv[1]), Path('/Applications'))}")
