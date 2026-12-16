const std = @import("std");
const flow = @import("flowchart.zig");
const Point = flow.Point;
const Allocator = std.mem.Allocator;

pub const Theme = enum { light, dark };
pub const Options = struct { max_width: u32 = 800, max_height: u32 = 400, theme: Theme = .light };
pub const Error = error{ OutOfMemory, InvalidLayout, InvalidDimensions, UnsupportedShape, UnsupportedText, TextTooSmall };

fn float(n: anytype) f64 {
    return @floatFromInt(n);
}
fn index(n: f64) usize {
    return @intFromFloat(n);
}

// Indices 0..63 blend page to text, 64..127 node to text, 128..191 page to line.
fn palette(theme: Theme) [576]u8 {
    const colors: [4][3]u8 = switch (theme) {
        .light => .{ .{ 250, 251, 253 }, .{ 224, 235, 255 }, .{ 19, 39, 71 }, .{ 47, 88, 156 } },
        .dark => .{ .{ 18, 23, 34 }, .{ 34, 54, 85 }, .{ 243, 247, 255 }, .{ 149, 192, 255 } },
    };
    var bytes: [576]u8 = undefined;
    for (0..192) |i| for (0..3) |j| {
        const from = colors[@intFromBool(i >= 64 and i < 128)][j];
        const to = colors[if (i >= 128) @as(usize, 3) else 2][j];
        bytes[i * 3 + j] = @intCast((from * (63 - i % 64) + to * (i % 64) + 31) / 63);
    };
    return bytes;
}

const Canvas = struct {
    data: []u8,
    width: usize,
    height: usize,
    scale: f64,

    fn pixel(c: Canvas, x: usize, y: usize) *u8 {
        return &c.data[y * (c.width + 1) + 1 + x];
    }
    fn map(c: Canvas, p: Point) Point {
        return .{ .x = p.x * c.scale, .y = p.y * c.scale };
    }
    fn rect(c: Canvas, p: Point, w: f64, h: f64, color: u8) void {
        const left = index(@max(0, @round(p.x - w / 2)));
        const right = index(@min(float(c.width), @round(p.x + w / 2)));
        const top = index(@max(0, @round(p.y - h / 2)));
        const bottom = index(@min(float(c.height), @round(p.y + h / 2)));
        for (top..bottom) |y| {
            const start = y * (c.width + 1) + 1;
            @memset(c.data[start + left .. start + right], color);
        }
    }

    // Sample perpendicular distance in a narrow strip along the dominant axis.
    fn line(c: Canvas, a: Point, b: Point, arrow: bool) Error!void {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len < 0.001) return if (arrow) error.InvalidLayout else {};
        const head = if (arrow) @min(9 * c.scale, len) else 0;
        const radius = @max(0.65, c.scale * 0.9);
        const vertical = @abs(dy) > @abs(dx);
        const start = if (vertical) a.y else a.x;
        const end = if (vertical) b.y else b.x;
        const pad = 2 * (radius + head * 0.48 + 1);
        const major = if (vertical) c.height else c.width;
        const minor = if (vertical) c.width else c.height;
        for (index(@max(0, @min(start, end) - pad))..index(@min(float(major), @ceil(@max(start, end) + pad)))) |i| {
            const t = std.math.clamp((float(i) + 0.5 - start) / (end - start), 0, 1);
            const center = if (vertical) a.x + dx * t else a.y + dy * t;
            for (index(@max(0, center - pad))..index(@min(float(minor), @ceil(center + pad)))) |j| {
                const x = if (vertical) j else i;
                const y = if (vertical) i else j;
                const u = b.x - float(x) - 0.5;
                const v = b.y - float(y) - 0.5;
                const along = (u * dx + v * dy) / len;
                const across = @abs(u * dy - v * dx) / len;
                const distance = if (arrow and along < head) @max(-along, across - along * 0.48) else @max(across - radius, @max(along - len - radius, -along - radius));
                const alpha: u8 = @intFromFloat(std.math.clamp(0.5 - distance, 0, 1) * 63);
                const dst = c.pixel(x, y);
                if (alpha > 0) dst.* = @max(dst.*, 128 + alpha);
            }
        }
    }

    fn text(c: Canvas, p: Point, label: []const u8, available: f64, node: bool) Error!void {
        if (label.len > 4096 or std.mem.trim(u8, label, " ").len == 0) return error.UnsupportedText;
        var units: f64 = 0;
        for (label) |ch| {
            if (ch < 32 or ch > 126) return error.UnsupportedText;
            units += float(glyph(ch)[0]) / 4;
        }
        const size = @min((if (node) @as(f64, 16) else 14) * c.scale, available * 48 / (units + 6));
        if (size < 9) return error.TextTooSmall;
        const ratio = size / 48;
        const w = units * ratio;
        if (p.x < w / 2 + ratio * 4 or p.x + w / 2 + ratio * 4 > float(c.width) or p.y < size * 0.6 or p.y + size * 0.6 > float(c.height)) return error.InvalidLayout;
        if (!node) c.rect(p, w + size * 0.55, size * 1.25, 0);
        var pen = p.x - w / 2;
        for (label) |ch| {
            const tile = glyph(ch);
            const left = pen - 6 * ratio;
            const top = p.y - 29 * ratio;
            pen += float(tile[0]) / 4 * ratio;
            if (ch == ' ') continue;
            for (index(@max(0, top))..index(@min(float(c.height), @ceil(top + 64 * ratio)))) |y| {
                for (index(@max(0, left))..index(@min(float(c.width), @ceil(left + 64 * ratio)))) |x| {
                    var coverage: usize = 0;
                    for (0..3) |j| for (0..3) |i| {
                        const tx = (float(x) + (float(i) + 0.5) / 3 - left) / ratio;
                        const ty = (float(y) + (float(j) + 0.5) / 3 - top) / ratio;
                        if (tx >= 0 and tx < 64 and ty >= 0 and ty < 64) coverage += tile[1 + index(ty) * 64 + index(tx)];
                    };
                    const dst = c.pixel(x, y);
                    const alpha: u8 = @intCast(coverage * 63 / (255 * 9));
                    if (alpha > 0) dst.* = @max(dst.*, if (node) 64 + alpha else alpha);
                }
            }
        }
    }
};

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

