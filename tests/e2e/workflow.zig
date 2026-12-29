//! A user's test file, for `zig build e2e`. build.zig compiles and runs
//! it three times: with the bugs and an empty regressions.zon, with the
//! bugs and the entries the first run printed, and with the bugs fixed
//! and the same entries. It uses only the public API.

const std = @import("std");
const zigprop = @import("zigprop");
/// Set by build.zig for each run.
const fixed = @import("stage").fixed;

const file: zigprop.RegressionFile = @import("regressions.zon");

fn config(id: []const u8) zigprop.Config {
    return .{ .regressions = file.entries, .regression_id = id, .fail_on_stale = true };
}

// The code under test. Each function has one bug until `fixed`.

/// Bug: leaves the last element of three or more unsorted.
fn sort(xs: []u32) void {
    const len = if (!fixed and xs.len > 2) xs.len - 1 else xs.len;
    std.mem.sort(u32, xs[0..len], {}, std.sort.asc(u32));
}

const Rows = []const []const u32;

/// Bug: stops at an empty row instead of skipping it.
fn total(rows: Rows) u64 {
    var sum: u64 = 0;
    for (rows) |row| {
        if (row.len == 0) {
            if (fixed) continue else break;
        }
        for (row) |x| sum += x;
    }
    return sum;
}

/// Bug: never uses more than three bytes.
fn varintLen(x: u32) usize {
    var len: usize = 1;
    var rest = x >> 7;
    while (rest != 0) : (rest >>= 7) len += 1;
    return if (fixed) len else @min(len, 3);
}

/// Bug: the length wraps to zero at four.
const Counter = struct {
    len: usize = 0,

    fn push(c: *Counter) void {
        c.len += 1;
        if (!fixed and c.len == 4) c.len = 0;
    }
};

// The properties.

fn sortsCorrectly(_: void, case: *zigprop.Case, xs: []const u32) !bool {
    const copy = try case.allocator.dupe(u32, xs);
    sort(copy);
    return std.sort.isSorted(u32, copy, {}, std.sort.asc(u32));
}

fn totalIsRight(rows: Rows) bool {
    var expected: u64 = 0;
    for (rows) |row| {
        for (row) |x| expected += x;
    }
    return total(rows) == expected;
}

fn totalIsRightWith(_: void, _: *zigprop.Case, rows: Rows) !bool {
    if (!totalIsRight(rows)) return error.WrongTotal;
    return true;
}

fn someRows(ctx: *zigprop.GenContext) anyerror!Rows {
    const rows = try ctx.generate(Rows);
    if (rows.len == 0) return error.InvalidGeneration;
    return rows;
}

fn varintLenIsRight(x: u32) bool {
    const bits: usize = 32 - @clz(x | 1);
    return varintLen(x) == (bits + 6) / 7;
}

fn counterMatchesModel(_: void, case: *zigprop.Case, _: void) !bool {
    const Op = enum { push, pop };
    var counter: Counter = .{};
    var model: usize = 0;
    var steps = case.steps(16);
    while (steps.next()) {
        var enabled: std.EnumSet(Op) = .initOne(.push);
        if (model > 0) enabled.insert(.pop);
        switch (try case.choose(Op, enabled)) {
            .push => {
                counter.push();
                model += 1;
            },
            .pop => {
                counter.len -= 1;
                model -= 1;
            },
        }
        if (counter.len != model) return error.LengthMismatch;
    }
    return true;
}

test "sorting sorts" {
    try zigprop.checkWithOrError(std.testing.allocator, []const u32, void, {}, null, sortsCorrectly, config("sorting"));
}

test "the total of nested rows, with a context" {
    try zigprop.checkWithOrError(std.testing.allocator, Rows, void, {}, null, totalIsRightWith, config("rows \"with\" context"));
}

test "the total of nested rows, with a custom generator" {
    try zigprop.checkCustomOrError(std.testing.allocator, Rows, someRows, totalIsRight, config("rows custom"));
}

test "the length of a varint" {
    try zigprop.checkOrError(std.testing.allocator, u32, varintLenIsRight, config("varint"));
}

test "a counter against its model, drawing inside the property" {
    try zigprop.checkWithOrError(std.testing.allocator, void, void, {}, null, counterMatchesModel, config("counter"));
}
