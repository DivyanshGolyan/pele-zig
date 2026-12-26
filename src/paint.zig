//! Painter for the restricted SVG vocabulary emitted by Pele.
const std = @import("std");
const raster = @import("raster.zig");
const path = @import("paint_path.zig");
const text = @import("paint_text.zig");
const Point = path.Point;
const Bytes = []const u8;
const unsupported = error.UnsupportedShape;
const max_points = 2048;

fn eq(a: Bytes, b: Bytes) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: Bytes, b: Bytes) bool {
    return std.mem.startsWith(u8, a, b);
}
fn float(i: anytype) f64 {
    return @floatFromInt(i);
}
fn clip(x: f64, limit: usize) usize {
    return @intFromFloat(std.math.clamp(x, 0, float(limit)));
}
fn number(s: Bytes) !f64 {
    const n = std.fmt.parseFloat(f64, s) catch return unsupported;
    if (!(@abs(n) <= 1e7)) return unsupported;
    return n;
}
fn numbers(s: Bytes, buf: []f64) ![]f64 {
    var it = std.mem.tokenizeAny(u8, s, " ,\n\t");
    var n: usize = 0;
    while (it.next()) |v| {
        if (n == buf.len) return unsupported;
        buf[n] = try number(v);
        n += 1;
    }
    return buf[0..n];
}

const Attribute = struct { key: Bytes, value: Bytes };
fn nextAttr(rest: *Bytes) !?Attribute {
    const s = std.mem.trimStart(u8, rest.*, " \n\t");
    if (s.len == 0) return null;
    const split = std.mem.find(u8, s, "=\"") orelse return unsupported;
    const value = s[split + 2 ..];
    const end = std.mem.findScalar(u8, value, '"') orelse return unsupported;
    rest.* = value[end + 1 ..];
    return .{ .key = s[0..split], .value = value[0..end] };
}
fn attr(attrs: Bytes, key: Bytes) !Bytes {
    var rest = attrs;
    while (try nextAttr(&rest)) |a| if (eq(key, a.key)) return a.value;
    return unsupported;
}

