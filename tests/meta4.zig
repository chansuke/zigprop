//! Milestone 4 follow-up: the rank-normalized acceptance rule and
//! the P4 re-expression pass (design §6, v2.1).
//!
//! The §9 T1 target exposed the trap these tests pin: an integer
//! discovered in the boundary class (or diverted into it) could not
//! shrink to the true minimum 2^28, because choice-value shortlex
//! ranks the boundary encoding [1, idx] below [3, 2^28] while the
//! boundary class cannot even represent 2^28.

const std = @import("std");
const zigprop = @import("zigprop");
const Choice = zigprop.Choice;
const GenContext = zigprop.GenContext;

fn belowVarintLimit(x: u32) bool {
    return x < 268435456; // 2^28
}

fn replayValue(choices: []const Choice) !u32 {
    var src = zigprop.internal.Source.initReplay(std.testing.allocator, choices, 100_000);
    defer src.deinit();
    var ctx_state: zigprop.internal.GenState = undefined;
    var ctx = zigprop.internal.genContextForTest(&ctx_state, &src, std.testing.allocator, .{});
    return zigprop.generate(u32, &ctx);
}

test "v2.1: integer pairs are annotated with the value rank as key" {
    // [1, 2] = boundary class, index 2 -> value 2^32 - 2.
    const seq = [_]Choice{ .{ .bound = 4, .value = 1 }, .{ .bound = 4, .value = 2 } };
    var src = zigprop.internal.Source.initReplay(std.testing.allocator, &seq, 100_000);
    defer src.deinit();
    var ctx_state: zigprop.internal.GenState = undefined;
    var ctx = zigprop.internal.genContextForTest(&ctx_state, &src, std.testing.allocator, .{});
    const v = try zigprop.generate(u32, &ctx);
    try std.testing.expectEqual(@as(u32, 4294967294), v);
    try std.testing.expectEqual(@as(u64, 4294967294), src.recorded_keys.items[0]);
    try std.testing.expect(!src.recorded_skip.items[0]);
    try std.testing.expect(src.recorded_skip.items[1]);
}

