//! Comptime generation of values from types (design §4 and §4.1).
//!
//! Every type decomposes into Source primitives. The draw shape for a
//! given type is fixed (e.g. integers always consume a class draw
//! first), so choice sequences stay comparable across shrink steps.

const std = @import("std");
// zigprop-lint: allow(layer-order) builtin exposes compiler target flags and has no project dependencies.
const builtin = @import("builtin");
const source = @import("source.zig");
const GenContext = source.GenContext;

/// Bumped whenever generation semantics change; regression entries
/// carry the version they were recorded with (design §7, MF11).
/// It tracks the replay meaning of normalized sequences only (design
/// v0.3 D16). Version 2 (v0.3 M7): reachability-scoped cuts change what
/// a recursive type's sequence means; version-1 entries are stale
/// (`gen_version_mismatch`) and are not replayed (§7.3).
pub const generator_version: u32 = 2;

/// Counts one array/slice element against the per-case budget
/// (design §4, MF8). Exceeding the budget fails the generation with
/// `error.InvalidGeneration`, which the runner classifies as discard.
pub fn countElement(ctx: *GenContext) error{InvalidGeneration}!void {
    ctx.impl.elements_generated += 1;
    if (ctx.impl.elements_generated > ctx.impl.limits.max_total_elements) {
        return error.InvalidGeneration;
    }
}

/// Maximum nesting depth of recursive occurrences accepted by the runner.
pub const max_depth_cap: usize = 16;

const GenerationError = std.mem.Allocator.Error || error{InvalidGeneration};

pub fn generate(comptime T: type, ctx: *GenContext) GenerationError!T {
    var path: GenerationPath(T) = .{};
    return generateRec(T, ctx, &path);
}

/// The occurrence span annotation for one generation of the
/// container type T (design v0.3 §3.2): `type_id` is the 64-bit
/// FNV-1a hash of `@typeName(T)`, computed at comptime.
pub fn typeId(comptime T: type) u64 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        break :blk std.hash.Fnv1a_64.hash(@typeName(T));
    };
}

fn occurrenceInfo(comptime T: type) source.Span.Info {
    return .{ .occurrence = .{ .type_id = typeId(T) } };
}

/// Index recursive containers by type identity at comptime. At runtime
/// only their presence on the current path is tracked. This keeps one
/// generation specialization per type and avoids unrolling the depth.
fn GenerationPath(comptime Root: type) type {
    const recursive = comptime blk: {
        @setEvalBranchQuota(100_000);
        var types: []const type = &.{};
        // A recursive root is already in its own reachable set.
        for (fingerprint.reachableFrom(Root)) |T| {
            switch (@typeInfo(T)) {
                .@"struct", .@"union" => if (fingerprint.reaches(T, T)) {
                    types = types ++ &[_]type{T};
                },
                else => {},
            }
        }
        break :blk types;
    };
    return struct {
        active: [recursive.len]bool = @splat(false),
        post_limit: bool = false,

        fn slot(comptime T: type) ?usize {
            for (recursive, 0..) |item, i| {
                if (T == item) return i;
            }
            return null;
        }
    };
}

fn generateRec(comptime T: type, ctx: *GenContext, path: anytype) GenerationError!T {
    const Path = @typeInfo(@TypeOf(path)).pointer.child;
    if (comptime Path.slot(T)) |slot| {
        if (path.active[slot]) {
            if (path.post_limit or ctx.impl.depth >= ctx.impl.limits.max_depth) {
                return cutRel(T, T, ctx, Path);
            }
            ctx.impl.depth += 1;
            defer ctx.impl.depth -= 1;
            return generateNormal(T, ctx, path);
        }
        path.active[slot] = true;
        defer path.active[slot] = false;
        return generateNormal(T, ctx, path);
    }
    return generateNormal(T, ctx, path);
}

fn generateNormal(comptime T: type, ctx: *GenContext, path: anytype) GenerationError!T {
    switch (@typeInfo(T)) {
        // No draw and no span (design v0.4 D49).
        .void => return {},
        .bool => return ctx.impl.src.boolean(),
        .int => return generateInt(T, ctx),
        .float => return generateFloat(T, ctx),
        .@"union" => {
            const sp = ctx.impl.src.beginSpan(occurrenceInfo(T));
            defer ctx.impl.src.endSpan(sp);
            return generateUnion(T, ctx, path);
        },
        .@"enum" => return generateEnum(T, ctx),
        .optional => |opt| {
            if (ctx.impl.src.boolean()) {
                return try generateRec(opt.child, ctx, path);
            }
            return null;
        },
        .array => |arr| {
            var result: T = undefined;
            if (comptime isReplayInteger(arr.child)) {
                if (try generateIntegerRun(arr.child, ctx, &result, null)) return result;
            }
            for (&result) |*elem| {
                try countElement(ctx);
                elem.* = try generateRec(arr.child, ctx, path);
            }
            return result;
        },
        .pointer => |ptr| {
            if (ptr.size != .slice) {
                @compileError("zigprop: unsupported pointer type " ++ @typeName(T) ++
                    " (only slices are generated; use checkCustom for other shapes)");
            }
            if (ptr.sentinel() != null) {
                @compileError("zigprop: sentinel-terminated slices are not supported: " ++
                    @typeName(T) ++ " (use the plain slice type instead)");
            }
            const length_pos = ctx.impl.src.recorded.items.len;
            const len = ctx.impl.src.length(ctx.impl.limits.max_len);
            const remaining = ctx.impl.limits.max_total_elements -| ctx.impl.elements_generated;
            if (len > remaining) return error.InvalidGeneration;
            if (comptime @typeInfo(ptr.child) == .pointer) {
                const row = @typeInfo(ptr.child).pointer;
                if (comptime row.size == .slice and isReplayInteger(row.child)) {
                    if (ctx.impl.src.reserve_integer_rows and length_pos == 0) {
                        reserveNestedIntegerTrace(ctx.impl.src, len, ctx.impl.limits.max_len, remaining - len);
                    }
                }
            }
            const buf = try ctx.allocator.alloc(ptr.child, len);
            // On an element error the partial buffer is released here;
            // anything already stored inside elements (nested slices in
            // an array, say) remains the caller's arena's problem.
            errdefer ctx.allocator.free(buf);
            if (comptime isReplayInteger(ptr.child)) {
                if (try generateIntegerRun(ptr.child, ctx, buf, length_pos)) return buf;
            }
            for (buf) |*elem| {
                try countElement(ctx);
                // Element span (design v0.3 §3.2): metadata only.
                const sp = ctx.impl.src.beginSpan(.{ .element = .{ .length_pos = length_pos } });
                elem.* = try generateRec(ptr.child, ctx, path);
                ctx.impl.src.endSpan(sp);
            }
            return buf;
        },
        .@"struct" => |st| {
            const sp = ctx.impl.src.beginSpan(occurrenceInfo(T));
            defer ctx.impl.src.endSpan(sp);
            var result: T = undefined;
            inline for (st.field_names, st.field_types, st.field_attrs) |name, F, attrs| {
                if (attrs.@"comptime") {
                    // Comptime fields keep their comptime value (design §4).
                    @field(result, name) = attrs.defaultValue(F) orelse
                        @compileError("zigprop: comptime field without a value: " ++ name);
                } else {
                    @field(result, name) = try generateRec(F, ctx, path);
                }
            }
            return result;
        },
        else => @compileError("zigprop: unsupported type " ++ @typeName(T) ++
            " (generates void, bool, integers of 1-64 bits, f16/f32/f64, enums, tagged unions, " ++
            "optionals, arrays, slices and structs; use checkCustom for anything else)"),
    }
}

