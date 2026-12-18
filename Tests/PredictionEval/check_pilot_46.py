"""Local RU regression with the same weights for all policies. Never treats dev as blind."""
import argparse
import hashlib
import json
from pathlib import Path

import run_stage45_eval as eval45


def check_positions(summary):
    if summary["positives"] != 480 or summary["negativesForbid"] != 44 or summary["top1Exact"] <= 0:
        raise ValueError("Missing RU development examples or no exact hits")
    if summary["extraShowsForbid"] or summary["forbidModelQueries"]:
        raise ValueError("Forbidden suggestion or model query in RU development results")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bench", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--port", type=int, default=18746)
    parser.add_argument("--policy", choices=("legacy-model", "unified", "hybrid-s2comp-s4next"))
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    data = json.loads(eval45.V2_CAL.with_name("dev.json").read_text())
    assert not data["sealed"] and data["split"] == "dev"
    data["positions"] = [p for p in data["positions"] if p["language"] == "ru"]
    data["passages"] = []
    positions = args.out / "positions.json"
    positions.write_text(json.dumps(data, ensure_ascii=False))
    replay = json.loads(eval45.V2_CAL.with_name("dev.json").read_text())
    replay["positions"] = []
    replay["passages"] = [p for p in replay["passages"] if p["language"] == "ru"
                          and p["sequence_id"].endswith("-01")]
    assert len(replay["passages"]) == 4
    passages = args.out / "passages.json"
    passages.write_text(json.dumps(replay, ensure_ascii=False))
    for tag, path, sha in [
        ("1.7", eval45.DEFAULT_QWEN17, "97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"),
        ("0.6", eval45.DEFAULT_QWEN06, "218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492")
    ]:
        with open(path, "rb") as weights:
            digest = hashlib.sha256()
            for chunk in iter(lambda: weights.read(1048576), b""):
                digest.update(chunk)
            if digest.hexdigest() != sha:
                raise ValueError("Unrecognized weights")
        with eval45.IsolatedLlamaServer(eval45.DEFAULT_SERVER, path, args.port) as server:
            for fixture, speed in [(positions, "ideal"), (passages, "120")]:
                for policy in ("legacy-model", "unified", "hybrid-s2comp-s4next"):
                    if args.policy and policy != args.policy:
                        continue
                    out = args.out / f"{tag}-{policy}-{speed}.json"
                    result = eval45.run_bench_cached(args.bench, fixture, out, policy=policy, speed=speed,
                                                    port=server.port, api_key=server.api_key, extra_args=["--pilot-safety"],
                                                    model_id=f"qwen3-{tag}b-base", force=True)
                    if speed == "ideal":
                        check_positions(next(s for s in result["stratified"] if s["group"] == "all"))
                        for task in ("completion", "next_word"):
                            rows = [r for r in result["positions"] if r["task"] == task and r.get("autoShown")]
                            print(tag, policy, task, sum(r["top1Exact"] for r in rows), "/", len(rows), flush=True)
                    else:
                        print(tag, policy, result["passageSummaries"][0], flush=True)


if __name__ == "__main__":
    main()
