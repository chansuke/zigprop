# Benchmark baseline

Recorded 2026-11-19, commit after the ReleaseFast module fix.
Conditions: Zig 0.17.1, Linux x86_64, development VM with a shared /
throttled CPU — indicative only, not a regression gate. All modules
(harness and library) are ReleaseFast. 2,000,000 iterations each,
with capacity for the choices reserved up front. The key and skip
arrays may still grow during the measurement. Single run, no warm-up
separation.

| benchmark | ns/op | ops/s |
|---|---|---|
| range random bound=1000 | 20.0 | 50,095,661 |
| range random full domain | 18.6 | 53,657,155 |
| range replay bound=1000 | 18.3 | 54,533,865 |
| deriveSeed | 1.4 | 734,757,367 |

Notes: the three `range` variants are within ~10% of each other in
this setup. Attributing the small differences (rejection sampling,
modulo, recording) needs isolated micro-measurements that have not
been done; treat the ordering as noise-level. An earlier baseline
(25.0 ns/op for the bounded draw) was measured with the library
module accidentally compiled in Debug mode and is superseded.

## End-to-end check and Source measurements

Measured 2026-12-05 on Linux x86_64 with Zig 0.17.1. Both binaries
used the same harness and `zig build bench-bin`; the before build used
a snapshot of the initial worktree, including its existing security
changes. The results are the median of five interleaved runs of each
binary on the same logical CPU. Compile time is excluded.

Each successful `check` validates 100 cases. The failure benchmarks
use the default shrink budget and check the returned outcome. Seed
selection cycles through 0–4. The combined checksum of generated
choices, verdict counts and shrink evaluations matched in all ten
runs.

| allocator | benchmark | before (ns/op) | after (ns/op) | speedup |
|---|---|---:|---:|---:|
| Source | `range random bound=1000` | 18.2 | 16.4 | 1.11× |
| Source | `range random full domain` | 18.7 | 16.1 | 1.16× |
| Source | `range replay bound=1000` | 17.8 | 14.5 | 1.23× |
| Source | `deriveSeed` | 0.8 | 0.8 | 1.00× |
| page | `check pass u32` | 776,335.3 | 2,641.3 | 293.92× |
| page | `check shrink u32` | 1,504,116.7 | 41,888.6 | 35.91× |
| page | `check shrink [256]u32` | 147,431,883.1 | 6,936,069.5 | 21.26× |
| page | `check shrink [][]u32` | 4,984,114.1 | 388,013.8 | 12.85× |
| smp | `check pass u32` | 10,925.4 | 2,682.7 | 4.07× |
| smp | `check shrink u32` | 10,495.4 | 2,518.1 | 4.17× |
| smp | `check shrink [256]u32` | 35,254,412.9 | 6,624,618.4 | 5.32× |
| smp | `check shrink [][]u32` | 612,900.6 | 151,923.3 | 4.03× |

## Integer replay

Same hardware, compiler and harness as above. Five interleaved runs per
revision on one logical CPU. These runs remeasure the initial and buffer
reuse revisions alongside batched replay and incremental chunk replay.
All fifteen runs produced the same combined checksum.