// ---------------------------------------------------------------------
// Cut forms (design v0.3 §1.2-§1.3, D12, D13). At a cut point the
// re-entered type R is generated in cut mode: only the components that
// reach R are cut; every other component is generated normally in the
// post-limit state (a fresh path that cuts on its first re-entry).
// By the §1.3 lemma, "reaches some type already on the path" is
// equivalent to "reaches R", so the decision
// does not depend on the path.
//
// cutRel(C, R), for C reaching R:
//   slice    -> length 0, no draw
//   optional -> null, no draw
//   [N]E     -> each element cut (N > 0; counted against the budget)
//   struct   -> comptime fields keep their value; a field reaching R is
//               cut, any other field is generated post-limit
//   union    -> admissible(U, R) has m variants: m = 0 -> discard
//               (error.InvalidGeneration), m = 1 -> that variant with no
//               draw, m >= 2 -> an index(m) tag draw; the payload is cut
//               if it reaches R, generated post-limit otherwise, and a
//               void payload draws nothing.
// The admissible set is ONE function (I1 lesson): cutExistsRel's union
// branch is "admissible is non-empty" and cutRel's union branch picks
// from the same array.
//
// Termination: cutExistsRel and cutRel recurse only through struct
// fields, array elements and union payloads that reach R (slices and
// optionals stop at once); a cycle through those alone would be an
// infinitely-sized type, which Zig rejects. A post-limit component C
// does not reach R, so the next cut root Y below it has
// Reach(Y) ⊆ Reach(C) ⊊ Reach(R): cut nesting is bounded by the number
// of types (§1.3; an argument, not a mechanical check).
// ---------------------------------------------------------------------

const fingerprint = @import("fingerprint.zig");

/// `reaches(A, B)` of design v0.3 §1.3 (shared with the fingerprint's
/// normalization, §4.2).
pub fn reaches(comptime A: type, comptime B: type) bool {
    return fingerprint.reaches(A, B);
}

/// The admissible variants of U at a cut of R, as indices in
/// declaration order (design v0.3 §1.3, D13): payloads that do not
/// reach R, or that reach R and have a cut form.
pub fn admissible(comptime U: type, comptime R: type) []const usize {
    return comptime admissibleImpl(U, R);
}

fn admissibleImpl(comptime U: type, comptime R: type) []const usize {
    @setEvalBranchQuota(100_000);
    var out: []const usize = &.{};
    for (@typeInfo(U).@"union".field_types, 0..) |P, i| {
        if (!reaches(P, R) or cutExistsRel(P, R)) out = out ++ &[_]usize{i};
    }
    return out;
}

/// Whether C has a cut form at a cut of R (design v0.3 §1.3).
pub fn cutExistsRel(comptime C: type, comptime R: type) bool {
    return comptime cutExistsRelImpl(C, R);
}

fn cutExistsRelImpl(comptime C: type, comptime R: type) bool {
    @setEvalBranchQuota(100_000);
    if (!reaches(C, R)) return true;
    switch (@typeInfo(C)) {
        .pointer => |ptr| return ptr.size == .slice,
        .optional => return true,
        .array => |arr| return arr.len == 0 or cutExistsRel(arr.child, R),
        .@"struct" => |st| {
            for (st.field_types, st.field_attrs) |F, attrs| {
                if (!attrs.@"comptime" and !cutExistsRel(F, R)) return false;
            }
            return true;
        },
        .@"union" => return admissible(C, R).len > 0,
        // Scalars, enums and void have no edges, so they never reach R.
        else => return true,
    }
}

/// A component of a cut of R: cut if it reaches R, otherwise start
/// a fresh path where every recursive re-entry is immediately cut.
fn cutChild(comptime F: type, comptime R: type, ctx: *GenContext, comptime Path: type) GenerationError!F {
    if (comptime reaches(F, R)) return cutRel(F, R, ctx, Path);
    var path: Path = .{ .post_limit = true };
    return generateRec(F, ctx, &path);
}

/// The cut form of R itself, as generated at a cut of R (internal; for
/// the §1.7 agreement test).
pub fn generateCut(comptime R: type, ctx: *GenContext) GenerationError!R {
    return cutRel(R, R, ctx, GenerationPath(R));
}

