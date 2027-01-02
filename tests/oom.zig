//! Allocator failure at every point (verification pipeline plan §2-4
//! (d)). Each case runs once on `std.testing.allocator` (the baseline),
//! then again under every fault below. `std.testing.allocator` reports
//! leaks at the end of each test.
//!
//! - Failed `alloc`: once per allocation index, failing that allocation
//!   and every later one, then failing it alone. Both sweeps run twice:
//!   with `resize` and `remap` passed through, and with every one of them
//!   refused, which adds the allocations made only after a refusal. A run
//!   returns `error.OutOfMemory` or the baseline's result.
//! - Refused `resize` or `remap`: once per request index, in the same two
//!   ways. A refusal is not running out of memory, so a run must give the
//!   baseline's result.
//! - Moving `remap`: every request succeeds at a new address, so a
//!   pointer kept into the old memory is a use after free. A run must
//!   give the baseline's result.
//!
//! Results are compared by `Outcome.eql` over everything a Report shows.
//! Any other result means a failure was swallowed and turned into a
//! different outcome (a discard, `passed`, `gave_up`, a different
//! counterexample, error or display).
//! For OrError wrappers, compare the actual stderr text and returned error;
//! only the two documented diagnostics for print-time OOM may replace
//! their respective sections, and only when an allocation was refused.
//!
//! `zig build test` runs the smaller cases (`oom_options.full = false`);
//! `zig build oom-full` runs every case below.

const std = @import("std");
const zigprop = @import("zigprop");
const options = @import("oom_options");

const Tag = std.meta.Tag(zigprop.Report);
const WrapperResult = enum { not_wrapper, success, property_failed, gave_up, stale_regression };

/// What a run produced, copied out of the Report into `std.testing.allocator`.
/// For a failure: where it came from (attempt or regression index), the
/// confirmed and the shrunk choices, the failure kind, and the shrink's
/// evaluation count and outcome. A swallowed allocation failure during
/// search moves the attempt; during shrinking it rejects a candidate and
/// changes the path, even when the shrunk minimum is the same.
/// `details` holds the rest of the report as text: a payload packed or
/// moved wrongly changes it while the choices stay the same. For a run
/// that passed or gave up it holds the case and discard counts and the
/// regression summary, which a swallowed failure changes while the
/// variant stays the same.
const Outcome = struct {
    tag: Tag,
    origin: u64 = 0,
    from_regression: bool = false,
    original: []u64 = &.{},
    shrunk: []u64 = &.{},
    failure: ?zigprop.Failure = null,
    evaluations: usize = 0,
    outcome: ?zigprop.ShrinkOutcome = null,
    details: []u8 = &.{},
    wrapper_result: WrapperResult = .not_wrapper,
    /// How the report's payload was stored. Not part of `eql`: it depends
    /// on whether the allocator could grow the original choices.
    one_allocation: bool = false,

    fn values(choices: []const zigprop.Choice) ![]u64 {
        const out = try std.testing.allocator.alloc(u64, choices.len);
        for (choices, out) |c, *v| v.* = c.value;
        return out;
    }

    fn detailsOf(f: *const zigprop.Report.Failed) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        errdefer out.deinit();
        const w = &out.writer;
        try w.print("original {s}\nshrunk {s}\n", .{ f.original_value, f.shrunk_value });
        for ([_][]const zigprop.Choice{ f.choices, f.shrunk_choices }) |choices| {
            try w.writeAll("bounds");
            for (choices) |c| try w.print(" {d}", .{c.bound});
            try w.writeAll("\n");
        }
        for ([_][]const zigprop.Report.Failed.Drawn{ f.original_draws, f.shrunk_draws }) |draws| {
            try w.writeAll("draws\n");
            for (draws) |d| try w.print("{?d} {s}\n", .{ d.step, d.text });
        }
        try w.print("reproduced {any}\n{any}\n{any}\n", .{ f.reproduced, f.fingerprint, f.regressions });
        return out.toOwnedSlice();
    }

    fn ofSearch(tag: Tag, cases: usize, discards: usize, regressions: zigprop.RegressionSummary) !Outcome {
        return .{
            .tag = tag,
            .details = try std.fmt.allocPrint(std.testing.allocator, "cases {d}\ndiscards {d}\n{any}\n", .{ cases, discards, regressions }),
        };
    }

    fn of(report: zigprop.Report) !Outcome {
        return switch (report) {
            .passed => |p| ofSearch(.passed, p.cases, p.discards, p.regressions),
            .gave_up => |g| ofSearch(.gave_up, g.cases, g.discards, g.regressions),
            .failed => |f| blk: {
                const original = try values(f.choices);
                errdefer std.testing.allocator.free(original);
                const shrunk = try values(f.shrunk_choices);
                errdefer std.testing.allocator.free(shrunk);
                break :blk .{
                    .tag = .failed,
                    .origin = switch (f.origin) {
                        .random => |r| r.attempt_index,
                        .regression => |r| r.index,
                    },
                    .from_regression = f.origin == .regression,
                    .original = original,
                    .shrunk = shrunk,
                    .failure = f.failure,
                    .evaluations = f.shrink_evaluations,
                    .outcome = f.shrink_outcome,
                    .details = try detailsOf(&f),
                    .one_allocation = f.payload_storage != null,
                };
            },
        };
    }

    fn deinit(o: Outcome) void {
        std.testing.allocator.free(o.original);
        std.testing.allocator.free(o.shrunk);
        std.testing.allocator.free(o.details);
    }

    fn eql(a: Outcome, b: Outcome) bool {
        return a.tag == b.tag and a.origin == b.origin and a.from_regression == b.from_regression and
            std.mem.eql(u64, a.original, b.original) and std.mem.eql(u64, a.shrunk, b.shrunk) and
            sameFailure(a.failure, b.failure) and a.evaluations == b.evaluations and a.outcome == b.outcome and
            a.wrapper_result == b.wrapper_result and std.mem.eql(u8, a.details, b.details);
    }

    fn sameFailure(a: ?zigprop.Failure, b: ?zigprop.Failure) bool {
        if (a == null or b == null) return a == null and b == null;
        return a.?.eql(b.?);
    }
};