const RGB = [3]u8;
const Palette = struct {
    colors: [256]RGB = @splat(.{ 0, 0, 0 }),
    series: ?[8]RGB = null,
    base: usize = 8,
    used: usize = 64,
    cache: [4096]u8 = @splat(0),

    fn init(theme: raster.Theme) Palette {
        var p = Palette{};
        const colors: [8]u24 = switch (theme) {
            .light => .{ 0xfafbfd, 0x132747, 0x536581, 0x2f589c, 0xe0ebff, 0xcadcf7, 0x6582ae, 0x4869c7 },
            .dark => .{ 0x121722, 0xf3f7ff, 0xbac7de, 0x95c0ff, 0x223655, 0x304b71, 0x84a2cb, 0x89a8ff },
        };
        for (colors, 0..) |v, i| std.mem.writeInt(u24, &p.colors[i], v, .big);
        return p;
    }
    fn color(p: *Palette, value: Bytes) !?u8 {
        var s = value;
        if (eq(s, "color-mix(in srgb,var(--_a) 50%,var(--_bg))")) return p.blend(5, 0, 0.5);
        if (eq(s, "none")) return null;
        if (eq(s, "currentColor")) return 1;
        for ([_]Bytes{ "var(--_bg)", "var(--_fg)", "var(--_m)", "var(--_l)", "var(--_s)", "var(--_a)", "var(--_b)", "var(--_c)" }, 0..) |name, i| if (eq(s, name)) return @intCast(i);
        if (starts(s, "var(--pele-") and std.mem.endsWith(u8, s, ")")) {
            const comma = std.mem.findScalar(u8, s, ',') orelse return unsupported;
            if (p.series) |colors| {
                const prefix = "var(--pele-series-";
                if (comma == prefix.len + 1 and starts(s, prefix)) {
                    const n = s[prefix.len];
                    if (n >= '1' and n <= '8') return try p.exact(colors[n - '1']);
                }
            }
            s = s[comma + 1 .. s.len - 1];
        }
        var rgb: RGB = undefined;
        if (starts(s, "#") and (s.len == 4 or s.len == 7)) {
            const step = (s.len - 1) / 3;
            for (&rgb, 0..) |*c, i| c.* = (std.fmt.parseInt(u8, s[1 + i * step ..][0..step], 16) catch return unsupported) * @as(u8, if (step == 1) 17 else 1);
        } else if (starts(s, "rgb(") and s[s.len - 1] == ')') {
            var values: [3]f64 = undefined;
            if ((try numbers(s[4 .. s.len - 1], &values)).len != 3) return unsupported;
            for (values, &rgb) |v, *c| {
                if (v < 0 or v > 255) return unsupported;
                c.* = @intFromFloat(v);
            }
        } else {
            const values = [_]u24{ 0xff0000, 0x008000, 0x0000ff, 0xffffff, 0, 0xffff00, 0x800080, 0x808080, 0x808080 };
            for ([_]Bytes{ "red", "green", "blue", "white", "black", "yellow", "purple", "grey", "gray" }, values) |name, v| {
                if (std.ascii.eqlIgnoreCase(name, s)) {
                    std.mem.writeInt(u24, &rgb, v, .big);
                    break;
                }
            } else return unsupported;
        }
        return try p.exact(rgb);
    }
    fn exact(p: *Palette, rgb: RGB) !u8 {
        for (p.colors[0..p.base], 0..) |v, i| if (std.mem.eql(u8, &v, &rgb)) return @intCast(i);
        if (p.base == 64) return unsupported;
        p.colors[p.base] = rgb;
        p.base += 1;
        return @intCast(p.base - 1);
    }
    // Reserve low indices for exact paints. Cache quantized blends by RGB.
    fn blend(p: *Palette, from: u8, to: u8, alpha: f64) u8 {
        if (from == to or alpha <= 0) return from;
        if (alpha >= 1) return to;
        var rgb: RGB = undefined;
        // Stabilize palette buckets when platform math differs near half channels.
        const weight: u32 = @intFromFloat(@round(alpha * 4096));
        var key: usize = 0;
        for (&rgb, p.colors[from], p.colors[to]) |*v, a, b| {
            v.* = @intCast((a * (4096 - weight) + b * weight + 2048) >> 12);
            key = (key << 4) | (v.* >> 4);
        }
        if (p.cache[key] != 0) return p.cache[key];
        var best: usize = p.used;
        if (p.used < 256) {
            p.colors[p.used] = rgb;
            p.used += 1;
        } else {
            var distance: i32 = std.math.maxInt(i32);
            for (p.colors, 0..) |color_rgb, i| {
                if (i >= p.base and i < 64) continue;
                var d: i32 = 0;
                for (rgb, color_rgb) |a, b| {
                    const delta = @as(i32, a) - b;
                    d += delta * delta;
                }
                if (d < distance) {
                    distance = d;
                    best = i;
                }
            }
        }
        p.cache[key] = @intCast(best);
        return @intCast(best);
    }
};