fn cutRel(comptime T: type, comptime R: type, ctx: *GenContext, comptime Path: type) GenerationError!T {
    switch (@typeInfo(T)) {
        .optional => return null,
        .array => |arr| {
            if (arr.len == 0) return .{};
            var result: T = undefined;
            for (&result) |*elem| {
                try countElement(ctx);
                elem.* = try cutChild(arr.child, R, ctx, Path);
            }
            return result;
        },
        .pointer => |ptr| {
            if (ptr.size != .slice) {
                @compileError("zigprop: unsupported pointer type " ++ @typeName(T) ++
                    " (only slices are generated; use checkCustom for other shapes)");
            }
            if (ptr.sentinel() != null) {
                @compileError("zigprop: sentinel-terminated slices are not supported: " ++
                    @typeName(T) ++ " (use the plain slice type instead)");
            }
            return ctx.allocator.alloc(ptr.child, 0);
        },
        .@"struct" => |st| {
            const sp = ctx.impl.src.beginSpan(occurrenceInfo(T));
            defer ctx.impl.src.endSpan(sp);
            var result: T = undefined;
            inline for (st.field_names, st.field_types, st.field_attrs) |name, F, attrs| {
                if (attrs.@"comptime") {
                    @field(result, name) = attrs.defaultValue(F) orelse
                        @compileError("zigprop: comptime field without a value: " ++ name);
                } else {
                    @field(result, name) = try cutChild(F, R, ctx, Path);
                }
            }
            return result;
        },
        .@"union" => |un| {
            if (un.tag_type == null) {
                @compileError("zigprop: untagged unions are not generated: " ++ @typeName(T));
            }
            const sp = ctx.impl.src.beginSpan(occurrenceInfo(T));
            defer ctx.impl.src.endSpan(sp);
            const adm = comptime admissible(T, R);
            // m = 0: no admissible variant (believed unreachable for
            // generatable types; M0-a), the attempt is a discard.
            if (adm.len == 0) return error.InvalidGeneration;
            // m = 1: no tag draw; m >= 2: one index(m) draw.
            const k: usize = if (adm.len == 1) 0 else @intCast(ctx.impl.src.index(adm.len));
            inline for (adm, 0..) |vi, j| {
                if (k == j) {
                    const name = un.field_names[vi];
                    const Payload = un.field_types[vi];
                    if (Payload == void) return @unionInit(T, name, {});
                    return @unionInit(T, name, try cutChild(Payload, R, ctx, Path));
                }
            }
            unreachable; // k < adm.len by construction
        },
        else => @compileError("zigprop: a cut is only formed for components that reach the cut type: " ++ @typeName(T)),
    }
}

// ---------------------------------------------------------------------
// Integers (design §4.1): generation happens in rank space.
// ---------------------------------------------------------------------

pub fn rankToValue(comptime T: type, rank: u64) T {
    const info = @typeInfo(T).int;
    if (info.signedness == .unsigned) {
        return @intCast(rank);
    }
    if (rank % 2 == 0) {
        return @intCast(rank / 2);
    }
    return @intCast(-@as(i128, rank / 2) - 1);
}

fn valueToRank(comptime T: type, value: i128) u64 {
    const info = @typeInfo(T).int;
    if (info.signedness == .unsigned) {
        return @intCast(value);
    }
    if (value >= 0) {
        return @intCast(2 * value);
    }
    return @intCast(-2 * value - 1);
}

/// The boundary set B(W) of design §4.1 as ranks: the values
/// {0, 1, -1, max, min, max-1, min+1} that are representable in T,
/// converted to ranks, deduplicated and sorted ascending.
/// Computed entirely at comptime.
fn boundaryRanks(comptime T: type) struct { ranks: [7]u64, len: usize } {
    const max: i128 = std.math.maxInt(T);
    const min: i128 = std.math.minInt(T);
    const candidates = [7]i128{ 0, 1, -1, max, min, max - 1, min + 1 };
    var ranks: [7]u64 = undefined;
    var len: usize = 0;
    for (candidates) |c| {
        if (c < min or c > max) continue; // not representable in T
        const r = valueToRank(T, c);
        var dup = false;
        for (ranks[0..len]) |existing| {
            if (existing == r) dup = true;
        }
        if (dup) continue;
        // insertion sort, ascending
        var i = len;
        while (i > 0 and ranks[i - 1] > r) : (i -= 1) {
            ranks[i] = ranks[i - 1];
        }
        ranks[i] = r;
        len += 1;
    }
    return .{ .ranks = ranks, .len = len };
}

pub fn isReplayInteger(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int => |info| info.bits > 0 and info.bits <= 64,
        else => false,
    };
}

/// Replays one integer in an existing fixed-shape trace. Changing a
/// raw choice does not affect the bounds or offsets of later pairs.
pub fn updateReplayInteger(comptime T: type, src: *source.Source, values: []const u64, i: usize) T {
    return decodeInteger(T, source.Source.TraceBatch{
        .choices = src.recorded.items,
        .keys = src.recorded_keys.items,
        .skips = src.recorded_skip.items,
    }, i, values[i], if (i + 1 < values.len) values[i + 1] else 0);
}

fn IntegerEncoding(comptime T: type) type {
    return struct {
        const bits = @typeInfo(T).int.bits;
        const small_bound: u64 = @as(u64, 1) << @min(bits, 8);
        const domain_bound: u64 = if (bits == 64) 0 else @as(u64, 1) << bits;
        const boundary = boundaryRanks(T);
    };
}

fn reserveNestedIntegerTrace(src: *source.Source, rows: usize, max_len: usize, element_budget: usize) void {
    // Estimate the integer count from the mean row length. Reserve for
    // medium-sized random traces; larger limits use incremental growth.
    if (src.mode != .random or src.sticky_error != null or rows == 0 or max_len > source.nested_integer_scratch_max_len) return;
    const draws = (src.max_draws -| src.draws) -| rows;
    const elements = @min(rows * (max_len / 2), element_budget, draws / 2);
    if (elements != 0) src.reserveIntegerRows(rows, elements);
}