test "batched integer replay matches scalar replay including padding and budget limits" {
    const a = std.testing.allocator;
    const max = std.math.maxInt(u64);
    const values = [_]u64{ 4, 257, 1, max, 2, max, 3, max, 9, 13 };
    inline for (.{ u1, i8, u32, i64, u64 }) |Int| {
        inline for (.{ [5]Int, []const Int }) |Collection| {
            const prefix: []const u64 = if (@typeInfo(Collection) == .array) &.{} else &.{5};
            const raw = prefix ++ values;
            var choices: [raw.len]Choice = undefined;
            for (raw, &choices) |v, *c| c.* = .{ .bound = 0, .value = v };
            for ([_]usize{ raw.len, raw.len - 1, raw.len - 2, prefix.len }) |input_len| {
                for ([_]usize{ raw.len, raw.len - 1 }) |budget| {
                    var arena: std.heap.ArenaAllocator = .init(a);
                    defer arena.deinit();
                    var scalar = zigprop.internal.Source.initReplay(a, choices[0..input_len], budget);
                    defer scalar.deinit();
                    var batched = zigprop.internal.Source.initReplayValues(a, raw[0..input_len], budget);
                    defer batched.deinit();
                    var scalar_state: zigprop.internal.GenState = undefined;
                    var batch_state: zigprop.internal.GenState = undefined;
                    var scalar_ctx = zigprop.internal.genContextForTest(&scalar_state, &scalar, arena.allocator(), .{});
                    var batch_ctx = zigprop.internal.genContextForTest(&batch_state, &batched, arena.allocator(), .{});
                    const expected = try zigprop.generate(Collection, &scalar_ctx);
                    const actual = try zigprop.generate(Collection, &batch_ctx);
                    try std.testing.expectEqualSlices(Int, expected[0..], actual[0..]);
                    try std.testing.expectEqualSlices(Choice, scalar.recorded.items, batched.recorded.items);
                    try std.testing.expectEqualSlices(u64, scalar.recorded_keys.items, batched.recorded_keys.items);
                    try std.testing.expectEqualSlices(bool, scalar.recorded_skip.items, batched.recorded_skip.items);
                    try std.testing.expectEqualDeep(scalar.recorded_spans.items, batched.recorded_spans.items);
                    try std.testing.expectEqual(scalar.pos, batched.pos);
                    try std.testing.expectEqual(scalar.draws, batched.draws);
                    try std.testing.expectEqual(scalar.exhausted, batched.exhausted);
                    try std.testing.expectEqual(scalar.limit_exceeded, batched.limit_exceeded);
                    try std.testing.expectEqual(scalar_state.elements_generated, batch_state.elements_generated);

                    var display = zigprop.internal.Source.initDisplayReplay(a, choices[0..input_len], budget);
                    defer display.deinit();
                    var display_state: zigprop.internal.GenState = undefined;
                    var display_ctx = zigprop.internal.genContextForTest(&display_state, &display, arena.allocator(), .{});
                    const rendered = try zigprop.generate(Collection, &display_ctx);
                    try std.testing.expectEqualSlices(Int, expected[0..], rendered[0..]);
                    try std.testing.expectEqual(scalar.pos, display.pos);
                    try std.testing.expectEqual(scalar.draws, display.draws);
                    try std.testing.expectEqual(scalar.exhausted, display.exhausted);
                    try std.testing.expectEqual(scalar.limit_exceeded, display.limit_exceeded);
                    try std.testing.expectEqual(scalar_state.elements_generated, display_state.elements_generated);
                    try std.testing.expectEqual(@as(usize, 0), display.recorded.items.len);
                    try std.testing.expectEqual(@as(usize, 0), display.recorded_spans.items.len);

                    for (0..input_len + 1) |split| {
                        const parts = [_][]const Choice{ choices[0..split], &.{}, choices[split..input_len] };
                        batched.resetReplayParts(&parts);
                        batch_ctx = zigprop.internal.genContextForTest(&batch_state, &batched, arena.allocator(), .{});
                        const spliced = try zigprop.generate(Collection, &batch_ctx);
                        try std.testing.expectEqualSlices(Int, expected[0..], spliced[0..]);
                        try std.testing.expectEqualSlices(Choice, scalar.recorded.items, batched.recorded.items);
                        try std.testing.expectEqualSlices(u64, scalar.recorded_keys.items, batched.recorded_keys.items);
                        try std.testing.expectEqualSlices(bool, scalar.recorded_skip.items, batched.recorded_skip.items);
                        try std.testing.expectEqualDeep(scalar.recorded_spans.items, batched.recorded_spans.items);
                        try std.testing.expectEqual(scalar.pos, batched.pos);
                        try std.testing.expectEqual(scalar.draws, batched.draws);
                        try std.testing.expectEqual(scalar.exhausted, batched.exhausted);
                        try std.testing.expectEqual(scalar.limit_exceeded, batched.limit_exceeded);
                        try std.testing.expectEqual(scalar_state.elements_generated, batch_state.elements_generated);
                    }
                }
            }
        }
    }
}

const ReplayArray = [24]i32;
const PropertyTrace = struct {
    calls: usize = 0,
    digest: u64 = 0,

    fn check(self: *PropertyTrace, values: ReplayArray) bool {
        self.calls += 1;
        var sum: i64 = 0;
        for (values) |v| {
            sum += v;
            self.digest = self.digest *% 31 +% @as(u32, @bitCast(v));
        }
        return @abs(sum) < 500;
    }
};

var plain_trace: PropertyTrace = .{};

fn checkPlainArray(values: ReplayArray) bool {
    return plain_trace.check(values);
}

fn checkArrayWithContext(trace: *PropertyTrace, _: *zigprop.Case, values: ReplayArray) anyerror!bool {
    return trace.check(values);
}

test "incremental chunk replay preserves the property call sequence and final trace" {
    const a = std.testing.allocator;
    for (0..4) |seed| {
        for ([_]usize{ 0, 1, 100, 2_000 }) |budget| {
            plain_trace = .{};
            var general_trace: PropertyTrace = .{};
            const config: zigprop.Config = .{ .seed = @intCast(seed), .shrink_budget = budget };
            var plain = try zigprop.check(a, ReplayArray, checkPlainArray, config);
            defer plain.deinit();
            var general = try zigprop.checkWith(a, ReplayArray, *PropertyTrace, &general_trace, null, checkArrayWithContext, config);
            defer general.deinit();
            try std.testing.expect(plain == .failed and general == .failed);
            try std.testing.expectEqualDeep(plain_trace, general_trace);
            try std.testing.expectEqualDeep(plain.failed.origin, general.failed.origin);
            try std.testing.expectEqualSlices(Choice, plain.failed.choices, general.failed.choices);
            try std.testing.expectEqualSlices(Choice, plain.failed.shrunk_choices, general.failed.shrunk_choices);
            try std.testing.expectEqual(plain.failed.shrink_outcome, general.failed.shrink_outcome);
            try std.testing.expectEqual(plain.failed.shrink_evaluations, general.failed.shrink_evaluations);
        }
    }
}

