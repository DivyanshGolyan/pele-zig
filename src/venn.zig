const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const Str = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;
const pi: f64 = std.math.pi;
const tau = 2 * pi;
const inf = std.math.inf(f64);
fn f(n: usize) f64 {
    return @floatFromInt(n);
}
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn trim(s: Str) Str {
    return std.mem.trim(u8, s, " \t\r");
}
fn normalize(s: Str) Str {
    const t = trim(s);
    return if (t.len >= 2 and t[0] == '"' and t[t.len - 1] == '"') t[1 .. t.len - 1] else t;
}
fn bit(i: usize) u64 {
    return @as(u64, 1) << @intCast(i);
}
fn hypot(x: f64, y: f64) f64 {
    return @sqrt(x * x + y * y);
}
const Circle = struct { id: Str, size: f64, x: f64 = 0, y: f64 = 0, r: f64 = 0, neighbors: u64 = 0 };
const Line = struct {
    id: ?Str = null,
    raw: Str,
    size: f64,
    parts: []Str = &.{},
    width: f64 = 0,
    lh: f64 = 0,
    fn height(l: Line) f64 {
        return l.lh * f(l.parts.len);
    }
    fn measure(l: *Line, a: Alloc, room: f64, base: u8) !void {
        var parts: std.ArrayList(Str) = .empty;
        if (l.parts.len == 0) {
            for ([_]Str{ "<br>", "<br/>", "<br />", "<BR>", "\\n" }) |separator| {
                if (std.mem.find(u8, l.raw, separator) != null) l.raw = try std.mem.replaceOwned(u8, a, l.raw, separator, "\n");
            }
        }
        var lines = std.mem.splitScalar(u8, l.raw, '\n');
        while (lines.next()) |raw| {
            const line = trim(raw);
            if (metrics.width(line, l.size, base) <= room) {
                try parts.append(a, line);
                continue;
            }
            var words = std.mem.tokenizeAny(u8, line, " \t");
            var start: usize = 0;
            var end: usize = 0;
            while (words.next()) |word| {
                const offset = @intFromPtr(word.ptr) - @intFromPtr(line.ptr);
                if (end > start and metrics.width(line[start .. offset + word.len], l.size, base) > room) {
                    try parts.append(a, line[start..end]);
                    start = offset;
                }
                end = offset + word.len;
            }
            try parts.append(a, line[start..end]);
        }
        l.parts = parts.items;
        l.lh = @round(l.size * if (parts.items.len > 1) @as(f64, 1.3) else @as(f64, 1.5));
        l.width = 0;
        for (l.parts) |part| l.width = @max(l.width, metrics.width(part, l.size, base));
    }
};
const Style = struct {
    shape: Str = "",
    text: Str = "",
    base: u8 = 0,
    fill: Str = "",
    opacity: f64 = 1,
    explicit_opacity: bool = false,
    colored: bool = false,
    fn add(s: *Style, a: Alloc, raw: Str) !void {
        if (raw.len > 1024 or s.shape.len + s.text.len > 1024) return error.UnsupportedSyntax;
        var it = std.mem.splitScalar(u8, raw, ',');
        while (it.next()) |pair| {
            const k = std.mem.findScalar(u8, pair, ':') orelse return error.UnsupportedSyntax;
            const key = trim(pair[0..k]);
            const value = normalize(pair[k + 1 ..]);
            for (value) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, "#% .-", ch) == null) return error.UnsupportedSyntax;
            const color = eq(key, "color");
            const text = color or eq(key, "font-weight") or eq(key, "font-style") or eq(key, "font-size");
            if (!text and !eq(key, "fill") and !eq(key, "stroke") and !eq(key, "stroke-width") and !eq(key, "fill-opacity") and !eq(key, "opacity") and !eq(key, "stroke-dasharray")) return error.UnsupportedSyntax;
            if (color) s.colored = true;
            if (eq(key, "fill")) s.fill = value;
            if (eq(key, "fill-opacity") or eq(key, "opacity")) {
                s.opacity *= std.fmt.parseFloat(f64, value) catch return error.UnsupportedSyntax;
                if (eq(key, "fill-opacity")) s.explicit_opacity = true;
            }
            if (eq(key, "font-weight") and eq(value, "bold")) s.base |= 1;
            if (eq(key, "font-style") and eq(value, "italic")) s.base |= 2;
            const dest = if (text) &s.text else &s.shape;
            dest.* = try std.fmt.allocPrint(a, "{s}{s}:{s};", .{ dest.*, if (color) "fill" else key, value });
        }
    }
};
const Region = struct {
    mask: u64,
    key: Str,
    size: f64,
    lines: std.ArrayList(Line) = .empty,
    spot: Spot = undefined,
    across: bool = false,
    style: Style = .{},
    w: f64 = 0,
    h: f64 = 0,
    fn measure(r: *Region, a: Alloc, room: f64) !void {
        r.w = 0;
        r.h = 0;
        for (r.lines.items) |*l| {
            if (l.parts.len == 0 or l.width > room) try l.measure(a, room, if (l.id == null) r.style.base else 0);
            r.w = @max(r.w, l.width);
            r.h += l.height();
        }
    }
};
fn identifier(rest: *Str) !Str {
    const s = trim(rest.*);
    if (s.len == 0) return error.UnsupportedSyntax;
    const end = if (s[0] == '"') (std.mem.findScalarPos(u8, s, 1, '"') orelse return error.UnsupportedSyntax) + 1 else std.mem.findAny(u8, s, " \t,[:") orelse s.len;
    const id = normalize(s[0..end]);
    if (id.len == 0 or id.len > 256 or std.mem.findScalar(u8, id, '|') != null) return error.UnsupportedSyntax;
    rest.* = trim(s[end..]);
    return id;
}
fn bracket(rest: *Str) !?Str {
    const s = rest.*;
    if (s.len == 0 or s[0] != '[') return null;
    const end = std.mem.findScalarLast(u8, s, ']') orelse return error.UnsupportedSyntax;
    rest.* = trim(s[end + 1 ..]);
    if (end > 4096) return error.UnsupportedSyntax;
    return normalize(s[1..end]);
}
fn before(_: void, a: Str, b: Str) bool {
    return std.mem.lessThan(u8, a, b);
}
const Model = struct {
    a: Alloc,
    title: Str = "",
    circles: std.ArrayList(Circle) = .empty,
    regions: std.ArrayList(Region) = .empty,
    styles: std.StringHashMapUnmanaged(Style) = .empty,
    fn index(m: *Model, id: Str) ?usize {
        for (m.circles.items, 0..) |c, i| if (eq(c.id, id)) return i;
        return null;
    }
    fn region(m: *Model, key: Str) ?*Region {
        for (m.regions.items) |*r| if (eq(r.key, key)) return r;
        return null;
    }
    fn parse(m: *Model, source: Str) !void {
        if (source.len > 512 * 1024) return error.UnsupportedSyntax;
        var lines = std.mem.splitScalar(u8, source, '\n');
        var front = false;
        var header = false;
        var current: ?Str = null;
        var count: usize = 0;
        while (lines.next()) |raw| {
            const line = trim(raw);
            if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
            if (!header and eq(line, "---")) {
                front = !front;
                continue;
            }
            if (front) {
                if (std.mem.startsWith(u8, line, "title:")) m.title = normalize(line[6..]);
                continue;
            }
            if (!header) {
                if (!eq(line, "venn-beta")) return error.UnsupportedSyntax;
                header = true;
                continue;
            }
            count += 1;
            if (count > 2048 or line.len > 8192) return error.UnsupportedSyntax;
            const space = std.mem.findAny(u8, line, " \t") orelse return error.UnsupportedSyntax;
            const cmd = line[0..space];
            var rest = trim(line[space..]);
            if (eq(cmd, "title")) {
                m.title = normalize(rest);
                continue;
            }
            var ids: [64]Str = undefined;
            var n: usize = 0;
            while (true) {
                if (n == 64) return error.UnsupportedSyntax;
                ids[n] = try identifier(&rest);
                n += 1;
                if (rest.len == 0 or rest[0] != ',') break;
                rest = rest[1..];
            }
            std.mem.sortUnstable(Str, ids[0..n], {}, before);
            const key = try std.mem.join(m.a, "|", ids[0..n]);
            if (eq(cmd, "style")) {
                const entry = try m.styles.getOrPut(m.a, key);
                if (!entry.found_existing) entry.value_ptr.* = .{};
                try entry.value_ptr.add(m.a, rest);
                continue;
            }
            if (eq(cmd, "text")) {
                const implicit = rest.len == 0 or rest[0] == '[';
                const id = if (implicit) ids[0] else try identifier(&rest);
                const label = (try bracket(&rest)) orelse id;
                if (rest.len > 0) return error.UnsupportedSyntax;
                const r = m.region(if (implicit) current orelse return error.UnsupportedSyntax else key) orelse return error.UnsupportedSyntax;
                try r.lines.append(m.a, .{ .id = id, .raw = label, .size = 13 });
                continue;
            }
            const single = eq(cmd, "set");
            if (if (single) n != 1 else !eq(cmd, "union") or n < 2) return error.UnsupportedSyntax;
            const label = try bracket(&rest);
            var size = 10 / (f(n) * f(n));
            if (rest.len != 0) {
                if (rest[0] != ':') return error.UnsupportedSyntax;
                size = std.fmt.parseFloat(f64, trim(rest[1..])) catch return error.UnsupportedSyntax;
                if (!std.math.isFinite(size) or size < 0 or size > 1e50 or (size > 0 and size < 1e-50)) return error.UnsupportedSyntax;
            }
            if (single) {
                if (m.index(key)) |i| m.circles.items[i].size = size else {
                    if (m.circles.items.len >= 64) return error.UnsupportedSyntax;
                    try m.circles.append(m.a, .{ .id = key, .size = size });
                }
            }
            var mask: u64 = 0;
            for (ids[0..n]) |id| {
                const i = m.index(id) orelse return error.UnsupportedSyntax;
                if (mask & bit(i) != 0) return error.UnsupportedSyntax;
                mask |= bit(i);
            }
            current = key;
            const r = m.region(key) orelse blk: {
                if (m.regions.items.len >= 512) return error.UnsupportedSyntax;
                break :blk try m.regions.addOne(m.a);
            };
            r.* = .{ .mask = mask, .key = key, .size = size };
            const name = label orelse if (single) key else "";
            if (name.len > 0) try r.lines.append(m.a, .{ .raw = name, .size = if (single) 16 else 14 });
        }
        if (!header) return error.UnsupportedSyntax;
        for (m.regions.items) |*r| r.style = m.styles.get(r.key) orelse .{};
    }
};
fn distance(a: f64, b: f64, area: f64) f64 {
    var lo = @abs(a - b);
    var hi = a + b;
    if (area <= 0) return hi;
    const r = @min(a, b);
    if (area >= pi * (r * r)) return lo;
    for (0..48) |_| {
        const d = (lo + hi) / 2;
        const lens = a * a * std.math.acos((d * d + a * a - b * b) / (2 * d * a)) + b * b * std.math.acos((d * d + b * b - a * a) / (2 * d * b)) - 0.5 * @sqrt(@max(0, (-d + a + b) * (d + a - b) * (d - a + b) * (d + a + b)));
        if (lens > area) lo = d else hi = d;
    }
    return (lo + hi) / 2;
}
const Spot = struct { x: f64, y: f64, margin: f64 = -inf, off: f64 = 0 };
const Search = struct {
    cs: []Circle,
    inside: u64,
    outside: u64,
    cx: f64 = 0,
    cy: f64 = 0,
    eps: f64 = 0,
    best: Spot = .{ .x = 0, .y = 0 },
    fn consider(s: *Search, x: f64, y: f64) bool {
        var margin: f64 = inf;
        var mask = s.inside | s.outside;
        while (mask != 0) : (mask &= mask - 1) {
            const i = @ctz(mask);
            const c = s.cs[i];
            const room = c.r - hypot(x - c.x, y - c.y);
            margin = @min(margin, if (s.inside & bit(i) != 0) room else -room);
            if (margin <= s.best.margin - s.eps) return false;
        }
        const off = hypot(x - s.cx, y - s.cy);
        if (margin > s.best.margin + s.eps or off < s.best.off - s.eps) {
            s.best = .{ .x = x, .y = y, .margin = margin, .off = off };
            return true;
        }
        return false;
    }
};
fn smallest(cs: []Circle, mask: u64) usize {
    var best: usize = @ctz(mask);
    for (cs, 0..) |c, i| if (mask & bit(i) != 0 and c.r < cs[best].r) {
        best = i;
    };
    return best;
}
fn findSpot(cs: []Circle, inside: u64, outside: u64) Spot {
    const c = cs[smallest(cs, inside)];
    var s = Search{ .cs = cs, .inside = inside, .outside = outside, .eps = c.r * 1e-9 };
    for (cs, 0..) |other, i| if (inside & bit(i) != 0) {
        s.cx += other.x / f(@popCount(inside));
        s.cy += other.y / f(@popCount(inside));
    };
    _ = s.consider(s.cx, s.cy);
    for (0..21) |iy| {
        for (0..21) |ix| {
            const x = f(ix) - 10;
            const y = f(iy) - 10;
            if (x * x + y * y <= 100) _ = s.consider(c.x + x * c.r / 10, c.y + y * c.r / 10);
        }
    }
    var step = c.r / 10;
    for (0..40) |_| {
        if (step <= c.r * 1e-6) break;
        var moved = false;
        for (0..8) |k| {
            const angle = f(k) * tau / 8;
            if (s.consider(s.best.x + @cos(angle) * step, s.best.y + @sin(angle) * step)) moved = true;
        }
        if (!moved) step /= 2;
    }
    return s.best;
}
fn position(m: *Model) void {
    const cs = m.circles.items;
    var largest: f64 = 0;
    for (cs) |c| largest = @max(largest, c.size);
    if (largest == 0) largest = 10;
    const widest = @sqrt(largest / pi);
    const gap = widest * 0.15;
    var total: f64 = 0;
    for (cs) |*c| {
        c.r = @max(widest * 0.3, @sqrt(c.size / pi));
        total += 2 * c.r + gap;
    }
    if (cs.len < 2) return;
    var target: [64][64]?f64 = undefined;
    for (cs, 0..) |a, i| {
        for (i + 1..cs.len) |j| {
            const b = cs[j];
            const pair = bit(i) | bit(j);
            var area: ?f64 = null;
            for (m.regions.items) |r| {
                if (r.mask == pair) {
                    area = r.size;
                    break;
                }
                if (r.mask & pair == pair) area = @min(a.size, b.size) / 4;
            }
            target[i][j] = if (area) |v| distance(a.r, b.r, v) else null;
        }
    }
    if (cs.len <= 3) {
        var ab = target[0][1] orelse cs[0].r + cs[1].r + gap;
        cs[1].x = ab;
        if (cs.len == 2) return;
        var ac = target[0][2] orelse cs[0].r + cs[2].r + gap;
        var bc = target[1][2] orelse cs[1].r + cs[2].r + gap;
        const triple = for (m.regions.items) |r| {
            if (r.mask == 7) break true;
        } else false;
        for (0..40) |_| {
            const x = if (ab > 0) (ab * ab + ac * ac - bc * bc) / (2 * ab) else 0;
            cs[1].x = ab;
            cs[2].x = @max(-ac, @min(ac, x));
            cs[2].y = @sqrt(@max(0, ac * ac - x * x));
            if (!triple or findSpot(cs, 7, 0).margin > widest * 0.12) break;
            ab *= 0.94;
            ac *= 0.94;
            bc *= 0.94;
        }
        return;
    }
    const ring = total / tau;
    for (cs, 0..) |*c, i| {
        const angle = f(i) * tau / f(cs.len) - pi / 2;
        c.x = @cos(angle) * ring;
        c.y = @sin(angle) * ring;
    }
    for (0..300) |_| {
        var dx: [64]f64 = @splat(0);
        var dy = dx;
        var pulls = dx;
        for (cs, 0..) |a, i| {
            for (i + 1..cs.len) |j| {
                const b = cs[j];
                const apart = a.r + b.r + gap;
                var x = b.x - a.x;
                var y = b.y - a.y;
                var length = hypot(x, y);
                if (target[i][j] == null and length >= apart) continue;
                if (length < 1e-9) {
                    x = @cos(f(i + j));
                    y = @sin(f(i + j));
                    length = 1;
                }
                const move = (length - (target[i][j] orelse apart)) / 2 / length;
                dx[i] += x * move;
                dx[j] -= x * move;
                dy[i] += y * move;
                dy[j] -= y * move;
                pulls[i] += 1;
                pulls[j] += 1;
            }
        }
        for (cs, 0..) |*c, i| if (pulls[i] > 0) {
            c.x += dx[i] / pulls[i];
            c.y += dy[i] / pulls[i];
        };
    }
}
const Layout = struct { ox: f64, oy: f64, w: f64, h: f64, scale: f64 };
fn layout(m: *Model) !Layout {
    position(m);
    const cs = m.circles.items;
    var largest: f64 = 0;
    for (cs, 0..) |*a, i| {
        largest = @max(largest, a.r);
        for (i + 1..cs.len) |j| {
            const b = &cs[j];
            if (hypot(a.x - b.x, a.y - b.y) < a.r + b.r) {
                a.neighbors |= bit(j);
                b.neighbors |= bit(i);
            }
        }
    }
    var scale = if (largest > 0) 100 / largest else 1;
    var growth: f64 = 1;
    for (m.regions.items) |*r| {
        const c = cs[smallest(cs, r.mask)];
        const others = c.neighbors & ~r.mask;
        r.spot = findSpot(cs, r.mask, others);
        r.across = others != 0 and r.spot.margin < c.r * 0.2;
        if (r.across) r.spot = findSpot(cs, r.mask, 0);
        try r.measure(m.a, 4000);
        if (r.spot.margin > 0) growth = @max(growth, @min(1.6, (hypot(r.w, r.h) / 2 + 4) / (r.spot.margin * scale)));
    }
    scale *= growth;
    var left: f64 = inf;
    var right: f64 = -inf;
    var top: f64 = inf;
    var bottom: f64 = -inf;
    for (cs) |c| {
        left = @min(left, (c.x - c.r) * scale);
        right = @max(right, (c.x + c.r) * scale);
        top = @min(top, (c.y - c.r) * scale);
        bottom = @max(bottom, (c.y + c.r) * scale);
    }
    for (m.regions.items) |*r| {
        try r.measure(m.a, @max(72, r.spot.margin * scale * 1.8));
        left = @min(left, r.spot.x * scale - r.w / 2);
        right = @max(right, r.spot.x * scale + r.w / 2);
        top = @min(top, r.spot.y * scale - r.h / 2);
        bottom = @max(bottom, r.spot.y * scale + r.h / 2);
    }
    if (cs.len == 0) {
        left = 0;
        right = 0;
        top = 0;
        bottom = 0;
    }
    const th: f64 = if (m.title.len > 0) 36 else 0;
    const inner = @max(right - left, metrics.width(m.title, 16, 1));
    const ox = 8 + (inner - (right - left)) / 2 - left;
    const oy = 8 + th - top;
    for (cs) |*c| {
        c.x = c.x * scale + ox;
        c.y = c.y * scale + oy;
        c.r *= scale;
    }
    return .{ .ox = ox, .oy = oy, .scale = scale, .w = @ceil(inner + 16), .h = @ceil(bottom - top + th + 16) };
}
const Corner = struct {
    x: f64,
    y: f64,
    a: usize,
    b: usize,
    angle: f64 = 0,
    fn less(_: void, a: Corner, b: Corner) bool {
        return a.angle < b.angle;
    }
};
fn styleAttr(out: *Writer, style: Str) !void {
    if (style.len != 0) try out.print(" style=\"{s}\"", .{style});
}
fn overlap(out: *Writer, cs: []Circle, r: Region, opened: *bool) !void {
    var buf: [256]Corner = undefined;
    var n: usize = 0;
    for (cs, 0..) |a, i| {
        if (r.mask & bit(i) == 0) continue;
        for (i + 1..cs.len) |j| {
            if (r.mask & bit(j) == 0) continue;
            const b = cs[j];
            const dx = b.x - a.x;
            const dy = b.y - a.y;
            const d = hypot(dx, dy);
            if (d >= a.r + b.r or d <= @abs(a.r - b.r)) continue;
            const along = (a.r * a.r - b.r * b.r + d * d) / (2 * d);
            const up = @sqrt(@max(0, a.r * a.r - along * along));
            const mx = a.x + dx * along / d;
            const my = a.y + dy * along / d;
            check: for ([_]f64{ 1, -1 }) |sign| {
                const x = mx + sign * up * dy / d;
                const y = my - sign * up * dx / d;
                for (cs, 0..) |c, k| if (k != i and k != j and r.mask & bit(k) != 0 and hypot(x - c.x, y - c.y) > c.r * (1 + 1e-9)) continue :check;
                if (n == buf.len) return error.UnsupportedSyntax;
                buf[n] = .{ .x = x, .y = y, .a = i, .b = j };
                n += 1;
            }
        }
    }
    const small = cs[smallest(cs, r.mask)];
    if (n < 2) {
        for (cs, 0..) |c, i| if (r.mask & bit(i) != 0 and hypot(c.x - small.x, c.y - small.y) + small.r > c.r * (1 + 1e-9)) return;
    }
    if (!opened.*) {
        try out.writeAll("<g class=\"pele-venn-overlaps\">");
        opened.* = true;
    }
    try out.writeAll("<path class=\"pele-venn-overlap\" data-id=\"");
    try svg.escape(out, r.key);
    try out.writeAll("\" d=\"");
    if (n < 2) {
        const c = small;
        try svg.coords(out, "M#,#A#,# 0 1 1 #,#A#,# 0 1 1 #,#", .{ c.x - c.r, c.y, c.r, c.r, c.x + c.r, c.y, c.r, c.r, c.x - c.r, c.y });
    } else {
        const points = buf[0..n];
        var cx: f64 = 0;
        var cy: f64 = 0;
        for (points) |p| {
            cx += p.x / f(n);
            cy += p.y / f(n);
        }
        for (points) |*p| p.angle = std.math.atan2(p.y - cy, p.x - cx);
        std.mem.sort(Corner, points, {}, Corner.less);
        try svg.coords(out, "M#,#", .{ points[0].x, points[0].y });
        for (points, 0..) |p, i| {
            const q = points[(i + 1) % n];
            var narrow: f64 = inf;
            var radius: f64 = 0;
            var large: f64 = 0;
            for ([_]usize{ p.a, p.b }) |j| {
                if (j != q.a and j != q.b) continue;
                const c = cs[j];
                const start = std.math.atan2(p.y - c.y, p.x - c.x);
                var sweep = std.math.atan2(q.y - c.y, q.x - c.x) - start;
                if (sweep <= 0) sweep += tau;
                const x = c.x + c.r * @cos(start + sweep / 2);
                const y = c.y + c.r * @sin(start + sweep / 2);
                const width = hypot(x - (p.x + q.x) / 2, y - (p.y + q.y) / 2);
                if (width < narrow) {
                    narrow = width;
                    radius = c.r;
                    large = if (sweep > pi) 1 else 0;
                }
            }
            if (radius > 0) try svg.coords(out, "A#,# 0 # 1 #,#", .{ radius, radius, large, q.x, q.y }) else try svg.coords(out, "L#,#", .{ q.x, q.y });
        }
    }
    try out.writeAll("Z\" fill=\"none\"");
    try styleAttr(out, r.style.shape);
    try out.writeAll("/>");
}
fn linear(v: f64) f64 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}
fn ink(style: Style) ?Str {
    const fill = style.fill;
    if (style.opacity < 0.5 or fill.len == 0) return null;
    const light = "var(--pele-fg-on-light,#1f1f1f)";
    const dark = "var(--pele-fg-on-dark,#fff)";
    if (fill[0] == '#' and (fill.len == 4 or fill.len == 7)) {
        const step = (fill.len - 1) / 3;
        var lum: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |w, i| {
            const value = std.fmt.parseInt(u8, fill[1 + i * step ..][0..step], 16) catch return null;
            lum += w * linear(f(value) / @as(f64, if (step == 1) 15 else 255));
        }
        return if (lum > @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05) light else dark;
    }
    for ([_]Str{ "black", "blue", "green", "purple", "navy", "maroon", "teal", "indigo" }) |name| if (eq(fill, name)) return dark;
    for ([_]Str{ "white", "red", "yellow", "orange", "pink", "gray", "cyan", "lime", "gold" }) |name| if (eq(fill, name)) return light;
    return null;
}
fn drawLabel(out: *Writer, l: Line, style: Style, under: Style, x: f64, y: f64) !void {
    const color = if (style.colored) null else ink(under);
    if (l.id) |id| {
        try out.writeAll("<text class=\"pele-venn-text\" data-id=\"");
        try svg.escape(out, id);
        try out.print("\" font-size=\"13\" fill=\"{s}\"", .{color orelse "var(--_m)"});
    } else {
        try out.writeAll("<text class=\"pele-label\"");
        if (l.size != 16) try svg.coords(out, " font-size=\"#\"", .{l.size});
        if (color) |v| try out.print(" fill=\"{s}\"", .{v});
    }
    try styleAttr(out, style.text);
    const base = if (l.id == null) style.base else 0;
    const shift = l.lh / 2 + l.size * 0.35;
    if (base == 0 and l.parts.len == 1) {
        try svg.coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + shift });
        try svg.escape(out, l.parts[0]);
    } else {
        if (base & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
        if (base & 2 != 0) try out.writeAll(" font-style=\"italic\"");
        try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        for (l.parts, 0..) |part, i| {
            try svg.coords(out, "<tspan x=\"#\" y=\"#\">", .{ x, y + f(i) * l.lh + shift });
            try svg.escape(out, if (part.len == 0) " " else part);
            try out.writeAll("</tspan>");
        }
    }
    try out.writeAll("</text>");
}
pub fn render(temp: Alloc, source: Str, out: *Writer) !@import("root.zig").Metadata {
    var m = Model{ .a = temp };
    try m.parse(source);
    const box = try layout(&m);
    var bold = false;
    for (m.regions.items) |r| if (r.style.base & 1 != 0 and r.lines.items.len > 0) {
        bold = true;
    };
    try svg.begin(out, "venn", box.w, box.h, .{ .title = m.title.len > 0, .bold = bold });
    if (m.title.len > 0) {
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{box.w / 2});
        try svg.escape(out, m.title);
        try out.writeAll("</tspan></text>");
    }
    const palette = [_]Str{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    try out.writeAll("<g class=\"pele-venn-sets\">");
    for (m.circles.items, 0..) |c, i| {
        const k = i % 8;
        try out.writeAll("<circle class=\"pele-venn-set\" data-id=\"");
        try svg.escape(out, c.id);
        try svg.coords(out, "\" cx=\"#\" cy=\"#\" r=\"#\"", .{ c.x, c.y, c.r });
        try out.print(" fill=\"var(--pele-series-{d},{s})\" fill-opacity=\"0.2\" stroke=\"var(--pele-series-{d},{s})\"", .{ k + 1, palette[k], k + 1, palette[k] });
        if (m.styles.get(c.id)) |style| try styleAttr(out, style.shape);
        try out.writeAll("/>");
    }
    try out.writeAll("</g>");
    var opened = false;
    for (m.regions.items) |r| if (@popCount(r.mask) > 1 and r.style.shape.len > 0) {
        try overlap(out, m.circles.items, r, &opened);
    };
    if (opened) try out.writeAll("</g>");
    opened = false;
    for (m.regions.items) |r| {
        if (r.h == 0) continue;
        if (!opened) {
            try out.writeAll("<g class=\"pele-venn-labels\">");
            opened = true;
        }
        var under = Style{};
        if (!r.across) {
            if (@popCount(r.mask) == 1 and r.style.explicit_opacity) under = r.style;
            for (m.regions.items) |other| if (@popCount(other.mask) > 1 and other.style.shape.len > 0 and other.mask & r.mask == other.mask) {
                under = other.style;
            };
        }
        try out.writeAll("<g class=\"pele-venn-region\" data-id=\"");
        try svg.escape(out, r.key);
        try out.writeAll("\">");
        const x = r.spot.x * box.scale + box.ox;
        var y = r.spot.y * box.scale + box.oy - r.h / 2;
        for (r.lines.items) |line| {
            try drawLabel(out, line, if (line.id) |id| m.styles.get(id) orelse .{} else r.style, under, x, y);
            y += line.height();
        }
        try out.writeAll("</g>");
    }
    if (opened) try out.writeAll("</g>");
    try out.writeAll("</svg>");
    return .{ .type = "venn", .mermaidType = "venn", .width = box.w, .height = box.h };
}
test "Venn sorts union keys, paints overlap and rejects unknown sets" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "venn-beta\nset B\nset A\nunion B,A[\"X & Y\"]\nstyle A,B fill:#fff", &out);
    try std.testing.expectEqual(216, meta.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-venn-overlap\" data-id=\"A|B\"") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "X &amp; Y") != null);
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), "venn-beta\nset X\nunion X,Y", &out));
}

test "Venn preserves line breaks and bounds circle count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    _ = try render(arena.allocator(), "venn-beta\nset A[\"One<br/>Two\"]", &out);
    try std.testing.expectEqual(2, std.mem.count(u8, out.buffered(), "<tspan "));
    var source: Writer.Allocating = .init(arena.allocator());
    try source.writer.writeAll("venn-beta");
    for (0..65) |i| try source.writer.print("\nset A{d}", .{i});
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source.written(), &out));
}
