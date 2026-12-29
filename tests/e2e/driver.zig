//! The user's side of `zig build e2e`, working only from printed text.
//!
//! Usage: driver paste <stderr> <regressions.zon> <out>
//!          copies the regression entries printed in <stderr> into the
//!          empty `.entries` of <regressions.zon>
//!        driver compare <first stderr> <second stderr> <count>
//!          requires <count> random failures in the first run and, in the
//!          same order, the same failures from the entries in the second

const std = @import("std");
const Allocator = std.mem.Allocator;

const Failure = struct {
    origin: []const u8,
    kind: []const u8,
    shrunk: []const u8,
    /// The `drawn:` section, empty when the property drew nothing.
    drawn: []const u8,
    entry: []const u8,
};

/// The text after `start`, up to `end`; `rest` moves past both.
fn between(rest: *[]const u8, start: []const u8, end: []const u8) ![]const u8 {
    const from = (std.mem.indexOf(u8, rest.*, start) orelse return error.UnexpectedOutput) + start.len;
    const len = std.mem.indexOf(u8, rest.*[from..], end) orelse return error.UnexpectedOutput;
    defer rest.* = rest.*[from + len + end.len ..];
    return rest.*[from..][0..len];
}

fn parse(arena: Allocator, text: []const u8) ![]const Failure {
    const header = "zigprop: property failed (";
    var failures: std.ArrayList(Failure) = .empty;
    // The test runner prints a test's name without a newline, so the
    // header can start in the middle of a line.
    var blocks = std.mem.splitSequence(u8, text, header);
    _ = blocks.next();
    while (blocks.next()) |block| {
        var rest = block;
        const origin = try between(&rest, "", ")\n");
        const kind = try between(&rest, "  failure: ", "\n");
        const shrunk = try between(&rest, "  shrunk:   ", "\n");
        const drawn = try between(&rest, "", "  regression entry (paste into regressions.zon .entries):\n");
        const entry = try between(&rest, "    ", "\n");
        try failures.append(arena, .{
            .origin = origin,
            .kind = kind,
            // Drop the outcome and the evaluation count: a replay starts
            // from the shrunk value, so it needs fewer evaluations.
            .shrunk = shrunk[0 .. std.mem.lastIndexOf(u8, shrunk, " (") orelse return error.UnexpectedOutput],
            .drawn = drawn,
            .entry = entry,
        });
    }
    return failures.items;
}

fn paste(arena: Allocator, failures: []const Failure, zon: []const u8) ![]const u8 {
    const empty = "    .entries = .{},\n";
    const at = std.mem.indexOf(u8, zon, empty) orelse return error.EntriesNotEmpty;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, zon[0..at]);
    try out.appendSlice(arena, "    .entries = .{\n");
    for (failures) |f| try out.print(arena, "        {s}\n", .{f.entry});
    try out.appendSlice(arena, "    },\n");
    try out.appendSlice(arena, zon[at + empty.len ..]);
    return out.items;
}

fn compare(arena: Allocator, first: []const Failure, second: []const Failure, count: usize) !void {
    if (first.len != count or second.len != count) {
        std.debug.print("e2e: expected {d} failures, got {d} and then {d}\n", .{ count, first.len, second.len });
        return error.WrongFailureCount;
    }
    for (first, second, 0..) |a, b, i| {
        // The id as printed in the entry, quotes and escapes included.
        var entry = a.entry;
        const id = try between(&entry, ".id = ", ", .gen_version");
        const origin = try std.fmt.allocPrint(arena, "regression #{d} {s}", .{ i, id });
        if (!std.mem.startsWith(u8, a.origin, "seed ") or !std.mem.eql(u8, b.origin, origin)) {
            std.debug.print("e2e: failure {d}: expected a random failure and then \"{s}\", got \"{s}\" and then \"{s}\"\n", .{ i, origin, a.origin, b.origin });
            return error.WrongOrigin;
        }
        inline for (.{ "kind", "shrunk", "drawn", "entry" }) |name| {
            if (!std.mem.eql(u8, @field(a, name), @field(b, name))) {
                std.debug.print("e2e: {s}: {s} changed on replay\n  first:  {s}\n  second: {s}\n", .{ id, name, @field(a, name), @field(b, name) });
                return error.ReplayDiffers;
            }
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) return error.BadArguments;
    const cwd = std.Io.Dir.cwd();
    const limit: std.Io.Limit = .limited(1 << 24);
    const first = try parse(arena, try cwd.readFileAlloc(init.io, args[2], arena, limit));
    const other = try cwd.readFileAlloc(init.io, args[3], arena, limit);
    if (std.mem.eql(u8, args[1], "paste")) {
        try cwd.writeFile(init.io, .{ .sub_path = args[4], .data = try paste(arena, first, other) });
    } else if (std.mem.eql(u8, args[1], "compare")) {
        try compare(arena, first, try parse(arena, other), try std.fmt.parseInt(usize, args[4], 10));
    } else return error.BadArguments;
}
