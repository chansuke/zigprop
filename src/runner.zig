//! `check` / `checkCustom` / `checkWith`, their `*OrError` wrappers,
//! `Config` and `Report` (design §5 and §7; v0.3 §5).
//!
//! Each attempt is classified as pass / fail / discard / infrastructure
//! error (MF5). Only a confirmed fail is snapshotted into result-owned
//! storage (MF9); infrastructure errors propagate out of `check`
//! immediately. A property error is a failure, never an infrastructure
//! error (v0.3 §5.3). A confirmed failure — from random search or from
//! a regression entry — goes through the shrinker before the report is
//! built; both displays are then regenerated from the final choice
//! sequences without calling the property (v0.3 §5.5).
//!
//! The core never prints (v0.3 D26); only the `*OrError` wrappers use
//! `std.debug.print`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const gen = @import("gen.zig");
const shrink_mod = @import("shrink.zig");
const nested_cache = @import("nested_cache.zig");
const OriginalDisplayCache = nested_cache.OriginalDisplayCache;
const OriginalTraceCache = nested_cache.OriginalTraceCache;
const fingerprint = @import("fingerprint.zig");
pub const Fingerprint = fingerprint.Fingerprint;
pub const FingerprintMismatch = fingerprint.Mismatch;
const Choice = source.Choice;
const GenContext = source.GenContext;
const Limits = source.Limits;
const Source = source.Source;
const DrawEntry = source.DrawEntry;

pub const Case = shrink_mod.Case;
pub const Failure = shrink_mod.Failure;
pub const Generator = shrink_mod.Generator;
pub const GeneratorWith = shrink_mod.GeneratorWith;
pub const PropertyWith = shrink_mod.PropertyWith;
pub const ShrinkOutcome = shrink_mod.ShrinkOutcome;

/// One stored regression entry (design §7). `choices` holds the
/// normalized consumed *values* only; bounds are re-derived by the
/// generator during replay.
pub const Regression = struct {
    id: []const u8,
    gen_version: u32,
    /// Added in v0.3 (design §4.4). null for entries written before
    /// v0.3 and for hand-written entries: such an entry is replayed
    /// and, when it passes, counted as `unverified`.
    fingerprint: ?Fingerprint = null,
    choices: []const u64,
};

/// The type of `tests/regressions.zon` (design v0.3 §4.4, D31): the
/// version-1 file schema, imported at comptime with
/// `const file: zigprop.RegressionFile = @import("regressions.zon");`.
pub const RegressionFile = struct {
    version: u32,
    entries: []const Regression,
};

pub const Config = struct {
    seed: u64 = 0,
    /// Valid cases to find before reporting `passed`.
    max_cases: usize = 100,
    /// Discards tolerated; exceeding this ends the search as gave_up.
    max_discards: usize = 1000,
    /// Shrink evaluation budget.
    shrink_budget: usize = 2000,
    limits: Limits = .{},
    regressions: []const Regression = &.{},
    /// Only regression entries with this id are replayed.
    regression_id: ?[]const u8 = null,
    /// Read by the `*OrError` wrappers only (design v0.3 §4.6, Q2):
    /// when true, any stale entry makes them return
    /// `error.StaleRegression` (a property failure takes precedence).
    /// Stale entries are always recorded in the Report and printed by
    /// the wrappers.
    fail_on_stale: bool = false,
};

/// Why a regression entry was not counted as passed (design v0.3
/// §4.5).
pub const StaleReason = enum {
    /// Recorded by another generator version: not replayed.
    gen_version_mismatch,
    /// The stored fingerprint differs from the current one: not
    /// replayed. `StaleEntry.mismatch` says which fields differ.
    fingerprint_mismatch,
    /// The replay was discarded (including exhaustion).
    discarded,
    /// The replay passed without consuming the whole entry.
    unconsumed_suffix,
};

pub const StaleEntry = struct {
    /// Index into `Config.regressions`.
    index: usize,
    reason: StaleReason,
    /// For `fingerprint_mismatch`: the differing fields.
    mismatch: FingerprintMismatch = .{},
};

pub const RegressionSummary = struct {
    passed: usize = 0,
    /// Entries without a fingerprint that passed (also in `passed`).
    unverified: usize = 0,
    /// Owned by the report's allocator.
    stale: []StaleEntry = &.{},
};

/// Where a failure came from (design v0.3 §5.2, D29).
pub const Origin = union(enum) {
    random: struct { seed: u64, attempt_index: usize },
    regression: struct { index: usize, stale: ?StaleReason },
};

/// The report of one run. The variant set (`passed`, `failed`,
/// `gave_up`) is frozen in v0.3 (§7.5): adding a variant would break
/// exhaustive switches. Every variant owns memory: always `deinit`.
pub const Report = union(enum) {
    passed: Passed,
    failed: Failed,
    gave_up: GaveUp,

    pub const Passed = struct {
        allocator: Allocator,
        cases: usize,
        discards: usize,
        regressions: RegressionSummary,
    };

    pub const GaveUp = struct {
        allocator: Allocator,
        cases: usize,
        discards: usize,
        regressions: RegressionSummary,
    };

    /// Owns its slices until the enclosing Report is deinitialized.
    pub const Failed = struct {
        allocator: Allocator,
        origin: Origin,
        failure: Failure,
        /// The confirmed failing choice sequence (result-owned).
        choices: []Choice,
        shrunk_choices: []Choice,
        /// The fingerprint of this run (type, relevant limits,
        /// generator kind), printed with the regression entry.
        fingerprint: Fingerprint,
        /// Displays regenerated from `choices` / `shrunk_choices`
        /// without calling the property (result-owned).
        original_value: []u8,
        shrunk_value: []u8,
        /// Shared allocation for the choices and displays, when packed.
        /// Any capacity past the displays is zero-filled.
        payload_storage: ?[]align(@alignOf(Choice)) u8 = null,
        shrink_evaluations: usize,
        shrink_outcome: ShrinkOutcome,
        regressions: RegressionSummary,
        /// The values the property drew itself, in draw order, rebuilt
        /// from the choices without calling the property (design v0.4
        /// D46, D47; result-owned). Empty when the property drew
        /// nothing.
        original_draws: []Drawn = &.{},
        shrunk_draws: []Drawn = &.{},
        /// Non-null only when the property drew values on the shrunk
        /// sequence: whether one more replay of that sequence, under
        /// the regression phase's conditions, failed the same way and
        /// consumed it all (D48).
        reproduced: ?bool = null,

        /// One drawn value: the step of `Case.steps` it was drawn in
        /// (null outside any step) and its display.
        pub const Drawn = struct { step: ?usize, text: []u8 };

        /// One line to paste into `tests/regressions.zon`'s `.entries`:
        /// `.{ .id = "…", .gen_version = …, .fingerprint = .{ … },
        /// .choices = .{ … } },` with the shrunk choice values. The
        /// tuple is printed the way `zig fmt` writes it (`.{}`, `.{7}`,
        /// `.{ 3, 268435456 }`), so a pasted entry keeps the file
        /// fmt-clean. Owned by the caller.
        pub fn regressionEntry(self: *const Failed, allocator: Allocator, id: []const u8) ![]u8 {
            var out: std.Io.Writer.Allocating = .init(allocator);
            errdefer out.deinit();
            const w = &out.writer;
            const fp = self.fingerprint;
            try w.print(".{{ .id = \"{f}\", .gen_version = {d}, .fingerprint = .{{ .type_hash = 0x{x:0>16}, .max_len = {d}, .max_depth = {d}, .custom_generator = {}{s} }}, .choices = .{{", .{
                std.zig.fmtString(id),                                     gen.generator_version, fp.type_hash, fp.max_len, fp.max_depth, fp.custom_generator,
                if (fp.property_draws) ", .property_draws = true" else "",
            });
            const multi = self.shrunk_choices.len > 1;
            for (self.shrunk_choices, 0..) |c, i| {
                try w.print("{s}{d}", .{ if (i == 0) (if (multi) " " else "") else ", ", c.value });
            }
            try w.writeAll(if (multi) " } }," else "} },");
            return out.toOwnedSlice();
        }
    };

    pub fn deinit(self: *Report) void {
        switch (self.*) {
            .passed => |*p| p.allocator.free(p.regressions.stale),
            .gave_up => |*g| g.allocator.free(g.regressions.stale),
            .failed => |*f| {
                if (f.payload_storage) |storage| {
                    f.allocator.free(storage);
                } else {
                    f.allocator.free(f.choices);
                    f.allocator.free(f.shrunk_choices);
                    f.allocator.free(f.original_value);
                    f.allocator.free(f.shrunk_value);
                }
                f.allocator.free(f.regressions.stale);
                freeDraws(f.allocator, f.original_draws);
                freeDraws(f.allocator, f.shrunk_draws);
            },
        }
        self.* = undefined;
    }
};

