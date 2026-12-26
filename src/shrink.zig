//! Shrinking (design §6) and the shared attempt evaluator (§5, MF5).
//!
//! The predicate is P(C) = "replaying the choice sequence C fails
//! with the same Failure kind as the original" (design v0.3 §5.4,
//! D27; for a bool property the kind is always `returned_false`).
//! A candidate is accepted only when the key sequence of its
//! *re-recorded consumed* sequence is strictly shortlex-smaller
//! than the stored best (MF2, v2.1: keys are canonical — an integer
//! pair contributes its value's rank, so acceptance compares value
//! simplicity rather than class encodings). P4 (re-expression)
//! additionally accepts a key-equal lateral move that rewrites an
//! integer pair into the full-domain class so P3 can descend it.
//!
//! v0.3 round (design v0.3 §3.2, D22): P6 subtree promotion → P5
//! element deletion → P1 chunk deletion → P4 → P2 zero → P3
//! decrease; when that round changed nothing and budget remains,
//! P1b (chunk sizes 7, 6, 5, 3) runs as the expensive pass. P5 and
//! P6 build candidates from span annotations, but every new pass
//! replaces the best only through `tryAccept` (ordinary acceptance),
//! so a wrong or stale span cannot break soundness (§3.4).
//! Passes repeat until a full round, P1b included, changes nothing
//! (`fixed_point`) or the evaluation budget runs out
//! (`budget_exhausted`). After exhaustion every pass loop exits at
//! its head instead of building further candidates (§3.2 item 6).
//! Infrastructure errors abort the shrink and propagate.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const gen = @import("gen.zig");
const Choice = source.Choice;
const GenContext = source.GenContext;
const Limits = source.Limits;
const Source = source.Source;
const Span = source.Span;
const DrawEntry = source.DrawEntry;

pub const ShrinkOutcome = enum {
    fixed_point,
    budget_exhausted,
};

/// The shrink passes (design §6 and v0.3 §3.2).
pub const ShrinkPass = enum { p1_chunks, p1b_chunks, p2_zero, p3_decrease, p4_reexpress, p5_delete, p6_promote };

/// Internal pass mask for ablation measurements (design v0.3 §8.2
/// T6/T7). Not part of the public API; the runner always uses the
/// full mask.
pub const ShrinkPassMask = struct {
    p1: bool = true,
    p1b: bool = true,
    p2: bool = true,
    p3: bool = true,
    p4: bool = true,
    p5: bool = true,
    p6: bool = true,
};

/// One acceptance, reported to the internal hook before the best is
/// replaced (design v0.3 §3.9). `lateral` marks P4's key-equal move;
/// every other acceptance must be strictly shortlex-smaller.
pub const AcceptEvent = struct {
    pass: ShrinkPass,
    lateral: bool,
    before_keys: []const u64,
    before_skips: []const bool,
    after_keys: []const u64,
    after_skips: []const bool,
    /// The failure kind of the accepted candidate (design v0.3 §5.4:
    /// always equal to the original failure's kind).
    failure: Failure,
    /// The stored and the accepted choice sequences. A pair's class is
    /// the value at its first position, which the keys do not carry, so
    /// a test needs these to count the pairs outside class 3 that P4
    /// lowers.
    before_choices: []const Choice,
    after_choices: []const Choice,
};

// ---------------------------------------------------------------------
// Properties, cases and failure kinds (design v0.3 §5.2-§5.4, D27)
// ---------------------------------------------------------------------

/// Per-attempt information handed to a property. Passed by pointer so
/// later versions can add fields without changing the signature.
///
/// A property may draw further values through the methods (design
/// v0.4 §2). Those draws are recorded after the value's draws in the
/// same choice sequence, so they shrink, replay and persist with it.
/// Determinism contract (D48): a property must be a deterministic
/// function of its context, the values it draws and `allocator`; it
/// must not carry state across evaluations, so build the system under
/// test and any model afresh in every evaluation (D55).
pub const Case = struct {
    /// The attempt arena (same lifetime as the generated value); use it
    /// for the system under test's scratch memory.
    allocator: Allocator,
    /// Internal (no stability promise). Non-null only in a Case that
    /// zigprop built; calling a method on any other Case is a bug and
    /// trips the `.?` safety check.
    impl: ?*CaseState = null,

    /// Generates a T inside the property through the same path as the
    /// value's generation (D43): same key annotations, spans, depth
    /// and element budget. When the generation cannot complete (the
    /// element budget ran out), the attempt becomes a discard (D42):
    /// the returned error only carries the property out, and whatever
    /// the property returns afterwards is not a verdict.
    pub fn generate(self: *Case, comptime T: type) anyerror!T {
        const st = self.impl.?;
        const start = st.position();
        const value = gen.generate(T, st.gen) catch |err| {
            if (err == error.InvalidGeneration) {
                st.discard = true;
            } else {
                // Anything else (arena OOM) is an infrastructure error
                // (D42): the post-property check propagates it.
                const src = st.gen.impl.src;
                if (src.sticky_error == null) src.sticky_error = err;
            }
            return err;
        };
        st.logDraw(start, .{ .regenerate = regenerator(T) });
        return value;
    }

    /// Draws an index in `[0, n)` (D44; key = value). `n == 0` has
    /// nothing to choose from: the attempt becomes a discard.
    pub fn index(self: *Case, n: u64) anyerror!u64 {
        const st = self.impl.?;
        if (n == 0) return st.discardAttempt();
        const start = st.position();
        const k = st.gen.index(n);
        st.logDraw(start, .{ .index = k });
        return k;
    }

    /// Chooses one of the enabled tags of E (D44): the enabled tags in
    /// declaration order, and exactly one `index(count)` draw, even
    /// when only one tag is enabled. An empty set makes the attempt a
    /// discard.
    pub fn choose(self: *Case, comptime E: type, enabled: std.EnumSet(E)) anyerror!E {
        const st = self.impl.?;
        const names = @typeInfo(E).@"enum".field_names;
        var count: u64 = 0;
        inline for (names) |name| {
            if (enabled.contains(@field(E, name))) count += 1;
        }
        if (count == 0) return st.discardAttempt();
        const start = st.position();
        const k = st.gen.index(count);
        var i: u64 = 0;
        inline for (names) |name| {
            if (enabled.contains(@field(E, name))) {
                if (i == k) {
                    st.logDraw(start, .{ .tag = name });
                    return @field(E, name);
                }
                i += 1;
            }
        }
        unreachable;
    }

    /// Repeats a block of draws (D45): one length draw in `[0, max]`,
    /// then one step per `next()` that returns true. Each step is a
    /// slice element to the shrinker (the existing `.element` span of
    /// that length draw), so deleting steps works like deleting
    /// elements. When the element budget runs out, `next()` returns
    /// false and the attempt becomes a discard (D42).
    pub fn steps(self: *Case, max: usize) Steps {
        const st = self.impl.?;
        const length_pos = st.position();
        const len = st.gen.length(max);
        return .{ .st = st, .len = len, .length_pos = length_pos, .outer_step = st.step };
    }

    pub const Steps = struct {
        st: *CaseState,
        len: usize,
        length_pos: usize,
        /// The enclosing loop's step, restored when this loop ends.
        outer_step: ?usize,
        done: usize = 0,
        /// Stack depth of this loop's open step span; null when none
        /// is open (or the nesting limit left it unrecorded).
        open: ?usize = null,

        /// Closes the previous step and starts the next one; false when
        /// the drawn number of steps has run.
        pub fn next(self: *Steps) bool {
            const st = self.st;
            if (self.open) |depth| {
                st.closeSteps(depth);
                self.open = null;
            }
            if (self.done == self.len) return self.finish();
            st.gen.countElement() catch {
                st.discard = true;
                return self.finish();
            };
            self.open = st.openStep(self.length_pos);
            st.step = self.done;
            st.logDraw(st.position(), .step_marker);
            self.done += 1;
            return true;
        }

        fn finish(self: *Steps) bool {
            self.st.step = self.outer_step;
            return false;
        }
    };
};

/// The type-erased regeneration function for T (design v0.4 D46): one
/// per T, built at comptime.
fn regenerator(comptime T: type) DrawEntry.Regenerate {
    return &struct {
        fn call(allocator: Allocator, limits: Limits, choices: []const Choice) anyerror![]u8 {
            return renderReplay(allocator, T, void, {}, null, limits, choices);
        }
    }.call;
}

/// Rebuilds and formats a value without running the property. Small
/// replays use stack-backed storage; the formatted result is owned by
/// the caller's allocator.
pub fn renderReplay(
    allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    limits: Limits,
    choices: []const Choice,
) ![]u8 {
    if (comptime gen.isReplayInteger(T)) {
        if (generator == null and limits.max_draws >= 2 and choices.len >= 2) {
            const replay = gen.replayIntegerPair(T, choices[0].value, choices[1].value);
            return formatValue(allocator, gen.rankToValue(T, replay.rank));
        }
    }
    if (comptime IntegerSlices(T)) |Shape| {
        if (comptime Shape.nested) {
            if (generator == null and limits.max_len <= source.nested_integer_scratch_max_len) {
                if (try renderNestedIntegerChoices(allocator, Shape.Int, choices, limits)) |formatted| return formatted;
            }
        }
    }
    var buffer: [nestedIntegerScratchSize(T, 1024, 4096)]u8 align(@alignOf(Span)) = undefined;
    const capacity = if (limits.max_len <= source.nested_integer_scratch_max_len) buffer.len else 1024;
    var storage: source.TraceStorage = .{ .fixed = .init(buffer[0..capacity]), .backing = allocator };
    var arena: std.heap.ArenaAllocator = .init(storage.allocator());
    defer arena.deinit();
    const aa = arena.allocator();
    var src = if (generator == null)
        Source.initDisplayReplay(aa, choices, limits.max_draws)
    else
        Source.initReplay(aa, choices, limits.max_draws);
    var state: source.GenState = undefined;
    var gctx = source.genContextForTest(&state, &src, aa, limits);
    const value = try (if (generator) |g| g(ctx, &gctx) else gen.generate(T, &gctx));
    return formatValue(allocator, value);
}

const NestedIntegerLayout = struct {
    rows: usize,
    integers: usize,
    delimiters: usize,
    consumed: usize,
    normalized_rows: bool,
};

fn nestedIntegerLayout(choices: []const Choice, limits: Limits, bound: u64) ?NestedIntegerLayout {
    if (choices.len == 0 or choices.len > limits.max_draws) return null;
    const outer_len = choices[0].value;
    const count: usize = @intCast(if (outer_len < bound) outer_len else outer_len % bound);
    if (count > limits.max_total_elements or count >= choices.len) return null;
    var end: usize = 1;
    var elements = count;
    var nonempty: usize = 0;
    var normalized_rows = true;
    for (0..count) |_| {
        if (end == choices.len) return null;
        const row_len = choices[end].value;
        normalized_rows = normalized_rows and row_len < bound;
        const len: usize = @intCast(if (row_len < bound) row_len else row_len % bound);
        if (len > (choices.len - end - 1) / 2 or len > limits.max_total_elements - elements) return null;
        elements += len;
        nonempty += @intFromBool(len != 0);
        end += 1 + 2 * len;
    }
    const integers = elements - count;
    return .{
        .rows = count,
        .integers = integers,
        .delimiters = 4 + 4 * count + 2 * (count -| 1) + 2 * (integers - nonempty),
        .consumed = end,
        .normalized_rows = normalized_rows,
    };
}

