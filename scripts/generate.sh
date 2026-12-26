#!/usr/bin/env bash
# Usage: ./scripts/generate.sh [rows] [output]
set -euo pipefail
rows=${1:-1000000000}
out=${2:-measurements.txt}
if (( $# > 2 )) || [[ ! $rows =~ ^[1-9][0-9]{0,9}$ ]] || (( rows > 1000000000 )); then
    echo "Expected 1 to 1000000000 rows and an optional output path" >&2
    exit 2
fi
if [[ -e "$out" || -L "$out" ]]; then
    echo "Refusing to overwrite $out" >&2
    exit 1
fi
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
partial=$(mktemp -- "$out.XXXXXX")
trap 'rm -- "$partial"; rm -r -- "$tmp"' EXIT
curl -fsSL --retry 3 https://raw.githubusercontent.com/gunnarmorling/1brc/db064194be375edc02d6dbcd21268ad40f7e2869/data/weather_stations.csv -o "$tmp/cities"
echo "a2f42044f541f4abed17d7e23dd63cbdac59ec5f3465a214c825ef92b046f6bc  $tmp/cities" | sha256sum -c -
"${CXX:-g++}" -std=c++17 -O3 "$src/generate.cpp" -o "$tmp/generate"
"$tmp/generate" "$rows" < "$tmp/cities" > "$partial"
ln -T -- "$partial" "$out"
printf 'Created %s rows in %s\n' "$rows" "$out"