// ---------------------------------------------------------------------
// Entry points. The simple forms are adapters onto checkWith, so the
// core has a single execution path (design v0.3 §5.2).
// ---------------------------------------------------------------------

/// Accepts either a function or a function pointer. Statically known
/// integer properties can be inlined into search and shrinking.
pub inline fn check(
    allocator: Allocator,
    comptime T: type,
    property: anytype,
    config: Config,
) !Report {
    const B = shrink_mod.BoolProperty(T);
    const callback: *const fn (T) bool = property;
    if (comptime @typeInfo(@TypeOf(property)) == .@"fn" and gen.isReplayInteger(T)) {
        if (config.regression_id == null and config.limits.max_draws >= 2) {
            try validateConfig(config);
            const summary: RegressionSummaryDraft = .{ .passed = 0, .unverified = 0, .stale = &.{} };
            const prefix = @min(config.max_cases, 4);
            // A validated check always has a first attempt. Its known
            // index keeps the seed and report path small on early failure.
            const first_seed = source.deriveSeed(config.seed, 0);
            const first = @call(.always_inline, gen.sampleRecordedInteger, .{ T, first_seed });
            if (!property(gen.rankToValue(T, first.rank))) {
                return @call(.always_inline, makeIntegerFailure, .{
                    allocator, T, property, config, @as(usize, 0), first, fingerprint.of(T, config.limits, false), summary,
                });
            }
            var attempt: usize = 1;
            while (attempt < prefix) : (attempt += 1) {
                const seed = source.deriveSeed(config.seed, @intCast(attempt));
                const replay = @call(.always_inline, gen.sampleRecordedInteger, .{ T, seed });
                if (!property(gen.rankToValue(T, replay.rank))) {
                    return @call(.always_inline, makeIntegerFailure, .{
                        allocator, T, property, config, attempt, replay, fingerprint.of(T, config.limits, false), summary,
                    });
                }
            }
            const found = matchSeededIntegerSuffix(T, property, config.seed, config.max_cases, prefix) orelse {
                return .{ .passed = .{
                    .allocator = allocator,
                    .cases = config.max_cases,
                    .discards = 0,
                    .regressions = try summary.finish(allocator),
                } };
            };
            return @call(.never_inline, makeIntegerFailure, .{
                allocator, T, property, config, found.index, gen.sampleRecordedInteger(T, found.seed), fingerprint.of(T, config.limits, false), summary,
            });
        }
    }
    if (comptime @typeInfo(@TypeOf(property)) == .@"fn" and shrink_mod.nestedIntegerScratchSize(T, 0, 1) == 1) {
        return run(allocator, T, B.Ctx, property, null, B.property, config);
    }
    return checkWith(allocator, T, B.Ctx, callback, null, B.property, config);
}

pub fn checkCustom(
    allocator: Allocator,
    comptime T: type,
    generator: Generator(T),
    property: *const fn (T) bool,
    config: Config,
) !Report {
    const C = shrink_mod.CustomProperty(T);
    return checkWith(allocator, T, C.Ctx, .{ .property = property, .generator = generator }, C.generator, C.property, config);
}

/// The general entry point (design v0.3 §5.2, D27): a context handed
/// to the property (and to an optional custom generator), a per-case
/// allocator, and properties that may return errors.
pub fn checkWith(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    config: Config,
) !Report {
    return run(allocator, T, Ctx, ctx, generator, property, config);
}

/// Thin wrapper for test blocks (design §5): prints the failure and a
/// pasteable regression entry and returns `error.PropertyFailed`, or
/// `error.GaveUp` when the discard budget ran out — an unverified case
/// never turns a test green.
pub fn checkOrError(
    allocator: Allocator,
    comptime T: type,
    property: *const fn (T) bool,
    config: Config,
) !void {
    var report = try check(allocator, T, property, config);
    return finish(&report, config);
}

pub fn checkCustomOrError(
    allocator: Allocator,
    comptime T: type,
    generator: Generator(T),
    property: *const fn (T) bool,
    config: Config,
) !void {
    var report = try checkCustom(allocator, T, generator, property, config);
    return finish(&report, config);
}

pub fn checkWithOrError(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    config: Config,
) !void {
    var report = try checkWith(allocator, T, Ctx, ctx, generator, property, config);
    return finish(&report, config);
}

/// The only printing in zigprop (design v0.3 D26, §4.6, §5.2 format).
/// Stale entries are always printed. Precedence of the returned error:
/// a property failure, then giving up, then (only with
/// `fail_on_stale`) stale entries.
fn finish(report: *Report, config: Config) error{ PropertyFailed, GaveUp, StaleRegression }!void {
    defer report.deinit();
    const summary = switch (report.*) {
        .passed => |p| p.regressions,
        .gave_up => |g| g.regressions,
        .failed => |f| f.regressions,
    };
    printStale(summary, config);
    switch (report.*) {
        .passed => {},
        .gave_up => return error.GaveUp,
        .failed => |*f| {
            printFailure(f, config);
            return error.PropertyFailed;
        },
    }
    if (config.fail_on_stale and summary.stale.len > 0) return error.StaleRegression;
}