fn generateIntegerRun(comptime T: type, ctx: *GenContext, out: []T, length_pos: ?usize) std.mem.Allocator.Error!bool {
    const state = ctx.impl;
    const src = state.src;
    if (out.len == 0 or out.len > (state.limits.max_total_elements -| state.elements_generated) or
        out.len > (src.max_draws -| src.draws) / 2) return false;
    const start = src.recorded.items.len;
    const recording = if (src.mode == .random) blk: {
        const trace = (try src.randomBatch(out.len * 2)) orelse return false;
        var draws: source.CollectionRandom = .{ .prng = src.mode.random };
        // Each sampled integer occupies two slots in every trace array.
        const choice_pairs = std.mem.bytesAsSlice([2]source.Choice, std.mem.sliceAsBytes(trace.choices));
        const key_pairs = std.mem.bytesAsSlice([2]u64, std.mem.sliceAsBytes(trace.keys));
        const skip_pairs = std.mem.bytesAsSlice([2]bool, std.mem.sliceAsBytes(trace.skips));
        const packed_choice_pair = ScalarBatch.supported and @sizeOf(source.Choice) == 2 * @sizeOf(u64) and
            @offsetOf(source.Choice, "bound") == 0 and @offsetOf(source.Choice, "value") == @sizeOf(u64);
        for (out, choice_pairs, key_pairs, skip_pairs) |*value, *choices, *keys, *skips| {
            const pair = sampleIntegerPair(T, &draws);
            if (comptime packed_choice_pair) {
                const words: *align(@alignOf(source.Choice)) @Vector(4, u64) = @ptrCast(choices);
                const first, const second = pair.choices;
                words.* = .{ first.bound, first.value, second.bound, second.value };
            } else {
                choices.* = pair.choices;
            }
            keys.* = .{ pair.rank, pair.choices[1].value };
            skips.* = .{ false, true };
            value.* = rankToValue(T, pair.rank);
        }
        src.mode.random = draws.prng;
        break :blk true;
    } else blk: {
        const batch = (try src.replayBatch(out.len * 2)) orelse return false;
        switch (batch.input) {
            inline else => |raw| {
                if (batch.trace) |trace| {
                    replayIntegerValues(T, out, raw, trace);
                } else {
                    replayIntegerValues(T, out, raw, null);
                }
            },
        }
        break :blk batch.trace != null;
    };
    state.elements_generated += out.len;
    if (recording) {
        if (length_pos) |pos| try src.recordElementRun(pos, start, out.len, 2);
    }
    return true;
}

inline fn replayIntegerValues(comptime T: type, out: []T, raw: anytype, trace: anytype) void {
    const complete = raw.len / 2;
    for (out[0..complete], 0..) |*value, i| {
        value.* = decodeInteger(T, trace, i * 2, replayValue(raw[i * 2]), replayValue(raw[i * 2 + 1]));
    }
    var tail = complete;
    if (raw.len % 2 != 0) {
        out[tail] = decodeInteger(T, trace, tail * 2, replayValue(raw[tail * 2]), 0);
        tail += 1;
    }
    for (out[tail..], tail..) |*value, i| {
        value.* = decodeInteger(T, trace, i * 2, 0, 0);
    }
}

inline fn replayValue(value: anytype) u64 {
    return if (@TypeOf(value) == source.Choice) value.value else value;
}

pub const IntegerReplay = struct {
    choices: [2]source.Choice,
    rank: u64,
};

pub inline fn integerBoundaryRank(comptime T: type, index: u64) u64 {
    const boundary = IntegerEncoding(T).boundary;
    return boundary.ranks[@intCast(index)];
}

pub inline fn replayIntegerPair(comptime T: type, class_raw: u64, raw: u64) IntegerReplay {
    const encoding = IntegerEncoding(T);
    const class = class_raw % 4;
    const bound: u64, const value: u64, const rank: u64 = switch (class) {
        0 => .{ encoding.small_bound, raw % encoding.small_bound, raw % encoding.small_bound },
        1 => blk: {
            const idx = raw % encoding.boundary.len;
            break :blk .{ encoding.boundary.len, idx, integerBoundaryRank(T, idx) };
        },
        else => blk: {
            const rank = if (encoding.domain_bound == 0) raw else raw % encoding.domain_bound;
            break :blk .{ encoding.domain_bound, rank, rank };
        },
    };
    return .{
        .choices = .{ .{ .bound = 4, .value = class }, .{ .bound = bound, .value = value } },
        .rank = rank,
    };
}

inline fn decodeInteger(comptime T: type, trace: anytype, i: usize, class_raw: u64, raw: u64) T {
    const pair = replayIntegerPair(T, class_raw, raw);
    if (comptime @TypeOf(trace) != @TypeOf(null)) {
        storeIntegerPair(trace, i, pair);
    }
    return rankToValue(T, pair.rank);
}

inline fn storeIntegerPair(trace: source.Source.TraceBatch, i: usize, pair: IntegerReplay) void {
    trace.choices[i..][0..2].* = pair.choices;
    trace.keys[i] = pair.rank;
    trace.keys[i + 1] = pair.choices[1].value;
    trace.skips[i..][0..2].* = .{ false, true };
}

fn generateInt(comptime T: type, ctx: *GenContext) !T {
    const info = @typeInfo(T).int;
    if (info.bits == 0) return 0;
    if (info.bits > 64) {
        @compileError("zigprop: integers wider than 64 bits are not supported: " ++ @typeName(T));
    }
    const pair_start = ctx.impl.src.recorded.items.len;
    const rank = integerRank(T, ctx.impl.src);
    // The canonical key is the value rank, not the sampling class.
    ctx.impl.src.annotatePair(pair_start, rank);
    return rankToValue(T, rank);
}

