#!/usr/bin/env python3
"""Replay a synthetic JSON corpus using the actual Swift pipeline and installed Qwen model."""
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def run():
    source = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "scripts/autocomplete_eval_cases.json"
    app = Path(os.getenv("ORRA_APP", "/Applications/Orra/Orra.app"))
    if not app.exists():
        app = ROOT / "dist/Orra.app"
    os.chdir(ROOT)
    subprocess.run(["swift", "build", "--target", "OrraCore"], check=True, stdout=sys.stderr)
    build = Path(subprocess.check_output(["swift", "build", "--show-bin-path"], text=True).strip())
    with tempfile.TemporaryDirectory() as tmp:
        bundle = Path(tmp) / "Eval.app/Contents"
        exe = bundle / "MacOS/Eval"
        exe.parent.mkdir(parents=True)
        (bundle / "Resources").mkdir()
        shutil.copyfile(app / "Contents/Resources/Engines.plist", bundle / "Resources/Engines.plist")
        subprocess.run(["swiftc", "-parse-as-library", "-I", str(build), "-L", str(build), "-lOrraCore",
                        "Sources/OrraMac/Autocomplete/WordCompletion.swift", "scripts/eval_autocomplete.swift",
                        "-o", str(exe)], check=True)
        results = subprocess.check_output([str(exe), str(source)], text=True)
    rows = [json.loads(line) for line in results.splitlines()]
    if not any(r.get("suggestion") for r in rows):
        raise SystemExit("No suggestions returned. Verify the signed helper and installed model.")
    elapsed = [r["ms"] for r in rows[1:] if r.get("suggestion")]
    if elapsed:
        print(f"Median warm provider + postprocessing: {statistics.median(elapsed)} ms. Excludes typing and UI.", file=sys.stderr)
    print(results, end="")
    checks = {item["id"]: item["expectedStart"] for item in json.loads(source.read_text()) if "expectedStart" in item}
    if checks:
        actual = {row["id"]: row.get("suggestion") for row in rows}
        misses = [key for key, target in checks.items() if key not in actual or (
            actual[key] is not None if target is None else not (actual[key] or "").startswith(target)
        )]
        print(f"Targeted starts or suppressions: {len(checks) - len(misses)}/{len(checks)}. "
              f"Review the other continuations manually.", file=sys.stderr)
        if misses:
            raise SystemExit("Check these cases: " + ", ".join(misses))


if __name__ == "__main__":
    run()