const Run = *const fn (std.mem.Allocator) anyerror!Outcome;

/// Which requests of one kind fail, by index. Failing from an index on
/// hides a swallowed failure, because a later one still propagates; with
/// `only`, the swallowed one shows up as a different Report.
const Fail = union(enum) {
    never,
    from: usize,
    only: usize,

    fn hits(self: Fail, index: usize) bool {
        return switch (self) {
            .never => false,
            .from => |i| index >= i,
            .only => |i| index == i,
        };
    }
};

/// Counts `alloc` calls and `resize`/`remap` calls separately and fails
/// the chosen ones. A request the child refuses by itself is counted too.
const FaultyAllocator = struct {
    child: std.mem.Allocator = std.testing.allocator,
    alloc: Fail = .never,
    resize: Fail = .never,
    /// Serve every `remap` that is not refused from new memory.
    move: bool = false,
    allocs: usize = 0,
    resizes: usize = 0,
    moved: usize = 0,
    failed_alloc: bool = false,
    refused_resize: bool = false,

    fn allocator(self: *FaultyAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = rawAlloc, .resize = rawResize, .remap = rawRemap, .free = rawFree } };
    }

    fn rawAlloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *FaultyAllocator = @ptrCast(@alignCast(ctx));
        defer self.allocs += 1;
        if (self.alloc.hits(self.allocs)) {
            self.failed_alloc = true;
            return null;
        }
        return self.child.rawAlloc(len, alignment, ret_addr);
    }

    fn refuses(self: *FaultyAllocator) bool {
        defer self.resizes += 1;
        if (!self.resize.hits(self.resizes)) return false;
        self.refused_resize = true;
        return true;
    }

    fn rawResize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *FaultyAllocator = @ptrCast(@alignCast(ctx));
        if (self.refuses()) return false;
        return self.child.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn rawRemap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *FaultyAllocator = @ptrCast(@alignCast(ctx));
        if (self.refuses()) return null;
        if (!self.move) return self.child.rawRemap(memory, alignment, new_len, ret_addr);
        const new = self.child.rawAlloc(new_len, alignment, ret_addr) orelse return null;
        const kept = @min(memory.len, new_len);
        @memcpy(new[0..kept], memory[0..kept]);
        self.child.rawFree(memory, alignment, ret_addr);
        self.moved += 1;
        return new;
    }

    fn rawFree(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *FaultyAllocator = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ret_addr);
    }
};

/// Runs `run` under `faults` and compares it with the baseline.
/// `error.OutOfMemory` is accepted only after a failed `alloc`.
fn expectBaseline(name: []const u8, run: Run, baseline: Outcome, faults: *FaultyAllocator) !void {
    const got = run(faults.allocator()) catch |err| {
        if (err == error.OutOfMemory and faults.failed_alloc) return;
        std.debug.print("{s} (alloc {any}, resize {any}, move {}): unexpected error {s}\n", .{ name, faults.alloc, faults.resize, faults.move, @errorName(err) });
        return err;
    };
    defer got.deinit();
    if (got.eql(baseline)) return;
    if (faults.failed_alloc and got.wrapper_result == .property_failed and
        baseline.wrapper_result == .property_failed and
        failureTextMatches(baseline.details, got.details)) return;
    std.debug.print("{s} (alloc {any}, resize {any}, move {}): the result changed\n", .{ name, faults.alloc, faults.resize, faults.move });
    for ([_]Outcome{ got, baseline }, [_][]const u8{ "got", "expected" }) |o, label| {
        std.debug.print("{s} {s} origin {d} shrunk {any} evals {d} wrapper result {s}\n{s}", .{ label, @tagName(o.tag), o.origin, o.shrunk, o.evaluations, @tagName(o.wrapper_result), o.details });
    }
    return error.TestUnexpectedResult;
}

const Kind = enum {
    from,
    only,

    fn at(kind: Kind, index: usize) Fail {
        return switch (kind) {
            .from => .{ .from = index },
            .only => .{ .only = index },
        };
    }
};

