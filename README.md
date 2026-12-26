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

![Two of eight workers find Oslo readings of −7.3 and 2.1 degrees, averaging −2.6](docs/pipeline.png)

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

The program maps the file read-only. Each worker interleaves three streams
aligned to line boundaries. A 32-byte SIMD load locates both semicolons and
newlines. Masking the bytes after the name produces a zero-padded key.
Longer names use a word-at-a-time fallback. A packed multiply converts
the decimal digits to integer tenths. Partial loads at EOF use zero padding.

![The semicolon ends the city name and a line break marks the start of Rome](docs/window.png)

For chunks of at least 16 MiB, each worker preallocates 262,144 aligned
slots (16 MiB). Smaller chunks and the merge step use 32,768 slots (2 MiB).
Eight large workers plus the merge table use 130 MiB. Each slot stores
up to 23 name bytes for direct comparisons. Longer names are checked
against the mapped input. Min/max use 16-bit tenths, counts use 32 bits
and sums use 64 bits. The final pass merges all workers before rounding.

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

### Station lookup benchmark

The current release groups the three name words and name length together.
A short name matching the first slot updates its statistics immediately.
Collisions use linear probing. Names of 24 bytes or more still require a
full byte comparison. The input file and output format are unchanged.

| Release | Run 1 | Run 2 | Run 3 | Run 4 | Run 5 | Trimmed mean (s) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Previous SIMD | 1.021741 | 1.013604 | 0.998434 | 0.962209 | 0.996351 | 1.002796 |
| Current | 0.922848 | 0.970407 | 0.924228 | 0.904322 | 0.905172 | **0.917416** |

This reduced elapsed time by 8.5% with 58 MiB more table space on eight
cores. A separate compact index required another memory access and was
slower in trials. A full-size merge table measured 0.909815 s, within the
observed variation, and used another 14 MiB. The smaller merge table
keeps memory use lower. All billion-row results matched byte for byte.

### Earlier SIMD release and five-part scan profile

The pre-SIMD and first SIMD binaries ran consecutively on the same RAM-backed
file. The new build reduced elapsed time by 15.5%. All outputs matched
byte for byte. Times below include explicit unmapping and process exit.

| Release build | Run 1 | Run 2 | Run 3 | Run 4 | Run 5 | Trimmed mean (s) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Previous | 1.164243 | 1.165126 | 1.147023 | 1.180646 | 1.175031 | 1.168133 |
| SIMD, three streams | 0.979630 | 0.985565 | 0.993633 | 1.025615 | 0.983018 | **0.987405** |

The following estimates split row traversal and aggregation into five groups.
Temperature conversion is measured separately. Each column uses differences
between median parallel scan times from five runs of cumulative test builds.

| Work added | Previous (ms) | SIMD (ms) |
| --- | ---: | ---: |
| Worker setup, table allocation and touching one byte per 4 KiB page | 90 | 93 |
| Traverse rows, locate delimiters and count records | 525 | 304 |
| Form station keys and compute hash indexes | 20 | 13 |
| Probe slots, compare keys and count per station | 200 | 262 |
| Maintain min, max and sum with a constant reading | 114 | 103 |
| **Five groups combined** | **949** | **775** |

Restoring temperature conversion added about 101 ms and 150 ms respectively.
The largest improvement came from locating newlines independently of decoding
the temperature. The processor overlaps operations. Changing one stage can
expose latency in another. These estimates include checksum overhead and
compiler effects, and exclude merging, formatting and unmapping. They should
not be added to the separate end-to-end timings.

Trial builds also tested an alternative hash, half and double table sizes,
and one to three input streams. That version retained 131,072 slots per worker.
Doubling table memory alone gave little improvement. Suppressing the input munmap
in a temporary experiment changed the median of three complete runs from
1.187 s to 1.171 s. The release keeps explicit cleanup. The standard release
also narrowly beat the CPU-native build (1.002111 s) in this comparison.

### Earlier results before optimization

| Run | Wall-clock seconds |
| --- | ---: |
| 1 | 2.455900 |
| 2 | 2.456036 |
| 3 (slowest) | 2.458778 |
| 4 | 2.408628 |
| 5 (fastest) | 2.406153 |
| **Trimmed mean** | **2.440188** |

The [upstream Java baseline](https://github.com/gunnarmorling/1brc/blob/main/src/main/java/dev/morling/onebrc/CalculateAverage_baseline.java)
took 104.671 seconds in a single run with OpenJDK 25 on the same cores
and RAM-backed input. After converting the output delimiters, all 10,000
station results matched. Blood also matched the 12 upstream sample files.

### Head-to-head comparison

A separate run compared the original Blood implementation with the [top three upstream entries](https://github.com/gunnarmorling/1brc#results)
on the same local input and CPUs using the procedure above. The Java sources
were compiled with Oracle GraalVM 21.0.2 Native Image and each entry's
upstream build flags. Hyperfine timed the executables directly. All four
outputs agreed after delimiter conversion. Times are wall-clock seconds.

| Implementation | Run 1 | Run 2 | Run 3 | Run 4 | Run 5 | Trimmed mean |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [artsiomkorzun](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_artsiomkorzun.java) | 0.925209 | 0.926303 | 0.931166 | 0.932517 | 0.930863 | **0.929444** |
| [thomaswue](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_thomaswue.java) | 1.073822 | 1.053905 | 1.070234 | 1.064763 | 1.082566 | **1.069606** |
| [jerrinot](https://github.com/gunnarmorling/1brc/blob/db064194be375edc02d6dbcd21268ad40f7e2869/src/main/java/dev/morling/onebrc/CalculateAverage_jerrinot.java) | 1.349091 | 1.356547 | 1.351911 | 1.352717 | 1.353332 | **1.352653** |
| Blood (original) | 2.440392 | 2.455511 | 2.490010 | 2.428891 | 2.426822 | **2.441598** |
