const std = @import("std");
const raster = @import("raster.zig");
const metrics = @import("metrics.zig");

const Run = struct {
    attrs: []const u8 = "",
    text: []const u8,

    fn next(rest: *[]const u8) !Run {
        const s = rest.*;
        if (s[0] != '<') {
            const end = std.mem.findScalar(u8, s, '<') orelse s.len;
            rest.* = s[end..];
            return .{ .text = s[0..end] };
        }
        if (!std.mem.startsWith(u8, s, "<tspan") or s.len < 7 or (s[6] != '>' and !std.ascii.isWhitespace(s[6]))) return error.UnsupportedText;
        const end = std.mem.findScalar(u8, s, '>') orelse return error.UnsupportedText;
        const content = s[end + 1 ..];
        const close = std.mem.findScalar(u8, content, '<') orelse return error.UnsupportedText;
        if (!std.mem.startsWith(u8, content[close..], "</tspan>")) return error.UnsupportedText;
        rest.* = content[close + 8 ..];
        return .{ .attrs = s[6..end], .text = content[0..close] };
    }

    fn positioned(run: Run) bool {
        var attrs = std.mem.tokenizeAny(u8, run.attrs, " \t\r\n");
        while (attrs.next()) |a| if (std.mem.startsWith(u8, a, "x=") or std.mem.startsWith(u8, a, "y=")) return true;
        return false;
    }
};

pub fn draw(canvas: anytype, style: anytype, body: []const u8) !void {
    var rest = body;
    var y = style.y;
    while (rest.len != 0) {
        // Each absolute position starts a new anchored chunk. Inline spans share its cursor.
        const start = rest;
        var x = style.x;
        var anchor = style.anchor;
        var width: f64 = 0;
        while (rest.len != 0) {
            var next = rest;
            const run = try Run.next(&next);
            if (run.positioned() and rest.len != start.len) break;
            var local = style;
            local.y = y;
            if (run.attrs.len != 0) try local.apply(run.attrs);
            if (rest.len == start.len) {
                x = local.x;
                y = local.y;
                anchor = local.anchor;
            }
            width += try layout(canvas, local, run.text, null);
            rest = next;
        }
        var chunk = start[0 .. start.len - rest.len];
        x -= width * anchor;
        while (chunk.len != 0) {
            const run = try Run.next(&chunk);
            var local = style;
            local.y = y;
            if (run.attrs.len != 0) try local.apply(run.attrs);
            x += try layout(canvas, local, run.text, x);
        }
    }
}

fn decode(rest: *[]const u8) !u21 {
    const s = rest.*;
    if (s[0] == '&') {
        const end = std.mem.findScalar(u8, s, ';') orelse return error.UnsupportedText;
        rest.* = s[end + 1 ..];
        const name = s[1..end];
        for ([_][]const u8{ "amp", "lt", "gt", "quot", "apos", "nbsp" }, [_]u21{ '&', '<', '>', '"', '\'', ' ' }) |entity, cp| if (std.mem.eql(u8, name, entity)) return cp;
        if (std.mem.startsWith(u8, name, "#x")) return std.fmt.parseInt(u21, name[2..], 16) catch error.UnsupportedText;
        if (std.mem.startsWith(u8, name, "#")) return std.fmt.parseInt(u21, name[1..], 10) catch error.UnsupportedText;
        return error.UnsupportedText;
    }
    const len = std.unicode.utf8ByteSequenceLength(s[0]) catch return error.UnsupportedText;
    if (s.len < len) return error.UnsupportedText;
    rest.* = s[len..];
    return std.unicode.utf8Decode(s[0..len]) catch error.UnsupportedText;
}

// Eight monochrome rows, most significant bit on the left.
const missing_box = 0x7e4242424242427e;

fn symbol(cp: u21) ?u64 {
    return switch (cp) {
        '—', '–' => 0x00000000ff000000,
        '·' => 0x0000001818000000,
        '•' => 0x0000183c3c180000,
        '«' => 0x0012244848241200,
        '»' => 0x0048241212244800,
        '→' => 0x001008fc08100000,
        '♥', '❤' => 0x0066ffff7e3c1800,
        '␣' => 0x0000000042427e00,
        '∞' => 0x0000669999660000,
        '🚀' => 0x071d153e7c3ca040,
        '📦' => 0x183c7eff99995a3c,
        '🎨' => 0x3c5ab5effb70f03c,
        '🛠' => 0x426566183c66c381,
        '🧪' => 0x1f0a142854a44830,
        '📝' => 0xfc84b58ab488b0fc,
        '⚙' => 0x185a7ee7e77e5a18,
        '🤓' => 0x3c7e81db997e663c,
        else => null,
    };
}