/// Fails every `alloc` index in turn; returns how many there were.
fn sweepAllocs(name: []const u8, run: Run, baseline: Outcome, kind: Kind, resize: Fail) !usize {
    var index: usize = 0;
    while (true) : (index += 1) {
        var faults: FaultyAllocator = .{ .alloc = kind.at(index), .resize = resize };
        try expectBaseline(name, run, baseline, &faults);
        // Past the last allocation: every failure point was covered.
        if (!faults.failed_alloc) return index;
    }
}

/// Refuses every `resize`/`remap` index in turn; returns how many there were.
fn sweepResizes(name: []const u8, run: Run, baseline: Outcome, kind: Kind) !usize {
    var index: usize = 0;
    while (true) : (index += 1) {
        var faults: FaultyAllocator = .{ .resize = kind.at(index) };
        try expectBaseline(name, run, baseline, &faults);
        if (!faults.refused_resize) return index;
    }
}

/// How many requests the sweeps failed, and how many were moved.
const Points = struct { allocs: usize, resizes: usize, moved: usize };

/// The baseline is a failure, so shrinking runs under every fault.
fn expectOomSafe(name: []const u8, run: Run) !Points {
    return expectOomSafeAs(.failed, name, run);
}

fn expectOomSafeAs(tag: Tag, name: []const u8, run: Run) !Points {
    const baseline = try run(std.testing.allocator);
    defer baseline.deinit();
    try std.testing.expectEqual(tag, baseline.tag);

    return sweep(name, run, baseline);
}

fn sweep(name: []const u8, run: Run, baseline: Outcome) !Points {
    const allocs = try sweepAllocs(name, run, baseline, .from, .never);
    _ = try sweepAllocs(name, run, baseline, .only, .never);
    _ = try sweepAllocs(name, run, baseline, .from, .{ .from = 0 });
    _ = try sweepAllocs(name, run, baseline, .only, .{ .from = 0 });
    const resizes = try sweepResizes(name, run, baseline, .from);
    _ = try sweepResizes(name, run, baseline, .only);
    var moving: FaultyAllocator = .{ .move = true };
    try expectBaseline(name, run, baseline, &moving);

    try std.testing.expect(allocs > 0);
    return .{ .allocs = allocs, .resizes = resizes, .moved = moving.moved };
}

/// For a report larger than the staging buffer. The faults must decide
/// how its payload is stored, so that both the grown allocation and the
/// separate ones were compared with the baseline.
fn expectLargeReportOomSafe(name: []const u8, run: Run) !void {
    const points = try expectOomSafe(name, run);
    try std.testing.expect(points.resizes > 0);
    try std.testing.expect(points.moved > 0);

    var moving: FaultyAllocator = .{ .move = true };
    const grown = try run(moving.allocator());
    defer grown.deinit();
    try std.testing.expect(grown.one_allocation);
    var refusing: FaultyAllocator = .{ .resize = .{ .from = 0 } };
    const separate = try run(refusing.allocator());
    defer separate.deinit();
    try std.testing.expect(!separate.one_allocation);
}

// ---------------------------------------------------------------------
// Types and properties

const Tree = struct { value: u8, kids: []const Tree };
const tree_limits: zigprop.Limits = .{ .max_len = 3, .max_depth = 2 };

const Json = union(enum) {
    null,
    int: i16,
    list: []const Json,
};
const json_limits: zigprop.Limits = .{ .max_len = 3, .max_depth = 2 };

fn shortSlice(xs: []const u8) bool {
    return xs.len < 3;
}

fn leafOnly(t: Tree) bool {
    return t.kids.len == 0;
}

fn small(x: u32) bool {
    return x < 1000;
}

fn notList(j: Json) bool {
    return j != .list;
}

const Ctx = struct { limit: usize };

fn shortSliceWith(ctx: *const Ctx, _: *zigprop.Case, xs: []const u8) anyerror!bool {
    return xs.len < ctx.limit;
}

/// Fails with an error whose name depends on the first byte, so a
/// changed path can surface as a different error, not only as different
/// choices.
fn shortSliceOrErrorWith(ctx: *const Ctx, _: *zigprop.Case, xs: []const u8) anyerror!bool {
    if (xs.len < ctx.limit) return true;
    return if (xs[0] % 2 == 0) error.EvenHead else error.OddHead;
}

fn leafOnlyWith(_: *const Ctx, _: *zigprop.Case, t: Tree) anyerror!bool {
    return t.kids.len == 0;
}

/// Draws inside the property (design v0.4 §2): a slice, an index and a
/// choice, each logged in the draw log, which every failing evaluation
/// copies into the result allocator.
fn drawsInProperty(ctx: *const Ctx, case: *zigprop.Case, _: void) anyerror!bool {
    const xs = try case.generate([]const u8);
    const k = try case.index(4);
    var en: std.EnumSet(enum { a, b }) = .full;
    if (k == 0) en.remove(.b);
    _ = try case.choose(@TypeOf(en).Key, en);
    return xs.len < ctx.limit;
}

