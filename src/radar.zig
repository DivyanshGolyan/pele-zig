const std = @import("std");
const svg = @import("svg.zig");
const c = @import("chart_common.zig");
const Text = c.Text;
const W = std.Io.Writer;
const Point = struct {
    x: f64,
    y: f64,
    fn scale(p: Point, r: f64) Point {
        return .{ .x = p.x * r, .y = p.y * r };
    }
};
const Name = struct { id: Text, label: Text };
const Axis = struct { name: Name, unit: Point = undefined, center: Point = undefined };
const Curve = struct { name: Name, values: std.ArrayList(f64) = .empty, refs: std.StringHashMapUnmanaged(f64) = .empty };
fn word(s: *Text) !Text {
    var n: usize = 0;
    while (n < s.len and (std.ascii.isAlphanumeric(s.*[n]) or s.*[n] == '_' or s.*[n] == '-')) n += 1;
    if (n == 0 or s.*[0] == '-' or s.*[n - 1] == '-') return error.UnsupportedSyntax;
    const token = s.*[0..n];
    s.* = c.trim(s.*[n..]);
    return token;
}
fn named(a: std.mem.Allocator, s: *Text) !Name {
    const id = try word(s);
    if (!c.take(s, "[")) return .{ .id = id, .label = id };
    const label = c.trim(try c.decode(a, try c.quoted(a, s)));
    if (!c.take(s, "]")) return error.UnsupportedSyntax;
    return .{ .id = id, .label = label };
}
fn value(s: *Text) !f64 {
    var n: usize = 0;
    while (n < s.len and (std.ascii.isDigit(s.*[n]) or s.*[n] == '.')) n += 1;
    const v = try c.number(s.*[0..n]);
    s.* = c.trim(s.*[n..]);
    return v;
}
fn resumeLine(in: *c.Input, s: *Text) !void {
    if (s.len == 0 or std.mem.startsWith(u8, s.*, "%%")) s.* = try in.next() orelse return error.UnsupportedSyntax;
}
const Model = struct {
    axes: std.ArrayList(Axis) = .empty,
    curves: std.ArrayList(Curve) = .empty,
    min: f64 = 0,
    max: ?f64 = null,
    ticks: f64 = 5,
    legend: bool = true,
    polygon: bool = false,
    fn parse(a: std.mem.Allocator, in: *c.Input) !Model {
        var model = Model{};
        var entries: usize = 0;
        while (try in.next()) |line| {
            var s = line;
            while (s.len > 0 and !std.mem.startsWith(u8, s, "%%")) {
                const key = try word(&s);
                if (c.eq(key, "axis")) {
                    while (true) {
                        if (model.axes.items.len >= 1024) return error.UnsupportedSyntax;
                        try model.axes.append(a, .{ .name = try named(a, &s) });
                        if (!c.take(&s, ",")) break;
                    }
                } else if (c.eq(key, "curve")) {
                    while (true) {
                        if (model.curves.items.len >= 1024) return error.UnsupportedSyntax;
                        var curve = Curve{ .name = try named(a, &s) };
                        if (!c.take(&s, "{")) return error.UnsupportedSyntax;
                        try resumeLine(in, &s);
                        const detailed = !std.ascii.isDigit(s[0]);
                        while (true) {
                            entries += 1;
                            if (entries > 100000) return error.UnsupportedSyntax;
                            if (detailed) {
                                const id = try word(&s);
                                _ = c.take(&s, ":");
                                const v = try value(&s);
                                const item = try curve.refs.getOrPut(a, id);
                                if (!item.found_existing) item.value_ptr.* = v;
                            } else try curve.values.append(a, try value(&s));
                            if (!c.take(&s, ",")) break;
                            try resumeLine(in, &s);
                        }
                        try resumeLine(in, &s);
                        if (!c.take(&s, "}")) return error.UnsupportedSyntax;
                        try model.curves.append(a, curve);
                        if (!c.take(&s, ",")) break;
                    }
                } else {
                    if (c.eq(key, "showLegend")) {
                        const b = try word(&s);
                        if (!c.eq(b, "true") and !c.eq(b, "false")) return error.UnsupportedSyntax;
                        model.legend = c.eq(b, "true");
                    } else if (c.eq(key, "graticule")) {
                        const mode = try word(&s);
                        if (!c.eq(mode, "polygon") and !c.eq(mode, "circle")) return error.UnsupportedSyntax;
                        model.polygon = c.eq(mode, "polygon");
                    } else if (c.eq(key, "min")) {
                        model.min = try value(&s);
                    } else if (c.eq(key, "max")) {
                        model.max = try value(&s);
                    } else if (c.eq(key, "ticks")) {
                        model.ticks = @min(32, try value(&s));
                    } else return error.UnsupportedSyntax;
                    _ = c.take(&s, ",");
                }
            }
        }
        if (model.axes.items.len * model.curves.items.len > 100000) return error.UnsupportedSyntax;
        var peak: f64 = 0;
        for (model.curves.items) |*curve| {
            if (curve.refs.count() > 0) {
                if (model.axes.items.len == 0) return error.UnsupportedSyntax;
                for (model.axes.items) |axis| try curve.values.append(a, curve.refs.get(axis.name.id) orelse return error.UnsupportedSyntax);
            }
            for (curve.values.items) |v| peak = @max(v, peak);
        }
        if (model.max == null) model.max = peak;
        return model;
    }
};
fn points(out: *W, pts: []const Point) !void {
    for (pts, 0..) |p, i| {
        if (i > 0) try out.writeByte(' ');
        try svg.coords(out, "#,#", .{ p.x, p.y });
    }
}
fn spline(out: *W, pts: []const Point, t: f64) !void {
    const n = pts.len;
    try svg.coords(out, "M#,#", .{ pts[0].x, pts[0].y });
    for (pts, 0..) |p, i| {
        const prev = pts[(i + n - 1) % n];
        const next = pts[(i + 1) % n];
        const after = pts[(i + 2) % n];
        try svg.coords(out, " C#,# #,# #,#", .{ p.x + (next.x - prev.x) * t, p.y + (next.y - prev.y) * t, next.x - (after.x - p.x) * t, next.y - (after.y - p.y) * t, next.x, next.y });
    }
    try out.writeAll(" Z");
}
fn offset(v: f64, half: f64) f64 {
    return if (v > 0.01) half else if (v < -0.01) -half else 0;
}
pub fn render(a: std.mem.Allocator, source: Text, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(a, source, "radar");
    const model = try Model.parse(a, &in);
    const axes = model.axes.items;
    const curves = model.curves.items;
    const width = in.num("width", 320, 1, 4000);
    const height = in.num("height", 320, 1, 4000);
    const radius = @min(width, height) / 2;
    const reach = radius * in.num("axisScaleFactor", 1, 0, 10);
    const at = radius * in.num("axisLabelFactor", 1.05, 0, 10) + 6;
    const tension = in.num("curveTension", 0.17, 0, 1);
    var x0 = -width / 2 - in.num("marginLeft", 16, 0, 2000);
    var x1 = width / 2 + in.num("marginRight", 16, 0, 2000);
    var y0 = -height / 2 - in.num("marginTop", 16, 0, 2000);
    var y1 = height / 2 + in.num("marginBottom", 16, 0, 2000);
    for (axes, 0..) |*axis, i| {
        const angle = 2 * std.math.pi * c.f(i) / c.f(axes.len) - std.math.pi / 2.0;
        const u = Point{ .x = @cos(angle), .y = @sin(angle) };
        axis.unit = u;
        const half = c.width(axis.name.label, 14, 0) / 2;
        const hh: f64 = if (axis.name.label.len > 0) 10.5 else 0;
        const x = u.x * at + offset(u.x, half);
        const y = u.y * at + offset(u.y, hh);
        axis.center = .{ .x = x, .y = y };
        x0 = @min(x0, x - half);
        x1 = @max(x1, x + half);
        y0 = @min(y0, y - hh);
        y1 = @max(y1, y + hh);
    }
    const legend = model.legend and curves.len > 0;
    const lx = x1 + 24;
    const ly = -13 * c.f(curves.len);
    if (legend) {
        var widest: f64 = 0;
        for (curves) |curve| widest = @max(widest, c.width(curve.name.label, 14, 0));
        x1 = lx + 20 + widest;
        y0 = @min(y0, ly);
        y1 = @max(y1, -ly);
    }
    const th: f64 = if (in.title.len == 0) 0 else 32;
    const body = @max(x1 - x0, c.width(in.title, 16, 1));
    const meta = try in.begin(out, "radar", @ceil(body + 16), @ceil(y1 - y0 + th + 16), false);
    try in.drawTitle(out, meta.width / 2, 20);
    try svg.coords(out, "<g transform=\"translate(#,#)\">", .{ 8 + (body - (x1 - x0)) / 2 - x0, 8 + th - y0 });
    const pts = try a.alloc(Point, axes.len);
    if (model.ticks > 0) {
        try out.writeAll("<g class=\"pele-graticule\" fill=\"none\" stroke=\"var(--_a)\">");
        var i: f64 = 0;
        while (i < model.ticks) : (i += 1) {
            const r = @min(radius, radius * (i + 1) / model.ticks);
            if (model.polygon) {
                for (axes, pts) |axis, *p| p.* = axis.unit.scale(r);
                try out.writeAll("<polygon points=\"");
                try points(out, pts);
                try out.writeAll("\"/>");
            } else try svg.coords(out, "<circle r=\"#\"/>", .{r});
        }
        try out.writeAll("</g>");
    }
    if (axes.len > 0) {
        try out.writeAll("<path class=\"pele-axes\" d=\"");
        for (axes) |axis| try svg.coords(out, "M0,0L#,#", .{ axis.unit.x * reach, axis.unit.y * reach });
        try out.writeAll("\" fill=\"none\" stroke=\"var(--_b)\"/>");
    }
    var open = false;
    for (curves, 0..) |curve, i| {
        if (curve.values.items.len != axes.len) continue;
        if (!open) {
            try out.writeAll("<g class=\"pele-curves\" fill-opacity=\"0.2\" stroke-width=\"1.5\" stroke-linejoin=\"round\">");
            open = true;
        }
        for (axes, pts, curve.values.items) |axis, *p, v| {
            const delta = @min(@max(v, model.min), model.max.?) - model.min;
            const range = model.max.? - model.min;
            const scaled = radius * delta;
            const r = if (range == 0) 0 else if (std.math.isFinite(scaled)) scaled / range else radius * (delta / range);
            p.* = axis.unit.scale(r);
        }
        try out.writeAll(if (model.polygon) "<polygon" else "<path");
        try out.writeAll(" class=\"pele-curve\" data-id=\"");
        try svg.escape(out, curve.name.id);
        try out.writeAll("\" fill=\"");
        try c.series(out, i);
        try out.writeAll("\" stroke=\"");
        try c.series(out, i);
        if (model.polygon) {
            try out.writeAll("\" points=\"");
            try points(out, pts);
        } else {
            try out.writeAll("\" d=\"");
            try spline(out, pts, tension);
        }
        try out.writeAll("\"/>");
    }
    if (open) try out.writeAll("</g>");
    if (axes.len > 0) {
        try out.writeAll("<g class=\"pele-axis-labels\" font-size=\"14\">");
        for (axes) |axis| {
            try out.writeAll("<g class=\"pele-axis-label\" data-id=\"");
            try svg.escape(out, axis.name.id);
            try out.writeAll("\">");
            try c.label(out, axis.name.label, axis.center.x, axis.center.y);
            try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    if (legend) {
        try out.writeAll("<g class=\"pele-legend\" font-size=\"14\">");
        for (curves, 0..) |curve, i| try c.legend(out, curve.name.id, curve.name.label, i, lx, ly + c.f(i) * 26 + 13, true, c.width(curve.name.label, 14, 0));
        try out.writeAll("</g>");
    }
    try out.writeAll("</g></svg>");
    return meta;
}
test "named radar entries follow axes and omit the hidden legend" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    const a = arena.allocator();
    _ = try render(a, "radar-beta\naxis a,b,c\ncurve x{b:2,a:4,c:1}\nshowLegend false", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M0,-160 C") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-legend") == null);
    try std.testing.expectError(error.UnsupportedSyntax, render(a, "radar-beta\naxis a,b\ncurve x{b:2}", &out));
}
