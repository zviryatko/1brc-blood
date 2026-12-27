#!/usr/bin/env bash
# Run from the project directory after building the release executable.
set -euo pipefail
usage() {
    echo "Usage: $0 [--warm-fs | --huge=always|within_size|never|advise] [input]"
}

warm_fs=false
huge=
case ${1:-} in
    --warm-fs) warm_fs=true; shift ;;
    --huge=always|--huge=within_size|--huge=never|--huge=advise)
        huge=${1#*=}
        shift ;;
    --help|-h) usage; exit 0 ;;
esac
if (( $# > 1 )) || [[ ${1:-} == --* ]]; then usage >&2; exit 2; fi
input=${1:-measurements.txt}
[[ -f $input && -r $input ]] || { echo "Cannot read input file: $input" >&2; exit 1; }
if [[ -x .tools/hyperfine ]]; then export PATH="$PWD/.tools:$PATH"; fi
command -v hyperfine >/dev/null || { echo "Install hyperfine first" >&2; exit 1; }
if $warm_fs; then
    command -v fincore >/dev/null || { echo "Install fincore (util-linux) first" >&2; exit 1; }
fi

ram=${RAMDISK:-/tmp}
if [[ -n $huge ]]; then
    # Use a fresh mount for each policy so it applies when the file is written.
    # Allow 64 MiB beyond the input for the binary, output and page rounding.
    size=$(( $(stat -Lc %s -- "$input") + 64 * 1024 * 1024 ))
    mountpoint=$(mktemp -d "$ram/brc-mount.XXXXXXXX")
    trap 'rmdir -- "$mountpoint"' EXIT
    echo "Private tmpfs: huge=$huge, size=$size bytes"
    unshare --user --map-root-user --mount --propagation private bash -ec '
        mount -t tmpfs -o "size=$1,huge=$2,nosuid,nodev" tmpfs "$3"
        export RAMDISK="$3"
        exec bash "$4" "$5"
    ' bash "$size" "$huge" "$mountpoint" "$0" "$input"
    exit 0
fi
if [[ $(stat -f -c %T "$ram") != tmpfs ]]; then
    echo "Set RAMDISK to an executable tmpfs with enough free space" >&2
    exit 1
fi
work=$(mktemp -d "$ram/brc.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp brc "$work/"
cmd='./brc'
if $warm_fs; then
    # Keep the original inode and its page cache across all executions.
    ln -s -- "$(realpath -e -- "$input")" "$work/measurements.txt"
    echo "Warming filesystem cache for $input"
    cat -- "$input" >/dev/null
else
    echo "Benchmarking a tmpfs copy of $input"
    cp -- "$input" "$work/measurements.txt"
fi
(
    cd "$work"
    export BLOOD_THREADS=8
    taskset -c 0-7 sh -c "$cmd" > warmup.out
    if $warm_fs; then
        read -r resident size < <(fincore -bnr -o RES,SIZE measurements.txt)
        echo "Resident bytes (page-rounded): $resident, file bytes: $size"
        if (( resident < size )); then
            echo "Input is only partially cached. Free more RAM and retry." >&2
            exit 1
        fi
    fi
    taskset -c 0-7 hyperfine --runs 5 --output ./result.out \
        --export-json timing.json "$cmd"
    cmp warmup.out result.out
    python3 - <<'PY'
import json
from statistics import mean
with open("timing.json") as f:
    times = json.load(f)["results"][0]["times"]
print("Wall-clock seconds:", *(f"{t:.6f}" for t in times))
print(f"Trimmed mean: {mean(sorted(times)[1:-1]):.6f} s")
PY
)
