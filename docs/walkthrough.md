# A billion rows in 0.79 seconds with Blood

How three cursors, a 32-byte scan and a warm Linux page cache changed the cost of reading 15.42 GB.

The first time my program got under a second, I tried clearing the filesystem cache. The next run took more than two seconds. Same binary. Same billion lines. Which number belonged in the headline?

I ended up keeping three numbers. With the file already in the Linux page cache, the program took **0.788 seconds**. With the file on a RAM disk, it took **0.917 seconds**. Starting from zero resident pages, the median of three runs was **2.082 seconds**. If you have to read a fresh file off disk, that last number is probably the one you care about.

I built this with Codex in [Blood](https://github.com/anomalyco/blood), using its standard library. Carlo C.’s [Rust write-up](https://autognosi.medium.com/1-billion-row-challenge-in-rust-in-1-89-s-zero-unsafe-in-the-hot-loop-e14cbf0dcbcc) inspired the format of this walkthrough. The [source, generator and benchmarks](https://github.com/zviryatko/1blrc-blood) are on GitHub.

## A small result hiding in a large file

The [One Billion Row Challenge](https://1brc.dev/) asks for the minimum, mean and maximum temperature at each weather station. Here are three lines of the input.

```
Oslo;-7.3
Rome;21.4
Oslo;2.1
```

The two Oslo readings become one output line.

```
Oslo;-7.3;-2.6;2.1
```

My input has 10,000 stations. That means each output line summarizes roughly 100,000 input lines. Sorting 10,000 names was cheap. The expensive part was figuring out where the next name started, a billion times.

## Eight workers, three cursors each

I mapped the input read-only and split it into eight roughly equal byte ranges. If a boundary lands inside a station name, I move it forward to the next line. Both workers use the same boundary, so neither has to repair a partial record.

![Two workers find Oslo readings of −7.3 and 2.1 degrees. Their combined average is −2.6 degrees.](pipeline.png)

Inside each range, a worker starts three cursors at line boundaries about a third of a range apart. In the hot loop it reads one record from each cursor before updating its private table.

```blood
let a = read_row(data, mut left)
let b = read_row(data, mut middle)
let c = read_row(data, mut right)
add(mut table, data, a)
add(mut table, data, b)
add(mut table, data, c)
```

Those six lines still run on one thread. With one cursor, the CPU needs the end of row A before it knows where to load row B. With three, it already knows where two more records begin. It can overlap independent work while a load completes. When a cursor finishes, a smaller loop drains the others.

## Find the newline before doing the arithmetic

My first parser walked the name until it hit a semicolon, parsed the temperature, then stepped over the newline. That put the entire temperature calculation on the path to the next record.

Blood’s SIMD operations let me ask two questions about the same 32 bytes. Which positions contain a semicolon? Which contain a line feed?

![The semicolon ends the name Oslo and the line break marks the start of the next row for Rome.](window.png)

For Oslo, the first four bytes are the name. The semicolon is at offset 4 and the newline at 9. As soon as the CPU knows that second offset, it can calculate the next address. The temperature can wait.

Each comparison returns a bit mask. Counting trailing zeros finds its first match. For short names I clear every byte from the semicolon onward and keep three 64-bit words. A longer name takes a separate path that checks the original file bytes. A partial window at the end of the file is padded with zeros.

In diagnostic builds, the estimated cost of traversing the rows fell from about 525 ms to 304 ms when I switched to the SIMD version. I got those estimates by timing builds with work added in stages. The CPU overlaps operations, so the differences are approximate.

## How −7.3 becomes −73

The input gives us a useful guarantee. Every reading has exactly one digit after the decimal point. That makes a tenth of a degree the natural unit of storage.

I use the position of the dot to line up the digits. After masking away the ASCII high bits, the hundreds, tens and units of the integer reading sit in bytes 1, 2 and 4. One multiply brings the three contributions together.

```blood
let digits = aligned & 0x0f000f0f00u64
let magnitude = ((digits * 0x640a0001u64) >> 32) & 1023
```

Read the multiplier as four bytes, 100, 10, 0 and 1. For 21.4 the useful terms are 2 × 100, 1 × 10 and 4 × 1. They add up to 214. For −7.3 the hundreds digit is zero. Applying the sign gives −73.

I store the minimum and maximum in signed 16-bit integers. The sum needs 64 bits because a single station could receive all billion measurements. Each worker keeps a count as well. If one worker saw Oslo once and another saw it a thousand times, averaging their two means would give that single reading far too much weight. I add sums and counts first and round once at the end.

## The smaller table lost

I tried a compact index that pointed into a dense array of stations. It saved space, but the CPU had to read the index before it knew which station to load. That extra dependency cost more than the smaller footprint saved.

The version I kept puts the name, length and running statistics in one 64-byte slot. On a direct hit for a name up to 23 bytes, the worker can update immediately. A collision makes it walk to the next slot. Longer names get a full comparison before any update.

For the big file I doubled the slots per worker and shrank the final merge table. Table memory went from 72 MiB to 130 MiB across eight workers and the merge. In consecutive RAM-disk benchmarks, wall time fell from 1.003 to 0.917 seconds.

## What the stopwatch includes

I ran on a Ryzen 9 9950X3D with eight pinned physical cores, Blood 0.0.24 and Hyperfine. The generator picked uniformly from 10,000 city names and 1,999 temperatures. The file is synthetic and differs from the original Java competition input.

For the warm-cache comparison I rebuilt the [top three Java entries](https://github.com/gunnarmorling/1brc#results) with GraalVM 21.0.2 Native Image and their upstream flags. Each program read the same Btrfs file. Before timing I read the file, ran an untimed warmup and checked all pages were resident with fincore.

I timed five complete executions, discarded the fastest and slowest and averaged the middle three. Then I reversed the program order and repeated the experiment. These are the averages of the two rounds.

```
Blood           0.788 s
artsiomkorzun   0.889 s
thomaswue       1.002 s
jerrinot        1.312 s
```

All 10,000 results matched after converting delimiters. Blood took 11.4% less wall time than the next fastest entry on this workload. The official leaderboard used different hardware, a different file and a RAM disk. The ranking here applies to this machine and this input.

## Try it on your machine

With Blood installed and the [repository](https://github.com/zviryatko/1blrc-blood) cloned, start with a small correctness check. It compares 250,000 generated rows with an independent Python implementation.

```sh
./scripts/check.sh
blood build --release -o brc
./scripts/generate.sh 1000000000 measurements.txt
./benchmark.sh --warm-fs
./benchmark.sh
```

The generator needs a C++17 compiler and downloads a pinned city list. The full file takes about 15.42 GB. The last command also needs room for a copy on tmpfs.

The most useful change in this project was asking which byte the CPU needed next. For Oslo, it was byte 10. Once I could find it without waiting for −7.3 to become −73, I could start the next row sooner.