fn DeletionTrace(comptime T: type) type {
    return struct {
        const Self = @This();
        var plain: Self = .{};
        calls: usize = 0,
        digest: u64 = 0,
        always_fail: bool = false,

        fn row(self: *Self, items: []i32, sum: *i64) void {
            self.digest = self.digest *% 31 +% items.len;
            for (items) |*item| {
                sum.* += item.*;
                self.digest = self.digest *% 31 +% @as(u32, @bitCast(item.*));
                item.* = 0;
            }
        }

        fn check(self: *Self, value: T) bool {
            self.calls += 1;
            var sum: i64 = 0;
            if (T == []i32) self.row(value, &sum) else {
                self.digest = self.digest *% 31 +% value.len;
                for (value) |*items| {
                    self.row(items.*, &sum);
                    items.* = items.*[0..0];
                }
            }
            return !self.always_fail and @abs(sum) < 500;
        }

        fn checkPlain(value: T) bool {
            return plain.check(value);
        }

        fn checkWithContext(self: *Self, _: *zigprop.Case, value: T) anyerror!bool {
            return self.check(value);
        }
    };
}

test "integer slice deletion and editing preserve replay and isolate property mutations" {
    const a = std.testing.allocator;
    inline for (.{ []i32, [][]i32 }) |T| {
        const Trace = DeletionTrace(T);
        for (0..6) |seed| {
            for ([_]usize{ 0, 1, 64, 2_000 }) |budget| {
                Trace.plain = .{};
                var general_trace: Trace = .{};
                const config: zigprop.Config = .{
                    .seed = @intCast(seed),
                    .shrink_budget = budget,
                    .limits = .{ .max_len = 5, .max_total_elements = 18 },
                };
                var plain = try zigprop.check(a, T, Trace.checkPlain, config);
                defer plain.deinit();
                var general = try zigprop.checkWith(a, T, *Trace, &general_trace, null, Trace.checkWithContext, config);
                defer general.deinit();
                try std.testing.expect(plain == .failed and general == .failed);
                try std.testing.expectEqualDeep(Trace.plain, general_trace);
                try std.testing.expectEqualDeep(plain.failed.origin, general.failed.origin);
                try std.testing.expectEqualSlices(Choice, plain.failed.choices, general.failed.choices);
                try std.testing.expectEqualSlices(Choice, plain.failed.shrunk_choices, general.failed.shrunk_choices);
                try std.testing.expectEqualStrings(plain.failed.shrunk_value, general.failed.shrunk_value);
                try std.testing.expectEqual(plain.failed.shrink_outcome, general.failed.shrink_outcome);
                try std.testing.expectEqual(plain.failed.shrink_evaluations, general.failed.shrink_evaluations);
            }
        }
    }
}

test "nested slice deletion preserves every candidate across empty rows and budget boundaries" {
    const Trace = struct {
        const Snapshot = struct { entries: [15]i32 = @splat(0) };
        var plain: @This() = .{};
        snapshots: [97]Snapshot = undefined,
        calls: usize = 0,

        fn check(self: *@This(), rows: [][]i32) bool {
            var snapshot: Snapshot = .{};
            snapshot.entries[0] = @intCast(rows.len);
            var offset: usize = 1;
            var sum: i64 = 0;
            for (rows) |*row| {
                snapshot.entries[offset] = @intCast(row.len);
                offset += 1;
                for (row.*) |*item| {
                    snapshot.entries[offset] = item.*;
                    offset += 1;
                    sum += item.*;
                    item.* = 0;
                }
                row.* = row.*[0..0];
            }
            self.snapshots[self.calls] = snapshot;
            self.calls += 1;
            return sum < 7000;
        }

        fn checkPlain(rows: [][]i32) bool {
            return plain.check(rows);
        }

        fn checkContext(self: *@This(), _: *zigprop.Case, rows: [][]i32) anyerror!bool {
            return self.check(rows);
        }
    };
    const allocator = std.testing.allocator;
    const entries = [_]zigprop.Regression{.{
        .id = "mixed rows",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 4, 2, 3, 8000, 0, 20, 0, 2, 3, 6400, 0, 40, 1, 0, 64 },
    }};
    for (0..97) |budget| {
        Trace.plain = .{};
        var general_trace: Trace = .{};
        const config: zigprop.Config = .{
            .regressions = &entries,
            .regression_id = "mixed rows",
            .shrink_budget = budget,
            .limits = .{ .max_len = 4, .max_total_elements = 14 },
        };
        var plain = try zigprop.check(allocator, [][]i32, Trace.checkPlain, config);
        defer plain.deinit();
        var general = try zigprop.checkWith(allocator, [][]i32, *Trace, &general_trace, null, Trace.checkContext, config);
        defer general.deinit();
        try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
        try std.testing.expectEqualDeep(general_trace.snapshots[0..general_trace.calls], Trace.plain.snapshots[0..Trace.plain.calls]);
        try std.testing.expectEqualDeep(general, plain);
    }
}