const Style = struct {
    palette: *Palette,
    scale: f64,
    tx: f64 = 0,
    ty: f64 = 0,
    cos: f64 = 1,
    sin: f64 = 0,
    fill: ?u8 = 1,
    stroke: ?u8 = null,
    weight: f64 = 1,
    opacity: f64 = 1,
    fill_opacity: f64 = 1,
    dash: f64 = 0,
    gap: f64 = 0,
    offset: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    r: f64 = 0,
    size: f64 = 16,
    anchor: f64 = 0,
    bold: bool = false,
    italic: bool = false,
    mono: bool = false,
    ry: f64 = 0,

    pub fn map(s: Style, x: f64, y: f64) Point {
        return .{ .x = s.tx + s.scale * (x * s.cos - y * s.sin), .y = s.ty + s.scale * (x * s.sin + y * s.cos) };
    }
    fn translate(s: *Style, x: f64, y: f64) void {
        const p = s.map(x, y);
        s.tx = p.x;
        s.ty = p.y;
    }
    fn transform(s: *Style, value: Bytes) !void {
        var rest = value;
        while (rest.len != 0) {
            const end = std.mem.findScalar(u8, rest, ')') orelse return unsupported;
            const op = rest[0..end];
            var args: [3]f64 = undefined;
            if (starts(op, "translate(")) {
                if ((try numbers(op[10..], &args)).len != 2) return unsupported;
                s.translate(args[0], args[1]);
            } else if (starts(op, "rotate(")) {
                const n = (try numbers(op[7..], &args)).len;
                if (n != 1 and n != 3) return unsupported;
                if (n == 3) s.translate(args[1], args[2]);
                const a = args[0] * std.math.pi / 180;
                const c = s.cos * @cos(a) - s.sin * @sin(a);
                s.sin = s.sin * @cos(a) + s.cos * @sin(a);
                s.cos = c;
                if (n == 3) s.translate(-args[1], -args[2]);
            } else return unsupported;
            rest = std.mem.trimStart(u8, rest[end + 1 ..], " ");
        }
    }
    fn property(s: *Style, k: Bytes, v: Bytes) !void {
        if (eq(k, "fill")) {
            s.fill = try s.palette.color(v);
            return;
        }
        if (eq(k, "stroke")) {
            s.stroke = try s.palette.color(v);
            return;
        }
        if (eq(k, "stroke-width")) {
            s.weight = try number(if (std.mem.endsWith(u8, v, "px")) v[0 .. v.len - 2] else v);
            return;
        }
        if (eq(k, "stroke-dashoffset")) {
            s.offset = try number(v);
            return;
        }
        if (eq(k, "stroke-dasharray")) {
            if (eq(v, "none")) {
                s.dash = 0;
                s.gap = 0;
                return;
            }
            var a: [2]f64 = undefined;
            const n = (try numbers(v, &a)).len;
            if (n == 0) return unsupported;
            s.dash = a[0];
            s.gap = if (n == 1) a[0] else a[1];
            if (s.dash <= 0 or s.gap <= 0) return unsupported;
            return;
        }
        if (eq(k, "font-weight")) {
            s.bold = !eq(v, "normal");
            return;
        }
        if (eq(k, "font-size")) {
            s.size = try number(v);
            return;
        }
        if (eq(k, "font-style")) {
            s.italic = eq(v, "italic");
            return;
        }
        if (eq(k, "font-family") and eq(v, "var(--_fm)")) {
            s.mono = true;
            return;
        }
        if (eq(k, "stroke-linejoin") or eq(k, "stroke-linecap")) return;
        if (eq(k, "rx")) {
            s.r = if (eq(v, "var(--_r)")) 4 else try number(v);
            return;
        }
        if (eq(k, "opacity")) {
            s.opacity *= std.math.clamp(try number(v), 0, 1);
            return;
        }
        if (eq(k, "fill-opacity")) {
            s.fill_opacity = std.math.clamp(try number(v), 0, 1);
            return;
        }
        return unsupported;
    }
    pub fn apply(s: *Style, attrs: Bytes) !void {
        var rest = attrs;
        var css: Bytes = "";
        while (try nextAttr(&rest)) |a| {
            const k = a.key;
            const v = a.value;
            if (eq(k, "x") or eq(k, "cx")) {
                s.x = try number(v);
            } else if (eq(k, "y") or eq(k, "cy")) {
                s.y = try number(v);
            } else if (eq(k, "width")) {
                s.w = try number(v);
            } else if (eq(k, "height")) {
                s.h = try number(v);
            } else if (eq(k, "r")) {
                s.r = try number(v);
            } else if (eq(k, "ry")) {
                s.ry = try number(v);
            } else if (eq(k, "text-anchor")) {
                s.anchor = if (eq(v, "middle")) 0.5 else if (eq(v, "end")) 1 else if (eq(v, "start")) 0 else return unsupported;
            } else if (eq(k, "transform")) {
                try s.transform(v);
            } else if (eq(k, "style")) {
                css = v;
            } else if (eq(k, "class") or eq(k, "d") or eq(k, "points") or starts(k, "data-") or eq(k, "xml:space") or eq(k, "viewBox") or eq(k, "href") or eq(k, "rel") or eq(k, "target")) {
                continue;
            } else try s.property(k, v);
        }
        var it = std.mem.tokenizeScalar(u8, css, ';');
        while (it.next()) |pair| {
            const i = std.mem.findScalar(u8, pair, ':') orelse return unsupported;
            try s.property(pair[0..i], pair[i + 1 ..]);
        }
        if (s.size <= 0 or s.weight < 0 or s.weight > 256) return unsupported;
    }
};

