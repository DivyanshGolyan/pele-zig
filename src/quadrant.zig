const std = @import("std");
const c = @import("chart_common.zig");
const svg = @import("svg.zig");
const Text = c.Text;
const W = std.Io.Writer;
const A = std.mem.Allocator;
const bad = error.UnsupportedSyntax;
const trim = c.trim;
const eq = c.eq;
const coords = svg.coords;

const Style = struct {
    radius: ?f64 = null,
    fill: ?Text = null,
    stroke: ?Text = null,
    pixels: ?Text = null,
    fn parse(s: Text) !Style {
        var style: Style = .{};
        var fields = std.mem.tokenizeScalar(u8, s, ',');
        while (fields.next()) |field| {
            const i = std.mem.findScalar(u8, field, ':') orelse return bad;
            const key = trim(field[0..i]);
            var v = trim(field[i + 1 ..]);
            if (eq(key, "color") or eq(key, "stroke-color")) {
                if (v.len > 0 and v[0] == '#') v = v[1..];
                if (v.len != 3 and v.len != 6) return bad;
                for (v) |b| if (!std.ascii.isHex(b)) return bad;
                if (eq(key, "color")) style.fill = v else style.stroke = v;
            } else {
                const px = eq(key, "stroke-width");
                if (px) {
                    if (!std.mem.endsWith(u8, v, "px")) return bad;
                    v = v[0 .. v.len - 2];
                } else if (!eq(key, "radius")) return bad;
                if (v.len == 0 or v.len > 12) return bad;
                for (v) |b| if (!std.ascii.isDigit(b)) return bad;
                if (px) style.pixels = v else style.radius = try c.number(v);
            }
        }
        return style;
    }
};
const Point = struct { x: f64, y: f64, name: Text, class: Text, style: Style, reach: f64 = 0 };
const Box = struct {
    l: f64,
    t: f64,
    r: f64,
    b: f64,
    fn center(x: f64, y: f64, hw: f64, hh: f64) Box {
        return .{ .l = x - hw, .t = y - hh, .r = x + hw, .b = y + hh };
    }
    fn free(self: Box, others: []const Box) bool {
        for (others) |o| if (o.l < o.r and o.t < o.b and self.l < o.r and self.r > o.l and self.t < o.b and self.b > o.t) return false;
        return true;
    }
};
fn text(a: A, s: Text) !Text {
    var v = trim(s);
    if (v.len == 0) return bad;
    if (v[0] != '"') return v;
    const result = try c.quoted(a, &v);
    if (v.len != 0) return bad;
    return trim(result);
}
const Model = struct {
    headings: [4]Text = @splat(""),
    axes: [4]Text = @splat(""),
    classes: std.StringHashMapUnmanaged(Style) = .empty,
    points: std.ArrayList(Point) = .empty,
    fn parse(a: A, in: *c.Input) !Model {
        var m: Model = .{};
        while (try in.next()) |raw| {
            var s = raw;
            if (c.take(&s, "quadrant-")) {
                if (s.len < 2 or s[0] < '1' or s[0] > '4') return bad;
                m.headings[s[0] - '1'] = try text(a, s[1..]);
            } else if (c.take(&s, "x-axis") or c.take(&s, "y-axis")) {
                const k: usize = if (raw[0] == 'x') 0 else 2;
                const i = std.mem.find(u8, s, "-->") orelse s.len;
                m.axes[k] = try text(a, s[0..i]);
                if (i < s.len) {
                    if (trim(s[i + 3 ..]).len == 0) m.axes[k] = try std.mem.concat(a, u8, &.{ m.axes[k], " ⟶ " }) else m.axes[k + 1] = try text(a, s[i + 3 ..]);
                }
            } else if (c.take(&s, "classDef")) {
                const i = std.mem.findAny(u8, s, " \t") orelse return bad;
                try m.classes.put(a, s[0..i], try Style.parse(s[i..]));
            } else {
                const start = std.mem.findScalar(u8, s, '[') orelse return bad;
                var name = trim(s[0..start]);
                if (name.len == 0 or name[name.len - 1] != ':') return bad;
                name = trim(name[0 .. name.len - 1]);
                var class: Text = "";
                if (std.mem.findLast(u8, name, ":::")) |i| {
                    class = trim(name[i + 3 ..]);
                    name = name[0..i];
                }
                s = s[start + 1 ..];
                const comma = std.mem.findScalar(u8, s, ',') orelse return bad;
                const end = std.mem.findScalar(u8, s, ']') orelse return bad;
                if (comma >= end or m.points.items.len >= 16384) return bad;
                try m.points.append(a, .{ .name = try text(a, name), .class = class, .x = try c.number(trim(s[0..comma])), .y = try c.number(trim(s[comma + 1 .. end])), .style = try Style.parse(s[end + 1 ..]) });
            }
        }
        return m;
    }
};
fn sizeAttr(out: *W, size: f64, base: f64) !void {
    if (size != base) try out.print(" font-size=\"{d}\"", .{size});
}
const Label = struct {
    lines: []const Text = &.{},
    w: f64 = 0,
    h: f64 = 0,
    lh: f64 = 0,
    size: f64 = 0,
    fn make(a: A, s: Text, size: f64, limit: f64, bold: u8) !Label {
        if (s.len == 0) return .{};
        var lines: std.ArrayList(Text) = .empty;
        var words = std.mem.tokenizeScalar(u8, s, ' ');
        var start: usize = 0;
        var end: usize = 0;
        var width: f64 = 0;
        var widest: f64 = 0;
        while (words.next()) |word| {
            const i = @intFromPtr(word.ptr) - @intFromPtr(s.ptr);
            const next = c.width(word, size, bold);
            const gap = c.width(s[end..i], size, bold);
            if (end > start and width + gap + next > @max(limit, 40)) {
                try lines.append(a, s[start..end]);
                widest = @max(widest, width);
                start = i;
                width = next;
            } else width += gap + next;
            end = i + word.len;
        }
        try lines.append(a, s[start..end]);
        const lh = @round(size * if (lines.items.len > 1) @as(f64, 1.3) else 1.5);
        return .{ .lines = lines.items, .w = @max(widest, width), .h = lh * c.f(lines.items.len), .lh = lh, .size = size };
    }
    fn draw(self: Label, out: *W, x: f64, y: f64, role: enum { title, heading, axis, point }) !void {
        if (self.lines.len == 0) return;
        try out.writeAll("<text");
        switch (role) {
            .title => {
                try out.writeAll(" class=\"pele-title\"");
                try sizeAttr(out, self.size, 16);
                try out.writeAll(" font-weight=\"var(--_tw)\"");
            },
            .heading => {
                try out.writeAll(" class=\"pele-label\"");
                try sizeAttr(out, self.size, 16);
                try out.writeAll(" fill=\"var(--_fg)\" stroke=\"none\"");
            },
            .point => try out.writeAll(" class=\"pele-label\""),
            .axis => {},
        }
        var baseline = y - self.h / 2 + self.lh / 2 + self.size * 0.35;
        if (self.lines.len == 1 and role != .title) {
            try coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, baseline });
            try svg.escape(out, self.lines[0]);
        } else {
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            for (self.lines) |line| {
                try coords(out, "<tspan x=\"#\" y=\"#\">", .{ x, baseline });
                try svg.escape(out, line);
                try out.writeAll("</tspan>");
                baseline += self.lh;
            }
        }
        try out.writeAll("</text>");
    }
};
fn font(in: *const c.Input, key: Text, default: f64) f64 {
    return @max(4, in.num(key, default, -1e9, 72));
}
pub fn render(a: A, source: Text, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(a, source, "quadrantChart");
    const m = try Model.parse(a, &in);
    const width = @round(@max(100, in.num("chartWidth", 500, 0, 4000)));
    const height = @round(@max(100, in.num("chartHeight", 500, 0, 4000)));
    const outer = in.num("quadrantPadding", 8, 0, 200);
    const side = width - 2 * outer;
    const xp = in.num("xAxisLabelPadding", 5, 0, 200);
    const yp = in.num("yAxisLabelPadding", 5, 0, 200);
    const has = m.points.items.len > 0;
    const below = has or eq(in.option("xAxisPosition", ""), "bottom");
    const right = eq(in.option("yAxisPosition", ""), "right");
    const title = try Label.make(a, in.title, font(&in, "titleFontSize", 16), side, 1);
    const tp = in.num("titlePadding", 10, 0, 200);
    const ts = if (title.h > 0) title.h + tp else 0;
    const xs = font(&in, "xAxisLabelFontSize", 14);
    const ys = font(&in, "yAxisLabelFontSize", 14);
    const xl = try Label.make(a, m.axes[0], xs, if (m.axes[1].len > 0) side / 2 - 16 else side, 0);
    const xr = try Label.make(a, m.axes[1], xs, side / 2 - 16, 0);
    const xh = @max(xl.h, xr.h);
    const xspace = if (xh > 0) xh + xp else 0;
    const tall = height - 2 * outer - ts - xspace;
    const yb = try Label.make(a, m.axes[2], ys, if (m.axes[3].len > 0) tall / 2 - 16 else tall, 0);
    const yt = try Label.make(a, m.axes[3], ys, tall / 2 - 16, 0);
    const yh = @max(yb.h, yt.h);
    const yspace = if (yh > 0) yh + yp else 0;
    const left = outer + if (right) 0 else yspace;
    const top = outer + ts + if (below) 0 else xspace;
    const w = @max(0, side - yspace);
    const h = @max(0, tall);
    const tw = @max(0, (w - 4) / 2);
    const th = @max(0, (h - 4) / 2);
    var taken: std.ArrayList(Box) = .empty;
    try taken.append(a, .{ .l = left + tw, .t = top, .r = left + w - tw, .b = top + h });
    try taken.append(a, .{ .l = left, .t = top + th, .r = left + w, .b = top + h - th });
    const meta = try in.begin(out, "quadrantChart", width, height, true);
    try title.draw(out, width / 2, tp / 2 + title.h / 2, .title);
    try out.writeAll("<g class=\"pele-quadrants\" fill=\"var(--_s)\" stroke=\"var(--_b)\">");
    for (m.headings, 0..) |s, i| {
        const x = if (i == 0 or i == 3) left + w - tw else left;
        const y = if (i < 2) top else top + h - th;
        const label = try Label.make(a, s, font(&in, "quadrantLabelFontSize", 16), tw - 16, 0);
        const cx = x + tw / 2;
        const cy = if (has) y + in.num("quadrantTextTopPadding", 5, 0, 200) + label.h / 2 else y + th / 2;
        try taken.append(a, Box.center(cx, cy, label.w / 2, label.h / 2));
        try out.print("<g class=\"pele-quadrant\" data-id=\"{d}\">", .{i + 1});
        try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" style=\"rx:var(--_r)\"/>", .{ x, y, tw, th });
        try label.draw(out, cx, cy, .heading);
        try out.writeAll("</g>");
    }
    try out.writeAll("</g>");
    if (xh + yh > 0) {
        try out.print("<g class=\"pele-axis-labels\" font-size=\"{d}\" fill=\"var(--_m)\">", .{xs});
        const y = if (below) top + h + xp + xh / 2 else top - xp - xh / 2;
        try xl.draw(out, if (xr.h > 0) left + w / 4 else left + xl.w / 2, y, .axis);
        try xr.draw(out, left + w * 3 / 4, y, .axis);
        const x = if (right) left + w + yp + yh / 2 else left - yp - yh / 2;
        for ([_]Label{ yb, yt }, 0..) |label, i| {
            if (label.h == 0) continue;
            const cy = if (i == 1) top + h / 4 else if (yt.h > 0) top + h * 3 / 4 else top + h - yb.w / 2;
            try coords(out, "<g transform=\"translate(#,#) rotate(-90)\"", .{ x, cy });
            try sizeAttr(out, ys, xs);
            try out.writeByte('>');
            try label.draw(out, 0, 0, .axis);
            try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    var n: usize = 0;
    for (m.points.items) |p| {
        if (p.x < 0 or p.y < 0 or p.x > 1 or p.y > 1) continue;
        m.points.items[n] = p;
        n += 1;
    }
    if (n > 0) {
        const points = m.points.items[0..n];
        const careful = n <= 300;
        try out.writeAll("<g class=\"pele-points\" fill=\"");
        try c.series(out, 0);
        try out.writeAll("\">");
        for (0..n) |i| {
            const p = &points[n - i - 1];
            const shared = m.classes.get(p.class) orelse Style{};
            const r = @min(2000, p.style.radius orelse shared.radius orelse in.num("pointRadius", 5, 0, 200));
            const fill = p.style.fill orelse shared.fill;
            const stroke = p.style.stroke orelse shared.stroke;
            const pixels = p.style.pixels orelse shared.pixels;
            p.x = left + p.x * w;
            p.y = top + (1 - p.y) * h;
            p.reach = r + if (pixels) |v| @min(400, try c.number(v)) / 2 else 0;
            if (careful) try taken.append(a, Box.center(p.x, p.y, p.reach, p.reach));
            try out.writeAll("<circle class=\"pele-point");
            if (p.class.len > 0) {
                try out.writeByte(' ');
                try svg.escape(out, p.class);
            }
            try out.writeAll("\" data-id=\"");
            try svg.escape(out, p.name);
            try coords(out, "\" cx=\"#\" cy=\"#\" r=\"#\"", .{ p.x, p.y, r });
            if (pixels != null and stroke == null) {
                try out.writeAll(" stroke=\"");
                try c.series(out, 0);
                try out.writeByte('"');
            }
            if (fill != null or pixels != null) {
                try out.writeAll(" style=\"");
                if (fill) |v| try out.print("fill:#{s};", .{v});
                if (pixels) |v| {
                    if (stroke) |color| try out.print("stroke:#{s};", .{color});
                    try out.print("stroke-width:{s}px;", .{v});
                }
                try out.writeByte('"');
            }
            try out.writeAll("/>");
        }
        const ps = font(&in, "pointLabelFontSize", 12);
        const pad = in.num("pointTextPadding", 5, 0, 200);
        try out.print("</g><g class=\"pele-point-labels\" font-size=\"{d}\">", .{ps});
        for (points) |p| {
            const label = try Label.make(a, p.name, ps, w, 0);
            const hw = label.w / 2;
            const hh = label.size * 0.6 + (label.h - label.lh) / 2;
            const away = p.reach + pad;
            const inset = @min(away, @max(0, (tw - label.w) / 2));
            const heading: usize = if (p.x < left + w / 2) (if (p.y < top + h / 2) 3 else 4) else (if (p.y < top + h / 2) 2 else 5);
            const xx = [_]f64{ p.x, p.x, p.x + away + hw, p.x - away - hw, p.x };
            const yy = [_]f64{ p.y + away + hh, p.y - away - hh, p.y, p.y, @max(p.y + away, taken.items[heading].b + pad) + hh };
            var tx = p.x;
            var ty = yy[0];
            var found = false;
            // Allow labels to cross quadrant gaps only on the second pass.
            for (0..10) |k| {
                const i = k % 5;
                const margin = if (i == 4) inset else 0;
                const x = if ((i < 2 or i == 4) and label.w < w) @min(@max(xx[i], left + hw + margin), left + w - hw - margin) else xx[i];
                const y = yy[i];
                const box = Box.center(x, y, hw, hh);
                if (box.l < left or box.r > left + w or box.t < top or box.b > top + h) continue;
                const free = !careful or box.free(taken.items[if (k < 5) @as(usize, 0) else 2..]);
                if (!found or free) {
                    tx = x;
                    ty = y;
                    found = true;
                }
                if (free) break;
            }
            if (careful) try taken.append(a, Box.center(tx, ty, hw, hh));
            try label.draw(out, tx, ty, .point);
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return meta;
}

test "quadrant points inherit later classes and keep labels escaped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    _ = try render(arena.allocator(), "quadrantChart\nA & B:::big: [1,0]\nclassDef big radius: 9", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "data-id=\"A &amp; B\" cx=\"492\" cy=\"492\" r=\"9\"") != null);
    try std.testing.expectError(bad, render(arena.allocator(), "quadrantChart\nA: [0,1] color: red", &out));
}
