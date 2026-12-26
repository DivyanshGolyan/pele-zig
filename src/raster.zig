const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Theme = enum { light, dark };
const RGB = [3]u8;
pub const Colors = struct {
    background: RGB,
    foreground: RGB,
    muted: RGB,
    line: RGB,
    surface: RGB,
    alternate: RGB,
    border: RGB,
    accent: RGB,
    series: ?[8]RGB = null,
};

pub const Options = struct {
    pub const max_pixels = 2 * 1024 * 1024;

    colors: ?Colors = null,
    monospace: bool = false,
    /// Balance flowchart labels and wrap sequence messages to suit the available width.
    readable_labels: bool = false,
    mark_missing_glyphs: bool = false,
    max_width: u32 = 800,
    max_height: u32 = 400,
    /// Maximum pixels per SVG unit. Null fits the available pixel bounds.
    max_scale: ?f64 = null,
    theme: Theme = .light,
    now_ms: ?i64 = null,
    /// Polled between SVG elements, during glyph painting and during PNG compression. Context is borrowed until return.
    cancelled: ?*const fn (?*anyopaque) bool = null,
    cancel_context: ?*anyopaque = null,

    pub fn validate(self: *const Options) error{InvalidDimensions}!void {
        if (self.max_width == 0 or self.max_width > 4096 or self.max_height == 0 or self.max_height > 4096) return error.InvalidDimensions;
        if (self.max_scale) |scale| {
            if (!std.math.isFinite(scale) or scale <= 0) return error.InvalidDimensions;
        }
    }

    pub fn check(self: *const Options) error{Canceled}!void {
        if (self.cancelled) |poll| if (poll(self.cancel_context)) return error.Canceled;
    }
};
pub const Error = error{ OutOfMemory, InvalidLayout, InvalidDimensions, UnsupportedShape, UnsupportedText, TextTooSmall };

pub fn glyph(ch: u8) []const u8 {
    const start = @as(usize, ch - 32) * 4097;
    return @embedFile("raster.bin")[start..][0..4097];
}

fn chunk(out: []u8, kind: *const [4]u8, data: []const u8) []u8 {
    std.mem.writeInt(u32, out[0..4], @intCast(data.len), .big);
    @memcpy(out[4..8], kind);
    const end = 8 + data.len;
    @memcpy(out[8..end], data);
    std.mem.writeInt(u32, out[end..][0..4], std.hash.Crc32.hash(out[4..end]), .big);
    return out[end + 4 ..];
}

pub fn indexedPng(allocator: Allocator, width: usize, height: usize, data: []const u8, colors: []const u8) Error![]u8 {
    return encodePng(&.{}, allocator, width, height, data, colors) catch |err| switch (err) {
        error.Canceled => unreachable,
        else => |e| return e,
    };
}

pub fn encodePng(options: *const Options, allocator: Allocator, width: usize, height: usize, data: []const u8, colors: []const u8) (Error || error{Canceled})![]u8 {
    const flate = std.compress.flate;
    const window = try allocator.alloc(u8, flate.max_window_len);
    defer allocator.free(window);
    var header: [13]u8 = @splat(0);
    std.mem.writeInt(u32, header[0..4], @intCast(width), .big);
    std.mem.writeInt(u32, header[4..8], @intCast(height), .big);
    header[8] = 8;
    header[9] = 3;
    var output = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);
    defer output.deinit();
    const w = &output.writer;
    const prefix = w.writableSlice(8 + 2 * 12 + 13 + colors.len + 8) catch return error.OutOfMemory;
    @memcpy(prefix[0..8], "\x89PNG\r\n\x1a\n");
    const after_header = chunk(prefix[8..], "IHDR", &header);
    const idat = chunk(after_header, "PLTE", colors);
    @memcpy(idat[4..8], "IDAT");
    const start = w.end;
    var compressor = flate.Compress.init(w, window, .zlib, .fastest) catch return error.OutOfMemory;
    var remaining = data;
    while (remaining.len != 0) {
        try options.check();
        const n = if (options.cancelled != null) @min(remaining.len, flate.max_window_len) else remaining.len;
        compressor.writer.writeAll(remaining[0..n]) catch return error.OutOfMemory;
        remaining = remaining[n..];
    }
    try options.check();
    compressor.finish() catch return error.OutOfMemory;
    try options.check();
    const end = w.end;
    _ = w.writableArray(16) catch return error.OutOfMemory;
    const result = output.written();
    std.mem.writeInt(u32, result[start - 8 ..][0..4], @intCast(end - start), .big);
    std.mem.writeInt(u32, result[end..][0..4], std.hash.Crc32.hash(result[start - 4 .. end]), .big);
    _ = chunk(result[end + 4 ..], "IEND", "");
    return output.toOwnedSlice();
}