test "deferring nested integer spans preserves random shrink reports and callbacks" {
    const T = [][]i32;
    const Trace = DeletionTrace(T);
    const allocator = std.testing.allocator;
    var exercised_large_trace = false;
    for (0..6) |seed| {
        for ([_]usize{ 7, 8, 64, 2_000 }) |budget| {
            Trace.plain = .{};
            var general_trace: Trace = .{};
            const config: zigprop.Config = .{
                .seed = @intCast(seed),
                .shrink_budget = budget,
                .limits = .{ .max_len = 32 },
            };
            var plain = try zigprop.check(allocator, T, Trace.checkPlain, config);
            defer plain.deinit();
            var general = try zigprop.checkWith(allocator, T, *Trace, &general_trace, null, Trace.checkWithContext, config);
            defer general.deinit();
            try std.testing.expect(plain == .failed and general == .failed);
            exercised_large_trace = exercised_large_trace or plain.failed.choices.len > 64;
            try std.testing.expectEqualDeep(general_trace, Trace.plain);
            var expected = general.failed;
            var actual = plain.failed;
            expected.payload_storage = null;
            actual.payload_storage = null;
            try std.testing.expectEqualDeep(expected, actual);
        }
    }
    try std.testing.expect(exercised_large_trace);
}

test "wide integer slice deletion isolates input mutations and preserves the accepted trace" {
    const Trace = DeletionTrace([][]i32);
    const allocator = std.testing.allocator;
    const fixtures = [_]struct { rows: usize, rank: u64, remaining_after_eight: u64, always_fail: bool = false }{
        .{ .rows = 20, .rank = 16, .remaining_after_eight = 12, .always_fail = true },
        .{ .rows = 48, .rank = 32, .remaining_after_eight = 40 },
        .{ .rows = 65, .rank = 16, .remaining_after_eight = 63 },
    };
    for (fixtures) |fixture| {
        var storage: [1 + 3 * 65]u64 = undefined;
        const raw = storage[0 .. 1 + 3 * fixture.rows];
        raw[0] = fixture.rows;
        for (0..fixture.rows) |i| raw[1 + 3 * i ..][0..3].* = .{ 1, 3, fixture.rank };
        const entries = [_]zigprop.Regression{.{
            .id = "wide",
            .gen_version = zigprop.generator_version,
            .choices = raw,
        }};
        for ([_]usize{ 8, fixture.rows, 140 }) |budget| {
            Trace.plain = .{ .always_fail = fixture.always_fail };
            var general_trace: Trace = .{ .always_fail = fixture.always_fail };
            const config: zigprop.Config = .{
                .regressions = &entries,
                .regression_id = "wide",
                .shrink_budget = budget,
                .limits = .{ .max_len = fixture.rows },
            };
            var plain = try zigprop.check(allocator, [][]i32, Trace.checkPlain, config);
            defer plain.deinit();
            var general = try zigprop.checkWith(allocator, [][]i32, *Trace, &general_trace, null, Trace.checkWithContext, config);
            defer general.deinit();
            try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
            if (budget == 8) try std.testing.expectEqual(fixture.remaining_after_eight, plain.failed.shrunk_choices[0].value);
            if (fixture.always_fail and budget >= fixture.rows) {
                try std.testing.expectEqual(@as(usize, 1), plain.failed.shrunk_choices.len);
                try std.testing.expectEqual(@as(u64, 0), plain.failed.shrunk_choices[0].value);
            }
            try std.testing.expectEqualDeep(general_trace, Trace.plain);
            // Compare the reports without the allocator's backing
            // buffer, which can differ even when every field agrees.
            try std.testing.expect(general == .failed);
            var expected = general.failed;
            var actual = plain.failed;
            expected.payload_storage = null;
            actual.payload_storage = null;
            try std.testing.expectEqualDeep(expected, actual);
        }
    }
}

