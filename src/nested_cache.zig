//! Bounded caches for the original built-in unsigned nested-slice sample.
//! Tags are only a fast rejection check. The full key and payload are
//! read under the lock, and cache contention falls back to generation.

const std = @import("std");
const source = @import("source.zig");
const Choice = source.Choice;
const Limits = source.Limits;

const slot_count = 8;
const arena_capacity = 12 * 1024;

pub const Key = struct {
    seed: u64,
    attempt: usize,
    limits: Limits,

    fn tag(key: Key) usize {
        const mixed = key.seed +% (@as(u64, key.attempt) *% source.seed_step) +% key.limits.max_len;
        return @as(usize, @truncate(mixed)) | 1;
    }

    fn index(key: Key) usize {
        const mixed = key.seed ^ (key.seed >> 32) ^ key.attempt ^ key.limits.max_len;
        return @intCast(mixed & (slot_count - 1));
    }
};

pub const Admission = struct {
    const history_len = 8;
    threadlocal var history: [history_len]u64 = undefined;
    threadlocal var used: u8 = 0;
    threadlocal var fresh: u8 = 0;

    // Warm short runs and runs that revisit a seed. Bypass the shared
    // caches after a sustained run of fresh seeds.
    pub fn observe(seed: u64) bool {
        const index: u3 = @truncate(seed ^ (seed >> 32));
        const bit = @as(u8, 1) << index;
        if (used & bit != 0 and history[index] == seed) {
            fresh = 0;
            return true;
        }
        used |= bit;
        history[index] = seed;
        if (fresh >= history_len) return false;
        fresh += 1;
        return true;
    }
};

