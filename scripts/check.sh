#!/usr/bin/env bash
# Compare the release build with an independent integer reference.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
blood test --release
blood build --release -o "$tmp/brc"
./scripts/generate.sh 250000 "$tmp/test.txt"
BLOOD_THREADS=8 "$tmp/brc" "$tmp/test.txt" > "$tmp/actual"
(cd "$tmp" && ln -s test.txt measurements.txt && BLOOD_THREADS=8 ./brc > default.out)
cmp "$tmp/actual" "$tmp/default.out"
python3 - "$tmp" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
stations = {}
for row in (root / "test.txt").read_text(encoding="utf-8").splitlines():
    name, temp = row.split(";")
    stations.setdefault(name, []).append(int(temp.replace(".", "")))
expected = []
for name, values in sorted(stations.items()):
    mean = (2 * sum(values) + len(values)) // (2 * len(values))
    expected.append(f"{name};{min(values)/10:.1f};{mean/10:.1f};{max(values)/10:.1f}")
if expected != (root / "actual").read_text(encoding="utf-8").splitlines():
    sys.exit("Output differs from the reference")
print(f"Verified {len(expected)} stations")
PY