test "short nested candidates still discard when padding exceeds a generation limit" {
    const Trace = DeletionTrace([][]i32);
    const allocator = std.testing.allocator;
    const entries = [_]zigprop.Regression{.{
        .id = "singleton",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 1, 1, 3, 16000 },
    }};
    for ([_]usize{ 4, 5, 7, 16 }) |draws| {
        for ([_]usize{ 0, 1, 3, 32, 256 }) |budget| {
            Trace.plain = .{};
            var general_trace: Trace = .{};
            const config: zigprop.Config = .{
                .regressions = &entries,
                .regression_id = "singleton",
                .shrink_budget = budget,
                .limits = .{ .max_len = 4, .max_draws = draws, .max_total_elements = 5 },
            };
            var plain = try zigprop.check(allocator, [][]i32, Trace.checkPlain, config);
            defer plain.deinit();
            var general = try zigprop.checkWith(allocator, [][]i32, *Trace, &general_trace, null, Trace.checkWithContext, config);
            defer general.deinit();
            try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
            try std.testing.expectEqualDeep(general_trace, Trace.plain);
            try std.testing.expectEqualDeep(general, plain);
        }
    }
}

test "a nested integer can reexpress its boundary choice and decrease its rank" {
    const entries = [_]zigprop.Regression{.{
        .id = "boundary row",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 1, 1, 1, 2 },
    }};
    const property = struct {
        fn check(rows: [][]u32) bool {
            for (rows) |row| {
                for (row) |value| {
                    if (!belowVarintLimit(value)) return false;
                }
            }
            return true;
        }
    }.check;
    var report = try zigprop.check(std.testing.allocator, [][]u32, property, .{
        .regressions = &entries,
        .regression_id = "boundary row",
        .limits = .{ .max_len = 16 },
    });
    defer report.deinit();
    try std.testing.expect(report == .failed and report.failed.origin == .regression);
    try std.testing.expectEqualSlices(Choice, &.{
        .{ .bound = 17, .value = 1 },
        .{ .bound = 17, .value = 1 },
        .{ .bound = 4, .value = 3 },
        .{ .bound = 1 << 32, .value = 1 << 28 },
    }, report.failed.shrunk_choices);
}

test "small nested slice shrink replay matches the generic path at generation limits" {
    const T = [][]i32;
    const Trace = DeletionTrace(T);
    const allocator = std.testing.allocator;
    const entries = [_]zigprop.Regression{.{
        .id = "rows",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 3, 0, 2, 3, 4000, 0, 20, 1, 3, 1200 },
    }};
    for ([_]usize{ 1, 16, 64, 2_000 }) |budget| {
        Trace.plain = .{};
        var general_trace: Trace = .{};
        const config: zigprop.Config = .{
            .regressions = &entries,
            .regression_id = "rows",
            .shrink_budget = budget,
            .limits = .{ .max_len = 3, .max_draws = 10, .max_total_elements = 6 },
        };
        var plain = try zigprop.check(allocator, T, Trace.checkPlain, config);
        defer plain.deinit();
        var general = try zigprop.checkWith(allocator, T, *Trace, &general_trace, null, Trace.checkWithContext, config);
        defer general.deinit();
        try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
        try std.testing.expectEqualDeep(Trace.plain, general_trace);
        try std.testing.expectEqualDeep(plain, general);
    }
}

fn ScalarTrace(comptime T: type) type {
    return struct {
        const Self = @This();
        var plain: Self = .{};
        calls: usize = 0,
        digest: u64 = 0,
        always_pass: bool = false,

        fn testValue(self: *Self, value: T) bool {
            const bits: u64 = if (T == void) 0 else if (T == bool)
                @intFromBool(value)
            else
                @truncate(@as(u128, @bitCast(@as(i128, value))));
            self.calls += 1;
            self.digest = self.digest *% 31 +% bits;
            return self.always_pass or bits & 3 != 0;
        }

        fn checkPlain(value: T) bool {
            return plain.testValue(value);
        }

        fn checkWithContext(self: *Self, _: *zigprop.Case, value: T) anyerror!bool {
            return self.testValue(value);
        }
    };
}

test "unrecorded scalar search matches recorded search and records the first failure" {
    const a = std.testing.allocator;
    inline for (.{ void, bool, u1, i8, u32, i64, u64 }) |T| {
        const Trace = ScalarTrace(T);
        for ([_]bool{ false, true }) |always_pass| {
            for ([_]usize{ 1, 2 }) |draws| {
                for (0..8) |seed| {
                    Trace.plain = .{ .always_pass = always_pass };
                    var general_trace: Trace = .{ .always_pass = always_pass };
                    const config: zigprop.Config = .{
                        .seed = @intCast(seed),
                        .max_cases = 20,
                        .max_discards = 4,
                        .limits = .{ .max_draws = draws },
                    };
                    var plain = try zigprop.check(a, T, Trace.checkPlain, config);
                    defer plain.deinit();
                    var general = try zigprop.checkWith(a, T, *Trace, &general_trace, null, Trace.checkWithContext, config);
                    defer general.deinit();
                    try std.testing.expectEqualDeep(Trace.plain, general_trace);
                    try std.testing.expectEqualDeep(plain, general);
                }
            }
        }
    }
}