fn printStale(summary: RegressionSummary, config: Config) void {
    const print = std.debug.print;
    for (summary.stale) |s| {
        const entry = config.regressions[s.index];
        print("zigprop: stale regression #{d} \"{f}\": {s}", .{ s.index, std.zig.fmtString(entry.id), @tagName(s.reason) });
        switch (s.reason) {
            .gen_version_mismatch => print(" (entry {d}, current {d}); not replayed", .{ entry.gen_version, gen.generator_version }),
            .fingerprint_mismatch => {
                print(" (differs:", .{});
                inline for (@typeInfo(FingerprintMismatch).@"struct".field_names) |name| {
                    if (@field(s.mismatch, name)) print(" {s}", .{name});
                }
                print("); not replayed", .{});
            },
            .discarded => print("; the replay was discarded", .{}),
            .unconsumed_suffix => print("; the replay passed without consuming the whole entry", .{}),
        }
        print(". Re-run and paste the newly printed entry.\n", .{});
    }
}

fn printFailure(f: *const Report.Failed, config: Config) void {
    const print = std.debug.print;
    switch (f.origin) {
        .random => |r| print("zigprop: property failed (seed {d}, attempt {d})\n", .{ r.seed, r.attempt_index }),
        .regression => |r| {
            print("zigprop: property failed (regression #{d} \"{f}\")\n", .{ r.index, std.zig.fmtString(config.regressions[r.index].id) });
            if (r.stale) |reason| print("  note: the entry is also stale ({s})\n", .{@tagName(reason)});
        },
    }
    switch (f.failure) {
        .returned_false => print("  failure: returned false\n", .{}),
        .returned_error => |err| print("  failure: returned error.{s}\n", .{@errorName(err)}),
    }
    const LogValue = std.fmt.Alt([]const u8, writeLogValue);
    print("  original: {f}\n", .{LogValue{ .data = f.original_value }});
    print("  shrunk:   {f} ({s}, {d} evaluations)\n", .{ LogValue{ .data = f.shrunk_value }, @tagName(f.shrink_outcome), f.shrink_evaluations });
    var drawn: std.Io.Writer.Allocating = .init(f.allocator);
    defer drawn.deinit();
    if (writeDrawn(&drawn.writer, f.shrunk_draws)) |_| {
        print("{s}", .{drawn.written()});
    } else |err| {
        print("  drawn: (unavailable: error.{s})\n", .{@errorName(err)});
    }
    const id = config.regression_id orelse "<set Config.regression_id>";
    print("  regression entry (paste into regressions.zon .entries):\n", .{});
    if (f.regressionEntry(f.allocator, id)) |entry| {
        defer f.allocator.free(entry);
        print("    {s}\n", .{entry});
    } else |err| {
        print("    (unavailable: error.{s})\n", .{@errorName(err)});
    }
}

fn writeLogValue(value: []const u8, out: *std.Io.Writer) std.Io.Writer.Error!void {
    var start: usize = 0;
    for (value, 0..) |byte, i| {
        if (!std.ascii.isControl(byte)) continue;
        try out.writeAll(value[start..i]);
        try out.print("\\x{x:0>2}", .{byte});
        start = i + 1;
    }
    try out.writeAll(value[start..]);
}

/// The `drawn:` section (design v0.4 D47): consecutive draws of one
/// step on one line, the last step marked as where the property failed.
/// Nothing when the property drew nothing.
pub fn writeDrawn(out: *std.Io.Writer, draws: []const Report.Failed.Drawn) !void {
    if (draws.len == 0) return;
    var last_stepped: ?usize = null;
    for (draws, 0..) |d, i| {
        if (d.step != null) last_stepped = i;
    }
    try out.print("  drawn:\n", .{});
    var i: usize = 0;
    while (i < draws.len) {
        const step = draws[i].step;
        if (step) |s| try out.print("    step {d}: ", .{s}) else try out.print("    ", .{});
        var j = i;
        while (j < draws.len and std.meta.eql(draws[j].step, step)) : (j += 1) {
            if (j != i) try out.writeAll(", ");
            try writeLogValue(draws[j].text, out);
        }
        const failed_here = if (last_stepped) |l| i <= l and l < j else false;
        try out.print("{s}\n", .{if (failed_here) "   <- failed here" else ""});
        i = j;
    }
}

fn freeDraws(allocator: Allocator, draws: []Report.Failed.Drawn) void {
    for (draws) |d| allocator.free(d.text);
    allocator.free(draws);
}

// ---------------------------------------------------------------------
// The core
// ---------------------------------------------------------------------

/// Rebuilds the display of a draw log from the choices it indexes
/// (design v0.4 D46): `Case.generate` values are regenerated from their
/// own positions, indices and tags are written out, and step markers
/// only delimit steps. Result-owned; nothing points into an arena.
fn renderDraws(allocator: Allocator, limits: Limits, choices: []const Choice, log: []const DrawEntry) ![]Report.Failed.Drawn {
    var out: std.ArrayList(Report.Failed.Drawn) = .empty;
    errdefer {
        for (out.items) |d| allocator.free(d.text);
        out.deinit(allocator);
    }
    for (log) |e| {
        const text = switch (e.shown) {
            .step_marker => continue,
            .regenerate => |regen| try regen(allocator, limits, choices[e.start..e.end]),
            .index => |k| try std.fmt.allocPrint(allocator, "{d}", .{k}),
            .tag => |name| try std.fmt.allocPrint(allocator, ".{s}", .{name}),
        };
        out.append(allocator, .{ .step = e.step, .text = text }) catch |err| {
            allocator.free(text);
            return err;
        };
    }
    return out.toOwnedSlice(allocator);
}

/// The reproduction check (design v0.4 D48): replays `choices` once
/// under the regression phase's conditions (bound-0 values, exhaustion
/// is a discard) and reports whether it failed with `failure` and
/// consumed the whole sequence. Not counted in the shrink budget.
fn reproduces(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    limits: Limits,
    failure: Failure,
    choices: []const Choice,
) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    var src = Source.initReplay(aa, choices, limits.max_draws);
    const result = try shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, &src, aa, limits, true);
    return switch (result) {
        .fail => |f| f.eql(failure) and src.pos == choices.len,
        .pass, .discard => false,
    };
}

const failure_staging_size = 1024;

