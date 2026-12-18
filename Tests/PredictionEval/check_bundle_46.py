"""Smoke test the packaged supervisor without launching AppKit or using the user's home."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import tempfile
import time
import uuid


def check_model(app, home, source, expected_hash):
    digest = hashlib.sha256()
    with source.open("rb") as stream:
        for block in iter(lambda: stream.read(1048576), b""):
            digest.update(block)
    if digest.hexdigest() != expected_hash:
        raise ValueError("Unexpected weights")
    model = source.name.removesuffix("-q4_k_m.gguf")
    directory = home / "Library/Application Support/Keyboop-ru.keyboop.app.stage46/prediction-models"
    directory.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cp", "-c", str(source), str(directory / source.name)], check=True)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    key, alias = str(uuid.uuid4()), str(uuid.uuid4())
    args = [app / "Contents/MacOS/Keyboop", "--prediction-server-supervisor",
            "prediction", model, str(port), alias]
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), LLAMA_API_KEY=key)
    with subprocess.Popen(args, stdin=subprocess.PIPE, env=env) as proc:
        try:
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    raise RuntimeError(f"Supervisor exited early with {proc.returncode}")
                try:
                    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=3)
                    conn.request("GET", "/v1/models", headers={"Authorization": "Bearer " + key})
                    response = conn.getresponse()
                    body = response.read()
                    if response.status == 200 and alias in [m["id"] for m in json.loads(body)["data"]]:
                        break
                except OSError:
                    pass
                finally:
                    conn.close()
                time.sleep(0.25)
            else:
                raise TimeoutError("Did not receive the expected model alias")
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
            try:
                payload = json.dumps(dict(prompt="Доброе ", n_predict=5, temperature=0, stream=False))
                conn.request("POST", "/completion", payload, {"Authorization": "Bearer " + key,
                                                             "Content-Type": "application/json"})
                response = conn.getresponse()
                if response.status != 200 or not json.loads(response.read())["content"].strip():
                    raise RuntimeError("No generated content")
            finally:
                conn.close()
        finally:
            proc.stdin.close()
            proc.wait(timeout=15)
    print(model, "packaged supervisor, authenticated alias, completion and EOF shutdown passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--weights", type=Path, default=Path("/tmp/keyboop-eval-models"))
    args = parser.parse_args()
    plist = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
    if plist["CFBundleIdentifier"] != "ru.keyboop.app.stage46":
        raise ValueError("Stage 4.6 pilot bundle required")
    if (plist["CFBundleVersion"], plist["CFBundleShortVersionString"]) != ("0.6.4", "0.6.4"):
        raise ValueError("Expected Keyboop Pilot 0.6.4")
    if plist.get("CFBundleDisplayName") != "Keyboop Pilot" or plist.get("SUFeedURL"):
        raise ValueError("Expected the isolated pilot name and no release feed")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(args.app)], check=True)
    if not (args.app / "Contents/Helpers/llama/llama-server").is_file():
        raise ValueError("Bundled llama-server required")
    with tempfile.TemporaryDirectory() as root:
        for tag, digest in [
            ("0.6", "218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492"),
            ("1.7", "97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"),
        ]:
            check_model(args.app, Path(root), args.weights / f"qwen3-{tag}b-base-q4_k_m.gguf", digest)