test "integer checks accept a runtime-selected property" {
    const Props = struct {
        fn small(value: u32) bool {
            return value < 1000;
        }

        fn medium(value: u32) bool {
            return value < 65_536;
        }

        noinline fn select(seed: usize) *const fn (u32) bool {
            return if (seed % 2 == 0) &small else &medium;
        }
    };
    const allocator = std.testing.allocator;
    for (0..8) |seed| {
        const config: zigprop.Config = .{ .seed = seed, .shrink_budget = 64 };
        var known = if (seed % 2 == 0)
            try zigprop.check(allocator, u32, Props.small, config)
        else
            try zigprop.check(allocator, u32, Props.medium, config);
        defer known.deinit();
        var selected = try zigprop.check(allocator, u32, Props.select(seed), config);
        defer selected.deinit();
        try std.testing.expectEqualDeep(known, selected);
    }
}

test "integer search preserves every input and stops at the first stateful failure" {
    const Trace = struct {
        var plain: @This() = undefined;
        stop_at: usize,
        len: usize = 0,
        values: [70]u64 = undefined,

        fn check(self: *@This(), value: u64) bool {
            const index = self.len;
            self.values[index] = value;
            self.len += 1;
            return index != self.stop_at;
        }

        fn checkPlain(value: u64) bool {
            return plain.check(value);
        }

        fn checkContext(self: *@This(), _: *zigprop.Case, value: u64) anyerror!bool {
            return self.check(value);
        }
    };
    const allocator = std.testing.allocator;
    for ([_]u64{ 0, 42, std.math.maxInt(u64) }) |seed| {
        for ([_]usize{ 1, 4, 70 }) |max_cases| {
            for (0..max_cases + 1) |stop_at| {
                Trace.plain = .{ .stop_at = stop_at };
                var recorded: Trace = .{ .stop_at = stop_at };
                const config: zigprop.Config = .{ .seed = seed, .max_cases = max_cases, .shrink_budget = 0 };
                var plain = try zigprop.check(allocator, u64, Trace.checkPlain, config);
                defer plain.deinit();
                var general = try zigprop.checkWith(allocator, u64, *Trace, &recorded, null, Trace.checkContext, config);
                defer general.deinit();
                if (stop_at < config.max_cases) {
                    try std.testing.expect(plain == .failed and plain.failed.origin == .random);
                    try std.testing.expectEqual(stop_at, plain.failed.origin.random.attempt_index);
                    try std.testing.expectEqual(stop_at + 1, Trace.plain.len);
                } else {
                    try std.testing.expectEqual(config.max_cases, plain.passed.cases);
                }
                try std.testing.expectEqualSlices(u64, recorded.values[0..recorded.len], Trace.plain.values[0..Trace.plain.len]);
                try std.testing.expectEqualDeep(general, plain);
            }
        }
    }
}

test "integer shrink replay matches the generic path for regressions and tight budgets" {
    const allocator = std.testing.allocator;
    inline for (.{ i32, u32 }) |T| {
        const Trace = ScalarTrace(T);
        for ([_][2]u64{ .{ 0, 8 }, .{ 1, 0 }, .{ 2, 8 }, .{ 3, 4_000_000_000 } }) |choices| {
            const entries = [_]zigprop.Regression{.{
                .id = "integer",
                .gen_version = zigprop.generator_version,
                .choices = &choices,
            }};
            for ([_]usize{ 0, 1, 2, 8, 64, 2_000 }) |budget| {
                Trace.plain = .{};
                var general_trace: Trace = .{};
                const config: zigprop.Config = .{
                    .regressions = &entries,
                    .regression_id = "integer",
                    .shrink_budget = budget,
                    .limits = .{ .max_draws = 2 },
                };
                var plain = try zigprop.check(allocator, T, Trace.checkPlain, config);
                defer plain.deinit();
                var general = try zigprop.checkWith(allocator, T, *Trace, &general_trace, null, Trace.checkWithContext, config);
                defer general.deinit();
                try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
                try std.testing.expectEqualDeep(Trace.plain, general_trace);
                try std.testing.expectEqualDeep(plain, general);
            }
        }
    }
}