fn makeFailed(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: anytype,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    config: Config,
    origin: Origin,
    fp: Fingerprint,
    failure: Failure,
    original: *Source,
    summary: RegressionSummaryDraft,
    payload_buffer: []align(@alignOf(Choice)) u8,
    take_heap_choices: bool,
    reuse_display: bool,
) !Report {
    const original_choices = original.recorded.items;
    const original_log = original.recorded_draws.items;
    var payload_stage: source.TraceStorage = .{ .fixed = .init(payload_buffer), .backing = allocator };
    const temporary = payload_stage.allocator();
    // For a large trace, transfer the metadata to the shrinker.
    // A heap-backed choice buffer can stay with the runner for the report;
    // otherwise copy the original choices before transferring the trace.
    const transfer_trace = original_log.len == 0 and original_choices.len > failure_staging_size / @sizeOf(Choice);
    const reuse_choices = take_heap_choices and transfer_trace;
    const owns_original = transfer_trace and !reuse_choices;
    const report_choices = if (owns_original) try allocator.dupe(Choice, original_choices) else original_choices;
    errdefer if (owns_original) allocator.free(report_choices);
    // Shrinking can reuse the original key storage. Stage the display
    // while those keys are still available and fixed storage can fit it.
    const staged_original = if (comptime shrink_mod.nestedIntegerScratchSize(T, 0, 1) > 0)
        if (transfer_trace and generator == null)
            if (T == []const []const u32 and reuse_display)
                renderCachedOriginal(&payload_stage.fixed, T, config.limits, origin, original_choices, original.recorded_keys.items)
            else
                shrink_mod.renderOriginalNested(&payload_stage.fixed, T, config.limits, original_choices, original.recorded_keys.items)
        else
            null
    else
        null;
    errdefer if (staged_original) |value| temporary.free(value);
    const sr = try shrink_mod.shrinkWithContext(
        allocator,
        T,
        Ctx,
        ctx,
        generator,
        property,
        failure,
        config.limits,
        config.shrink_budget,
        original_choices,
        original.recorded_keys.items,
        original.recorded_skip.items,
        original.recorded_spans.items,
        original_log,
        .{
            .builtin_trace = generator == null,
            .final_trace_allocator = temporary,
            .initial_source = if (transfer_trace) original else null,
            .deferred_nested_spans = original.omit_element_spans,
            .borrow_initial_choices = reuse_choices,
        },
    );
    errdefer temporary.free(sr.choices);
    defer temporary.free(sr.draws);

    // Reproduce only when the property drew values on the shrunk sequence.
    const reproduced = if (sr.draws.len == 0) null else try reproduces(allocator, T, Ctx, ctx, generator, property, config.limits, failure, sr.choices);
    const original_draws = try renderDraws(allocator, config.limits, report_choices, original_log);
    errdefer freeDraws(allocator, original_draws);
    const shrunk_draws = try renderDraws(allocator, config.limits, sr.choices, sr.draws);
    errdefer freeDraws(allocator, shrunk_draws);
    const original_value = staged_original orelse try shrink_mod.renderReplay(temporary, T, Ctx, ctx, generator, config.limits, report_choices);
    errdefer if (staged_original == null) temporary.free(original_value);
    const shrunk_value = try shrink_mod.renderReplay(temporary, T, Ctx, ctx, generator, config.limits, sr.choices);
    errdefer temporary.free(shrunk_value);
    const regressions = try summary.finish(allocator);
    errdefer allocator.free(regressions.stale);
    const report_fp = if (original_log.len == 0) fp else fingerprint.ofPropertyDraws(T, config.limits, generator != null);
    var report: Report.Failed = .{
        .allocator = allocator,
        .origin = origin,
        .failure = failure,
        .choices = report_choices,
        .shrunk_choices = sr.choices,
        .fingerprint = report_fp,
        .original_value = original_value,
        .shrunk_value = shrunk_value,
        .shrink_evaluations = sr.evaluations,
        .shrink_outcome = sr.outcome,
        .regressions = regressions,
        .original_draws = original_draws,
        .shrunk_draws = shrunk_draws,
        .reproduced = reproduced,
    };
    if (reuse_choices) {
        // Take ownership only after all fallible work using the original
        // choices has finished. The source frees them on the fallback path.
        const allocated = std.mem.sliceAsBytes(original.recorded.allocatedSlice());
        const choice_bytes = (report.choices.len +| report.shrunk_choices.len) *| @sizeOf(Choice);
        const bytes = choice_bytes +| report.original_value.len +| report.shrunk_value.len;
        const storage = allocator.remap(allocated, bytes) orelse
            if (bytes <= allocated.len) allocated else null;
        if (storage) |kept| {
            original.recorded = .empty;
            packFailurePayload(&report, &payload_stage, kept, choice_bytes, true);
            return .{ .failed = report };
        }
    }
    try ownFailurePayload(&report, &payload_stage, owns_original);
    return .{ .failed = report };
}

noinline fn renderCachedOriginal(
    fixed: *std.heap.FixedBufferAllocator,
    comptime T: type,
    limits: Limits,
    origin: Origin,
    choices: []const Choice,
    ranks: []const u64,
) ?[]u8 {
    const random = switch (origin) {
        .random => |random| random,
        .regression => return shrink_mod.renderOriginalNested(fixed, T, limits, choices, ranks),
    };
    const key: nested_cache.Key = .{
        .seed = random.seed,
        .attempt = random.attempt_index,
        .limits = limits,
    };
    const entry = OriginalDisplayCache.slot(key);
    if (OriginalDisplayCache.load(entry, key, fixed)) |text| return text;
    const text = shrink_mod.renderOriginalNested(fixed, T, limits, choices, ranks) orelse return null;
    OriginalDisplayCache.save(entry, key, text);
    return text;
}

inline fn evaluateCachedNested(
    comptime T: type,
    comptime Ctx: type,
    ctx: anytype,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    src: *Source,
    allocator: Allocator,
    limits: Limits,
    seed: u64,
    attempt: usize,
) @TypeOf(shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, src, allocator, limits, true)) {
    const key: nested_cache.Key = .{ .limits = limits, .seed = seed, .attempt = attempt };
    const entry = OriginalTraceCache.slot(key);
    if (OriginalTraceCache.contains(entry, key)) {
        if (try replayCachedNested(ctx, src, allocator, limits, entry, key)) |passed| {
            return if (passed) .pass else .{ .fail = .returned_false };
        }
    }
    const result = try shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, src, allocator, limits, true);
    if (result == .fail) OriginalTraceCache.save(entry, key, src.recorded.items);
    return result;
}

