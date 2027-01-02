# Verification map

Correspondence table between the design properties currently
enumerated and their evidence — mathematical models, finite model
checking, and implementation tests. Completeness of the enumeration
and fidelity of the models to the implementation are **not**
guaranteed; the known-gaps section is part of the map. Wording was
tightened after an external gap review (Codex / GPT-6.1-Sol,
2026-11-19); several claims were narrowed to what the evidence
actually shows, and the TLA+ model was remodelled where it diverged
from the design. Rows 24–33 and the v0.3 validation record cover
design v0.3 (M1–M7). Rows 34–38 and the v0.4 validation record cover
design v0.4 (M1–M5). The design notes are in the history at commit
a49b1d0 (see README).

| # | Property | Evidence, scoped to what it actually establishes |
|---|---|---|
| 1 | Recorded choices are valid | In the Lean `Nat` model, normalization always yields a valid choice. Lean proves, over the `UInt64`-typed model of the replay line in `formal/lean/ZigpropFormal/Bridge.lean`, that it agrees with the `Nat` model for every bound and value (`normalizeU_toNat`) and so is always valid (`normalizeU_valid`); that `Source.draw` implements this model is argued and drift-monitored (`formal/manifest.zon`), not proved. For Source's normal random draws, recorded validity is checked for the enumerated bounds {1,2,3,7,1000,2^63,0} over finite samples (`formal/lean/ZigpropFormal/Normalize.lean`, `tests/meta.zig`) |
| 2 | Sentinel and replay normalization | The sentinel is the identity; normalization is idempotent for all bounds (Lean `normalize_idempotent_all`). Zig replay checks one bound-change case and one sentinel case (`tests/meta.zig`) |
| 3 | Replay fidelity | For one fixed bound sequence and draw count (300 draws), a normal replay reproduces the returned values and the re-recorded sequence (`tests/meta.zig`) |
| 4 | Determinism | The same derived seed and bound sequence reproduce the same finite Source sequence; one example pair of attempts (seed 42, attempts 0/1) is shown to diverge on one bound sequence (`tests/meta.zig`) |
| 5 | `deriveSeed` matches its specification | Outputs for 7 fixed inputs (including wrapping boundaries) are pinned by tests. Equivalence for all inputs is not proved; the pinned constants in `src/source.zig` are the spec |
| 6 | Zigzag rank encoding (D1, MF7) | Over unbounded `Int`/`Nat`, the encoding is a bijection with the specified sign order, the exact magnitude formula `(r+1)/2`, and magnitude monotonicity in the rank (Lean `Zigzag.lean`). Lean proves, over the `Int` models of the signed rank maps in `formal/lean/ZigpropFormal/Bridge.lean`, that they equal `zigzagEncode`/`zigzagDecode` (`valueToRankI_eq`, `rankToValueI_eq`), that signed width-W values and ranks below 2^W correspond for 1 ≤ W ≤ 64, minimum values included (`zigzagEncode_lt_pow`, `zigzagDecode_range`), and that these ranks fit `u64` (`valueToRankI_fits_u64`). That `src/gen.zig` `rankToValue`/`valueToRank` implement these models, `@intCast` safety at the Zig level, `i128` semantics beyond the stated bound (`valueToRank_i128_bound`) and float ranks are argued and drift-monitored (`formal/manifest.zon`), not proved |
| 7 | Shortlex acceptance cannot cycle (MF2, MF4) | Over `List Nat`, shortlex is a strict partial order and acceptance never grows the stored length (Lean `Shortlex.lean`). That the implementation applies it to re-recorded consumed values is milestone-3 test territory, not yet verified |
| 8 | Counterexamples are stored only after confirmed failure (MF5) | In the finite abstract model (now including the regressions phase and infrastructure-error aborts), a stored rank always belongs to the fixed `Failing` set (TLA+ `BestAlwaysFails`). Evaluation handling and Report construction in the implementation are not yet verified |
| 9 | `fixed_point` / `budget_exhausted` semantics (MF4) | The TLA+ model encodes pass rounds: `fixed_point` is reported only after a full round with no acceptance (`clean_finish`), `budget_exhausted` only at budget 0 before such a round completes. TLC checks this on 5 configurations (`ZigpropRunner`, `Empty`, `Zero`, `NoDiscard`, `Ratchet`); two more, `RatchetBad` and `RatchetTight`, are expected to fail (Layers) |
| 10 | Termination | In the finite abstract model, under weak fairness on progress transitions and assuming each individual evaluation terminates, all runs reach `done` (TLC, the same 5 configurations). Implementation and user-callback termination are out of scope |
| 11 | `gave_up` semantics | In the model, `gave_up` holds exactly when discards exceed the budget (`MaxDiscards + 1`) before enough valid cases; pass/fail attempts are blocked after the exceed. A `MaxDiscards = 0` configuration is checked |
| 12 | Performance | Single-run microbenchmarks of some Source operations with pre-reserved recording capacity are recorded as a baseline (`bench/BASELINE.md`). Allocation behaviour, generators, runner and shrink performance are unmeasured |
| 13 | Integer distribution (§4.1) | The all-zero draw sequence yields value 0 for every integer type tested (u1/i1 through u64/i64); i8 generation over 300 fixed attempts reaches all of {-128, 127, 0, -1, 1, -127, 126} (`tests/meta2.zig`). Class frequencies and uniformity are not measured |
| 14 | Generation of composite types (§4) | Deterministic per seed and replay-faithful for a struct mixing ints, optional and slice (recorded sequences match exactly); slice lengths respect `max_len`; the element budget converts nested expansion into `error.InvalidGeneration`; enums with explicit tag values generate only named fields (`tests/meta2.zig`) |
| 15 | Runner classification and regressions (§5, §7) | Meta tests cover: passed case counting, failure snapshot surviving the attempt arena and replaying to a failing value, same-seed reproducibility of the failure (attempt + choices), gave_up at exactly `max_discards + 1` discards, regression fail short-circuit, passing/stale regression counting, `error.InvalidConfig` rejection. The TLA+ model (rows 8–11) covers the same protocol abstractly |
| 16 | Shrinking (§6) | On the dedicated single-draw encoding, shrink reaches the exact minimum 10 for the property `x < 10` (design §8), from both random search and a regression entry; an already-minimal entry stays `fixed_point`. Budget accounting is cross-checked against an external generator-call counter, and the budget boundary is pinned both ways (exact fit = `fixed_point`, one less = `budget_exhausted`; an acceptance on the last unit still reports exhaustion next). Acceptance has two code paths, both requiring the re-recorded candidate to fail (since v0.3: with the same failure kind, row 28): `tryAccept`, used by every pass except P4, replaces the stored sequence only with one whose key sequence is strictly shortlex-smaller; `tryRatchet`, used by P4 only (design v2.1 / row 18), accepts a key-equal sequence of the same length that rewrites one integer or float pair from another class into class 3, a one-way move. The termination measure is the pair (key shortlex, number of pairs outside class 3). Lean proves that this order is well-founded over `List Nat × Nat` (`measureLt_wf` in `formal/lean/ZigpropFormal/Measure.lean`); that `tryAccept` and `tryRatchet` lower it is observed by the accept hook in `tests/meta9.zig`, not proved (known gaps). The `[]u8` test observes the final sequence no larger than the original and still failing. P1's unaligned chunk positions are pinned by a dedicated test. Post-review fixes (Sol, 2026-11-19): initialization OOM leak, budget control via flag instead of an error name, sticky-error priority over `InvalidGeneration`, P1 position stepping (`tests/meta3.zig`). The §9 mutant targets are rows 17/18; the v0.3 passes are row 26 |
| 17 | §9 validation targets (measured 2026-11-19, `zig build validation`) | **T2 RLE: criterion MET** — discovered 10/10, shrunk to exactly a single run of length 256 on 10/10 seeds; the hand-written loop found failures but never the minimal input. **T1 varint: criterion NOT MET (pre-v2.1)** — discovered 10/10 but only 4/10 shrank to exactly 2^28; the other 6 converged to 4294967294 (2^32−2), a boundary-set element. Diagnosis: the D1 class draw disconnects choice-value shortlex from value simplicity — the boundary class cannot reach 2^28, and a class 3→1 decrease is shortlex-"smaller" while jumping to a huge value. Both correct codecs passed 10/10 (control). Superseded by row 18 after the v2.1 fix. Full data: the author's validation note of 2026-11-19 |
| 18 | Rank-normalized acceptance + P4 re-expression (design v2.1, §4.1/§6) | Source records a canonical key per choice (default = value); integer generation annotates its pair with the value's rank and skips the pair's second position; acceptance compares filtered key sequences by shortlex, and P4 accepts a key-equal rewrite of an integer pair into the full-domain class. Pinned by tests/meta4.zig (annotation shape; a boundary-class regression shrinks to exactly 2^28; a full-domain regression is not diverted). **§9 re-measured 2026-11-19 after the fix: T1 discovered 10/10, exact 2^28 10/10 — criterion MET; T2 unchanged, 10/10 exact, MET; controls 10/10.** Termination rests on the lexicographic measure (key shortlex, number of non-canonical pairs). Lean proves the measure well-founded over `Nat` (`formal/lean/ZigpropFormal/Measure.lean`), not that the implementation's acceptances lower it; TLA+ models P4 only as the abstract `ShrinkRatchet` (see known gaps) |
| 19 | v0.2 M1: float generation (design v0.2 §1) — sign-interleaved magnitude rank; purpose-built class mix (small ints / boundary / dyadic grid / full domain); NaN patterns collapse to infinity and pairs are keyed by the produced value's canonical rank | Meta tests (`tests/meta5.zig`): f16 class-3 mapping is exhaustive over all 65536 ranks (each non-NaN pattern produced once, NaN payloads collapse onto the infinities, keys equal produced ranks); f32/f64 landmark ranks, boundary and grid classes pinned; a class-0 regression (choice 31 = +16; the class-0 list has no −0, so index 2k−1 is +k and 2k is −k) fails as a regression (`regression_index` asserted) and shrinks to exactly 1.0, while the passing entry (choice 32 = −16) is counted in `regressions_passed`; `x - x == 0` discovers and shrinks to infinity. Golden replay tests pin the pre-v0.2 generation paths (§0/SF5) |
| 20 | v0.2 M2: tagged union generation (design v0.2 §2) — tag index draw then payload draws; named variants only for non-exhaustive tags; untagged unions rejected at compile time | Meta tests (`tests/meta6.zig`): draw shape and zero-draw form pinned by replay; the corrected §2.2 rule (MF4) is pinned both ways: a two-key .big failure shrinks to the one-key .none despite declaration order, and two one-key void variants shrink to the smaller tag index; nested union values format readably with {any} (NTH2) |
| 21 | v0.2 M3: recursive types (design v0.2 §3) — canonical comptime unfolding state (the set of container types entered on the path, sorted by `@typeName`, plus a re-entry counter n capped at 16), runtime depth budget (Limits.max_depth, default 8, validated against the cap), compositional cut forms | Meta tests (`tests/meta7.zig`, `tests/meta8.zig`): the files compiling at all are the §3.2 prerequisite — self / mutual / union-mediated recursion (meta7) and types with several routes back to themselves (JSON-like list + obj→Pair, AST-like add + let→body, a struct with two self slices; meta8) compile without unrolling recursive depth. The original implementation shared instantiations by set and count. The current generator indexes recursive containers by type and tracks their presence at runtime; at max_depth = 0 every recursive occurrence below the root is generated in its cut form. The cut form changed in v0.3 (row 32): only the channels that reach the cut type are cut (a slice is empty with no length draw; a union draws `index(m)` among its admissible variants, with no draw when m = 1); every other field is generated normally in the post-limit state. Under v0.2 every field of a cut value took its zero form with no draws; depth restored across siblings and on the error path (both pinned by replay); a tree failure shrinks path-locally; max_depth above the cap is InvalidConfig. Two implementation bugs were caught by these tests during development: a defer scoped inside the depth-check block restored the depth immediately, and counting channel types (slices) as occurrences cut a value's own kids slice |
| 22 | v0.2 M4: pre-registered validation targets T3/T4 (design v0.2 §4), seeds 0-9, max_cases 200 | `zig build validation`: T3 (f32 codec, mutant drops mantissa low byte): discovered 10/10, subnormal reach 10/10 (the gate), and the exact mathematical minimum rank 2 (least positive subnormal) attained 10/10 with 17-40 shrink evaluations; the hand loop's best rank over 200 samples was ~1.2M-46M. Attainment 10/10 is confirmed, but the registered design did not isolate which shrink path dominates (boundary-class index descent vs P3 rank descent). T4 (recursive JSON-like union, mutant truncates every list to 2): discovered 10/10, exact structural minimum list[int 0, int 0, int 0] 10/10 with 102-305 evaluations; the no-shrink hand loop's best key length was 8-73. Correct-codec controls passed 10/10 for both. Both criteria MET |
| 23 | v0.2.1 fix batch (review of v0.2.0, 2026-11-19) — C1: comptime unfolding re-keyed from the ancestor path tuple to the canonical (set, n) state, so multi-path recursive types compile; I1: `cutExists` accepts void and zero-length arrays, making the void branch of the union cut live (design §3.3); I3: the vacuous float regression test repaired; `max_cases = 0` rejected as InvalidConfig | `tests/meta8.zig` (multi-path compile tests; void-variant cut with zero draws pinned by replay; an all-void union field no longer fails the cut; zero-length-array variants chosen as cut), the corrected class-0 test and the new passing-regression test in `tests/meta5.zig`, `regression_index != null` asserted on every regression-driven failure test (meta3/4/5/6/7), and the `max_cases = 0` test in `tests/meta2.zig`. Golden replay pins unchanged |
| 24 | v0.3 M1: golden extension (design v0.3 §7.4, D35): replay (R) and random (S) pins for every shape, recorded before any generation change | `tests/meta10.zig` (147 (R) and 40 (S) pins at M1: every integer width and class, the W = 8/16/17 boundaries, f16/f32/f64 in every class with five NaN patterns and ±0 compared bit-exactly, enums, optionals, arrays, nested slices, struct, union) and `tests/meta10_rec.zig` (the recursive-cut group, kept in its own file because M7 rewrites it). Recorded from unchanged v0.2.1 sources (commit 98c49e9). History: unchanged through M2–M5. At M6 the (R) pins changed in bound fields only (amendment A1). For this record that was re-checked with a word diff of `tests/meta10.zig` between 96c3773 and 87b6347: the (R) section has exactly 51 float class-draw bounds 4 → 5 and 7 integer class-2 bounds 65536 → R (u17, u32, u64, i17, i32, i64 and S3's u32 field), and no value, key, skip or consumed token changed. M7 did not touch `tests/meta10.zig`. At M7 (17dc373), the move to `generator_version` 2 re-recorded 2 (S) pins in `tests/meta10_rec.zig`, `random_json#1` and `random_json#3` (value, choices, keys, skips); this record was missing until pin-guard's history check found the gap (verification pipeline M4, 2026-11-20). Display strings are not pinned (§7.4; v0.2 §0's claim was retracted in M1, F1). Kind: pinned by tests |
| 25 | v0.3 M2: span annotations (§3.2, D18): one element span per slice element (with its length draw's position), one occurrence span per struct/union generation (with a type id), metadata only | `tests/meta9.zig` "spans: …" (5 tests: shapes, cut occurrences, union occurrences, stable type ids, well-formed spans under random generation). M2 exit (commit 053d923): every M1 pin passed unmodified, meta3's evaluation counts unchanged, T1–T4 per-seed evaluation counts identical to v0.2.1, so spans did not change generation or shrinking. Kind: pinned by tests |
| 26 | v0.3 M3: new shrink passes (§3, D17, D19–D22): P6 subtree promotion, P5 element deletion with the length draw lowered, P1b (chunk sizes 7, 6, 5, 3 at the fixed point), round P6 → P5 → P1 → P4 → P2 → P3 (+P1b), early exit after budget exhaustion (a flag, not an error); every new pass accepts only through `tryAccept` (row 16) | `tests/meta7.zig`: the tree failure now shrinks to `{7, []}`, keys `[14, 0]` (v0.2's `{0, [{7, []}]}` retracted in the test comment). `tests/meta9.zig`: P5 `[1, 7, 3]` → `[7]`, P6 lifts a deeply nested failing node, P1b deletes a size-3 chunk, the acceptance-monotonicity hook over T6/T7 shapes on seeds 0–9 (every non-lateral acceptance strictly shortlex-smaller), the internal pass mask, early exit (1 evaluation, then `budget_exhausted`). meta3 passed unchanged at M3, evaluation counts included. Termination of the new passes is **argued only** (§3.4: each acceptance decreases the row-16 measure, and the budget bounds the loop). Kind: pinned by tests; termination argued |
| 27 | v0.3 T6/T7 (§8.2; gates: found ≥ 8/10 and minimal ≥ 8/10, control 10/10) | T6 (tree, a node with value 7 miscounted, `max_len = 4`, `max_depth = 3`): found 10/10, minimal `{7, []}` 10/10, control 10/10: **MET**. T7 (`[]const u8`, an element 7 mis-summed): found 10/10, minimal `[7]` 10/10, control 10/10: **MET**. Measurement only: v0.2.1 (M0-e) T6 minimal 0/10 (7 never landed at the root), T7 minimal **8/10**. The registered prediction that v0.2.1 stops at `[0, …, 0, 7]` was wrong on 8 of the 10 seeds (amendment A2), so **T7's gate does not separate v0.3 from v0.2.1 on this seed set**; it is kept as registered. Ablations: P6 off still minimal 10/10 on T6 (P5 and P1b also lift these trees); P5 off minimal 8/10 at M3, 10/10 since M6's distribution change. So neither ablation isolates its pass on these seeds; only T6's v0.2.1 baseline (0/10) separates. Total evaluations T6 837, T7 555. Kind: gate; ablations and baselines measured only |
| 28 | v0.3 M4b: the new API (§5, D26–D32, D36): `checkWith` with a context and `*Case`, properties returning `anyerror!bool`, `Failure` kinds with P(C) = “fails with the same kind”, every property error a failure whatever its name, named Report payloads and `Origin`, display regenerated without calling the property, `*OrError` ×3, the pasteable `regressionEntry`, the typed `RegressionFile`; the core never prints | `tests/meta12.zig` (14 tests: property errors never reach `check`'s error set, kind-preserving shrink, `returned_false`, context passing, regression and random origins, report ownership, OrError mapping, a mutating property cannot corrupt the original display, `{f}` vs `{any}`, the printed entry round-trips through `tests/meta12_entry.zon`, the empty and multi-choice entry forms, the `regressions.zon` import), and the same import in `tests/meta11.zig`. CI greps `src/` for `std.debug.print` outside the wrappers. T9 (T4 through `checkWith`, `case.allocator`, no globals): found 10/10, exact 10/10, shrunk choices identical to T4's on 10/10 seeds, 0 leaking seeds under `DebugAllocator`, control 10/10 with 0 leaks, no container-level T9 buffer: **MET**. T9e (decoder returns `error.UnexpectedLength`): found 10/10, failure `returned_error(UnexpectedLength)` 10/10, 245 hook-observed acceptances with 0 kind violations, 0 leaks: **MET**. A `{any}` display never uses a nested type's custom `format`, only a top-level one (M0-d). `tests/api_surface.zig` pins the names of zigprop's pub declarations (`internal` by name only), the `Report` and `Failure` tag names, and the `Config` and `Limits` field names with whether each has a default; it fixes names and shapes, not behaviour. Kind: pinned by tests; gate |
| 29 | v0.3 M5: structural fingerprint and stale detection (§4, D23–D25): FNV-1a over a canonical serialization (names and comptime fields excluded, recursion by back-reference), `max_len` kept only when a slice is reachable and `max_depth` only when a recursive type is, both kept for custom generators; the §4.5 decision table; `fail_on_stale` (default false) honored only by `*OrError` | `tests/meta11.zig` (16 tests: golden hashes for 12 types, rename invariance and shape sensitivity, limit normalization, reachability predicates, every decision-table row, `fail_on_stale`, the known miss pinned, a version-1 file without fingerprints). T8 (entries printed by `regressionEntry` for T1/T6/T7 failures on seeds 0–9, parsed back): every row 10/10, **MET**. Two deviations, both reported at M5: row (f) “variant added” uses T4's `Value` entries, since T1/T6/T7 have no union; row (j) uses a custom single-draw generator over T1's type and mutant. Row (j) is the **known miss**: a custom generator's mapping change with the same draw shape is not detected (10/10 missed, as documented). Kind: pinned by tests; gate |
| 30 | v0.3 M6: distribution (§2, D14–D16), random mode only: integer class 2 is log-uniform (one `{bound = R, value = rank}` choice, replayed as `range(R)`), floats gain class 4 (moderate magnitudes; class draw `range(5)`; canonical form still class 3); replay meaning unchanged, `generator_version` stayed 1 at M6 | `tests/meta10.zig`: class 2 replays as the rank for every width u1…u64 and i1…i64; a log-uniform width histogram for u64/i64 (65 × 1000 draws; 99.9% applied to the whole histogram, Bonferroni per bin [875, 1125] and chi-square < 104.7). The per-bin 99.9% interval [897, 1103] fails on this seed (width 14 = 1106, chi-square 73.4); the whole-histogram reading was chosen after seeing that, and is reported as such. Also: class 4 is finite, normal and within the exponent range for f16/f32/f64, with both signs; P4 ratchets class-2 and class-4 pairs to class 3 with equal keys. M6 exit: (R) pins changed only in bounds (row 24, re-checked); 13 meta10 and 3 meta10_rec (S) pins re-recorded after review (pin-guard counts 15 in meta10: the other 2, `random_f32#0/#1`, changed only in a class-draw bound in `choices`, 4 → 5); F2's fixed-seed tests re-run (meta5's seed-42 golden re-recorded; the passing class-0 regression test no longer relies on seed 0's first cases). Kind: pinned by tests |
| 31 | v0.3 T5/T5s (§8.2; gates: found ≥ 8/10 and minimal ≥ 8/10, control 10/10) and T5-F | T5 (u64 LEB128, the 4th byte of a 4-byte encoding ignored): found 10/10, minimal 2^21 = 2097152 10/10, control 10/10: **MET**. T5s (i64 zigzag, same mutant): found 10/10, minimal 2^20 = 1048576 10/10, control 10/10: **MET**. v0.2.1 (M0-e): found 0/10 on both, as predicted, so the discovery comes from the distribution change. Measurement only: 1780 evaluations and 10 P4 acceptances in total, for each of T5 and T5s. T5-F (no gate): 415/2000 f64 values with exponent in [−20, 20] and non-zero low 20 mantissa bits on v0.3, vs 8/2000 on v0.2.1 (scratch run at M6). Kind: gate; T5-F measured only |
| 32 | v0.3 M7: cut scope (§1.3, D12, D13): `reaches`, one `admissible` function shared by the existence check and the cut, `cutRel`; at a cut only the channels reaching the cut type stop, others generate on a fresh path that cuts on re-entry; a cut union draws `index(m)` among its admissible variants | `tests/meta9.zig` "cut: …" (5 tests): the all-zero replay of the cut form agrees with `cutExistsRel` on 17 types, with the admissible sets and reachability edges of the zoo; Tree2's non-recursive fields are generated at the cut; a cut Json draws its tag among 4 admissible variants (`.str` and empty `.list` both observed); an independent recursive type below a cut nests at most one level (Tree3/Other); custom generators calling `generate` stay bounded for max_depth 0–3. `tests/meta8.zig` cut tests rewritten for v2 (void and zero-length-array variants chosen by a tag draw; non-reaching fields generated). The m = 1 “no tag draw” path (`src/gen.zig`) is pinned by `tests/meta9.zig` "cut: a single admissible variant (m = 1) draws no tag", and m = 0 is pinned unreachable for the listed types by "cut: every union a cut of a listed type meets has an admissible variant (m = 0 unreachable)". T4 held (10/10, 10/10). meta8 compile step, measured at M8 (1-s resolution, from `zig build --summary all`): 3 s when compiled alone, with the std cache warm; 4 s and 7 s in two fresh-cache full builds, which compile all 15 test binaries in parallel. M0-a measured 2 s, sequentially, on v0.2.1 and on the prototype. Termination of cut-form generation is **argued only** (§1.3). Kind: pinned by tests; termination argued |
| 33 | v0.3 M7: `generator_version = 2` (§7.1–7.3, D34): v1 entries are stale as `gen_version_mismatch` and are not replayed; no migration tool, no v1 switch | `tests/meta11.zig`: a v1-recorded entry that would fail if replayed is not replayed under version 2, and with `fail_on_stale` the wrapper returns `error.StaleRegression`; the version-1 ZON file's 3 entries are now all stale (before M7: 3 passed, 2 unverified). `tests/meta2.zig` "regressions: passing entries are counted, stale versions skipped" now uses a `gen_version = 1` entry. Printed entries carry `.gen_version = 2` (`tests/meta12.zig`, `tests/meta12_entry.zon`). The retired v1 recursive-cut pins are kept as comments in `tests/meta10_rec.zig`. Kind: pinned by tests |
| 34 | v0.4 M1: `void` generates with no draw and no span (D49); `generator_version` stays 2 (D50) | `tests/meta10.zig` "golden (R): void replays with zero draws" (3 new (R) pins: `void`, `struct { x: void }`, a struct mixing `void` with two bools). pin-guard classified them as added and every existing pin as unchanged. Kind: pinned by tests |
| 35 | v0.4 M2: draws inside the property (D39–D44): `Case.generate`/`index`/`choose` record into the attempt's own Source through the generation path; the post-property checks (sticky error, then `max_draws` or the discard flag, then exhaustion in the runner and regression phases) outrank the verdict; an element-budget overflow, `index(0)` or an empty `choose` set discards; a property's own `InvalidGeneration` is still a failure | `tests/meta13.zig`: "case: draws record into the attempt's Source", "case: a regression replay that runs past the end is stale discarded, not a verdict", "case: exceeding max_draws inside the property is a discard", "case: the post-property checks outrank the verdict", "case: an element-budget overflow inside the property is a discard, a property's own InvalidGeneration is a failure", "choose: always one draw, bound = enabled count; empty set discards", "index: one draw keyed by its value; index(0) discards", and two OOM tests. Each check and the D42 sticky-error line were removed once during M2 and the tests went red. T11 gate (2) (validation record below) shows an in-property draw recording exactly what the same draws in a custom generator record. A property that draws nothing is unchanged: the T1–T9e validation output is byte-identical to the v0.3.1 reference (v0.4 validation record). Kind: pinned by tests; gate |
| 36 | v0.4 M3: the draw log (D46): each draw logs its positions and how to show it; a failing evaluation copies the log out of the arena, and the shrinker keeps it with the best sequence | `tests/meta13.zig` "draw log: entries match the draws, are copied on failure and survive the arena", "draw log: a property that draws nothing logs nothing"; `tests/oom.zig` "oom: a property that draws survives every allocation failure". `formal/manifest.zon` took `shrinkWith`'s new hash; the TLA+ model does not reflect the log (known gaps). Kind: pinned by tests |
| 37 | v0.4 M4: `Case.steps` (D45): one length draw; each step is an existing `.element` span tied to it, so P5 and P6 delete steps as they delete slice elements; no new span kind and no new pass | `tests/meta13.zig` "steps: one length draw, one element span per step, an early return closes the open span", "steps: a finished loop closes its last step and draws after it belong to no step", "steps: running out of the element budget ends the loop and discards the attempt". T10 (validation record below). Kind: pinned by tests; gate |
| 38 | v0.4 M5: report and compatibility (D47, D48, D51, D61): `Report.Failed.original_draws`/`shrunk_draws`/`reproduced` (defaulted), the `drawn:` section of the `*OrError` print, the reproduction check only when the shrunk sequence drew, `Fingerprint.property_draws` keeping every limit | `tests/meta12.zig` "drawn: the report owns the drawn values, grouped by step, and reproduces the failure", "drawn: the printed section groups a step's draws and marks the last step", "drawn: a property that draws nothing has no drawn values and no reproduction check", "drawn: the OrError wrapper prints a drawing property's failure"; `tests/meta11.zig` "fingerprint: property_draws keeps limits"; `tests/meta12_entry.zon` unchanged, so v0.3 entries print and round-trip as before. `tests/api_surface.zig` now also pins `Case`'s declarations and fields, `Report.Failed`'s and `Fingerprint`'s fields, and `checkWith`'s type name (a generic function's type equals no hand-written function type, so the name is compared). Adding a `Case` method and removing a `Failed` default were each tried once and turned it red. Kind: pinned by tests |

## v0.3 validation record (final M8 run, 2026-11-19)

`zig build validation`, seeds 0–9, `max_cases = 200`, `shrink_budget = 2000`, at the M8 commit. Every §8.3 gate:

| Target | Gate | Result |
|---|---|---|
| T1 varint u32 (4-byte truncation) | found ≥ 8, 2^28 exact ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** (shrink evaluations 208–508) |
| T2 RLE (run length truncated to u8) | found ≥ 8, single run of 256 ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** (27–76) |
| T3 f32 codec (mantissa low byte dropped) | found ≥ 8, subnormal ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET**; exact rank 2 10/10 (measured; 17–37) |
| T4 recursive union (lists truncated to 2) | found ≥ 8, `list[int 0 ×3]` ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** (145–176; v0.2.1: 102–305) |
| T5 u64 mid-range varint | found ≥ 8, 2^21 ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** |
| T5s i64 zigzag mid-range varint | found ≥ 8, 2^20 ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** |
| T6 tree, subtree promotion | found ≥ 8, `{7, []}` ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** |
| T7 slice, element deletion | found ≥ 8, `[7]` ≥ 8, control 10/10 | 10/10, 10/10, 10/10: **MET** (non-discriminating, row 27) |
| T8 (a)–(j), 21 row instances | each 10/10 | all 10/10: **MET**; (j) is the documented miss |
| T9 T4 via `checkWith` | found ≥ 8, exact ≥ 8, choices = T4's on every seed, 0 leaks, no global buffer | 10/10, 10/10, 10/10, 0, none: **MET** |
| T9e error path | found ≥ 8, kind reported on every discovery, 0 kind violations, 0 leaks | 10/10, 10/10, 0 of 245, 0: **MET** |

Measurement only (§8.3): evaluation counts and P4 acceptances (rows 27, 31, above); T5-F (row 31); T6/T7 ablations and v0.2.1 values (row 27); meta8 compile time (row 32). **Not measured:** T4's discard count (the harness does not print it) and the span bookkeeping overhead in the benchmarks.

Which milestone moved which number (per the milestone commits): M2, M4a, M4b and M5 left T1–T4 unchanged (M4a's and M4b's validation output was byte-identical to the previous milestone's). M3 left T1 and T3 unchanged, added one evaluation per seed to T2 (one P1b candidate) and changed T4 to 141–182 evaluations. M6 moved the per-seed numbers of T3, T4, T6 and T7 (M6 commit message). M7's effect on per-seed numbers was not recorded, because the session that implemented it was lost before reporting. The T9e acceptance count went from 243 (M4b, unchanged at M5) to 245 at M6 or M7. No gate result fell below its gate at any milestone, according to the milestone commits and the director's re-run of M7.

## v0.4 validation record (M5 tree, 2026-11-23)

`zig build validation`, seeds 0–9, `max_cases = 200`,
`shrink_budget = 2000`, default Limits. The T1–T9e output is
byte-identical to the v0.3.1 reference (first 15162 bytes; compared
at M1, M2, M5 and M6, while the M3 and M4 comparisons were lost with
the session that ran them); the v0.4 targets print after it under
`== v0.4 targets ==`. Gates were frozen after the v0.3.1 baselines
were measured (design v0.4 Amendment A-M0).

| Target | Gate | Result |
|---|---|---|
| T10 slot map, generation-checked handles (mutant: `remove` keeps the generation) | found ≥ 8, keys `[3,0,0,1,0,0,0]` ≥ 8, `returned_error(HandleReused)` on every discovery and every acceptance, `reproduced` 10/10, 0 leaks, drawn texts on minimal seeds, control 10/10 with 0 leaks | 10/10, 10/10, 10/10 with 0 kind violations in 105 acceptances, 10/10, 0, 10/10, 10/10 and 0: **MET** |
| T11 interactive draws (`Width`, then `[]const u16` or `[]const u4`; fails iff sum ≥ 1000) | (1) found ≥ 8, keys `[0,1,1000]` ≥ 8; (2) shrunk choices and evaluations identical to the generator form 10/10; (3) drawn texts 10/10; (4) entry replays 10/10; (5) `reproduced` 10/10; control 10/10 | 10/10, 10/10; 10/10 (the generator form also equals the v0.3.1 reference on 10/10); 10/10; 10/10; 10/10; 10/10: **MET** |
| T12 stateful regression entries (T10 entries; row (f) T11's) | rows (a)–(d), (f) on every minimal entry; (e) is the documented miss | entries `[3,0,3,0,1,0,0,3,0]` 10/10; (a) failure 10/10, (b) passed 10/10, (c) stale `discarded` 10/10, (d) stale `unconsumed_suffix` 10/10, (f) stale `fingerprint_mismatch` (`max_len`) 10/10; (e) reordered `Op` passes 10/10 (missed, as documented): **MET** |
| T14 tail-dependent verdict (`[]const struct { a: u8, flag: bool }`) | found ≥ 8, keys `[1,7,0]` ≥ 8 with P5 on, control 10/10 (M0 condition P5-off ≤ 4/10: 0/10) | 10/10, 10/10, 10/10: **MET** |

Measurement only, each with its pre-registered prediction:

- T10 with P5 disabled: minimal 9/10 (predicted ≥ 8/10, held), 1143
  evaluations against 1104 with P5. Seed 5 stopped at six steps.
- T10-B1, the blind `[]const Cmd` encoding: found 0/10 (predicted 0/10).
- T10-B2, the state-interpreted `[]const Cmd` encoding: found 10/10 and
  minimal 10/10 (predicted ≥ 8/10), 1374 evaluations, each seed equal to
  the v0.3.1 value.
- T10 Limits discards: 0 (predicted 0).
- T11 evaluations: 997, the same as the generator form on v0.3.1.
- T13, the determinism probe (a context counter carried across
  evaluations): found 10/10 and `reproduced == false` on 10/10 seeds.
  **The prediction was 5 ± 3 and is wrong.** The counter was odd at
  the check on all 10 seeds, so the parity is not the coin flip the
  prediction assumed. The mechanism was not traced. Control (i), a
  counter that is carried but unused, gives `reproduced == true` 10/10.
  That is the documented non-detection. Control (ii), with no counter,
  gives true 10/10.
- T14 with P5 disabled: minimal 0/10 and the per-seed f-shape 6/10
  (predicted 10/10; Amendment A-M0). Evaluations are 9070 against 652
  with P5.

What the targets do not separate:

- T10 does not separate v0.4 from B2. Both find the bug on 10/10 seeds
  and reach the same minimal keys.
- T10 does not isolate P5: the early-returning property shrinks
  without it on 9/10 seeds. T14 is the target that isolates P5.
- No target backs claim (d) of design v0.4 §1, a real user's scenario.
  The slot map is a bug the designer planted. What in-property draws
  add over B2 is not finding power. They avoid the blind-encoding
  trap (B1), give keys bounded by the state, show only what ran, and
  allow draws whose number and type depend on state.

Amendment A4 sweep, seeds 10–109, run once locally on the M6 tree
(32.9 s wall): T10 minimal 97%, T11 minimal 100%, T11 agreement with
the generator form 100%, each T12 row 97% (counted on minimal
entries), T14 minimal with P5 on 100%, `sweep-below-threshold: none`.
Printed without an issue condition: T10 P5-off minimal 89%, T10-B1
found 0%, T10-B2 minimal 100%, T14 P5-off minimal 1%, T13
`reproduced == false` 99%. The nightly job runs these rows on Actions;
its 2026-12-25 run printed the same ratios.

## v0.5 validation record (release tree, 2026-12-26)

v0.5 adds no validation target and no generator change
(`generator_version` stays 2). It changes how values are sampled,
replayed, shrunk and reported, so this record compares it with v0.4.0.
All runs are local, on x86-64 Linux with Zig 0.17.1.

- `zig build validation` (seeds 0–9): every gate of T1–T14 is met, and
  the output is byte-identical to v0.4.0 (26248 bytes).
- The Amendment A4 sweep (seeds 10–109) is also byte-identical to
  v0.4.0 (182311 bytes), with `sweep-below-threshold: none`.
- Reports: a one-off program, not in the tree, ran both versions over
  22 types (integers, floats, `bool`, enums, optionals, arrays, slices,
  nested slices, structs, unions and recursive types). It used 200
  seeds for 11 scalar types and 40 for the others, each seed twice,
  with `max_cases = 40` and `shrink_budget = 300`. Each seed went
  through `check` with a function and with a function pointer,
  `checkWith` with a property that draws, and a replay of the entry
  `check` had found. The hash over a weight computed from every
  property input, the choices, displays, draws, fingerprints, origins
  and evaluation counts was the same for all 22 types.
- That program found a compile error that the test suite had missed:
  `checkWith` and `checkCustom` on `[]const []const u32` did not
  compile after the trace cache was added, although they did in
  v0.4.0. `tests/meta4.zig` "nested u32 slices report the same failure
  through every entry point and context type" now covers it. No
  released version has the error.
- Time per check against v0.4.0, median of 5 runs on one CPU of a
  machine that was also running other work, SMP allocator, a new seed
  for every check: passing `u32` 30×, passing `[]const u8` 4.8×,
  shrinking `u32` 90×, `[256]u32` 452× and `[]const []const u32` 69×
  faster. The larger ratios in `bench/BASELINE.md` repeat five seeds,
  which the caches for repeated seeds favour. Other types were not
  timed.

## Layers

- **Unit / meta tests** (`zig build test`, CI: ci.yml) — the
  implementation as written, on every push.
- **Regression workflow** (`zig build e2e`, part of `zig build test`) —
  a user's test file with five planted bugs, `tests/e2e/workflow.zig`,
  run as its own binary. The build pastes the entries it prints into
  `regressions.zon`, recompiles, and requires the same failures from
  the entries. With the bugs fixed, the same entries must pass without
  being stale. It covers `checkOrError`, `checkCustomOrError` and
  `checkWithOrError` on one or two types each, with the default seed.
- **Lean** (`formal/lean`, CI: formal.yml) — the arithmetic core
  (normalization, zigzag, shortlex, the v2.1 measure) as
  mathematics, independent of the implementation. Core-only Lean, no Mathlib; CI runs an axiom
  audit (`check-axioms.sh`) that fails on `sorryAx`; the sorry grep
  is an auxiliary check only.
- **TLA+ / TLC** (`formal/tla`, CI: formal.yml) — the runner/shrink
  *protocol* as a state machine, with choice sequences abstracted to
  shortlex ranks. Seven configurations: four cover the base protocol,
  the empty failing set, rank 0, and a zero discard budget;
  `Ratchet` adds P4's lateral move with the decrease check;
  `RatchetBad` drops the check and must violate
  `AcceptsBoundedByMeasure`; `RatchetTight` must violate
  `accepts <= 10`, so the bound of 11 stays reachable.
- **Benchmarks** (`zig build bench`, CI: smoke in ci.yml, full in
  bench.yml) — performance evidence, not correctness gates.

## Known gaps (honest list)

- The Lean and TLA+ models do not describe the replay optimizations:
  retained scratch storage, batched and incremental integer replay,
  borrowed replay segments, display-only replay, projected integer
  slice edits and deletions (including their stack-backed inputs), or
  direct scalar sampling, display rendering and shrink replay.
  The runner's caches for the original nested unsigned slice trace and
  display are also outside the TLA+ model.
  Differential tests in `tests/meta4.zig` compare replay values, cursors,
  candidate evaluations and recorded choices against the ordinary paths.
  The two-choice integer pass loop also has a differential test that
  compares every property input and the final report over budgets 0–255.
  The models also omit the direct PRNG word draws used for uniform and
  log-uniform sampling. The stream test in `src/source.zig` compares these
  draws and their recorded choices with `std.Random`.
  For AVX2 integer sampling, the tests in `src/gen.zig` compare each
  batch lane against scalar sampling, including seed wraparound. The
  stateful failure test in `tests/meta4.zig` compares callback inputs and
  the first reported failure across batch boundaries.
- The models do not represent the staging allocator or the shared
  allocation for a failure report's choices and displays.
  For larger reports without a property draw log, the runner transfers
  source storage to the shrinker. It can retain heap-backed original
  choices for a built-in nested integer report. The shrinker borrows
  the retained choices for suffix deletion and copies the survivors
  before editing them. Allocation-count and failure-injection tests
  in `tests/meta4.zig` and `tests/oom.zig` exercise report ownership
  and keep the original choices intact through shrinking.
  The runner packs the report into the original allocation when the
  payload fits or the allocator can grow it. Unit tests in
  `src/runner.zig` cover remapping, zero-filled slack, and deallocation.
- Collection generation reserves choices for a run of random integers
  together. The stream test in `src/gen.zig` compares values, choices,
  keys, spans and the next draw against one-at-a-time generation. For
  built-in nested integer checks, the runner defers the initial element
  spans and builds them after the shrinker tests suffix row deletions.
  A differential test in `tests/meta4.zig` compares callback histories
  and complete reports with ordinary span recording. For
  integer slices, `tests/meta4.zig` also exercises direct re-expression and
  checks that mutations of both row slices and elements stay local to
  each property call.
  The integer-slice deletion pass walks contiguous row and element
  spans. A differential test compares every candidate across empty
  rows, accepted deletions, and evaluation budget boundaries.
  For wider slices, the pass keeps decoded integers separate from the
  property input and compacts them after each accepted deletion. A
  wide regression compares its final trace and callback digest against
  ordinary replay when the property mutates rows and elements.
  Nested integer slices use 8 KiB fixed trace buffers during search and
  shrink, with backing allocations when those buffers fill.

- The Lean models work over `Nat`/`Int`; the implementation works
  over `u64` and finite integer types. For normalization, Lean
  proves, over the `UInt64`-typed model in `Bridge.lean`, that the
  replay rule agrees with the `Nat` model for every bound and value
  (`normalizeU_toNat`); that `Source.draw` implements this model is
  argued and drift-monitored (`formal/manifest.zon`), not proved. For
  zigzag, Lean proves, over the `Int` models of the signed rank maps
  in `Bridge.lean`, that they equal `zigzagEncode`/`zigzagDecode`,
  that signed width-W values and ranks below 2^W correspond for
  1 ≤ W ≤ 64, and that these ranks fit `u64`. Unproved: that
  `rankToValue`/`valueToRank` in `src/gen.zig` implement these models
  (argued and drift-monitored), `@intCast` safety at the Zig level,
  `i128` semantics beyond the stated bound, and float ranks.
- The TLA+ rank abstraction is **not** a proven refinement of
  shortlex on choice sequences: TLC checks the protocol given the
  abstraction, not the sequence comparison, re-recording, or bounds
  handling of the implementation.
- The TLA+ model does not include the internal accept hook: the
  `before_choices` and `after_choices` fields that the verification
  pipeline's M8 added to `AcceptEvent` (reported from `shrinkWith`) are
  not reflected on the formal side.
- The TLA+ model does not reflect the v0.4 draw log: the property's
  draws that `shrinkWith` now carries with the best sequence (design
  v0.4 D46, M3) are not modelled, and the model assumes that a
  property's draw structure is deterministic (D48).
- Lean proves shortlex and the v2.1 measure (key shortlex, pairs
  outside class 3) well-founded over `Nat` (`shortlex_wf`,
  `measureLt_wf`), with no `sorry`. It does not prove that the
  implementation's acceptances lower the measure. Lean proves, over
  the `UInt64`-typed model in `formal/lean/ZigpropFormal/Bridge.lean`,
  that the skip-filtered key comparison equals shortlex over the
  filtered, `toNat`-mapped key lists (`keyLess_iff_shortlex`), and
  that at equal filtered lengths the loop never reaches the unchecked
  `b` index (`keyLoop_eq_some`). That `src/shrink.zig`
  `keyShortlexLess` implements this model is argued and
  drift-monitored (`formal/manifest.zon`), not proved. Loop
  termination in the implementation still rests on the evaluation
  budget, modelled in
  TLA+ as a protocol property.
- Random-mode draw correctness (uniformity of `intRangeLessThan`
  usage) and replay exhaustion interplay are only partially tested.
- OOM: `tests/oom.zig` fails each `alloc` call of a run in turn, both
  from that point on and as a single transient failure, and requires
  `error.OutOfMemory` or the result of the run without failures, with
  no leaks. The result is everything the report shows: the variant,
  origin, choices, the `Failure` compared with `Failure.eql`,
  evaluations, shrink outcome, displays, draws, fingerprint and
  regression summary. The same sweep runs again with every `resize` and
  `remap` refused. Each `resize` and `remap` request is also refused in
  turn, and one run moves the memory on every `remap`; neither may
  change the result or return an error. `zig build test` covers `check`
  on `[]const u8` and `[]const []const u32`, including reports larger
  than the staging buffer, `checkCustom`, `checkWith` on
  a recursive type, with a property that returns errors and with one
  that draws, and a report with a stale entry. It also covers runs that
  pass and runs that give up, comparing their case and discard counts
  and regression summary: `check`, `checkCustom` (passing only) and
  `checkWith` with a property that draws, each discarding some attempts,
  and a passing run for each stale reason. The three `OrError` wrappers
  are also swept on passing and giving-up runs in `zig build test`:
  no stale entry (with either value of `fail_on_stale`), a stale
  warning, and a stale entry that is an error (`GaveUp` takes
  precedence). A mixed-regression case through `checkOrError` pins
  all four stale notices, their order, fingerprint details and indices.
  `zig build oom-full` adds `check` on a recursive type, `u32` and a
  recursive union, `checkWith` on `[]const u8`, the regression replay
  path, and failures through all three wrappers, including a drawing
  property and stale entries with `fail_on_stale = true` (property
  failure takes precedence).
  The wrapper sweep calls the actual public API, comparing the exact
  returned result (success, `PropertyFailed`, `GaveUp` or
  `StaleRegression`) and captured stderr bytes against the fault-free
  baseline. A propagated core OOM must print nothing. Only after an
  injected alloc failure may a failure's drawn section be replaced by
  the exact `error.WriteFailed` diagnostic, or the regression entry by
  the exact `error.WriteFailed` or `error.OutOfMemory` diagnostic:
  Zig's allocating writer surfaces OOM as `WriteFailed` during writes
  and as `OutOfMemory` when taking ownership. All other bytes must match.
  Capturing the locked debug writer in a temporary file uses the test
  I/O and allocator, not the allocator under test; production code and
  public API are unchanged.
  Each case is one run with one seed, small limits and a small budget,
  so other sizes and seeds are not covered. The wrappers do not expose
  case/discard counts; the core Report sweep checks those. Differential
  comparison cannot detect a fault that leaves the return value and
  visible output unchanged, or a consistent change in unpinned output.
  The fallback check observes an injected allocation failure, not the
  exact print-time allocation that caused it.
  To check detection, run `python3 scripts/mutate-orerror.py`
  with Zig 0.17.1 on PATH (or pass `--zig /path/to/zig`). It first runs
  the clean wrapper tests, then compiles each independent mutant in a
  temporary checkout copy and requires a test failure, not just a
  compile failure. Mutants cover swallowing a stale-list OOM, wrong
  error precedence, missing or incorrect stale diagnostics, malformed
  print-time fallback diagnostics, and output on a propagated core OOM.
  On x86-64 Linux with Zig 0.17.1, the clean wrapper suite passed and
  all ten independent mutants compiled and were killed by assertions
  (2027-01-02). Use `--logs <directory>` to retain compiler and test
  output per mutant. The script is a developer verification command,
  not a CI gate.
- The GitHub Actions workflows ran for the first time on
  2026-11-19, after the repository went public: CI and Formal
  verification both passed. The Benchmarks workflow runs on demand and
  on pushes to `main` that touch the sources, the benchmarks or the
  build files. Actions are pinned by full commit SHA.
- Cross-platform behaviour: macOS runs in CI (a macos-latest job,
  green at the v0.3.0 release). 32-bit `usize`: ci.yml has a
  non-blocking `test-32bit` job (`zig build test -Dtarget=x86-linux`)
  that runs the tests and passes on Actions. Getting there took two
  `u64`-into-`usize` fixes (`src/shrink.zig` `passChunks`,
  `tests/meta10.zig`). Only `zig build test` runs on 32-bit; the
  validation targets do not.
- The v2.1 acceptance rule (key sequences, P4 re-expression) is only
  partly mirrored formally. Lean proves shortlex well-founded
  (`shortlex_wf`) and the measure (key shortlex, pairs outside
  class 3) well-founded (`measureLt_wf`); `accept_decreases` and
  `ratchet_decreases` show that a shortlex-smaller key sequence, or
  equal keys with a smaller count, lowers the measure, which only
  restates their hypotheses. TLA+ models P4's lateral move as
  `ShrinkRatchet` over a rank and a count `nc`: TLC checks on
  `ZigpropRunnerRatchet.cfg` that acceptances stay within the
  measure bound, and `ZigpropRunnerRatchetBad.cfg` is the expected
  violation without the decrease check. Still without a formal
  counterpart: that `tryAccept` and `tryRatchet` accept only
  candidates meeting those hypotheses; that `keyShortlexLess` is the
  `UInt64` comparison model of `Bridge.lean` (the model itself is
  proved equal to shortlex over the filtered, `toNat`-mapped keys;
  the correspondence is argued and drift-monitored); the rank
  annotation of integer pairs; and P4's rewrite itself (which pairs it
  counts and how it rewrites them).
- `regressions.zon` is imported at comptime as a typed
  `RegressionFile` (v0.3 D31; import tests in meta11/meta12) and
  passed via `Config.regressions`. It is not parsed at runtime, and
  entries are not appended automatically: both were decided out
  (D31, D32).
- v0.3: termination of the new shrink passes (P5, P6, P1b) and of
  cut-form generation is **argued only** (design v0.3 §3.4, §1.3).
  The generator now indexes recursive container types at comptime and
  tracks their presence on the path at runtime. A repeated container
  spends a depth level or enters its cut form. A cut component that
  cannot reach the cut root starts a fresh path and cuts on re-entry.
  The tests pin the replay semantics and check compilation on the
  listed type graphs.
- v0.3: the structural fingerprint does not detect a change inside a
  custom generator, or a change of meaning that keeps the same shape.
  T8 (j) pins this as a known miss.
- v0.3: the TLA+ and Lean artifacts were not re-checked. The new
  passes' acceptances are instances of `ShrinkAccept`, failure kinds
  read as a constant `Failing_k`, and a stale entry is observationally
  a `RegressionPass` (design v0.3 §11; one line in the TLA+ header).
  P4's lateral move is modelled abstractly as `ShrinkRatchet`, which
  keeps the rank and lowers a number `nc` of pairs outside class 3:
  `formal/tla/ZigpropRunnerRatchet.cfg` checks that acceptances are
  bounded by the measure (rank, `nc`) independently of the budget,
  whose 16 units leave room for more acceptances than that bound,
  and `formal/tla/ZigpropRunnerRatchetBad.cfg` shows the violation
  without the decrease check (`formal/tla/README.md`). The model does
  not check that `tryRatchet` counts or rewrites pairs that way. The
  Lean core (normalization, zigzag, shortlex) is unchanged by v0.3.
- v0.3: T7's gate, and on the current distribution both the T6 P6-off
  and the T7 P5-off ablations, do not separate their pass from the
  alternatives on the registered seeds (row 27).
- v0.4: no user scenario exists. The validation targets cannot show
  the shape a real user's system under test takes, whether a comptime
  command interface would be needed (out of scope by D53), or what a
  real failure report needs to show.
- v0.4: a failure shows the drawn values per step, not the state of
  the model or of the system under test at the failure (D57, out of
  scope). Replaying the printed entry is the way to inspect that
  state.
- v0.4: a change of meaning that keeps the draw shape is not detected
  (D52). T12 (e) pins this as a known miss: a reordered `Op` enum
  makes a stored entry pass.
- v0.4: the reproduction check is a single replay (D48). It misses a
  violation that happens to give the same result at the check, as in
  T13 control (i).