/// A custom generator that allocates in the case arena itself.
fn evenBytes(ctx: *zigprop.GenContext) anyerror![]const u8 {
    const xs = try ctx.generate([]const u8);
    const out = try ctx.allocator.alloc(u8, xs.len);
    for (xs, out) |x, *o| o.* = x & 0xfe;
    return out;
}

const ctx3: Ctx = .{ .limit = 3 };
const budget = 40;

// ---------------------------------------------------------------------
// Runs: one per entry point and path

fn runCheckSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, shortSlice, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckWithTree(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, Tree, *const Ctx, &ctx3, null, leafOnlyWith, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget, .limits = tree_limits });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckTree(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, Tree, leafOnly, .{ .seed = 2, .max_cases = 20, .shrink_budget = budget, .limits = tree_limits });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckU32(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, u32, small, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

fn shortNestedSlice(rows: []const []const u32) bool {
    return rows.len < 8;
}

fn runCheckNestedSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const []const u32, shortNestedSlice, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

fn shorterThan40(xs: []const u8) bool {
    return xs.len < 40;
}

/// More choices than the staging buffer holds: the report grows its copy
/// of the original choices or falls back to separate allocations.
fn runCheckLongSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, shorterThan40, .{ .seed = 1, .max_cases = 60, .shrink_budget = budget, .limits = .{ .max_len = 128 } });
    defer r.deinit();
    return Outcome.of(r);
}

fn fewerThan30Rows(rows: []const []const u32) bool {
    return rows.len < 30;
}

/// As above, but the built-in nested path hands the recorded buffer
/// itself to the report instead of a copy.
fn runCheckManyRows(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const []const u32, fewerThan30Rows, .{ .seed = 1, .max_cases = 60, .shrink_budget = budget, .limits = .{ .max_len = 40 } });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckJson(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, Json, notList, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget, .limits = json_limits });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckWithSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, []const u8, *const Ctx, &ctx3, null, shortSliceWith, .{ .seed = 3, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckWithSliceError(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, []const u8, *const Ctx, &ctx3, null, shortSliceOrErrorWith, .{ .seed = 3, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    if (r == .failed) try std.testing.expect(r.failed.failure == .returned_error);
    return Outcome.of(r);
}

fn runCheckWithDraws(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, void, *const Ctx, &ctx3, null, drawsInProperty, .{ .seed = 3, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

fn runCheckCustom(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkCustom(a, []const u8, evenBytes, shortSlice, .{ .seed = 1, .max_cases = 20, .shrink_budget = budget });
    defer r.deinit();
    return Outcome.of(r);
}

// Runs that pass or give up. Each one also discards, because a swallowed
// failure is most likely to come out as one discard more.

/// Few enough elements that some slices run out of them and are
/// discarded, and enough that the recorded choices outgrow the fixed buffer.
const tight_limits: zigprop.Limits = .{ .max_len = 64, .max_total_elements = 48 };

fn anySlice(_: []const u8) bool {
    return true;
}

fn expectDiscards(r: zigprop.Report) !void {
    switch (r) {
        .passed => |p| try std.testing.expect(p.discards > 0),
        .gave_up => |g| try std.testing.expect(g.cases > 0 and g.discards > 0),
        .failed => return error.TestUnexpectedResult,
    }
}

fn runPassSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, anySlice, .{ .seed = 1, .max_cases = 12, .limits = tight_limits });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

fn runGaveUpSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, anySlice, .{ .seed = 1, .max_cases = 100, .max_discards = 4, .limits = tight_limits });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

fn anyNestedSlice(_: []const []const u32) bool {
    return true;
}

/// Enough rows to outgrow the fixed buffers; smaller values never allocate.
fn runPassNestedSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const []const u32, anyNestedSlice, .{ .seed = 1, .max_cases = 12, .limits = .{ .max_len = 60, .max_total_elements = 1500 } });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

/// Discards after allocating in the case arena.
fn shortBytes(ctx: *zigprop.GenContext) anyerror![]const u8 {
    const out = try evenBytes(ctx);
    return if (out.len > 8) error.InvalidGeneration else out;
}

fn runPassCustom(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkCustom(a, []const u8, shortBytes, anySlice, .{ .seed = 1, .max_cases = 12 });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

/// Draws an index below a length that is sometimes 0, which discards the
/// attempt from inside the property.
fn drawsFromSlice(_: *const Ctx, case: *zigprop.Case, _: void) anyerror!bool {
    const xs = try case.generate([]const u8);
    _ = try case.index(xs.len % 4);
    return true;
}

fn runPassDraws(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, void, *const Ctx, &ctx3, null, drawsFromSlice, .{ .seed = 1, .max_cases = 12 });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

fn runGaveUpDraws(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.checkWith(a, void, *const Ctx, &ctx3, null, drawsFromSlice, .{ .seed = 1, .max_cases = 100, .max_discards = 2 });
    defer r.deinit();
    try expectDiscards(r);
    return Outcome.of(r);
}

/// One entry per way to end the regression phase without a failure: not
/// replayed, discarded, passed with a rest, and passed (unverified).
const quiet_entries = [_]zigprop.Regression{
    .{ .id = "oom", .gen_version = zigprop.generator_version + 1, .choices = &.{} },
    .{ .id = "oom", .gen_version = zigprop.generator_version, .choices = &.{2} },
    .{ .id = "oom", .gen_version = zigprop.generator_version, .choices = &.{ 0, 7 } },
    .{ .id = "oom", .gen_version = zigprop.generator_version, .choices = &.{ 1, 0, 9 } },
};

fn quietRegressions(a: std.mem.Allocator, max_cases: usize, max_discards: usize) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, anySlice, .{ .seed = 1, .max_cases = max_cases, .max_discards = max_discards, .limits = tight_limits, .regressions = &quiet_entries, .regression_id = "oom" });
    defer r.deinit();
    const summary = switch (r) {
        .passed => |p| p.regressions,
        .gave_up => |g| g.regressions,
        .failed => return error.TestUnexpectedResult,
    };
    try std.testing.expectEqual(1, summary.passed);
    try std.testing.expectEqual(1, summary.unverified);
    try std.testing.expectEqual(3, summary.stale.len);
    for (summary.stale, [_]zigprop.StaleReason{ .gen_version_mismatch, .discarded, .unconsumed_suffix }) |s, reason| {
        try std.testing.expectEqual(reason, s.reason);
    }
    return Outcome.of(r);
}