test "random integer runs preserve scalar resources and the next random word" {
    const allocator = std.testing.allocator;
    var saw_draw_limit = false;
    inline for (.{ i8, i32, u32, u64 }) |T| {
        for (0..64) |seed| {
            for ([_]usize{ 32, 33, 34 }) |draw_limit| {
                var scalar = source.Source.initRandom(allocator, @intCast(seed), draw_limit);
                defer scalar.deinit();
                var batch = source.Source.initRandom(allocator, @intCast(seed), draw_limit);
                defer batch.deinit();
                const limits: source.Limits = .{ .max_len = 16, .max_draws = draw_limit };
                var scalar_state: source.GenState = undefined;
                var batch_state: source.GenState = undefined;
                var scalar_ctx = source.genContextForTest(&scalar_state, &scalar, allocator, limits);
                var batch_ctx = source.genContextForTest(&batch_state, &batch, allocator, limits);
                var expected: [16]T = undefined;
                const len = scalar.length(limits.max_len);
                for (expected[0..len]) |*item| {
                    try countElement(&scalar_ctx);
                    const span = scalar.beginSpan(.{ .element = .{ .length_pos = 0 } });
                    item.* = try generateInt(T, &scalar_ctx);
                    scalar.endSpan(span);
                }
                const actual = try generate([]T, &batch_ctx);
                defer allocator.free(actual);
                try std.testing.expectEqualSlices(T, expected[0..len], actual);
                try std.testing.expectEqualSlices(source.Choice, scalar.recorded.items, batch.recorded.items);
                try std.testing.expectEqualSlices(u64, scalar.recorded_keys.items, batch.recorded_keys.items);
                try std.testing.expectEqualSlices(bool, scalar.recorded_skip.items, batch.recorded_skip.items);
                try std.testing.expectEqualDeep(scalar.recorded_spans.items, batch.recorded_spans.items);
                try std.testing.expectEqual(scalar_state.elements_generated, batch_state.elements_generated);
                try std.testing.expectEqual(scalar.draws, batch.draws);
                try std.testing.expectEqual(scalar.pos, batch.pos);
                try std.testing.expectEqual(scalar.limit_exceeded, batch.limit_exceeded);
                saw_draw_limit = saw_draw_limit or batch.limit_exceeded;
                try std.testing.expectEqual(scalar.range(0), batch.range(0));
            }
        }
    }
    try std.testing.expect(saw_draw_limit);
}

inline fn integerRank(comptime T: type, draws: anytype) u64 {
    return sampleIntegerPair(T, draws).rank;
}

inline fn sampleIntegerPair(comptime T: type, draws: anytype) IntegerReplay {
    const encoding = IntegerEncoding(T);
    const class = draws.range(4);
    const bound: u64, const value: u64, const rank: u64 = if (comptime @TypeOf(draws) == *source.CollectionRandom and encoding.boundary.len == 4 and encoding.bits >= 8) blk: {
        // These bounds are powers of two. The three non-logarithmic
        // classes all consume one word and select different high bits.
        if (class == 2) {
            const raw = draws.rangeLogUniform(encoding.bits);
            break :blk .{ encoding.domain_bound, raw, raw };
        }
        // The boundary draw uses two bits. Indices 0 and 1 are already
        // ranks; indices 2 and 3 need an offset to the top of the domain.
        comptime {
            std.debug.assert(encoding.boundary.ranks[0] == 0 and encoding.boundary.ranks[1] == 1);
            std.debug.assert(encoding.boundary.ranks[2] == encoding.domain_bound -% 2);
            std.debug.assert(encoding.boundary.ranks[3] == encoding.domain_bound -% 1);
        }
        const word = draws.prng.next();
        const shift: u6 = if (class == 0) 56 else if (class == 1) 62 else @intCast(64 - @as(u7, encoding.bits));
        const raw = word >> shift;
        const at_top = class == 1 and raw >= 2;
        const rank = raw +% (if (at_top) encoding.domain_bound -% 4 else 0);
        break :blk .{
            if (class == 1) encoding.boundary.len else if (class == 0) encoding.small_bound else encoding.domain_bound,
            raw,
            rank,
        };
    } else switch (class) {
        0 => blk: {
            const raw = draws.range(encoding.small_bound);
            break :blk .{ encoding.small_bound, raw, raw };
        },
        1 => blk: {
            const b = encoding.boundary;
            const idx = draws.index(b.len);
            break :blk .{ b.len, idx, b.ranks[@intCast(idx)] };
        },
        // Class 2 is log-uniform over the rank domain (design v0.3
        // §2.2, D14): bound R (0 for W = 64), value = rank. Replay is
        // `raw % R`, the same as class 3; a v1 class-2 value v <
        // min(R, 65536) replays unchanged (§2.5).
        else => blk: {
            const raw = if (class == 2) draws.rangeLogUniform(encoding.bits) else draws.range(encoding.domain_bound);
            break :blk .{ encoding.domain_bound, raw, raw };
        },
    };
    return .{
        .choices = .{ .{ .bound = 4, .value = class }, .{ .bound = bound, .value = value } },
        .rank = rank,
    };
}

pub fn sampleRecordedInteger(comptime T: type, seed: u64) IntegerReplay {
    var draws = source.ScalarRandom.init(seed);
    return sampleIntegerPair(T, &draws);
}

pub inline fn sampleScalar(comptime T: type, derived_seed: u64) T {
    if (T == void) return {};
    var draws = source.ScalarRandom.init(derived_seed);
    if (T == bool) return draws.range(2) != 0;
    return rankToValue(T, integerRank(T, &draws));
}

