# A billion rows in 0.79 seconds with Blood

How three cursors, a 32-byte scan and a warm Linux page cache changed the cost of reading 15.42 GB.

The first time my program got under a second, I tried clearing the filesystem cache. The next run took more than two seconds. Same binary. Same billion lines. Which number belonged in the headline?

I ended up keeping three numbers. With the file already in the Linux page cache, the program took **0.788 seconds**. With the file on a RAM disk, it took **0.917 seconds**. Starting from zero resident pages, the median of three runs was **2.082 seconds**. If you have to read a fresh file off disk, that last number is probably the one you care about.

I built this with Codex in [Blood](https://github.com/anomalyco/blood), using its standard library. Carlo C.’s [Rust write-up](https://autognosi.medium.com/1-billion-row-challenge-in-rust-in-1-89-s-zero-unsafe-in-the-hot-loop-e14cbf0dcbcc) inspired the format of this walkthrough. The [source, generator and benchmarks](https://github.com/zviryatko/1blrc-blood) are on GitHub.

## A small result hiding in a large file

The [One Billion Row Challenge](https://1brc.dev/) asks for the minimum, mean and maximum temperature at each weather station. Let’s follow nine lines in the order they appear in the file. The last line ends with a newline too.

```
Oslo;-7.3
Rome;21.4
Lima;18.2
Akola;2.0
Rize;4.0
Oslo;2.1
Rize;3.0
Akola;1.0
Rome;8.2
```

The two Oslo readings become one output line.

```
Oslo;-7.3;-2.6;2.1
```

My input has 10,000 stations. That means each output line summarizes roughly 100,000 input lines. Sorting 10,000 names was cheap. The expensive part was figuring out where the next name started, a billion times.

## Eight workers, three cursors each

I mapped the input read-only and split it into eight roughly equal byte ranges. If a boundary lands inside a station name, I move it forward to the next line. Both workers use the same boundary, so neither has to repair a partial record.

Imagine one worker gets those nine lines. Its 86 bytes are numbered 0 to 85. The cuts at bytes 28 and 57 fall inside rows, so the worker advances them to bytes 30 and 58. Now it has three starting points. Each cursor is just a number that remembers where to read next.

![Three cursors start at bytes 0, 30 and 58. After one turn they point to 10, 40 and 67.](three-cursors.png)

Read the diagram across. On turn one the worker reads Oslo, Akola and Rize. Then it records all three readings in its own table. On turn two the cursors have moved to Rome, Rize and Akola. The cursor that read Rize advanced nine bytes while the other two advanced ten. That’s why each needs its own position.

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

Zoom in on the left cursor. It needs to find the station name, the temperature and the start of the next row. Only the first two are needed to update Oslo. Only the last one is needed to start Rome.

Blood’s SIMD operations let the CPU compare 32 bytes at once. I use the same bytes twice, once to mark every semicolon and once to mark every newline.

![The 32-byte scan begins at Oslo. A semicolon at 4 and newline at 9 tell the cursor to restart at Rome at byte 10.](overlapping-scans.png)

Think of each comparison as a row of 32 lights. In the first window the semicolon lights come on at positions 4, 14 and 24. The newline lights come on at 9, 19 and 29. All I need is the first light in each row. The instruction called “count trailing zeros” gives me those positions.

I keep the four bytes spelling Oslo and clear everything from the semicolon onward. That gives the table a consistent key whether the reading is −7.3 or 2.1. Meanwhile the cursor can jump to byte 10. The next 32-byte window overlaps the first, but the worker processes each record only once.

When a name is too long to fit in the 23-byte key, the parser continues in eight-byte steps and checks the original name in the file on a possible match. Near the end of the file the last window is padded with zeros so the scan stays inside the mapping.

## How −7.3 becomes −73

The input gives us a useful guarantee. Every reading has exactly one digit after the decimal point. That makes a tenth of a degree the natural unit of storage.

I use the position of the dot to line up the digits. After masking away the ASCII high bits, the hundreds, tens and units of the integer reading sit in bytes 1, 2 and 4. One multiply brings the three contributions together.

```blood
let digits = aligned & 0x0f000f0f00u64
let magnitude = ((digits * 0x640a0001u64) >> 32) & 1023
```

Read the multiplier as four bytes, 100, 10, 0 and 1. For 21.4 the useful terms are 2 × 100, 1 × 10 and 4 × 1. They add up to 214. For −7.3 the hundreds digit is zero. Applying the sign gives −73.

I store the minimum and maximum in signed 16-bit integers. The sum needs 64 bits because a single station could receive all billion measurements. Each worker keeps a count as well. If one worker saw Oslo once and another saw it a thousand times, averaging their two means would give that single reading far too much weight. I add sums and counts first and round once at the end.

## Why Akola and Rize both start at slot 324

Each worker keeps a table of numbered slots. A hash takes the bytes of a name and produces a starting slot. Two names can produce the same number. Akola and Rize really do in the small table used for this example.

![Akola takes slot 324. Rize checks 324, moves to 325 and updates that same slot on its next visit.](lookup.png)

On the first turn, Akola arrives first and claims slot 324. Rize checks 324, sees a different name and tries 325. It’s empty, so the worker puts Rize there. On the second turn Rize starts at 324 again, finds its own name at 325 and adds 4.0 to the earlier 3.0. Akola’s total stays untouched.

Most names land on their own slot immediately. I keep the name bytes, length and running statistics together in one 64-byte slot. On a short-name match the CPU can update the numbers without following a pointer to a second array. The cost is space. Eight large worker tables and the smaller merge table use 130 MiB.

No other worker writes to this table. One final pass combines the workers’ entries by name, rounds the means and sorts the city names. The three cursors can visit the rows out of file order because adding integer tenths and tracking the extremes gives the same answer in any order.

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