noinline fn replayCachedNested(
    ctx: anytype,
    src: *Source,
    allocator: Allocator,
    limits: Limits,
    entry: *OriginalTraceCache.Entry,
    key: nested_cache.Key,
) !?bool {
    var snapshot: OriginalTraceCache.Snapshot = undefined;
    if (!OriginalTraceCache.load(entry, key, &snapshot)) return null;
    // The caller has reset the source to this exact seed and attempt.
    // This built-in property draws nothing, so only the recorded draws
    // are needed. The next attempt resets the generator again.
    const row_count = snapshot.rows;
    const item_count = snapshot.items;
    src.reserveIntegerRows(row_count + 1, item_count);
    const trace = (try src.randomBatch(1 + row_count + 2 * item_count)).?;
    const rows = try allocator.alloc([]const u32, row_count);
    const values = try allocator.alloc(u32, item_count);
    const bound = @as(u64, limits.max_len) + 1;
    trace.choices[0] = .{ .bound = bound, .value = row_count };
    trace.keys[0] = row_count;
    trace.skips[0] = false;
    var at: usize = 1;
    var offset: usize = 0;
    for (rows, snapshot.lengths[0..row_count]) |*row, len| {
        trace.choices[at] = .{ .bound = bound, .value = len };
        trace.keys[at] = len;
        trace.skips[at] = false;
        at += 1;
        const row_values = values[offset..][0..len];
        row.* = row_values;
        for (row_values, snapshot.classes[offset..][0..len], snapshot.samples[offset..][0..len]) |*value, class, sample| {
            const hi_boundary = class == 1 and sample >= 2;
            const rank = sample +% (if (hi_boundary) @as(u32, std.math.maxInt(u32) - 3) else 0);
            const bounds = [_]u64{ 256, 4, 1 << 32, 1 << 32 };
            if (comptime gen.ScalarBatch.supported and @sizeOf(Choice) == 16 and
                @offsetOf(Choice, "bound") == 0 and @offsetOf(Choice, "value") == 8)
            {
                const words: *align(@alignOf(Choice)) @Vector(4, u64) = @ptrCast(trace.choices[at..][0..2]);
                words.* = .{ 4, class, bounds[class], sample };
            } else {
                trace.choices[at..][0..2].* = .{
                    .{ .bound = 4, .value = class },
                    .{ .bound = bounds[class], .value = sample },
                };
            }
            trace.keys[at..][0..2].* = .{ rank, sample };
            trace.skips[at..][0..2].* = .{ false, true };
            value.* = rank;
            at += 2;
        }
        offset += len;
    }
    return ctx(rows);
}

fn makeIntegerFailure(
    allocator: Allocator,
    comptime T: type,
    property: anytype,
    config: Config,
    attempt: usize,
    original: gen.IntegerReplay,
    fp: Fingerprint,
    summary: RegressionSummaryDraft,
) !Report {
    const call_modifier = if (comptime @typeInfo(@TypeOf(property)) == .@"fn") .always_inline else .auto;
    const shrunk = @call(call_modifier, shrink_mod.shrinkInteger, .{
        T, property, original, config.shrink_budget, shrink_mod.ShrinkPassMask{},
    });
    // Both maxInt(u64) and minInt(i64) fit in 20 bytes in decimal.
    var text_buffer: [40]u8 = undefined;
    const shrunk_text = shrink_mod.formatIntegerDecimal(&text_buffer, gen.rankToValue(T, shrunk.best.rank));
    const original_text = shrink_mod.formatIntegerDecimal(text_buffer[0 .. text_buffer.len - shrunk_text.len], gen.rankToValue(T, original.rank));
    const text = text_buffer[text_buffer.len - original_text.len - shrunk_text.len ..];

    const regressions = try summary.finish(allocator);
    errdefer allocator.free(regressions.stale);
    const choice_bytes = 4 * @sizeOf(Choice);
    const storage = try allocator.alignedAlloc(u8, .of(Choice), choice_bytes + original_text.len + shrunk_text.len);
    const choices = std.mem.bytesAsSlice(Choice, storage[0..choice_bytes]);
    choices[0..2].* = original.choices;
    choices[2..4].* = shrunk.best.choices;
    const original_value = storage[choice_bytes..][0..original_text.len];
    const shrunk_value = storage[choice_bytes + original_text.len ..];
    @memcpy(storage[choice_bytes..], text);
    return .{ .failed = .{
        .allocator = allocator,
        .origin = .{ .random = .{ .seed = config.seed, .attempt_index = attempt } },
        .failure = .returned_false,
        .choices = choices[0..2],
        .shrunk_choices = choices[2..4],
        .fingerprint = fp,
        .original_value = original_value,
        .shrunk_value = shrunk_value,
        .payload_storage = storage,
        .shrink_evaluations = shrunk.evaluations,
        .shrink_outcome = shrunk.outcome,
        .regressions = regressions,
    } };
}

test "integer report formatting covers the signed and unsigned limits" {
    var buffer: [20]u8 = undefined;
    try std.testing.expectEqualStrings("-9223372036854775808", shrink_mod.formatIntegerDecimal(&buffer, @as(i64, std.math.minInt(i64))));
    try std.testing.expectEqualStrings("18446744073709551615", shrink_mod.formatIntegerDecimal(&buffer, @as(u64, std.math.maxInt(u64))));
    try std.testing.expectEqualStrings("0", shrink_mod.formatIntegerDecimal(&buffer, @as(u1, 0)));
    try std.testing.expectEqualStrings("-1", shrink_mod.formatIntegerDecimal(&buffer, @as(i1, -1)));
}

fn ownFailurePayload(report: *Report.Failed, stage: *source.TraceStorage, owns_original_choices: bool) !void {
    const allocator = report.allocator;
    const choice_bytes = (report.choices.len +| report.shrunk_choices.len) *| @sizeOf(Choice);
    const bytes = choice_bytes +| report.original_value.len +| report.shrunk_value.len;
    // An owned original trace can become the prefix of the payload.
    // A successful remap preserves it without another copy.
    const payload = if (owns_original_choices)
        allocator.remap(std.mem.sliceAsBytes(report.choices), bytes)
    else if (bytes <= stage.fixed.buffer.len)
        try allocator.alignedAlloc(u8, .of(Choice), bytes)
    else
        null;
    if (payload) |storage| {
        packFailurePayload(report, stage, storage, choice_bytes, owns_original_choices);
        return;
    }

    // Retain the allocations that already came from the caller. Move
    // only slices that still point into the staging buffer.
    const original = if (owns_original_choices) report.choices else try allocator.dupe(Choice, report.choices);
    errdefer if (!owns_original_choices) allocator.free(original);
    const shrunk = try ownStagedSlice(Choice, report.shrunk_choices, stage);
    errdefer if (shrunk.ptr != report.shrunk_choices.ptr) allocator.free(shrunk);
    const original_value = try ownStagedSlice(u8, report.original_value, stage);
    errdefer if (original_value.ptr != report.original_value.ptr) allocator.free(original_value);
    const shrunk_value = try ownStagedSlice(u8, report.shrunk_value, stage);
    report.choices = original;
    report.shrunk_choices = shrunk;
    report.original_value = original_value;
    report.shrunk_value = shrunk_value;
}