fn layout(canvas: anytype, style: anytype, text: []const u8, origin: ?f64) !f64 {
    var rest = text;
    var width: f64 = 0;
    var marked = false;
    var has_alphanumeric = false;
    while (rest.len != 0) {
        const cp = try decode(&rest);
        if (cp == 0xfe0f) continue;
        const ascii: u8 = switch (cp) {
            32...126 => @intCast(cp),
            0xa0, '\t', '\r', '\n' => ' ',
            else => 0,
        };
        const bits: ?u64 = if (ascii == 0) symbol(cp) else 0;
        if (std.ascii.isAlphanumeric(ascii)) has_alphanumeric = true;
        const advance = if (bits == null) missing: {
            if (!canvas.options.mark_missing_glyphs or cp < 0xa0) return error.UnsupportedText;
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &buf) catch return error.UnsupportedText;
            const measured = metrics.width(buf[0..len], style.size, if (style.mono) 4 else 0);
            if (measured == 0) return error.UnsupportedText;
            marked = true;
            break :missing measured;
        } else if (ascii != 0)
            metrics.width(&.{ascii}, style.size, if (style.mono) 4 else @intFromBool(style.bold))
        else
            style.size * @as(f64, if (cp > 0xffff or cp == '—') 1 else 0.58);
        if (origin != null and ascii != ' ' and (style.fill != null or style.stroke != null) and style.size > 0) {
            try paint(canvas, style, origin.? + width, ascii, bits orelse missing_box, advance);
        }
        width += advance;
    }
    if (marked and !has_alphanumeric) return error.UnsupportedText;
    return width;
}

fn float(n: anytype) f64 {
    return @floatFromInt(n);
}
fn clip(v: f64, limit: usize) usize {
    return @intFromFloat(@min(float(limit), @max(0, v)));
}

fn monoPixel(ch: u8, x: usize, y: usize) u8 {
    const index = (@as(usize, ch - 32) * 48 + y) * 32 + x;
    const byte = @embedFile("mono.bin")[index / 2];
    return (if (index % 2 == 0) byte >> 4 else byte & 15) * 17;
}

