const std = @import("std");

// Pele src/text/metrics.ts, printable ASCII advances in thousandths of an em.
const regular = [95]u16{
    278, 278, 355,  556, 556, 889, 667, 191, 333, 333,
    389, 584, 278,  333, 278, 278, 556, 556, 556, 556,
    556, 556, 556,  556, 556, 556, 278, 278, 584, 584,
    584, 556, 1015, 667, 667, 722, 722, 667, 611, 778,
    722, 278, 500,  667, 556, 833, 722, 778, 667, 778,
    722, 667, 611,  722, 667, 944, 667, 667, 611, 278,
    278, 278, 469,  556, 333, 556, 556, 500, 556, 556,
    278, 556, 556,  222, 222, 500, 222, 833, 556, 556,
    556, 556, 333,  500, 278, 556, 500, 722, 500, 500,
    500, 334, 260,  334, 584,
};
const bold = [95]u16{
    278, 333, 474, 556, 556, 889, 722, 238, 333, 333,
    389, 584, 278, 333, 278, 278, 556, 556, 556, 556,
    556, 556, 556, 556, 556, 556, 333, 333, 584, 584,
    584, 611, 975, 722, 722, 722, 722, 667, 611, 778,
    722, 278, 556, 722, 611, 833, 722, 778, 667, 778,
    722, 667, 611, 722, 667, 944, 667, 667, 611, 333,
    278, 333, 584, 556, 333, 556, 611, 556, 611, 556,
    333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
    611, 611, 389, 556, 333, 611, 556, 778, 556, 556,
    500, 389, 280, 389, 584,
};

/// Synchronous measurement in SVG units. Context must outlive the render.
/// Text is borrowed for one call. Size is unscaled, including for sub/sup.
/// Style bits: bold 1, italic 2, mono 4, sub 8, sup 16, underline 32.
/// Negative or non-finite results request the built-in estimate.
pub const TextMeasurer = struct {
    context: ?*anyopaque = null,
    flowchart_wrap: u16 = 200,
    label_wrap: ?u16 = null,
    width: *const fn (?*anyopaque, []const u8, f64, u8) f64,
};

threadlocal var active: ?TextMeasurer = null;

pub const Scope = struct {
    previous: ?TextMeasurer,

    pub fn restore(self: Scope) void {
        active = self.previous;
    }
};

/// Defer scope.restore() on this thread. Null masks any outer measurer.
pub fn useMeasurer(measurer: ?TextMeasurer) Scope {
    const previous = active;
    active = measurer;
    return .{ .previous = previous };
}

pub fn labelWrap() ?f64 {
    const measurer = active orelse return null;
    return @floatFromInt(measurer.label_wrap orelse return null);
}

pub fn flowchartWrap() f64 {
    return if (active) |m| @floatFromInt(m.flowchart_wrap) else 200;
}

pub fn width(text: []const u8, size: f64, style: u8) f64 {
    if (active) |m| {
        const measured = m.width(m.context, text, size, style);
        if (std.math.isFinite(measured) and measured >= 0) return measured;
    }
    return defaultWidth(text, size, style);
}

pub fn defaultWidth(text: []const u8, size: f64, style: u8) f64 {
    const table = if (style & 1 != 0) &bold else &regular;
    const mono = style & 4 != 0;
    const effective = if (style & (8 | 16) != 0) size / 1.2 else size;
    var units: u64 = 0;
    var rest = text;
    while (rest.len != 0) {
        const first = rest[0];
        if (first < 127) {
            if (first >= 32) units += if (mono) 600 else table[first - 32];
            rest = rest[1..];
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(first) catch 1;
        const c = if (len <= rest.len) std.unicode.utf8Decode(rest[0..len]) catch null else null;
        rest = rest[if (c == null) 1 else len..];
        units += switch (c orelse 0xfffd) {
            0xad, 0x300...0x36f, 0x200b...0x200f, 0xfe00...0xfe0f, 0xfeff => 0,
            // Pele counts the high surrogate as wide and the low surrogate as zero.
            0x1100...0x115f, 0x2e80...0xa4cf, 0xac00...0xd7a3, 0xf900...0xfaff, 0xfe30...0xfe4f, 0xff00...0xff60, 0xffe0...0xffe6, 0x10000...0x10ffff => if (mono) @as(u16, 1200) else 1000,
            else => if (mono) @as(u16, 600) else 580,
        };
    }
    return @as(f64, @floatFromInt(units)) * effective / 1000;
}

test "Pele Arial and style flags" {
    try std.testing.expectEqual(36.448, width("Hello", 16, 0));
    try std.testing.expectEqual(39.12, width("Hello", 16, 1));
    try std.testing.expectEqual(30.373333333333335, width("Hello", 16, 8));
}

test "Pele wide, supplementary and zero width characters" {
    const text = "界😀e\u{301}\u{200d}\u{ad}";
    try std.testing.expectEqual(40.896, width(text, 16, 0));
    try std.testing.expectEqual(48.0, width(text, 16, 4));
    try std.testing.expectEqual(34.08, width(text, 16, 16));
}

test "host receives raw span and can decline measurement" {
    const Host = struct {
        fn measure(context: ?*anyopaque, text: []const u8, size: f64, style: u8) f64 {
            const result: *f64 = @ptrCast(@alignCast(context.?));
            if (std.mem.eql(u8, text, "界") and size == 12 and style == 9) return result.*;
            return -1;
        }
    };
    var result: f64 = 43.5;
    const scope = useMeasurer(.{ .context = &result, .width = Host.measure });
    defer scope.restore();
    try std.testing.expectEqual(43.5, width("界", 12, 9));
    result = 0;
    try std.testing.expectEqual(0.0, width("界", 12, 9));
    for ([_]f64{ -1, std.math.nan(f64), std.math.inf(f64) }) |invalid| {
        result = invalid;
        try std.testing.expectEqual(10.0, width("界", 12, 9));
    }
}

test "nested default scope restores host after error and replays identically" {
    const Host = struct {
        fn measure(_: ?*anyopaque, _: []const u8, _: f64, _: u8) f64 {
            nested() catch return 77;
            return 0;
        }

        fn nested() !void {
            const scope = useMeasurer(null);
            defer scope.restore();
            if (width("Hello", 16, 0) == 36.448) return error.Interrupted;
        }
    };
    {
        const scope = useMeasurer(.{ .width = Host.measure });
        defer scope.restore();
        try std.testing.expectEqual(77.0, width("Hello", 16, 0));
        try std.testing.expectEqual(77.0, width("Hello", 16, 0));
    }
    try std.testing.expectEqual(36.448, width("Hello", 16, 0));
}