fn png(allocator: Allocator, c: Canvas, theme: Theme) Error![]u8 {
    return indexedPng(allocator, c.width, c.height, c.data, &palette(theme));
}

pub fn indexedPng(allocator: Allocator, width: usize, height: usize, data: []const u8, colors: []const u8) Error![]u8 {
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
    compressor.writer.writeAll(data) catch return error.OutOfMemory;
    compressor.finish() catch return error.OutOfMemory;
    const end = w.end;
    _ = w.writableArray(16) catch return error.OutOfMemory;
    const result = output.written();
    std.mem.writeInt(u32, result[start - 8 ..][0..4], @intCast(end - start), .big);
    std.mem.writeInt(u32, result[end..][0..4], std.hash.Crc32.hash(result[start - 4 .. end]), .big);
    _ = chunk(result[end + 4 ..], "IEND", "");
    return output.toOwnedSlice();
}

/// Caller owns the complete PNG. The indexed plane includes one filter byte per row.
pub fn render(allocator: Allocator, layout: flow.Layout, options: Options) Error![]u8 {
    if (options.max_width == 0 or options.max_height == 0 or options.max_width > 1600 or options.max_height > 800) return error.InvalidDimensions;
    const graph = layout.graph;
    if (graph.title.len > 0) return error.UnsupportedText;
    for (graph.nodes) |node| {
        if (node.asset != null) return error.UnsupportedShape;
        if (@import("flow_text.zig").markdown(node.label)) return error.UnsupportedText;
    }
    for (graph.edges) |edge| if (@import("flow_text.zig").markdown(edge.label)) return error.UnsupportedText;
    if (!(layout.width >= 1 and layout.height >= 1) or graph.nodes.len == 0 or graph.nodes.len != layout.boxes.len or graph.edges.len != layout.routes.len) return error.InvalidLayout;
    const scale = @min(float(options.max_width) / layout.width, float(options.max_height) / layout.height);
    if (scale < 9.0 / 16.0) return error.TextTooSmall;
    const width = @min(options.max_width, index(@ceil(layout.width * scale)));
    const height = @min(options.max_height, index(@ceil(layout.height * scale)));
    const data = try allocator.alloc(u8, (width + 1) * height);
    defer allocator.free(data);
    @memset(data, 0);
    const c = Canvas{ .data = data, .width = width, .height = height, .scale = scale };
    for (graph.edges, layout.routes) |e, route| {
        const count: usize = if (e.label.len == 0) 2 else 4;
        if (e.from >= graph.nodes.len or e.to >= graph.nodes.len or route.len != count) return error.InvalidLayout;
        for (route) |p| if (!(p.x >= 0 and p.x <= layout.width and p.y >= 0 and p.y <= layout.height)) return error.InvalidLayout;
        if (e.stroke == .invisible) continue;
        if (e.stroke != .normal or e.start != .none or (e.end != .point and e.end != .none)) return error.UnsupportedShape;
        for (1..route.len) |i| try c.line(c.map(route[i - 1]), c.map(route[i]), e.end == .point and i == route.len - 1);
    }
    for (graph.edges, layout.routes) |e, route| {
        if (e.label.len == 0) continue;
        const a = route[1];
        const b = route[2];
        const p = c.map(.{ .x = (a.x + b.x) / 2, .y = (a.y + b.y) / 2 });
        const available = if (a.y == b.y) @abs(a.x - b.x) * scale else 2 * @min(p.x, float(width) - p.x);
        try c.text(p, e.label, available, false);
    }
    for (graph.nodes, layout.boxes) |n, b| {
        if (n.shape != .rect and n.shape != .square) return error.UnsupportedShape;
        if (!(b.width > 4 and b.height > 4 and b.x >= b.width / 2 and b.x + b.width / 2 <= layout.width and b.y >= b.height / 2 and b.y + b.height / 2 <= layout.height)) return error.InvalidLayout;
        const p = c.map(.{ .x = b.x, .y = b.y });
        c.rect(p, b.width * scale, b.height * scale, 191);
        c.rect(p, (b.width - 3) * scale, (b.height - 3) * scale, 64);
        if (b.height < 22) return error.TextTooSmall;
        try c.text(p, n.label, (b.width - 6) * scale, true);
    }
    return png(allocator, c, options.theme);
}