const renderPng = @import("root.zig").renderPng;
const sample = "flowchart LR\nA --> B";

test "PNG fits both axes and rejects unavailable glyphs and oversize requests" {
    const a = std.testing.allocator;
    const result = try renderPng(a, a, sample, .{});
    defer a.free(result);
    try std.testing.expectEqual(@as(u32, 3223139983), std.hash.Crc32.hash(result));
    const Continue = struct {
        fn poll(_: ?*anyopaque) bool {
            return false;
        }
    };
    const polled = try renderPng(a, a, sample, .{ .cancelled = Continue.poll });
    defer a.free(polled);
    try std.testing.expectEqualSlices(u8, result, polled);
    try std.testing.expectEqual(800, std.mem.readInt(u32, result[16..20], .big));
    try std.testing.expectEqual(320, std.mem.readInt(u32, result[20..24], .big));
    try std.testing.expectError(error.InvalidDimensions, renderPng(a, a, sample, .{ .max_width = 4097 }));
    try std.testing.expectError(error.InvalidDimensions, renderPng(a, a, sample, .{ .max_height = 0 }));
    try std.testing.expectError(error.TextTooSmall, renderPng(a, a, sample, .{ .max_width = 5 }));
    try std.testing.expectError(error.UnsupportedText, renderPng(a, a, "flowchart LR\nA[你好]", .{}));
}

test "PNG can mark a missing glyph in readable text without hiding a whole label" {
    const a = std.testing.allocator;
    const mixed = "flowchart TD\nA[X☃X]";
    try std.testing.expectError(error.UnsupportedText, renderPng(a, a, mixed, .{}));
    const options = Options{ .monospace = true, .mark_missing_glyphs = true };
    try std.testing.expectError(error.UnsupportedText, renderPng(a, a, "flowchart TD\nA[你好!]", options));
    try std.testing.expectError(error.UnsupportedText, renderPng(a, a, "flowchart TD\nA[X\u{301}X]", options));
    const png = try renderPng(a, a, mixed, options);
    defer a.free(png);
    const blank = try renderPng(a, a, "flowchart TD\nA[X X]", options);
    defer a.free(blank);
    try std.testing.expectEqualSlices(u8, blank[16..24], png[16..24]);
    try std.testing.expect(!std.mem.eql(u8, blank, png));
}

test "decoded dark preview contains node text and an arrowhead wider than the shaft" {
    const a = std.testing.allocator;
    const bytes = try renderPng(a, a, sample, .{ .theme = .dark, .max_width = 320 });
    defer a.free(bytes);
    var pixels: [321 * 128]u8 = undefined;
    try decodePixels(bytes, &pixels);
    const center = pixels[64 * 321 + 1 ..][0..320];
    try std.testing.expect(center[36] != 0);
    try std.testing.expect(!std.mem.allEqual(u8, center[52..76], center[36]));
    try std.testing.expect(center[160] != 0);
    const above = pixels[60 * 321 + 1 ..][0..320];
    try std.testing.expectEqual(0, above[160]);
    try std.testing.expect(above[194] != 0);
}