test "integer shrink preserves every callback at the evaluation budget boundary" {
    const Trace = struct {
        var plain: @This() = .{};
        values: [256]u32 = undefined,
        len: usize = 0,

        fn check(self: *@This(), value: u32) bool {
            self.values[self.len] = value;
            self.len += 1;
            return value < 1000 or self.len % 5 == 0;
        }

        fn checkPlain(value: u32) bool {
            return plain.check(value);
        }

        fn checkContext(self: *@This(), _: *zigprop.Case, value: u32) anyerror!bool {
            return self.check(value);
        }
    };
    const allocator = std.testing.allocator;
    const entries = [_]zigprop.Regression{.{
        .id = "ordered",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 1, 2 },
    }};
    for (0..256) |budget| {
        Trace.plain = .{};
        var general_trace: Trace = .{};
        const config: zigprop.Config = .{
            .regressions = &entries,
            .regression_id = "ordered",
            .shrink_budget = budget,
        };
        var plain = try zigprop.check(allocator, u32, Trace.checkPlain, config);
        defer plain.deinit();
        var general = try zigprop.checkWith(allocator, u32, *Trace, &general_trace, null, Trace.checkContext, config);
        defer general.deinit();
        try std.testing.expect(plain == .failed and plain.failed.origin == .regression);
        try std.testing.expectEqualSlices(u32, Trace.plain.values[0..Trace.plain.len], general_trace.values[0..general_trace.len]);
        try std.testing.expectEqualDeep(plain, general);
    }
}

test "a small failure report needs one caller allocation and owns its contents" {
    var backing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const entries = [_]zigprop.Regression{.{
        .id = "packed",
        .gen_version = zigprop.generator_version,
        .choices = &.{ 3, 4000000002 },
    }};
    var report = try zigprop.check(backing.allocator(), u32, belowVarintLimit, .{
        .regressions = &entries,
        .regression_id = "packed",
    });
    {
        defer report.deinit();
        try std.testing.expect(report == .failed and report.failed.origin == .regression);
        try std.testing.expectEqualStrings("4000000002", report.failed.original_value);
        try std.testing.expectEqualStrings("268435456", report.failed.shrunk_value);
        try std.testing.expectEqual(@as(u32, 268435456), try replayValue(report.failed.shrunk_choices));
        try std.testing.expectEqual(@as(usize, 1), backing.allocations);
        try std.testing.expectEqual(@as(usize, 0), backing.deallocations);
    }
    try std.testing.expectEqual(backing.allocations, backing.deallocations);
    try std.testing.expectEqual(backing.allocated_bytes, backing.freed_bytes);
}

fn checkLargeFailureReport(allocator: std.mem.Allocator) !void {
    var raw: [128]u64 = undefined;
    for (0..64) |i| {
        raw[2 * i ..][0..2].* = .{ 3, 2000 - @as(u64, @intCast(i)) };
    }
    const entries = [_]zigprop.Regression{.{
        .id = "large",
        .gen_version = zigprop.generator_version,
        .choices = &raw,
    }};
    const property = struct {
        fn check(_: [64]u32) bool {
            return false;
        }
    }.check;
    var report = try zigprop.check(allocator, [64]u32, property, .{
        .regressions = &entries,
        .regression_id = "large",
        .shrink_budget = 5,
    });
    defer report.deinit();
    try std.testing.expect(report == .failed and report.failed.origin == .regression);
    try std.testing.expectEqual(@as(usize, 128), report.failed.shrunk_choices.len);
    try std.testing.expectEqual(@as(usize, raw.len), report.failed.choices.len);
    for (report.failed.choices, raw) |choice, value| try std.testing.expectEqual(value, choice.value);
    try std.testing.expect(report.failed.shrunk_choices[1].value < report.failed.choices[1].value);
    try std.testing.expect(!std.mem.eql(u8, report.failed.original_value, report.failed.shrunk_value));
    try std.testing.expect(report.failed.payload_storage == null);
}

test "a large failure report transfers its allocations and handles allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, checkLargeFailureReport, .{});
}

const NestedRows = []const []const u32;

fn nestedSumBelow(rows: NestedRows, max: u64) bool {
    var sum: u64 = 0;
    for (rows) |row| {
        for (row) |x| sum += x;
    }
    return sum < max;
}

