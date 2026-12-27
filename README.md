# One Billion Row Challenge in Blood

[main.blood](main.blood) processes **1 billion rows in 0.780 s** on tmpfs
with `huge=always`. The same run series measured **0.988 s** with
`huge=never`. Both use eight cores of a Ryzen 9 9950X3D and the same
15.42 GB synthetic file with 10,000 stations.

[Algorithm](#how-it-works) · [Benchmarks](#benchmarks) · [Challenge rules](https://1brc.dev/) · [Blood guide](https://github.com/anomalyco/blood/blob/dev/docs/guide/README.md)

## Build and run

The solver uses only the Blood standard library. Tested on Linux x86-64
with [Blood 0.0.24](https://github.com/anomalyco/blood/releases/tag/v0.0.24).

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood build --release -o brc
./scripts/generate.sh
./brc
```

Input is `station;temperature`. Output is `station;min;mean;max`, sorted by
station name. The generator writes one billion rows to `measurements.txt`
by default. The solver reads that file when called without arguments.
For a smaller run, use `./scripts/generate.sh 1000000 sample.txt` and
`BLOOD_THREADS=8 ./brc sample.txt`. Keep the file unchanged
while it is mapped. The parser assumes valid challenge input and can trap
on malformed rows. It accepts LF, CRLF and a final row without a newline.

## How it works

### Three cursors per worker

The program maps the file read-only. Each worker gets a chunk and splits it
into three ranges. Every cut moves forward to a line boundary. A cursor
stores the byte offset of the next row in its range.

In this 86-byte example, the cuts at 28 and 57 move to 30 and 58. Read
across the diagram for one pass through the loop, then down each column
to follow a cursor.

![Three cursors advance from bytes 0, 30 and 58 to 10, 40 and 67.](docs/three-cursors.png)

```blood
let a = read_row(data, mut left)
let b = read_row(data, mut middle)
let c = read_row(data, mut right)
add(mut table, data, a)
add(mut table, data, b)
add(mut table, data, c)
```

All three reads run on one thread. The CPU knows the three starting
addresses in advance, so it can work on one row while waiting for another
load. When one range ends, the worker finishes the others individually.

### Find the next row in one scan

The worker loads 32 bytes and uses SIMD to compare all positions with
`;` and then with the newline character. Each comparison produces a
32-bit mask with one bit per byte. Counting trailing zeros gives the first
matching position.

![The scan starts at Oslo. The first newline is at byte 9, so the next window starts at Rome at byte 10.](docs/overlapping-scans.png)

The first window contains semicolons at 4, 14 and 24 and newlines at 9,
19 and 29. Only the first of each matters for Oslo. The worker keeps
bytes 0–3 as the name and advances to byte 10. The next scan can start
while the CPU converts Oslo’s temperature. Windows overlap, but each row
updates the table once.

The last partial window is zero-padded. For names longer than 23 bytes,
the scanner continues in eight-byte steps. If the newline lies outside
the window, the decimal point and fixed fractional digit give the row end.

### Parse temperatures without floating point

The input has exactly one fractional digit, so the solver stores tenths.
It aligns the decimal point at byte 3 and keeps the low four bits of the
digits in bytes 1, 2 and 4.

```blood
let digits = aligned & 0x0f000f0f00u64
let magnitude = ((digits * 0x640a0001u64) >> 32) & 1023
```

The multiplier places the contributions of all three digits in the same
ten bits. For `21.4`, the result is `2 × 100 + 1 × 10 + 4 = 214`.
The sign is applied last, so `-7.3` becomes `-73`.

### Resolve collisions and merge results

Each worker writes to its own hash table without locks. A 64-byte slot
holds the name length, three words of key data, the file offset and the
running statistics. A name of up to 23 bytes fits in the key. Longer
names require checking the original bytes in the file.

In the example, Akola and Rize both hash to slot 324. If the names differ,
the worker checks the next slot until it finds a match or an empty slot.

![Akola takes slot 324. Rize moves to 325 and updates it on its next visit.](docs/lookup.png)

Large chunks use 262,144 slots each. Chunks under 16 MiB and the final
merge use 32,768 slots. Eight large worker tables plus the merge table
occupy 130 MiB. Min and max use 16 bits, counts use 32 bits and sums use
64 bits, enough for a billion readings from one station.

The merge adds sums and counts across workers before dividing. This gives
each reading equal weight, even if a station appears more often in one
chunk. The mean rounds to the nearest tenth with ties toward positive
infinity.

## Generate and verify data

```sh
./scripts/check.sh
./scripts/generate.sh 1000000 sample.txt
```

The check runs six Blood tests and compares 250,000 generated rows with
a Python 3 reference. The generator needs Bash, curl, GNU coreutils and
a C++17 compiler. It verifies the downloaded station list and refuses to
overwrite an existing file. Allow 16 GB free for the full input.

The generator uses the first 10,000 distinct names from the
[1BRC station list](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/data/weather_stations.csv),
adapted from [SimpleMaps World Cities](https://simplemaps.com/data/world-cities)
under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
MT19937 with seed 42 picks stations and temperatures uniformly from
10,000 names and 1,999 values between −99.9 and 99.9 °C. This reproduces
the local benchmark file byte for byte. The official Java generator uses
a different distribution.

## Benchmarks

```sh
./benchmark.sh                     # Use the existing tmpfs policy
./benchmark.sh --huge=always       # Private tmpfs, request huge pages
./benchmark.sh --huge=within_size  # Request them within the current file size
./benchmark.sh --huge=advise       # Require a huge-page hint from the application
./benchmark.sh --huge=never        # Disable automatic huge-page allocation
./benchmark.sh --warm-fs           # Preload the original file and check residency
```

All modes accept an optional input path and default to `measurements.txt`.
Install Hyperfine, Python 3 and util-linux. The default and warm modes
use an executable tmpfs for the program. Set `RAMDISK` if `/tmp` is on disk.
The default mode copies the whole input there. Warm mode uses `fincore`
to check that the original file is fully cached.

Each `--huge=` run creates a fresh tmpfs in a private mount namespace
before copying the input. The size limit is the input size plus 64 MiB.
The mount disappears on exit. This requires Linux with unprivileged user
namespaces and support for the requested [tmpfs policy](https://docs.kernel.org/admin-guide/mm/transhuge.html#tmpfs-mounts).
The script leaves the host's mounts and global settings unchanged.
If a runner blocks `unshare`, use the default mode with `RAMDISK` pointing
to a tmpfs already mounted with the desired policy.

Hyperfine times five complete executions after one warmup, including
startup, output and exit. The script drops the fastest and slowest runs
and averages the other three. Check that CPUs 0–7 map to eight different
cores with `lscpu -e=CPU,CORE`.

### Warm Btrfs file, seconds

Each entry read the same 15,420,094,921-byte file. The Java entries used
GraalVM 21.0.2 Native Image with their upstream flags. Round two reversed
the order of round one. The mean averages both trimmed results.

| Implementation | Round 1 | Round 2 | Mean |
| --- | ---: | ---: | ---: |
| Blood | 0.787263 | 0.788431 | **0.787847** |
| [artsiomkorzun](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_artsiomkorzun.java) | 0.889706 | 0.888805 | **0.889256** |
| [thomaswue](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_thomaswue.java) | 1.005103 | 0.998791 | **1.001947** |
| [jerrinot](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_jerrinot.java) | 1.311201 | 1.312076 | **1.311639** |

All 10,000 station results matched after delimiter conversion. These
numbers are specific to this machine and input. The [official evaluation](https://github.com/gunnarmorling/1brc#evaluation)
uses a RAM disk.

### Blood by memory policy, seconds

Linux 7.3.11, eight cores, same input and release binary. The warm Btrfs
comparison above came from a separate session. The table below includes
all five wall-clock measurements for each policy.

| Mode | Run 1 | Run 2 | Run 3 | Run 4 | Run 5 | Trimmed mean |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `--huge=always` | 0.773775 | 0.733837 | 0.765053 | 0.800023 | 0.844651 | **0.779617** |
| `--warm-fs` (Btrfs) | 0.852228 | 0.818611 | 0.802931 | 0.785544 | 0.871603 | **0.824590** |
| `--huge=within_size` | 0.849898 | 0.896306 | 0.849029 | 0.860425 | 0.818525 | **0.853117** |
| Default (`/tmp`) | 0.926109 | 0.928066 | 0.966617 | 0.896677 | 0.932738 | **0.928971** |
| `--huge=advise` | 0.932877 | 0.951114 | 1.011810 | 0.952906 | 0.906609 | **0.945632** |
| `--huge=never` | 0.977493 | 0.938204 | 0.984659 | 1.002311 | 1.021159 | **0.988154** |

Requesting huge pages reduced elapsed time by 21% compared with
`huge=never` in this series. Larger pages can reduce the work Linux does
when mapping and unmapping the input. Actual allocation depends on memory
availability. An earlier five-run benchmark with `huge=always` measured
0.737779 s. Copying the input and setting up the mount are outside the timer.

With the file evicted from the Linux page cache, the median of three
separate disk runs was 2.082 s.