fn maxDecimalDigits(comptime Int: type) usize {
    return comptime @max(
        std.fmt.count("{d}", .{std.math.minInt(Int)}),
        std.fmt.count("{d}", .{std.math.maxInt(Int)}),
    );
}

/// Format a complete built-in trace using its recorded integer ranks.
/// The fixed buffer advances only when it can fit the whole display.
pub noinline fn renderOriginalNested(
    fixed: *std.heap.FixedBufferAllocator,
    comptime T: type,
    limits: Limits,
    choices: []const Choice,
    keys: []const u64,
) ?[]u8 {
    const Shape = comptime IntegerSlices(T) orelse return null;
    if (comptime !Shape.nested) return null;
    if (limits.max_len > source.nested_integer_scratch_max_len or keys.len != choices.len) return null;
    const bound: u64 = @as(u64, limits.max_len) + 1;
    const layout = nestedIntegerLayout(choices, limits, bound) orelse return null;
    const buffer = fixed.buffer[fixed.end_index..];
    if (layout.consumed != choices.len or layout.delimiters + layout.integers > buffer.len) return null;
    const upper = layout.delimiters + layout.integers * maxDecimalDigits(Shape.Int);
    // Try the fixed writer when the upper bound is close to capacity.
    // For much larger bounds, use the ordinary formatter once.
    if (upper > buffer.len +| buffer.len / 3) return null;
    var writer: std.Io.Writer = .fixed(buffer);
    writeNestedIntegerChoices(&writer, Shape.Int, choices, keys, bound, layout.rows, layout.normalized_rows) catch return null;
    // The writer already initialized the bytes. Reserve them without
    // invoking allocation, which can poison fresh memory in debug builds.
    fixed.end_index += writer.end;
    return buffer[0..writer.end];
}

fn renderNestedIntegerChoices(allocator: Allocator, comptime Int: type, choices: []const Choice, limits: Limits) !?[]u8 {
    const bound: u64 = @as(u64, limits.max_len) + 1;
    const layout = nestedIntegerLayout(choices, limits, bound) orelse return null;
    // Count delimiters and separators, plus at least one digit per integer.
    var output: std.Io.Writer.Allocating = try .initCapacity(allocator, layout.delimiters + layout.integers);
    errdefer output.deinit();
    writeNestedIntegerChoices(&output.writer, Int, choices, null, bound, layout.rows, layout.normalized_rows) catch return error.OutOfMemory;
    return try output.toOwnedSlice();
}

fn writeNestedIntegerChoices(writer: *std.Io.Writer, comptime Int: type, choices: []const Choice, keys: anytype, bound: u64, count: usize, normalized: bool) std.Io.Writer.Error!void {
    // Recorded lengths are already in range. The layout also accepts raw
    // replay choices, which still need normalization when writing a row.
    if (normalized) return writeNestedIntegerRows(writer, Int, choices, keys, bound, count, true);
    return writeNestedIntegerRows(writer, Int, choices, keys, bound, count, false);
}

fn writeNestedIntegerRows(writer: *std.Io.Writer, comptime Int: type, choices: []const Choice, keys: anytype, bound: u64, count: usize, comptime normalized: bool) std.Io.Writer.Error!void {
    // Match the standard {any} formatting of integer slices.
    const max_digits = comptime maxDecimalDigits(Int);
    var row_buffer: [4 + source.nested_integer_scratch_max_len * (@as(comptime_int, max_digits) + 2)]u8 = undefined;
    try writer.writeAll("{ ");
    var at: usize = 1;
    for (0..count) |row| {
        if (row != 0) try writer.writeAll(", ");
        const row_len = choices[at].value;
        const len: usize = @intCast(if (normalized) row_len else row_len % bound);
        at += 1;
        // The decimal formatter writes backwards. Build the row
        // in that direction so each integer goes straight into it.
        var start = row_buffer.len - 2;
        row_buffer[start..][0..2].* = " }".*;
        const next = at + 2 * len;
        var position = next;
        while (position > at) {
            position -= 2;
            const rank = if (comptime @TypeOf(keys) == @TypeOf(null))
                gen.replayIntegerPair(Int, choices[position].value, choices[position + 1].value).rank
            else
                keys[position];
            const text = formatIntegerDecimal(row_buffer[0..start], gen.rankToValue(Int, rank));
            start -= text.len;
            if (position != at) {
                start -= 2;
                row_buffer[start..][0..2].* = ", ".*;
            }
        }
        start -= 2;
        row_buffer[start..][0..2].* = "{ ".*;
        try writer.writeAll(row_buffer[start..]);
        at = next;
    }
    try writer.writeAll(" }");
}

pub fn formatIntegerDecimal(buffer: []u8, value: anytype) []const u8 {
    const Int = @TypeOf(value);
    const Width = @Int(.unsigned, @max(@typeInfo(Int).int.bits, 8));
    var remaining: Width = @abs(value);
    var end = buffer.len;
    while (remaining >= 100) : (remaining /= 100) {
        end -= 2;
        buffer[end..][0..2].* = std.fmt.digits2(@intCast(remaining % 100));
    }
    if (remaining < 10) {
        end -= 1;
        buffer[end] = '0' + @as(u8, @intCast(remaining));
    } else {
        end -= 2;
        buffer[end..][0..2].* = std.fmt.digits2(@intCast(remaining));
    }
    if (value < 0) {
        end -= 1;
        buffer[end] = '-';
    }
    return buffer[end..];
}

test "nested integer display matches ordinary formatting for empty rows and wide values" {
    const allocator = std.testing.allocator;
    const T = []const []const i64;
    const min = std.math.minInt(i64);
    const max = std.math.maxInt(i64);
    const rows: T = &.{ &.{}, &.{ min, max, -1, 0 }, &.{} };
    const raw = [_]u64{ 11, 0, 12, 3, std.math.maxInt(u64), 3, std.math.maxInt(u64) - 1, 3, 1, 3, 0, 0 };
    var choices: [raw.len]Choice = undefined;
    for (&choices, raw) |*choice, value| choice.* = .{ .bound = 0, .value = value };

    const expected = try formatValue(allocator, rows);
    defer allocator.free(expected);
    const actual = try renderReplay(allocator, T, void, {}, null, .{ .max_len = 7 }, &choices);
    defer allocator.free(actual);
    try std.testing.expectEqualStrings(expected, actual);

    var keys = raw;
    for ([_]usize{ 3, 5, 7, 9 }) |pos| keys[pos] = raw[pos + 1];
    var buffer: [80]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const staged = renderOriginalNested(&fixed, T, .{ .max_len = 7 }, &choices, &keys);
    try std.testing.expect(staged != null);
    try std.testing.expectEqualStrings(expected, staged.?);
    try std.testing.expectEqual(staged.?.len, fixed.end_index);

    var normalized = choices;
    normalized[0].value = rows.len;
    normalized[2].value = rows[1].len;
    fixed = .init(&buffer);
    const staged_normalized = renderOriginalNested(&fixed, T, .{ .max_len = 7 }, &normalized, &keys);
    try std.testing.expect(staged_normalized != null);
    try std.testing.expectEqualStrings(expected, staged_normalized.?);
    try std.testing.expectEqual(staged_normalized.?.len, fixed.end_index);

    var small_buffer: [16]u8 = @splat(0xaa);
    fixed = .init(&small_buffer);
    try std.testing.expect(renderOriginalNested(&fixed, T, .{ .max_len = 7 }, &choices, &keys) == null);
    try std.testing.expectEqual(@as(usize, 0), fixed.end_index);
    try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(0xaa)), &small_buffer);

    // The minimum size fits, but the actual display does not. The
    // partial write leaves the allocator and any earlier bytes intact.
    var long_choices = choices;
    for ([_]usize{ 3, 5, 7, 9 }) |pos| {
        keys[pos] = std.math.maxInt(u64);
        long_choices[pos + 1].value = std.math.maxInt(u64);
    }
    var overflow_buffer: [81]u8 = undefined;
    fixed = .init(&overflow_buffer);
    const prefix = try fixed.allocator().alloc(u8, 1);
    prefix[0] = 0x78;
    try std.testing.expect(renderOriginalNested(&fixed, T, .{ .max_len = 7 }, &long_choices, &keys) == null);
    try std.testing.expectEqual(@as(usize, 1), fixed.end_index);
    try std.testing.expectEqual(@as(u8, 0x78), prefix[0]);
}

fn hasCustomFormat(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => @hasDecl(T, "format"),
        else => false,
    };
}

/// Formats a regenerated value for display (design v0.3 D30, v0.4
/// D46): `{f}` when its type declares `format`, `{any}` otherwise. The
/// result is owned by `allocator`.
pub fn formatValue(allocator: Allocator, value: anytype) ![]u8 {
    if (comptime hasCustomFormat(@TypeOf(value))) {
        return std.fmt.allocPrint(allocator, "{f}", .{value});
    }
    return std.fmt.allocPrint(allocator, "{any}", .{value});
}

/// Internal state behind `Case.impl` (design v0.4 D39): lives in
/// `evaluateAttempt`'s frame for one evaluation.
pub const CaseState = struct {
    /// The attempt's generation context (the value's own).
    gen: *GenContext,
    /// Set when a library-side generation could not complete inside
    /// the property (D42). A flag, never an error name, decides the
    /// discard: error names are interned globally.
    discard: bool = false,
    /// The current step of the innermost `Case.steps` loop (D45).
    step: ?usize = null,
    /// Span indices of the open step spans, innermost last (D45).
    open_steps: [max_step_nesting]usize = undefined,
    open_len: usize = 0,

    /// Deeper step loops record no span: efficiency only (D18).
    const max_step_nesting = 8;

    /// Opens a step's element span; returns its stack depth, or null
    /// past the nesting limit.
    fn openStep(self: *CaseState, length_pos: usize) ?usize {
        if (self.open_len == max_step_nesting) return null;
        self.open_steps[self.open_len] = self.gen.impl.src.beginSpan(.{ .element = .{ .length_pos = length_pos } });
        self.open_len += 1;
        return self.open_len - 1;
    }

    /// Closes the open step spans from stack depth `depth` up, at the
    /// current recorded position (also those of an abandoned inner
    /// loop).
    fn closeSteps(self: *CaseState, depth: usize) void {
        while (self.open_len > depth) {
            self.open_len -= 1;
            self.gen.impl.src.endSpan(self.open_steps[self.open_len]);
        }
    }

    fn discardAttempt(self: *CaseState) error{InvalidGeneration} {
        self.discard = true;
        return error.InvalidGeneration;
    }

    fn position(self: *const CaseState) usize {
        return self.gen.impl.src.recorded.items.len;
    }

    fn logDraw(self: *CaseState, start: usize, shown: DrawEntry.Shown) void {
        self.gen.impl.src.recordDraw(.{ .start = start, .end = self.position(), .step = self.step, .shown = shown });
    }
};

/// The kind of a failure. Shrinking keeps it (D27): a candidate is
/// accepted only when it fails with an equal Failure.
pub const Failure = union(enum) {
    returned_false,
    /// Any error the property returned, whatever its name (§5.3).
    returned_error: anyerror,

    pub fn eql(a: Failure, b: Failure) bool {
        return switch (a) {
            .returned_false => b == .returned_false,
            .returned_error => |ea| switch (b) {
                .returned_error => |eb| ea == eb,
                .returned_false => false,
            },
        };
    }
};