const Crossing = struct {
    x: f64,
    delta: i32,
    fn less(_: void, a: Crossing, b: Crossing) bool {
        return a.x < b.x;
    }
};
const Canvas = struct {
    data: []u8,
    width: usize,
    height: usize,
    palette: *Palette,
    options: *const raster.Options = &.{},
    pub fn blend(c: Canvas, x: usize, y: usize, color: u8, alpha: f64) void {
        const dst = &c.data[y * (c.width + 1) + 1 + x];
        dst.* = c.palette.blend(dst.*, color, alpha);
    }
    fn fill(c: Canvas, points: []Point, color: u8, opacity: f64, hits: []Crossing) void {
        var top = float(c.height);
        var bottom: f64 = 0;
        for (points) |p| {
            top = @min(top, p.y);
            bottom = @max(bottom, p.y);
        }
        if (top >= bottom) return;
        for (clip(top, c.height)..clip(@ceil(bottom), c.height)) |row| {
            const y = float(row) + 0.5;
            var count: usize = 0;
            var start: usize = 0;
            for (points, 0..) |a, i| {
                if (a.move) start = i;
                const b = if (i + 1 == points.len or points[i + 1].move) points[start] else points[i + 1];
                if ((a.y <= y) == (b.y <= y)) continue;
                hits[count] = .{ .x = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y), .delta = if (a.y < b.y) 1 else -1 };
                count += 1;
            }
            std.mem.sort(Crossing, hits[0..count], {}, Crossing.less);
            var winding: i32 = 0;
            var left: f64 = 0;
            for (hits[0..count]) |hit| {
                if (winding == 0) left = hit.x;
                winding += hit.delta;
                if (winding != 0) continue;
                const from = clip(left, c.width);
                const to = clip(@ceil(hit.x), c.width);
                for (from..to) |x| c.blend(x, row, color, opacity * (@min(float(x) + 1, hit.x) - @max(float(x), left)));
            }
        }
    }
    fn stroke(c: Canvas, points: []Point, s: Style, color: u8) void {
        if (s.weight == 0) return;
        const radius = @max(0.48, s.scale * s.weight / 2);
        const pad = 2 * (radius + 1);
        var offset = s.offset;
        for (points[1..], points[0 .. points.len - 1]) |b, a| {
            if (b.move) {
                offset = s.offset;
                continue;
            }
            const dx = b.x - a.x;
            const dy = b.y - a.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (len < 0.0001) continue;
            const vertical = @abs(dx) < @abs(dy);
            const start = if (vertical) a.y else a.x;
            const end = if (vertical) b.y else b.x;
            const major = if (vertical) c.height else c.width;
            const minor = if (vertical) c.width else c.height;
            for (clip(@min(start, end) - pad, major)..clip(@ceil(@max(start, end) + pad), major)) |i| {
                const t = std.math.clamp((float(i) + 0.5 - start) / (end - start), 0, 1);
                const center = if (vertical) a.x + dx * t else a.y + dy * t;
                for (clip(center - pad, minor)..clip(@ceil(center + pad), minor)) |j| {
                    const x = if (vertical) j else i;
                    const y = if (vertical) i else j;
                    const u = float(x) + 0.5 - a.x;
                    const v = float(y) + 0.5 - a.y;
                    const along = std.math.clamp((u * dx + v * dy) / len, 0, len);
                    if (s.dash > 0 and @mod(offset + along / s.scale, s.dash + s.gap) >= s.dash) continue;
                    const ex = u - dx * along / len;
                    const ey = v - dy * along / len;
                    const alpha = radius + 0.5 - @sqrt(ex * ex + ey * ey);
                    if (alpha > 0) c.blend(x, y, color, s.opacity * @min(1, alpha));
                }
            }
            offset += len / s.scale;
        }
    }
};