/// Draw the first three Xoshiro256++ words from sixteen independent seeds.
/// An integer needs at most three words unless bounded sampling rejects.
pub const ScalarBatch = struct {
    pub const supported = builtin.cpu.arch == .x86_64 and std.Target.x86.featureSetHas(builtin.cpu.features, .avx2);
    pub const len = 16;
    const Word = @Vector(len, u64);
    const step: Word = @splat(source.seed_step);

    fn Result(comptime T: type) type {
        const Rank = if (@typeInfo(T).int.bits <= 32) u32 else u64;
        return struct {
            seeds: Word,
            ranks: @Vector(len, Rank),
            rejected: @Vector(len, bool),

            pub inline fn value(self: @This(), comptime lane: usize) T {
                if (self.rejected[lane]) return sampleScalar(T, self.seeds[lane]);
                return rankToValue(T, self.ranks[lane]);
            }
        };
    }

    inline fn word(input: u64) Word {
        return @splat(input);
    }

    inline fn rotate(comptime shift: u6, input: Word) Word {
        return (input << word(shift)) | (input >> word(64 - @as(u7, shift)));
    }

    inline fn shifts(comptime distance: u6) @Vector(len, u6) {
        return @splat(distance);
    }

    const BoundedDraw = struct { index: Word, rejected: @Vector(len, bool) };

    inline fn boundedDraw(input: Word, comptime bound: u64) BoundedDraw {
        if (comptime std.math.isPowerOfTwo(bound)) {
            const index = if (bound == 1) word(0) else input >> shifts(64 - @as(u7, std.math.log2_int(u64, bound)));
            return .{ .index = index, .rejected = @splat(false) };
        }
        const low, const high = if (comptime std.math.isPowerOfTwo(bound - 1)) blk: {
            // (x << k) + x. The high part includes the carry out of
            // the low word, which is also used to check for rejection.
            const k = comptime @as(u7, std.math.log2_int(u64, bound - 1));
            const low = (input << shifts(k)) +% input;
            const carry: Word = @intFromBool(low < input);
            break :blk .{ low, (input >> shifts(64 - k)) +% carry };
        } else blk: {
            // Each 32-bit partial product fits u64 for these bounds.
            const bottom = (input & word(0xffffffff)) *% word(bound);
            const top = (input >> word(32)) *% word(bound);
            break :blk .{ (top << word(32)) +% bottom, (top +% (bottom >> word(32))) >> word(32) };
        };
        return .{ .index = high, .rejected = low < word((0 -% bound) % bound) };
    }

    inline fn boundaryRanksForIndices(comptime T: type, indices: Word) Word {
        const boundary = IntegerEncoding(T).boundary;
        // The ranks form two contiguous ranges, one starting at zero
        // and one ending at the largest rank. Small domains can join them.
        const offset, const split = comptime blk: {
            const offset = boundary.ranks[boundary.len - 1] - (boundary.len - 1);
            for (boundary.ranks[0..boundary.len], 0..) |rank, i| {
                if (rank != i) {
                    for (boundary.ranks[i..boundary.len], i..) |upper, j| {
                        std.debug.assert(upper == j + offset);
                    }
                    break :blk .{ offset, i };
                }
            }
            break :blk .{ 0, boundary.len };
        };
        return indices +% @select(u64, indices >= word(split), word(offset), word(0));
    }

    pub inline fn init(comptime T: type, seed: u64, attempt: u64) Result(T) {
        const offset: Word = comptime blk: {
            var offsets: Word = undefined;
            for (0..len) |lane| offsets[lane] = lane *% source.seed_step;
            break :blk offsets;
        };
        const base = seed +% (attempt *% source.seed_step);
        const seeds = source.mixSeedWords(word(base) +% offset);
        // Start the four independent mixes before finishing their rounds.
        const round0 = source.mixSeedFirstRound(seeds +% step);
        const round1 = source.mixSeedFirstRound(seeds +% (step *% word(2)));
        const round3 = source.mixSeedFirstRound(seeds +% (step *% word(4)));
        const round2 = source.mixSeedFirstRound(seeds +% (step *% word(3)));
        const initial0 = source.finishSeedMix(round0);
        const initial1 = source.finishSeedMix(round1);
        const initial3 = source.finishSeedMix(round3);
        const initial2 = source.finishSeedMix(round2);
        const first = rotate(23, initial0 +% initial3) +% initial0;
        const class = first >> word(62);
        const mixed = initial3 ^ initial1;
        const after0 = initial0 ^ mixed;
        const after3 = rotate(45, mixed);
        const second = rotate(23, after0 +% after3) +% after0;
        // Words 0 and 1 after the first step share the same two
        // original terms. Their XOR is just initial3 ^ initial2.
        const next0 = initial3 ^ initial2 ^ after3;
        const next_mix = next0 ^ after0;
        const third = rotate(23, next0 +% rotate(45, next_mix)) +% next0;

        const encoding = IntegerEncoding(T);
        const width_bound = @as(u64, encoding.bits) + 1;
        const width_draw = boundedDraw(second, width_bound);
        const widths = width_draw.index;
        // Keep a leading one followed by width - 1 random bits.
        // Clearing the word for width zero also makes its wrapped shift safe.
        const prefixed = (third >> word(1)) | word(1 << 63);
        const significant = @select(u64, widths == word(0), word(0), prefixed);
        const log_ranks = significant >> @as(@Vector(len, u6), @truncate(word(0) -% widths));
        const boundary = encoding.boundary;
        const boundary_draw = boundedDraw(second, boundary.len);
        const boundary_ranks = boundaryRanksForIndices(T, boundary_draw.index);
        const small_ranks = second >> word(@as(u64, 64) - @as(u64, @min(8, encoding.bits)));
        const full_ranks = second >> word(@as(u64, 64) - @as(u64, encoding.bits));
        const domain_ranks = @select(u64, class == word(2), log_ranks, full_ranks);
        const large_ranks = @select(u64, class == word(1), boundary_ranks, domain_ranks);
        const ranks = @select(u64, class == word(0), small_ranks, large_ranks);
        // A low product below the rejection threshold needs another
        // PRNG word. Replay that lane from its seed on the scalar path.
        const rejected = @select(bool, class == word(1), boundary_draw.rejected, @select(bool, class == word(2), width_draw.rejected, @as(@Vector(len, bool), @splat(false))));
        return .{ .seeds = seeds, .ranks = @truncate(ranks), .rejected = rejected };
    }
};

test "batch range scaling preserves the high product and rejection threshold" {
    const max = std.math.maxInt(u64);
    const edges = [_]u64{ 0, 1, max, max - 1, 0xffffffff, 0x100000000, 1 << 63, 0x947ec49bc8302ff9 };
    const inputs: ScalarBatch.Word = comptime blk: {
        var words: ScalarBatch.Word = undefined;
        for (0..ScalarBatch.len) |lane| words[lane] = edges[lane % edges.len];
        break :blk words;
    };
    inline for (.{ 1, 2, 3, 4, 6, 7, 9, 17, 32, 33, 64, 65 }) |raw_bound| {
        const bound: u64 = raw_bound;
        const drawn = ScalarBatch.boundedDraw(inputs, bound);
        const threshold = (0 -% bound) % bound;
        inline for (0..ScalarBatch.len) |lane| {
            const product = std.math.mulWide(u64, inputs[lane], bound);
            try std.testing.expectEqual(@as(u64, @truncate(product >> 64)), drawn.index[lane]);
            try std.testing.expectEqual(@as(u64, @truncate(product)) < threshold, drawn.rejected[lane]);
        }
    }
}