fn runPassRegressions(a: std.mem.Allocator) anyerror!Outcome {
    return quietRegressions(a, 5, 1000);
}

fn runGaveUpRegressions(a: std.mem.Allocator) anyerror!Outcome {
    return quietRegressions(a, 100, 2);
}

/// Only the first stale entry of a run allocates the list, so each
/// reason needs a run in which it comes first.
fn runPassOneStale(comptime reason: zigprop.StaleReason) Run {
    const entry: zigprop.Regression = .{
        .id = "oom",
        .gen_version = zigprop.generator_version + @intFromBool(reason == .gen_version_mismatch),
        .fingerprint = if (reason == .fingerprint_mismatch) .{ .type_hash = 0, .max_len = 0, .max_depth = 0, .custom_generator = false } else null,
        .choices = switch (reason) {
            .gen_version_mismatch, .fingerprint_mismatch => &.{},
            .discarded => &.{2},
            .unconsumed_suffix => &.{ 0, 7 },
        },
    };
    return struct {
        fn run(a: std.mem.Allocator) anyerror!Outcome {
            var r = try zigprop.check(a, []const u8, anySlice, .{ .seed = 1, .max_cases = 2, .limits = tight_limits, .regressions = &.{entry}, .regression_id = "oom" });
            defer r.deinit();
            try std.testing.expect(r == .passed);
            try std.testing.expectEqual(1, r.passed.regressions.stale.len);
            try std.testing.expectEqual(reason, r.passed.regressions.stale[0].reason);
            return Outcome.of(r);
        }
    }.run;
}

/// The wrapper is the public entry point, not a second implementation of
/// finish(). Capture std.debug.print using its recursive stderr lock and a
/// temporary file. Redirect only the locked writer, not the process's fd;
/// the test runner and diagnostics regain their original writer on return.
/// Capture storage deliberately does not use the allocator being faulted.
fn orErrorOutcome(comptime wrapper: anytype, args: anytype) anyerror!Outcome {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const file = try tmp.dir.createFile(io, "stderr", .{ .read = true });
    defer file.close(io);

    const result = blk: {
        const locked = std.debug.lockStderr(&.{});
        defer std.debug.unlockStderr();
        const previous = locked.file_writer.*;
        defer locked.file_writer.* = previous;
        locked.file_writer.* = .init(file, io, &.{});
        break :blk @call(.auto, wrapper, args);
    };

    const len = try file.length(io);
    const output = try std.testing.allocator.alloc(u8, @intCast(len));
    errdefer std.testing.allocator.free(output);
    try std.testing.expectEqual(output.len, try file.readPositionalAll(io, output, 0));

    const mapped: WrapperResult = if (result) |_| .success else |e| switch (e) {
        error.PropertyFailed => .property_failed,
        error.GaveUp => .gave_up,
        error.StaleRegression => .stale_regression,
        else => {
            // A core error must happen before finish() prints anything.
            try std.testing.expectEqualStrings("", output);
            return e;
        },
    };
    return .{
        .tag = switch (mapped) {
            .property_failed => .failed,
            .gave_up => .gave_up,
            .success, .stale_regression => .passed,
            .not_wrapper => unreachable,
        },
        .wrapper_result = mapped,
        .details = output,
    };
}

const entry_header = "  regression entry (paste into regressions.zon .entries):\n";
const drawn_oom = "  drawn: (unavailable: error.WriteFailed)\n";
const entry_write_failed = "    (unavailable: error.WriteFailed)\n";
const entry_oom = "    (unavailable: error.OutOfMemory)\n";