fn shape(tag: Bytes, attrs: Bytes, s: Style, buf: []Point) ![]Point {
    if (eq(tag, "path")) return path.parse(try attr(attrs, "d"), buf);
    if (eq(tag, "polygon")) {
        var it = std.mem.tokenizeAny(u8, try attr(attrs, "points"), " ,\t\n");
        var n: usize = 0;
        while (it.next()) |v| {
            if (n + 1 >= buf.len) return unsupported;
            buf[n] = .{ .x = try number(v), .y = try number(it.next() orelse return unsupported) };
            n += 1;
        }
        if (n < 3) return unsupported;
        buf[n] = buf[0];
        return buf[0 .. n + 1];
    }
    const ellipse = eq(tag, "ellipse");
    const circle = eq(tag, "circle") or ellipse;
    if (!circle and !eq(tag, "rect")) return unsupported;
    const w = if (circle) 2 * s.r else s.w;
    const h = if (ellipse) 2 * s.ry else if (circle) 2 * s.r else s.h;
    if (w < 0 or h < 0 or s.r < 0) return unsupported;
    const r = if (ellipse) s.r else @min(s.r, w / 2, h / 2);
    const ry = if (ellipse) s.ry else r;
    const x = if (circle) s.x - r else s.x;
    const y = if (circle) s.y - ry else s.y;
    const steps = clip(@ceil(@sqrt(@max(r, ry) * s.scale * 2)), 64);
    var n: usize = 0;
    for (0..4) |corner| {
        const cx = if (corner == 0 or corner == 3) x + w - r else x + r;
        const cy = if (corner < 2) y + h - ry else y + ry;
        for (0..steps + 1) |i| {
            const a = (float(corner) + float(i) / float(@max(steps, 1))) * std.math.pi / 2;
            buf[n] = .{ .x = cx + r * @cos(a), .y = cy + ry * @sin(a) };
            n += 1;
        }
    }
    buf[n] = buf[0];
    return buf[0 .. n + 1];
}

const Frame = struct { tag: Bytes, style: Style };
fn consume(rest: *Bytes, delimiter: Bytes) !Bytes {
    const end = std.mem.find(u8, rest.*, delimiter) orelse return unsupported;
    const body = rest.*[0..end];
    rest.* = rest.*[end + delimiter.len ..];
    return body;
}
fn viewBox(attrs: Bytes) ![2]f64 {
    var v: [4]f64 = undefined;
    if ((try numbers(try attr(attrs, "viewBox"), &v)).len != 4 or v[0] != 0 or v[1] != 0 or v[2] < 1 or v[3] < 1) return error.InvalidDimensions;
    return .{ v[2], v[3] };
}

fn fitScale(size: [2]f64, options: *const raster.Options) f64 {
    const width = float(options.max_width) / size[0];
    const height = float(options.max_height) / size[1];
    var high = @min(width, height, options.max_scale orelse std.math.inf(f64));
    const budget = raster.Options.max_pixels;
    if (@ceil(size[0] * high) * @ceil(size[1] * high) <= budget) return high;

    var low: f64 = 0;
    for (0..32) |_| {
        const mid = (low + high) / 2;
        if (@ceil(size[0] * mid) * @ceil(size[1] * mid) <= budget) {
            low = mid;
        } else high = mid;
    }
    return low;
}