test "integer batches match independent scalar draws for every lane" {
    @setEvalBranchQuota(10_000);
    inline for (.{ u1, u2, i2, i3, i8, u16, i32, u32, i64, u64 }) |T| {
        for (0..1024) |i| {
            const seed = source.deriveSeed(42, @intCast(i));
            const attempt = std.math.maxInt(u64) - @as(u64, @intCast(i));
            const batch = ScalarBatch.init(T, seed, attempt);
            inline for (0..ScalarBatch.len) |lane| {
                const derived = source.deriveSeed(seed, attempt +% lane);
                try std.testing.expectEqual(derived, batch.seeds[lane]);
                try std.testing.expectEqual(sampleScalar(T, derived), batch.value(lane));
            }
        }
    }
}

// ---------------------------------------------------------------------
// Floats (design v0.2 §1): generation happens in rank space, where
// rank = 2a + sign and a is the magnitude bit pattern (exponent and
// mantissa with the sign bit removed). The rank order is a
// sign-interleaved magnitude order: within one sign it is monotone
// in |value| (subnormals, then normals, then infinity). It is NOT
// the numeric order across signs, and shrink only needs it to be a
// well-founded simplicity order (design v0.2 §1.1).
// ---------------------------------------------------------------------

fn floatParts(comptime T: type) struct { bits: u16, exp_bits: u16, mant_bits: u16 } {
    const bits: u16 = @typeInfo(T).float.bits;
    const mant_bits: u16 = switch (bits) {
        16 => 10,
        32 => 23,
        64 => 52,
        else => unreachable,
    };
    return .{ .bits = bits, .exp_bits = bits - mant_bits - 1, .mant_bits = mant_bits };
}

/// NaN magnitudes (exponent all ones, mantissa nonzero) collapse to
/// the infinity magnitude (design v0.2 §1.3): NaN makes every
/// comparison false, so generated NaNs would fail properties for
/// reasons unrelated to the value under test.
fn floatCanonicalMagnitude(comptime T: type, a: u64) u64 {
    const p = comptime floatParts(T);
    const exp_mask: u64 = (@as(u64, 1) << @intCast(p.exp_bits)) - 1;
    const exp = (a >> @intCast(p.mant_bits)) & exp_mask;
    const mant_mask: u64 = (@as(u64, 1) << @intCast(p.mant_bits)) - 1;
    if (exp == exp_mask and (a & mant_mask) != 0) {
        return exp_mask << @intCast(p.mant_bits);
    }
    return a;
}

fn floatRankToValue(comptime T: type, rank: u64) T {
    const p = comptime floatParts(T);
    const a = floatCanonicalMagnitude(T, rank >> 1);
    const U = @Int(.unsigned, p.bits);
    const bits: U = @intCast(((rank & 1) << @intCast(p.bits - 1)) | a);
    return @bitCast(bits);
}

fn floatValueToRank(comptime T: type, value: T) u64 {
    const p = comptime floatParts(T);
    const U = @Int(.unsigned, p.bits);
    const bits: u64 = @as(U, @bitCast(value));
    const sign = bits >> @intCast(p.bits - 1);
    const mag_mask: u64 = (@as(u64, 1) << @intCast(p.bits - 1)) - 1;
    const a = floatCanonicalMagnitude(T, bits & mag_mask);
    return 2 * a + sign;
}

fn sortDedupRanks(ranks: []u64) usize {
    // insertion sort, ascending, with duplicates removed in place
    var len: usize = 0;
    for (ranks) |r| {
        var dup = false;
        for (ranks[0..len]) |existing| {
            if (existing == r) dup = true;
        }
        if (dup) continue;
        var i = len;
        while (i > 0 and ranks[i - 1] > r) : (i -= 1) {
            ranks[i] = ranks[i - 1];
        }
        ranks[i] = r;
        len += 1;
    }
    return len;
}

/// Class 0 (design v0.2 §1.2): the exact small integers -16..16 as
/// ranks, sorted ascending (so index 0 is +0.0).
fn floatSmallIntRanks(comptime T: type) struct { ranks: [33]u64, len: usize } {
    @setEvalBranchQuota(100_000);
    var ranks: [33]u64 = undefined;
    for (0..33) |i| {
        const k: i32 = @as(i32, @intCast(i)) - 16;
        ranks[i] = floatValueToRank(T, @floatFromInt(k));
    }
    const len = sortDedupRanks(&ranks);
    return .{ .ranks = ranks, .len = len };
}

/// Class 1 (design v0.2 §1.2): the boundary set — both signed zeros,
/// small exact landmarks, the largest finite value, the smallest
/// normal, the smallest subnormal and both infinities — as ranks,
/// sorted ascending.
fn floatBoundaryRanks(comptime T: type) struct { ranks: [14]u64, len: usize } {
    @setEvalBranchQuota(100_000);
    const p = comptime floatParts(T);
    const exp_mask: u64 = (@as(u64, 1) << @intCast(p.exp_bits)) - 1;
    const mant_mask: u64 = (@as(u64, 1) << @intCast(p.mant_bits)) - 1;
    const bias: u64 = (@as(u64, 1) << @intCast(p.exp_bits - 1)) - 1;
    const a_one: u64 = bias << @intCast(p.mant_bits);
    const a_two: u64 = (bias + 1) << @intCast(p.mant_bits);
    const a_half: u64 = (bias - 1) << @intCast(p.mant_bits);
    const a_max_finite: u64 = ((exp_mask - 1) << @intCast(p.mant_bits)) | mant_mask;
    const a_min_normal: u64 = @as(u64, 1) << @intCast(p.mant_bits);
    const a_inf: u64 = exp_mask << @intCast(p.mant_bits);
    // Candidate list (sign, magnitude): both zeros, +-1,
    // +-2, +-0.5, +-max finite, +min normal, +min subnormal, +-inf.
    const candidates = [14][2]u64{
        .{ 0, 0 },            .{ 1, 0 },
        .{ 0, a_one },        .{ 1, a_one },
        .{ 0, a_two },        .{ 1, a_two },
        .{ 0, a_half },       .{ 1, a_half },
        .{ 0, a_max_finite }, .{ 1, a_max_finite },
        .{ 0, a_min_normal }, .{ 0, 1 },
        .{ 0, a_inf },        .{ 1, a_inf },
    };
    var ranks: [14]u64 = undefined;
    for (candidates, 0..) |c, i| {
        ranks[i] = 2 * c[1] + c[0];
    }
    const len = sortDedupRanks(&ranks);
    return .{ .ranks = ranks, .len = len };
}

