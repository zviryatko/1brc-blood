# One Billion Row Challenge in Blood

[Challenge rules](https://1brc.dev/#%F0%9F%92%AA-the-challenge) · [Blood guide](https://github.com/anomalyco/blood/blob/dev/docs/guide/README.md)

One billion measurements, 10,000 stations and 15.42 GB of UTF-8 text.
On eight pinned cores of a Ryzen 9 9950X3D, this implementation took
**0.917 s on tmpfs** and **0.788 s with a warm filesystem cache**.
These are local measurements on synthetic data. See the [benchmark details](#wall-clock-benchmark).

[Read the illustrated walkthrough](docs/walkthrough.md) · [Blood source](main.blood)

## Quick start

Tested with [Blood 0.0.24](https://github.com/anomalyco/blood/releases/tag/v0.0.24)
on Linux x86-64. The solver and six tests are in one source file and
use only the Blood standard library.

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood test --release
blood build --release -o brc
printf 'Hamburg;12.0\nHamburg;34.2\n' > sample.txt
./brc sample.txt
```

## Generate the input

The repository contains no measurement data. The generator needs Bash,
curl, GNU coreutils and a C++17 compiler (g++ by default). It fetches a
checksum-verified list of station names and writes a new file without
overwriting an existing one. Allow at least 16 GB free for the full input.

```sh
./scripts/generate.sh 1000000 million.txt
./brc million.txt
./scripts/generate.sh 1000000000 measurements.txt
./brc measurements.txt
```

The default is one billion rows in `measurements.txt`. The generator uses
the first 10,000 distinct names from the [1BRC station list](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/data/weather_stations.csv),
adapted from [SimpleMaps World Cities](https://simplemaps.com/data/world-cities)
under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
It discards latitudes and generates uniform random stations and temperatures
from −99.9 to 99.9 °C in tenths using MT19937 with seed 42. The full file
matched the original local benchmark input byte for byte. This distribution
differs from the official Java generator.

Run `./scripts/check.sh` to run the Blood tests and compare 250,000 generated
rows with a separate Python 3 reference.

## How it works

The path defaults to `input.txt`. Set `BLOOD_THREADS` to control the worker
pool, for example `BLOOD_THREADS=8 ./brc measurements.txt`.

Use a regular file that stays unchanged during the run. The parser assumes
valid challenge rows with a UTF-8 station name, a semicolon and a temperature
with one fractional digit. It accepts LF, CRLF and an unterminated last row.
Malformed input can trap.

For input `Hamburg;12.0` and `Hamburg;34.2` on separate lines, the output is
`Hamburg;12.0;23.1;34.2`. Rows are sorted by station name in Blood string
order. Means round to the nearest tenth with exact ties toward positive
infinity.

### Read three rows per turn

Each worker owns one line-aligned chunk of a read-only file mapping.
It starts three cursors about a third of a chunk apart. A cursor holds
the byte position of its next row. In this nine-row example the first
turn reads Oslo, Akola and Rize. While the CPU waits for a row from one
cursor, it can work on a row from another. Once one cursor reaches its
boundary, the worker finishes the remaining rows individually.

![One worker advances three independent cursors through nine input rows](docs/three-cursors.png)

### Find the next row independently of temperature conversion

The CPU compares a 32-byte window against a semicolon and a newline.
The first match of each kind gives the end of the name and the start of
the next record. In the example the window advances 10 bytes to Rome.
A packed multiply converts the digits to integer tenths. The scanner
pads the final partial window and handles long names in eight-byte steps.

![Two overlapping 32-byte windows start at Oslo and then Rome](docs/overlapping-scans.png)

### Update one private table per worker

The hash picks the first slot to check. The name and its length sit next
to the statistics, so short names usually take one lookup. A mismatch
advances the search one slot at a time. Names longer than 23 bytes require
a full byte comparison with the mapped file. Akola and Rize both start at
slot 324 in the small table below.

![Akola occupies 324, so Rize moves to 325 and updates it on the next visit](docs/lookup.png)

Workers update their own tables without locks. For chunks of at least
16 MiB, each worker uses 262,144 aligned slots (16 MiB). Smaller chunks and
the merge step use 32,768 slots (2 MiB). Eight large tables and the merge
table use 130 MiB. Min and max use 16-bit tenths, counts use 32 bits and
sums use 64 bits. The final pass combines the sums and counts before
rounding, so a worker with more readings gets the correct weight.

## Wall-clock benchmark

Run `./benchmark.sh` after building. It uses `measurements.txt` by default
or accepts an input path. It requires Linux, Hyperfine, taskset, Python 3
and an executable tmpfs with room for a copy of the input. Set `RAMDISK`
if your tmpfs is somewhere other than `/tmp`. Check with `lscpu -e=CPU,CORE`
that CPUs 0–7 represent eight separate cores.

For a warm filesystem benchmark, run `./benchmark.sh --warm-fs` with an
optional input path. This mode reads the original file into the Linux page
cache and runs the untimed warmup. It uses `fincore` from util-linux to
verify residency before timing and stops if the file is only partly cached.
The input stays on its original filesystem. Only the executable and small
benchmark files need tmpfs space. Pages can still be evicted under memory
pressure. Report this mode separately from the default RAM-disk results.

Following the [original evaluation procedure](https://github.com/gunnarmorling/1brc#evaluation),
the script runs one untimed warmup, then measures five complete executions
on CPUs 0–7. Timing includes process startup, reading the mapped data,
aggregation, writing the output and process exit. Building and copying
files to RAM happen outside the timed interval. Use the script's final
trimmed mean, which drops the fastest and slowest runs.

### Local results

AMD Ryzen 9 9950X3D, 93 GiB usable RAM, Linux, Blood 0.0.24 release build,
Hyperfine 1.19.0. The synthetic input had 1 billion rows, 10,000 stations
and 15,420,094,921 bytes. This machine and file differ from the official
leaderboard setup. Blood prints the semicolon-separated 1brc.dev format.

### Warm filesystem comparison

Each program read the same Btrfs file through the Linux page cache.
Before each batch we read the whole input, ran one untimed warmup and
verified full residency with `fincore`. Each batch used five Hyperfine
runs on CPUs 0–7. Round 1 ran Blood, thomaswue, artsiomkorzun and jerrinot.
Round 2 reversed the order. Times in seconds include process startup,
output and exit. The last column averages the two trimmed means.

| Implementation | Round 1 | Round 2 | Mean |
| --- | ---: | ---: | ---: |
| Blood | 0.787263 | 0.788431 | **0.787847** |
| [artsiomkorzun](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_artsiomkorzun.java) | 0.889706 | 0.888805 | **0.889256** |
| [thomaswue](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_thomaswue.java) | 1.005103 | 0.998791 | **1.001947** |
| [jerrinot](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_jerrinot.java) | 1.311201 | 1.312076 | **1.311639** |

The three Java entries used Oracle GraalVM 21.0.2 Native Image with
their upstream flags. All 10,000 station results matched after delimiter
conversion. The original leaderboard uses a RAM disk. The warm filesystem
numbers apply to this local dataset and machine.

### RAM disk (tmpfs)

| Run 1 | Run 2 | Run 3 | Run 4 | Run 5 | Trimmed mean (s) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0.922848 | 0.970407 | 0.924228 | 0.904322 | 0.905172 | **0.917416** |

All 10,000 results matched the upstream Java baseline after delimiter conversion.
The solver also matched the 12 upstream sample files.