const sample = flow.Layout{
    .width = 316,
    .height = 66,
    .graph = .{ .direction = .left_right, .nodes = &.{ .{ .id = "A", .label = "Input" }, .{ .id = "B", .label = "Output" } }, .edges = &.{.{ .from = 0, .to = 1, .label = "copy" }} },
    .boxes = &.{ .{ .x = 58, .y = 33, .width = 100, .height = 50 }, .{ .x = 258, .y = 33, .width = 100, .height = 50 } },
    .routes = &.{&.{ .{ .x = 108, .y = 33 }, .{ .x = 133, .y = 33 }, .{ .x = 183, .y = 33 }, .{ .x = 208, .y = 33 } }},
};

test "bounded PNG fits both axes" {
    const a = std.testing.allocator;
    const result = try render(a, sample, .{});
    defer a.free(result);
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", result[0..8]);
    try std.testing.expectEqual(800, std.mem.readInt(u32, result[16..20], .big));
    try std.testing.expectEqual(168, std.mem.readInt(u32, result[20..24], .big));
    try std.testing.expectError(error.InvalidDimensions, render(a, sample, .{ .max_width = 1601 }));
    try std.testing.expectError(error.TextTooSmall, render(a, sample, .{ .max_height = 10 }));
    var bad = sample;
    bad.graph.nodes = &.{ .{ .id = "A", .label = "你好" }, sample.graph.nodes[1] };
    try std.testing.expectError(error.UnsupportedText, render(a, bad, .{}));
}

test "dark PNG contains node text and a wider arrowhead than shaft" {
    const a = std.testing.allocator;
    const bytes = try render(a, sample, .{ .theme = .dark, .max_width = 632 });
    defer a.free(bytes);
    const offset = 8 + (12 + 13) + (12 + 576);
    const len = std.mem.readInt(u32, bytes[offset..][0..4], .big);
    var input = std.Io.Reader.fixed(bytes[offset + 8 ..][0..len]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decoder = std.compress.flate.Decompress.init(&input, .zlib, &window);
    var pixels: [633 * 132]u8 = undefined;
    try decoder.reader.readSliceAll(&pixels);
    const center = pixels[66 * 633 + 1 ..][0..632];
    try std.testing.expectEqual(64, center[35]);
    try std.testing.expect(std.mem.max(u8, center[70..160]) > 100);
    try std.testing.expectEqual(191, center[380]);
    const above = pixels[61 * 633 + 1 ..][0..632];
    try std.testing.expectEqual(0, above[380]);
    try std.testing.expectEqual(191, above[400]);
}