/// Takes Pele-generated SVG only. The caller owns the returned PNG.
pub fn render(allocator: std.mem.Allocator, svg_bytes: Bytes, options: raster.Options) ![]u8 {
    try options.validate();
    var rest = svg_bytes;
    const root = try consume(&rest, ">");
    if (!starts(root, "<svg ") or !starts(try attr(root[5..], "class"), "pele pele-")) return unsupported;
    const size = try viewBox(root[5..]);
    const scale = fitScale(size, &options);
    const width = clip(@ceil(size[0] * scale), options.max_width);
    const height = clip(@ceil(size[1] * scale), options.max_height);
    const data = try allocator.alloc(u8, (width + 1) * height);
    defer allocator.free(data);
    @memset(data, 0);
    var palette = Palette.init(options.theme);
    if (options.colors) |c| {
        palette.colors[0..8].* = .{ c.background, c.foreground, c.muted, c.line, c.surface, c.alternate, c.border, c.accent };
        palette.series = c.series;
    }
    const canvas = Canvas{ .options = &options, .width = width, .height = height, .data = data, .palette = &palette };
    try paint(allocator, canvas, scale, rest);
    try options.check();
    if (std.mem.allEqual(u8, data, 0)) return error.EmptyDiagram;
    return raster.encodePng(&options, allocator, width, height, data, std.mem.sliceAsBytes(palette.colors[0..palette.used]));
}

fn paint(allocator: std.mem.Allocator, canvas: Canvas, scale: f64, body: Bytes) !void {
    var rest = body;
    const buf = try allocator.alloc(Point, max_points);
    defer allocator.free(buf);
    const hits = try allocator.alloc(Crossing, max_points);
    defer allocator.free(hits);
    var stack: [64]Frame = undefined;
    stack[0] = .{ .tag = "svg", .style = .{ .scale = scale, .palette = canvas.palette } };
    var depth: usize = 1;
    while (depth > 0) {
        try canvas.options.check();
        if (rest.len == 0 or rest[0] != '<') return unsupported;
        rest = rest[1..];
        var raw = try consume(&rest, ">");
        if (raw.len == 0) return unsupported;
        if (raw[0] == '/') {
            depth -= 1;
            if (!eq(raw[1..], stack[depth].tag)) return unsupported;
            continue;
        }
        const closed = raw[raw.len - 1] == '/';
        if (closed) raw = raw[0 .. raw.len - 1];
        const split = std.mem.findScalar(u8, raw, ' ') orelse raw.len;
        const tag = raw[0..split];
        const attrs = raw[split..];
        if (eq(tag, "title") or eq(tag, "desc")) {
            if (!closed) _ = try consume(&rest, if (eq(tag, "title")) "</title>" else "</desc>");
            continue;
        }
        var style = stack[depth - 1].style;
        style.x = 0;
        style.y = 0;
        style.w = 0;
        style.h = 0;
        style.r = 0;
        try style.apply(attrs);
        if (eq(tag, "g") or eq(tag, "a") or eq(tag, "svg")) {
            if (closed) continue;
            if (depth == stack.len) return unsupported;
            if (eq(tag, "svg")) {
                const box = try viewBox(attrs);
                style.translate(style.x, style.y);
                style.scale *= @min(style.w / box[0], style.h / box[1]);
                if (!(style.scale >= 1e-9 and style.scale < 1e6)) return unsupported;
            }
            stack[depth] = .{ .tag = tag, .style = style };
            depth += 1;
            continue;
        }
        if (eq(tag, "text")) {
            if (!closed) try text.draw(canvas, style, try consume(&rest, "</text>"));
            continue;
        }
        if (!closed) {
            if (!starts(rest, "<title>")) return unsupported;
            _ = try consume(&rest, "</title>");
            if (!starts(rest, "</")) return unsupported;
            rest = rest[2..];
            if (!eq(try consume(&rest, ">"), tag)) return unsupported;
        }
        const points = try shape(tag, attrs, style, buf);
        if (points.len == 0) return unsupported;
        for (points) |*p| {
            const move = p.move;
            if (!(@abs(p.x) <= 1e8 and @abs(p.y) <= 1e8)) return unsupported;
            p.* = style.map(p.x, p.y);
            // Nearly equal diagonal steps must choose the same scan axis on every target.
            p.x = @round(p.x * 65536) / 65536;
            p.y = @round(p.y * 65536) / 65536;
            p.move = move;
        }
        if (style.fill) |color| canvas.fill(points, color, style.opacity * style.fill_opacity, hits);
        if (style.stroke) |color| canvas.stroke(points, style, color);
    }
    if (rest.len != 0) return unsupported;
}