pub const OriginalDisplayCache = struct {
    const Entry = struct {
        key: Key = undefined,
        len: usize = 0,
        tag: std.atomic.Value(usize) = .init(0),
        offset: usize = 0,
    };

    var entries: [slot_count]Entry = @splat(.{});
    var bytes: [arena_capacity]u8 = undefined;
    var end: usize = 0;
    var busy: std.atomic.Value(bool) = .init(false);

    pub fn slot(key: Key) *Entry {
        return &entries[key.index()];
    }

    pub fn load(entry: *Entry, key: Key, fixed: *std.heap.FixedBufferAllocator) ?[]u8 {
        if (entry.tag.load(.monotonic) != key.tag()) return null;
        if (busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return null;
        defer busy.store(false, .release);
        if (entry.len == 0 or entry.len > fixed.buffer.len - fixed.end_index or !std.meta.eql(entry.key, key)) return null;
        const destination = fixed.buffer[fixed.end_index..][0..entry.len];
        decodeDisplay(destination, bytes[entry.offset..][0 .. (entry.len + 1) / 2]);
        fixed.end_index += entry.len;
        return destination;
    }

    // The unsigned formatter emits digits, spaces, braces, and commas.
    // ASCII's low nibble identifies every character except a space.
    const decode = "0123456789 {,}";

    fn encodeDisplay(destination: []u8, text: []const u8) void {
        const Chars = @Vector(16, u8);
        var at: usize = 0;
        while (text.len - at >= 16) : (at += 16) {
            const ascii: Chars = text[at..][0..16].*;
            const nibbles = @select(u8, ascii == @as(Chars, @splat(' ')), @as(Chars, @splat(10)), ascii & @as(Chars, @splat(15)));
            const low = @shuffle(u8, nibbles, undefined, [8]i32{ 0, 2, 4, 6, 8, 10, 12, 14 });
            const high = @shuffle(u8, nibbles, undefined, [8]i32{ 1, 3, 5, 7, 9, 11, 13, 15 });
            destination[at / 2 ..][0..8].* = low | (high << @as(@Vector(8, u3), @splat(4)));
        }
        while (at < text.len) : (at += 2) {
            const low = if (text[at] == ' ') 10 else text[at] & 15;
            const high = if (at + 1 == text.len) 0 else if (text[at + 1] == ' ') 10 else text[at + 1] & 15;
            destination[at / 2] = low | (high << 4);
        }
    }

    fn decodeDisplay(destination: []u8, encoded: []const u8) void {
        const Chars = @Vector(16, u8);
        const Bytes = @Vector(8, u8);
        var at: usize = 0;
        while (destination.len - at >= 16) : (at += 16) {
            const pair_bytes: Bytes = encoded[at / 2 ..][0..8].*;
            const lo = pair_bytes & @as(Bytes, @splat(15));
            const hi = pair_bytes >> @as(@Vector(8, u3), @splat(4));
            const indices = @shuffle(u8, lo, hi, [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 });
            const braces = indices | @as(Chars, @splat(0x70));
            const other = @select(u8, indices == @as(Chars, @splat(12)), @as(Chars, @splat(',')), braces);
            const punctuation = @select(u8, indices == @as(Chars, @splat(10)), @as(Chars, @splat(' ')), other);
            destination[at..][0..16].* = @select(u8, indices < @as(Chars, @splat(10)), indices | @as(Chars, @splat('0')), punctuation);
        }
        for (destination[at..], at..) |*byte, i| {
            const index = (encoded[i / 2] >> @as(u3, @intCast((i & 1) * 4))) & 15;
            byte.* = decode[index];
        }
    }

    pub fn save(entry: *Entry, key: Key, text: []const u8) void {
        if (text.len > 5 * 1024 or busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return;
        defer busy.store(false, .release);
        const packed_len = (text.len + 1) / 2;
        if (packed_len > bytes.len - end) {
            for (&entries) |*slot_entry| {
                slot_entry.len = 0;
                slot_entry.tag.store(0, .monotonic);
            }
            end = 0;
        }
        encodeDisplay(bytes[end..][0..packed_len], text);
        entry.offset = end;
        end += packed_len;
        entry.key = key;
        entry.len = text.len;
        entry.tag.store(key.tag(), .monotonic);
    }
};

pub const OriginalTraceCache = struct {
    const max_rows = source.nested_integer_scratch_max_len;
    const max_items = 576;
    pub const Snapshot = struct {
        rows: usize,
        items: usize,
        lengths: [max_rows]u8,
        classes: [max_items]u8,
        samples: [max_items]u32,
    };
    pub const Entry = struct {
        tag: std.atomic.Value(usize) = .init(0),
        valid: bool = false,
        key: Key = undefined,
        offset: usize = 0,
        rows: usize = 0,
        items: usize = 0,
    };
    var entries: [slot_count]Entry = @splat(.{});
    var bytes: [arena_capacity]u8 align(@alignOf(u32)) = undefined;
    var end: usize = 0;
    var busy: std.atomic.Value(bool) = .init(false);

    fn payload(offset: usize, rows: usize, items: usize) struct { []u8, []u8, []u32 } {
        const words = std.mem.bytesAsSlice(u32, @as([]align(@alignOf(u32)) u8, @alignCast(bytes[offset..][0 .. items * 4])));
        const classes = bytes[offset + items * 4 ..][0..items];
        const lengths = bytes[offset + items * 5 ..][0..rows];
        return .{ lengths, classes, words };
    }

    pub fn slot(key: Key) *Entry {
        return &entries[key.index()];
    }

    pub fn contains(entry: *const Entry, key: Key) bool {
        return entry.tag.load(.monotonic) == key.tag();
    }

    pub fn load(entry: *Entry, key: Key, output: *Snapshot) bool {
        if (busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return false;
        defer busy.store(false, .release);
        if (!entry.valid or !std.meta.eql(entry.key, key)) return false;
        const lengths, const classes, const samples = payload(entry.offset, entry.rows, entry.items);
        output.rows = entry.rows;
        output.items = entry.items;
        @memcpy(output.lengths[0..entry.rows], lengths);
        @memcpy(output.classes[0..entry.items], classes);
        @memcpy(output.samples[0..entry.items], samples);
        return true;
    }

    pub fn save(entry: *Entry, key: Key, choices: []const Choice) void {
        if (choices.len == 0) return;
        const rows = choices[0].value;
        if (rows > max_rows) return;
        const items = (choices.len - 1 - @as(usize, @intCast(rows))) / 2;
        if (items > max_items) return;
        if (busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null) return;
        defer busy.store(false, .release);
        const count: usize = @intCast(rows);
        const needed = std.mem.alignForward(usize, items * 5 + count, @alignOf(u32));
        if (needed > bytes.len - end) {
            for (&entries) |*slot_entry| {
                slot_entry.valid = false;
                slot_entry.tag.store(0, .monotonic);
            }
            end = 0;
        }
        const lengths, const classes, const samples = payload(end, count, items);
        var at: usize = 1;
        var offset: usize = 0;
        for (lengths) |*length| {
            const len: usize = @intCast(choices[at].value);
            length.* = @intCast(len);
            at += 1;
            for (classes[offset..][0..len], samples[offset..][0..len]) |*class, *sample| {
                class.* = @intCast(choices[at].value);
                sample.* = @intCast(choices[at + 1].value);
                at += 2;
            }
            offset += len;
        }
        entry.rows = count;
        entry.items = items;
        entry.offset = end;
        end += needed;
        entry.key = key;
        entry.valid = true;
        entry.tag.store(key.tag(), .monotonic);
    }
};

test "packed unsigned display round trips across vector and odd boundaries" {
    const text = "{ { 0123456789, 42 }, { 1234567890, 9 } }";
    var packed_bytes: [(text.len + 1) / 2]u8 = undefined;
    var decoded: [text.len]u8 = undefined;
    for (0..text.len + 1) |len| {
        const packed_len = (len + 1) / 2;
        OriginalDisplayCache.encodeDisplay(packed_bytes[0..packed_len], text[0..len]);
        OriginalDisplayCache.decodeDisplay(decoded[0..len], packed_bytes[0..packed_len]);
        try std.testing.expectEqualStrings(text[0..len], decoded[0..len]);
    }
}