/// A print-time OOM may replace exactly the drawn section (if present)
/// and/or the entry line. Everything else, including the header and
/// stale diagnostics, must still be byte-identical to the baseline.
fn failureTextMatches(expected: []const u8, actual: []const u8) bool {
    const en = std.mem.indexOf(u8, expected, entry_header) orelse return false;
    const an = std.mem.indexOf(u8, actual, entry_header) orelse return false;
    const expected_prefix = expected[0..en];
    const actual_prefix = actual[0..an];
    const expected_entry = expected[en + entry_header.len ..];
    const actual_entry = actual[an + entry_header.len ..];
    if (!std.mem.eql(u8, expected_entry, actual_entry) and !std.mem.eql(u8, actual_entry, entry_write_failed) and !std.mem.eql(u8, actual_entry, entry_oom)) return false;
    if (std.mem.eql(u8, expected_prefix, actual_prefix)) return true;
    const drawn = std.mem.indexOf(u8, expected_prefix, "  drawn:\n") orelse return false;
    return std.mem.startsWith(u8, actual_prefix, expected_prefix[0..drawn]) and
        std.mem.eql(u8, actual_prefix[drawn..], drawn_oom);
}

const Wrapper = enum { check, custom, with };
const Stale = enum { none, strict, warn, fail };

fn runQuietWrapper(comptime wrapper: Wrapper, comptime tag: Tag, comptime stale: Stale) Run {
    const config: zigprop.Config = .{
        .seed = 1,
        .max_cases = if (tag == .passed) 12 else 100,
        .max_discards = if (tag == .passed) 1000 else 2,
        .limits = if (wrapper == .check) tight_limits else .{},
        .regressions = if (stale == .none or stale == .strict) &.{} else quiet_entries[0..1],
        .regression_id = "oom",
        .fail_on_stale = stale == .fail or stale == .strict,
    };
    return struct {
        fn run(a: std.mem.Allocator) anyerror!Outcome {
            return switch (wrapper) {
                .check => orErrorOutcome(zigprop.checkOrError, .{ a, []const u8, anySlice, config }),
                .custom => orErrorOutcome(zigprop.checkCustomOrError, .{ a, []const u8, shortBytes, anySlice, config }),
                .with => orErrorOutcome(zigprop.checkWithOrError, .{ a, void, *const Ctx, &ctx3, null, drawsFromSlice, config }),
            };
        }
    }.run;
}

const stale_config: zigprop.Config = .{
    .seed = 1,
    .max_cases = 20,
    .shrink_budget = budget,
    .regressions = quiet_entries[0..1],
    .regression_id = "oom",
    .fail_on_stale = true,
};

fn runCheckOrError(a: std.mem.Allocator) anyerror!Outcome {
    return orErrorOutcome(zigprop.checkOrError, .{ a, []const u8, shortSlice, stale_config });
}

fn runCheckCustomOrError(a: std.mem.Allocator) anyerror!Outcome {
    return orErrorOutcome(zigprop.checkCustomOrError, .{ a, []const u8, evenBytes, shortSlice, stale_config });
}

fn runCheckWithOrErrorTree(a: std.mem.Allocator) anyerror!Outcome {
    var config = stale_config;
    config.limits = tree_limits;
    return orErrorOutcome(zigprop.checkWithOrError, .{ a, Tree, *const Ctx, &ctx3, null, leafOnlyWith, config });
}

fn runCheckWithOrErrorDraws(a: std.mem.Allocator) anyerror!Outcome {
    var config = stale_config;
    config.seed = 3;
    return orErrorOutcome(zigprop.checkWithOrError, .{ a, void, *const Ctx, &ctx3, null, drawsInProperty, config });
}

fn expectedStaleNotice() ![]u8 {
    return std.fmt.allocPrint(std.testing.allocator, "zigprop: stale regression #0 \"oom\": gen_version_mismatch (entry {d}, current {d}); not replayed. Re-run and paste the newly printed entry.\n", .{ zigprop.generator_version + 1, zigprop.generator_version });
}

fn expectQuietWrapper(comptime wrapper: Wrapper, comptime tag: Tag, comptime stale: Stale) !void {
    const run = runQuietWrapper(wrapper, tag, stale);
    const baseline = try run(std.testing.allocator);
    defer baseline.deinit();
    try std.testing.expectEqual(tag, baseline.tag);
    const expected: WrapperResult = if (tag == .gave_up) .gave_up else if (stale == .fail) .stale_regression else .success;
    try std.testing.expectEqual(expected, baseline.wrapper_result);
    const notice = try expectedStaleNotice();
    defer std.testing.allocator.free(notice);
    try std.testing.expectEqualStrings(if (stale == .none or stale == .strict) "" else notice, baseline.details);
    _ = try sweep(@tagName(wrapper) ++ "OrError " ++ @tagName(tag) ++ " " ++ @tagName(stale), run, baseline);
}

fn runMixedStaleWrapper(comptime tag: Tag) Run {
    const entries = quiet_entries ++ [_]zigprop.Regression{.{
        .id = "oom",
        .gen_version = zigprop.generator_version,
        .fingerprint = .{ .type_hash = 0, .max_len = 0, .max_depth = 0, .custom_generator = false },
        .choices = &.{},
    }};
    const config: zigprop.Config = .{
        .seed = 1,
        .max_cases = if (tag == .passed) 5 else 100,
        .max_discards = if (tag == .passed) 1000 else 2,
        .limits = tight_limits,
        .regressions = &entries,
        .regression_id = "oom",
        .fail_on_stale = true,
    };
    return struct {
        fn run(a: std.mem.Allocator) anyerror!Outcome {
            return orErrorOutcome(zigprop.checkOrError, .{ a, []const u8, anySlice, config });
        }
    }.run;
}

