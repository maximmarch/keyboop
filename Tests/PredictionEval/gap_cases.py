#!/usr/bin/env python3
"""Mask interior words in the repository's existing synthetic evaluation sentences."""
import argparse
import json
from pathlib import Path
import re


HERE = Path(__file__).resolve().parent
SETS = {
    "holdouts": [HERE / "completion_holdout.json", HERE / "model_holdout.json"],
    "completion": [HERE / "completion_traces.json"],
    "pipeline": [HERE.parents[1] / "Sources/Keyboop/Resources/prediction_benchmark.json",
                 HERE / "pipeline_traces.json"],
}


def key(left, right):
    return tuple(" ".join(text.lower().split()).strip(".,!?") for text in (left, right))


def cases(name):
    fixtures = [row for file in ("gap_holdout", "infill_traces")
                for row in json.loads((HERE / (file + ".json")).read_text(encoding="utf-8"))]
    inputs = {key(row["text"].split("|")[0], row["rightText"]) for row in fixtures}
    sentences = {key(row["text"].replace("|", " ") + " " + row["rightText"], "") for row in fixtures}
    # Visit earlier sets first so that a repeated context is scored only once across the three runs.
    for group, paths in SETS.items():
        for path in paths:
            for row in json.loads(path.read_text(encoding="utf-8")):
                if row.get("expectation") == "hide" or row.get("historyOnly") or row.get("rightText"):
                    continue
                text = row["text"].replace("|", "")
                sentence = key(text, "")
                if sentence in sentences:
                    continue
                sentences.add(sentence)
                for match in re.finditer(r"(?<= )[a-zа-яё]+(?= [A-Za-zА-Яа-яЁё])", text):
                    left, right = text[:match.start()], text[match.end() + 1:]
                    if not left.strip() or not re.fullmatch("[A-Za-zА-Яа-яЁё]+", left.split()[-1]):
                        continue
                    context = key(left, right)
                    if context in inputs:
                        continue
                    inputs.add(context)
                    if group == name:
                        yield {"id": row["id"] + "-" + str(match.start()),
                               "group": "en-gap" if match.group().isascii() else "ru-gap",
                               "text": left + "|" + match.group(), "rightText": right}
        if group == name:
            return


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("set", choices=SETS)
    print(json.dumps(list(cases(parser.parse_args().set)), ensure_ascii=False))