const NestedContexts = struct {
    const Limit = struct { max: u64 };
    const Plain = *const fn (NestedRows) bool;

    fn plain(rows: NestedRows) bool {
        return nestedSumBelow(rows, 1000);
    }

    fn alwaysPasses(_: NestedRows) bool {
        return true;
    }

    fn withVoid(_: void, _: *zigprop.Case, rows: NestedRows) !bool {
        return nestedSumBelow(rows, 1000);
    }

    fn withValue(limit: Limit, _: *zigprop.Case, rows: NestedRows) !bool {
        return nestedSumBelow(rows, limit.max);
    }

    fn withPointer(limit: *const Limit, _: *zigprop.Case, rows: NestedRows) !bool {
        return nestedSumBelow(rows, limit.max);
    }

    // The context has the type `check` uses, but is not the property.
    fn withFunction(f: Plain, _: *zigprop.Case, rows: NestedRows) !bool {
        return f(rows) and nestedSumBelow(rows, 1000);
    }

    fn generate(ctx: *GenContext) anyerror!NestedRows {
        return ctx.generate(NestedRows);
    }
};

fn expectSameFailure(expected: zigprop.Report, result: anyerror!zigprop.Report) !void {
    var actual = try result;
    defer actual.deinit();
    try std.testing.expect(actual == .failed);
    try std.testing.expectEqual(expected.failed.origin.random, actual.failed.origin.random);
    try std.testing.expectEqualSlices(Choice, expected.failed.choices, actual.failed.choices);
    try std.testing.expectEqualSlices(Choice, expected.failed.shrunk_choices, actual.failed.shrunk_choices);
    try std.testing.expectEqualStrings(expected.failed.original_value, actual.failed.original_value);
    try std.testing.expectEqualStrings(expected.failed.shrunk_value, actual.failed.shrunk_value);
}

test "nested u32 slices report the same failure through every entry point and context type" {
    const a = std.testing.allocator;
    const C = NestedContexts;
    const limit: C.Limit = .{ .max = 1000 };
    // Each seed repeats, so `check` also replays its cached trace.
    for ([_]u64{ 0, 0, 0, 7, 7, 7 }) |seed| {
        const config: zigprop.Config = .{ .seed = seed };
        var expected = try zigprop.check(a, NestedRows, C.plain, config);
        defer expected.deinit();
        try std.testing.expect(expected == .failed);
        try expectSameFailure(expected, zigprop.checkWith(a, NestedRows, void, {}, null, C.withVoid, config));
        try expectSameFailure(expected, zigprop.checkWith(a, NestedRows, C.Limit, limit, null, C.withValue, config));
        try expectSameFailure(expected, zigprop.checkWith(a, NestedRows, *const C.Limit, &limit, null, C.withPointer, config));
        try expectSameFailure(expected, zigprop.checkWith(a, NestedRows, C.Plain, C.alwaysPasses, null, C.withFunction, config));
        try expectSameFailure(expected, zigprop.checkCustom(a, NestedRows, C.generate, C.plain, config));
    }
}

test "v2.1: a boundary-class failure escapes the trap and shrinks to exactly 2^28" {
    // Regression: the failing sequence starts in the boundary class,
    // whose reachable set does not contain 2^28. P4 must re-express
    // the pair in the full-domain class so P3 can descend the rank.
    const entries = [_]zigprop.Regression{.{ .id = "t", .gen_version = zigprop.generator_version, .choices = &.{ 1, 2 } }};
    var report = try zigprop.check(std.testing.allocator, u32, belowVarintLimit, .{
        .regressions = &entries,
        .regression_id = "t",
    });
    defer report.deinit();
    switch (report) {
        .failed => |f| {
            try std.testing.expect(f.origin == .regression);
            try std.testing.expectEqual(@as(u32, 268435456), try replayValue(f.shrunk_choices));
        },
        else => return error.ExpectedFailure,
    }
}

test "v2.1: a full-domain failure is not diverted into the boundary class" {
    // Rank 4000000002: rank % 4 == 2, so the old class 3 -> 1
    // decrease produced the boundary value 2^32 - 2 and was accepted
    // as "smaller". Key comparison rejects the detour (its key is
    // larger) and the rank descends to exactly 2^28.
    const entries = [_]zigprop.Regression{.{ .id = "t", .gen_version = zigprop.generator_version, .choices = &.{ 3, 4000000002 } }};
    var report = try zigprop.check(std.testing.allocator, u32, belowVarintLimit, .{
        .regressions = &entries,
        .regression_id = "t",
    });
    defer report.deinit();
    switch (report) {
        .failed => |f| {
            try std.testing.expect(f.origin == .regression);
            try std.testing.expectEqual(@as(u32, 268435456), try replayValue(f.shrunk_choices));
        },
        else => return error.ExpectedFailure,
    }
}