pub fn Generator(comptime T: type) type {
    return *const fn (gen: *GenContext) anyerror!T;
}

pub fn GeneratorWith(comptime Ctx: type, comptime T: type) type {
    return *const fn (ctx: Ctx, gen: *GenContext) anyerror!T;
}

pub fn PropertyWith(comptime Ctx: type, comptime T: type) type {
    return *const fn (ctx: Ctx, case: *Case, value: T) anyerror!bool;
}

/// Adapts a plain `fn (T) bool` property to the general form; the
/// context is the property itself (design v0.3 §5.2).
pub fn BoolProperty(comptime T: type) type {
    return struct {
        pub const Ctx = *const fn (T) bool;
        pub fn property(p: Ctx, _: *Case, value: T) anyerror!bool {
            return p(value);
        }
    };
}

/// Adapts `checkCustom`'s pair (generator, plain property) to the
/// general form; the context carries both function pointers.
pub fn CustomProperty(comptime T: type) type {
    return struct {
        pub const Ctx = struct { property: *const fn (T) bool, generator: Generator(T) };
        pub fn property(c: Ctx, _: *Case, value: T) anyerror!bool {
            return c.property(value);
        }
        pub fn generator(c: Ctx, g: *GenContext) anyerror!T {
            return c.generator(g);
        }
    };
}

pub const AcceptHook = struct {
    context: *anyopaque,
    call: *const fn (context: *anyopaque, event: AcceptEvent) void,
};

/// Internal shrink options: the pass mask and the acceptance hook.
pub const ShrinkOptions = struct {
    passes: ShrinkPassMask = .{},
    on_accept: ?AcceptHook = null,
    /// The runner generated the initial trace with the built-in generator.
    builtin_trace: bool = false,
    /// The runner can stage the completed trace separately from shrink scratch memory.
    final_trace_allocator: ?Allocator = null,
    /// Transfer the initial source's storage, leaving it empty.
    initial_source: ?*Source = null,
    /// The runner deferred element spans for the initial nested integer trace.
    deferred_nested_spans: bool = false,
    /// For a transferred built-in nested trace with P5 enabled, keep
    /// the initial choices with the caller and copy survivors after suffix deletion.
    borrow_initial_choices: bool = false,
};

fn sliceChild(comptime T: type) ?type {
    return switch (@typeInfo(T)) {
        .pointer => |p| if (T == []p.child or T == []const p.child) p.child else null,
        else => null,
    };
}

fn IntegerSlices(comptime T: type) ?type {
    const Child = sliceChild(T) orelse return null;
    const Leaf = sliceChild(Child) orelse Child;
    if (!gen.isReplayInteger(Leaf)) return null;
    return struct {
        const Int = Leaf;
        const nested = Child != Leaf;
        const Row = Child;
    };
}

/// Use extra scratch space for values and traces of nested integer slices.
pub fn nestedIntegerScratchSize(comptime T: type, comptime fallback: usize, comptime nested: usize) usize {
    const Shape = IntegerSlices(T) orelse return fallback;
    return if (Shape.nested) nested else fallback;
}

fn materializeRanks(comptime Int: type, out: []Int, keys: []const u64, start: usize, end: usize, removal: ?Span) usize {
    const prefix = if (removal) |span| std.math.clamp(span.start, start, end) else end;
    const suffix = if (removal) |span| std.math.clamp(span.end, start, end) else end;
    var count: usize = 0;
    for ([_][]const u64{ keys[start..prefix], keys[suffix..end] }) |part| {
        var i: usize = 0;
        while (i < part.len) : (i += 2) {
            out[count] = gen.rankToValue(Int, part[i]);
            count += 1;
        }
    }
    return count;
}

pub const AttemptResult = union(enum) {
    pass,
    discard,
    fail: struct {
        /// The consumed choice sequence, owned by the result allocator.
        choices: []Choice,
        /// Canonical key per choice, result-owned (design §4.1, v2.1).
        keys: []u64,
        /// Key-comparison skip flags, result-owned.
        skips: []bool,
        /// Span annotations of the consumed sequence, result-owned
        /// (design v0.3 §3.2, D18). Metadata only.
        spans: []Span,
        /// The property's draw log (design v0.4 D46), result-owned.
        /// Empty when the property drew nothing. Metadata only.
        draws: []DrawEntry,
        /// The failure kind (design v0.3 §5.4).
        failure: Failure,
    },
};

/// Runs one generation + property evaluation against a prepared
/// Source and classifies the outcome (design §5, MF5). On a
/// confirmed failure the consumed sequence is copied into
/// result-owned storage before the attempt arena dies (MF9). No
/// display is formatted here: the runner regenerates it from the
/// final sequences (design v0.3 §5.5). A property error is a failure
/// (`returned_error`) whatever its name; it never propagates (§5.3).
pub fn evaluateAttempt(
    result_allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    src: *Source,
    attempt_allocator: Allocator,
    limits: Limits,
    exhaustion_is_discard: bool,
) !AttemptResult {
    return switch (try evaluateVerdict(T, Ctx, ctx, generator, property, src, attempt_allocator, limits, exhaustion_is_discard)) {
        .pass => .pass,
        .discard => .discard,
        .fail => |failure| .{ .fail = try snapshotFailure(result_allocator, borrowFailure(src, failure)) },
    };
}

const Verdict = union(enum) {
    pass,
    discard,
    fail: Failure,
};

pub fn evaluateVerdict(
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    src: *Source,
    attempt_allocator: Allocator,
    limits: Limits,
    exhaustion_is_discard: bool,
) !Verdict {
    var state: source.GenState = undefined;
    var gctx = source.genContextForTest(&state, src, attempt_allocator, limits);
    const value = (if (generator) |g| g(ctx, &gctx) else gen.generate(T, &gctx)) catch |err| {
        // A sticky error (recording failure) outranks the generator's
        // own error: it is an infrastructure error (MF5, §3).
        if (src.sticky_error) |serr| return serr;
        if (err == error.InvalidGeneration) return .discard;
        return err; // infrastructure error: propagate (MF5)
    };
    if (src.sticky_error) |err| return err;
    if (src.limit_exceeded) return .discard;
    // In the runner, an exhausted replay means the stored sequence no
    // longer matches the generator (stale regression) -> discard. In
    // the shrinker, a candidate is evaluated with zero padding and
    // its re-recorded consumed sequence (padding included) is what
    // the acceptance rule compares (§6).
    if (src.exhausted and exhaustion_is_discard) return .discard;
    var case_state: CaseState = .{ .gen = &gctx };
    var case: Case = .{ .allocator = attempt_allocator, .impl = &case_state };
    const verdict: ?Failure = if (property(ctx, &case, value)) |ok|
        (if (ok) null else .returned_false)
    else |err|
        .{ .returned_error = err };
    // Post-property checks (design v0.4 D41) outrank the verdict, in
    // the same order as the checks above. A property that draws
    // nothing changes none of these flags, so they repeat the checks
    // above and its classification is unchanged. A step left open by
    // an early return ends where the property stopped drawing.
    case_state.closeSteps(0);
    if (src.sticky_error) |err| return err;
    if (src.limit_exceeded or case_state.discard) return .discard;
    if (src.exhausted and exhaustion_is_discard) return .discard;
    return .{ .fail = verdict orelse return .pass };
}

const FailureTrace = @FieldType(AttemptResult, "fail");

fn borrowFailure(src: *const Source, failure: Failure) FailureTrace {
    return .{
        .choices = src.recorded.items,
        .keys = src.recorded_keys.items,
        .skips = src.recorded_skip.items,
        .spans = src.recorded_spans.items,
        .draws = src.recorded_draws.items,
        .failure = failure,
    };
}

fn snapshotFailure(result_allocator: Allocator, trace: FailureTrace) !FailureTrace {
    const choices = try result_allocator.dupe(Choice, trace.choices);
    errdefer result_allocator.free(choices);
    const keys = try result_allocator.dupe(u64, trace.keys);
    errdefer result_allocator.free(keys);
    const skips = try result_allocator.dupe(bool, trace.skips);
    errdefer result_allocator.free(skips);
    const spans = try result_allocator.dupe(Span, trace.spans);
    errdefer result_allocator.free(spans);
    const draws = try result_allocator.dupe(DrawEntry, trace.draws);
    return .{ .choices = choices, .keys = keys, .skips = skips, .spans = spans, .draws = draws, .failure = trace.failure };
}

pub const ShrinkResult = struct {
    /// The shrunk consumed sequence, owned by the result allocator.
    choices: []Choice,
    /// The final best's draw log (design v0.4 D46), result-owned.
    draws: []DrawEntry,
    evaluations: usize,
    outcome: ShrinkOutcome,
};

fn filteredLen(skip: []const bool) usize {
    var n: usize = 0;
    for (skip) |s| {
        if (!s) n += 1;
    }
    return n;
}

/// Strict shortlex order on two key sequences (design §6, v2.1):
/// positions whose skip flag is set are excluded; compare the
/// filtered length first, then lexicographically. With no
/// annotations this is exactly shortlex on the value sequence.
pub fn keyShortlexLess(a_keys: []const u64, a_skip: []const bool, b_keys: []const u64, b_skip: []const bool) bool {
    const la = filteredLen(a_skip);
    const lb = filteredLen(b_skip);
    if (la != lb) return la < lb;
    var ia: usize = 0;
    var ib: usize = 0;
    while (true) {
        while (ia < a_keys.len and a_skip[ia]) ia += 1;
        while (ib < b_keys.len and b_skip[ib]) ib += 1;
        if (ia >= a_keys.len) return false;
        if (a_keys[ia] != b_keys[ib]) return a_keys[ia] < b_keys[ib];
        ia += 1;
        ib += 1;
    }
}

fn keysEqual(a_keys: []const u64, a_skip: []const bool, b_keys: []const u64, b_skip: []const bool) bool {
    return !keyShortlexLess(a_keys, a_skip, b_keys, b_skip) and
        !keyShortlexLess(b_keys, b_skip, a_keys, a_skip);
}

fn highestPow2(v: u64) u64 {
    std.debug.assert(v > 0);
    return @as(u64, 1) << @intCast(63 - @clz(v));
}

/// Shrinks a `returned_false` failure of a plain `fn (T) bool`
/// property, starting without spans (internal convenience form).
pub fn shrink(
    result_allocator: Allocator,
    comptime T: type,
    generator: ?Generator(T),
    property: *const fn (T) bool,
    limits: Limits,
    budget: usize,
    initial: []const Choice,
    initial_keys: []const u64,
    initial_skips: []const bool,
) !ShrinkResult {
    return shrinkSpanned(result_allocator, T, generator, property, limits, budget, initial, initial_keys, initial_skips, &.{}, .{});
}

/// `shrink` with the initial sequence's span annotations (design
/// v0.3 §3.2) and the internal options (pass mask, acceptance hook).
pub fn shrinkSpanned(
    result_allocator: Allocator,
    comptime T: type,
    generator: ?Generator(T),
    property: *const fn (T) bool,
    limits: Limits,
    budget: usize,
    initial: []const Choice,
    initial_keys: []const u64,
    initial_skips: []const bool,
    initial_spans: []const Span,
    options: ShrinkOptions,
) !ShrinkResult {
    if (generator) |g| {
        const C = CustomProperty(T);
        return shrinkWith(result_allocator, T, C.Ctx, .{ .property = property, .generator = g }, C.generator, C.property, .returned_false, limits, budget, initial, initial_keys, initial_skips, initial_spans, &.{}, options);
    }
    const B = BoolProperty(T);
    return shrinkWith(result_allocator, T, B.Ctx, property, null, B.property, .returned_false, limits, budget, initial, initial_keys, initial_skips, initial_spans, &.{}, options);
}