fn expectFailedWrapper(name: []const u8, run: Run, draws: bool) !void {
    const baseline = try run(std.testing.allocator);
    defer baseline.deinit();
    try std.testing.expectEqual(Tag.failed, baseline.tag);
    try std.testing.expectEqual(WrapperResult.property_failed, baseline.wrapper_result);
    const notice = try expectedStaleNotice();
    defer std.testing.allocator.free(notice);
    try std.testing.expect(std.mem.startsWith(u8, baseline.details, notice));
    try std.testing.expect(std.mem.indexOf(u8, baseline.details, "zigprop: property failed (seed ") != null);
    try std.testing.expect(std.mem.indexOf(u8, baseline.details, "  failure: returned false\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, baseline.details, "  original: ") != null);
    try std.testing.expect(std.mem.indexOf(u8, baseline.details, "  shrunk:   ") != null);
    try std.testing.expectEqual(draws, std.mem.indexOf(u8, baseline.details, "  drawn:\n") != null);
    const entry = std.mem.indexOf(u8, baseline.details, entry_header) orelse return error.TestUnexpectedResult;
    try std.testing.expect(std.mem.startsWith(u8, baseline.details[entry + entry_header.len ..], "    .{"));
    try std.testing.expect(std.mem.indexOf(u8, baseline.details, "unavailable:") == null);
    _ = try sweep(name, run, baseline);
}

/// The regression replay path: the entry fails, so shrinking starts
/// from it before any random case.
const slice_entry = [_]zigprop.Regression{.{ .id = "oom", .gen_version = zigprop.generator_version, .choices = &.{ 4, 0, 9, 0, 9, 0, 9, 0, 9 } }};

fn runRegressionSlice(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, shortSlice, .{ .max_cases = 5, .shrink_budget = budget, .regressions = &slice_entry, .regression_id = "oom" });
    defer r.deinit();
    if (r == .failed) try std.testing.expect(r.failed.origin == .regression);
    return Outcome.of(r);
}

/// A stale entry before the failing one: the report owns a copy of the
/// stale list.
const stale_entries = [_]zigprop.Regression{
    .{ .id = "oom", .gen_version = zigprop.generator_version + 1, .choices = &.{} },
    slice_entry[0],
};

fn runRegressionStale(a: std.mem.Allocator) anyerror!Outcome {
    var r = try zigprop.check(a, []const u8, shortSlice, .{ .max_cases = 5, .shrink_budget = budget, .regressions = &stale_entries, .regression_id = "oom" });
    defer r.deinit();
    if (r == .failed) try std.testing.expectEqual(@as(usize, 1), r.failed.regressions.stale.len);
    return Outcome.of(r);
}

// ---------------------------------------------------------------------

test "oom: check over []const u8 survives every allocation failure" {
    _ = try expectOomSafe("check []const u8", runCheckSlice);
}

test "oom: check over a repeated nested slice survives every allocation failure" {
    // The baseline populates the trace cache for the allocation sweep.
    _ = try expectOomSafe("check [][]u32", runCheckNestedSlice);
}

test "oom: a report larger than the staging buffer survives every allocator failure" {
    try expectLargeReportOomSafe("check long []const u8", runCheckLongSlice);
    try expectLargeReportOomSafe("check many [][]u32 rows", runCheckManyRows);
}

test "oom: checkCustom survives every allocation failure" {
    _ = try expectOomSafe("checkCustom []const u8", runCheckCustom);
}

test "oom: a report with a stale entry survives every allocation failure" {
    _ = try expectOomSafe("check []const u8 with a stale entry", runRegressionStale);
}

test "oom: checkWith over a recursive type survives every allocation failure" {
    _ = try expectOomSafe("checkWith Tree", runCheckWithTree);
}

test "oom: a property error survives every allocation failure with the same error" {
    _ = try expectOomSafe("checkWith []const u8 returning errors", runCheckWithSliceError);
}

test "oom: a property that draws survives every allocation failure" {
    _ = try expectOomSafe("checkWith void drawing in the property", runCheckWithDraws);
}

test "oom: a run that passes survives every allocation failure" {
    _ = try expectOomSafeAs(.passed, "check []const u8 passing", runPassSlice);
    _ = try expectOomSafeAs(.passed, "check [][]u32 passing", runPassNestedSlice);
    _ = try expectOomSafeAs(.passed, "checkCustom []const u8 passing", runPassCustom);
    _ = try expectOomSafeAs(.passed, "checkWith void drawing and passing", runPassDraws);
}

test "oom: a run that gives up survives every allocation failure" {
    _ = try expectOomSafeAs(.gave_up, "check []const u8 giving up", runGaveUpSlice);
    _ = try expectOomSafeAs(.gave_up, "checkWith void drawing and giving up", runGaveUpDraws);
}

test "oom: a regression summary without a failure survives every allocation failure" {
    _ = try expectOomSafeAs(.passed, "check []const u8 passing with stale entries", runPassRegressions);
    _ = try expectOomSafeAs(.gave_up, "check []const u8 giving up with stale entries", runGaveUpRegressions);
    inline for (comptime std.enums.values(zigprop.StaleReason)) |reason| {
        _ = try expectOomSafeAs(.passed, "check []const u8 passing with one stale entry, " ++ @tagName(reason), runPassOneStale(reason));
    }
}

test "oom: outcomes that differ only in the property's error are not equal" {
    const even: Outcome = .{ .tag = .failed, .failure = .{ .returned_error = error.EvenHead } };
    const odd: Outcome = .{ .tag = .failed, .failure = .{ .returned_error = error.OddHead } };
    const falsy: Outcome = .{ .tag = .failed, .failure = .returned_false };
    try std.testing.expect(even.eql(even));
    try std.testing.expect(!even.eql(odd));
    try std.testing.expect(!even.eql(falsy));
    try std.testing.expect(!even.eql(.{ .tag = .failed }));
}

test "oom (full): every entry point, the regression path and small max_depth recursive types" {
    if (!options.full) return error.SkipZigTest;
    _ = try expectOomSafe("check Tree", runCheckTree);
    _ = try expectOomSafe("check u32", runCheckU32);
    _ = try expectOomSafe("check Json", runCheckJson);
    _ = try expectOomSafe("checkWith []const u8", runCheckWithSlice);
    _ = try expectOomSafe("check []const u8 regression replay", runRegressionSlice);
}

test "oom: OrError passing and giving up preserve stderr and error precedence" {
    inline for (comptime std.enums.values(Wrapper)) |wrapper| {
        inline for (.{ Tag.passed, Tag.gave_up }) |tag| {
            inline for (comptime std.enums.values(Stale)) |stale| {
                try expectQuietWrapper(wrapper, tag, stale);
            }
        }
    }
}

test "oom: OrError prints all stale reasons in order" {
    const notice = try expectedStaleNotice();
    defer std.testing.allocator.free(notice);
    const expected = try std.mem.concat(std.testing.allocator, u8, &.{
        notice,
        "zigprop: stale regression #1 \"oom\": discarded; the replay was discarded. Re-run and paste the newly printed entry.\n",
        "zigprop: stale regression #2 \"oom\": unconsumed_suffix; the replay passed without consuming the whole entry. Re-run and paste the newly printed entry.\n",
        "zigprop: stale regression #4 \"oom\": fingerprint_mismatch (differs: type_hash max_len); not replayed. Re-run and paste the newly printed entry.\n",
    });
    defer std.testing.allocator.free(expected);
    inline for (.{ Tag.passed, Tag.gave_up }) |tag| {
        const run = runMixedStaleWrapper(tag);
        const baseline = try run(std.testing.allocator);
        defer baseline.deinit();
        try std.testing.expectEqual(tag, baseline.tag);
        try std.testing.expectEqual(if (tag == .passed) WrapperResult.stale_regression else .gave_up, baseline.wrapper_result);
        try std.testing.expectEqualStrings(expected, baseline.details);
        _ = try sweep("checkOrError mixed stale " ++ @tagName(tag), run, baseline);
    }
}

test "oom: OrError fallback comparison preserves the rest of stderr" {
    const prefix = "stale notice\n  original: x\n  shrunk: y\n";
    const drawn = "  drawn:\n    step 0: y\n";
    const entry = "    .{ .id = \"oom\" },\n";
    const expected = prefix ++ drawn ++ entry_header ++ entry;
    try std.testing.expect(failureTextMatches(expected, prefix ++ drawn_oom ++ entry_header ++ entry));
    try std.testing.expect(failureTextMatches(expected, prefix ++ drawn ++ entry_header ++ entry_write_failed));
    try std.testing.expect(failureTextMatches(expected, prefix ++ drawn_oom ++ entry_header ++ entry_oom));
    try std.testing.expect(!failureTextMatches(expected, prefix ++ entry_header ++ entry));
    try std.testing.expect(!failureTextMatches(expected, prefix ++ drawn_oom ++ entry_header ++ "garbage\n"));
    try std.testing.expect(!failureTextMatches(expected, "corrupt\n" ++ drawn_oom ++ entry_header ++ entry_oom));
    try std.testing.expect(!failureTextMatches(prefix ++ entry_header ++ entry, prefix ++ drawn_oom ++ entry_header ++ entry));
}

test "oom (full): OrError failures preserve stderr and permit only print-time OOM fallbacks" {
    if (!options.full) return error.SkipZigTest;
    try expectFailedWrapper("checkOrError []const u8", runCheckOrError, false);
    try expectFailedWrapper("checkCustomOrError []const u8", runCheckCustomOrError, false);
    try expectFailedWrapper("checkWithOrError Tree", runCheckWithOrErrorTree, false);
    try expectFailedWrapper("checkWithOrError draws", runCheckWithOrErrorDraws, true);
}
