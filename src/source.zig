//! Choice, Source, GenContext and Limits — the foundation of zigprop.
//!
//! Design: `zigprop-phase0-design-2026-11-19.md` §2–§3 (v2).
//! Generators never draw values directly from a random source; they consume
//! a sequence of choices. Shrinking transforms the choice sequence and
//! re-runs generation, so every generator is written against `Source`.

const std = @import("std");
// zigprop-lint: allow(layer-order) builtin exposes compiler target flags and has no project dependencies.
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

pub const nested_integer_scratch_max_len = 64;

/// Uses a caller-owned buffer for small traces and the supplied allocator
/// for any storage that outgrows it.
pub const TraceStorage = struct {
    fixed: std.heap.FixedBufferAllocator,
    backing: Allocator,

    pub fn allocator(self: *TraceStorage) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *TraceStorage = @ptrCast(@alignCast(ctx));
        return self.fixed.allocator().rawAlloc(len, alignment, ra) orelse
            self.backing.rawAlloc(len, alignment, ra);
    }

    fn owner(ctx: *anyopaque, memory: []u8) Allocator {
        const self: *TraceStorage = @ptrCast(@alignCast(ctx));
        return if (self.fixed.ownsSlice(memory)) self.fixed.allocator() else self.backing;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
        return owner(ctx, memory).rawResize(memory, alignment, len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        return owner(ctx, memory).rawRemap(memory, alignment, len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        owner(ctx, memory).rawFree(memory, alignment, ra);
    }
};

/// One recorded decision. Valid iff `bound == 0 or value < bound`;
/// `bound == 0` is the sentinel for the full u64 domain (design §2, MF1).
pub const Choice = struct {
    bound: u64,
    value: u64,
};

/// Draw adapters for callers that do not record each draw separately.
pub const ScalarRandom = scalarDraws(false);
pub const CollectionRandom = scalarDraws(true);

fn scalarDraws(comptime prefix_shift: bool) type {
    return struct {
        const Self = @This();
        prng: std.Random.DefaultPrng,

        pub inline fn init(seed: u64) Self {
            return .{ .prng = .init(seed) };
        }

        pub inline fn range(self: *Self, bound: u64) u64 {
            return if (bound == 0) self.prng.next() else randomBelow(&self.prng, bound);
        }

        pub inline fn index(self: *Self, bound: u64) u64 {
            return self.range(bound);
        }

        pub inline fn rangeLogUniform(self: *Self, bits: u7) u64 {
            // Both forms consume the same words. The prefix shift
            // improves collection generation, while the single-sample
            // path is faster with separate base and tail calculations.
            if (prefix_shift) return randomLogUniform(&self.prng, bits);
            const width = randomBelow(&self.prng, @as(u64, bits) + 1);
            if (width == 0) return 0;
            const shift: u6 = @intCast(width - 1);
            const base = @as(u64, 1) << shift;
            const word = self.prng.next();
            return base + if (shift == 0) @as(u64, 0) else word >> @as(u6, @intCast(64 - @as(u7, shift)));
        }
    };
}

/// Match std.Random.uintLessThan while drawing whole words directly
/// from DefaultPrng. Rejections must consume the same words as std.
inline fn randomBelow(prng: *std.Random.DefaultPrng, bound: u64) u64 {
    var product = std.math.mulWide(u64, prng.next(), bound);
    if (@as(u64, @truncate(product)) < bound) {
        @branchHint(.unlikely);
        const threshold = (0 -% bound) % bound;
        while (@as(u64, @truncate(product)) < threshold) {
            product = std.math.mulWide(u64, prng.next(), bound);
        }
    }
    return @truncate(product >> 64);
}

inline fn randomLogUniform(prng: *std.Random.DefaultPrng, bits: u7) u64 {
    const width = randomBelow(prng, @as(u64, bits) + 1);
    if (width == 0) return 0;
    // Take a leading one followed by width - 1 random bits.
    // Width one still consumes a word to preserve the random stream.
    const prefixed = (prng.next() >> 1) | (1 << 63);
    return prefixed >> @as(u6, @intCast(64 - width));
}

/// A structural annotation of the recorded sequence (design v0.3 §3.2,
/// D18): the positions `[start, end)` of one slice element or of one
/// container occurrence. Spans are metadata only: they never enter
/// the key sequence or the acceptance rule, so a wrong or stale span
/// can only cost shrink efficiency, never soundness (§3.4).
pub const Span = struct {
    start: usize,
    end: usize,
    info: Info,

    pub const Info = union(enum) {
        /// One element of a slice; `length_pos` is the recorded
        /// position of that slice's length draw.
        element: struct { length_pos: usize },
        /// One generation of a struct or union; `type_id` is the
        /// 64-bit hash of `@typeName` (collisions only cost
        /// efficiency, §3.2).
        occurrence: struct { type_id: u64 },
    };
};

/// One draw a property made through its Case (design v0.4 D46): the
/// recorded positions `[start, end)` it consumed, the step it belongs
/// to, and how to show it. Nothing is formatted while recording; the
/// display is rebuilt from the choices afterwards.
pub const DrawEntry = struct {
    start: usize,
    end: usize,
    step: ?usize = null,
    shown: Shown,

    /// Regenerates the drawn value from its choices and formats it,
    /// into memory owned by the given allocator.
    pub const Regenerate = *const fn (Allocator, Limits, []const Choice) anyerror![]u8;

    pub const Shown = union(enum) {
        /// `Case.generate(T)`: rebuilt from the choices.
        regenerate: Regenerate,
        /// `Case.index`: the drawn index.
        index: u64,
        /// `Case.choose`: the chosen tag's name (static).
        tag: []const u8,
        /// `Case.steps`: a step boundary.
        step_marker,
    };
};

/// Generation limits shared by automatic and custom generators (design §3).
pub const Limits = struct {
    /// Inclusive upper bound for slice lengths.
    max_len: usize = 32,
    /// Total number of elements generated for one case, across nesting.
    max_total_elements: usize = 4096,
    /// Maximum number of draws for one case.
    max_draws: usize = 100_000,
    /// Maximum nesting depth of recursive occurrences (design
    /// v0.2 §3.4). The runner rejects values above gen.max_depth_cap.
    max_depth: usize = 8,
};

/// The context handed to generators (design §3, MF6; v0.3 §5.2, D28).
/// Its only fields are the attempt allocator, a copy of the limits and
/// the internal state; generators draw through the methods, never
/// through the Source.
pub const GenContext = struct {
    /// Per-attempt arena: generated values live here and die with the attempt.
    allocator: Allocator,
    /// Read-only copy: writing it does not change generation, which
    /// reads the limits from the internal state.
    limits: Limits,
    /// Internal state (recording, depth, element budget); not covered
    /// by any stability promise.
    impl: *GenState,

    pub fn range(self: *GenContext, bound: u64) u64 {
        return self.impl.src.range(bound);
    }

    pub fn boolean(self: *GenContext) bool {
        return self.impl.src.boolean();
    }

    pub fn index(self: *GenContext, n: u64) u64 {
        return self.impl.src.index(n);
    }

    pub fn length(self: *GenContext, max_inclusive: usize) usize {
        return self.impl.src.length(max_inclusive);
    }

    /// Built-in generation, sharing depth and the element budget and
    /// adding key annotations and spans.
    pub fn generate(self: *GenContext, comptime T: type) anyerror!T {
        return @import("gen.zig").generate(T, self);
    }

    /// Counts one element against the per-case budget when a custom
    /// generator builds a slice or array itself.
    pub fn countElement(self: *GenContext) error{InvalidGeneration}!void {
        return @import("gen.zig").countElement(self);
    }
};

/// Internal generation state behind a GenContext (design v0.3 §5.2):
/// the recording Source, the generation limits, the element budget
/// used so far and the recursion depth.
pub const GenState = struct {
    src: *Source,
    limits: Limits,
    /// Array/slice elements generated so far in this attempt (design
    /// §4, MF8). Generators increment this via countElement.
    elements_generated: usize = 0,
    /// Current nesting depth of recursive occurrences (design
    /// v0.2 §3.4). Generation increments it when entering a
    /// recursive occurrence and restores it on every exit path;
    /// custom generators calling back into generate share it.
    depth: usize = 0,
};

/// Builds a GenContext over `src` (internal; design v0.3 §5.2): used
/// by the shrinker and runner, and by zigprop's own tests and
/// validation. `state` provides the storage the context points into
/// and must outlive it.
pub fn genContextForTest(state: *GenState, src: *Source, allocator: Allocator, limits: Limits) GenContext {
    state.* = .{ .src = src, .limits = limits };
    return .{ .allocator = allocator, .limits = limits, .impl = state };
}

/// Derives the independent PRNG seed for one attempt (design §5).
///
/// Fixed by specification: a SplitMix64 mix of `seed + attempt * phi`.
/// These constants are part of zigprop's reproducibility contract; the
/// meta tests pin the exact outputs.
pub fn deriveSeed(seed: u64, attempt: u64) u64 {
    return mixSeedWords(seed +% attempt *% seed_step);
}

pub const seed_step: u64 = 0x9E37_79B9_7F4A_7C15;

inline fn seedLane(comptime Word: type, comptime value: u64) Word {
    return if (Word == u64) value else @splat(value);
}

inline fn multiplySeedWords(input: anytype, comptime multiplier: u64) @TypeOf(input) {
    const Word = @TypeOf(input);
    if (comptime Word == u64 or builtin.cpu.arch != .x86_64 or
        !std.Target.x86.featureSetHas(builtin.cpu.features, .avx2))
    {
        return input *% seedLane(Word, multiplier);
    }

    // The low halves need a widening multiply. The two cross products
    // contribute only their low 32 bits, so one packed multiply can do both.
    const Dword = @Vector(2 * @typeInfo(Word).vector.len, u32);
    const low: u32 = @truncate(multiplier);
    const high: u32 = @truncate(multiplier >> 32);
    const cross_multipliers: Dword = @bitCast(seedLane(Word, (@as(u64, low) << 32) | high));
    // Cross products affect only the upper dword of each result.
    const cross: Word = @bitCast(@as(Dword, @bitCast(input)) *% cross_multipliers);
    const low_product = (input & seedLane(Word, 0xffffffff)) *% seedLane(Word, low);
    const upper = (cross & seedLane(Word, 0xffffffff00000000)) +% (cross << seedLane(Word, 32));
    return low_product +% upper;
}

pub inline fn mixSeedFirstRound(input: anytype) @TypeOf(input) {
    const Word = @TypeOf(input);
    return multiplySeedWords(input ^ (input >> seedLane(Word, 30)), 0xBF58_476D_1CE4_E5B9);
}

pub inline fn finishSeedMix(first: anytype) @TypeOf(first) {
    const Word = @TypeOf(first);
    const second = multiplySeedWords(first ^ (first >> seedLane(Word, 27)), 0x94D0_49BB_1331_11EB);
    return second ^ (second >> seedLane(Word, 31));
}

pub inline fn mixSeedWords(input: anytype) @TypeOf(input) {
    return finishSeedMix(mixSeedFirstRound(input));
}

/// A source of choices, in random mode or replay mode.
///
/// Normal generation and shrinking record every draw's normalized
/// value so a consumed sequence can be stored and replayed. Display
/// replays only consume the existing sequence.
/// Recording failures never corrupt the sequence silently: they are kept in
/// `sticky_error` and checked by the runner at attempt boundaries (MF9).
pub const Source = struct {
    mode: Mode,
    allocator: Allocator,
    recorded: std.ArrayList(Choice) = .empty,
    /// A shared lower bound on the three parallel arrays' capacities.
    record_capacity: usize = 0,
    /// The runner can estimate storage for a built-in nested integer value.
    reserve_integer_rows: bool = false,
    /// A built-in nested integer search can defer element spans until shrinking.
    omit_element_spans: bool = false,
    /// Canonical comparison key per recorded choice (design §4.1/§6,
    /// v2.1). Defaults to the choice value; integer generation annotates
    /// a pair with the generated value's rank so shrink acceptance
    /// compares value simplicity, not class encodings.
    recorded_keys: std.ArrayList(u64) = .empty,
    /// Recorded positions excluded from the key comparison: the second
    /// choice of an annotated integer pair.
    recorded_skip: std.ArrayList(bool) = .empty,
    /// Span annotations in pre-order of their start (design v0.3
    /// §3.2). Metadata only; see `Span`.
    recorded_spans: std.ArrayList(Span) = .empty,
    /// Draws made inside the property, in draw order (design v0.4
    /// D46). Metadata only, like spans.
    recorded_draws: std.ArrayList(DrawEntry) = .empty,
    /// Replay cursor.
    pos: usize = 0,
    /// Set when a replay ran past the end of the recorded sequence.
    exhausted: bool = false,
    /// Set when the draw budget was exceeded; the attempt is a discard.
    limit_exceeded: bool = false,
    sticky_error: ?anyerror = null,
    draws: usize = 0,
    max_draws: usize,

    const Mode = union(enum) {
        random: std.Random.DefaultPrng,
        replay: []const Choice,
        replay_values: []const u64,
        replay_parts: ReplayParts,
        replay_display: []const Choice,
    };

    const ReplayParts = struct {
        parts: []const []const Choice,
        offset: usize = 0,

        fn remaining(self: *ReplayParts) []const Choice {
            while (self.parts.len != 0 and self.offset == self.parts[0].len) {
                self.parts = self.parts[1..];
                self.offset = 0;
            }
            return if (self.parts.len == 0) &.{} else self.parts[0][self.offset..];
        }
    };

    pub fn initRandom(allocator: Allocator, derived_seed: u64, max_draws: usize) Source {
        return .{
            .mode = .{ .random = std.Random.DefaultPrng.init(derived_seed) },
            .allocator = allocator,
            .max_draws = max_draws,
        };
    }

    pub fn initReplay(allocator: Allocator, choices: []const Choice, max_draws: usize) Source {
        return .{
            .mode = .{ .replay = choices },
            .allocator = allocator,
            .max_draws = max_draws,
        };
    }

    pub fn initDisplayReplay(allocator: Allocator, choices: []const Choice, max_draws: usize) Source {
        return .{
            .mode = .{ .replay_display = choices },
            .allocator = allocator,
            .max_draws = max_draws,
        };
    }

    pub fn initReplayValues(allocator: Allocator, values: []const u64, max_draws: usize) Source {
        return .{
            .mode = .{ .replay_values = values },
            .allocator = allocator,
            .max_draws = max_draws,
        };
    }

    pub fn resetRandom(self: *Source, derived_seed: u64) void {
        self.reset(.{ .random = std.Random.DefaultPrng.init(derived_seed) });
    }

    pub fn resetReplayValues(self: *Source, values: []const u64) void {
        self.reset(.{ .replay_values = values });
    }

    pub fn resetReplayParts(self: *Source, parts: []const []const Choice) void {
        self.reset(.{ .replay_parts = .{ .parts = parts } });
    }

    fn reset(self: *Source, mode: Mode) void {
        self.mode = mode;
        self.recorded.clearRetainingCapacity();
        self.recorded_keys.clearRetainingCapacity();
        self.recorded_skip.clearRetainingCapacity();
        self.recorded_spans.clearRetainingCapacity();
        self.recorded_draws.clearRetainingCapacity();
        self.pos = 0;
        self.exhausted = false;
        self.limit_exceeded = false;
        self.sticky_error = null;
        self.draws = 0;
    }

    pub fn deinit(self: *Source) void {
        self.recorded.deinit(self.allocator);
        self.recorded_keys.deinit(self.allocator);
        self.recorded_skip.deinit(self.allocator);
        self.recorded_spans.deinit(self.allocator);
        self.recorded_draws.deinit(self.allocator);
    }

    /// Appends one property draw to the log. A storage failure is kept
    /// as the sticky error, like a recording failure.
    pub fn recordDraw(self: *Source, entry: DrawEntry) void {
        self.recorded_draws.append(self.allocator, entry) catch |err| {
            if (self.sticky_error == null) self.sticky_error = err;
        };
    }

    /// Sentinel returned by `beginSpan` when the span could not be
    /// stored; `endSpan` ignores it.
    pub const no_span = std.math.maxInt(usize);

    /// Opens a span at the current recorded position. Returns the
    /// span's index for `endSpan`. Spans draw nothing and change no
    /// recorded choice, key or skip (design v0.3 D18). A storage
    /// failure is kept as the sticky error, like a recording failure.
    pub fn beginSpan(self: *Source, info: Span.Info) usize {
        if (self.mode == .replay_display or (self.omit_element_spans and info == .element)) return no_span;
        const start = self.recorded.items.len;
        self.recorded_spans.append(self.allocator, .{ .start = start, .end = start, .info = info }) catch |err| {
            if (self.sticky_error == null) self.sticky_error = err;
            return no_span;
        };
        return self.recorded_spans.items.len - 1;
    }

    /// Closes the span opened by `beginSpan` at the current recorded
    /// position.
    pub fn endSpan(self: *Source, idx: usize) void {
        if (idx == no_span) return;
        self.recorded_spans.items[idx].end = self.recorded.items.len;
    }

    fn record(self: *Source, choice: Choice) void {
        if (self.recorded.items.len == self.record_capacity) {
            @branchHint(.unlikely);
            self.ensureRecordCapacity(self.recorded.items.len + 1) catch |err| {
                if (self.sticky_error == null) self.sticky_error = err;
                return;
            };
        }
        self.recorded.appendAssumeCapacity(choice);
        self.recorded_keys.appendAssumeCapacity(choice.value);
        self.recorded_skip.appendAssumeCapacity(false);
    }

    fn ensureRecordCapacity(self: *Source, len: usize) Allocator.Error!void {
        try self.recorded.ensureTotalCapacity(self.allocator, len);
        try self.recorded_keys.ensureTotalCapacity(self.allocator, len);
        try self.recorded_skip.ensureTotalCapacity(self.allocator, len);
        self.record_capacity = @min(self.recorded.capacity, self.recorded_keys.capacity, self.recorded_skip.capacity);
    }

    /// Reserve room after recording the outer length of a nested slice.
    /// The estimate is optional. Recording grows the arrays on demand.
    pub fn reserveIntegerRows(self: *Source, rows: usize, elements: usize) void {
        const choices = self.recorded.items.len +| rows +| (2 *| elements);
        if (choices > self.record_capacity) self.ensureRecordCapacity(choices) catch return;
        if (!self.omit_element_spans) self.recorded_spans.ensureTotalCapacity(self.allocator, rows +| elements) catch {};
    }

    pub const TraceBatch = struct {
        choices: []Choice,
        keys: []u64,
        skips: []bool,
    };

    inline fn reserveTraceBatch(self: *Source, count: usize) Allocator.Error!TraceBatch {
        const end = self.recorded.items.len + count;
        if (end > self.record_capacity) self.ensureRecordCapacity(end) catch |err| {
            self.sticky_error = err;
            return err;
        };
        return .{
            .choices = self.recorded.addManyAsSliceAssumeCapacity(count),
            .keys = self.recorded_keys.addManyAsSliceAssumeCapacity(count),
            .skips = self.recorded_skip.addManyAsSliceAssumeCapacity(count),
        };
    }

    /// Reserve a run of random draws. The caller samples the PRNG and
    /// initializes every trace slot without rechecking the draw budget.
    pub fn randomBatch(self: *Source, count: usize) Allocator.Error!?TraceBatch {
        if (self.mode != .random or self.sticky_error != null or self.limit_exceeded or count > self.max_draws - self.draws) return null;
        const trace = try self.reserveTraceBatch(count);
        self.draws += count;
        return trace;
    }

    pub const ReplayBatch = struct {
        input: union(enum) {
            values: []const u64,
            choices: []const Choice,
        },
        trace: ?TraceBatch,
    };

    /// Reserve trace slots for a run of draws whose bounds are known to
    /// the generator. The caller fills every slot, padding absent raw
    /// values with zero. Use scalar draws at the draw-limit boundary.
    pub fn replayBatch(self: *Source, count: usize) Allocator.Error!?ReplayBatch {
        if (self.sticky_error != null or self.limit_exceeded or count > self.max_draws - self.draws) return null;
        const consumed: usize, const input: @FieldType(ReplayBatch, "input") = switch (self.mode) {
            .replay_values => |raw| blk: {
                const n = @min(count, raw.len - self.pos);
                break :blk .{ n, .{ .values = raw[self.pos..][0..n] } };
            },
            .replay_display => |raw| blk: {
                const n = @min(count, raw.len - self.pos);
                break :blk .{ n, .{ .choices = raw[self.pos..][0..n] } };
            },
            .replay_parts => |*parts| blk: {
                const raw = parts.remaining();
                // A batch spanning a splice uses the scalar replay path.
                if (count > raw.len and parts.parts.len > 1) return null;
                const n = @min(count, raw.len);
                break :blk .{ n, .{ .choices = raw[0..n] } };
            },
            else => return null,
        };
        const trace = if (self.mode != .replay_display) try self.reserveTraceBatch(count) else null;
        if (self.mode == .replay_parts) self.mode.replay_parts.offset += consumed;
        self.pos += consumed;
        self.draws += count;
        if (consumed < count) self.exhausted = true;
        return .{
            .input = input,
            .trace = trace,
        };
    }

    pub fn recordElementRun(self: *Source, length_pos: usize, start: usize, count: usize, width: usize) Allocator.Error!void {
        if (self.omit_element_spans) return;
        const spans = self.recorded_spans.addManyAsSlice(self.allocator, count) catch |err| {
            self.sticky_error = err;
            return err;
        };
        for (spans, 0..) |*span, i| {
            const pos = start + i * width;
            span.* = .{ .start = pos, .end = pos + width, .info = .{ .element = .{ .length_pos = length_pos } } };
        }
    }

    /// Annotates the two recorded choices starting at `start` as one
    /// integer draw whose canonical key is `key` (the generated value's
    /// rank): the first position carries the key, the second is skipped
    /// in key comparisons (design §4.1, v2.1). Out-of-range positions
    /// (a draw limit tripped mid-pair) are ignored; such attempts are
    /// discards anyway.
    pub fn annotatePair(self: *Source, start: usize, key: u64) void {
        if (start < self.recorded_keys.items.len) {
            self.recorded_keys.items[start] = key;
        }
        if (start + 1 < self.recorded_skip.items.len) {
            self.recorded_skip.items[start + 1] = true;
        }
    }

    /// The one base primitive. `bound > 0` draws uniformly from
    /// `[0, bound)`; `bound == 0` draws from the full u64 domain.
    /// In replay mode the recorded value is normalized against the
    /// requested bound (`value % bound`, or verbatim for the sentinel).
    pub fn range(self: *Source, bound: u64) u64 {
        return self.draw(bound, .uniform);
    }

    /// Internal non-uniform draw (design v0.3 §2.2, D14, F-c): in
    /// random mode, a log-uniform rank over `bits` bits — a width w
    /// uniform in {0, …, bits}, then rank 0 for w = 0 and
    /// 2^(w−1) + uniform[0, 2^(w−1)) otherwise. The recorded choice is
    /// still one `{bound, value}` with bound 2^bits (0 for 64 bits),
    /// and replay is exactly `range(bound)`.
    pub fn rangeLogUniform(self: *Source, bits: u7) u64 {
        std.debug.assert(bits >= 1 and bits <= 64);
        const bound: u64 = if (bits == 64) 0 else @as(u64, 1) << @intCast(bits);
        return self.draw(bound, .{ .log_uniform = bits });
    }

    /// Internal non-uniform draw (design v0.3 §2.3, D15, F-c): in
    /// random mode, the rank of a finite normal float of moderate
    /// magnitude — a uniform sign, an unbiased exponent uniform in
    /// [e_min, e_max] and a uniform mantissa; rank =
    /// 2·(((e + bias) << mant_bits) | m) + sign. The recorded choice is
    /// one `{bound, value}` with bound 2^bits (0 for 64 bits), and
    /// replay is exactly `range(bound)`.
    pub fn rangeModerateFloat(self: *Source, comptime bits: u16) u64 {
        const p: ModerateFloat = switch (bits) {
            16 => .{ .mant_bits = 10, .exp_bits = 5, .e_min = -14, .e_max = 15 },
            32 => .{ .mant_bits = 23, .exp_bits = 8, .e_min = -20, .e_max = 20 },
            64 => .{ .mant_bits = 52, .exp_bits = 11, .e_min = -20, .e_max = 20 },
            else => @compileError("zigprop: moderate floats are f16/f32/f64 only"),
        };
        const bound: u64 = if (bits == 64) 0 else @as(u64, 1) << @intCast(bits);
        return self.draw(bound, .{ .moderate_float = p });
    }

    const ModerateFloat = struct { mant_bits: u6, exp_bits: u6, e_min: i32, e_max: i32 };

    const Sampler = union(enum) {
        uniform,
        log_uniform: u7,
        moderate_float: ModerateFloat,
    };

    fn sample(prng: *std.Random.DefaultPrng, bound: u64, sampler: Sampler) u64 {
        switch (sampler) {
            .uniform => return if (bound == 0) prng.next() else randomBelow(prng, bound),
            .log_uniform => |bits| return randomLogUniform(prng, bits),
            .moderate_float => |p| {
                const r = prng.random();
                const sign = r.intRangeLessThan(u64, 0, 2);
                const e = r.intRangeAtMost(i32, p.e_min, p.e_max);
                const mant = r.intRangeLessThan(u64, 0, @as(u64, 1) << p.mant_bits);
                const bias: i32 = (@as(i32, 1) << @intCast(p.exp_bits - 1)) - 1;
                const biased: u64 = @intCast(e + bias);
                return 2 * ((biased << p.mant_bits) | mant) + sign;
            },
        }
    }

    fn draw(self: *Source, bound: u64, sampler: Sampler) u64 {
        self.draws += 1;
        if (self.limit_exceeded) {
            // The attempt is already a discard; stop recording so the
            // recorded sequence stays bounded by max_draws + 1 entries.
            return 0;
        }
        if (self.draws > self.max_draws) {
            self.limit_exceeded = true;
            if (self.mode != .replay_display) self.record(.{ .bound = bound, .value = 0 });
            return 0;
        }
        const value: u64 = switch (self.mode) {
            .random => |*prng| sample(prng, bound, sampler),
            inline .replay, .replay_values, .replay_display => |choices, mode| blk: {
                if (self.pos >= choices.len) {
                    self.exhausted = true;
                    if (mode == .replay_display) return 0;
                    break :blk 0;
                }
                const raw = if (mode == .replay_values) choices[self.pos] else choices[self.pos].value;
                self.pos += 1;
                const normalized = if (bound == 0) raw else raw % bound;
                if (mode == .replay_display) return normalized;
                break :blk normalized;
            },
            .replay_parts => |*parts| blk: {
                const remaining = parts.remaining();
                if (remaining.len == 0) {
                    self.exhausted = true;
                    break :blk 0;
                }
                const raw = remaining[0].value;
                parts.offset += 1;
                self.pos += 1;
                break :blk if (bound == 0) raw else raw % bound;
            },
        };
        self.record(.{ .bound = bound, .value = value });
        return value;
    }

    pub fn boolean(self: *Source) bool {
        return self.range(2) != 0;
    }

    /// Draws an index in `[0, n)`. `n == 0` is the empty set, not the
    /// full-domain sentinel: it records `error.InvalidBound` as the
    /// sticky error and returns 0 (design §2, MF1).
    pub fn index(self: *Source, n: u64) u64 {
        if (n == 0) {
            if (self.sticky_error == null) self.sticky_error = error.InvalidBound;
            self.record(.{ .bound = 0, .value = 0 });
            return 0;
        }
        return self.range(n);
    }

    /// Draws a length in `[0, max_inclusive]`.
    pub fn length(self: *Source, max_inclusive: usize) usize {
        const bound: u128 = @as(u128, max_inclusive) + 1;
        if (bound > std.math.maxInt(u64)) {
            if (self.sticky_error == null) self.sticky_error = error.InvalidBound;
            return 0;
        }
        return @intCast(self.range(@intCast(bound)));
    }
};

test "scalar and recorded sampling match the standard random stream" {
    const allocator = std.testing.allocator;
    const bounds = [_]u64{ 0, 1, 2, 3, 7, 256, 1000, 1 << 63, (1 << 63) + 1, std.math.maxInt(u64) };
    for ([_]u64{ 0, 1, 42, std.math.maxInt(u64) }) |seed| {
        var reference = std.Random.DefaultPrng.init(seed);
        const random = reference.random();
        var scalar = ScalarRandom.init(seed);
        var collection = CollectionRandom.init(seed);
        var recorded = Source.initRandom(allocator, seed, 8192);
        defer recorded.deinit();

        for (0..256) |i| {
            for (bounds) |bound| {
                const expected = if (bound == 0) random.int(u64) else random.uintLessThan(u64, bound);
                try std.testing.expectEqual(expected, scalar.range(bound));
                try std.testing.expectEqual(expected, collection.range(bound));
                try std.testing.expectEqual(expected, recorded.range(bound));
                try std.testing.expectEqual(Choice{ .bound = bound, .value = expected }, recorded.recorded.items[recorded.recorded.items.len - 1]);
            }
            const bits: u7 = @intCast(1 + i % 64);
            const width = random.intRangeAtMost(u64, 0, bits);
            const expected = if (width == 0) 0 else blk: {
                const base = @as(u64, 1) << @intCast(width - 1);
                break :blk base + random.uintLessThan(u64, base);
            };
            try std.testing.expectEqual(expected, scalar.rangeLogUniform(bits));
            try std.testing.expectEqual(expected, collection.rangeLogUniform(bits));
            try std.testing.expectEqual(expected, recorded.rangeLogUniform(bits));
        }
    }
}

test "deriveSeed fixed values" {
    // Pinned by specification (design §5); computed from the constants in
    // deriveSeed. Changing these outputs breaks seed reproducibility.
    try std.testing.expectEqual(@as(u64, 0x0000_0000_0000_0000), deriveSeed(0, 0));
    try std.testing.expectEqual(@as(u64, 0xe220_a839_7b1d_cdaf), deriveSeed(0, 1));
    try std.testing.expectEqual(@as(u64, 0xa759_ea27_d472_7622), deriveSeed(42, 0));
    try std.testing.expectEqual(@as(u64, 0x37e9_671c_4537_6d5d), deriveSeed(42, 7));
    try std.testing.expectEqual(@as(u64, 0x382f_f84c_b272_81e9), deriveSeed(std.math.maxInt(u64), 3));
    // Wrapping-arithmetic boundary inputs.
    try std.testing.expectEqual(@as(u64, 0xb4d0_55fc_f2cb_bd7b), deriveSeed(std.math.maxInt(u64), 0));
    try std.testing.expectEqual(@as(u64, 0x3365_03c6_b835_bec0), deriveSeed(0, std.math.maxInt(u64)));
}

test "index(0) is InvalidBound, not the full-domain sentinel" {
    var src = Source.initRandom(std.testing.allocator, deriveSeed(1, 0), 100);
    defer src.deinit();
    try std.testing.expectEqual(@as(u64, 0), src.index(0));
    try std.testing.expectEqual(error.InvalidBound, src.sticky_error.?);
}

test "draw limit marks the attempt as exceeded" {
    var src = Source.initRandom(std.testing.allocator, deriveSeed(1, 0), 3);
    defer src.deinit();
    _ = src.range(10);
    _ = src.range(10);
    _ = src.range(10);
    try std.testing.expect(!src.limit_exceeded);
    try std.testing.expectEqual(@as(u64, 0), src.range(10));
    try std.testing.expect(src.limit_exceeded);
}

test "reset starts a fresh attempt and reuses trace storage" {
    const seed = deriveSeed(1, 0);
    var src = Source.initRandom(std.testing.allocator, seed, 2);
    defer src.deinit();
    const first = src.range(10);
    _ = src.index(0);
    const recorded = src.recorded.items.ptr;
    _ = src.beginSpan(.{ .element = .{ .length_pos = 0 } });

    src.resetReplayValues(&.{23});
    try std.testing.expectEqual(@as(u64, 3), src.range(10));
    try std.testing.expectEqual(@as(u64, 0), src.range(10));
    try std.testing.expectEqual(@as(u64, 0), src.range(10));
    try std.testing.expect(src.exhausted and src.limit_exceeded);
    try std.testing.expectEqual(@as(usize, 1), src.pos);

    src.resetRandom(seed);
    try std.testing.expectEqual(first, src.range(10));
    try std.testing.expect(src.recorded.items.ptr == recorded);
    try std.testing.expectEqual(@as(usize, 0), src.recorded_spans.items.len);
    try std.testing.expectEqual(@as(usize, 0), src.pos);
    try std.testing.expect(!src.exhausted and !src.limit_exceeded and src.sticky_error == null);
}

test "length stays within the inclusive bound" {
    var src = Source.initRandom(std.testing.allocator, deriveSeed(7, 0), 1000);
    defer src.deinit();
    for (0..1000) |_| {
        try std.testing.expect(src.length(5) <= 5);
    }
}

test "length(0) is always 0 and index stays in range" {
    var src = Source.initRandom(std.testing.allocator, deriveSeed(7, 1), 1000);
    defer src.deinit();
    for (0..100) |_| {
        try std.testing.expectEqual(@as(usize, 0), src.length(0));
        try std.testing.expect(src.index(7) < 7);
        try std.testing.expectEqual(@as(u64, 0), src.index(1));
    }
}

test "recorded sequence stays bounded after the draw limit" {
    var src = Source.initRandom(std.testing.allocator, deriveSeed(1, 0), 3);
    defer src.deinit();
    for (0..100) |_| _ = src.range(10);
    try std.testing.expect(src.limit_exceeded);
    try std.testing.expect(src.recorded.items.len <= 4);
}

test "recording failure surfaces as sticky error, values still flow" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var src = Source.initRandom(failing.allocator(), deriveSeed(1, 0), 100);
    defer src.deinit();
    _ = src.range(10);
    try std.testing.expectEqual(error.OutOfMemory, src.sticky_error.?);
    try std.testing.expectEqual(@as(usize, 0), src.recorded.items.len);
}