| allocator | benchmark | initial (ns/op) | buffer reuse (ns/op) | incremental replay (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32` | 838,907.5 | 2,635.7 | 2,653.0 | 316.21× |
| page | `check shrink u32` | 1,533,821.3 | 41,658.7 | 28,598.6 | 53.63× |
| page | `check shrink [256]u32` | 148,302,427.3 | 6,795,437.8 | 272,170.0 | 544.89× |
| page | `check shrink [][]u32` | 5,109,670.1 | 389,753.1 | 344,482.1 | 14.83× |
| smp | `check pass u32` | 10,683.9 | 2,709.1 | 2,731.3 | 3.91× |
| smp | `check shrink u32` | 10,404.6 | 2,497.2 | 2,456.3 | 4.24× |
| smp | `check shrink [256]u32` | 35,334,020.3 | 6,550,811.4 | 113,810.9 | 310.46× |
| smp | `check shrink [][]u32` | 619,020.5 | 151,029.0 | 104,643.5 | 5.92× |

## Segmented and display replay

Same hardware, compiler and harness. Five interleaved runs per revision
on one logical CPU. The previous revision includes batched and
incremental integer replay. This revision borrows segments for
element deletion and subtree promotion, and regenerates displays
without storing another shrink trace. All fifteen runs reported the
same combined checksum.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | segmented and display replay (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32` | 780,481.4 | 2,627.9 | 2,592.4 | 301.07× |
| page | `check shrink u32` | 1,513,141.4 | 28,587.4 | 29,034.7 | 52.11× |
| page | `check shrink [256]u32` | 147,376,514.6 | 272,587.1 | 180,324.6 | 817.28× |
| page | `check shrink [][]u32` | 4,918,930.1 | 344,358.4 | 254,218.6 | 19.35× |
| smp | `check pass u32` | 10,503.3 | 2,679.6 | 2,656.2 | 3.95× |
| smp | `check shrink u32` | 11,607.0 | 2,494.0 | 2,441.0 | 4.76× |
| smp | `check shrink [256]u32` | 34,939,380.1 | 114,750.3 | 84,213.5 | 414.89× |
| smp | `check shrink [][]u32` | 612,295.5 | 104,136.4 | 58,062.6 | 10.55× |

## Projected slice candidates and scalar search

Same hardware and compiler. Five interleaved runs per revision on one
logical CPU. Both revisions used the updated harness. In the new
`check pass u32 observed` workload, the property adds each sampled
value to the printed checksum so each sampled input is observable.
All ten runs produced checksum `15923136669447836128`.

The optimized revision projects integer-slice deletions and rank edits
from the normalized trace. It runs the property for every candidate,
and updates the trace on acceptance. The scalar search records the
first failing seed's choices and skips recording passing samples.

| allocator | benchmark | initial (ns/op) | projected candidates (ns/op) | speedup |
|---|---|---:|---:|---:|
| page | `check pass u32` | 796,794.9 | 1,412.5 | 564.10× |
| page | `check pass u32 observed` | 815,139.1 | 1,375.4 | 592.66× |
| page | `check shrink u32` | 1,514,792.6 | 28,477.2 | 53.19× |
| page | `check shrink [256]u32` | 148,633,973.5 | 180,477.5 | 823.56× |
| page | `check shrink [][]u32` | 5,257,996.9 | 188,605.4 | 27.88× |
| smp | `check pass u32` | 9,978.9 | 1,430.5 | 6.98× |
| smp | `check pass u32 observed` | 11,088.1 | 1,376.4 | 8.06× |
| smp | `check shrink u32` | 10,591.1 | 2,382.5 | 4.45× |
| smp | `check shrink [256]u32` | 35,576,938.4 | 86,601.9 | 410.81× |
| smp | `check shrink [][]u32` | 620,409.6 | 33,718.9 | 18.40× |

## Direct scalar shrink replay

Same compiler and harness. The initial snapshot, the projected-candidate
revision above, and the direct scalar replay revision ran five times each,
interleaved on one logical CPU. All fifteen runs produced checksum
`15923136669447836128`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | direct scalar replay (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 792,816.5 | 1,375.3 | 1,362.3 | 581.97× |
| page | `check shrink u32` | 1,534,472.2 | 28,598.5 | 27,003.2 | 56.83× |
| page | `check shrink [256]u32` | 149,446,829.9 | 187,448.1 | 184,835.8 | 808.54× |
| page | `check shrink [][]u32` | 5,088,797.3 | 194,424.0 | 196,832.3 | 25.85× |
| smp | `check pass u32 observed` | 10,587.5 | 1,378.0 | 1,371.7 | 7.72× |
| smp | `check shrink u32` | 10,472.5 | 2,366.3 | 703.4 | 14.89× |
| smp | `check shrink [256]u32` | 35,258,232.4 | 85,205.5 | 85,572.4 | 412.03× |
| smp | `check shrink [][]u32` | 634,478.9 | 33,161.6 | 33,671.4 | 18.84× |

## Stack storage for projected slice candidates

The same harness ran seven times per revision, alternating the order on one
logical CPU. All 21 runs produced checksum `15923136669447836128`.
Small projected rank edits and element deletions now materialize the
candidate on the stack. Larger candidates still use the attempt arena.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | stack storage (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check shrink [][]u32` | 5,171,453.4 | 191,631.1 | 191,867.9 | 26.95× |
| smp | `check shrink [][]u32` | 630,106.9 | 34,074.6 | 32,938.8 | 19.13× |

## Direct PRNG word draws

The initial snapshot, the stack-storage revision, and the direct word-draw
revision ran seven times each, alternating the order on one logical CPU.
All 21 runs produced checksum `15923136669447836128`. Comparing the three
revisions within this run controls for the different host timings from
earlier tables.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | direct word draws (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| Source | `range random bound=1000` | 27.7 | 28.5 | 22.3 | 1.24× |
| Source | `range random full domain` | 29.2 | 28.5 | 21.9 | 1.33× |
| page | `check pass u32 observed` | 1,148,607.5 | 2,347.4 | 1,112.5 | 1,032.46× |
| page | `check shrink u32` | 2,210,305.8 | 40,010.3 | 39,896.9 | 55.40× |
| page | `check shrink [256]u32` | 213,735,670.1 | 285,513.0 | 292,061.8 | 731.82× |
| page | `check shrink [][]u32` | 7,210,764.3 | 281,163.6 | 285,396.6 | 25.27× |
| smp | `check pass u32 observed` | 14,931.6 | 2,290.3 | 1,174.0 | 12.72× |
| smp | `check shrink u32` | 14,897.6 | 1,362.1 | 1,299.2 | 11.47× |
| smp | `check shrink [256]u32` | 52,189,812.9 | 144,425.4 | 136,978.6 | 381.01× |
| smp | `check shrink [][]u32` | 911,319.4 | 54,584.9 | 48,053.6 | 18.96× |

## Shared storage for small failure reports

The initial snapshot, the direct word-draw revision, and the shared-storage
revision ran seven times each in alternating order on one logical CPU.
All 21 runs produced checksum `15923136669447836128`. The small scalar
regression test observes one caller allocation before report deinitialization,
down from four.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | shared storage (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 1,171,036.5 | 1,146.6 | 1,117.8 | 1,047.63× |
| page | `check shrink u32` | 2,311,294.0 | 38,932.4 | 11,446.5 | 201.92× |
| page | `check shrink [256]u32` | 220,989,179.0 | 289,821.3 | 289,118.6 | 764.35× |
| page | `check shrink [][]u32` | 7,420,197.8 | 283,213.8 | 265,821.9 | 27.91× |
| smp | `check pass u32 observed` | 16,959.4 | 1,134.2 | 1,126.9 | 15.05× |
| smp | `check shrink u32` | 17,203.9 | 1,271.0 | 1,226.9 | 14.02× |
| smp | `check shrink [256]u32` | 55,447,270.8 | 146,462.9 | 149,414.8 | 371.10× |
| smp | `check shrink [][]u32` | 930,233.9 | 48,046.3 | 47,915.9 | 19.41× |

## Two-choice integer shrinking

The initial snapshot, the shared-storage revision, and the two-choice
revision ran seven times each in alternating order on one logical CPU.
All 21 runs produced checksum `15923136669447836128`. The revision runs
the integer passes directly on the choice pair and renders the integer
displays from that pair.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | two-choice shrink (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 1,207,531.8 | 1,195.5 | 1,175.4 | 1,027.34× |
| page | `check shrink u32` | 2,265,170.7 | 12,589.5 | 11,527.7 | 196.50× |
| page | `check shrink [256]u32` | 219,329,762.0 | 289,255.1 | 287,809.9 | 762.06× |
| page | `check shrink [][]u32` | 7,505,185.3 | 256,698.3 | 275,099.5 | 27.28× |
| smp | `check pass u32 observed` | 14,548.6 | 1,160.4 | 1,275.5 | 11.41× |
| smp | `check shrink u32` | 15,633.3 | 1,220.9 | 617.0 | 25.34× |
| smp | `check shrink [256]u32` | 53,017,174.0 | 143,099.0 | 138,750.8 | 382.10× |
| smp | `check shrink [][]u32` | 965,752.5 | 48,716.1 | 46,786.3 | 20.64× |

## Four-lane AVX2 integer sampling

The initial snapshot, the two-choice revision, and the AVX2 batch revision
ran seven times each in alternating order on one logical CPU. All 21
runs produced checksum `15923136669447836128`.

The isolated `u32` success workload also ran seven times per revision,
with 250,000 searches of 100 observable samples each and the search seed
changing on every search. With the SMP allocator, the median went from
1,347.4 to 701.4 ns per search (1.92×). All 14 isolated runs produced
checksum `28070808656176545`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | AVX2 batches (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 1,164,582.0 | 1,172.6 | 806.1 | 1,444.71× |
| page | `check shrink u32` | 2,246,605.3 | 11,416.3 | 11,916.4 | 188.53× |
| page | `check shrink [256]u32` | 217,296,892.0 | 287,835.3 | 289,067.6 | 751.72× |
| page | `check shrink [][]u32` | 7,177,767.4 | 275,483.0 | 281,027.3 | 25.54× |
| smp | `check pass u32 observed` | 15,263.1 | 1,081.4 | 805.7 | 18.94× |
| smp | `check shrink u32` | 16,658.6 | 637.0 | 609.4 | 27.34× |
| smp | `check shrink [256]u32` | 53,802,053.6 | 140,848.8 | 140,911.4 | 381.81× |
| smp | `check shrink [][]u32` | 916,867.0 | 47,822.0 | 47,485.1 | 19.31× |

## Batched integer runs and slice re-expression

The initial snapshot, the AVX2 batch revision, and the integer-run
revision ran seven times each in alternating order on one logical CPU.
All 21 runs produced checksum `15923136669447836128`. The integer-run
revision reserves random traces in batches and projects re-expression
and single-element candidates for integer slices.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | integer runs (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 1,220,401.8 | 815.5 | 796.2 | 1,532.78× |
| page | `check shrink u32` | 2,285,947.1 | 11,048.3 | 11,235.3 | 203.46× |
| page | `check shrink [256]u32` | 219,998,622.5 | 286,606.5 | 256,753.6 | 856.85× |
| page | `check shrink [][]u32` | 7,523,803.4 | 268,280.5 | 261,874.6 | 28.73× |
| smp | `check pass u32 observed` | 14,911.5 | 794.0 | 805.6 | 18.51× |
| smp | `check shrink u32` | 15,748.2 | 634.1 | 657.2 | 23.96× |
| smp | `check shrink [256]u32` | 53,872,420.5 | 143,195.5 | 138,145.9 | 389.97× |
| smp | `check shrink [][]u32` | 948,876.0 | 49,388.8 | 41,155.6 | 23.06× |

## Transfer of large failure traces

The isolated nested-slice workload alternated the previous and transfer
revisions on one logical CPU, with seven runs each. Each run used 1,500
checks with the page allocator or 20,000 with SMP. The two revisions
matched the callback count, shrink-evaluation count, and checksum in all
runs for each allocator.

| allocator | `[][]u32` shrink before (ns/op) | after (ns/op) | speedup |
|---|---:|---:|---:|
| page | 470,126.7 | 368,834.5 | 1.27× |
| smp | 40,914.7 | 36,190.1 | 1.13× |

The full benchmark also alternated the initial, previous, and transfer
revisions seven times each. All 21 checksums matched
`15923136669447836128`. The short full runs had substantial timing
variation, especially for `[256]u32`. Use the isolated medians above
for the effect of this change on nested slices.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | trace transfer (ns/op) |
|---|---|---:|---:|---:|
| page | `check pass u32 observed` | 2,079,831.8 | 799.5 | 814.5 |
| page | `check shrink u32` | 3,887,692.8 | 11,846.9 | 12,131.2 |
| page | `check shrink [256]u32` | 390,520,988.4 | 624,073.3 | 261,329.8 |
| page | `check shrink [][]u32` | 13,493,764.4 | 294,579.1 | 218,283.0 |
| smp | `check pass u32 observed` | 24,376.6 | 799.2 | 811.3 |
| smp | `check shrink u32` | 15,732.2 | 617.7 | 689.5 |
| smp | `check shrink [256]u32` | 90,669,996.5 | 516,147.0 | 146,102.4 |
| smp | `check shrink [][]u32` | 1,547,038.5 | 42,683.5 | 41,738.0 |

## Direct row traversal during deletion

The isolated workloads alternated the previous and direct-traversal
revisions seven times on one logical CPU. The row-heavy case replayed a
regression with 256 one-element rows, using SMP and a 512-evaluation
budget. Each of its 250 checks observed 513 property calls and verified
the unchanged shrunk choices. The ordinary nested workload repeated
1,500 checks with page or 20,000 with SMP, using seeds 0 through 4.
Callback counts, shrink-evaluation counts and checksums matched.

| workload | before (ns/op) | after (ns/op) | speedup |
|---|---:|---:|---:|
| 256 rows, smp | 805,932.4 | 483,965.7 | 1.67× |
| ordinary nested slices, page | 148,103.4 | 145,202.9 | 1.02× |
| ordinary nested slices, smp | 12,772.3 | 11,903.3 | 1.07× |

The full benchmark alternated the initial, previous and direct-traversal
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | direct traversal (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 851,394.0 | 666.6 | 660.7 | 1,288.62× |
| page | `check shrink u32` | 1,567,578.1 | 8,626.6 | 8,596.7 | 182.35× |
| page | `check shrink [256]u32` | 152,326,669.8 | 164,389.5 | 146,664.6 | 1,038.61× |
| page | `check shrink [][]u32` | 5,342,753.5 | 161,004.3 | 144,484.3 | 36.98× |
| smp | `check pass u32 observed` | 11,204.2 | 657.8 | 644.3 | 17.39× |
| smp | `check shrink u32` | 10,365.4 | 374.4 | 364.3 | 28.45× |
| smp | `check shrink [256]u32` | 36,324,600.4 | 89,499.9 | 79,758.9 | 455.43× |
| smp | `check shrink [][]u32` | 652,201.6 | 27,693.8 | 23,393.1 | 27.88× |

## Decoded values during slice deletion

The deletion pass reuses decoded integers for inputs with 64–256
elements when at least eight evaluations remain. Each property call
receives its own mutable candidate. The isolated runs used the same
workloads and run counts as the direct-traversal comparison above.
Output checksums and callback counts matched in all runs.

| workload | before (ns/op) | after (ns/op) | speedup |
|---|---:|---:|---:|
| 256 rows, smp | 480,183.2 | 275,864.4 | 1.74× |
| ordinary nested slices, page | 143,111.6 | 144,464.1 | 0.99× |
| ordinary nested slices, smp | 11,865.6 | 12,059.3 | 0.98× |

In the full benchmark, seven runs for each of the initial, previous
and current revisions produced checksum `15923136669447836128`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | decoded values (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 831,587.2 | 630.7 | 633.2 | 1,313.31× |
| page | `check shrink u32` | 1,527,188.2 | 7,903.7 | 7,866.0 | 194.15× |
| page | `check shrink [256]u32` | 151,048,559.6 | 147,334.6 | 146,320.3 | 1,032.31× |
| page | `check shrink [][]u32` | 4,970,757.8 | 144,510.5 | 144,494.3 | 34.40× |
| smp | `check pass u32 observed` | 10,371.4 | 640.0 | 631.3 | 16.43× |
| smp | `check shrink u32` | 10,339.3 | 364.7 | 364.6 | 28.36× |
| smp | `check shrink [256]u32` | 35,490,215.5 | 78,825.9 | 79,118.9 | 448.57× |
| smp | `check shrink [][]u32` | 613,278.9 | 23,698.8 | 23,242.9 | 26.39× |

## Trace buffers for nested integer slices

Search and shrink each use an 8 KiB fixed trace buffer for nested
integer slices. On the isolated nested workload, seven interleaved
runs per revision matched callback counts, evaluation counts and
checksums. A counting allocator over 1,000 checks with page observed
12,800 → 11,000 allocation calls and 16,200 → 10,400 remap calls.

| allocator | previous (ns/op) | 8 KiB buffers (ns/op) | speedup |
|---|---:|---:|---:|
| page | 144,990.0 | 129,517.8 | 1.12× |
| smp | 12,089.6 | 11,900.2 | 1.02× |

All 21 full benchmark runs produced checksum `15923136669447836128`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | 8 KiB buffers (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 839,705.4 | 632.0 | 632.3 | 1,328.02× |
| page | `check shrink u32` | 1,529,415.2 | 7,946.8 | 7,905.0 | 193.47× |
| page | `check shrink [256]u32` | 149,265,438.6 | 147,111.8 | 146,010.9 | 1,022.29× |
| page | `check shrink [][]u32` | 5,078,204.4 | 146,896.4 | 129,513.4 | 39.21× |
| smp | `check pass u32 observed` | 10,821.7 | 641.7 | 631.5 | 17.14× |
| smp | `check shrink u32` | 10,280.6 | 358.2 | 372.5 | 27.60× |
| smp | `check shrink [256]u32` | 35,364,337.5 | 78,679.3 | 79,291.8 | 446.00× |
| smp | `check shrink [][]u32` | 626,148.4 | 23,463.4 | 23,132.6 | 27.07× |

## Remapping large failure payloads

When the original choices already have their own allocation, the
runner asks the allocator to grow it for the rest of the payload.
If the remap fails, it keeps the original allocation and owns the
remaining slices separately.

Seven paired runs of the isolated nested-slice workload retained
the same callback and evaluation counts and checksums. At 1,000 checks
with page, allocation calls fell from 11,000 to 9,000 and remap calls
rose from 10,400 to 11,400.

| allocator | previous (ns/op) | remapped payload (ns/op) |
|---|---:|---:|
| page | 130,197.5 | 117,757.8 |
| smp | 12,015.0 | 12,145.7 |

The full benchmark alternated the initial, previous and remap revisions
seven times each. All 21 runs produced checksum `15923136669447836128`.

| allocator | benchmark | initial (ns/op) | previous (ns/op) | remapped payload (ns/op) | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 770,769.1 | 632.2 | 631.7 | 1,220.15× |
| page | `check shrink u32` | 1,509,791.9 | 7,892.3 | 7,839.8 | 192.58× |
| page | `check shrink [256]u32` | 147,999,891.0 | 145,735.0 | 152,460.3 | 970.74× |
| page | `check shrink [][]u32` | 4,956,893.5 | 129,551.9 | 119,082.0 | 41.63× |
| smp | `check pass u32 observed` | 9,799.7 | 631.4 | 631.0 | 15.53× |
| smp | `check shrink u32` | 10,227.4 | 361.8 | 359.7 | 28.43× |
| smp | `check shrink [256]u32` | 35,158,593.4 | 79,087.5 | 79,421.9 | 442.68× |
| smp | `check shrink [][]u32` | 607,603.0 | 23,071.3 | 23,674.9 | 25.66× |

## Trace buffer for nested generation

Increase the runner's fixed trace buffer for nested integer slices
from 8 KiB to 16 KiB. In 1,000 checks of the isolated nested-slice
workload using page, backing allocation calls fell from 9,000 to 8,600
and remap calls fell from 11,400 to 9,000. There were 182,000 property
calls, 181,000 shrink evaluations, and a checksum of 4,000 in both runs.

A 32 KiB runner buffer was faster but caused failures with a 64 KiB
process stack. The 16 KiB version passed 30 smoke runs and a full
benchmark at that stack limit. A separate trial combined the choice,
key, and skip arrays into one allocation and slowed the isolated page
workload from 120,287.3 to 129,920.1 ns/op.

The full benchmark alternated the initial, previous and 16 KiB
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | 16 KiB runner | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 763,585.6 | 639.1 | 629.9 | 1,212.23× |
| page | `check shrink u32` | 1,500,970.0 | 7,810.1 | 7,971.9 | 188.28× |
| page | `check shrink [256]u32` | 147,786,840.4 | 152,540.6 | 152,599.5 | 968.46× |
| page | `check shrink [][]u32` | 4,950,984.5 | 118,806.6 | 113,724.5 | 43.53× |
| smp | `check pass u32 observed` | 10,498.3 | 629.8 | 630.7 | 16.65× |
| smp | `check shrink u32` | 10,348.1 | 355.5 | 345.0 | 29.99× |
| smp | `check shrink [256]u32` | 35,163,021.0 | 79,200.3 | 79,001.0 | 445.10× |
| smp | `check shrink [][]u32` | 589,683.6 | 23,582.3 | 23,370.5 | 25.23× |

## Eight-lane AVX2 integer sampling

The search checks the first four cases individually and generates
subsequent cases eight at a time. The batch computes boundary ranks
from two contiguous rank ranges and takes a separate branch if any
lane needs a replacement random word. Property calls and failure
indices retain their original order.

In seven paired runs of an isolated SMP success workload, each run
checked 400,000 distinct seeds with 100 observable samples per seed.
The median went from 640.0 to 476.8 ns per check (1.34×). All 14
runs produced checksum `44902785908839589`.

The full benchmark alternated the initial, previous and eight-lane
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op. Several
shrink medians increased by 1–5% in this round. The individual
SMP nested-slice results ranged from 23.3–32.9 µs before the change
and 23.6–30.0 µs after it.

| allocator | benchmark | initial | previous | eight lanes | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 814,669.5 | 639.5 | 497.8 | 1,636.54× |
| page | `check shrink u32` | 1,515,519.0 | 7,921.0 | 8,019.3 | 188.98× |
| page | `check shrink [256]u32` | 148,545,686.5 | 153,515.0 | 154,583.3 | 960.94× |
| page | `check shrink [][]u32` | 4,972,415.9 | 113,882.3 | 117,658.3 | 42.26× |
| smp | `check pass u32 observed` | 10,549.2 | 641.7 | 495.9 | 21.27× |
| smp | `check shrink u32` | 10,435.2 | 349.1 | 360.5 | 28.95× |
| smp | `check shrink [256]u32` | 35,262,326.9 | 79,320.5 | 80,544.1 | 437.80× |
| smp | `check shrink [][]u32` | 615,640.6 | 23,532.3 | 24,758.3 | 24.87× |

## Direct integer failure reports

The plain integer search now builds its failure report from two
fixed-size choice pairs and stack-formatted decimal values. It owns
the choices and displays in one allocation. During shrinking, a
decrease that keeps the class can evaluate the lower rank directly.

Each run of the isolated SMP workload ran 300,000 checks, cycling
through seeds 0–4. Across seven pairs, the median for a zero shrink budget
fell from 183.7 to 58.8 ns per check. With the default budget, it fell
from 233.6 to 122.9 ns per check. Property call counts, shrink evaluation
counts and the checksums of the choices, displays and outcomes were
identical within each budget.

The full benchmark alternated the initial, previous and direct-report
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | direct integer report | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 791,518.5 | 491.3 | 491.8 | 1,609.43× |
| page | `check shrink u32` | 1,509,411.1 | 7,877.3 | 7,535.6 | 200.30× |
| page | `check shrink [256]u32` | 147,493,371.3 | 153,115.5 | 153,686.6 | 959.70× |
| page | `check shrink [][]u32` | 4,950,727.9 | 115,481.8 | 114,430.9 | 43.26× |
| smp | `check pass u32 observed` | 10,616.8 | 490.1 | 492.3 | 21.57× |
| smp | `check shrink u32` | 10,287.1 | 356.1 | 221.8 | 46.38× |
| smp | `check shrink [256]u32` | 35,825,489.8 | 79,091.4 | 78,911.0 | 454.00× |
| smp | `check shrink [][]u32` | 610,151.5 | 23,856.6 | 23,793.9 | 25.64× |

## Reserving trace capacity for nested integers

After the runner draws the outer length of a built-in nested integer
slice, it uses the mean row length to reserve trace entries and spans.
The estimate stays within the draw and element limits. Generation,
shrink replay, and report formatting use stack buffers for temporary
values with larger requests falling back to the caller's allocator.

Over 1,000 isolated page checks, allocation calls fell from 8,600 to
3,400 and remap calls fell from 9,000 to 1,400. Peak live bytes measured
at the caller's allocator fell from 77,908 to 67,200, excluding stack
buffers. All allocations were released. Both builds made 182,000
property calls, performed 181,000 shrink evaluations, and produced
checksum `4000`.

The full benchmark alternated the initial, previous and pre-reserved
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | pre-reserved trace | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 774,308.5 | 495.0 | 500.5 | 1,547.07× |
| page | `check shrink u32` | 1,499,245.3 | 7,599.5 | 7,562.4 | 198.25× |
| page | `check shrink [256]u32` | 147,390,194.6 | 152,936.3 | 154,553.1 | 953.65× |
| page | `check shrink [][]u32` | 4,952,862.9 | 115,907.4 | 59,083.3 | 83.83× |
| smp | `check pass u32 observed` | 10,405.0 | 494.6 | 497.0 | 20.94× |
| smp | `check shrink u32` | 10,294.3 | 219.9 | 223.4 | 46.08× |
| smp | `check shrink [256]u32` | 35,200,845.4 | 79,286.6 | 80,511.4 | 437.22× |
| smp | `check shrink [][]u32` | 609,074.8 | 23,905.4 | 20,947.3 | 29.08× |

## Sharing scratch space with nested failure reports

The runner first allocates generated values from fixed scratch space,
with an arena for overflow. After the property returns, the failure
report builder can reuse that space. For complete nested integer
traces, the formatter writes the integer values and delimiters
directly from the choices.

Over 1,000 isolated page checks, backing allocations fell from
3,400 to 2,600 and remap calls fell from 1,400 to 1,000. Peak live
bytes at the caller's allocator were 67,200 on both builds. Both
builds made 182,000 property calls, performed 181,000 shrink
evaluations, and produced checksum `4000`.

The full benchmark alternated the initial, previous and shared-buffer
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | shared buffer | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 827,717.2 | 525.8 | 500.7 | 1,653.12× |
| page | `check shrink u32` | 1,508,902.4 | 8,095.5 | 8,069.1 | 187.00× |
| page | `check shrink [256]u32` | 147,209,561.1 | 169,695.6 | 154,273.9 | 954.21× |
| page | `check shrink [][]u32` | 4,967,707.3 | 64,021.4 | 48,902.9 | 101.58× |
| smp | `check pass u32 observed` | 9,822.0 | 522.3 | 498.7 | 19.70× |
| smp | `check shrink u32` | 12,111.7 | 247.9 | 232.1 | 52.18× |
| smp | `check shrink [256]u32` | 35,338,671.9 | 87,547.3 | 78,699.4 | 449.03× |
| smp | `check shrink [][]u32` | 617,955.9 | 23,171.5 | 19,649.8 | 31.45× |

## Inlining known integer properties

When `check` receives a statically known integer property and a
configuration without regression replay, it can inline the callback in
the search and shrink loops. A runtime-selected function pointer uses
the regular entry path. Integer failure reports format both decimal
values into adjacent stack slices and copy them together.

The full benchmark alternated the initial, previous and inlined
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | inlined property | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 850,620.5 | 496.8 | 421.4 | 2,018.56× |
| page | `check shrink u32` | 1,600,492.5 | 7,770.5 | 7,408.1 | 216.05× |
| page | `check shrink [256]u32` | 153,419,232.4 | 154,628.4 | 153,831.9 | 997.32× |
| page | `check shrink [][]u32` | 5,192,001.8 | 48,760.0 | 49,255.9 | 105.41× |
| smp | `check pass u32 observed` | 10,943.2 | 499.4 | 421.3 | 25.97× |
| smp | `check shrink u32` | 10,350.0 | 229.1 | 103.8 | 99.71× |
| smp | `check shrink [256]u32` | 35,728,633.5 | 78,850.9 | 79,083.8 | 451.78× |
| smp | `check shrink [][]u32` | 614,482.1 | 19,451.9 | 19,681.1 | 31.22× |

In the separate success workload with 400,000 changing seeds and
100 checks per seed, the median over seven runs went from 475.8 to
467.6 ns per search. The checksum was `44902785908839589` in all 14 runs.

## Projecting short nested integer candidates

For built-in nested integer slices with a plain boolean property,
replays of up to four raw choices can build the candidate in fixed
scratch space. This path records the trace only for a failing
candidate and calls the property once. The singleton decrease loop
keeps the current integer class, and the deletion pass keeps decoded
values for more nested slices. A known property can remain inlined
through nested shrinking.

The full benchmark alternated the initial, previous and projected
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | short projection | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 832,494.2 | 422.9 | 420.3 | 1,980.71× |
| page | `check shrink u32` | 1,553,752.6 | 7,407.8 | 7,449.9 | 208.56× |
| page | `check shrink [256]u32` | 149,169,907.6 | 153,073.0 | 153,656.5 | 970.80× |
| page | `check shrink [][]u32` | 5,022,239.3 | 48,249.0 | 46,361.8 | 108.33× |
| smp | `check pass u32 observed` | 10,471.7 | 430.9 | 418.1 | 25.05× |
| smp | `check shrink u32` | 10,343.2 | 103.3 | 113.4 | 91.21× |
| smp | `check shrink [256]u32` | 35,278,293.1 | 78,504.0 | 78,684.3 | 448.35× |
| smp | `check shrink [][]u32` | 607,297.1 | 19,599.6 | 16,700.4 | 36.36× |

The full benchmark and 100 smoke runs passed with a 64 KiB process
stack. An out-of-line nested runner restored the previous SMP
scalar-shrink median but failed some of the stack-limited smoke runs.

## Reducing work in integer deletion and failure reporting

The reverse deletion scan skips from a row's last element span to
the row span. Accepted suffix deletions truncate the trace arrays
directly. The deletion pass can refill the same value and row buffers
for successive property calls. When an integer property is known at
compile time, the failure path also inlines the regeneration of its
original choices.

An isolated profiling run of 10,000 nested checks counted 84,000
accepted element deletions and 188,000 accepted row deletions.
They shifted 78,000 choice positions and 40,000 span positions.
An alternative that compacted the trace once per pass improved
the isolated SMP workload from 8.65 to 8.54 µs. It was dropped in
favor of the smaller changes above.

The full benchmark alternated the initial, previous and updated
revisions seven times each. All 21 runs produced checksum
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 814,110.0 | 426.8 | 421.0 | 1,933.75× |
| page | `check shrink u32` | 1,574,704.2 | 7,586.8 | 7,509.4 | 209.70× |
| page | `check shrink [256]u32` | 153,350,466.9 | 154,615.9 | 154,716.0 | 991.17× |
| page | `check shrink [][]u32` | 5,280,185.4 | 46,026.1 | 44,553.4 | 118.51× |
| smp | `check pass u32 observed` | 11,529.3 | 419.4 | 422.5 | 27.29× |
| smp | `check shrink u32` | 10,293.5 | 112.9 | 103.7 | 99.26× |
| smp | `check shrink [256]u32` | 36,003,777.9 | 78,992.4 | 79,416.9 | 453.35× |
| smp | `check shrink [][]u32` | 638,472.6 | 16,634.0 | 15,796.3 | 40.42× |

## Packing seed products and reusing row lengths

On AVX2 the two cross products in each SplitMix64 multiply share a
packed 32-bit multiply. The runner keeps the recorded pair for a
failure in the first four statically dispatched integer cases and can
inline the subsequent batch loop. The nested deletion pass keeps row
lengths alongside the decoded values and updates them on acceptance.

Across nine alternating runs over 400,000 different seeds, the seed
product change alone moved the SMP integer success median from 447.2
to 425.7 ns/check with the same checksum. The row-length change alone
moved the median for 3,000 nested SMP checks from 7,946.9 to 7,739.2
ns/check, also with the same checksum. These focused workloads use
different iteration counts from the full benchmark.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 813,486.4 | 431.3 | 388.4 | 2,094.46× |
| page | `check shrink u32` | 1,451,585.7 | 7,615.8 | 7,494.8 | 193.68× |
| page | `check shrink [256]u32` | 148,609,333.3 | 159,406.3 | 154,928.9 | 959.21× |
| page | `check shrink [][]u32` | 4,990,569.9 | 45,162.0 | 44,592.0 | 111.92× |
| smp | `check pass u32 observed` | 10,234.5 | 427.3 | 387.9 | 26.38× |
| smp | `check shrink u32` | 10,441.6 | 103.5 | 107.9 | 96.77× |
| smp | `check shrink [256]u32` | 35,442,071.5 | 82,416.4 | 80,711.9 | 439.12× |
| smp | `check shrink [][]u32` | 611,934.8 | 16,714.3 | 15,786.1 | 38.76× |

The updated SMP scalar shrink was 4.3% slower than the previous build
in the full benchmark. In an isolated comparison across 400,000
different seeds, the runner change alone moved the failure median
from 152.4 to 149.8 ns/check. The full benchmark and 50 smoke runs
passed with a 64 KiB process stack.

## Sharing the seed base and projecting nested rows

Integer batches calculate the seed base once and add fixed lane
offsets before mixing. During nested deletion, the decoder reads
the canonical ranks row by row. Candidate assembly walks the rows
before and after the deletion separately and adjusts the affected row
only when an element is removed.

For 400,000 distinct seeds, the seed-base change alone moved the
SMP success median from 412.5 to 392.0 ns/check. Across nine runs of
3,000 nested SMP checks per variant, row-based decoding moved the
median from 7,733.2 to 7,579.2 ns/check. Splitting candidate assembly
around the deletion then moved its own paired median from 7,568.8 to
7,328.7 ns/check. The checksums matched within each comparison.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 796,895.3 | 387.8 | 364.5 | 2,186.27× |
| page | `check shrink u32` | 1,564,433.8 | 7,857.0 | 7,702.4 | 203.11× |
| page | `check shrink [256]u32` | 150,091,672.3 | 157,557.8 | 154,393.0 | 972.14× |
| page | `check shrink [][]u32` | 5,056,442.8 | 44,990.4 | 44,996.6 | 112.37× |
| smp | `check pass u32 observed` | 10,316.3 | 392.2 | 365.7 | 28.21× |
| smp | `check shrink u32` | 10,316.4 | 109.2 | 109.4 | 94.30× |
| smp | `check shrink [256]u32` | 35,692,987.4 | 81,409.5 | 80,710.6 | 442.23× |
| smp | `check shrink [][]u32` | 611,223.6 | 16,156.9 | 15,698.5 | 38.94× |

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Sharing products between range scaling and rejection

Integer batches reuse the low product for rejection and the high
product for the scaled index. Bounds that are powers of two use
only a shift. Bounds of the form 2^k + 1 use a shift, an addition
and its carry. A differential test compares both results against a
widening multiply, including inputs that trigger rejection.

In nine alternating runs with 400,000 distinct seeds, the SMP
integer success median moved from 392.0 to 383.9 ns/check. The
checksums matched.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 802,563.5 | 363.5 | 354.3 | 2,265.21× |
| page | `check shrink u32` | 1,487,861.1 | 7,532.7 | 7,387.1 | 201.41× |
| page | `check shrink [256]u32` | 146,084,778.5 | 156,089.9 | 153,644.0 | 950.80× |
| page | `check shrink [][]u32` | 4,857,584.8 | 44,956.6 | 43,650.3 | 111.28× |
| smp | `check pass u32 observed` | 10,313.8 | 362.9 | 355.7 | 29.00× |
| smp | `check shrink u32` | 10,318.8 | 109.8 | 100.8 | 102.37× |
| smp | `check shrink [256]u32` | 35,191,676.9 | 80,464.0 | 79,143.9 | 444.65× |
| smp | `check shrink [][]u32` | 604,668.6 | 15,335.4 | 14,922.0 | 40.52× |

Repeating the comparison on a second logical CPU produced SMP
`check shrink u32` medians of 10,524.1, 110.1, and 100.8 ns/op
respectively. All 21 checksums matched again.

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Reserving trace entries for short nested slices

The nested integer generator reserves trace entries for any nonempty
outer slice when the configured length is within its scratch limit.
In seven runs with 3,000 distinct seeds per build, the nested SMP
median moved from 9,551.9 to 9,384.3 ns/check. A separate counted
run on those seeds recorded 11,033 versus 10,610 allocation calls
and 100,142,852 versus 98,275,591 requested allocation bytes. The
counts of property calls and evaluations and the checksums matched.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 819,380.2 | 355.0 | 354.7 | 2,310.07× |
| page | `check shrink u32` | 1,493,360.5 | 7,600.8 | 7,441.7 | 200.67× |
| page | `check shrink [256]u32` | 146,102,926.1 | 154,242.6 | 153,965.9 | 948.93× |
| page | `check shrink [][]u32` | 4,958,695.4 | 44,674.8 | 43,988.4 | 112.73× |
| smp | `check pass u32 observed` | 10,216.5 | 353.8 | 354.5 | 28.82× |
| smp | `check shrink u32` | 10,292.8 | 101.2 | 100.6 | 102.31× |
| smp | `check shrink [256]u32` | 35,144,480.3 | 78,904.8 | 78,589.1 | 447.19× |
| smp | `check shrink [][]u32` | 614,750.1 | 15,124.9 | 15,102.4 | 40.71× |

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Writing nested integer displays one row at a time

The replay formatter reserves the minimum output implied by the
shape and writes each row with one buffered write. Scalar and nested
integer reports share the decimal formatter. A test compares the
result against ordinary formatting for empty rows and wide values.

In nine paired runs of 3,000 nested SMP checks with the profiling
harness, the median moved from 7,466.5 to 6,739.3 ns/check. A separate
counted run on 3,000 distinct seeds matched the property call count,
shrink evaluation count and checksum of both display strings.
Allocation calls fell from 10,610 to 10,563 and requested allocation
bytes from 98,275,591 to 97,938,405. Peak live requested bytes were
72,576 in both builds.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 802,443.2 | 354.5 | 354.5 | 2,263.59× |
| page | `check shrink u32` | 1,462,002.8 | 7,346.6 | 7,371.6 | 198.33× |
| page | `check shrink [256]u32` | 143,751,505.1 | 152,518.3 | 154,865.1 | 928.24× |
| page | `check shrink [][]u32` | 4,835,183.4 | 43,836.9 | 44,493.3 | 108.67× |
| smp | `check pass u32 observed` | 10,630.2 | 353.7 | 353.8 | 30.05× |
| smp | `check shrink u32` | 10,436.0 | 101.0 | 101.6 | 102.72× |
| smp | `check shrink [256]u32` | 34,629,906.0 | 78,915.9 | 80,135.8 | 432.14× |
| smp | `check shrink [][]u32` | 595,014.0 | 15,076.1 | 13,957.8 | 42.63× |

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Skipping occurrence scans for integer slices

Built-in integer slices have element spans only, so the promotion
pass can skip them. The deletion pass now starts caching decoded
values at 16 integers for nested slices. A differential test covers
48-row and 65-row cases with a property that mutates the elements
and row descriptors.

For 3,000 distinct seeds, the promotion change alone reduced the
isolated nested SMP median from 8,899.1 to 8,606.7 ns/check. In a
separate isolated comparison, lowering the cache threshold reduced
the median from 9,084.1 to 8,968.9 ns/check. Checksums matched. A
counted run of the combined change matched the callback counts,
shrink evaluations, display checksums, allocation counts, requested
bytes and peak live requested bytes.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 808,433.3 | 354.7 | 355.8 | 2,272.16× |
| page | `check shrink u32` | 1,539,477.8 | 7,457.1 | 7,439.5 | 206.93× |
| page | `check shrink [256]u32` | 150,319,649.1 | 154,037.1 | 152,910.0 | 983.06× |
| page | `check shrink [][]u32` | 5,086,672.5 | 43,373.5 | 43,215.8 | 117.70× |
| smp | `check pass u32 observed` | 10,695.8 | 353.6 | 361.8 | 29.56× |
| smp | `check shrink u32` | 10,382.3 | 101.0 | 100.5 | 103.31× |
| smp | `check shrink [256]u32` | 35,699,392.0 | 80,144.5 | 78,431.3 | 455.17× |
| smp | `check shrink [][]u32` | 631,834.8 | 13,935.1 | 13,639.6 | 46.32× |

On a second logical CPU, the eight-check nested SMP median moved
from 14,707.9 to 15,108.6 ns/op. Longer runs on that CPU alternated
the two builds 11 times. For 3,000 checks with the same five seeds,
the median moved from 6,698.9 to 6,530.2 ns/check. With 3,000
different seeds, it moved from 9,053.6 to 8,829.4 ns/check.

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Formatting integer rows directly into the row buffer

The decimal formatter writes digits backwards. The nested display
formatter now assembles the row in the same direction, writing each
integer directly into the row buffer.

Across nine paired runs of 3,000 nested SMP checks, the focused
median moved from 6,498.3 to 5,866.6 ns/check with five repeating
seeds and from 8,679.3 to 8,160.1 ns/check with different seeds.
Both comparisons preserved their checksums. The counted run also
matched both display strings' combined checksum, callback and shrink
evaluation counts, allocation count and peak live requested bytes.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 835,925.0 | 354.8 | 354.8 | 2,356.05× |
| page | `check shrink u32` | 1,521,639.4 | 7,413.5 | 7,457.2 | 204.05× |
| page | `check shrink [256]u32` | 148,064,044.9 | 158,282.9 | 153,451.1 | 964.89× |
| page | `check shrink [][]u32` | 5,033,723.1 | 43,478.8 | 42,697.3 | 117.89× |
| smp | `check pass u32 observed` | 10,830.1 | 361.2 | 355.9 | 30.43× |
| smp | `check shrink u32` | 10,812.1 | 100.6 | 103.2 | 104.77× |
| smp | `check shrink [256]u32` | 35,257,976.8 | 79,326.8 | 79,576.0 | 443.07× |
| smp | `check shrink [][]u32` | 605,680.3 | 13,893.9 | 13,116.1 | 46.18× |

The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Recording random integers as pairs

Random integer runs write the same choices, ranks and skip flags
through paired slices. In the focused SMP workload, the median
for 3,000 checks with five repeating seeds moved from 7,132.7 to
6,511.0 ns/check. With 3,000 distinct seeds it moved from 8,094.8
to 8,102.7 ns/check. The checksums matched in each comparison.

The full benchmark alternated the initial, previous and updated
revisions seven times each on one logical CPU. All 21 runs produced
checksum `15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 818,379.6 | 362.8 | 354.9 | 2,305.94× |
| page | `check shrink u32` | 1,476,057.2 | 7,400.2 | 7,713.1 | 191.37× |
| page | `check shrink [256]u32` | 147,198,033.3 | 155,275.9 | 154,409.3 | 953.30× |
| page | `check shrink [][]u32` | 4,898,593.9 | 44,232.6 | 42,205.1 | 116.07× |
| smp | `check pass u32 observed` | 10,467.0 | 354.7 | 355.4 | 29.45× |
| smp | `check shrink u32` | 10,381.6 | 102.0 | 101.5 | 102.28× |
| smp | `check shrink [256]u32` | 35,334,872.8 | 79,735.1 | 79,370.6 | 445.19× |
| smp | `check shrink [][]u32` | 613,594.1 | 13,378.0 | 13,225.1 | 46.40× |

On a second logical CPU, nine runs per build moved the nested SMP
median from 13,251.5 to 13,061.0 ns/op and the nested page median
from 42,950.3 to 43,897.0 ns/op. The checksums matched again.
The full benchmark and 50 smoke runs passed with a 64 KiB process
stack.

## Focused measurements of remaining costs

An isolated SMP generator workload generated 100,000 nested integer
values with distinct seeds, without invoking the property or shrinker.
It retained the regular trace allocations, draw accounting and span
recording. Nine alternating runs produced a median of 2,209.6
ns/check with the ordinary trace writes and 1,955.4 ns/check with only
the integer choices, keys and skip writes disabled in the profiling
copy. The generated values, row lengths and draw counts had the same
checksum. The timings include generation and checksum computation in
both variants and measure the effect of removing the writes in this
harness.

For the observed SMP success workload, nine runs of 400,000 distinct
seeds compared the current eight-lane batch with two variants that
computed the extra Xoshiro state scalarly for sparse logarithmic
draws. The median was 392.1 ns/check with the current batch, 475.5
ns/check with up to one scalar lane and 499.7 ns/check with up to two.
The generated-value checksums matched in all three variants. Results
for this workload favor retaining the packed computation.

A separate comparison used AVX2 permutations to pack the relevant
states into four lanes before mixing and scatter the results back.
Its median was 522.9 ns/check against 384.7 ns/check for the current
batch (nine runs over 400,000 distinct seeds, matching checksums).
The measurements retain the eight-lane implementation and its
existing replay behavior.

Moving collection replay out of the random generation function and
reading the cached row length during deletion were also measured.
In the isolated nested workload over 3,000 different seeds, the
replay change moved the median from 8,083.5 to 8,158.9 ns/check and
the cached-row traversal from 8,146.0 to 8,151.2 ns/check. The
checksums matched in each comparison.

Keeping the deletion budget in a local variable moved the isolated
nested SMP median from 8,082.6 to 8,107.9 ns/check across 3,000
distinct seeds, with a matching checksum. Separating accepted
deletion updates from the rejection path moved its own isolated
median from 8,724.7 to 8,491.9 ns/check. In that comparison's full
benchmark, nested SMP moved from 13,128.8 to 13,066.1 ns/op and
scalar SMP shrink from 102.9 to 109.2 ns/op. The latter was below
100 times the initial build's 10,372.8 ns/op.

For the observed SMP success workload, generating two four-lane
groups for each eight-case batch took 539.3 ns/check against 384.0
ns/check for the current batch. Explicitly incrementing the seed
base between batches measured 386.2 ns/check in both builds.
Assembling the high half of the seed product with 32-bit SIMD
adds and a blend moved its isolated median from 384.2 to 378.1
ns/check. In the full benchmark on its own, scalar SMP shrink
moved from 100.2 to 110.0 ns/op, while SMP success moved from
353.9 to 348.3 ns/op. Output checksums matched in all comparisons.

## Separating early integer failures from batch failures

The integer runner reports a failure in the scalar prefix directly.
Later failures use a separate report call after the batch search.
The AVX2 seed mixer assembles the high half of its product with packed
32-bit sums and a lane selection.

In nine interleaved runs with 400,000 distinct seeds, the observed SMP
success median moved from 393.6 to 382.9 ns/check. The isolated
failure workload with five repeating seeds moved from 102.1 to
100.0 ns/check. Both workloads preserved their checksums.

The full benchmark compared the initial, previous and updated builds
alongside an experimental deletion change. Each build ran seven
times on one logical CPU, and all 28 runs produced checksum
`15923136669447836128`. The updated build includes the runner and
seed mixer changes. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 801,236.4 | 354.9 | 351.2 | 2,281.42× |
| page | `check shrink u32` | 1,463,367.4 | 7,480.1 | 7,557.0 | 193.64× |
| page | `check shrink [256]u32` | 146,011,309.3 | 155,803.1 | 153,546.3 | 950.93× |
| page | `check shrink [][]u32` | 4,924,372.9 | 43,317.1 | 43,083.0 | 114.30× |
| smp | `check pass u32 observed` | 10,504.2 | 354.0 | 351.9 | 29.85× |
| smp | `check shrink u32` | 10,425.8 | 102.1 | 101.2 | 103.02× |
| smp | `check shrink [256]u32` | 34,818,320.8 | 79,025.0 | 78,815.8 | 441.77× |
| smp | `check shrink [][]u32` | 610,023.5 | 13,475.5 | 13,449.3 | 45.36× |

The experimental deletion change reached 13,231.4 ns/op on nested
SMP and 104.7 ns/op on scalar SMP shrink. The latter is below
100 times the initial build in this comparison. In a separate
full comparison on another logical CPU, the updated build moved
SMP success from 354.0 to 349.0 ns/op, scalar shrink from 100.2 to
97.7 ns/op, and nested shrink from 13,042.3 to 13,679.8 ns/op.
All checksums matched. The updated build's full benchmark and
50 smoke runs passed with a 64 KiB process stack.

## Specializing integer slice deletions

Two profiling variants specialized the deletion code by row or element.
One also inlined candidate assembly when decoded values were cached.
In eleven paired runs of 3,000 nested SMP checks, that inlined variant
moved the median from 5,968.8 to 5,847.6 ns/check with repeating seeds
and from 8,147.0 to 8,045.5 ns/check with distinct seeds. Checksums
matched.

Each variant improved the nested SMP median in two full comparisons.
Each also missed 100 times the initial scalar SMP shrink on one logical
CPU. The table shows the initial, current and candidate times for those
comparisons, in ns/op. All full benchmark checksums matched.

| variant | logical CPU | nested SMP current | nested SMP candidate | scalar SMP initial | scalar SMP current | scalar SMP candidate |
|---|---:|---:|---:|---:|---:|---:|
| specialized with inlining | 5 | 13,389.1 | 13,279.0 | 10,283.0 | 97.6 | 104.9 |
| specialized with inlining | 6 | 13,367.9 | 13,307.8 | 10,612.9 | 100.2 | 105.0 |
| specialized | 5 | 13,511.9 | 13,222.6 | 11,234.5 | 99.8 | 103.3 |
| specialized | 6 | 13,465.5 | 13,354.1 | 10,360.6 | 101.0 | 104.2 |

Packing the rejection flags into a byte in the scalar batch moved
the isolated SMP success median from 382.7 to 386.4 ns/check across
nine runs of 400,000 distinct seeds, with matching checksums.

A follow-up on logical CPU 6 ran the initial, current and
non-inlined specialized builds 19 times each. The nested SMP
median moved from 13,585.8 to 13,399.3 ns/op. The scalar SMP
shrink medians were 10,365.3 ns/op initially, 100.0 ns/op in the
current build and 104.8 ns/op with specialization. All 57
checksums matched. This repeated the scalar shortfall on that CPU.

Separately unrolling the first two or all four scalar prefix cases
changed the isolated failure median from 98.9 ns/check to 102.4
or 99.5 ns/check, respectively. For the isolated success workload,
the same variants recorded 377.8 and 378.1 ns/check against
377.6 ns/check for the current build. The output checksums
matched in both workloads.

## Profiling the nested shrink passes

A profiling copy counted evaluations and measured elapsed TSC ticks
inside each shrink pass. Each of three runs made 30,000 nested SMP
checks. P5 used a median 70.8% of measured pass time with repeating
seeds and 75.1% with distinct seeds. It evaluated 33.0 and 36.5
candidates per check, respectively. A separate instrumented copy
measured P5 acceptance rates of 82.4% and 86.2%.

P3 evaluated 123.6 and 135.8 candidates per check but used only 8.1%
and 7.6% of measured pass time. The timing brackets themselves took
about 63 to 67 TSC ticks, so these figures indicate where pass time
is concentrated and include measurement overhead.

An approach that retained an unchanged prefix after checking
for property mutations moved the isolated nested SMP median from
5,882.3 to 6,055.9 ns/check with repeating seeds and from 8,125.3
to 8,178.4 ns/check with distinct seeds (nine runs over 3,000
checks, with matching checksums).

Generating two or three batches before invoking the property
moved the isolated success median from 387.8 ns/check to
407.9 and 410.2 ns/check respectively. All variants used
400,000 distinct seeds per run, and their checksums matched.

## Grouping trace updates for successive suffix row deletions

The deletion pass still evaluates each suffix candidate in order.
It records successive accepted suffix deletions together, then
resumes the reverse walk after the first rejected row. Only the
logical lengths change during this run because the surviving trace
prefix stays contiguous. The differential test includes a mutating
property that fails even when all rows are removed, and checks the
callback sequence both at and beyond that evaluation budget.

In nine interleaved runs of 3,000 nested SMP checks, the isolated
median moved from 5,883.9 to 5,708.0 ns/check with repeating seeds
and from 8,085.4 to 7,965.6 ns/check with distinct seeds. Both
checksums matched.

The full comparison ran the initial, previous and updated builds
seven times each on one logical CPU. All 21 checksums were
`15923136669447836128`. Values are medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|
| page | `check pass u32 observed` | 818,427.1 | 352.5 | 353.3 | 2,316.52× |
| page | `check shrink u32` | 1,671,136.3 | 7,833.8 | 8,316.2 | 200.95× |
| page | `check shrink [256]u32` | 158,652,491.5 | 156,504.5 | 165,214.6 | 960.28× |
| page | `check shrink [][]u32` | 5,452,044.0 | 43,098.0 | 46,915.3 | 116.21× |
| smp | `check pass u32 observed` | 11,077.1 | 360.4 | 352.9 | 31.39× |
| smp | `check shrink u32` | 10,983.2 | 100.6 | 101.3 | 108.42× |
| smp | `check shrink [256]u32` | 36,102,843.6 | 78,659.1 | 81,075.0 | 445.30× |
| smp | `check shrink [][]u32` | 630,652.8 | 14,377.3 | 13,987.8 | 45.09× |

On a second logical CPU, nine runs per build moved nested SMP from
13,614.5 to 13,533.1 ns/op and nested page from 43,235.8 to 42,937.8
ns/op. That run moved scalar SMP shrink from 98.8 to 98.9 ns/op
against 10,321.7 ns/op initially. SMP array shrink went from
79,355.5 to 80,747.0 ns/op. The 27 checksums matched. The full
benchmark and 50 smoke runs passed with a 64 KiB process stack.

## Extracting logarithmic ranks with one variable shift

The trial scalar batch prefixed the random word with a one and
extracted the sampled width. A positive width yields the same
leading one and random low bits. Width zero still produces rank zero.
The isolated observed SMP success median moved from 380.1 to
368.7 ns/check across nine paired runs of 400,000 distinct seeds.
Both variants produced checksum `44902785908839589`.

The full benchmark compared the initial snapshot, current build
and trial nine times each on two logical CPUs. The vector trial
improved observed SMP success from 350.0 to 338.2 ns/op and from
350.4 to 337.8 ns/op. SMP scalar shrink rose from 97.0 to 104.1
ns/op and from 98.3 to 105.4 ns/op, reaching only 99.14× and
98.74× the respective initial build. Applying the same formula to
the scalar sampler as well left that regression in place. Across
the vector-only and combined comparisons, all 108 runs produced
checksum `15923136669447836128`. The current implementation
retains its previous sampling formula because of the shrink
regression.

In a separate shrink-only harness, the vector trial moved the SMP
median from 145.6 to 138.1 ns/check and from 146.1 to 138.6 with
400,000 distinct seeds. With five repeating seeds in that harness,
the two medians moved from 116.0 to 111.5 and from 110.3 to
111.1 ns/check. Each comparison used nine runs per binary on each
logical CPU and preserved its checksum. The approximately 7%
regression in the full benchmark did not recur in this harness.

Packing the rank selection into 32-bit SIMD lanes before returning
to the wide batch made a separate comparison slower, from 378.5
to 400.4 ns/check with the same checksum. Copying a template of the
row descriptors for successive suffix deletions moved isolated
nested SMP from 5,737.1 to 5,755.0 ns/check with repeating seeds
and from 8,062.2 to 8,032.0 ns/check with distinct seeds. Neither
variant was retained.

## Separating the benchmark loops and the scalar batch search

Preventing inlining of the benchmark's entire per-property loop kept
all eight workloads and their checksum. On two logical CPUs, the
one-shift trial still increased SMP scalar shrink from 103.6 to
108.4 ns/op and from 104.1 to 109.2 ns/op. Each build ran 11 times
on each CPU. A second comparison with the initial snapshot and the
same diagnostic harness reproduced the slowdown on two other CPUs.
Separating the benchmark loops alone did not remove it.

Keeping the optimized batch search out of line in the library,
with the original harness, reduced the impact on scalar shrink.
The medians moved from 97.8 to 99.6 ns/op and from 98.9 to
99.7 ns/op, both above 100× relative to the initial snapshot.
Observed SMP success moved from 351.5 to 351.5 ns/op and from
350.1 to 351.5 ns/op, losing the gain seen with the inlined batch.
All 72 full runs in this comparison produced checksum
`15923136669447836128`.

Using the two class bits to select between pairs of ranks in the
out-of-line batch moved observed SMP success from 350.4 to
348.9 ns/op and from 350.1 to 348.3 ns/op. Scalar SMP shrink
moved from 97.6 to 100.1 ns/op and from 99.2 to 99.7 ns/op.
Both comparisons retained six cases above 100×. All 72 full
runs had the same checksum. The existing scalar implementation
was retained given the small improvement in observed success
and the slowdown in scalar shrink.

Constructing row descriptors four at a time in the cached deletion
path moved the isolated nested SMP median from 5,718.8 to
5,752.6 ns/check with repeating seeds and from 7,932.8 to 8,011.4
ns/check with distinct seeds. Each comparison ran 11 times over
3,000 checks with matching checksums. The scalar row loop was retained.

Charging successive suffix deletions together moved the corresponding
medians from 5,740.0 to 5,717.1 ns/check and from 8,007.9 to
8,053.3 ns/check. All outputs matched over 11 runs per build with
3,000 checks per run. The per-candidate budget updates were retained.

## Timing seed mixing and nested candidate construction

In a profiling copy, five runs of 100,000 observed scalar checks
with distinct seeds recorded 1.2 million eight-lane batches per run.
The medians were 154.1 TSC ticks per batch for seed mixing and
Xoshiro state initialization, 78.2 for producing the three random
words, and 73.7 for rank selection and rejection detection.
Back-to-back timing reads cost 61–66 ticks. These measurements
include fences and register barriers and do not directly partition
the latency of an uninstrumented batch. The generated-value
checksum matched a run without instrumentation.

Five runs each of 30,000 nested checks recorded 588,000 suffix
candidates per run with repeating seeds and 485,046 with distinct
seeds. The following are medians of ticks per candidate, including
one timing bracket per cell. Baseline brackets cost 61–77 ticks.

| seeds | candidate | value copy | row descriptors | property |
|---|---|---:|---:|---:|
| repeating | suffix row | 76.4 | 73.2 | 182.1 |
| distinct | suffix row | 80.2 | 74.0 | 240.6 |
| repeating | other cached deletion | 70.5 | 65.2 | 67.0 |
| distinct | other cached deletion | 70.5 | 64.6 | 69.1 |

All nested output checksums matched the earlier pass instrumentation.
The other cached-deletion timings are close to the timing overhead.
Replacing the suffix copy with explicit 32-byte blocks increased
the isolated SMP median from 5,682.9 to 5,761.3 ns/check with
repeating seeds and from 7,885.2 to 7,957.0 with distinct seeds.

Formatting four decimal digits at a time increased the isolated
nested medians from 5,807.2 to 5,894.9 ns/check with repeating
seeds and from 7,925.4 to 8,018.8 with distinct seeds. Both
isolated experiments used 11 runs per build and 3,000 checks
per run. In the full benchmark, the formatting variant moved
nested SMP from 13,433.0 to 13,440.5 ns/op on one logical CPU
and from 13,530.6 to 13,465.6 on another. Each of the initial,
current and trial builds ran nine times per CPU and produced
the matching checksum. The current copy and formatting code
was retained.

## Extracting the logarithmic rank in scalar draws

Scalar random draws now place a leading one before the random bits,
then extract the sampled width with one variable shift. A zero
width consumes no extra word. A positive width, including one,
consumes exactly one word. The SIMD batch is unchanged.

In 11 paired runs of 3,000 isolated nested SMP checks, the
median moved from 5,955.7 to 5,921.1 ns/check with repeating
seeds and from 7,921.7 to 7,904.1 with distinct seeds. The checksums
matched.

In the full benchmark, three builds ran nine times each on two
logical CPUs and 15 times each on a third. All 99 checksums were
`15923136669447836128`. The table gives the medians from the
15-run comparison in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 788,530.4 | 351.5 | 350.1 | 2,252.30× |
| page | `check shrink u32` | 1,494,455.1 | 7,586.6 | 7,504.7 | 199.14× |
| page | `check shrink [256]u32` | 147,770,534.1 | 155,942.1 | 155,304.6 | 951.49× |
| page | `check shrink [][]u32` | 4,995,060.5 | 43,321.0 | 43,093.0 | 115.91× |
| smp | `check pass u32 observed` | 10,396.3 | 350.3 | 349.3 | 29.76× |
| smp | `check shrink u32` | 10,293.1 | 98.9 | 102.7 | 100.22× |
| smp | `check shrink [256]u32` | 35,006,521.9 | 80,060.8 | 79,613.6 | 439.71× |
| smp | `check shrink [][]u32` | 612,375.5 | 13,629.6 | 12,962.0 | 47.24× |

The other two full comparisons measured nested SMP at 47.57×
and 47.63× the initial build. SMP scalar shrink was 3.8–4.8%
slower than the previous build across the three comparisons and
retained 100.22–101.34× the initial performance. The nested SMP
gain was larger in the full harness than in the isolated harness.

## Timing the original failure display

Seven instrumented runs per configuration made 30,000 nested SMP
checks each. In the default-budget runs, formatting the original
value took a median of 4,929 TSC ticks per report with repeating
seeds and 10,880 with distinct seeds. Shrinking took 7,430 and
9,963 ticks, respectively. Formatting the shrunk value took
210 and 198 ticks. Timing brackets cost about 61–64 ticks in
these runs. With a zero shrink budget, formatting the shrunk
value rose to 4,880 and 5,099 ticks, respectively. Consequently
the difference between zero-budget and default-budget runs
includes a change in the amount of report formatting.

Within the suffix deletion pass, candidate sizes from 128 to
511 integers accounted for 58% of callbacks with repeating
seeds and 54% with distinct seeds. For candidates with 256–511
integers, a property call took a median of 313 and 442 TSC
ticks, respectively, including the timing bracket. A diagnostic
property that stopped after reaching the same threshold at a
row boundary moved the isolated SMP median from 5,825.8 to
5,144.3 ns/check with repeating seeds and from 7,966.0 to
7,102.1 with distinct seeds. Each comparison ran nine times
with 3,000 checks and preserved the outputs and evaluation
counts. The benchmark still uses the original property.

## Avoiding unused seed work

Mixing the Xoshiro state word for the third draw only in each
four-lane group that needed it increased isolated observed SMP
success from 377.9 to 472.8 ns/check on one logical CPU and from
378.6 to 474.0 on another. A separate SIMD multiplication trial
that summed the cross products before adding the low product
took 383.7 and 386.4 ns/check. These comparisons each used
nine runs per build with 400,000 distinct seeds and matching
checksums.

A scalar single-sample variant mixed three state words up front
and computed the fourth only for a logarithmic rank. It changed
isolated observed SMP success from 379.7 to 375.7 ns/check and
scalar SMP failure from 146.8 to 146.8 ns/check. The full
benchmark moved nested SMP shrink from 12,869.5 to 13,335.3
ns/op and from 13,067.3 to 13,290.3 on two logical CPUs. Scalar
SMP shrink fell below 100× on one of them. All 54 full runs
had matching checksums. The current seed mixing was retained.

## Formatting with recorded integer ranks

Decoding the integer rank with masks in the existing formatter
increased the isolated nested SMP median from 5,720.5 to
5,839.9 ns/check for repeating seeds and from 7,886.9 to
8,025.4 for distinct seeds. In the full benchmark the change in
nested SMP was less than 0.3% on both logical CPUs.

Saving the original trace's ranks and reading them in the
formatter moved the isolated distinct-seed median from 7,897.9
to 7,522.6 ns/check. Digests of original and shrunk displays,
choices and evaluation counts matched in 3,000 checks of unsigned,
signed and wide nested slices. The trial exceeded the 64 KiB
stack during the full benchmark, and nested SMP was 1.4–1.7%
slower in the unconstrained full benchmark.

Storing the ranks in the existing report buffer passed a full
run with a 64 KiB stack. The isolated distinct-seed median moved
from 7,909.9 to 7,491.5 ns/check. In the full benchmark, nested
SMP was 1.0–1.3% slower and nested page was 14.3–15.0% slower.
The rank storage shared space with the formatted report.

Capping key storage at half the report buffer reduced the page
regression to 0.4–1.7%, but nested SMP was still 1.2–6.4% slower
in the full benchmark. The original display formatter was retained.

## Keeping the prefix shift in collection generation

A repeated full benchmark with the previous benchmark binary
measured SMP scalar shrink at 98.46× the initial build on one
logical CPU. The same executable had cleared 100× in three
earlier comparisons, reaching 100.22–101.34×.

Collection draws retain the prefix shift. Single-sample draws
again calculate the base and tail separately, which gives scalar
shrinking more margin. The stream comparison checks both adapters
against the standard random implementation.

Four builds ran nine times each on two logical CPUs and 15 times
each on a third. All 132 full runs produced checksum
`15923136669447836128`. Values are median SMP times in ns/op.

| benchmark | logical CPU | initial | before scalar shift | previous | updated | speedup vs. initial |
|---|---:|---:|---:|---:|---:|---:|
| `check shrink u32` | 4 | 10,523.7 | 97.1 | 102.4 | 97.5 | 107.94× |
| `check shrink u32` | 6 | 10,249.4 | 98.1 | 102.8 | 99.2 | 103.32× |
| `check shrink u32` | 7 | 10,413.2 | 97.6 | 102.3 | 99.0 | 105.18× |
| `check shrink [][]u32` | 4 | 622,849.3 | 13,459.3 | 12,933.4 | 13,268.9 | 46.94× |
| `check shrink [][]u32` | 6 | 608,315.5 | 13,511.9 | 12,920.8 | 13,377.9 | 45.47× |
| `check shrink [][]u32` | 7 | 622,862.9 | 13,490.6 | 13,078.6 | 13,365.4 | 46.60× |

Nested SMP was 2.2–3.5% slower than the previous build, and
0.9–1.4% faster than the build before the scalar shift. Page
scalar shrink was 7.2% slower on CPU 4, 0.6% slower on CPU 7,
and 0.6% faster on CPU 6. Each of the three comparisons
had six cases above 100×.

## Formatting original ranks before transferring the trace

A trial formatted the original failure directly from its recorded
ranks into the report's existing fixed storage before shrinking.
It made no additional allocation for that step. The ordinary
formatter remained available when fixed storage was insufficient.
The output digest matched over 3,000 checks of mutable unsigned,
signed and wide nested slices. A full run with a 64 KiB stack
passed.

Across 11 paired runs of 3,000 isolated checks, nested SMP moved
from 5,704.1 to 5,491.3 ns/check with repeating seeds and from
7,890.0 to 7,432.2 with distinct seeds. In the original full
harness it moved from 13,262.8 to 12,702.9 ns/op and from
13,470.6 to 13,046.0 on two logical CPUs. Scalar SMP shrink fell
below 100× on both CPUs, reaching 99.84× and 99.03×. All 54
full runs had the same checksum.

Replaying a scalar chunk deletion as a zero rank before rebuilding
its choice pair moved scalar SMP shrink from 97.5 to 97.3 ns/op
and from 99.9 to 98.5 ns/op in isolation within the full harness.
Combined with the early display it reached 100.13× on one CPU
and 99.91× on the other. Adding a conservative display-size bound
and sharing the layout validation reached 99.44× and 100.07×.
Keeping the nested failure path out of line improved nested SMP
by 4.4–6.5% but moved scalar SMP shrink below 97× on both CPUs.
The full comparisons preserved the checksums. The original
reporting path was retained.

Formatting u32 values with direct four- and eight-digit groups
increased the isolated nested median from 5,738.0 to 5,817.1
ns/check with repeating seeds and from 7,936.2 to 8,112.4 with
distinct seeds. Moving the rare rejected-lane path out of line
increased observed scalar success from 377.7 to 386.7 ns/check
and from 378.6 to 387.0 ns/check across nine paired runs of
400,000 distinct seeds on each of two logical CPUs. Both
comparisons preserved their checksums.

## Locally tracking scalar rank descent

Holding the accepted rank and remaining evaluation budget in
local variables reduced the isolated distinct-seed scalar shrink
median from 146.7 to 135.4 ns/check in nine runs of 400,000 checks.
User-space hardware counters in runs of the same harness moved
from 656 to 611 cycles, 1,799 to 1,591 instructions, and 391 to
287 branches per check. The full harness took 103.9 and
105.3 ns/op with the variant, up from 98.7 and 98.5 ns/op.
Using a single loop for the same candidate walk took 147.4
ns/check in isolation and roughly 129 ns/op in the full harness.
All candidate, report and budget checksums matched.

An isolated seed-group harness reproduced a small gain with
seeds 0–4 (108.4 to 104.4 ns/check), and a reversal with 400,000
distinct seeds (146.4 to 153.9 ns/check). The compiled harness
influenced the result alongside the seed distribution. The
existing rank descent was retained.

## Staging the original display and simplifying scalar re-expression

Before transferring a complete built-in nested integer trace to
the shrinker, the runner now formats the original ranks directly
into existing report storage when the maximum display size fits.
This preserves the original byte output and avoids copying the
keys. The buffer position advances only after formatting succeeds.
In scalar shrinking, a padded second choice is tested as zero.
Re-expression invokes the property with the current rank before
updating its integer class. Both paths preserve callback order
and evaluation counts.

Three binaries ran 11 times each on two logical CPUs. All 66
full runs produced checksum `15923136669447836128`. The updated
binary was built from the worktree after the debug-buffer fix.
The table lists the first comparison's medians in ns/op.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 800,365.5 | 351.4 | 351.2 | 2,278.95× |
| page | `check shrink u32` | 1,507,579.7 | 7,525.5 | 7,452.8 | 202.28× |
| page | `check shrink [256]u32` | 147,928,138.1 | 154,096.1 | 154,405.5 | 958.05× |
| page | `check shrink [][]u32` | 5,003,406.3 | 42,920.3 | 42,247.6 | 118.43× |
| smp | `check pass u32 observed` | 10,647.0 | 351.0 | 349.4 | 30.47× |
| smp | `check shrink u32` | 10,335.2 | 97.4 | 96.6 | 106.99× |
| smp | `check shrink [256]u32` | 35,144,554.0 | 79,087.6 | 79,420.8 | 442.51× |
| smp | `check shrink [][]u32` | 590,754.9 | 13,151.3 | 12,548.8 | 47.08× |

On the second CPU, nested SMP moved from 13,315.4 to
12,716.6 ns/op, and scalar SMP shrink from 98.4 to 98.2 ns/op.
Those cases reached 47.88× and 105.70× the initial build.
SMP fixed-array shrink was 0.4–1.0% slower than the previous
build across the two comparisons.

Debug builds produced the same digest for 3,000 reports over
mutable unsigned, signed and wide nested slices. The display
unit test checks exact output with a sufficient fixed buffer
and checks that an undersized buffer is left untouched. The
full benchmark and 50 smoke runs passed with a 64 KiB stack.

## Grouping deletions within a row

Testing consecutive deletions from the end of an individual row
and committing the trace once moved isolated nested SMP from
5,540.3 to 5,519.4 ns/check with repeating seeds and from
7,849.0 to 7,772.8 with distinct seeds. The mutation-isolation
test and full benchmark checksums passed. Full nested SMP
improved by less than 0.5% on both logical CPUs. Scalar SMP
shrink slowed by 7.7–9.1% and dropped below 100× on one CPU.
The existing inner deletion loop was retained.

## Memory operands in the SIMD seed multiplier

Loading a constant from memory for each widening low-half
product increased isolated observed SMP success from 377.4
to 608.1 ns/check on one logical CPU and from 378.3 to 609.3
on another. Using memory operands for both products took
639.8 and 640.0 ns/check, respectively. All variants used
nine runs per CPU, with 400,000 distinct seeds and matching
checksums. The register-based multiplier was retained.

The single-row deletion shortcut took 5,571.9 ns/check against
5,549.0 with repeating seeds. Nested SMP was 1.6–2.3% slower in
the full benchmark. The short decimal lookup took 8,347.9 ns/check
against 7,876.0 for distinct seeds. Its full-benchmark medians
were lower, but the isolated regression was repeatable within
that comparison. Both trials preserved their checksums. Giving
the default row limit a constant bound and allocating row
metadata together each changed the isolated medians by less
than 1%. These variants were left out.

## Reordering state initialization in the eight-lane sampler

The XOR of the first two updated Xoshiro state words cancels
two original terms. Using that relation lets the third state
word be initialized after the second output. With nine runs
per build and 400,000 distinct seeds, observed SMP success moved
from 377.8 to 372.3 ns/check on one logical CPU and from 378.0
to 372.3 on another. Changing only the expression, without
delaying initialization, took 378.9 and 379.3 ns/check.
All three variants produced checksum `44902785908839589`.

In the isolated hardware-counter runs, the reordered build used
about 1,685 cycles per check versus 1,709 in the previous build.
The instruction count rose from about 4,638 to 4,698 per check.
Combining the reordering with the one-shift logarithmic rank
reduced the observed SMP median from 348.5 to 330.2 ns/op
and from 349.2 to 329.6 in two full comparisons. Scalar SMP
shrink fell below 100× on one CPU, so the existing vector rank
calculation was retained.

Moving initialization of the second state word past the first
output increased the isolated median to 379.2 and 379.7 ns/check
against 372.6 and 372.4. The adopted order keeps the second
state word in the original position.

Three binaries ran 11 times each on two logical CPUs. All 66
full runs produced checksum `15923136669447836128`. The table
contains medians in ns/op from the first comparison.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 774,753.7 | 350.5 | 344.4 | 2,249.58× |
| page | `check shrink u32` | 1,506,676.4 | 7,533.0 | 7,955.6 | 189.39× |
| page | `check shrink [256]u32` | 149,700,521.8 | 154,180.0 | 155,272.0 | 964.12× |
| page | `check shrink [][]u32` | 5,151,403.5 | 42,533.1 | 42,941.5 | 119.96× |
| smp | `check pass u32 observed` | 10,568.5 | 350.3 | 342.7 | 30.84× |
| smp | `check shrink u32` | 10,300.3 | 97.2 | 97.4 | 105.75× |
| smp | `check shrink [256]u32` | 35,531,879.4 | 79,194.0 | 79,287.9 | 448.14× |
| smp | `check shrink [][]u32` | 611,507.4 | 12,764.3 | 12,694.1 | 48.17× |

On the second CPU, observed SMP success went from 350.7 to
342.8 ns/op, and nested SMP went from 12,999.6 to 12,667.9.
The page scalar shrink median was 5.6% slower in the first
comparison and 0.2% faster in the second. SMP scalar shrink
remained above 105× on both. The full benchmark and 50 smoke
runs passed with a 64 KiB process stack.

## Rank selection and cached deletion lengths

Using the AVX2 variable shift's zero result for a count of 64
changed the isolated observed SMP median from 372.5 to
371.1 ns/check on one CPU and from 372.8 to 371.3 on another.
Selecting ranks directly from the sign bits with AVX2 blends
took about 433 ns/check on both CPUs. Each build ran nine times
with 400,000 distinct seeds and a matching checksum.

Reading cached lengths and deriving the candidate size from the
cached value count moved isolated nested SMP from 5,572.5 to
5,530.4 ns/check with repeating seeds and from 7,398.4 to
7,306.3 ns/check with distinct seeds. The mutation-isolation
test passed. In the full benchmark, nested SMP slowed by 2.6%
and 0.7% on two logical CPUs. The original size calculations
were retained.

## Masking the logarithmic rank before shifting

With the leading bit set before the shift and the value cleared
at width zero, the eight-lane calculation uses one variable
shift. Isolated observed SMP medians went from 372.4 to
358.5 ns/check and from 373.3 to 359.6 on two logical CPUs.
All runs used 400,000 distinct seeds and preserved the checksum.
The rank change by itself increased scalar SMP shrink from
96.7 to 103.1 ns/op and from 100.2 to 104.9 in the full
benchmark. Both comparisons fell below 100× for scalar shrink.

The combined change handles the first scalar attempt separately
from the other prefix attempts. A valid check always has an
attempt at index zero, so this path can build its seed and
failure report with that index known. In an isolated failure
workload of 400,000 distinct seeds, about 54% failed on the
first attempt. The callback trace comparison also covers case
limits of one, four, and 70.

After the zero-case configuration check was verified, the final
build ran nine isolated pairs of 400,000 distinct seeds per CPU.
Observed SMP changed from 372.7 to 358.7 ns/check and from
372.7 to 358.8, with matching checksums.

The full verification used 11 runs each of the initial,
previous and updated builds on two logical CPUs. The table
lists medians in ns/op for the first CPU.

| allocator | benchmark | initial | previous | updated | speedup vs. initial |
|---|---|---:|---:|---:|---:|
| page | `check pass u32 observed` | 817,722.6 | 344.5 | 331.0 | 2,470.46× |
| page | `check shrink u32` | 1,494,847.8 | 7,464.0 | 7,589.9 | 196.95× |
| page | `check shrink [256]u32` | 147,535,251.1 | 155,813.1 | 153,801.8 | 959.26× |
| page | `check shrink [][]u32` | 4,999,106.8 | 42,397.9 | 42,490.5 | 117.65× |
| smp | `check pass u32 observed` | 10,224.6 | 342.0 | 334.5 | 30.57× |
| smp | `check shrink u32` | 10,430.7 | 97.7 | 99.3 | 105.04× |
| smp | `check shrink [256]u32` | 35,406,852.0 | 79,226.6 | 78,907.3 | 448.71× |
| smp | `check shrink [][]u32` | 611,875.9 | 12,865.6 | 12,577.6 | 48.65× |

On the second CPU, observed SMP success moved from 341.3 to
333.7 ns/op, and nested SMP shrink from 12,998.4 to 12,541.3
ns/op. Scalar SMP shrink rose from 99.6 to 102.6 ns/op,
leaving it at 100.70× the initial build in that comparison.

A third comparison ran 15 times per build. Observed SMP moved
from 342.7 to 334.2 ns/op and nested SMP shrink from 12,843.1
to 12,502.5. Scalar SMP shrink moved from 98.3 to 101.2 ns/op,
or 102.53× the initial build. All 111 full runs produced checksum
`15923136669447836128`. Six cases exceeded 100× on each CPU.
The final binary passed the full benchmark and 50 smoke runs
with a 64 KiB process stack.

## Profile after staging the original display

Seven instrumented runs per build each made 30,000 nested SMP
checks with repeating and distinct seeds. Staging was used in
80% of repeating-seed checks and in about 76% of distinct-seed
checks. The sum of the two original-display timing brackets
changed from about 4,990 to 4,457 TSC ticks per check with
repeating seeds and from 11,008 to 9,574 with distinct seeds.
The updated shrink phase took 7,757 and 10,384 ticks, of which
the deletion pass used 5,241 and 7,588 ticks. These measurements
include timing fences. The two builds produced matching
checksums for each seed schedule.

## Alternative SIMD seed layouts

Using AVX2 horizontal addition for the two cross products moved
the isolated observed SMP success median from 377.9 to
650.0 ns/check on one logical CPU and from 378.7 to 651.4 on
another. Mixing the four state words in one interleaved vector
took 414.7 and 415.8 ns/check. Each comparison used nine runs
per build with 400,000 distinct seeds and matching checksums.
The existing seed mixer was retained.

## Candidate copying and display capacity

Keeping the original offsets of surviving rows let the cached
deletion path copy its values once and compact only the edited
row. The isolated nested SMP median moved from 5,885.9 to
5,863.8 ns/check with repeating seeds and from 7,807.0 to
7,663.5 with distinct seeds. The mutation-isolation test passed.
Across two full comparisons, nested SMP changed from a 1.1%
improvement to a 0.8% slowdown, while nested page slowed by
0.8–2.4%. The current candidate copy was retained.

Trying the fixed writer whenever the minimum display size fit
improved full nested SMP by 4.3–5.9% on two logical CPUs.
In a separate workload with 3,000 distinct seeds per run and
nine paired runs, the same change reduced the median from
7,583.6 to 7,421.2 ns/check at a maximum row length of 32.
It increased the median from 39,185.1 to 41,222.5 at length
48 and from 90,573.1 to 92,785.0 at length 64. The output
checksums matched within each configuration.

The updated formatter attempts the fixed write when the maximum
size is at most one-third over capacity and the minimum size
fits. A failed write leaves the allocator position and existing
allocations intact, so the regular formatter can retry after
shrinking. Instrumented runs increased successful staging from
80% to 100% with repeating seeds and from 75.5% to 93.7% with
distinct seeds. The sum of the original-display timing brackets
moved from 4,588 to 4,243 and from 9,596 to 8,801 TSC ticks per
check respectively, including the timing fences.

In seven paired runs with 3,000 distinct seeds per run, the
updated code had the following medians in ns/check. Each pair
produced matching checksums.

| integer type | maximum row length | previous | updated |
|---|---:|---:|---:|
| `u32` | 32 | 7,578.9 | 7,330.4 |
| `u32` | 48 | 39,534.9 | 39,272.3 |
| `u32` | 64 | 91,961.8 | 91,660.9 |
| `u64` | 32 | 10,256.5 | 10,155.4 |
| `u64` | 48 | 43,861.9 | 43,468.2 |
| `u64` | 64 | 100,048.7 | 99,886.3 |

The final worktree build ran 11 times alongside each reference
build on two logical CPUs and 19 times each on a third. All 123
full runs produced checksum `15923136669447836128`. Nested SMP
moved from 12,930.9 to 12,724.1 ns/op, from 12,803.0 to
13,032.1, and from 12,836.9 to 12,820.6, respectively. That
case reached 47.66–48.93× the initial build. Scalar SMP shrink
retained 105.77–109.06×, and six cases exceeded 100× in each
comparison.

The display test covers a successful write when the maximum
size exceeds capacity and a failed partial write after an
existing allocation. Debug builds produced matching digests for
3,000 nested reports. The full benchmark and 50 smoke runs also
passed with a 64 KiB process stack.

## Writing scalar failure displays into the report allocation

Sizing each decimal display before allocation let the formatter
write directly into the report. In nine runs of 400,000 isolated
SMP scalar failures per build, the median changed from 103.0 to
111.3 ns/check with repeating seeds and from 143.9 to 145.7 with
distinct seeds. The report checksums matched within each seed
schedule.

The full benchmark ran nine times per binary and CPU with the
initial, current and trial builds. Scalar SMP shrink changed from
101.3 to 100.3 ns/op on the first CPU and from 102.9 to 102.6 on
the second. Observed SMP success changed from 330.0 to 343.7 and
from 333.7 to 332.7 ns/op. All 54 runs produced checksum
`15923136669447836128`. The existing formatter was retained.

## Sharing a bounded product between SIMD sampling classes

A lane only uses the boundary index or the logarithmic width.
The trial selected the bound and rejection threshold by class and
computed one widening product per lane. Two variants also shared
the shift for the small and full-domain classes or allowed extra
scalar retries when an unused bounded draw was rejected.

Nine interleaved runs per build and CPU used 400,000 observed SMP
checks with distinct seeds. All 72 runs produced checksum
`44902785908839589`. The medians were:

| sampler | CPU 4 (ns/check) | CPU 7 (ns/check) |
|---|---:|---:|
| existing | 358.6 | 359.2 |
| shared product | 376.5 | 377.4 |
| shared product and shift | 372.9 | 372.9 |
| shared product with extra retries allowed | 382.2 | 382.4 |

Five hardware-counter runs per build on CPU 4 measured about
4,558 instructions per check for the existing sampler and
4,858–4,894 for the trials. Branches and misses stayed at about
43.3 and 3.1 per check respectively.

The constant-bound calculations were retained.

## Placing SIMD cross products in the upper word

Masking the packed upper cross product and shifting the lower one
allows both to be added to the widening product without a shuffle
or blend. On CPUs 4 and 7, the isolated observed SMP medians moved
from 358.2 to 354.6 and from 358.4 to 353.9 ns/check respectively.
Using a shift while retaining the blend took 359.1 ns/check on
both CPUs. Computing the three products separately took 389.8 and
389.1 ns/check. Each variant ran nine times per CPU with 400,000
distinct seeds, and all produced checksum `44902785908839589`.

In the full benchmark, the selected change moved observed SMP
from 334.0 to 329.4 and from 332.0 to 330.2 ns/op. Scalar SMP
shrink reached 105.40× and 110.51× the initial build. The SMP
fixed-array median increased by 0.7–1.0%. Each of the three
builds ran 11 times per CPU, with matching full checksums.

## Rendering normalized row lengths

The layout scan now tracks whether every row length is already
within its draw bound. The formatter uses those lengths directly
when they are normalized and preserves modulo reduction for raw
replay. The display test compares both paths with ordinary
formatting for empty rows and signed 64-bit limits.

Across two CPUs, isolated nested SMP runs used 3,000 checks and
nine repetitions per seed schedule. With distinct seeds, the
medians moved from 7,479.4 to 7,341.6 and from 7,424.1 to
7,296.9 ns/check. Full nested SMP moved from 12,635.3 to
12,354.8 and from 12,831.9 to 12,437.4 ns/op in 11 runs of
each of three builds per CPU. The output checksums matched.

## First-window cost of nested SMP shrink

A diagnostic harness ran eight consecutive windows of eight
checks through the same out-of-line function. After the other
full benchmark cases, the first SMP window took 12,873 and
12,822 ns/check on CPUs 5 and 9. The second took 6,075 and
6,069 ns/check, and the remaining windows took about 5,600.
Starting with the nested case alone made the first window
take 17,384 and 16,769 ns/check. These are medians of nine runs
per mode and CPU. The regular benchmark still measures its
original first eight checks.

A repeat with Linux process fault counters recorded a median of
19 minor page faults in the first SMP window after the other
cases, one in the second and zero in later windows. Starting
with nested SMP recorded 36 in the first window. Major faults
were zero. These counters do not identify which allocation or
stack access triggered each fault.

Adding fault counters inside failure handling put a median of seven
of the 19 first-window faults in copying the original choices and
staging the display, and two in packing the final report. Ten fell
outside those brackets, which included generation, setup, teardown,
and benchmark work. The shrink phase itself had a median of zero
minor faults. This comparison used nine runs per mode on each of
CPUs 6 and 11 with matching checksums within each mode.

Using an arena for overflow from the runner's fixed trace buffer
increased the first SMP window from 12,925–13,111 to 21,885–22,228
ns/check and raised minor faults from 19 to 40. The second window
also stayed above 17,000 ns/check and incurred 32 minor faults.
An arena backing the shrinker's fixed trace buffer kept the first
two windows at 19 and one minor fault, with mixed timing changes.
Both trials matched the diagnostic checksum in nine alternating
runs per build and CPU. The existing overflow allocators were
retained.

## Combined SIMD and display changes

Each of the initial, previous, and updated builds ran 11 times on
each of CPUs 4 and 9. All 66 full runs produced checksum
`15923136669447836128`. Compared with the previous worktree,
nested SMP moved from 12,617.6 to 12,502.5 and from 12,664.0 to
12,522.5 ns/op. Observed SMP moved from 328.6 to 329.6 and
from 334.7 to 331.1 ns/op. In 11 isolated pairs with 400,000
distinct seeds each on CPUs 5 and 7, observed SMP moved from
358.4 to 353.9 and from 360.0 to 355.1 ns/check. The isolated
checksum was `44902785908839589` in every run.

Six full cases exceeded 100× the initial performance on both
CPUs. Observed SMP reached 31.67× and 30.78×, nested SMP reached
49.31× and 48.28×, and scalar SMP shrink reached 106.70× and
109.81×. Page scalar shrink was 0.3–4.5% slower than the previous
worktree. The full benchmark and 50 smoke runs passed with a
64 KiB process stack.

## Original-choice and report storage experiments

Four trials moved the original choices into fixed staging when
they fit, packed the entire report after a failed in-place remap,
packed only the remaining slices after that remap failed, or
reserved space for the visible original display plus a small tail
before shrinking. Each comparison used nine alternating runs per
binary on two logical CPUs and matched the diagnostic checksum
`6316132934040450668` and the distinct-seed checksum
`13508597053743518904`.

The first three trials left the first nested SMP window at 19
minor faults. Reserving before shrink raised it to 21 and was
slower in that window on both CPUs. Packing only the remaining
slices reduced first-window medians from 12,707.9 to 12,498.8 and
from 12,952.0 to 12,707.9 ns/check. The distinct-seed medians
changed by at most 0.4%. The existing report ownership was
retained.

## Deferring element spans for nested integer traces

The random search for built-in nested integer slices records the
choices and keys but defers element spans. On failure, the
shrinker can test successive suffix row deletions using row lengths
and decoded values. It materializes spans for the surviving trace
before testing the remaining deletions. A differential test
compares the plain and general entry points, including mutable
property inputs, budgets around the suffix-cache cutoff, and the
complete returned reports.

In the isolated diagnostic, the first nested SMP window went from
12,809.3 to 10,463.6 and from 12,793.0 to 10,499.9 ns/check on
two CPUs. The median minor fault count fell from 19 to 14 on
both. The distinct-seed medians moved from 7,268.9 to 7,102.8 and
from 7,261.6 to 7,084.1 ns/check. Each workload ran nine times
per binary and CPU with matching checksums.

The final worktree build ran in 11 interleaved rounds with both
reference builds on CPUs 4 and 9. Page nested shrink moved from
42,289.0 to 31,379.6 and from 42,718.5 to 31,180.4 ns/op. SMP
nested shrink moved from 12,570.1 to 10,389.8 and from 12,566.4
to 10,347.1 ns/op, reaching 57.92–58.59× the initial build.
Observed SMP reached 30.91–32.49× and scalar SMP shrink
108.39–108.49×. SMP fixed-array shrink was 1.6–1.9% slower than
the previous worktree. All 66 full runs produced checksum
`15923136669447836128`. The full benchmark and 50 smoke runs
passed with a 64 KiB process stack.

Extending span deferral to subsequent replay candidates left the
first-window fault count at 14. First-window SMP medians moved
from 10,394.8 to 10,327.0 and from 11,416.8 to 10,590.1 ns/check
on two CPUs, while page medians rose on both. Distinct-seed SMP
medians changed by less than 0.6%. The callback differential tests
and both diagnostic checksums matched. Deferral remains limited
to the original generated trace.

## Walking row deletions from the choice trace

A trial derived row and element offsets from the packed choices
and cached row lengths, avoiding span allocation and updates for
the remaining cached deletions. Its first nested SMP window moved
from 10,517.4 to 10,546.3 and from 11,023.5 to 10,686.6 ns/check.
Both comparisons kept 14 minor faults in the first window.
Distinct-seed medians improved by 0.6–0.7%. The callback sequence
tests and both diagnostic checksums matched. The span-based walker
was retained.

## Nested trace reservation and stack placement

Changing the initial estimate or allocation order gave results
that varied with the seed schedule. Reserving for a row length of
three-quarters of the limit increased first-window minor faults
from 14 to 24 and raised distinct-seed medians from 7,068.0 to
9,310.9 and from 7,102.1 to 9,296.7 ns/check. Reserving exactly the
estimated mean, or trimming the estimate to one third of the row
limit, raised minor faults to 16. Adding headroom to the exact
reservation left the count at 14 and changed distinct-seed medians
by less than 0.3% on both CPUs.

Increasing generation scratch from 16 KiB to 20 or 24 KiB raised
first-window minor faults to 16 and increased first-window SMP
medians on both tested CPUs. This also held when shifting 4 KiB
from the shrink buffer into the generation buffer without changing
their total size. Partitioning the original 16 KiB into independently
growable buffers raised first-window minor faults to 16 and changed
first-window SMP medians from 10,418.5 to 11,122.3 and from 10,618.9
to 11,132.4 ns/check.

Each comparison used nine paired or interleaved runs per build and
CPU for repeated and distinct seeds. The matching diagnostic
checksums were `6316132934040450668` and `13508597053743518904`.
The existing reservation and stack layout were retained.

## Carry and rejection masks in SIMD bounded draws

Computing the carry from the input and sum bits moved isolated
observed SMP from 356.6 to 361.1 and from 354.1 to 358.4 ns/check.
Replacing the rejection comparison with a shift when the threshold
is a power of two took 354.6 and 354.2 ns/check. Combining the two
took 358.1 and 358.3 ns/check. Each variant ran nine times per CPU
over 400,000 distinct seeds with checksum `44902785908839589`.
The existing comparisons were retained.

## Borrowing original choices through the suffix pass

A trial left the original choices with the runner, let the shrinker
borrow them through suffix deletion, then copied only the surviving
prefix for subsequent edits. It allocated the report after shrinking
and packed the original and shrunk choices with both displays.

First-window nested SMP medians moved from 10,383.5 to 10,392.3
and from 10,591.4 to 10,640.1 ns/check. Both CPUs still recorded
14 minor faults. Distinct-seed medians moved from 7,022.1 to 7,077.8
and from 7,016.7 to 7,095.3 ns/check. Nine paired runs per workload
and CPU matched the diagnostic checksums, and all 19 callback and
replay tests in `tests/meta4.zig` passed for the trial. The existing
choice ownership was retained.

## Deferring nested comparison keys

One trial restored the canonical keys and skip flags only after
the initial failure. Another restored them after testing suffix
row deletions, using the original choices to decode cached values.
Both kept 14 minor faults in the first nested SMP window. Compared
with the existing recorder, the first-window medians rose from
10,475–10,703 to 11,187–11,384 ns/check for restoration on failure
and to 11,249–11,453 for restoration after suffix deletion.
Distinct-seed medians rose by 7.0–7.1% and 14.5% respectively.
Both trials passed the callback and replay tests and matched the
diagnostic checksums over nine runs per workload and CPU. The
existing comparison-key recording was retained.

## Sharing the non-logarithmic collection draw

For collection integers at least eight bits wide with four
boundary ranks, the small, boundary, and uniform classes all use
one word and take its high bits. Sharing this draw while keeping
the logarithmic path separate moved isolated nested SMP from
7,030.5 to 6,742.7 and from 7,081.6 to 6,803.6 ns/check with
distinct seeds. Drawing the first logarithmic word before deciding
the class took 6,750.3 and 6,783.3 ns/check. The shared draw was
faster in the second window of eight repeated-seed checks, at
4,765.4 and 4,687.6 ns/check against 5,503.0 and 5,396.5 for the
existing sampler. Each comparison used nine runs per build,
workload and CPU with matching checksums.

The stream differential test includes `u32` and `u64`, comparing
generated values, bound/value pairs, keys, spans, resource counters,
and the next random word with the scalar generator.

The verified worktree build ran 11 times alongside each reference
build on CPUs 5 and 7. Nested SMP moved from 10,315.8 to 10,250.6
and from 10,464.9 to 10,317.1 ns/op, or 60.12–60.89× the initial
build. Observed scalar SMP reached 32.70–32.93×, and scalar SMP
shrink remained above 106×. On one CPU the page scalar medians
increased by 2.0–2.3%. All 66 full runs produced checksum
`15923136669447836128`. The full benchmark and 50 smoke runs
passed with a 64 KiB process stack.

Selecting boundary ranks by adding an offset improved isolated
distinct-seed medians by about 2.8% on two CPUs. The full nested
SMP estimates changed from 10,188.0 to 10,165.5 and from 10,230.6
to 10,248.3 ns/op. The existing rank lookup was retained.

## Sixteen-lane AVX2 integer sampling

The scalar search keeps its initial sequential cases and evaluates
the suffix in sixteen-lane batches. The lane tests compare each
result with the scalar sampler and exercise product rejection and
seed wraparound. With 400,000 distinct seeds per isolated run,
twelve lanes took 474.9–488.4 ns/check and thirty-two lanes took
401.8–402.7. Eight lanes took about 354 ns/check. Sixteen lanes
took 344.8–354.8 across the same comparisons. All variants matched
checksum `44902785908839589`.

Inlining the sixteen-lane search enlarged the benchmark's main
stack frame from 27,328 to 28,384 bytes and produced intermittent
crashes in the nested smoke case at 64 KiB. Recomputing a lane's
seed only after rejection or failure reduced the frame to 28,064
bytes, but one of 100 stack-limited smoke runs still crashed.
Separating the batch search from the caller reduced the main
frame to 26,880 bytes. That build passed the full benchmark and
100 stack-limited smoke runs from the verified worktree.

In 11 interleaved rounds with each reference build on CPUs 4 and
9, the out-of-line search moved observed scalar SMP from 328.2 to
319.5 and from 328.4 to 319.3 ns/op. It reached 33.38–34.32×
the initial build. Nested SMP reached 62.06–63.18×. Scalar SMP
shrink was 3.4–5.3% slower than the previous build and remained
at 104.09–104.64×. All 66 full runs produced checksum
`15923136669447836128`. The timed trial and verified worktree
benchmark had identical machine code sections.

## Scheduling seed mixing in the sixteen-lane batch

Mixing the state word used only for the third Xoshiro output before
producing the first output moved isolated observed SMP from 355.0
to 348.6 and from 354.7 to 348.7 ns/check on CPUs 8 and 10.
Five counter runs on a separate CPU measured about 1,608 to
1,584 cycles/check with about 4,960 instructions in both builds.
Moving the second state word later gained about 1 ns/check, and
selecting the non-logarithmic ranks before the third draw took
406.6–407.0 ns/check. Further orderings of the four initial words
were slower than mixing the third-output word before the first
output in both repeated comparisons. The isolated timing runs
used 400,000 distinct seeds and checksum `44902785908839589`.

Two equivalent arrangements of the upper multiplication product
were slower on both CPUs. Recomputing seeds on the rare retry or
failure path had mixed effects. Outlining retry handling, storing a
packed retry mask, and looping over rejected lanes all slowed the
isolated workload on both tested CPUs.

Compacting logarithmic lanes with a scalar gather and scatter
raised isolated medians from about 356 to 573 ns/check. Compacting
only the seed for the third word with AVX2 permutations took
468.3–475.4 ns/check against 354.6–360.4. These experiments kept
the same generated output and were left out.

In the full benchmark, observed SMP moved from 319.9 to 314.7,
from 320.1 to 314.5, and from 320.5 to 314.0 ns/op. Nested SMP
changed by −1.9% to +2.5% across those comparisons, and scalar
SMP shrink was 2.2–3.7% slower while remaining at 100.72–107.38×
the initial build. Each build ran 11 times on CPUs 8 and 10 and
17 times on CPU 6. All 117 runs produced checksum
`15923136669447836128`. The final binary matched the timed
trial's machine code and passed the full benchmark and 100 smoke
runs with a 64 KiB process stack.

For scalar failure displays, explicitly inlining both formatter
calls increased distinct-seed medians from 143.0–143.8 to
146.8–147.5 ns/check. Outlining both took 154.4–155.6 ns/check.
Both variants also slowed the repeating-seed workload. Nine paired
runs per build, CPU, and seed schedule matched the report checksums.

## First-window costs after collection sampling changes

In 15 instrumented runs on each of CPUs 5 and 7, the generation
and initial property call took about 14,500–14,800 TSC ticks per
check in the first eight-case SMP window and about 5,800 in the
eighth window. Copying original choices and preparing their
display took about 12,800–12,900 versus 4,200–4,300 ticks. The
shrink phase took about 9,900–10,100 versus 7,700, and packing
the report took about 2,200–2,300 versus 300. The diagnostic
checksum matched in every run. Measurements include timing
fences, which took a median of 82 ticks per bracket.

Separating the original report preparation into two timing
brackets measured about 6,000–6,200 ticks for allocating and
copying the original choices in the first SMP window and about
560–570 in the eighth. Preparing the original display took about
6,700–6,800 in the first window and 3,730–3,740 in the eighth.
The diagnostic checksum matched across 15 runs on each CPU.

## Reusing heap-backed original choices for the report

Five of the first eight nested checks already had heap-backed
choice buffers. A trial kept these allocations with the runner
while the shrinker borrowed their choices for suffix deletion.
It then copied only the surviving choices into the shrinker's own
storage and used the original allocation for the report.

The diagnostic's first SMP window moved from 10,060.4 to 8,808.0
and from 9,936.3 to 8,797.9 ns/check. Minor faults fell from 14 to
six on both CPUs. Distinct-seed medians improved by 0.7–0.8%.
The callback and replay tests and the full allocation-failure
sweep passed for the version that tracks the borrowed slice
separately from owned storage.

In the full benchmark that version moved nested SMP from
10,005.3 to 8,169.3 and from 10,052.9 to 8,193.0 ns/op. Page
nested shrink improved by 26–27%. Scalar SMP shrink reached
98.75–99.45× the initial build in those comparisons. The timed
trial retained the usual checksum in all 66 runs and passed the
64 KiB full benchmark and 100 smoke runs. A follow-up variant
explicitly initializes any exposed capacity left in the report's
allocation.

The initialized variant kept six first-window minor faults and
reduced that window from 9,996.5 to 8,209.4 and from 9,958.9 to
8,330.9 ns/check. Distinct-seed medians increased 0.4–1.1%. Its
full nested SMP medians reached 8,211.9 and 8,254.4 ns/op, or
73.12–74.99× the initial build. Scalar SMP shrink reached
98.07–98.86× in those comparisons. Restoring the previous SIMD
seed order in this trial moved scalar SMP shrink to 95.52–97.19×.
All 88 full runs produced the same checksum, and the initialized
variant passed the full allocation-failure test sweep. Adoption
was deferred until scalar shrink could also clear 100×.

Reusing the scalar zero-rank fast path when P2 sets the second
choice to zero preserved the callback sequence and checksum.
With report allocation reuse included, scalar SMP shrink still
reached only 98.37–98.42× in two full comparisons. The current
worktree reached 99.69× in one of the later comparisons, despite
clearing 100× on CPUs 6, 8, and 10 in the scheduling comparison.

## Compact scalar shrink state with nested report allocation reuse

The scalar shrinker keeps the normalized choice values and rank
while trying candidates, then restores the choice bounds when it
builds the final pair. The rank descent holds the candidate value
and remaining budget in locals until the pass ends. Keeping just
the compact state increased isolated repeating-seed medians from
100.6–100.7 to 111.1–111.5 ns/check. Combining it with local rank
descent moved them to 95.5–95.8 and moved distinct-seed medians
from 142.8–143.3 to 135.4–136.2 ns/check. Nine runs per build,
seed schedule, and CPU produced matching report checksums. Two
budget-window alternatives improved distinct seeds but left
repeating seeds slightly slower than the heap-reuse reference.

The final worktree reuses the original choice allocation for a
heap-backed nested failure. Until the suffix deletion pass finishes,
the shrinker reads the original choices through a borrowed slice.
It copies the surviving prefix before applying later edits, and
the runner takes ownership of the heap block only once it can
pack the report. A unit test checks that any exposed slack is
zero-filled. The differential and allocation-failure suites
passed with both changes enabled.

Eleven interleaved runs per build on CPUs 4 and 9 used the initial,
previous, and final worktree builds. All 66 runs produced checksum
`15923136669447836128`. The final medians were:

| case | CPU 4 previous / final (ns/op) | CPU 9 previous / final (ns/op) |
|---|---:|---:|
| SMP `check pass u32 observed` | 314.5 / 314.8 | 314.3 / 316.2 |
| SMP `check shrink u32` | 101.5 / 93.7 | 101.7 / 95.4 |
| SMP `check shrink [][]u32` | 9,932.6 / 8,071.5 | 10,092.9 / 8,155.5 |
| page `check shrink [][]u32` | 31,149.1 / 24,174.5 | 31,087.8 / 25,288.0 |

Six of the eight cases cleared 100× the initial build on both
CPUs. Nested SMP reached 75.27–76.45× and scalar SMP shrink reached
108.90–110.22×. Observed scalar SMP reached 32.19–33.87×.
The full benchmark and 100 smoke runs passed with a 64 KiB
process stack.

In a follow-up profile with heap reuse enabled, the first nested
SMP window spent about 190 TSC ticks per check before preparing
the original display, down from about 6,000–6,200 for this stage
with a separate choice allocation. The remaining first-window
medians included about 15,000–15,200 ticks for generation and the
initial property call, 8,300–8,500 for preparing the original
display, and 10,500–10,600 for shrinking. Fifteen runs on each
of two CPUs produced the same diagnostic checksum. The timings
include the fence overhead of the instrumentation.

## Writing nested displays and allocating the generated rows

Writing the original display into the retained heap block and
moving it to its final position increased the first eight-case SMP
median from 8,244.5 to 8,890.6 and from 8,219.4 to 8,977.1 ns/check.
Keeping the display in place and laying out the shrunk choices
after it took 8,662.8 and 8,573.8 ns/check. The latter layout
improved distinct-seed medians by 0.7–2.4%. Both retained six
minor faults in the first window.

Replacing the fixed writer with a direct slice writer gave mixed
results. Formatting each integer forward in that writer increased
distinct-seed medians by about 5–7%. Reusing decimal strings for
the two greatest ranks improved the first SMP window, with mixed
distinct-seed results. Reserving one contiguous value buffer for
generated rows preserved the reports and left six first-window
minor faults. Its distinct-seed medians changed by less than 1%.
These trials used nine runs per build, CPU and seed schedule with
matching diagnostic checksums. The established display and row
allocation paths were retained.

Using the recorded row lengths directly and estimating the display
size without a separate layout scan improved distinct-seed medians
by about 1.9%. The first-window medians increased from 8,231.9 to
8,496.1 and from 8,260.8 to 8,568.8 ns/check. The diagnostic
checksums matched over nine runs per variant and CPU.

## Storing narrow integer batch ranks

The batch stores ranks in 32-bit lanes for integer types up to
32 bits. Seed derivation and bounded arithmetic still use the full
word. In counter runs with 400,000 distinct seeds, the storage-only
change moved from about 1,591–1,592 to 1,570–1,571 cycles/check on
two CPUs. Instructions rose from about 4,960 to 5,089 per check.
Moving rank selection into narrow lanes gave similar isolated
results. Its full nested-SMP median varied from a 0.7% improvement
to a 2.8% slowdown, so selection stays in the full-width code.
The lane-by-lane values and benchmark checksums matched.

Packing the rejection flags or deriving seeds only for a retry or
failure increased isolated medians by about 1.5–3.3 ns/check.
Those changes stayed outside the worktree.

In the final worktree build, observed scalar SMP moved from
317.4 to 314.6 and from 318.4 to 314.2 ns/op on CPUs 6 and 11.
Scalar SMP shrink reached 111.53–111.60× the initial build, and
nested SMP reached 73.18–74.48×. The same comparison measured the
nested medians 0.6% lower and 0.5% higher than the preceding build.
All 66 full runs, 11 per build and CPU, produced checksum
`15923136669447836128`. The final build passed the full benchmark
and 100 smoke runs with a 64 KiB process stack.

## Splitting the sixteen-lane sampler into two eight-lane calls

The split sampler preserves sixteen cases per batch and combines
both halves before invoking the property. The lane differential
test passed for both the inline and outlined versions. Nine runs
per version on each CPU used 400,000 distinct seeds per run. All
54 runs produced checksum `44902785908839589`.

| sampler | CPU 4 (ns/check) | CPU 9 (ns/check) |
|---|---:|---:|
| existing | 346.4 | 346.6 |
| two inline halves | 381.6 | 381.7 |
| two outlined halves | 473.3 | 473.4 |

Five counter runs per version on CPU 7 measured median cycles per
check of 1,581, 1,720, and 2,142 respectively. The inline split
reduced instructions per check from 5,090 to 4,798. In static
disassembly its batch function had 292 instructions with
stack-relative SIMD operands, up from 255 in the existing build.
These static counts include cold code. Both trials stayed outside
the worktree.

An independent trial replaced per-lane rejection handling with
scalar replay of the entire batch when any lane rejected. The two
variants differed in where they reduced the rejection flags.
Their isolated medians increased from 347.6–347.8 to 362.7–363.8
ns/check on CPUs 5 and 7. All 54 runs used 400,000 distinct seeds
and matched the same checksum. The per-lane path was retained.

## Separating generation, property calls, and original formatting

Starting from the narrow-rank worktree, a profiling copy subdivided
the nested SMP generation and original-display timings. The harness
kept the first eight checks in their normal position after the
other benchmark cases, then repeated the same schedule for seven
more windows. The regular and instrumented copies each ran 15 times
per CPU. The extended harness checksum was `6316132934040450668`
in all 60 runs.

| stage (TSC ticks/check) | CPU 5 first / eighth | CPU 7 first / eighth |
|---|---:|---:|
| Generation and property call, including wrapper | 15,021 / 6,053 | 14,688 / 6,048 |
| Generation before the property | 14,155 / 5,448 | 13,894 / 5,443 |
| Property call and step cleanup | 646 / 415 | 595 / 420 |
| Entire original-display staging | 6,960 / 4,249 | 6,857 / 4,249 |
| Display layout scan | 282 / 236 | 282 / 236 |
| Formatting and writing the original display | 6,411 / 3,741 | 6,314 / 3,752 |
| Shrinking | 10,373 / 7,713 | 10,209 / 7,677 |

The brackets include timing fences costing a median of 82 ticks
per back-to-back read. The more detailed brackets are nested, so
the rows cannot be added together. The fixed writer was tried
for all eight checks in both windows. The uninstrumented first
window took 8,292 and 8,499 ns/check on the two CPUs.

A separate copy used process fault counters in those brackets.
On both CPUs the first-window medians were six minor faults in
total, five before the property during generation and one during
report packing. The original-display and shrink brackets had
zero. The second and eighth windows also had zero. The results
used 15 runs per CPU, all with the same extended harness checksum.
The counters locate the faults in a phase without identifying the
allocation or write that caused them.

Two collection-sampler trials consumed the class and its first
bounded word before choosing the sampling path. One called the
existing PRNG transition twice. The other simplified the XORs
across both Xoshiro256++ transitions and updated the state once.
Both passed the differential test for values, trace metadata,
resource limits, and the next random word. All 90 extended
benchmark runs matched checksum `6316132934040450668`.

| sampler | CPU 5 first / eighth (ns/check) | CPU 7 first / eighth (ns/check) |
|---|---:|---:|
| existing | 8,401.0 / 4,379.6 | 8,447.3 / 4,399.6 |
| two standard transitions before class selection | 8,314.5 / 4,380.8 | 8,404.6 / 4,387.1 |
| simplified pair of transitions | 8,870.5 / 4,457.3 | 8,494.9 / 4,412.1 |

The standard pair improved the first window by about 0.5–1.0%.
The existing sampler stayed in the worktree.

## Locating the first generation page faults

Finer process-counter brackets recorded the same split in all
30 runs across CPUs 5 and 7. In the first eight SMP checks, growing
the choice array during the initial reservation faulted once, and
the integer sampling and write loop faulted four times. The row
and value buffer allocator calls, later trace reservations, and
growth of the key and skip arrays recorded zero faults. Report
packing accounted for the sixth fault. All 30 runs matched the
extended harness checksum `6316132934040450668`.

Separately, 18 `perf` runs sampled every minor fault between
monotonic timestamps bracketing the original full benchmark's
eight SMP nested checks. In each run, the instruction addresses
put four faults at stores into the choice pairs, one at the copy
during reservation, and one at the copy during report packing.
The six fault addresses were consecutive 4 KiB pages. All 18
runs matched the original full benchmark checksum
`15923136669447836128`.

A trial wrote each choice pair with a vector store. Another also
used a vector store for the two keys. Both passed the generation
differential test. In the extended harness, the choice-only trial
improved the first window by 1.8–4.1% and slowed the eighth window
by 0.7–1.1%. Adding the key store produced mixed first-window
results and slowed the eighth window by 1.5% on both CPUs.
All 90 runs matched checksum `6316132934040450668`.

In the original full benchmark, the choice-only trial moved
nested SMP medians from 8,238.1 to 8,160.5 ns/op on CPU 5 and from
8,428.5 to 8,220.6 ns/op on CPU 7. The initial, previous, and trial
builds ran 11 times per CPU, and all 66 runs matched checksum
`15923136669447836128`. Six cases still cleared 100×. The trial's
nested SMP speedup was 75.29–76.70× and its observed scalar SMP
speedup was 32.81–33.08×.

With 3,000 distinct nested SMP seeds per run, the choice-only trial
moved from 6,769.4 to 6,709.0 ns/check and from 6,818.2 to 6,786.7
ns/check. All 60 runs matched checksum `13508597053743518904`.
The worktree uses the choice-only store on AVX2 when the compiler's
choice field layout matches the four words. Its benchmark machine
code matched the timed trial. The full benchmark and 100 smoke
runs passed with a 64 KiB process stack.

## Packed decimal digits in nested displays

Three trials converted four base-100 digits at once using 16-bit
lanes. Two wrote four or eight decimal digits using separate
paths. The third wrote ten digits and trimmed the leading zeros.
Each matched the existing formatter for decimal boundaries and
100,000 pseudorandom `u32` values.

In 15 interleaved runs per build and CPU, the first two trials
slowed the first SMP window by 4.6–6.9% and the 3,000-seed workload
by 3.1–5.5%. The ten-digit variant improved the distinct-seed
medians from 6,826.3 to 6,754.2 and from 6,818.7 to 6,712.4
ns/check. Its first-window medians increased from 8,616.4 to
8,806.6 and from 8,354.6 to 8,795.4 ns/check. Its eighth-window
medians increased by about 11% on both CPUs. All 150 runs of each
harness matched checksums `6316132934040450668` for eight-case
windows and `13508597053743518904` for distinct seeds.

A separate trial wrote a comma before every backwards-formatted
element and overwrote the first comma with the row opener. It
passed the display test for empty rows and wide values. First
SMP windows changed from 8,144.3 to 8,473.6 and from 8,382.1 to
8,300.8 ns/check. Distinct-seed medians rose from 6,787.1 to
6,871.7 and from 6,889.0 to 6,899.7 ns/check. All 60 runs per
harness matched the respective checksum above. The worktree
kept the existing decimal and delimiter code.

## Scalar products inside SIMD seed mixing

One trial performed each complete SplitMix64 mix using scalar
register multiplies and then packed the lanes. A second retained
the vector shifts and XORs but used scalar multiplies for both
products. A third kept the packed products and associated the
three partial-product additions in a different order. The lane
differential test passed for all builds. Each timed run used
400,000 distinct seeds, with nine runs per build on CPUs 4 and 9
and five counter runs per build on CPU 7. All 92 checksums were
`44902785908839589`.

| seed mixer | CPU 4 (ns/check) | CPU 9 (ns/check) | CPU 7 (cycles/check) | CPU 7 load / store dispatches per check |
|---|---:|---:|---:|---:|
| existing | 346.8 | 347.9 | 1,575.9 | 535.8 / 294.2 |
| scalar mix | 500.2 | 501.3 | 2,260.5 | 586.9 / 502.4 |
| scalar products only | 578.0 | 578.9 | 2,612.9 | 611.4 / 511.7 |
| reassociated packed products | 347.7 | 348.4 | 1,573.3 | 541.6 / 306.7 |

AMD IBS operation samples from a separate run of 3,000,000
checks per build located 6,987 samples in the existing batch
search. Of these, 826 had a multiply mnemonic and 978 had a
stack-relative operand, including 948 with an XMM or YMM operand.
Reassociating the additions yielded 825 and 1,104 respectively
out of 6,960 batch samples. These are sampled instruction
locations. They do not measure how long each instruction class
stalled, and load/store dispatch counts include non-stack work.
The packed multiply code stayed in the worktree.

## Evaluating the integer sampler's smaller groups immediately

The earlier split sampler combined the results of its two halves
before calling the property. These trials instead invoked the
property for each group before generating the next, maintaining
the original callback order and returning on the first failure.
They kept the sixteen-case outer loop. The differential tests for
four, eight, and twelve lanes compared the lane seeds and sampled
values with the scalar path, including wrapping attempt indices.

| groups per outer iteration | CPU 4 (ns/check) | CPU 9 (ns/check) | CPU 7 (cycles/check) | CPU 7 load / store dispatches per check |
|---|---:|---:|---:|---:|
| 16 | 348.2 | 346.7 | 1,567.4 | 535.3 / 294.0 |
| 4 + 4 + 4 + 4 | 490.8 | 491.6 | 2,229.7 | 295.9 / 150.6 |
| 8 + 8 | 365.5 | 365.0 | 1,673.8 | 287.2 / 112.7 |
| 12 + 4 | 475.0 | 475.6 | 2,164.4 | 474.4 / 260.1 |

All 92 runs used 400,000 distinct seeds and matched checksum
`44902785908839589`. The two eight-lane groups reduced the stack
reservation in the batch function from `0x7a0` to `0x480` bytes,
and SIMD instructions with stack-relative operands from 255 to
143 in static disassembly. Despite fewer load and store dispatches,
the eight-lane groups took about 5% longer in the isolated workload.

The next trials derived all sixteen seeds together before evaluating
two eight-lane groups. One also mixed the first Xoshiro state word
for all sixteen lanes up front. On CPUs 5 and 7, the existing sampler
took 347.4 and 351.2 ns/check. Deriving seeds together took 354.3
and 357.2, and mixing the first state word together took 348.0
and 349.8. The latter reduced retired instructions from about 5,090
to 4,650 per check, with about 361 loads and 138–139 stores versus
535–536 loads and 294 stores for the existing build. The median
cycle counts differed by less than 0.5% on the two CPUs. All 72
runs matched the same checksum. The worktree kept the original
sixteen-lane sampler.

An order-sensitive workload separately checked 311,296 calls to
the runner per build, covering every failure position and an
all-pass case at each of ten budgets for 1,024 seeds. It checked
the callback count and failure index and included the callback
values in order and the original failure choices in its digest.
All six builds produced digest `8650362126247434839`.

## Skipping the third draw when it cannot affect the rank

The third PRNG word can affect an integer rank only when the
logarithmic class has an accepted width of at least two. Widths
zero and one produce fixed ranks, and rejected widths fall back to
the existing scalar replay. Of 38,400,000 `u32` lanes (400,000
distinct seeds, six batches per seed), 9,017,162 needed the third
word. No logarithmic widths rejected in that diagnostic. The
share of groups that needed no third word was 34.27% for four
lanes, 11.75% for eight lanes, and 1.40% for sixteen lanes.

| third-word computation | CPU 4 (ns/check) | CPU 9 (ns/check) |
|---|---:|---:|
| existing, unconditional | 350.2 | 347.2 |
| conditional four-lane groups | 446.9 | 443.4 |
| conditional eight-lane groups | 384.8 | 380.2 |
| conditional sixteen-lane group | 362.5 | 361.1 |
| condition in each immediately evaluated half | 403.3 | 400.7 |

Each of the 90 runs used 400,000 distinct seeds and matched
checksum `44902785908839589`. The differential lane tests
also passed, and all four trials matched the preceding ordered
runner digest. In five hardware-counter runs per build on
CPU 7, branch misses rose from 3.10 per check to 13.23, 4.71,
3.17, and 4.75, respectively. The sixteen-lane gate increased
total branches from 38.49 to 50.41 and cycles from 1,569 to
1,623 per check while leaving the instruction count close to
5,090. All 25 counter runs matched the same checksum. The
worktree retained unconditional vector computation of that word.

## Timing the accepted nested deletion updates

After the vector choice-store change, a profiling copy measured
cached deletion candidates in the first and eighth nested SMP
windows. The original first window still ran after the other
benchmark cases. There were 161 suffix candidates and 96 other
cached deletion candidates per eight-check window. There were 71
accepted deletions outside the suffix walk and eight suffix trace
updates. All 60 runs of the regular and instrumented copies had
checksum `6316132934040450668`.

| stage (TSC ticks per candidate or update) | CPU 5 first / eighth | CPU 7 first / eighth |
|---|---:|---:|
| Suffix value copy | 122 / 110 | 124 / 113 |
| Suffix row descriptors and cursor | 112 / 96 | 114 / 96 |
| Suffix property | 265 / 223 | 266 / 222 |
| Other cached value copy | 96 / 93 | 96 / 94 |
| Other cached row descriptors | 88 / 86 | 88 / 87 |
| Other cached property | 96 / 88 | 97 / 88 |
| Accepted non-suffix trace update | 117 / 110 | 118 / 110 |
| Suffix trace update including taking ownership | 144 / 118 | 138 / 113 |

Back-to-back timing reads took a median of 82 ticks in each
window. The brackets include this overhead and alter the measured
execution. In particular, the smaller entries are too close to
the timing overhead to infer their standalone durations.

One trial adjusted span offsets while copying the spans, instead
of copying the suffix and then walking it again. A second also
combined copying the choices, keys, and skip flags into one loop.
Each passed all 19 callback and replay tests, including mutable
nested candidates. Over 15 runs per build and CPU, the spans-only
trial moved first-window SMP from 8,828.0 to 8,700.4 and from
8,370.9 to 8,581.3 ns/check. Its distinct-seed medians moved from
6,817.4 to 6,788.6 and from 6,812.0 to 6,736.9 ns/check. Combining
the trace copies took 8,416.0 and 8,377.1 in the first window and
6,870.0 and 6,810.8 with distinct seeds. All 90 runs of each
diagnostic matched their respective checksums.

In the original full benchmark, the spans-only trial increased
nested SMP medians from 8,248.1 to 8,274.5 ns/op on CPU 4 and
from 8,218.1 to 8,266.9 on CPU 9. The trial with both loops
changed took 8,618.9 and 8,566.3 ns/op. The four builds ran 11
times per CPU, with checksum `15923136669447836128` in all 88
runs. The current worktree reached 76.30–77.04× the initial
build for nested SMP and 33.80–33.95× for observed scalar SMP.
Six of eight current cases cleared 100× on both CPUs. Both
compaction trials stayed outside the worktree.

## Restoring only modified suffix-candidate input

Successive suffix candidates read shorter prefixes of the same
decoded value buffer. One trial compared the mutable prefix with
its saved values and copied it only if modified by the property.
Another also compared the row descriptors with a private template.
A third compared 32-byte blocks and restored only modified blocks
and the short tail. All three passed the 19 callback and replay
tests, including properties that mutate values and descriptors.

| restoration | CPU 5 first window / distinct (ns/check) | CPU 7 first window / distinct (ns/check) |
|---|---:|---:|
| existing copy | 8,384.8 / 6,838.9 | 8,370.9 / 6,816.0 |
| compare values | 8,552.5 / 6,841.7 | 8,514.9 / 6,814.1 |
| compare values and descriptors | 8,716.6 / 6,792.9 | 8,458.5 / 6,794.8 |
| repair modified blocks | 8,908.1 / 6,911.0 | 8,772.9 / 6,909.1 |

The comparison ran 15 times per build, CPU, and workload. All
120 runs of each workload matched checksum `6316132934040450668`
for the extended benchmark and `13508597053743518904` for
distinct seeds. The worktree retained unconditional restoration.

## Reordering the writes in random integer rows

Three trials filled the skip flags before sampling, sampled two
integers before writing their trace entries, or combined those
changes. Each preserved the generated values, choices, keys,
spans, resource counters, and next PRNG word in the differential
test. The isolated comparisons ran 15 times per build, CPU, and
workload. All 120 runs of each workload matched checksum
`6316132934040450668` for the eight-case windows and
`13508597053743518904` for 3,000 distinct seeds.

| write schedule | CPU 5 first window / distinct (ns/check) | CPU 7 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,452.3 / 6,828.4 | 8,940.8 / 6,819.4 |
| prefill skip flags | 8,344.5 / 6,927.7 | 8,458.5 / 6,918.1 |
| sample pairs before writing | 8,397.3 / 6,909.0 | 8,636.4 / 6,959.6 |
| both changes | 8,501.1 / 7,064.1 | 8,702.8 / 7,145.2 |

Prefilling was faster in the first window on both CPUs, while
all three schedules slowed the distinct-seed workload. The
existing trace writes were retained.

Two sampler trials calculated the third Xoshiro word before
choosing the integer class, then committed the advanced state
only for a logarithmic rank with positive width. A rejected
width still used the scalar retry. One selected the four state
words with a vector mask, and the other selected them individually.
Both passed the differential generation and next-word test.

| state selection | CPU 4 first window / distinct (ns/check) | CPU 9 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,379.6 / 6,878.6 | 8,437.3 / 6,812.5 |
| vector selection | 10,060.4 / 8,810.8 | 10,241.9 / 8,729.4 |
| individual word selection | 9,116.1 / 7,438.1 | 9,272.5 / 7,313.5 |

All 90 runs of each workload matched the preceding checksums.
In five additional counter runs per build with distinct seeds,
median branches per check fell from 9,762 to 9,514 for both
trials. Branch misses fell from 684 to 680–681, while retired
instructions rose from 72,519 to 86,521 and 82,916, respectively.
The existing collection sampler was retained.

## Reusing generation checks when reserving integer rows

Three trials reused the element-limit check already performed by
the slice caller and the draw-limit check already performed by
the integer-run caller. They varied whether the trace reservation
was inlined and whether the active PRNG was captured by the mode
switch. The differential tests matched values, choices, metadata,
and the next word. The mode-switch trial improved distinct-seed
medians from 6,819.1 to 6,799.8 and from 6,827.5 to 6,806.7
ns/check. First-window medians changed from 8,398.4 to 8,451.1
and from 8,635.1 to 8,441.0 ns/check. Neither of the other trials
improved both workloads on both CPUs.

Two additional trials used a direct loop for top-level generated
nested integer rows whose spans were already deferred. One checked
the element budget for each row. The other used the maximum possible
remaining row size to check the element budget once; large limits
or insufficient budgets still used the general generator.

| row generation | CPU 4 first window / distinct (ns/check) | CPU 9 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,226.9 / 6,783.0 | 8,530.0 / 6,845.4 |
| direct rows | 8,563.8 / 6,800.0 | 8,707.8 / 6,826.2 |
| direct rows with one element-budget check | 8,555.0 / 6,825.6 | 8,476.0 / 6,837.4 |

Both direct loops passed all 19 callback and replay tests. They
and the out-of-line reservation trial passed the full allocation
failure sweep. The two comparisons each ran 15 times per build
and CPU. All 240 runs of each workload matched checksum
`6316132934040450668` for eight-case windows and
`13508597053743518904` for distinct seeds. The worktree retained
the existing generation and reservation paths.

## Initial nested trace capacity and relocation

A generation-only diagnostic used fresh trace and value storage
for each of 3,000 distinct seeds at each row-length limit. It
recorded the initial capacity and subsequent growth of each trace
array. With a maximum row length of 32, 2,902 traces reserved
storage up front. The median used 66.02% of its initial choice
capacity. Later growth affected 26 choice arrays, seven key arrays,
and nine skip arrays. Across those reserved traces, later choice
pointer changes involved 40,896 bytes of populated choices. These
counts measure populated bytes whose array pointer changed, so
they do not distinguish copies from an allocator remap.

The initial reservation changed the choice pointer in all 2,902
traces while it already held the 16-byte outer length choice.
Reserving before recording that choice eliminated these 46,432
bytes' worth of initial relocations. It also eliminated the nine
later skip-array pointer changes. Later choice and key growth
counts were unchanged. All 3,000 per-seed digests of generated
values and choices matched the current generator.

Using the square root of the row count to set reservation
headroom slowed both eight-case windows by 5.6–8.8% when applied
to all arrays. Keeping the existing choice reservation and using
that headroom for the keys and skip flags gave mixed first-window
results. Distinct-seed medians increased with both trials.

Reserving before recording the outer choice moved the diagnostic
first-window medians from 8,443.5 to 8,275.6 and from 8,628.9 to
8,339.6 ns/check. Distinct-seed medians moved from 6,818.7 to
6,780.5 and from 6,810.4 to 6,757.0. It passed all 19 callback
and replay tests and the full allocation-failure sweep. Across
the two comparisons, all 150 runs per workload matched the
eight-case-window or distinct-seed checksums already recorded.

In the original full benchmark, reserving before recording raised
the nested SMP median from 8,231.9 to 8,389.8 ns/op on CPU 4 and
from 8,236.9 to 8,504.9 on CPU 9. The page nested result improved
by 4.5% on CPU 4 and slowed by 3.8% on CPU 9. The initial, current,
and trial builds each ran 11 times per CPU, with the same
`15923136669447836128` checksum in all 66 runs. The worktree kept
the existing reservation order.

## Deinterleaving recorded ranks during nested shrinking

Three trials copied the retained ranks four at a time: SIMD with
the deletion cache, SIMD with both the cache and ordinary candidate
materialization, or an unrolled scalar loop with the cache. The
copy tests covered signed and unsigned 32-bit values, the largest
ranks, unaligned row starts, and incomplete groups. All three
trials passed the 19 callback and replay tests.

The isolated decoder and checksum loop used 256 generated rows
with lengths from zero through 32 and repeated them 20,000 times.
The SIMD version reduced medians from 10.23 to 8.27 ns/row on
CPU 4 and from 10.15 to 8.02 on CPU 9. All 36 runs matched
checksum `191067947520120000`.

| rank copy | CPU 5 first window / distinct (ns/check) | CPU 7 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,811.8 / 6,828.8 | 8,345.9 / 6,807.4 |
| cached SIMD | 9,638.4 / 7,130.9 | 8,473.6 / 6,827.4 |
| SIMD in both paths | 9,339.0 / 6,831.7 | 8,452.3 / 6,862.0 |
| cached scalar unroll | 8,364.6 / 6,824.7 | 8,340.9 / 6,879.1 |

The nested comparisons ran 15 times per build, CPU, and workload.
All 120 runs per workload matched checksum `6316132934040450668`
for the eight-case windows and `13508597053743518904` for the
distinct seeds. The scalar copy stayed in the worktree.

Timing the cache decode inside shrinking changed its first-window
median from 953 to 677 TSC ticks/check on CPU 4 and from 958 to
692 on CPU 9. In the eighth window, which repeated the same
seeds, it changed from 446 to 492 and from 451 to 487 ticks/check.
Each window timed eight cache decodes. All 60 instrumented runs
matched the extended harness checksum. Back-to-back timing reads
cost a median of 82 ticks; the bracket also includes row traversal
and length writes.

## Passing scalar batch ranks to the property

Four trials changed the normal callback path while keeping the
per-lane scalar replay for a batch with a rejected draw. One
iterated over a contiguous array of ranks. Another kept unrolled
callbacks but derived the seed only after a callback failed.
A third moved the unrolled callbacks to an out-of-line function.
The last combined the contiguous array and on-failure derivation.

| callback path | CPU 4 (ns/check) | CPU 9 (ns/check) | CPU 7 (cycles/check) |
|---|---:|---:|---:|
| existing | 349.1 | 350.9 | 1,571.5 |
| contiguous array | 364.9 | 365.4 | 1,652.7 |
| derive seed after failure | 348.0 | 353.1 | 1,569.2 |
| out-of-line callbacks | 364.4 | 364.1 | 1,644.9 |
| contiguous array and on-failure derivation | 363.5 | 365.6 | 1,646.8 |

Nine interleaved runs per build on CPUs 4 and 9 and seven counter
runs per build on CPU 7 used 400,000 distinct seeds. All 125 runs
had checksum `44902785908839589`. The ordered diagnostic ran
311,296 runner calls per build and all five builds matched digest
`8650362126247434839`, including callback order, count, failure
position, and recorded choices. The worktree retained its existing
callback path.

## Computing the carry in the SIMD range product

For a bound of `2^k + 1`, a trial computed the carry by adding
the low `64 - k` bits of the input to `input >> k`, then shifting
the sum. A second trial also reconstructed the low product from
that intermediate sum. A third used the existing implementation
for general bounds, with two widening 32-bit products, for these
bounds as well. All passed the range-product edge tests and the
lane-by-lane sampling test.

| product path | CPU 4 (ns/check) | CPU 9 (ns/check) |
|---|---:|---:|
| existing shift and compare | 347.1 | 346.9 |
| carry from shifted input | 354.4 | 355.4 |
| carry and low word from shifted input | 362.3 | 362.7 |
| two widening products | 363.3 | 364.1 |

Each build ran nine times per CPU with 400,000 distinct seeds.
All 72 runs matched checksum `44902785908839589`. The worktree
kept the existing shift and comparison.

Separate profiling copies divided the sixteen-lane sampler into
seed mixing and initialization, the three Xoshiro outputs, and
range selection including rejection and rank narrowing. On CPUs
5 and 7, the existing sampler's median bracket readings were
164.5–164.6, 142.6–142.8, and 112.1–112.4 TSC ticks per batch.
With the shifted-input carry, the final bracket read 107.6–107.8
ticks, despite that variant's slowdown in the ordinary harness.
Back-to-back timing reads took 68–72 ticks. The profiling copies
also add register barriers, so the brackets cannot be used as an
additive partition of ordinary execution time. Nine runs per
copy and CPU measured 600,000 batches per run, and all 36 runs
matched checksum `11225890214691390`.

## Separating the upper and lower words in SIMD seed mixing

Two trials kept the upper and lower 32 bits in separate vectors
across both SplitMix64 products and the XOR shifts. One used SIMD
shuffles to split and rejoin the words; the other used shifts,
truncation, and extension. A third split the halves for each
multiply only and retained the existing 64-bit XOR shifts. All
passed the independent scalar lane test, including wrapped
attempt indices.

| seed mixer | observed SMP, CPUs 4 / 9 (ns/check) | mixing only, CPUs 5 / 7 (ns/check) |
|---|---:|---:|
| existing | 347.2 / 348.3 | 158.8 / 159.8 |
| separate halves with shuffles | 708.5 / 709.1 | 444.5 / 446.8 |
| separate halves with shifts | 776.4 / 777.9 | 485.2 / 489.1 |
| halves separated for each product | 575.7 / 576.0 | 378.6 / 379.6 |

Nine runs per build and CPU used 400,000 distinct seeds. All 72
runs of each workload matched checksum `44902785908839589` for
observed SMP and `7426823795797159560` for mixing only. Static
disassembly of the combined search had 13 permutation, shuffle,
or unpack instructions in the existing build and 73–113 in the
trials, including cold code. The existing seed mixer was retained.

## Reusing validated row lengths in nested failure reports

One trial saved row lengths in a compact buffer while validating
the original display layout, then used it while formatting the
rows. Another also passed the saved lengths to the shrinker's
initial deletion cache while the original trace still lacked
materialized spans. Both passed the display test and all 19
callback and replay tests. Across 3,000 failure reports at row
limits 4, 16, 32, 64, and 65, both matched the original and
shrunk display strings, choice sequences, and evaluation count
in a separate digest check.

| reuse | CPU 5 first window / distinct (ns/check) | CPU 7 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,447.3 / 6,821.4 | 8,367.1 / 6,823.3 |
| formatting only | 8,382.1 / 6,838.2 | 8,416.0 / 6,875.5 |
| formatting and initial shrink cache | 8,700.3 / 6,842.0 | 8,377.1 / 6,857.7 |

Each build ran 15 times per CPU and workload. All 90 runs per
workload matched checksums `6316132934040450668` for eight-case
windows and `13508597053743518904` for distinct seeds. The
worktree kept reading the lengths from the original choices.

A separate trial computed eligibility for projected built-in
shrinking once per run. Its inputs already stay constant
between candidates. It passed all 19 callback and replay tests.
First-window SMP medians moved from 8,300.8 to 8,248.3 ns/check
on CPU 4 and from 8,375.9 to 8,216.9 on CPU 9. Distinct-seed
medians moved from 6,776.9 to 6,775.6 and from 6,816.6 to 6,791.1.
All 60 runs per workload matched their respective checksums.

In the original full benchmark, computing eligibility once raised
the nested SMP median from 8,156.8 to 8,479.9 ns/op on CPU 4 and
from 8,424.8 to 8,581.3 on CPU 9. Eleven runs per build and CPU
compared the initial, current, and trial builds, with checksum
`15923136669447836128` in all 66 runs. Six current cases still
cleared 100× the initial build on both CPUs. The eligibility
calculation stayed in its original location.

## Copying and releasing staged report slices

Five of the first eight nested SMP reports retained the original
choice allocation. Per eight-check window, packing those five
reports copied 17,222 bytes of original display, 70 bytes of
shrunk display, and 320 bytes of shrunk choices. It also zeroed
10,172 bytes of unused payload capacity. All 15 staging slices
came from the fixed buffer. The eighth window used the same
seeds and had the same byte counts.

The first-window copy bracket read 8,323 and 8,856 TSC ticks in
aggregate on CPUs 5 and 7. The eighth-window bracket read 1,230
and 1,271. The first-window zeroing bracket read 984 ticks on
both CPUs, and the release bracket read 574 and 615. These
brackets include fences; back-to-back reads took a median of
82 ticks. All 30 profiling runs matched checksum
`6316132934040450668`.

A trial let the local staging buffer expire after packing and
called the allocator only for staged slices backed by the heap.
It passed the payload ownership and slack initialization tests
and all 19 callback and replay tests. Distinct-seed medians
moved from 6,779.5 to 6,758.6 and from 6,853.2 to 6,805.5 ns/check.
The first-window medians changed from 8,353.4 to 8,337.1 and
from 8,545.0 to 8,665.1 ns/check. All 60 runs per workload
matched the extended or distinct-seed checksums. The existing
release path was retained.

## Current nested shrink passes by elapsed time and evaluations

A profiling copy measured each pass of nested SMP shrinking.
The first eight cases made 1,452 evaluations over 16 shrink
rounds. The table gives aggregate ticks across those eight cases,
with a timing bracket at each pass invocation.

| pass | evaluations | CPU 5 (TSC ticks) | CPU 7 (TSC ticks) |
|---|---:|---:|---:|
| P6 subtree promotion | 0 | 1,476 | 1,394 |
| P5 element deletion | 273 | 60,967 | 61,213 |
| P1 chunk deletion | 112 | 10,619 | 10,701 |
| P4 re-expression | 3 | 1,722 | 1,640 |
| P2 zeroing | 64 | 4,100 | 3,977 |
| P3 rank decrease | 984 | 7,339 | 7,257 |
| P1b extra chunk deletion | 16 | 1,804 | 1,681 |

Back-to-back timing reads took a median of 82 ticks. P5 also
had the highest measured time in 3,000 distinct-seed checks,
although P3 accounted for more evaluations. The regular and
instrumented builds ran 15 times per CPU and workload. All
60 runs per workload matched their preceding checksums.

Two P3 trials updated the singleton choice and rank only at the
end of a descent. One also kept the remaining evaluation budget
local. The latter moved distinct-seed medians from 6,776.8 to
6,754.5 and from 6,767.0 to 6,712.2 ns/check, with mixed results
in the first eight cases and slower eighth windows. All 90
runs per workload matched the existing checksums, and both
trials passed the callback and replay tests. P3 stayed unchanged.

A P5 trial allocated the mutable values, row descriptors, and
row lengths in one aligned arena allocation. The decoded cache
remained separate so mutations could not affect later candidates.
First-window medians moved from 8,329.5 to 8,300.8 and from
8,519.9 to 8,437.3 ns/check. Distinct-seed medians moved from
6,758.6 to 6,739.2 and from 6,830.5 to 6,778.1. The callback and
replay tests and the full allocation-failure sweep passed.
All 60 runs per diagnostic workload matched their checksums.

In the original full benchmark, the combined P5 allocation raised
the nested SMP median from 8,285.8 to 8,318.4 ns/op on CPU 4 and
from 8,342.1 to 8,405.9 on CPU 9. The page nested case slowed by
4.1–5.4%. The initial, current, and trial builds ran 11 times
per CPU, and all 66 runs matched checksum `15923136669447836128`.
Six current cases cleared 100× on both CPUs. The separate
allocations were retained.

## Building deletion candidates from cached row offsets

One trial computed row offsets up front for suffix deletion only.
A second used offsets throughout the cached deletion pass and
updated them after accepted deletions. A third also kept gaps in
the candidate value buffer at deleted rows and compacted only the
edited row when removing a single element. All three passed the
19 callback and replay tests, including input mutations.

| row offsets | CPUs | first-window change | distinct-seed change |
|---|---|---:|---:|
| suffix only | 5 and 7 | +0.7% to +4.0% | -0.3% to +0.9% |
| throughout, compact values | 4, 5, 7, and 9 | +0.0% to +1.6% | +0.3% to +0.4% |
| throughout, allow gaps | 4 and 9 | -0.3% to +0.5% | +0.8% to +1.5% |

Each comparison ran 15 times per build, workload, and CPU. All
180 runs per workload matched checksums `6316132934040450668`
for the eight-case windows and `13508597053743518904` for the
distinct seeds. The worktree kept its existing row-length layout.

All three trials also matched the digest of both displays,
both choice sequences, and the evaluation count for 3,000
failure reports at row limits 4, 16, 32, 64, and 65.

In a separate baseline run, the 161 suffix candidates across
eight SMP checks copied 113,836 bytes of values and populated
29,712 bytes of row descriptors. The 96 other cached candidates
copied 1,652 bytes of values and populated 1,504 bytes of
descriptors; their deleted values totaled 456 bytes. These byte
counts describe the candidate slices, not cache traffic. The
first and eighth windows had identical counts in all 18 runs,
and the extended benchmark checksum matched throughout.

## Grouping value copies in suffix deletion

Three trials built the row descriptors before copying the whole
prefix, copied each row as its descriptor was built, or copied
one group of four rows at a time. They retained the same number
of copied bytes. Per-row and four-row copies slowed both the
first SMP window and the distinct-seed workload on CPUs 5 and
7. Building descriptors first increased the first-window
medians from 8,494.8 to 8,649.0 and from 8,487.4 to 8,841.8
ns/check. Its distinct-seed results moved from 6,756.8 to
6,871.9 and from 6,862.6 to 7,008.4 ns/check. All 120 runs per
workload matched the corresponding extended or distinct-seed
checksum. The three trials passed all 19 callback and replay tests.

Two AVX2 trials compared each 32-byte block with the saved
values before restoring a suffix candidate. One copied only
modified blocks. The other copied the remaining suffix from the
first differing block. Both guarded the path to types without
padding bits and passed all 19 callback and replay tests.

| restoration | CPU 4 first window / distinct (ns/check) | CPU 9 first window / distinct (ns/check) |
|---|---:|---:|
| existing copy | 8,261.9 / 6,762.2 | 8,418.5 / 6,885.4 |
| modified blocks only | 8,418.5 / 6,901.5 | 8,451.1 / 6,979.0 |
| copy from first difference | 8,557.5 / 6,881.5 | 8,551.3 / 6,966.0 |

All 90 runs per workload matched their checksums. The worktree
kept a single unconditional copy for each suffix candidate.

## Materializing the surviving choices and spans after suffix deletion

The first eight nested SMP checks copied 1,696 bytes of surviving
choices across five borrowed traces and materialized 2,784 bytes
of span metadata across eight traces. The first and eighth windows
had the same counts in all 18 profiling runs, with checksum
`6316132934040450668`.

One trial combined the ownership transfer of the borrowed choices
and span construction in one function. The two alternatives copied
the choices row by row or used the deletion cache's row lengths
to build spans. All three passed the 19 callback and replay tests.
The combined and row-copy variants also passed the full allocation
failure sweep.

The combined variant reduced first-window SMP medians by
0.7–3.1% on four CPUs. The 3,000-distinct-seed medians changed by
less than 1% on all four CPUs. The row-copy and cached-length
variants had mixed first-window results. In the two diagnostic
comparisons, 15 runs per build and CPU produced 180 matching
checksums for each workload.

All three variants also matched a digest covering both displays,
both choice sequences, and the evaluation count of 3,000 failure
reports at row limits 4, 16, 32, 64, and 65. In the original full
benchmark, the combined variant raised nested SMP medians from
8,233.1 to 8,636.4 ns/op on CPU 4 and from 8,206.8 to 8,628.9
on CPU 9. The page nested medians increased by 4.9–6.4%.
The initial, current, and trial builds ran 11 times per CPU,
and all 66 runs matched checksum `15923136669447836128`.
Six current cases cleared 100× on both CPUs. The worktree kept
separate ownership transfer and span construction.

## Preparing the first suffix candidate during decoding

The first suffix candidate always omits the original last row.
In the eight-case SMP window, all eight first suffix candidates
were accepted. They used 2,470 integers and omitted 133. Across
3,000 distinct seeds, 2,920 checks reached this candidate path,
and 2,876 accepted the first suffix candidate. The last rows
contained 47,059 integers, of which 45,962 were in accepted
deletions. All 18 counting runs per workload returned the same
counts and matched the corresponding benchmark checksum.

One trial postponed decoding the last row until the first suffix
candidate was rejected. Another wrote both the private cache and
the first candidate during decoding, avoiding the later read of
the cached prefix. The third combined the two. All passed the
19 callback and replay tests, and the combined variant passed
the full allocation-failure sweep.

| preparation | CPU 5 first window / distinct (ns/check) | CPU 7 first window / distinct (ns/check) |
|---|---:|---:|
| existing | 8,702.8 / 6,805.8 | 8,405.9 / 6,821.0 |
| decode last row on demand | 8,487.4 / 6,930.9 | 8,654.0 / 6,875.6 |
| initialize first candidate during decoding | 8,640.1 / 6,926.9 | 8,393.4 / 6,955.7 |
| both changes | 8,916.9 / 6,821.9 | 8,610.0 / 6,860.4 |

The comparison ran 15 times per build, workload, and CPU. All
120 runs per workload matched the extended or distinct-seed
checksum. The existing preparation path was retained.

## Scheduling the SplitMix rounds across Xoshiro state words

One trial completed the first SplitMix multiply for all four
state words before starting the second rounds. Another did so
in pairs. Two more applied the final SplitMix XOR-shift to
already-combined words, using the linearity of the XOR-shift.
One also formed the input to the third output's rotation on an
independent path. Each matched the scalar sampler for all lanes.

| schedule | CPU 4 (ns/check) | CPU 9 (ns/check) | CPU 7 (cycles/check) |
|---|---:|---:|---:|
| existing | 345.5 | 349.3 | 1,570.5 |
| first round for all words | 339.1 | 341.1 | 1,536.2 |
| first round in pairs | 341.1 | 342.8 | 1,542.2 |
| XOR before the final shifts | 345.5 | 346.7 | 1,567.3 |
| independent third-output rotation input | 351.9 | 356.6 | 1,595.9 |

Nine isolated runs per build on CPUs 4 and 9 and seven counter
runs per build on CPU 7 used 400,000 distinct seeds. All 125 runs
matched checksum `44902785908839589`.

The order-sensitive test ran 311,296 checks per variant. All four
matched the existing digest `8650362126247434839`, including
callback order and count, failure position, and original choices.

The full benchmark compared the initial, current, and first-round
schedule builds 11 times per CPU. All 66 runs matched checksum
`15923136669447836128`. Observed scalar SMP moved from 314.9 to
305.7 ns/op on CPU 4 and from 315.0 to 306.5 on CPU 9. Nested
SMP moved from 8,281.9 to 7,971.4 and from 8,347.0 to 8,243.1
ns/op. Six cases remained above 100× on both CPUs. Observed
scalar SMP reached 33.66–33.76× and nested SMP reached
77.52–77.97× the initial build. On CPU 9, page scalar shrink
was 3.0% slower and SMP scalar shrink was 2.5% slower. The
worktree uses the first-round schedule for the SIMD batch. Its
benchmark machine code matched the timed trial. The 64 KiB stack
check passed the full benchmark and 100 smoke runs.

## Narrowing the additions in AVX2 seed multiplication

The upper contribution to each 64-bit seed product has zero
in its low 32 bits. One trial used two independent 32-bit
additions for the final sum. Another used narrow additions
for both sums. Two variants changed the order of masking and
addition or selected the original low dword after combining
the contributions.

| product combination | CPU 4 (ns/check) | CPU 9 (ns/check) |
|---|---:|---:|
| existing | 339.79 | 340.52 |
| narrow final addition | 337.25 | 340.36 |
| mask after the cross-product sum | 342.28 | 342.84 |
| both additions narrow | 338.79 | 340.66 |
| select the low dword after addition | 341.40 | 341.84 |

Each build ran 13 times per CPU with 400,000 distinct seeds.
All 130 runs matched checksum `44902785908839589`. All five
builds matched digest `8650362126247434839` in the 311,296-check
order-sensitive diagnostic. The four trials passed the batch
sampling and range-scaling tests.

The narrow final addition moved observed scalar SMP from 307.4
to 306.7 ns/op on CPU 4 and from 317.6 to 306.8 ns/op on CPU 9.
Nested SMP moved from 7,968.9 to 8,027.8 and from 8,617.6 to
8,692.8 ns/op. The initial, current, and trial builds ran 11 times
per CPU. All 66 runs matched checksum `15923136669447836128`.
The current build cleared 100× in six cases on both CPUs.
The worktree kept the existing additions. The narrow final
addition's scalar improvement varied by CPU and nested SMP
slowed by 0.7–0.9% on both CPUs.

## Reusing generated integer values across repeated seeded checks

Two AVX2 trials recorded successful seed and budget pairs in a
bounded per-thread table. On the second use they generated and
retained the values for that pair. One table covered the whole
run. The other covered the suffix after the first four ordinary
attempts. The property still ran for every value, in order. Each
lookup copied the values before calling the property so a nested
check could replace the slot.

Both trials matched the order-sensitive digest
`8650362126247434839` across 311,296 checks. The same-slot reentry
diagnostic warmed the slot and called a colliding seed from the
third property invocation. Both trials matched the existing
digest `4809329021134908348` across 492 checks covering all
failure positions and successful runs at seven budgets.

| recurring seeds | CPU 4 existing / whole-run cache (ns/check) | CPU 9 existing / whole-run cache (ns/check) |
|---|---:|---:|
| 5 | 304.51 / 22.71 | 304.58 / 22.70 |
| 8 | 304.91 / 22.77 | 304.66 / 22.83 |
| 9 | 305.01 / 86.43 | 304.19 / 85.72 |
| 32 | 312.16 / 319.23 | 311.82 / 318.29 |
| 400,000 | 334.49 / 336.08 | 334.59 / 335.71 |

Each isolated run made 400,000 checks. There were 11 paired
runs per seed schedule and CPU. Both builds matched the
schedule-specific checksum in every pair.

In the original full benchmark the whole-run cache reached
427.83–431.78× for observed scalar SMP and the suffix cache
reached 208.97–216.12×. Seven of eight cases cleared 100×
on both CPUs in each trial. Nested SMP slowed by 1.5–3.4%
with the whole-run cache and by 4.0–4.5% with the suffix cache.
Fixed-array SMP shrink slowed by 16.3–17.6% and 19.2–19.4%,
respectively. Each comparison ran the initial, existing, and
trial builds 11 times per CPU. All 132 runs matched checksum
`15923136669447836128`.

Both trial binaries added 4,292 bytes to the benchmark's
thread-local segment. A control that added 4,296 bytes of
thread-local storage and touched one byte at startup kept
fixed-array SMP shrink within 0.3% of the existing build on
both CPUs. All 44 control runs matched the full checksum.
Increasing the thread-local segment alone did not reproduce
the fixed-array regression. Neither cache trial was adopted.

## Isolating the fixed-array slowdown in the integer cache trial

The whole-run cache still slowed fixed-array shrink when neither
integer success case ran. It also slowed the array when all three
scalar cases were skipped, including in the sixth collection
window. The cache was never looked up in those collection-only
runs. The unmodified harness and the diagnostic harness each
ran 15 times per build, schedule, and CPU. All 300 runs matched
the checksum for their schedule. Rebuilding the existing code
with the same flags as the trial produced identical benchmark
machine code to the verified worktree build.

Cycle sampling over 600 collection windows put the largest
increase in the fixed-array property. It accounted for 4,908
samples in the existing diagnostic and 6,937 in the cache trial,
with the same sampling period and checksum `8927378814533004804`.
The callback instructions matched after normalizing addresses.
Its start moved from offset 32 to offset 16 within a 64-byte
line. Aligning four shrinker functions to 64 bytes kept the
slowdown. Aligning the callback in a diagnostic copy of the
harness reduced the difference from 23–24% to 0.7–1.5% for SMP.
The original benchmark source was retained.

As a library-side trial, the known-property path that already
handles nested integer slices also retained the function type
of fixed integer array properties during shrinking. Both the
standalone and cache-combined variants passed all 19 replay and
callback tests in `tests/meta4.zig`. In a four-way comparison
using the unmodified full harness, the combination reduced the
fixed-array SMP slowdown from 11–14% to 1.3–1.9%. Nested SMP
still slowed by 6.9–7.6% against the existing build. All 120
runs matched the original checksum `15923136669447836128`.

The combined variant also ran 11 times per CPU alongside the
initial and existing binaries. It reached 417.27–420.72× in
observed scalar SMP and 70.98–72.10× in nested SMP. All 66
runs matched the original checksum.

A smaller cache variant initialized the entry with the scalar
sampler. In the benchmark executable, its fill function was
702 bytes, down from 14,844 bytes with SIMD filling. In a
four-way comparison with 15 runs per build and CPU, the smaller
cache kept fixed-array SMP shrink within 1.3% of the existing
build on both CPUs. All 120 runs matched the original checksum.

In the separate 66-run comparison against the initial and
existing binaries, observed scalar SMP reached 412.22–439.21×.
Fixed-array SMP shrink was 0.4–1.3% slower than the existing
build. Nested SMP was 0.7–4.7% slower, at 75.07–76.75× the
initial build. Seven cases cleared 100× on both CPUs. All runs
matched the original checksum. The smaller cache matched the
ordered and reentrant diagnostics for 311,296 and 492 checks,
respectively.

In the isolated comparison on CPU 7, 11 paired runs per seed
schedule matched their checksums. The smaller cache took 23.51
ns/check with five recurring seeds against 304.79 ns/check in
the existing build. It increased medians by 2.31% with 32
recurring seeds and by 0.30% with 400,000 distinct seeds.
The worktree kept the existing runner.

## Writing the original nested display into the staging buffer from the end

Two trials built the entire original display backwards, using
the lengths from the layout scan. One moved the display to the
front in a single copy. The other reserved it at the end while
the shrinker used the free prefix. The initial capacity check
admitted six of the first eight SMP reports. Two 518-integer
reports had a 6,344-byte upper bound and fit in 4,182 bytes.
Checking the remaining capacity per row admitted all eight
reports in the counting run.

The move and tail trials matched both displays, both choice
sequences, and evaluation counts for 3,000 failures at five
row limits. The row-checked version matched the same digests.
All passed the display test, and the move, tail, row-checked,
and cache-combined versions passed all 19 callback and replay
tests. The tail, row-checked, and cache-combined versions also
passed all six tests in the full allocation-failure sweep.
The row-checked version additionally matched the existing
display and evaluation digest `13891263574934835452` over
3,600 failures covering six signed and unsigned integer types.

| original display path | CPU 5 first / eighth / distinct (ns/check) | CPU 7 first / eighth / distinct (ns/check) |
|---|---:|---:|
| existing | 8,451.0 / 4,486.0 / 6,742.8 | 8,453.5 / 4,479.8 / 6,807.3 |
| reserve tail, check whole-display bound | 8,310.8 / 4,444.8 / 6,734.1 | 8,552.5 / 4,455.9 / 6,824.0 |
| reserve tail, also check per-row capacity | 8,124.1 / 4,355.8 / 6,743.3 | 8,305.8 / 4,382.0 / 6,764.6 |

There were 17 runs per build, workload, and CPU. All 102 runs
per workload matched the appropriate checksum. In an earlier
comparison with the same schedule, moving the backwards display
to the front slowed the distinct-seed workload by 5.5–5.9%
on both CPUs.

In the full benchmark on CPUs 5 and 7, the row-checked display
alone changed nested SMP by −1.3% and +3.0%, respectively.
Fixed-array SMP slowed by 2.8–3.3%. In the full benchmark on
CPUs 4 and 9, pairing the row-checked display with the smaller
integer cache moved nested SMP from 8,206.8 to 8,114.1 ns/op
and from 8,151.8 to 8,144.1 ns/op. The combination reached
75.49–76.47× for nested SMP and 432.74–446.12× for observed
scalar SMP. Seven cases cleared 100×. Each full comparison
ran the initial, existing, and trial binaries 11 times per CPU,
and all 132 runs matched checksum `15923136669447836128`.
Neither display change was adopted.

## Selecting collection ranks with one shift

Three variants selected the shift for the small, boundary, and
full-domain classes before extracting the rank. One used a
packed shift table and the existing boundary-rank lookup. One
used conditional shifts and added a constant only to the top
two boundary indices. The third combined packed shifts with
that offset. The logarithmic class kept its existing draw path.

| rank selection | CPU 4 generation (ns/check) | CPU 9 generation (ns/check) | CPU 8 branch misses/check |
|---|---:|---:|---:|
| existing | 1,672.2 | 1,667.3 | 159.32 |
| packed shifts | 1,625.8 | 1,624.0 | 159.83 |
| conditional shifts and boundary offset | 1,437.8 | 1,438.8 | 88.72 |
| packed shifts and boundary offset | 1,434.6 | 1,434.2 | 88.86 |

There were 11 generation-only runs per build on CPUs 4 and 9
and five counter runs on CPU 8. All 108 runs used 120,000
distinct seeds and matched checksum `125978020407079`. The
conditional-shift variant retired about 10.6% more instructions
while its cycles per check fell from 7,530 to 6,487. Taking the
boundary condition from the original word's top bit improved
generation-only medians by less than 1% with conditional shifts
and slowed the packed variant; it was not run in the full
benchmark. All 88 runs in that follow-up matched the same
generation checksum.

Both offset variants reduced the diagnostic distinct-seed
shrink medians by 2.5–3.8%. All 136 runs per diagnostic workload
matched the corresponding checksum. The differential generation
test matched values, trace metadata, resource counters, and the
next random word for all variants. The two offset trials passed
all 19 callback and replay tests and all six full allocation
failure tests. All four builds matched the report digests at
five row limits for 3,000 failures per build.

In the full benchmark, conditional shifts and the boundary
offset moved nested SMP from 8,149.1 to 8,065.3 ns/op and from
8,602.5 to 8,206.8 ns/op. The packed version moved it to
8,288.3 and 8,407.1 ns/op. Combining the packed version
with the smaller integer cache and row-checked display reached
428.28–446.63× in observed scalar SMP and 76.60–76.79× in
nested SMP. Each build ran 11 times per CPU. All 110 runs
matched checksum `15923136669447836128`. The worktree uses
conditional shifts and the boundary offset. Six cases cleared
100× in that build, and its largest slowdown against the
previous build was 2.0% in the page integer success case on
CPU 9.

The worktree benchmark's machine code matched the timed trial.
The native verification completed 72 build steps with 246 tests
passed and one skipped. The x86 Linux verification completed
42 steps with 240 tests passed and one skipped. The full benchmark
and 100 smoke runs passed with a 64 KiB process stack.

## Inlining the copies for successive suffix candidates

The suffix walk restores the mutable values and row descriptors
before every callback. Two trials copied values in 32- or
64-byte blocks, using an overlapping final block for the tail.
Another copied 64-byte blocks and restored the row descriptors
from a private template. A fourth used `rep movsb` on FSRM
targets. The aligned trial aligned both the decoded cache and
candidate buffer for 64-byte copies.

In the diagnostic with 3,000 distinct seeds, the row-template
trial was 1.8–2.3% faster on CPUs 5 and 7 across two comparisons.
Its first-window changes ranged from 5.7% faster to 0.6% slower.
The 32- and 64-byte value-only copies had mixed results. All
238 runs per diagnostic workload matched the corresponding
checksum.

A separate timing bracket covered both value restoration and
construction or restoration of row descriptors. There were
161 suffix candidates in each eight-check window. The row
template lowered first-window medians from 157.38 to 144.14
TSC ticks per candidate on CPU 5 and from 149.99 to 138.02
on CPU 7. Eighth-window results were mixed. Fences are included
in these timings. All 52 instrumented runs matched checksum
`6316132934040450668`.

In the original full benchmark on CPUs 4 and 9, the row template
slowed nested SMP by 0.8–2.6%. Aligned copies changed nested
SMP by −1.1% and +1.7%, respectively, and slowed nested page by
1.5–3.0%. The string instruction slowed nested SMP by 49–58%.
The initial, existing, and three trial binaries ran 11 times per
CPU; all 110 runs matched checksum `15923136669447836128`.

The trials passed the 19 callback and replay tests, which cover
mutation of values and row descriptors. The row template,
aligned copies, and string instruction also passed all six
allocation-failure tests. The unaligned variants matched both
displays, both choice sequences, and evaluation counts for
3,000 failure reports. The worktree kept the existing copy and
descriptor loop.

## Committing accepted element deletions once per nested row

The row-commit trial updated the decoded cache after each accepted
element deletion. It compacted choices, keys, skips, and spans
when the scan moved to the next row. A second trial used a mask of
surviving elements when one row remained and compacted the trace
after that row's last candidate.

The first eight nested checks accepted 69 cached element deletions
in eight rows. Across 3,000 distinct seeds, the row-commit trial
reduced 46,988 metadata updates to 2,884. The counting diagnostic
found no choices or spans in following rows to shift in either
workload. The measured reduction was in metadata updates within
the edited row.

Both trials matched the report digests for 3,000 failures. Another
diagnostic ran 3,600 checks across five row limits and eight shrink
budgets. Its callback modified both the values and row descriptors.
Both trials matched all 200,787 calls and digest
`14953869691056873166`, which included the order and data seen by
the callback, the chosen failure, and the final report. Both passed
the 19 callback and replay tests and the six allocation-failure
tests.

In two diagnostic comparisons, the row-commit variant improved
first-window SMP medians by 2.4–4.2%. The one-row variant improved
the first window by 3.6–5.2% and the distinct-seed medians by
3.4–3.8% against the existing build. All 170 timed runs per
diagnostic workload matched their corresponding checksums.

In the original full benchmark the row-commit trial slowed nested
SMP by 6.6–7.8%. The one-row variant improved nested SMP by 0.4% and
0.7%, with increases of 0.8–1.4% in the fixed-array cases. Each full
comparison ran the initial, existing, and trial binaries 11 times
per CPU, with the original checksum in all 132 runs.

For a candidate with at most eight values, another trial copied
the single row in one loop, skipping the deleted value by index.
It matched both report and mutation digests and passed all 25
callback, replay, and allocation-failure tests. The full benchmark
moved nested SMP from 8,196.8 to 7,896.3 ns/op and from 8,290.8
to 7,986.5 ns/op. Observed scalar SMP slowed by 2.5–4.0%. All 66
runs matched the original full checksum.

Combining the short-row copy with the smaller integer cache moved
nested SMP from 8,159.3 to 7,930.1 ns/op and from 8,162.9 to
8,000.3 ns/op. It reached 78.82–79.16× for nested SMP and
435.41–441.89× for observed scalar SMP, clearing 100× in seven
cases on both CPUs. All 66 runs matched the full checksum. The
combined executable also passed the full benchmark and 100 smoke
runs with a 64 KiB process stack. The cache still requires a table
per instantiated integer type in each thread. The worktree kept
the existing runner and deletion path.

## Bounding repeated integer generation across types

Two trials shared an eight-slot thread-local table across all
integer types. The tag includes the seed, signedness, bit width,
and case count. At 512 and 1,024 data bytes per slot, the tables
occupied 4,224 and 8,320 bytes including tags. The smaller table
kept the ordinary generator for requests whose values would not
fit, including 100-case runs for 64-bit integers.

The four-thread diagnostic repeatedly evicted one integer type
with another during a property invocation. It made 2,992 outer
checks, varied case counts across the cache boundaries, and
covered eight integer types. All four digests matched the
existing build. The 311,296
ordered calls matched digest `8650362126247434839`. Both trials
passed the 19 callback and replay tests, the six allocation
failure tests, and the full benchmark and 100 smoke runs with a
64 KiB process stack.

In 88 original full benchmark runs on CPUs 4 and 9, the smaller
table combined with the short-row shrink trial reached
422.42–436.17× for observed scalar SMP and 76.25–76.96× for
nested SMP. The larger table reached 420.74–443.21× and
75.55–78.29×, respectively. Both cleared seven cases. All runs
matched checksum `15923136669447836128`. With 400,000 distinct
seeds the smaller table increased time per check by 0.3–0.5% and with 32
recurring seeds by 1.7–1.9%. With five recurring seeds it reduced
the median from about 305 ns/check to 27–28 ns/check. The isolated
study ran 11 times per build, workload, and CPU with matching
checksums in all 330 runs.

A process-wide trial put the values in one table guarded by a
try-lock per slot. Only a small observation table remained
thread-local. Each successful lookup took a private snapshot and
released the lock before the first callback. In the four-thread
diagnostic, five distinct seeds per thread all mapped to the same
five slots. The simple process table increased wall time per
check from 81.55 to 191.81 ns. An admission check and a 16-check
retry delay after contention lowered it to 41.21 ns. When all
threads used the same seeds, the existing build, thread-local
table, simple process table, and delayed-retry table took 77.93,
7.63, 57.35, and 52.60 ns/check, respectively. These are wall
times divided by the combined number of checks. All 110 comparison
runs matched their schedule's checksum. The delayed-retry build
added 136 bytes of thread-local state and 4,416 bytes of
process-wide storage in the benchmark executable.

The process-wide admission and delayed-retry trials each cleared
seven cases in the original full benchmark. The delayed-retry
variant slowed nested SMP by 5.6–5.7%, and the admission variant
changed it by −1.0% and +1.1%. All 88 runs matched the original
full checksum. In isolation, the delayed-retry table took about
25 ns/check with five recurring seeds and slowed the 32-seed
schedule by 2.2–2.4%. All 330 schedule runs in that comparison
matched their corresponding checksums.

Pausing the smaller thread-local table for 128 calls after 16
consecutive misses did not recover the 32-seed performance.
In five counter runs per build and schedule, the existing,
smaller table, and pausing variants used about 1,410, 1,437,
and 1,439 cycles/check with 32 seeds and 1,512, 1,517, and 1,519
with 400,000 distinct seeds. The three builds matched their
checksums in all 30 counter runs. The pausing variant still
cleared seven cases in the original full benchmark. The 88 full
runs and 330 isolated comparisons matched their checksums. The
worktree kept its existing runner and deletion path.

## Probing the bounded cache after the initial integer attempts

The cache now indexes one shared table per thread, packs its ready
flag into the type and count tag, and records the tag during the
lookup. It stores only the suffix after the first four attempts.
The callback still runs in order for every generated value, and the
cache stores no verdicts. The short-row shrink path tested above is
included in the timed build.

The cache comparison kept variants that probed before the first
attempt, after four attempts, or in an outlined suffix call. In
the 32-seed diagnostic, moving the probe after four attempts lowered
medians from 318.01 to 314.82 and from 318.79 to 316.35 ns/check
against the previous cache trial. The uncached build took 311.77
and 312.73 ns/check. With 400,000 distinct seeds, the new version
took 334.64 and 335.82 ns/check against 334.87 and 335.83 for the
uncached build. With five seeds it took 47.59 and 47.93 ns/check.
Seven counter runs per build and schedule confirmed that the
32-seed workload dropped from 1,439.9 to 1,426.5 cycles/check
against the previous cache; the uncached build took 1,414.3.

The probe-before-attempts trial and the two outlined variants
gave slower distinct-seed medians. In a separate scalar failure
diagnostic with five seeds, the selected trial moved 91.92 to
87.24 ns/check and 91.28 to 87.52 ns/check. At 100,000 distinct
seeds the medians moved from 127.22 to 127.59 and from 127.02
to 128.74 ns/check. All diagnostic runs matched their checksums.

In the original full benchmark, the selected trial cleared seven
cases at 204.79–218.14× for observed scalar SMP and 75.21–80.92×
for nested SMP across two comparisons on CPUs 4 and 9. The
first comparison showed a 5.89% slowdown for page scalar shrink
on CPU 9; the repeat on the same CPU showed a 3.66% speedup.
That repeat showed a 1.03% slowdown for fixed-array SMP shrink
on CPU 9. All 242 full runs across the variant comparisons and
repeat matched checksum `15923136669447836128`.

All variants matched the 311,296 ordered calls and the mixed-type
four-thread diagnostic. The nested callback in the mixed diagnostic
ran on the seventh invocation to exercise the cached suffix. The
added unit test also checks that the outer callback sees the right
values when a nested check reuses its slot. Removing the snapshot
made the new test fail in a control build.

The worktree uses the inlined probe after the first four attempts
and the short-row copy. Its benchmark machine code matched the
timed trial. Native verification completed 72 build steps with
247 tests passed and one skipped. The x86 Linux verification
completed 42 steps with 241 tests passed and one skipped. The
full benchmark and 100 smoke runs passed with a 64 KiB process
stack.

## Reusing the original nested display and generation trace

Two collection-generation trials buffered each unsigned 32-bit
sample as a class and a normalized value, then expanded the
row's trace in a separate pass. The vector version expanded four
samples at a time. Both matched the trace, keys, resource
counters, and next random word in the deferred-span differential.
They slowed the nested SMP case by 6.0–7.9% in the full benchmark.

A separate trial cached the original display in a bounded
process-wide table. A hit copied the text into ordinary
report staging; the callback, shrink candidates, and allocation
ownership remained in the regular path. In diagnostics the
first eight nested SMP cases improved by roughly one fifth. The
3,000-distinct-seed diagnostic was 1.6–3.0% slower. Waiting for a
second observation before retaining a display reduced first-window
reuse and reached 83.97–84.61× in the full benchmark against
92.88–94.77× for immediate retention in the same comparison.

The next trials cached the raw choices as well. One reconstructed
the initial values through ordinary replay; another rebuilt the
choice pairs and generated values directly from a private
snapshot. They still invoked the property, reproduced its choice
trace, and ran the normal shrink passes. In the original full
benchmark direct reconstruction took 6,112.8 and 6,135.4 ns/op
on CPUs 4 and 9, reaching 100.58× and 104.41×. All eight cases
cleared 100× in this comparison. Nested page shrink slowed by
10.6–10.8%. The 88 full runs matched checksum
`15923136669447836128`.

The repeated-seed differential matched all 158,580 callback
inputs and both displays and choice lists, including input
mutations and changes to row and draw limits. The tests also
matched the 3,000-failure report digests, and each cache variant
tested at that point passed the 19 callback and replay tests
and all six allocation-failure tests.

Computing the choice bounds and boundary ranks directly from the
normalized snapshot lowered nested SMP to 5,535.5 and 5,486.6
ns/op in the repeat comparison. Separating the snapshot stack
frame from cache misses took 5,450.4 and 5,444.1 ns/op, or
112.51× and 114.78×. Both variants cleared all eight cases on
both CPUs in that comparison. Nested page shrink was still
7.9–10.6% slower across the two variants. The split variant's
distinct-seed diagnostic was 3.1–3.3% slower. Each diagnostic
workload matched its checksum in all 102 runs. All 110 full
runs in the repeat matched the original checksum. The direct
and refined binaries passed the full benchmark and 100 smoke
runs with a 64 KiB stack. The worktree kept the existing path.

On CPUs 5 and 7, the median minor fault count during the first
eight page-allocator nested checks was 36 with the existing
build, 41–42 with display reuse, and 49–51 with both caches.
The same SMP window had six minor faults in all builds. There
were no major faults in the 88 counting runs, and every run
matched the original full checksum.

## Packing the reusable nested trace and original display

The trace now has a trial layout with byte-sized row lengths and
classes and a separate array of 32-bit samples. The display trial
packs each digit, space, brace, or comma into four bits. Combined
with an atomic tag precheck this reduced the static cache space
from about 79 KiB to 44 KiB. A possible tag match still goes through
the full key comparison while the slot is locked.

The compact trace and packed display variants cleared all eight
full benchmark cases on CPUs 4 and 9. In the coded comparison the
tagged variant reached 116.43× and 116.32× for nested SMP. In the
instrumented first page window, packing both payloads reduced
minor faults from 50–51 in the uncompressed split trial to 43–44.
The existing build measured 35–36. The tagged variant measured
45 on both CPUs. All 132 fault-counting runs matched the original
benchmark checksum.

Deferring display retention until a second matching report reduced
reuse in the first SMP window. With the compact trace it reached
98.98–99.28× in the full benchmark. Both compaction variants
matched the 158,580-call mutation diagnostic. The variants also
matched the report and callback digests from 2,400 checks across
four threads, including same-slot reuse and nested callbacks.

Using two packed 12 KiB arenas for the populated prefixes reduced
the first page window to 40–41 minor faults against 45–46 for
the tagged fixed-slot layout and 35 for the existing build.
All 88 fault-counting runs matched the full checksum. The packed
arena variant reached 109.14–112.13× in two full comparisons on
CPUs 4 and 9. Nested page changed by +1.14% and −1.18% in the
first comparison, and by +0.83% and +4.79% in the repeat.
The 3,000-distinct-seed medians were 6.2–7.0% slower.

Waiting for a repeated failure before saving the trace, while
still saving the packed display on its first observation,
limited the distinct-seed slowdown to 2.4–2.6% in one
comparison. Three full comparisons gave 98.26–107.88× for nested
SMP, with seven or eight cases above 100× depending on the CPU
and run. Delaying both saves improved distinct-seed results in
one comparison, but both the scalar and vector reconstruction
versions stayed below 100× for nested SMP. Pausing display saves
after consecutive misses did not eliminate the distinct-seed
overhead. That variant reached 101.96× and 104.42× in the full
comparison and slowed nested page by 3.4–3.6%.

All full comparisons matched the original benchmark checksum.
The layout and admission trials matched the mutation and
four-thread diagnostics. The delayed-trace and pausing variants
passed the callback, replay, and allocation-failure suites and
the 64 KiB stack checks. The worktree kept the existing path.


## Nested trace and display reuse with seed admission

The runner now reuses the original generation trace and formatted
display for built-in checks of `[]const []const u32`. Each thread
tracks recent seeds and bypasses the shared caches after eight
consecutive fresh seeds. The two caches use separate 12 KiB arenas.
A hit copies the trace into private storage before calling the
property, and copies the display into the report's staging buffer.

The table compares the fixed original executable, the previously
verified worktree, and the final worktree. These are medians in ns/op
from 15 processes per executable per CPU, with their order shuffled
within each round. All 90 processes produced checksum
`15923136669447836128`. The timed executable and its installed copy
had identical SHA-256 digests before and after the comparison.

| CPU | Allocator | Case | Original | Previous | Final | Speedup |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 4 | page | `check pass u32 observed` | 841,512.7 | 49.5 | 49.8 | 16,897.85× |
| 4 | page | `check shrink u32` | 1,572,064.9 | 7,760.4 | 7,874.1 | 199.65× |
| 4 | page | `check shrink [256]u32` | 153,559,501.3 | 157,495.0 | 157,818.1 | 973.02× |
| 4 | page | `check shrink [][]u32` | 5,226,966.4 | 25,073.8 | 25,309.3 | 206.52× |
| 4 | smp | `check pass u32 observed` | 10,232.2 | 51.1 | 51.3 | 199.46× |
| 4 | smp | `check shrink u32` | 10,647.8 | 86.2 | 87.5 | 121.69× |
| 4 | smp | `check shrink [256]u32` | 36,255,080.4 | 79,370.5 | 78,978.5 | 459.05× |
| 4 | smp | `check shrink [][]u32` | 612,454.4 | 7,988.9 | 5,589.4 | 109.57× |
| 9 | page | `check pass u32 observed` | 860,898.6 | 49.6 | 49.9 | 17,252.48× |
| 9 | page | `check shrink u32` | 1,603,799.4 | 7,929.3 | 8,123.8 | 197.42× |
| 9 | page | `check shrink [256]u32` | 154,177,774.4 | 158,312.9 | 158,577.1 | 972.26× |
| 9 | page | `check shrink [][]u32` | 5,289,804.4 | 24,933.5 | 25,988.0 | 203.55× |
| 9 | smp | `check pass u32 observed` | 10,908.0 | 51.5 | 51.2 | 213.05× |
| 9 | smp | `check shrink u32` | 10,502.3 | 87.1 | 88.8 | 118.27× |
| 9 | smp | `check shrink [256]u32` | 36,776,512.0 | 79,453.3 | 79,295.5 | 463.79× |
| 9 | smp | `check shrink [][]u32` | 636,032.9 | 8,041.5 | 5,644.5 | 112.68× |

Nested SMP shrink took 29.8–30.0% less time than on the previous
worktree. Nested page shrink took 0.9–4.2% more time. The first
full comparison of the same native machine code reached 97.73× for
nested SMP on CPU 9. Two subsequent 15-process comparisons cleared
100× in every case on both CPUs.

In a separate 3,000-distinct-seed diagnostic, the medians increased
from 6,651.0 to 6,683.0 ns/check on CPU 3 and from 6,547.8 to
6,610.1 on CPU 12. The first eight nested page-allocator checks
incurred median minor faults of 42–44 versus 35–36 previously.
The SMP window had 8 versus 6. No major faults occurred in the
44 instrumented runs.

The mutation differential matched 158,580 property calls and their
report digest. The four-thread differential matched the property
and report digests for 2,400 checks, including nested callbacks and
cache slot contention. Native verification completed 72/72 build
steps, including the full allocation-failure sweep and the consumer
test. The 32-bit x86 Linux build completed 42/42 steps with 242 tests
passed and one skipped. The full benchmark and 100 smoke runs
matched their checksums with a 64 KiB process stack.