/// The general shrinker (design §6, v0.3 §3): P(C) = "replaying C
/// fails with a Failure equal to `failure`" (D27). The runner uses
/// this form with default options; spans and the draw log are metadata
/// and never affect acceptance.
pub fn shrinkWith(
    result_allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: Ctx,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    failure: Failure,
    limits: Limits,
    budget: usize,
    initial: []const Choice,
    initial_keys: []const u64,
    initial_skips: []const bool,
    initial_spans: []const Span,
    initial_draws: []const DrawEntry,
    options: ShrinkOptions,
) !ShrinkResult {
    return shrinkWithContext(result_allocator, T, Ctx, ctx, generator, property, failure, limits, budget, initial, initial_keys, initial_skips, initial_spans, initial_draws, options);
}

/// A plain property can retain its function type through the shrinker.
pub fn shrinkWithContext(
    result_allocator: Allocator,
    comptime T: type,
    comptime Ctx: type,
    ctx: anytype,
    generator: ?GeneratorWith(Ctx, T),
    property: PropertyWith(Ctx, T),
    failure: Failure,
    limits: Limits,
    budget: usize,
    initial: []const Choice,
    initial_keys: []const u64,
    initial_skips: []const bool,
    initial_spans: []const Span,
    initial_draws: []const DrawEntry,
    options: ShrinkOptions,
) !ShrinkResult {
    const final_allocator = options.final_trace_allocator orelse result_allocator;
    if (comptime Ctx == BoolProperty(T).Ctx and gen.isReplayInteger(T)) {
        if (options.builtin_trace and options.on_accept == null and generator == null and
            property == &BoolProperty(T).property and failure == .returned_false and
            limits.max_draws >= 2 and initial.len == 2 and initial_keys.len == 2 and
            initial_skips.len == 2 and !initial_skips[0] and initial_skips[1] and
            initial_spans.len == 0 and initial_draws.len == 0)
        {
            const best: gen.IntegerReplay = .{ .choices = initial[0..2].*, .rank = initial_keys[0] };
            const canonical = gen.replayIntegerPair(T, initial[0].value, initial[1].value);
            if (std.meta.eql(best, canonical)) {
                const shrunk = shrinkInteger(T, ctx, best, budget, options.passes);
                return .{
                    .choices = try final_allocator.dupe(Choice, &shrunk.best.choices),
                    .draws = &.{},
                    .evaluations = shrunk.evaluations,
                    .outcome = shrunk.outcome,
                };
            }
        }
    }
    // A function passed by value is known at compile time.
    const bound_property = @typeInfo(@TypeOf(ctx)) == .@"fn";
    const Inner = struct {
        allocator: Allocator,
        attempt_arena: std.heap.ArenaAllocator,
        candidate: std.ArrayList(u64) = .empty,
        candidate_matches_best: bool = false,
        context: if (bound_property) void else Ctx,
        generator: ?GeneratorWith(Ctx, T),
        property: PropertyWith(Ctx, T),
        /// The original failure kind every acceptance must keep.
        failure: Failure,
        limits: Limits,
        budget: usize,
        options: ShrinkOptions,
        deferred_nested_spans: bool,
        borrowed_choices: ?[]const Choice = null,
        evaluations: usize = 0,
        /// Set when an evaluation was requested beyond the budget.
        /// Control flow uses this flag, never an error name: Zig
        /// errors are interned by name globally, so a generator could
        /// return the same error and be mistaken for budget control.
        exhausted: bool = false,
        // Both traces retain their storage. Acceptance swaps the buffers
        // so the next evaluation overwrites the previous best.
        best: Source,
        attempt_source: Source,

        const Fail = FailureTrace;
        // Both input forms are borrowed for the evaluation. The shrinker
        // retains only the trace written to the source's own arrays.
        const CandidateInput = union(enum) {
            values: []const u64,
            parts: []const []const Choice,
        };

        inline fn propertyContext(self: *const @This()) @TypeOf(ctx) {
            return if (comptime bound_property) ctx else self.context;
        }

        fn chargeEvaluation(self: *@This()) bool {
            if (self.evaluations >= self.budget) {
                self.exhausted = true;
                return false;
            }
            self.evaluations += 1;
            return true;
        }

        fn evalCandidate(self: *@This(), input: CandidateInput) !?Fail {
            if (!self.chargeEvaluation()) return null;
            return self.replayCandidate(input, false);
        }

        fn returnFalse(_: Ctx, _: *Case, _: T) anyerror!bool {
            return false;
        }

        fn replayCandidate(self: *@This(), input: CandidateInput, comptime already_failed: bool) !?Fail {
            if (!self.attempt_arena.reset(.retain_capacity)) return error.OutOfMemory;
            const aa = self.attempt_arena.allocator();
            const src = &self.attempt_source;
            switch (input) {
                .values => |values| src.resetReplayValues(values),
                .parts => |parts| src.resetReplayParts(parts),
            }
            const predicate = if (already_failed) &returnFalse else self.property;
            const result = try evaluateVerdict(T, Ctx, self.propertyContext(), self.generator, predicate, src, aa, self.limits, false);
            switch (result) {
                .fail => |candidate_failure| {
                    // P(C) is "fails with the same kind" (design v0.3
                    // §5.4, D27). Checking it here covers every
                    // acceptance path, P4's lateral move included.
                    if (!candidate_failure.eql(self.failure)) return null;
                    // The trace is borrowed until the next candidate.
                    return borrowFailure(src, candidate_failure);
                },
                else => return null,
            }
        }

        /// Tries one candidate value sequence; on acceptance the
        /// stored best is replaced by the re-recorded consumed
        /// sequence. Acceptance requires the candidate's key
        /// sequence to be strictly shortlex-smaller (design §6,
        /// v2.1). Returns whether the best changed. This is the only
        /// acceptance path of every pass except P4's lateral move
        /// (design v0.3 §3.3): P5, P6 and P1b use it unchanged.
        fn tryAccept(self: *@This(), values: []const u64, pass: ShrinkPass) !bool {
            return self.tryAcceptReplay(.{ .values = values }, pass);
        }

        fn tryAcceptReplay(self: *@This(), input: CandidateInput, pass: ShrinkPass) !bool {
            if (self.exhausted) return false;
            const f = blk: {
                if (comptime Ctx == BoolProperty(T).Ctx) {
                    if (comptime IntegerSlices(T)) |Shape| {
                        if (comptime Shape.nested) {
                            if (input == .values and input.values.len <= 4 and
                                self.limits.max_len <= source.nested_integer_scratch_max_len and self.canProjectBuiltIn())
                            {
                                if (!self.chargeEvaluation() or !self.failsShortNestedReplay(Shape, input.values)) return false;
                                // Record a failing projection without calling the property twice.
                                break :blk (try self.replayCandidate(input, true)) orelse return false;
                            }
                        }
                    }
                }
                break :blk (try self.evalCandidate(input)) orelse return false;
            };
            if (!keyShortlexLess(f.keys, f.skips, self.best.recorded_keys.items, self.best.recorded_skip.items)) return false;
            self.acceptTrace(pass, f);
            return true;
        }

        fn failsShortNestedReplay(self: *@This(), comptime Shape: type, raw: []const u64) bool {
            const bound = @as(u64, self.limits.max_len) + 1;
            const rows: usize = if (raw.len == 0) 0 else @intCast(raw[0] % bound);
            const available_length_choices = if (raw.len == 0) raw else raw[1..];
            const lengths = available_length_choices[0..@min(rows, available_length_choices.len)];
            var row_buffer: [source.nested_integer_scratch_max_len]Shape.Row = undefined;
            const projected = row_buffer[0..rows];
            var value_buffer: [source.nested_integer_scratch_max_len]Shape.Int = undefined;
            // A non-empty row needs three choices, even for one integer.
            // At most one such row fits after the outer length in this
            // prefix. Missing choices replay as zero.
            for (lengths, 0..) |length, row| {
                const count: usize = @intCast(length % bound);
                if (count == 0) continue;
                if (1 + rows + count * 2 > self.limits.max_draws or rows + count > self.limits.max_total_elements) return false;
                @memset(projected, &.{});
                @memset(value_buffer[0..count], 0);
                const at = row + 2;
                if (at + 1 < raw.len) {
                    const pair = gen.replayIntegerPair(Shape.Int, raw[at], raw[at + 1]);
                    value_buffer[0] = gen.rankToValue(Shape.Int, pair.rank);
                }
                projected[row] = value_buffer[0..count];
                return !self.propertyContext()(projected);
            }
            if (1 + rows > self.limits.max_draws or rows > self.limits.max_total_elements) return false;
            @memset(projected, &.{});
            return !self.propertyContext()(projected);
        }

        fn acceptTrace(self: *@This(), pass: ShrinkPass, f: Fail) void {
            self.notify(pass, false, f);
            std.mem.swap(Source, &self.best, &self.attempt_source);
            self.candidate_matches_best = false;
        }

        /// Reports an acceptance to the internal hook (design v0.3
        /// §3.9) before the best is replaced.
        fn notify(self: *@This(), pass: ShrinkPass, lateral: bool, f: Fail) void {
            const hook = self.options.on_accept orelse return;
            hook.call(hook.context, .{
                .pass = pass,
                .lateral = lateral,
                .before_keys = self.best.recorded_keys.items,
                .before_skips = self.best.recorded_skip.items,
                .after_keys = f.keys,
                .after_skips = f.skips,
                .failure = f.failure,
                .before_choices = self.best.recorded.items,
                .after_choices = f.choices,
            });
        }

        /// P4 acceptance (design §6, v2.1): a lateral move that keeps
        /// the generated value (key sequence equal) while rewriting
        /// the integer pair starting at `pair_start` into the
        /// full-domain class, so P3 can descend its rank. One-way:
        /// the pair must not already be in class 3, and the
        /// re-recorded pair must still be a pair in class 3.
        fn tryRatchet(self: *@This(), values: []const u64, pair_start: usize) !bool {
            if (self.exhausted) return false;
            const f = (try self.evalCandidate(.{ .values = values })) orelse return false;
            const ok = f.choices.len == self.best.recorded.items.len and
                pair_start + 1 < f.choices.len and
                f.skips[pair_start + 1] and
                f.choices[pair_start].value == 3 and
                keysEqual(f.keys, f.skips, self.best.recorded_keys.items, self.best.recorded_skip.items);
            if (!ok) return false;
            self.notify(.p4_reexpress, true, f);
            std.mem.swap(Source, &self.best, &self.attempt_source);
            self.candidate_matches_best = false;
            return true;
        }

        fn candidateWithout(self: *@This(), start: usize, end: usize) ![]u64 {
            self.candidate_matches_best = false;
            try self.candidate.ensureTotalCapacity(self.allocator, self.best.recorded.items.len - (end - start));
            self.candidate.clearRetainingCapacity();
            for ([_][]const Choice{ self.best.recorded.items[0..start], self.best.recorded.items[end..] }) |part| {
                for (part) |c| self.candidate.appendAssumeCapacity(c.value);
            }
            return self.candidate.items;
        }

        fn candidateValues(self: *@This()) ![]u64 {
            if (!self.candidate_matches_best) {
                const end = self.best.recorded.items.len;
                _ = try self.candidateWithout(end, end);
                self.candidate_matches_best = true;
            }
            return self.candidate.items;
        }

        /// Deletes the chunk [i, i + size) at every start position,
        /// rescanning the new sequence at the same size after each
        /// acceptance (design §6).
        fn chunkSize(self: *@This(), size: usize, pass: ShrinkPass) !bool {
            if (comptime Ctx == BoolProperty(T).Ctx and @typeInfo(T) == .array) {
                const arr = @typeInfo(T).array;
                if (comptime arr.len > 0 and arr.len <= std.math.maxInt(usize) / 2 and gen.isReplayInteger(arr.child)) {
                    if (self.generator == null and self.property == &BoolProperty(T).property and
                        self.failure == .returned_false and self.limits.max_total_elements >= arr.len and
                        self.limits.max_draws >= arr.len * 2 and self.hasIntegerPairs(arr.len))
                    {
                        return self.chunkIntegerArray(size, pass);
                    }
                }
            }
            var changed_any = false;
            rescan: while (!self.exhausted and size <= self.best.recorded.items.len) {
                const candidate = try self.candidateWithout(0, size);
                for (self.best.recorded.items[0..candidate.len], 0..) |choice, i| {
                    if (try self.tryAccept(candidate, pass)) {
                        changed_any = true;
                        continue :rescan;
                    }
                    if (self.exhausted) break :rescan;
                    // Moving the deleted window right restores only this
                    // entry. The suffix is already in its new position.
                    candidate[i] = choice.value;
                }
                if (try self.tryAccept(candidate, pass)) {
                    changed_any = true;
                    continue :rescan;
                }
                break;
            }
            return changed_any;
        }

        fn hasIntegerPairs(self: *const @This(), count: usize) bool {
            const skips = self.best.recorded_skip.items;
            const len = count * 2;
            if (self.best.recorded.items.len != len or self.best.recorded_keys.items.len != len or skips.len != len) return false;
            for (0..count) |i| {
                if (skips[i * 2] or !skips[i * 2 + 1]) return false;
            }
            return true;
        }

        fn firstDifferentRank(self: *const @This(), start: usize) usize {
            const before = self.best.recorded_keys.items;
            const after = self.attempt_source.recorded_keys.items;
            var i = start;
            while (i < before.len and before[i] == after[i]) : (i += 2) {}
            return i;
        }

        /// For a built-in integer array and a property without draws,
        /// moving the deletion window changes at most one integer pair.
        /// The property still runs once at every original start position.
        fn chunkIntegerArray(self: *@This(), size: usize, pass: ShrinkPass) !bool {
            const Int = @typeInfo(T).array.child;
            var changed = false;
            rescan: while (!self.exhausted and size <= self.best.recorded.items.len) {
                const candidate = try self.candidateWithout(0, size);
                const src = &self.attempt_source;
                src.resetReplayValues(candidate);
                if (!self.chargeEvaluation()) break;
                var state: source.GenState = undefined;
                var gctx = source.genContextForTest(&state, src, self.allocator, self.limits);
                var value = try gen.generate(T, &gctx);
                var difference = self.firstDifferentRank(0);
                for (0..candidate.len + 1) |i| {
                    if (i != 0) {
                        if (!self.chargeEvaluation()) break :rescan;
                        const raw_pos = i - 1;
                        const raw = self.best.recorded.items[raw_pos].value;
                        if (candidate[raw_pos] != raw) {
                            candidate[raw_pos] = raw;
                            const pair = raw_pos & ~@as(usize, 1);
                            const previous = src.recorded_keys.items[pair];
                            value[pair / 2] = gen.updateReplayInteger(Int, src, candidate, pair);
                            if (difference >= pair and previous != src.recorded_keys.items[pair]) {
                                difference = self.firstDifferentRank(pair);
                            }
                        }
                    }
                    if (!self.propertyContext()(value) and difference < src.recorded_keys.items.len and
                        src.recorded_keys.items[difference] < self.best.recorded_keys.items[difference])
                    {
                        self.acceptTrace(pass, borrowFailure(src, .returned_false));
                        changed = true;
                        continue :rescan;
                    }
                }
                break;
            }
            return changed;
        }

        /// P1: chunk deletion. Chunk sizes start at half of the
        /// largest power of two ≤ len and halve down to 1 (design §6).
        fn passChunks(self: *@This()) !bool {
            var changed_any = false;
            if (self.best.recorded.items.len == 0) return false;
            var chunk: usize = @intCast(@max(1, highestPow2(@intCast(self.best.recorded.items.len)) / 2));
            while (true) {
                if (self.exhausted) break;
                if (try self.chunkSize(chunk, .p1_chunks)) changed_any = true;
                if (chunk == 1) break;
                chunk /= 2;
            }
            return changed_any;
        }

        /// P1b, the expensive pass (design v0.3 §3.2 item 4, D17):
        /// chunk deletion with the non-power-of-two sizes {3, 5, 6, 7}
        /// not above len, largest first like P1. Runs only when a
        /// round changed nothing.
        fn passChunksExtra(self: *@This()) !bool {
            var changed_any = false;
            for ([_]usize{ 7, 6, 5, 3 }) |size| {
                if (self.exhausted) break;
                if (size > self.best.recorded.items.len) continue;
                if (try self.chunkSize(size, .p1b_chunks)) changed_any = true;
            }
            return changed_any;
        }

        /// P2: zero each non-zero element in turn.
        fn passZero(self: *@This()) !bool {
            var changed_any = false;
            var i: usize = 0;
            while (i < self.best.recorded.items.len) : (i += 1) {
                if (self.exhausted) break;
                if (self.best.recorded.items[i].value == 0) continue;
                if (try self.tryEditChoice(i, 0, .p2_zero)) changed_any = true;
            }
            return changed_any;
        }

        /// P3: for each element, greedily subtract powers of two,
        /// restarting the delta scan after every acceptance.
        fn passDecrease(self: *@This()) !bool {
            var changed_any = false;
            var i: usize = 0;
            while (i < self.best.recorded.items.len) {
                if (self.exhausted) break;
                if (self.best.recorded.items[i].value == 0) {
                    i += 1;
                    continue;
                }
                if (comptime Ctx == BoolProperty(T).Ctx) {
                    if (comptime IntegerSlices(T)) |Shape| {
                        const count = if (Shape.nested) 4 else 3;
                        if (i == count - 1 and self.best.recorded.items.len == count and
                            self.best.recorded_skip.items[i] and self.canProjectBuiltIn())
                        {
                            const boundary = self.best.recorded.items[i - 1].value == 1;
                            if (if (boundary) self.decreaseSingleton(Shape, i, true) else self.decreaseSingleton(Shape, i, false)) {
                                changed_any = true;
                            }
                            i += 1;
                            continue;
                        }
                    }
                }
                var improved = true;
                while (improved and i < self.best.recorded.items.len and self.best.recorded.items[i].value != 0) {
                    improved = false;
                    var delta = highestPow2(self.best.recorded.items[i].value);
                    while (true) {
                        if (self.exhausted) break;
                        if (try self.tryEditChoice(i, self.best.recorded.items[i].value - delta, .p3_decrease)) {
                            changed_any = true;
                            improved = true;
                            break;
                        }
                        if (delta == 1) break;
                        delta /= 2;
                    }
                }
                i += 1;
            }
            return changed_any;
        }

        fn decreaseSingleton(self: *@This(), comptime Shape: type, pos: usize, comptime boundary: bool) bool {
            var changed = false;
            while (self.best.recorded.items[pos].value != 0) {
                const value = self.best.recorded.items[pos].value;
                var delta = highestPow2(value);
                while (delta != 0) : (delta >>= 1) {
                    if (!self.chargeEvaluation()) return changed;
                    const raw = value - delta;
                    const rank = if (boundary) gen.integerBoundaryRank(Shape.Int, raw) else raw;
                    if (!self.testSingletonInteger(Shape, rank)) {
                        self.best.recorded.items[pos].value = raw;
                        self.best.recorded_keys.items[pos - 1 ..][0..2].* = .{ rank, raw };
                        self.candidate_matches_best = false;
                        changed = true;
                        break;
                    }
                } else return changed;
            }
            return changed;
        }

        inline fn testSingletonInteger(self: *@This(), comptime Shape: type, rank: u64) bool {
            var item: [1]Shape.Int = .{gen.rankToValue(Shape.Int, rank)};
            if (comptime Shape.nested) {
                var row: [1]Shape.Row = .{&item};
                return self.propertyContext()(&row);
            }
            return self.propertyContext()(&item);
        }

        fn canProjectBuiltIn(self: *const @This()) bool {
            if (comptime Ctx != BoolProperty(T).Ctx) return false;
            return self.options.builtin_trace and self.options.on_accept == null and self.generator == null and
                self.property == &BoolProperty(T).property and self.failure == .returned_false;
        }

        fn tryEditChoice(self: *@This(), pos: usize, value: u64, pass: ShrinkPass) !bool {
            if (comptime Ctx == BoolProperty(T).Ctx) {
                if (comptime IntegerSlices(T)) |Shape| {
                    if (self.canProjectBuiltIn()) {
                        const skips = self.best.recorded_skip.items;
                        const pair = if (skips[pos]) pos - 1 else pos;
                        if (pair + 1 < skips.len and skips[pair + 1]) {
                            return self.tryEditSliceInteger(Shape, pair, pos, value);
                        }
                    }
                }
            }
            const candidate = try self.candidateValues();
            const old = candidate[pos];
            defer candidate[pos] = old;
            candidate[pos] = value;
            return self.tryAccept(candidate, pass);
        }

        const SliceChange = union(enum) {
            remove: struct { span: Span, row: bool },
            edit: struct { pos: usize, rank: u64 },
        };

        fn testIntegerSlices(self: *@This(), comptime Shape: type, change: SliceChange, cached: anytype, removal_offset: usize, row_number: usize, work: anytype) !bool {
            const choices = self.best.recorded.items;
            const removal = if (change == .remove) change.remove.span else null;
            const removed = if (removal) |span| span.end - span.start else 0;
            const rows_after = if (Shape.nested)
                @as(usize, @intCast(choices[0].value)) - @intFromBool(change == .remove and change.remove.row)
            else
                0;
            const value_count = (choices.len - removed - 1 - rows_after) / 2;
            if (comptime @TypeOf(work) != @TypeOf(null)) {
                const values = work.values[0..value_count];
                const rows = work.rows[0..rows_after];
                const row_removed = change.remove.row;
                const count = cached.len - value_count;
                @memcpy(values[0..removal_offset], cached[0..removal_offset]);
                @memcpy(values[removal_offset..], cached[removal_offset + count ..]);
                var offset = describeIntegerRows(Shape, rows[0..row_number], values, work.lengths[0..row_number]);
                const following = row_number + @intFromBool(!row_removed);
                if (!row_removed) {
                    const len = work.lengths[row_number] - 1;
                    rows[row_number] = values[offset..][0..len];
                    offset += len;
                }
                _ = describeIntegerRows(Shape, rows[following..], values[offset..], work.lengths[row_number + 1 ..]);
                return self.propertyContext()(rows);
            }
            // Projected candidates often become small after element
            // deletion. Each callback receives fresh values and row slices.
            var value_buffer: [if (Shape.nested) 96 else 32]Shape.Int = undefined;
            var row_buffer: [if (Shape.nested) 32 else 0]Shape.Row = undefined;
            if (value_count <= value_buffer.len and rows_after <= row_buffer.len) {
                return self.propertyContext()(self.materializeIntegerSlices(Shape, change, value_buffer[0..value_count], row_buffer[0..rows_after], cached, removal_offset));
            }
            if (!self.attempt_arena.reset(.retain_capacity)) return error.OutOfMemory;
            const arena = self.attempt_arena.allocator();
            const values = try arena.alloc(Shape.Int, value_count);
            const rows = try arena.alloc(Shape.Row, rows_after);
            return self.propertyContext()(self.materializeIntegerSlices(Shape, change, values, rows, cached, removal_offset));
        }

        inline fn describeIntegerRows(comptime Shape: type, rows: []Shape.Row, values: []Shape.Int, lengths: []const usize) usize {
            var offset: usize = 0;
            for (rows, lengths[0..rows.len]) |*row, len| {
                row.* = values[offset..][0..len];
                offset += len;
            }
            return offset;
        }

        fn materializeIntegerSlices(self: *const @This(), comptime Shape: type, change: SliceChange, values: []Shape.Int, rows: []Shape.Row, cached: anytype, removal_offset: usize) T {
            const choices = self.best.recorded.items;
            const keys = self.best.recorded_keys.items;
            const removal = if (change == .remove) change.remove.span else null;
            if (comptime @TypeOf(cached) != @TypeOf(null)) {
                const items = cached;
                const removed = items.len - values.len;
                @memcpy(values[0..removal_offset], items[0..removal_offset]);
                @memcpy(values[removal_offset..], items[removal_offset + removed ..]);
            }
            if (comptime !Shape.nested) {
                if (comptime @TypeOf(cached) == @TypeOf(null)) _ = materializeRanks(Shape.Int, values, keys, 1, choices.len, removal);
                if (change == .edit) values[(change.edit.pos - 1) / 2] = gen.rankToValue(Shape.Int, change.edit.rank);
                return values;
            }
            var at: usize = 1;
            var offset: usize = 0;
            var row: usize = 0;
            while (at < choices.len) {
                const end = at + 1 + 2 * @as(usize, @intCast(choices[at].value));
                if (change != .remove or !change.remove.row or at != change.remove.span.start) {
                    const len = if (comptime @TypeOf(cached) != @TypeOf(null))
                        (end - at - 1) / 2 - @intFromBool(removal.?.start > at and removal.?.start < end)
                    else
                        materializeRanks(Shape.Int, values[offset..], keys, at + 1, end, removal);
                    rows[row] = values[offset..][0..len];
                    if (change == .edit and change.edit.pos >= at + 1 and change.edit.pos < end) {
                        values[offset + (change.edit.pos - at - 1) / 2] = gen.rankToValue(Shape.Int, change.edit.rank);
                    }
                    offset += len;
                    row += 1;
                }
                at = end;
            }
            return rows;
        }

        fn tryEditSliceInteger(self: *@This(), comptime Shape: type, pair: usize, pos: usize, value: u64) !bool {
            const current = self.best.recorded.items[pair..][0..2];
            const replay = gen.replayIntegerPair(Shape.Int, if (pos == pair) value else current[0].value, if (pos == pair) current[1].value else value);
            return self.tryProjectSliceInteger(Shape, pair, replay, false);
        }

        fn tryProjectSliceInteger(self: *@This(), comptime Shape: type, pair: usize, replay: gen.IntegerReplay, comptime lateral: bool) !bool {
            if (!self.chargeEvaluation()) return false;
            if (self.best.recorded.items.len == (if (Shape.nested) @as(usize, 4) else 3)) {
                // A trace this short can contain a pair only when
                // the shape is one integer (in one row if nested).
                if (self.testSingletonInteger(Shape, replay.rank)) return false;
            } else {
                if (try self.testIntegerSlices(Shape, .{ .edit = .{
                    .pos = pair,
                    .rank = replay.rank,
                } }, null, 0, 0, null)) return false;
            }
            const before = self.best.recorded_keys.items[pair];
            const acceptable = if (lateral) replay.rank == before else replay.rank < before;
            if (!acceptable) return false;
            self.best.recorded.items[pair..][0..2].* = replay.choices;
            self.best.recorded_keys.items[pair..][0..2].* = .{ replay.rank, replay.choices[1].value };
            self.candidate_matches_best = false;
            return true;
        }

        /// P4: re-expression (design §6, v2.1). An integer pair is a
        /// non-skip position immediately followed by a skip position
        /// (the annotation layout of §4.1). For each pair not already
        /// in the full-domain class, try rewriting it as
        /// (class 3, current rank): the generated value is unchanged,
        /// but its rank becomes reachable by P3 descent.
        fn passReexpress(self: *@This()) !bool {
            var changed_any = false;
            var i: usize = 0;
            while (i + 1 < self.best.recorded.items.len) : (i += 1) {
                if (self.exhausted) break;
                if (self.best.recorded_skip.items[i] or !self.best.recorded_skip.items[i + 1]) continue;
                if (self.best.recorded.items[i].value == 3) continue;
                if (comptime Ctx == BoolProperty(T).Ctx) {
                    if (comptime IntegerSlices(T)) |Shape| {
                        if (self.canProjectBuiltIn()) {
                            const replay = gen.replayIntegerPair(Shape.Int, 3, self.best.recorded_keys.items[i]);
                            if (try self.tryProjectSliceInteger(Shape, i, replay, true)) changed_any = true;
                            continue;
                        }
                    }
                }
                const candidate = try self.candidateValues();
                const original = candidate[i..][0..2].*;
                defer candidate[i..][0..2].* = original;
                candidate[i] = 3;
                candidate[i + 1] = self.best.recorded_keys.items[i];
                if (try self.tryRatchet(candidate, i)) changed_any = true;
            }
            return changed_any;
        }

        /// P6: subtree promotion (design v0.3 §3.2 item 3, D20). For
        /// each occurrence span X (pre-order) and each nearest
        /// same-type occurrence Y inside X (no same-type occurrence
        /// between them), try `values[0..X.start] ++ values[Y] ++
        /// values[X.end..]`. One level per acceptance; after an
        /// acceptance the same X position is retried against the new
        /// best (the prefix before X.start is unchanged, so the span
        /// index of X is too).
        fn passPromote(self: *@This()) !bool {
            // Built-in integer slices record element spans, so there
            // is no same-type occurrence for this pass to promote.
            if (comptime IntegerSlices(T) != null and Ctx == BoolProperty(T).Ctx) {
                if (self.canProjectBuiltIn()) return false;
            }
            var changed_any = false;
            var i: usize = 0;
            while (i < self.best.recorded_spans.items.len) {
                if (self.exhausted) break;
                const x = self.best.recorded_spans.items[i];
                const x_id = switch (x.info) {
                    .occurrence => |o| o.type_id,
                    .element => {
                        i += 1;
                        continue;
                    },
                };
                var accepted = false;
                // Positions below `inside_until` belong to a nearest Y
                // already tried; deeper same-type occurrences there
                // are not nearest to X.
                var inside_until: usize = 0;
                var j = i + 1;
                while (j < self.best.recorded_spans.items.len and self.best.recorded_spans.items[j].start < x.end) : (j += 1) {
                    if (self.exhausted) break;
                    const y = self.best.recorded_spans.items[j];
                    if (y.start < inside_until) continue;
                    const y_id = switch (y.info) {
                        .occurrence => |o| o.type_id,
                        .element => continue,
                    };
                    if (y_id != x_id or y.end > x.end) continue;
                    inside_until = y.end;
                    if (y.end - y.start == x.end - x.start) continue; // same extent: no change
                    const best = self.best.recorded.items;
                    const parts = [_][]const Choice{ best[0..x.start], best[y.start..y.end], best[x.end..] };
                    if (try self.tryAcceptReplay(.{ .parts = &parts }, .p6_promote)) {
                        changed_any = true;
                        accepted = true;
                        break;
                    }
                }
                if (!accepted) i += 1;
            }
            return changed_any;
        }

        /// Removing a whole element from a built-in integer slice keeps
        /// every remaining draw bound and rank the same. Rebuild the
        /// mutable input from those ranks and project the trace only on
        /// acceptance. Each candidate still invokes the property.
        fn tryDeleteIntegerSlice(self: *@This(), comptime Shape: type, index: usize, parent: ?usize, cached: anytype, removal_offset: usize, row_number: usize, work: anytype) !bool {
            if (!self.chargeEvaluation()) return false;
            const deletion = self.best.recorded_spans.items[index];
            const length_pos = deletion.info.element.length_pos;
            const removing_row = Shape.nested and parent == null;
            const removed = deletion.end - deletion.start;
            if (try self.testIntegerSlices(Shape, .{ .remove = .{
                .span = deletion,
                .row = removing_row,
            } }, if (comptime @TypeOf(cached) == @TypeOf(null)) null else cached.*, removal_offset, row_number, work)) return false;

            if (comptime @TypeOf(work) != @TypeOf(null)) {
                if (removing_row) {
                    const lengths = work.lengths[0..@intCast(self.best.recorded.items[0].value)];
                    std.mem.copyForwards(usize, lengths[row_number .. lengths.len - 1], lengths[row_number + 1 ..]);
                } else {
                    work.lengths[row_number] -= 1;
                }
            }

            if (comptime @TypeOf(cached) != @TypeOf(null)) {
                const items = cached.*;
                const count = removed / 2;
                std.mem.copyForwards(Shape.Int, items[removal_offset .. items.len - count], items[removal_offset + count ..]);
                cached.* = items[0 .. items.len - count];
            }

            // An integer consumes a key, and so does a row's length.
            // Deleting either strictly shortens the filtered key list.
            const best = &self.best;
            const removed_spans = if (removing_row)
                1 + @as(usize, @intCast(best.recorded.items[deletion.start].value))
            else
                1;
            const spans = &best.recorded_spans;
            best.recorded.items[length_pos].value -= 1;
            best.recorded_keys.items[length_pos] -= 1;
            if (parent) |row| spans.items[row].end -= removed;
            if (deletion.end == best.recorded.items.len) {
                // A suffix deletion leaves all surviving offsets intact.
                best.recorded.items.len = deletion.start;
                best.recorded_keys.items.len = deletion.start;
                best.recorded_skip.items.len = deletion.start;
                spans.items.len = index;
            } else {
                best.recorded.replaceRangeAssumeCapacity(deletion.start, removed, &.{});
                best.recorded_keys.replaceRangeAssumeCapacity(deletion.start, removed, &.{});
                best.recorded_skip.replaceRangeAssumeCapacity(deletion.start, removed, &.{});
                spans.replaceRangeAssumeCapacity(index, removed_spans, &.{});
                for (spans.items[index..]) |*span| {
                    span.start -= removed;
                    span.end -= removed;
                    if (span.info.element.length_pos >= deletion.end) span.info.element.length_pos -= removed;
                }
            }
            self.candidate_matches_best = false;
            return true;
        }

        fn tryDeleteElement(self: *@This(), lp: usize, sp: Span) !bool {
            const best = self.best.recorded.items;
            const shorter = [_]Choice{.{ .bound = best[lp].bound, .value = best[lp].value - 1 }};
            const parts = if (lp < sp.start)
                [_][]const Choice{ best[0..lp], &shorter, best[lp + 1 .. sp.start], best[sp.end..] }
            else
                [_][]const Choice{ best[0..sp.start], &.{}, &.{}, best[sp.end..] };
            return self.tryAcceptReplay(.{ .parts = &parts }, .p5_delete);
        }

        /// P5: element deletion paired with the length draw (design
        /// v0.3 §3.2 item 2, D19). For each slice (by ascending length
        /// draw position ℓ) with length v ≥ 1, try each element span
        /// [s, e) from the last to the first: set position ℓ to v − 1
        /// and remove [s, e). After an acceptance the same slice is
        /// rescanned from its last element with the new best's spans
        /// (the prefix up to ℓ is unchanged, so ℓ still names it).
        fn passDelete(self: *@This()) !bool {
            if (comptime Ctx == BoolProperty(T).Ctx) {
                if (comptime IntegerSlices(T)) |Shape| {
                    if (self.canProjectBuiltIn()) return self.passDeleteIntegerSlices(Shape);
                }
            }
            var changed_any = false;
            var next_pos: usize = 0;
            outer: while (true) {
                if (self.exhausted) break;
                var found: ?usize = null;
                for (self.best.recorded_spans.items) |sp| switch (sp.info) {
                    .element => |el| if (el.length_pos >= next_pos and (found == null or el.length_pos < found.?)) {
                        found = el.length_pos;
                    },
                    .occurrence => {},
                };
                const lp = found orelse break;
                next_pos = lp + 1;
                var cursor = self.best.recorded_spans.items.len;
                while (cursor > 0) {
                    if (self.exhausted) break :outer;
                    if (lp >= self.best.recorded.items.len or self.best.recorded.items[lp].value == 0) break;
                    cursor -= 1;
                    const sp = self.best.recorded_spans.items[cursor];
                    switch (sp.info) {
                        .element => |el| if (el.length_pos != lp) continue,
                        .occurrence => continue,
                    }
                    if (try self.tryDeleteElement(lp, sp)) {
                        changed_any = true;
                        cursor = self.best.recorded_spans.items.len;
                    }
                }
            }
            return changed_any;
        }

        inline fn bestChoices(self: *const @This()) []const Choice {
            if (comptime nestedIntegerScratchSize(T, 0, 1) > 0) {
                if (self.borrowed_choices) |choices| return choices;
            }
            return self.best.recorded.items;
        }

        fn ownBorrowedChoices(self: *@This(), rows: usize) !void {
            const choices = self.borrowed_choices orelse return;
            const best = &self.best;
            const owned = try best.allocator.dupe(Choice, choices);
            owned[0].value = rows;
            best.recorded = .fromOwnedSlice(owned);
            best.record_capacity = @min(owned.len, best.recorded_keys.capacity, best.recorded_skip.capacity);
            self.borrowed_choices = null;
        }

        fn materializeNestedSpans(self: *@This()) !void {
            const best = &self.best;
            const choices = best.recorded.items;
            const rows: usize = @intCast(choices[0].value);
            const items = (choices.len - 1 - rows) / 2;
            const spans = try best.recorded_spans.addManyAsSlice(best.allocator, rows + items);
            var pos: usize = 1;
            var written: usize = 0;
            for (0..rows) |_| {
                const len: usize = @intCast(choices[pos].value);
                const end = pos + 1 + 2 * len;
                spans[written] = .{ .start = pos, .end = end, .info = .{ .element = .{ .length_pos = 0 } } };
                written += 1;
                for (0..len) |i| {
                    const start = pos + 1 + 2 * i;
                    spans[written] = .{ .start = start, .end = start + 2, .info = .{ .element = .{ .length_pos = pos } } };
                    written += 1;
                }
                pos = end;
            }
            self.deferred_nested_spans = false;
        }

        fn passDeleteIntegerSlices(self: *@This(), comptime Shape: type) !bool {
            const choices = self.bestChoices();
            const row_count = if (Shape.nested) @as(usize, @intCast(choices[0].value)) else 0;
            const item_count = (choices.len - 1 - row_count) / 2;
            const cache_capacity = if (Shape.nested and @sizeOf(Shape.Int) <= 4) 576 else 256;
            if (item_count >= (if (Shape.nested) 16 else 64) and item_count <= cache_capacity and self.budget - self.evaluations >= 8) {
                return self.passDeleteWithDecodedValues(Shape, cache_capacity, row_count, item_count);
            }
            return self.walkIntegerSliceDeletions(Shape, row_count, null, null);
        }

        fn passDeleteWithDecodedValues(self: *@This(), comptime Shape: type, comptime capacity: usize, row_count: usize, item_count: usize) !bool {
            var cache_buffer: [capacity]Shape.Int = undefined;
            // Keep the decoded values separate from the property input,
            // which may overwrite both elements and row descriptors.
            var items = cache_buffer[0..item_count];
            if (comptime Shape.nested) reuse: {
                // Deletion candidates only get smaller. Refill the same
                // buffers for each property call throughout this pass.
                if (!self.attempt_arena.reset(.retain_capacity)) break :reuse;
                const arena = self.attempt_arena.allocator();
                const values = arena.alloc(Shape.Int, item_count) catch break :reuse;
                const rows = arena.alloc(Shape.Row, row_count) catch break :reuse;
                const lengths = arena.alloc(usize, row_count) catch break :reuse;
                const choices = self.bestChoices();
                const keys = self.best.recorded_keys.items;
                var pos: usize = 1;
                var offset: usize = 0;
                for (lengths) |*length| {
                    const len: usize = @intCast(choices[pos].value);
                    length.* = len;
                    const row_values = items[offset..][0..len];
                    const row_keys = keys[pos + 1 ..][0 .. 2 * len];
                    for (row_values, 0..) |*item, i| {
                        item.* = gen.rankToValue(Shape.Int, row_keys[2 * i]);
                    }
                    pos += 1 + 2 * len;
                    offset += len;
                }
                return self.walkIntegerSliceDeletions(Shape, row_count, &items, .{ .values = values, .rows = rows, .lengths = lengths });
            }
            var at: usize = 0;
            const keys = self.best.recorded_keys.items;
            const skips = self.best.recorded_skip.items;
            for (0..skips.len - 1) |i| {
                if (!skips[i] and skips[i + 1]) {
                    items[at] = gen.rankToValue(Shape.Int, keys[i]);
                    at += 1;
                }
            }
            return self.walkIntegerSliceDeletions(Shape, row_count, &items, null);
        }

        /// Accepted deletions of the last row only shorten the trace.
        /// Test successive suffixes and update the trace once after
        /// that run. A rejected last row is already accounted for
        /// when the ordinary reverse walk resumes.
        fn deleteIntegerRowSuffix(self: *@This(), comptime Shape: type, row_count: usize, cached: *[]Shape.Int, work: anytype) !struct { usize, usize, bool } {
            var rows_left = row_count;
            var span_count = if (self.deferred_nested_spans) row_count + cached.*.len else self.best.recorded_spans.items.len;
            var choice_count = self.bestChoices().len;
            var value_count = cached.*.len;
            var cursor = span_count;
            var row_number = row_count;
            while (rows_left != 0) {
                if (!self.chargeEvaluation()) break;
                const last = rows_left - 1;
                const removed = work.lengths[last];
                const keep = value_count - removed;
                const rows = work.rows[0..last];
                const values = work.values[0..keep];
                @memcpy(values, cached.*[0..keep]);
                _ = describeIntegerRows(Shape, rows, values, work.lengths[0..last]);
                cursor = span_count - removed - 1;
                row_number = last;
                if (self.propertyContext()(rows)) break;
                span_count = cursor;
                choice_count -= 1 + 2 * removed;
                value_count = keep;
                rows_left = last;
            }
            const changed = rows_left != row_count;
            if (changed) {
                const best = &self.best;
                if (self.borrowed_choices) |choices| {
                    self.borrowed_choices = choices[0..choice_count];
                } else {
                    best.recorded.items[0].value = rows_left;
                    best.recorded.items.len = choice_count;
                }
                best.recorded_keys.items[0] = rows_left;
                best.recorded_keys.items.len = choice_count;
                best.recorded_skip.items.len = choice_count;
                if (!self.deferred_nested_spans) best.recorded_spans.items.len = span_count;
                cached.* = cached.*[0..value_count];
                self.candidate_matches_best = false;
            }
            try self.ownBorrowedChoices(rows_left);
            return .{ cursor, row_number, changed };
        }

        fn walkIntegerSliceDeletions(self: *@This(), comptime Shape: type, row_count: usize, cached: anytype, work: anytype) !bool {
            const use_cache = @TypeOf(cached) != @TypeOf(null);
            var changed = false;
            var cursor = self.best.recorded_spans.items.len;
            var row_number: usize = row_count;
            if (comptime @TypeOf(work) != @TypeOf(null)) {
                if (!self.exhausted) cursor, row_number, changed = try self.deleteIntegerRowSuffix(Shape, row_count, cached, work);
            }
            if (Shape.nested and self.borrowed_choices != null) {
                try self.ownBorrowedChoices(@intCast(self.bestChoices()[0].value));
            }
            // The suffix walk only needs lengths and values. Create spans
            // for the surviving trace before testing the other deletions.
            if (Shape.nested and self.deferred_nested_spans) {
                if (self.exhausted) return changed;
                try self.materializeNestedSpans();
                if (comptime @TypeOf(work) == @TypeOf(null)) cursor = self.best.recorded_spans.items.len;
            }
            while (cursor > 0 and !self.exhausted) {
                cursor -= 1;
                if (comptime Shape.nested) {
                    const length_pos = self.best.recorded_spans.items[cursor].info.element.length_pos;
                    if (length_pos != 0) {
                        // The last element gives the length draw for the whole row.
                        cursor -= @intCast(self.best.recorded.items[length_pos].value);
                    }
                    if (use_cache) row_number -= 1;
                }
                if (try self.tryDeleteIntegerSlice(Shape, cursor, null, cached, if (use_cache) cursor - row_number else 0, row_number, work)) {
                    changed = true;
                    cursor = self.best.recorded_spans.items.len;
                    if (Shape.nested and use_cache) row_number = @intCast(self.best.recorded.items[0].value);
                }
            }
            if (comptime !Shape.nested) return changed;
            if (comptime @TypeOf(work) != @TypeOf(null)) {
                if (self.best.recorded.items[0].value == 1 and cached.*.len <= 64) {
                    return self.deleteSingleCachedRowElements(Shape, cached, work.values) or changed;
                }
            }

            // Each row span is immediately followed by its integer
            // spans. After a deletion, restart within the same row.
            var row: usize = 0;
            row_number = 0;
            while (row < self.best.recorded_spans.items.len and !self.exhausted) {
                const length_pos = self.best.recorded_spans.items[row].start;
                const first = row + 1;
                var end = first + @as(usize, @intCast(self.best.recorded.items[length_pos].value));
                cursor = end;
                while (cursor > first and !self.exhausted) {
                    cursor -= 1;
                    if (try self.tryDeleteIntegerSlice(Shape, cursor, row, cached, if (use_cache) cursor - row_number - 1 else 0, row_number, work)) {
                        changed = true;
                        end -= 1;
                        cursor = end;
                    }
                }
                row = end;
                if (use_cache) row_number += 1;
            }
            return changed;
        }

        fn deleteSingleCachedRowElements(self: *@This(), comptime Shape: type, cached: *[]Shape.Int, scratch_values: []Shape.Int) bool {
            const initial_count = cached.*.len;
            if (initial_count == 0 or self.exhausted) return false;
            const initial_mask = @as(u64, std.math.maxInt(u64)) >> @as(u6, @intCast(64 - initial_count));
            // Keep original pair positions until the row scan is done.
            // The mutable callback input is rebuilt for each candidate.
            var surviving = initial_mask;
            var pending = surviving;
            var index = initial_count;
            while (pending != 0 and self.chargeEvaluation()) {
                const bit = @as(u64, 1) << @as(u6, @intCast(63 - @clz(pending)));
                index -= 1;
                const source_values = cached.*;
                const values = scratch_values[0 .. source_values.len - 1];
                if (values.len <= 8) {
                    for (values, 0..) |*target, i| {
                        target.* = source_values[i + @intFromBool(i >= index)];
                    }
                } else {
                    @memcpy(values[0..index], source_values[0..index]);
                    @memcpy(values[index..], source_values[index + 1 ..]);
                }
                var rows: [1]Shape.Row = .{values};
                if (self.propertyContext()(&rows)) {
                    pending ^= bit;
                } else {
                    std.mem.copyForwards(Shape.Int, source_values[index .. source_values.len - 1], source_values[index + 1 ..]);
                    cached.* = source_values[0 .. source_values.len - 1];
                    surviving ^= bit;
                    pending = surviving;
                    index = cached.*.len;
                }
            }
            if (surviving == initial_mask) return false;

            const best = &self.best;
            var write: usize = 2;
            while (surviving != 0) {
                const read = 2 + 2 * @as(usize, @ctz(surviving));
                best.recorded.items[write..][0..2].* = best.recorded.items[read..][0..2].*;
                best.recorded_keys.items[write..][0..2].* = best.recorded_keys.items[read..][0..2].*;
                surviving &= surviving - 1;
                write += 2;
            }
            best.recorded.items[1].value = cached.*.len;
            best.recorded_keys.items[1] = cached.*.len;
            best.recorded.items.len = write;
            best.recorded_keys.items.len = write;
            best.recorded_skip.items.len = write;
            // In one row, the surviving span slots are already consecutive.
            best.recorded_spans.items[0].end = write;
            best.recorded_spans.items.len = 1 + cached.*.len;
            self.candidate_matches_best = false;
            return true;
        }

        /// One round (design v0.3 §3.2 item 5, D22): P6 → P5 → P1 →
        /// P4 → P2 → P3; P1b only when that changed nothing and budget
        /// remains. Masked-off passes are skipped (ablation only).
        fn round(self: *@This()) !bool {
            var changed = false;
            const m = self.options.passes;
            if (m.p6 and try self.passPromote()) changed = true;
            if (m.p5 and try self.passDelete()) changed = true;
            if (m.p1 and try self.passChunks()) changed = true;
            if (m.p4 and try self.passReexpress()) changed = true;
            if (m.p2 and try self.passZero()) changed = true;
            if (m.p3 and try self.passDecrease()) changed = true;
            if (!changed and !self.exhausted and m.p1b) {
                if (try self.passChunksExtra()) changed = true;
            }
            return changed;
        }
    };

    var trace_buffer: [nestedIntegerScratchSize(T, 2048, 8 * 1024)]u8 align(@alignOf(Span)) = undefined;
    var trace_storage: source.TraceStorage = .{ .fixed = .init(&trace_buffer), .backing = result_allocator };
    const scratch = trace_storage.allocator();
    var attempt_buffer: [nestedIntegerScratchSize(T, 0, 4096)]u8 align(@alignOf(Span)) = undefined;
    var attempt_storage: source.TraceStorage = .{ .fixed = .init(&attempt_buffer), .backing = result_allocator };
    var inner = Inner{
        .allocator = scratch,
        .attempt_arena = .init(if (attempt_buffer.len != 0 and limits.max_len <= source.nested_integer_scratch_max_len) attempt_storage.allocator() else result_allocator),
        .context = if (bound_property) {} else ctx,
        .generator = generator,
        .property = property,
        .failure = failure,
        .limits = limits,
        .budget = budget,
        .options = options,
        .deferred_nested_spans = options.deferred_nested_spans,
        .best = Source.initReplayValues(scratch, &.{}, limits.max_draws),
        .attempt_source = Source.initReplayValues(scratch, &.{}, limits.max_draws),
    };
    defer inner.best.deinit();
    defer inner.attempt_source.deinit();
    defer inner.candidate.deinit(scratch);
    defer inner.attempt_arena.deinit();

    if (options.initial_source) |owner| {
        inner.best = owner.*;
        // Acceptance swaps the best and replay sources. Replays always
        // record spans for the candidates they produce.
        inner.best.omit_element_spans = false;
        owner.* = Source.initReplayValues(inner.best.allocator, &.{}, limits.max_draws);
        if (options.borrow_initial_choices) {
            std.debug.assert(nestedIntegerScratchSize(T, 0, 1) > 0 and options.builtin_trace and options.passes.p5);
            owner.recorded = inner.best.recorded;
            inner.borrowed_choices = owner.recorded.items;
            inner.best.recorded = .empty;
            inner.best.record_capacity = 0;
        }
    } else {
        try inner.best.recorded.appendSlice(scratch, initial);
        try inner.best.recorded_keys.appendSlice(scratch, initial_keys);
        try inner.best.recorded_skip.appendSlice(scratch, initial_skips);
        try inner.best.recorded_spans.appendSlice(scratch, initial_spans);
        try inner.best.recorded_draws.appendSlice(scratch, initial_draws);
    }

    const outcome: ShrinkOutcome = blk: {
        while (true) {
            const changed = try inner.round();
            // Budget exhaustion outranks fixed_point: a round only
            // counts as complete when every candidate was actually
            // evaluated (the TLA+ model's priority rule).
            if (inner.exhausted) break :blk .budget_exhausted;
            if (!changed) break :blk .fixed_point;
        }
    };
    const choices = try final_allocator.dupe(Choice, inner.best.recorded.items);
    errdefer final_allocator.free(choices);
    const draws = try final_allocator.dupe(DrawEntry, inner.best.recorded_draws.items);
    return .{
        .choices = choices,
        .draws = draws,
        .evaluations = inner.evaluations,
        .outcome = outcome,
    };
}