fn packFailurePayload(report: *Report.Failed, stage: *source.TraceStorage, storage: []align(@alignOf(Choice)) u8, choice_bytes: usize, owns_original_choices: bool) void {
    const choices = std.mem.bytesAsSlice(Choice, storage[0..choice_bytes]);
    const original = choices[0..report.choices.len];
    const shrunk = choices[original.len..];
    const original_value = storage[choice_bytes..][0..report.original_value.len];
    const shrunk_value = storage[choice_bytes + original_value.len ..][0..report.shrunk_value.len];
    if (!owns_original_choices) @memcpy(original, report.choices);
    @memcpy(shrunk, report.shrunk_choices);
    @memcpy(original_value, report.original_value);
    @memcpy(shrunk_value, report.shrunk_value);
    @memset(storage[choice_bytes + original_value.len + shrunk_value.len ..], 0);
    const temporary = stage.allocator();
    temporary.free(report.shrunk_choices);
    temporary.free(report.original_value);
    temporary.free(report.shrunk_value);
    report.choices = original;
    report.shrunk_choices = shrunk;
    report.original_value = original_value;
    report.shrunk_value = shrunk_value;
    report.payload_storage = storage;
}

fn ownStagedSlice(comptime T: type, slice: []T, stage: *source.TraceStorage) ![]T {
    return if (stage.fixed.ownsSlice(std.mem.sliceAsBytes(slice))) try stage.backing.dupe(T, slice) else slice;
}

test "a grown failure payload preserves the original choices and frees the shared allocation" {
    try testPackedFailurePayload(false);
}

test "packing into an existing allocation initializes the unused capacity" {
    try testPackedFailurePayload(true);
}

fn testPackedFailurePayload(preallocated: bool) !void {
    var backing_buffer: [128]u8 align(@alignOf(Choice)) = undefined;
    var backing = std.heap.FixedBufferAllocator.init(&backing_buffer);
    const allocator = backing.allocator();
    const expected = [_]Choice{.{ .bound = 100, .value = 70 }};
    const reserved = if (preallocated) try allocator.alignedAlloc(u8, .of(Choice), 64) else null;
    const original = if (reserved) |storage| blk: {
        @memset(storage, 0xa5);
        const choices = std.mem.bytesAsSlice(Choice, storage[0..@sizeOf(Choice)]);
        choices[0] = expected[0];
        break :blk choices;
    } else try allocator.dupe(Choice, &expected);

    var staging_buffer: [64]u8 align(@alignOf(Choice)) = undefined;
    var stage: source.TraceStorage = .{ .fixed = .init(&staging_buffer), .backing = std.testing.failing_allocator };
    const temporary = stage.allocator();
    const shrunk = [_]Choice{.{ .bound = 100, .value = 7 }};
    var report: Report = .{ .failed = .{
        .allocator = allocator,
        .origin = .{ .random = .{ .seed = 0, .attempt_index = 0 } },
        .failure = .returned_false,
        .choices = original,
        .shrunk_choices = try temporary.dupe(Choice, &shrunk),
        .fingerprint = fingerprint.of(u32, .{}, false),
        .original_value = try temporary.dupe(u8, "70"),
        .shrunk_value = try temporary.dupe(u8, "7"),
        .shrink_evaluations = 1,
        .shrink_outcome = .fixed_point,
        .regressions = .{ .passed = 0, .unverified = 0, .stale = &.{} },
    } };
    {
        if (reserved) |storage| {
            packFailurePayload(&report.failed, &stage, storage, 2 * @sizeOf(Choice), true);
        } else {
            try ownFailurePayload(&report.failed, &stage, true);
        }
        defer report.deinit();
        try std.testing.expect(report.failed.payload_storage != null);
        try std.testing.expectEqualSlices(Choice, &expected, report.failed.choices);
        try std.testing.expectEqualSlices(Choice, &shrunk, report.failed.shrunk_choices);
        try std.testing.expectEqualStrings("70", report.failed.original_value);
        try std.testing.expectEqualStrings("7", report.failed.shrunk_value);
        if (preallocated) {
            const payload = report.failed.payload_storage.?;
            const used = 2 * @sizeOf(Choice) + "70".len + "7".len;
            try std.testing.expect(payload.len > used);
            try std.testing.expect(std.mem.allEqual(u8, payload[used..], 0));
        }
    }
    try std.testing.expectEqual(@as(usize, 0), backing.end_index);
}

/// The regression phase's counts while the run is in progress; the
/// stale list is borrowed until `finish` copies it into the report.
const RegressionSummaryDraft = struct {
    passed: usize,
    unverified: usize,
    stale: []const StaleEntry,

    fn finish(self: RegressionSummaryDraft, allocator: Allocator) !RegressionSummary {
        return .{
            .passed = self.passed,
            .unverified = self.unverified,
            .stale = try allocator.dupe(StaleEntry, self.stale),
        };
    }
};

const ScalarMatch = struct { index: usize, seed: u64 };

// Keep one bounded table per thread regardless of how many integer
// types are checked. Cache the generated values without caching verdicts.
const RepeatedIntegerDraws = struct {
    const min_cases = gen.ScalarBatch.len;
    // The other bits encode signedness, integer width, and suffix length.
    const ready_bit: u16 = 1 << 15;
    const max_cases = 128;
    const slot_count = 8;
    const bytes_per_slot = 512;

    const Entry = struct {
        seed: u64 = 0,
        key: u16 = 0,
        values: [bytes_per_slot]u8 align(8) = undefined,

        fn valuesFor(self: *Entry, comptime T: type, cases: usize) []T {
            return std.mem.bytesAsSlice(T, self.values[0 .. cases * @sizeOf(T)]);
        }
    };

    threadlocal var entries: [slot_count]Entry = @splat(.{});

    fn keyFor(comptime T: type, cases: usize) ?u16 {
        if (cases < min_cases or cases > @min(max_cases, bytes_per_slot / @sizeOf(T))) return null;
        const info = @typeInfo(T).int;
        const type_key: u16 = @as(u16, info.bits) * 2 + @intFromBool(info.signedness == .signed);
        return (type_key << 7) | @as(u16, @intCast(cases - 1));
    }

    fn slot(seed: u64, key: u16) *Entry {
        return &entries[(seed ^ (seed >> 32) ^ (key >> 7)) & (slot_count - 1)];
    }

    inline fn probe(comptime T: type, seed: u64, cases: usize) ?*Entry {
        const key = keyFor(T, cases) orelse return null;
        const entry = slot(seed, key);
        if (entry.key & ~ready_bit == key and entry.seed == seed) return entry;
        entry.seed = seed;
        entry.key = key;
        return null;
    }

    fn fill(comptime T: type, entry: *Entry, seed: u64, start: usize, cases: usize) void {
        for (entry.valuesFor(T, cases), start..) |*value, index| {
            value.* = gen.sampleScalar(T, source.deriveSeed(seed, @intCast(index)));
        }
        entry.key |= ready_bit;
    }
};