test "PNG host colors and fixed-width labels are scoped to the render" {
    const a = std.testing.allocator;
    const colors = Colors{
        .background = .{ 243, 238, 226 },
        .foreground = .{ 47, 43, 37 },
        .muted = .{ 106, 98, 83 },
        .line = .{ 106, 98, 83 },
        .surface = .{ 234, 226, 207 },
        .alternate = .{ 226, 215, 189 },
        .border = .{ 196, 184, 156 },
        .accent = .{ 31, 45, 107 },
    };
    const options = Options{ .monospace = true, .colors = colors };
    const narrow = try renderPng(a, a, "graph TD\nA[iiiiiiiiii]", options);
    defer a.free(narrow);
    const wide = try renderPng(a, a, "graph TD\nA[WWWWWWWWWW]", options);
    defer a.free(wide);
    try std.testing.expectEqualSlices(u8, narrow[16..24], wide[16..24]);
    try std.testing.expectEqualSlices(u8, &colors.background, narrow[41..44]);
    try std.testing.expectEqualSlices(u8, &colors.border, narrow[59..62]);
    const plain = try renderPng(a, a, "graph TD\nA[iiiiiiiiii]", .{});
    defer a.free(plain);
    try std.testing.expect(!std.mem.eql(u8, plain[16..24], narrow[16..24]));
    try std.testing.expect(!std.mem.eql(u8, plain[41..44], narrow[41..44]));
}