pub const IntegerShrink = struct {
    best: gen.IntegerReplay,
    evaluations: usize,
    outcome: ShrinkOutcome,
};

/// Run the same passes on the two choices of a built-in integer. P5 and
/// P6 have no spans to visit, and every P1b chunk is longer than the pair.
/// The initial pair is canonical. Choice bounds are restored from the
/// selected class when the final trace is built.
pub fn shrinkInteger(
    comptime T: type,
    property: *const fn (T) bool,
    initial: gen.IntegerReplay,
    budget: usize,
    passes: ShrinkPassMask,
) IntegerShrink {
    const State = struct {
        raw: [2]u64,
        rank: u64,
        remaining: usize,
        exhausted: bool = false,
        property: *const fn (T) bool,

        inline fn attemptZero(self: *@This(), class: u64) bool {
            // A padded second choice produces rank zero in every class.
            if (self.remaining == 0) {
                self.exhausted = true;
                return false;
            }
            self.remaining -= 1;
            if (self.property(0) or self.rank == 0) return false;
            self.raw = .{ class % 4, 0 };
            self.rank = 0;
            return true;
        }

        inline fn attempt(self: *@This(), class: u64, value: u64) bool {
            if (self.remaining == 0) {
                self.exhausted = true;
                return false;
            }
            self.remaining -= 1;
            const replay = gen.replayIntegerPair(T, class, value);
            if (self.property(gen.rankToValue(T, replay.rank))) return false;
            if (replay.rank >= self.rank) return false;
            self.raw = .{ replay.choices[0].value, replay.choices[1].value };
            self.rank = replay.rank;
            return true;
        }

        inline fn reexpress(self: *@This()) bool {
            if (self.remaining == 0) {
                self.exhausted = true;
                return false;
            }
            self.remaining -= 1;
            // The full-domain class represents the current rank exactly.
            const rank = self.rank;
            if (self.property(gen.rankToValue(T, rank))) return false;
            self.raw = .{ 3, rank };
            return true;
        }

        inline fn edit(self: *@This(), comptime index: usize, value: u64) bool {
            const pair = self.raw;
            return self.attempt(if (index == 0) value else pair[0], if (index == 1) value else pair[1]);
        }

        fn decreaseClass(self: *@This()) bool {
            var changed = false;
            while (self.raw[0] != 0 and !self.exhausted) {
                const class = self.raw[0];
                var delta = highestPow2(class);
                while (true) : (delta >>= 1) {
                    if (self.edit(0, class - delta)) break;
                    if (delta == 1 or self.exhausted) return changed;
                }
                changed = true;
            }
            return changed;
        }

        // With the class fixed, a smaller raw choice stays in bounds
        // and has a strictly smaller rank. Update the choices once at
        // the end of the descent.
        fn decreaseRank(self: *@This(), comptime boundary: bool) bool {
            var value = self.raw[1];
            const start_value = value;
            var remaining = self.remaining;
            defer {
                self.remaining = remaining;
                self.raw[1] = value;
            }
            while (value != 0 and !self.exhausted) {
                var delta = highestPow2(value);
                while (delta != 0) : (delta >>= 1) {
                    if (remaining == 0) {
                        self.exhausted = true;
                        return value != start_value;
                    }
                    remaining -= 1;
                    const raw = value - delta;
                    const rank = if (boundary) gen.integerBoundaryRank(T, raw) else raw;
                    if (!self.property(gen.rankToValue(T, rank))) {
                        self.rank = rank;
                        value = raw;
                        break;
                    }
                } else break;
            }
            return value != start_value;
        }
    };

    var state: State = .{
        .raw = .{ initial.choices[0].value, initial.choices[1].value },
        .rank = initial.rank,
        .remaining = budget,
        .property = property,
    };
    while (true) {
        var changed = false;
        if (passes.p1) {
            while (!state.exhausted) {
                // Dropping either raw choice leaves one draw. Replay
                // consumes it as the class and pads the next draw with 0.
                if (state.attemptZero(state.raw[1]) or
                    state.attemptZero(state.raw[0]))
                {
                    changed = true;
                } else break;
            }
        }
        if (passes.p4 and state.raw[0] != 3 and !state.exhausted) {
            if (state.reexpress()) changed = true;
        }
        if (passes.p2) {
            inline for (0..2) |i| {
                if (state.raw[i] != 0 and !state.exhausted and state.edit(i, 0)) changed = true;
            }
        }
        if (passes.p3) {
            if (state.decreaseClass()) changed = true;
            if (state.raw[0] == 1) {
                if (state.decreaseRank(true)) changed = true;
            } else if (state.decreaseRank(false)) changed = true;
        }
        if (state.exhausted or !changed) break;
    }
    return .{
        .best = gen.replayIntegerPair(T, state.raw[0], state.raw[1]),
        .evaluations = budget - state.remaining,
        .outcome = if (state.exhausted) .budget_exhausted else .fixed_point,
    };
}