noinline fn searchRepeatedIntegerDraws(
    comptime T: type,
    ctx: anytype,
    entry: *RepeatedIntegerDraws.Entry,
    seed: u64,
    start: usize,
    cases: usize,
) ?ScalarMatch {
    if (entry.key & RepeatedIntegerDraws.ready_bit == 0) RepeatedIntegerDraws.fill(T, entry, seed, start, cases);

    // A property can recursively run a check and replace this slot.
    var values: [RepeatedIntegerDraws.max_cases]T = undefined;
    @memcpy(values[0..cases], entry.valuesFor(T, cases));
    for (values[0..cases], start..) |value, index| {
        if (!ctx(value)) return .{ .index = index, .seed = source.deriveSeed(seed, @intCast(index)) };
    }
    return null;
}

inline fn matchSeededIntegerSuffix(comptime T: type, property: anytype, seed: u64, end: usize, start: usize) ?ScalarMatch {
    if (comptime gen.ScalarBatch.supported) {
        // The statically dispatched caller always checks four attempts
        // before reaching a suffix large enough to cache.
        const cases = end - start;
        if (RepeatedIntegerDraws.probe(T, seed, cases)) |entry| {
            return searchRepeatedIntegerDraws(T, property, entry, seed, start, cases);
        }
    }
    return searchScalarSuffix(T, property, seed, end, start);
}

inline fn matchScalarBatch(
    comptime T: type,
    ctx: anytype,
    batch: anytype,
    attempt: usize,
    comptime retry: bool,
) ?ScalarMatch {
    inline for (0..gen.ScalarBatch.len) |lane| {
        const value = if (retry) batch.value(lane) else gen.rankToValue(T, batch.ranks[lane]);
        if (!ctx(value)) return .{ .index = attempt + lane, .seed = batch.seeds[lane] };
    }
    return null;
}

inline fn matchScalarRange(comptime T: type, ctx: anytype, seed: u64, start: usize, end: usize) ?ScalarMatch {
    for (start..end) |attempt| {
        const derived = source.deriveSeed(seed, @intCast(attempt));
        if (!ctx(gen.sampleScalar(T, derived))) return .{ .index = attempt, .seed = derived };
    }
    return null;
}

fn matchScalarBatches(comptime T: type, ctx: anytype, seed: u64, max_cases: usize, start: usize) ?ScalarMatch {
    var attempt = start;
    while (max_cases - attempt >= gen.ScalarBatch.len) : (attempt += gen.ScalarBatch.len) {
        const batch = gen.ScalarBatch.init(T, seed, @intCast(attempt));
        const failure = if (@reduce(.Or, batch.rejected)) blk: {
            @branchHint(.unlikely);
            break :blk matchScalarBatch(T, ctx, batch, attempt, true);
        } else matchScalarBatch(T, ctx, batch, attempt, false);
        if (failure) |found| return found;
    }
    return matchScalarRange(T, ctx, seed, attempt, max_cases);
}

fn scalarMatch(comptime T: type, ctx: anytype, seed: u64, max_cases: usize) ?ScalarMatch {
    if (comptime gen.ScalarBatch.supported and gen.isReplayInteger(T)) {
        // Keep the early failure path small. If the search continues,
        // batches still call the property in order.
        const prefix = @min(max_cases, 4);
        if (matchScalarRange(T, ctx, seed, 0, prefix)) |found| return found;
        return searchScalarSuffix(T, ctx, seed, max_cases, prefix);
    }
    return matchScalarRange(T, ctx, seed, 0, max_cases);
}

fn searchScalarSuffix(comptime T: type, ctx: anytype, seed: u64, max_cases: usize, start: usize) ?ScalarMatch {
    if (comptime gen.ScalarBatch.supported and gen.isReplayInteger(T)) {
        if (max_cases - start >= gen.ScalarBatch.len) {
            // Keep the wider batch's temporary storage out of the caller's frame.
            return @call(.never_inline, matchScalarBatches, .{ T, ctx, seed, max_cases, start });
        }
    }
    return matchScalarRange(T, ctx, seed, start, max_cases);
}

fn validateConfig(config: Config) error{InvalidConfig}!void {
    // Config validation (design §3).
    if (config.limits.max_len == std.math.maxInt(usize)) return error.InvalidConfig;
    if (config.limits.max_total_elements == 0 or config.limits.max_draws == 0) {
        return error.InvalidConfig;
    }
    if (config.limits.max_depth > gen.max_depth_cap) {
        return error.InvalidConfig;
    }
    // Zero cases would report a vacuous `.passed` without testing
    // anything.
    if (config.max_cases == 0) return error.InvalidConfig;
}