/// Class 2 (design v0.2 §1.2): the dyadic grid k/8 for k in
/// -1024..1024 — exactly representable in f16/f32/f64. The ranks
/// come out sorted by construction: magnitude grows with |k|, and
/// for equal magnitudes the positive rank (2a) precedes the
/// negative one (2a + 1).
fn floatGridRanks(comptime T: type) struct { ranks: [2049]u64, len: usize } {
    @setEvalBranchQuota(100_000);
    var ranks: [2049]u64 = undefined;
    ranks[0] = 0; // k = 0
    for (1..1025) |k| {
        const kf: T = @floatFromInt(@as(i32, @intCast(k)));
        const v = kf / 8;
        ranks[2 * k - 1] = floatValueToRank(T, v);
        ranks[2 * k] = floatValueToRank(T, -v);
    }
    return .{ .ranks = ranks, .len = 2049 };
}

fn generateFloat(comptime T: type, ctx: *GenContext) !T {
    const bits: u16 = @typeInfo(T).float.bits;
    if (bits != 16 and bits != 32 and bits != 64) {
        @compileError("zigprop: only f16, f32 and f64 are generated (f80/f128 need " ++
            "a wider semantic key design): " ++ @typeName(T));
    }
    // Rank domain R = 2^bits; the draw bound is R itself, or the
    // sentinel bound 0 when bits == 64.
    const pair_start = ctx.impl.src.recorded.items.len;
    // Five classes since v0.3 (design §2.3, D15): class 4 is moderate
    // magnitudes. A v1 class value c < 4 replays as c % 5 = c (§2.5).
    const class = ctx.impl.src.range(5); // the class draw is always consumed
    const rank: u64 = switch (class) {
        0 => blk: {
            const l = comptime floatSmallIntRanks(T);
            const idx = ctx.impl.src.index(l.len);
            break :blk l.ranks[@intCast(idx)];
        },
        1 => blk: {
            const l = comptime floatBoundaryRanks(T);
            const idx = ctx.impl.src.index(l.len);
            break :blk l.ranks[@intCast(idx)];
        },
        2 => blk: {
            const l = comptime floatGridRanks(T);
            const idx = ctx.impl.src.index(l.len);
            break :blk l.ranks[@intCast(idx)];
        },
        3 => ctx.impl.src.range(if (bits == 64) 0 else @as(u64, 1) << @intCast(bits)),
        // Class 4: moderate magnitudes, sampled non-uniformly in random
        // mode; recorded and replayed exactly like class 3 (the
        // canonical form stays class 3, so P4 ratchets 4 -> 3).
        else => ctx.impl.src.rangeModerateFloat(bits),
    };
    const value = floatRankToValue(T, rank);
    // The pair is annotated with the rank of the value actually
    // produced: a drawn NaN pattern collapses to infinity, whose
    // canonical rank differs from the drawn rank (design v0.2
    // §1.3, MF3). Boundary-class and remapped infinities therefore
    // share one key, and P4's "current rank" is unique.
    ctx.impl.src.annotatePair(pair_start, floatValueToRank(T, value));
    return value;
}

// ---------------------------------------------------------------------
// Tagged unions (design v0.2 §2): a tag draw (an ordinary index
// draw over the declared variants), then the payload's own draws.
// The tag is a semantic distinction, not a re-expressible encoding,
// so it gets no pair annotation and no P4 treatment: under the
// key-sequence acceptance rule the number of keys decides first
// and the tag index only breaks ties (design v0.2 §2.2).
// ---------------------------------------------------------------------

fn generateUnion(comptime T: type, ctx: *GenContext, path: anytype) GenerationError!T {
    const un = @typeInfo(T).@"union";
    if (un.tag_type == null) {
        @compileError("zigprop: untagged unions are not generated: " ++ @typeName(T) ++
            " (declare the union with an enum tag)");
    }
    if (un.field_names.len == 0) {
        @compileError("zigprop: unions with no variants are not generated: " ++ @typeName(T));
    }
    // Only the named variants are generated; a non-exhaustive tag
    // enum's unnamed values never appear (the same rule as enums).
    const idx = ctx.impl.src.index(un.field_names.len);
    inline for (un.field_names, un.field_types, 0..) |name, Payload, i| {
        if (idx == i) {
            if (Payload == void) {
                return @unionInit(T, name, {});
            }
            return @unionInit(T, name, try generateRec(Payload, ctx, path));
        }
    }
    unreachable; // the tag draw is in range by construction
}

fn generateEnum(comptime T: type, ctx: *GenContext) !T {
    const info = @typeInfo(T).@"enum";
    if (info.field_names.len == 0) {
        @compileError("zigprop: cannot generate an empty enum: " ++ @typeName(T));
    }
    // Non-exhaustive enums generate only their named fields (design §4);
    // the value used is the field's declared tag value.
    const idx = ctx.impl.src.index(info.field_names.len);
    inline for (info.field_values, 0..) |v, i| {
        if (idx == i) return @fromBackingInt(@intCast(v));
    }
    unreachable;
}