fn decodePixels(bytes: []const u8, pixels: []u8) !void {
    const offset = 8 + (12 + 13) + 12 + std.mem.readInt(u32, bytes[33..37], .big);
    const len = std.mem.readInt(u32, bytes[offset..][0..4], .big);
    var input = std.Io.Reader.fixed(bytes[offset + 8 ..][0..len]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decoder = std.compress.flate.Decompress.init(&input, .zlib, &window);
    try decoder.reader.readSliceAll(pixels);
}

test "monospace PNG centers both lines of a plain flowchart label" {
    const a = std.testing.allocator;
    const options = Options{ .monospace = true, .max_width = 320, .max_height = 240 };
    const bytes = try renderPng(a, a, "graph TD\nA[Load<br/>OK]", options);
    defer a.free(bytes);
    const newline = try renderPng(a, a, "graph TD\nA[\"Load\nOK\"]", options);
    defer a.free(newline);
    try std.testing.expectEqualSlices(u8, bytes, newline);
    const w: usize = std.mem.readInt(u32, bytes[16..20], .big);
    const h: usize = std.mem.readInt(u32, bytes[20..24], .big);
    const pixels = try a.alloc(u8, (w + 1) * h);
    defer a.free(pixels);
    try decodePixels(bytes, pixels);
    var extents: [2]usize = undefined;
    for (0..2) |line| {
        var left = w;
        var right: usize = 0;
        for (line * h / 2..(line + 1) * h / 2) |y| {
            const row = pixels[y * (w + 1) + 1 ..][0..w];
            for (row, 0..) |color, x| {
                if (color != 1) continue;
                left = @min(left, x);
                right = @max(right, x);
            }
        }
        try std.testing.expect(left < w / 2 and right > w / 2);
        try std.testing.expect(left + right >= w - 6 and left + right <= w + 6);
        extents[line] = right - left;
    }
    try std.testing.expect(extents[0] > extents[1]);
}

test "cancel during paint and release all temporary allocations" {
    const Stop = struct {
        fn poll(ctx: ?*anyopaque) bool {
            const calls: *usize = @ptrCast(@alignCast(ctx.?));
            calls.* += 1;
            return calls.* == 3;
        }
    };
    var calls: usize = 0;
    const a = std.testing.allocator;
    try std.testing.expectError(error.Canceled, renderPng(a, a, sample, .{ .cancelled = Stop.poll, .cancel_context = &calls }));
    try std.testing.expectEqual(@as(usize, 3), calls);
}

test "expanded 200-edge chain falls back when capital letters collapse below two pixels" {
    const a = std.testing.allocator;
    var source = std.Io.Writer.Allocating.init(a);
    defer source.deinit();
    try source.writer.writeAll("flowchart LR");
    for (0..200) |i| try source.writer.print("\nN{d} --> N{d}", .{ i, i + 1 });
    for ([_]bool{ false, true }) |mono| {
        try std.testing.expectError(error.TextTooSmall, renderPng(a, a, source.written(), .{ .monospace = mono, .max_width = 1600, .max_height = 800 }));
    }
}

test "cancel inside one expanded info label" {
    const Stop = struct {
        fn poll(ctx: ?*anyopaque) bool {
            const calls: *usize = @ptrCast(@alignCast(ctx.?));
            calls.* += 1;
            return calls.* >= 8;
        }
    };
    const a = std.testing.allocator;
    for ([_]bool{ false, true }) |mono| {
        var calls: usize = 0;
        try std.testing.expectError(error.Canceled, renderPng(a, a, "info", .{
            .max_width = 1600,
            .max_height = 800,
            .monospace = mono,
            .cancelled = Stop.poll,
            .cancel_context = &calls,
        }));
    }
}

test "PNG rejects invalid axis and scale limits" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.InvalidDimensions, renderPng(a, a, sample, .{ .max_width = 0 }));
    try std.testing.expectError(error.InvalidDimensions, renderPng(a, a, sample, .{ .max_height = 4097 }));
    for ([_]f64{ 0, -1, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |scale| {
        try std.testing.expectError(error.InvalidDimensions, renderPng(a, a, sample, .{ .max_scale = scale }));
    }
}

test "PNG honors scale and fits rounded pixels within the area budget" {
    const a = std.testing.allocator;
    const paint = @import("paint.zig");
    const head = "<svg class=\"pele pele-test\" viewBox=\"0 0 ";
    const tail = "\"><circle cx=\"50\" cy=\"50\" r=\"45\"/></svg>";
    const large = Options{ .max_width = 4096, .max_height = 4096 };
    const cases = .{
        .{ "100 100", large, 1448, 1448 },
        .{ "100 800", large, 512, 4096 },
        .{ "800 100", large, 4096, 512 },
        .{ "100 201", Options{ .max_scale = 1.5 }, 150, 302 },
    };
    inline for (cases) |case| {
        const bytes = try paint.render(a, head ++ case[0] ++ tail, case[1]);
        defer a.free(bytes);
        try std.testing.expectEqual(case[2], std.mem.readInt(u32, bytes[16..20], .big));
        try std.testing.expectEqual(case[3], std.mem.readInt(u32, bytes[20..24], .big));
    }
}

test "cancel mid-compression and release temporary buffers" {
    const Stop = struct {
        fn poll(ctx: ?*anyopaque) bool {
            const calls: *usize = @ptrCast(@alignCast(ctx.?));
            calls.* += 1;
            return calls.* == 4;
        }
    };
    var calls: usize = 0;
    const options = Options{ .cancelled = Stop.poll, .cancel_context = &calls };
    const data: [513 * 512]u8 = @splat(0);
    try std.testing.expectError(error.Canceled, encodePng(&options, std.testing.allocator, 512, 512, &data, &.{ 0, 0, 0 }));
}

test "indexed PNG callers without cancellation retain their error set" {
    const a = std.testing.allocator;
    const result: Error![]u8 = indexedPng(a, 1, 1, &.{ 0, 0 }, &.{ 0, 0, 0 });
    const bytes = try result;
    defer a.free(bytes);
    try std.testing.expectEqual(1, std.mem.readInt(u32, bytes[16..20], .big));
}

test "renderPng accepts wide requests without stretching small labels" {
    const a = std.testing.allocator;
    const large = try renderPng(a, a, sample, .{ .max_width = 2560, .max_height = 2560 });
    defer a.free(large);
    const natural = try renderPng(a, a, sample, .{ .max_width = 2560, .max_height = 2560, .max_scale = 1 });
    defer a.free(natural);
    try std.testing.expect(std.mem.readInt(u32, large[16..20], .big) > 1600);
    try std.testing.expect(std.mem.readInt(u32, natural[16..20], .big) < 800);
}

test "styled flowchart wraps Security agent verifies health inside the box" {
    const a = std.testing.allocator;
    const options = Options{ .monospace = true, .readable_labels = true, .max_width = 960, .max_height = 800, .max_scale = 1 };
    for ([_][]const u8{
        "\nstyle B fill:#252943,stroke:#e9b741,color:#e9b741",
        "\nclassDef check fill:#252943,color:#e9b741,font-weight:bold\nclass B check",
        "\nstyle B fill:#111111",
    }) |style| {
        const start = "flowchart TD\nA[Remote access available] --> B[";
        const auto = try std.mem.concat(a, u8, &.{ start, "Security agent verifies health]", style });
        defer a.free(auto);
        const manual = try std.mem.concat(a, u8, &.{ start, "Security agent<br/>verifies health]", style });
        defer a.free(manual);
        const actual = try renderPng(a, a, auto, options);
        defer a.free(actual);
        const expected = try renderPng(a, a, manual, options);
        defer a.free(expected);
        try std.testing.expectEqualSlices(u8, expected, actual);
    }
}