fn run(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: anytype,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    config: Config,
) !Report {
    try validateConfig(config);

    // The fingerprint of this run (design v0.3 §4.2-§4.3).
    const fp = fingerprint.of(T, config.limits, generator != null);

    var regressions_passed: usize = 0;
    var unverified: usize = 0;
    var stale: std.ArrayList(StaleEntry) = .empty;
    defer stale.deinit(allocator);
    // Once the property returns, failure staging can reuse the value buffer.
    var value_buffer: [shrink_mod.nestedIntegerScratchSize(T, failure_staging_size, 5 * 1024)]u8 align(@max(@alignOf(source.Span), @alignOf(Choice))) = undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const use_value_buffer = value_buffer.len > failure_staging_size and config.limits.max_len <= source.nested_integer_scratch_max_len;
    var value_storage: source.TraceStorage = .{ .fixed = .init(value_buffer[0..if (use_value_buffer) 4 * 1024 else 0]), .backing = arena.allocator() };
    const aa = if (use_value_buffer) value_storage.allocator() else arena.allocator();
    const failure_buffer = value_buffer[0..if (use_value_buffer) value_buffer.len else failure_staging_size];
    // Recording grows the nested trace as each row is generated. Shrink
    // candidates reuse that trace and need less fixed storage.
    var trace_buffer: [shrink_mod.nestedIntegerScratchSize(T, 1024, 16 * 1024)]u8 align(@alignOf(source.Span)) = undefined;
    var trace_storage: source.TraceStorage = .{ .fixed = .init(&trace_buffer), .backing = allocator };
    var src = Source.initReplayValues(trace_storage.allocator(), &.{}, config.limits.max_draws);
    defer src.deinit();
    if (comptime value_buffer.len > failure_staging_size and Ctx == shrink_mod.BoolProperty(T).Ctx) {
        src.reserve_integer_rows = use_value_buffer and generator == null and property == &shrink_mod.BoolProperty(T).property;
    }

    // Phase A: replay matching regression entries first (design §7),
    // classified by the v0.3 §4.5 decision table. Stale is an enum
    // value here, never an error name (§4.5, §5.3).
    if (config.regression_id) |rid| {
        for (config.regressions, 0..) |entry, idx| {
            if (!std.mem.eql(u8, entry.id, rid)) continue;
            // Row 1: another generator version -> not replayed.
            if (entry.gen_version != gen.generator_version) {
                try stale.append(allocator, .{ .index = idx, .reason = .gen_version_mismatch });
                continue;
            }
            // Row 2: a stored fingerprint that differs -> not replayed.
            if (entry.fingerprint) |stored| {
                // An entry from a property that drew values is compared
                // with every limit kept, the way it was recorded (D51).
                const current = if (stored.property_draws) fingerprint.ofPropertyDraws(T, config.limits, generator != null) else fp;
                const mismatch = fingerprint.compare(stored, current);
                if (mismatch.any()) {
                    try stale.append(allocator, .{ .index = idx, .reason = .fingerprint_mismatch, .mismatch = mismatch });
                    continue;
                }
            }
            src.resetReplayValues(entry.choices);
            const result = try shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, &src, aa, config.limits, true);
            const suffix = src.pos < entry.choices.len;
            // The trace uses separate storage and survives an arena reset.
            if (use_value_buffer) value_storage.fixed.reset();
            if (!arena.reset(if (result == .fail) .free_all else .retain_capacity)) return error.OutOfMemory;
            switch (result) {
                // Rows 5-7.
                .pass => if (suffix) {
                    try stale.append(allocator, .{ .index = idx, .reason = .unconsumed_suffix });
                } else {
                    regressions_passed += 1;
                    if (entry.fingerprint == null) unverified += 1;
                },
                // Row 4.
                .discard => try stale.append(allocator, .{ .index = idx, .reason = .discarded }),
                // Row 3: a real failure is always reported; a suffix is
                // noted on the origin.
                .fail => |f| return makeFailed(allocator, T, Ctx, ctx, generator, property, config, .{ .regression = .{
                    .index = idx,
                    .stale = if (suffix) .unconsumed_suffix else null,
                } }, fp, f, &src, .{
                    .passed = regressions_passed,
                    .unverified = unverified,
                    .stale = stale.items,
                }, failure_buffer, false, false),
            }
        }
    }
    const summary: RegressionSummaryDraft = .{ .passed = regressions_passed, .unverified = unverified, .stale = stale.items };

    if (comptime Ctx == shrink_mod.BoolProperty(T).Ctx and (T == void or T == bool or gen.isReplayInteger(T))) {
        const required_draws = if (T == void) 0 else if (T == bool) 1 else 2;
        if (generator == null and property == &shrink_mod.BoolProperty(T).property and
            config.limits.max_draws >= required_draws)
        {
            // These generators cannot discard. Record only the first
            // failed sample by regenerating it from its original seed,
            // without calling the property again.
            if (scalarMatch(T, ctx, config.seed, config.max_cases)) |found| {
                if (comptime gen.isReplayInteger(T)) {
                    return makeIntegerFailure(allocator, T, ctx, config, found.index, gen.sampleRecordedInteger(T, found.seed), fp, summary);
                }
                src.resetRandom(found.seed);
                var state: source.GenState = undefined;
                var gctx = source.genContextForTest(&state, &src, aa, config.limits);
                _ = try gen.generate(T, &gctx);
                if (src.sticky_error) |err| return err;
                return makeFailed(allocator, T, Ctx, ctx, generator, property, config, .{
                    .random = .{ .seed = config.seed, .attempt_index = found.index },
                }, fp, .returned_false, &src, summary, failure_buffer, false, false);
            }
            return .{ .passed = .{
                .allocator = allocator,
                .cases = config.max_cases,
                .discards = 0,
                .regressions = try summary.finish(allocator),
            } };
        }
    }

    src.omit_element_spans = src.reserve_integer_rows;
    const reuse = T == []const []const u32 and src.omit_element_spans and nested_cache.Admission.observe(config.seed);

    // Phase B: random search. The attempt index advances on discards
    // too, so a case is never retried under the same derived seed.
    var cases: usize = 0;
    var discards: usize = 0;
    var attempt: usize = 0;
    while (true) {
        if (cases >= config.max_cases) {
            return .{ .passed = .{
                .allocator = allocator,
                .cases = cases,
                .discards = discards,
                .regressions = try summary.finish(allocator),
            } };
        }
        if (discards > config.max_discards) {
            return .{ .gave_up = .{
                .allocator = allocator,
                .cases = cases,
                .discards = discards,
                .regressions = try summary.finish(allocator),
            } };
        }
        src.resetRandom(source.deriveSeed(config.seed, @intCast(attempt)));
        // A cached replay calls the context itself, so other contexts must
        // not reach it at comptime either. `reuse` alone is a runtime check.
        const result = if (comptime T == []const []const u32 and Ctx == shrink_mod.BoolProperty(T).Ctx)
            if (reuse)
                try evaluateCachedNested(T, Ctx, ctx, generator, property, &src, aa, config.limits, config.seed, attempt)
            else
                try shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, &src, aa, config.limits, true)
        else
            try shrink_mod.evaluateVerdict(T, Ctx, ctx, generator, property, &src, aa, config.limits, true);
        if (use_value_buffer) value_storage.fixed.reset();
        if (!arena.reset(if (result == .fail) .free_all else .retain_capacity)) return error.OutOfMemory;
        switch (result) {
            .pass => cases += 1,
            .discard => discards += 1,
            .fail => |f| {
                const take_heap_choices = if (comptime shrink_mod.nestedIntegerScratchSize(T, 0, 1) > 0)
                    src.omit_element_spans and !trace_storage.fixed.ownsSlice(std.mem.sliceAsBytes(src.recorded.allocatedSlice()))
                else
                    false;
                return makeFailed(allocator, T, Ctx, ctx, generator, property, config, .{ .random = .{ .seed = config.seed, .attempt_index = attempt } }, fp, f, &src, summary, failure_buffer, take_heap_choices, reuse);
            },
        }
        attempt += 1;
    }
}

test "a seeded integer check keeps its values when a nested check reuses the slot" {
    const Probe = struct {
        const seed = 0x91;
        const cases = 40;
        var calls: usize = 0;

        fn pass(_: u32) bool {
            return true;
        }

        fn inner(_: u16) bool {
            return true;
        }

        fn observe(value: u32) bool {
            const expected = gen.sampleScalar(u32, source.deriveSeed(seed, calls));
            calls += 1;
            if (calls == 7) {
                // These types map the same seed to the same slot.
                for (0..2) |_| {
                    var report = check(std.testing.allocator, u16, inner, .{
                        .seed = seed,
                        .max_cases = cases,
                    }) catch return false;
                    defer report.deinit();
                    if (report != .passed) return false;
                }
            }
            return value == expected;
        }
    };

    for (0..3) |_| {
        var warmed = try check(std.testing.allocator, u32, Probe.pass, .{
            .seed = Probe.seed,
            .max_cases = Probe.cases,
        });
        defer warmed.deinit();
        try std.testing.expect(warmed == .passed);
    }
    Probe.calls = 0;
    var report = try check(std.testing.allocator, u32, Probe.observe, .{
        .seed = Probe.seed,
        .max_cases = Probe.cases,
    });
    defer report.deinit();
    try std.testing.expect(report == .passed);
    try std.testing.expectEqual(Probe.cases, Probe.calls);
}