fn paint(canvas: anytype, style: anytype, pen: f64, ascii: u8, bits: u64, advance: f64) !void {
    const opacity = style.opacity * style.fill_opacity;
    const mono = canvas.options.monospace and ascii != 0;
    const tile = if (mono or ascii == 0) "" else raster.glyph(ascii);
    const unit = style.size / @as(f64, if (mono) 36 else 48);
    const sx = if (ascii == 0) advance / 8 else if (mono) unit else advance * 4 / float(tile[0]);
    const sy = if (ascii == 0) @min(advance, style.size * 0.8) / 8 else unit;
    const w: f64 = if (ascii == 0) 8 else if (mono) 32 else 64;
    const h: f64 = if (mono) 48 else w;
    const baseline: f64 = if (mono) 35 else 46;
    const p = style.map(pen, style.y);
    const q = style.map(pen + 1, style.y);
    const dx = q.x - p.x;
    const dy = q.y - p.y;
    const det = dx * dx + dy * dy;
    // Ink in the atlas capital X spans 26 rows at 36 px/em or 35 at 48 px/em.
    // Require two pixels along the transformed glyph axis, even for rotated labels.
    const cap_height = style.size * @as(f64, if (canvas.options.monospace) 26.0 / 36.0 else 35.0 / 48.0);
    if (!std.math.isFinite(det) or !(det * cap_height * cap_height >= 4)) return error.TextTooSmall;
    const center_x = if (ascii == 0) advance / 2 else if (mono) 11 * sx else 26 * sx;
    const center_y = if (mono) 11 * unit else 14 * unit;
    const center = style.map(pen + center_x, style.y - center_y);
    const rx = (@abs(dx) * sx * w + @abs(dy) * sy * h) / 2;
    const ry = (@abs(dy) * sx * w + @abs(dx) * sy * h) / 2;
    for (clip(center.y - ry, canvas.height)..clip(@ceil(center.y + ry), canvas.height)) |y| {
        if (y % 16 == 0) try canvas.options.check();
        for (clip(center.x - rx, canvas.width)..clip(@ceil(center.x + rx), canvas.width)) |x| {
            var coverage: usize = 0;
            for (0..3) |j| for (0..3) |i| {
                const u = float(x) + (float(i) + 0.5) / 3 - center.x;
                const v = float(y) + (float(j) + 0.5) / 3 - center.y;

                const ty = (v * dx - u * dy) / (det * sy) + h / 2;
                const shear = if (style.italic and ascii != 0) (ty - baseline) * 0.18 * sy / sx else 0;
                const tx = (u * dx + v * dy) / (det * sx) + w / 2 + shear;
                if (!(tx >= 0 and tx < w and ty >= 0 and ty < h)) continue;
                const col: usize = @intFromFloat(tx);
                const row: usize = @intFromFloat(ty);
                if (ascii == 0) {
                    if (bits >> @intCast(63 - row * 8 - col) & 1 != 0) coverage += 255;
                } else if (mono) {
                    const a = monoPixel(ascii, col, row);
                    coverage += if (style.bold and col > 0) @max(a, monoPixel(ascii, col - 1, row)) else a;
                } else {
                    const k = 1 + row * 64 + col;
                    coverage += if (style.bold and col > 0) @max(tile[k], tile[k - 1]) else tile[k];
                }
            };
            if (coverage == 0) continue;
            const alpha = float(coverage) / (255 * 9);
            if (style.fill) |color| {
                canvas.blend(x, y, color, opacity * alpha);
            } else if (style.stroke) |color| {
                // Pele emits label halos as a separate stroke-only text run.
                const radius = @min(12, style.weight * @sqrt(det) / 2);
                const pad: usize = @intFromFloat(@ceil(radius));
                for (x -| pad..@min(canvas.width, x + pad + 1)) |i| {
                    for (y -| pad..@min(canvas.height, y + pad + 1)) |j| {
                        const a = float(i) - float(x);
                        const b = float(j) - float(y);
                        const coverage_at_pixel = std.math.clamp(radius + alpha - @sqrt(a * a + b * b), 0, 1);
                        if (coverage_at_pixel > 0) canvas.blend(i, j, color, style.opacity * coverage_at_pixel);
                    }
                }
            }
        }
    }
}

test "rotated inline spans keep one centered anchor" {
    const Style = struct {
        x: f64 = 32,
        y: f64 = 16,
        size: f64 = 16,
        anchor: f64 = 0.5,
        bold: bool = false,
        mono: bool = false,
        italic: bool = false,
        fill_opacity: f64 = 1,
        opacity: f64 = 0.5,
        fill: ?u8 = 1,
        stroke: ?u8 = null,
        weight: f64 = 1,
        fn map(_: @This(), x: f64, y: f64) struct { x: f64, y: f64 } {
            return .{ .x = 32 - y, .y = x };
        }
        fn apply(s: *@This(), _: []const u8) !void {
            s.fill = 2;
        }
    };
    const Canvas = struct {
        options: *const raster.Options = &.{},
        width: usize = 32,
        height: usize = 64,
        pixels: [64][32]u8 = @splat(@splat(0)),
        fn blend(c: *@This(), x: usize, y: usize, color: u8, alpha: f64) void {
            std.debug.assert(alpha > 0 and alpha <= 0.5);
            c.pixels[y][x] = color;
        }
    };
    var canvas = Canvas{};
    try draw(&canvas, Style{}, "H<tspan fill=\"red\">H</tspan>");
    try std.testing.expectEqual(@as(u8, 1), canvas.pixels[22][22]);
    try std.testing.expectEqual(@as(u8, 2), canvas.pixels[42][22]);
    try draw(&canvas, Style{}, "«→❤»&amp;&#65;∞🚀");
    try std.testing.expectError(error.UnsupportedText, draw(&canvas, Style{}, "界"));
    try std.testing.expectError(error.UnsupportedText, draw(&canvas, Style{}, "<tspan>unclosed"));
}