test "restricted paint accepts a Pele shape and rejects external content" {
    const a = std.testing.allocator;
    const head = "<svg class=\"pele pele-test\" viewBox=\"0 0 100 100\">";
    try std.testing.expectError(error.EmptyDiagram, render(a, head ++ "</svg>", .{}));
    const bytes = try render(a, head ++ "<circle cx=\"50\" cy=\"50\" r=\"45\"/></svg>", .{});
    defer a.free(bytes);
    try std.testing.expectEqualStrings("\x89PNG", bytes[0..4]);
    try std.testing.expectError(unsupported, render(a, head ++ "<image href=\"external\"/></svg>", .{}));
    try std.testing.expectError(unsupported, render(a, head ++ "<g></svg>", .{}));
}

test "paint clips translated paths, preserves winding holes and handles nested titles" {
    var palette = Palette.init(.dark);
    var data: [11 * 10]u8 = @splat(0);
    const canvas = Canvas{ .width = 10, .height = 10, .data = &data, .palette = &palette };
    try paint(std.testing.allocator, canvas, 1,
        \\<g transform="translate(2,0)"><path d="M-4 1 H10 V9 H-4 Z M1 3 V7 H5 V3 Z" fill="var(--_c)"><title>label</title></path></g></svg>
    );
    try std.testing.expectEqual(@as(u8, 7), data[11 + 1]);
    try std.testing.expectEqual(@as(u8, 7), data[11 + 10]);
    try std.testing.expectEqual(@as(u8, 0), data[11 * 4 + 5]);
    for (0..10) |i| try std.testing.expectEqual(@as(u8, 0), data[11 * i]);
}

test "series theme changes only the default series paint, not an explicit color" {
    var palette = Palette.init(.light);
    palette.series = @splat(.{ 73, 86, 130 });
    const themed = (try palette.color("var(--pele-series-1,#4c78a8)")).?;
    const literal = (try palette.color("#4c78a8")).?;
    try std.testing.expectEqual(RGB{ 73, 86, 130 }, palette.colors[themed]);
    try std.testing.expectEqual(RGB{ 76, 120, 168 }, palette.colors[literal]);
}

test "middle dot paints less ink than bullet in both font modes" {
    for ([_]bool{ false, true }) |monospace| {
        var palette = Palette.init(.light);
        var data: [17 * 16]u8 = @splat(0);
        const canvas = Canvas{ .width = 16, .height = 16, .data = &data, .palette = &palette, .options = &.{ .monospace = monospace } };
        const style = Style{ .palette = &palette, .scale = 1, .y = 12 };
        try text.draw(canvas, style, "·");
        const dot = data.len - std.mem.countScalar(u8, &data, 0);
        try std.testing.expect(dot > 0);
        @memset(&data, 0);
        try text.draw(canvas, style, "•");
        const bullet = data.len - std.mem.countScalar(u8, &data, 0);
        try std.testing.expect(bullet > dot);
    }
}
