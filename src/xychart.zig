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
const Label = @import("quadrant_xy_label.zig").Label;
const AxisOptions = struct { title: bool = true, tick: bool = true, labels: bool = true, line: bool = true };
const Config = struct {
    width: f64 = 700,
    height: f64 = 500,
    horizontal: bool = false,
    values: bool = false,
    title: bool = true,
    legend: bool = true,
    x: AxisOptions = .{},
    y: AxisOptions = .{},
    fn parse(source: Text, in: *c.Input) !Config {
        var cfg: Config = .{};
        in.colors = @splat("");
        if (!std.mem.startsWith(u8, source, "---")) return cfg;
        var lines = std.mem.splitScalar(u8, source[3..], '\n');
        var config = false;
        var section: Text = "";
        var nested: Text = "";
        var level: usize = 0;
        var nested_level: usize = 0;
        while (lines.next()) |line| {
            const s = trim(line);
            if (eq(s, "---")) break;
            const sep = std.mem.findScalar(u8, s, ':') orelse continue;
            const key = trim(s[0..sep]);
            var val = trim(s[sep + 1 ..]);
            const indent = @intFromPtr(s.ptr) - @intFromPtr(line.ptr);
            if (indent == 0) {
                config = eq(key, "config");
                level = 0;
                section = "";
                nested = "";
                continue;
            }
            if (!config) continue;
            if (level == 0 or indent <= level) {
                section = key;
                level = indent;
                nested = "";
                continue;
            }
            if (indent <= nested_level) nested = "";
            if (val.len == 0) {
                nested = key;
                nested_level = indent;
                continue;
            }
            if (val.len >= 2 and (val[0] == '\'' or val[0] == '"') and val[val.len - 1] == val[0]) val = val[1 .. val.len - 1];
            if (eq(section, "themeVariables") and eq(nested, "xyChart") and eq(key, "plotColorPalette")) {
                var colors = std.mem.splitScalar(u8, val, ',');
                var n: usize = 0;
                while (colors.next()) |item| {
                    if (n == 8) break;
                    const color = trim(item);
                    if (color.len == 0 or color.len > 32) return bad;
                    for (color, 0..) |ch, i| if (!(std.ascii.isAlphanumeric(ch) or (i == 0 and ch == '#'))) return bad;
                    in.colors[n] = color;
                    n += 1;
                }
                for (n..8) |i| in.colors[i] = in.colors[i % n];
            }
            if (!eq(section, "xyChart")) continue;
            const on = eq(val, "true");
            if (eq(nested, "xAxis") or eq(nested, "yAxis")) {
                const opt = if (eq(nested, "xAxis")) &cfg.x else &cfg.y;
                if (eq(key, "showTitle")) opt.title = on else if (eq(key, "showLabel")) opt.labels = on else if (eq(key, "showTick")) opt.tick = on else if (eq(key, "showAxisLine")) opt.line = on;
            } else if (eq(key, "width") or eq(key, "height")) {
                const v = c.number(val) catch continue;
                if (v <= 0) continue;
                const dim = @round(std.math.clamp(v, 100, 4000));
                if (eq(key, "width")) cfg.width = dim else cfg.height = dim;
            } else if (eq(key, "chartOrientation")) cfg.horizontal = eq(val, "horizontal") else if (eq(key, "showDataLabel")) cfg.values = on else if (eq(key, "showTitle")) cfg.title = on else if (eq(key, "showLegend")) cfg.legend = on;
        }
        return cfg;
    }
};
const Datum = struct { value: f64, label: Text };
const Series = struct { bar: bool, name: Text, data: []const Datum, legend: Label = .{} };
const Range = struct {
    lo: f64,
    hi: f64,
    fn at(r: Range, v: f64) f64 {
        return (v - r.lo) / (r.hi - r.lo);
    }
};
fn word(a: A, s: *Text) !Text {
    if (s.len == 0) return bad;
    if (s.*[0] == '"') return trim(try c.quoted(a, s));
    const end = std.mem.findAny(u8, s.*, " \t,[]") orelse s.len;
    if (end == 0) return bad;
    const name = s.*[0..end];
    s.* = trim(s.*[end..]);
    return name;
}
fn value(s: Text) !f64 {
    const v = try c.number(s);
    if (@abs(v) > 1e100 or (v != 0 and @abs(v) < 1e-100)) return bad;
    return v;
}
const Model = struct {
    cfg: Config,
    xt: Text = "",
    yt: Text = "",
    x: ?Range = null,
    y: ?Range = null,
    categories: []const Text = &.{},
    plots: std.ArrayList(Series) = .empty,
    bars: usize = 0,
    count: usize = 1,
    fn parse(a: A, source: Text, in: *c.Input) !Model {
        var m = Model{ .cfg = try Config.parse(source, in) };
        var total: usize = 0;
        while (try in.next()) |raw| {
            var s = raw;
            if (eq(s, "horizontal") or eq(s, "vertical")) {
                m.cfg.horizontal = eq(s, "horizontal");
                continue;
            }
            if (c.take(&s, "x-axis") or c.take(&s, "y-axis")) {
                const is_x = raw[0] == 'x';
                if (s.len == 0) return bad;
                const name = if (s[0] == '"' or std.ascii.isAlphabetic(s[0])) try word(a, &s) else "";
                if (is_x) m.xt = name else m.yt = name;
                if (s.len == 0) continue;
                if (is_x and c.take(&s, "[")) {
                    var list: std.ArrayList(Text) = .empty;
                    while (true) {
                        if (list.items.len >= 32768) return bad;
                        try list.append(a, try word(a, &s));
                        if (!c.take(&s, ",")) break;
                    }
                    if (!eq(s, "]")) return bad;
                    m.categories = list.items;
                    m.x = null;
                } else {
                    const sep = std.mem.find(u8, s, "-->") orelse return bad;
                    const range = Range{ .lo = try value(trim(s[0..sep])), .hi = try value(trim(s[sep + 3 ..])) };
                    if (is_x) {
                        m.categories = &.{};
                        m.x = range;
                    } else m.y = range;
                }
            } else if (c.take(&s, "line") or c.take(&s, "bar")) {
                const bar = raw[0] == 'b';
                if (s.len == 0) return bad;
                const name = if (s[0] == '[') "" else try word(a, &s);
                if (!c.take(&s, "[")) return bad;
                var data: std.ArrayList(Datum) = .empty;
                while (true) {
                    const i = std.mem.findAny(u8, s, "\t ,]\"") orelse return bad;
                    const v = try value(s[0..i]);
                    s = trim(s[i..]);
                    const label = if (s.len > 0 and s[0] == '"') try word(a, &s) else "";
                    total += 1;
                    if (total > 32768) return bad;
                    if (m.categories.len == 0 or data.items.len < m.categories.len) try data.append(a, .{ .value = v, .label = if (bar) "" else label });
                    if (!c.take(&s, ",")) break;
                }
                if (!eq(s, "]") or m.plots.items.len >= 1024) return bad;
                if (m.categories.len == 0 and m.x == null) m.x = .{ .lo = 1, .hi = c.f(data.items.len) };
                if (bar) m.bars += 1;
                try m.plots.append(a, .{ .name = name, .bar = bar, .data = data.items });
                m.count = @max(m.count, data.items.len);
            } else return bad;
        }
        if (m.plots.items.len == 0) return bad;
        if (m.categories.len > 0) m.count = m.categories.len;
        if (!m.cfg.title) in.title = "" else if (in.title.len > 0 and in.title[0] == '"') {
            var t = in.title;
            in.title = try word(a, &t);
            if (t.len != 0) return bad;
        }
        return m;
    }
    fn valueRange(m: Model) Range {
        if (m.y) |r| if (r.lo != r.hi) return r;
        var lo: f64 = if (m.bars > 0) 0 else std.math.inf(f64);
        var hi = -lo;
        for (m.plots.items) |p| {
            for (p.data) |d| {
                lo = @min(lo, d.value);
                hi = @max(hi, d.value);
            }
        }
        if (lo == hi) {
            if (lo == 0) hi = 1 else {
                lo -= @abs(lo) / 2;
                hi += @abs(hi) / 2;
            }
        }
        return .{ .lo = lo, .hi = hi };
    }
};
fn decimal(a: A, v: f64) !Text {
    if (v == 0) return "0";
    if (@abs(v) < 1e-6 or @abs(v) >= 1e21) {
        const exp = try std.fmt.allocPrint(a, "{e}", .{v});
        const i = std.mem.findScalar(u8, exp, 'e') orelse return bad;
        if (exp[i + 1] == '-') return exp;
        return std.mem.concat(a, u8, &.{ exp[0 .. i + 1], "+", exp[i + 1 ..] });
    }
    return std.fmt.allocPrint(a, "{d}", .{v});
}
const Mark = struct { at: f64, label: Label };
fn tickIndex(step: f64, v: f64) f64 {
    return if (step > 0) v / step else v * -step;
}
fn tickValue(step: f64, i: f64) f64 {
    return if (step > 0) i * step else i / -step;
}
fn ticks(a: A, r: *Range, length: f64, spacing: f64, inset: f64, expand: bool) ![]const Mark {
    var marks: std.ArrayList(Mark) = .empty;
    if (r.lo == r.hi) {
        try marks.append(a, .{ .at = 0.5, .label = try Label.make(a, try decimal(a, r.lo), 14, 4000, 0) });
        return marks.items;
    }
    const raw = @abs(r.hi - r.lo) / std.math.clamp(@floor(length / spacing), 2, 10);
    const power = @floor(@log10(raw));
    const unit = raw / std.math.pow(f64, 10, power);
    const factor: f64 = if (unit >= 7.07) 10 else if (unit >= 3.16) 5 else if (unit >= 1.41) 2 else 1;
    // Use inverse steps for decimal ticks to avoid accumulated rounding noise.
    const step = if (power < 0) -std.math.pow(f64, 10, -power) / factor else factor * std.math.pow(f64, 10, power);
    if (expand) {
        r.lo = tickValue(step, @floor(tickIndex(step, r.lo) + 1e-9));
        r.hi = tickValue(step, @ceil(tickIndex(step, r.hi) - 1e-9));
        if (r.lo == r.hi) return bad;
    }
    const lo = @min(r.lo, r.hi);
    const hi = @max(r.lo, r.hi);
    var i = @round(tickIndex(step, lo));
    if (tickValue(step, i) < lo) i += 1;
    var last = @round(tickIndex(step, hi));
    if (tickValue(step, last) > hi) last -= 1;
    while (i <= last and marks.items.len < 100) : (i += 1) {
        const v = tickValue(step, i);
        try marks.append(a, .{ .at = inset + r.at(v) * (1 - 2 * inset), .label = try Label.make(a, try decimal(a, v), 14, 4000, 0) });
    }
    return marks.items;
}
const Bands = struct {
    labels: []const Label,
    width: f64 = 0,
    height: f64 = 0,
    fn marks(self: Bands, a: A, m: Model, length: f64, inset: f64) ![]const Mark {
        if (m.x) |x| {
            var r = x;
            return ticks(a, &r, length, if (m.cfg.horizontal) 32 else 80, inset, false);
        }
        const slot = 1 / c.f(m.count);
        const need = if (self.labels.len == 0) 8 else if (m.cfg.horizontal) self.height else self.width + 12;
        const every: usize = @intFromFloat(@max(1, @ceil(need / (length * slot))));
        var list: std.ArrayList(Mark) = .empty;
        var i: usize = 0;
        while (i < m.count) : (i += every) try list.append(a, .{ .at = (c.f(i) + 0.5) * slot, .label = if (self.labels.len > 0) self.labels[i] else .{} });
        return list.items;
    }
};
const Plot = struct {
    horizontal: bool,
    left: f64,
    top: f64,
    w: f64,
    h: f64,
    slot: f64,
    inset: f64,
    x: ?Range,
    y: Range,
    fn px(p: Plot, t: f64, v: f64) f64 {
        return p.left + (if (p.horizontal) v else t) * p.w;
    }
    fn py(p: Plot, t: f64, v: f64) f64 {
        return if (p.horizontal) p.top + t * p.h else p.top + p.h - v * p.h;
    }
    fn place(p: Plot, i: usize, n: usize) f64 {
        const x = p.x orelse return (c.f(i) + 0.5) * p.slot;
        const frac: f64 = if (n > 1) c.f(i) / c.f(n - 1) else if (x.lo != x.hi) 0 else 0.5;
        return p.inset + frac * (1 - 2 * p.inset);
    }
    fn rule(p: Plot, out: *W, v: f64) !void {
        if (p.horizontal) try coords(out, "M#,#V#", .{ p.px(0, v), p.top, p.top + p.h }) else try coords(out, "M#,#H#", .{ p.left, p.py(0, v), p.left + p.w });
    }
    fn span(p: Plot) f64 {
        return (if (p.horizontal) p.h else p.w) * p.slot;
    }
};
fn aligned(out: *W, label: Label, x: f64, y: f64, anchor: Text) !void {
    if (label.lines.len != 1) return label.draw(out, x + (if (eq(anchor, "start")) label.w / 2 else if (eq(anchor, "end")) -label.w / 2 else 0), y, .axis);
    try coords(out, "<text x=\"#\" y=\"#\" text-anchor=\"", .{ x, y + label.size * 0.35 });
    try out.writeAll(anchor);
    try out.writeAll("\">");
    try svg.escape(out, label.lines[0]);
    try out.writeAll("</text>");
}
fn group(out: *W, name: Text, size: usize, buf: *W.Allocating) !void {
    if (buf.written().len == 0) return;
    try out.print("<g class=\"pele-{s}\" font-size=\"{d}\"", .{ name, size });
    if (eq(name, "axis-labels")) try out.writeAll(" fill=\"var(--_m)\"");
    try out.writeByte('>');
    try out.writeAll(buf.written());
    try out.writeAll("</g>");
}
pub fn render(a: A, source: Text, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(a, source, "xychart");
    _ = c.take(&in.pending, "-beta");
    const m = try Model.parse(a, source, &in);
    const cfg = m.cfg;
    const hor = cfg.horizontal;
    const width = cfg.width;
    const height = cfg.height;
    const title = try Label.make(a, in.title, 16, width - 16, 1);
    var legend_space: f64 = 0;
    var legend_height: f64 = 0;
    var point_width: f64 = 0;
    var value_width: f64 = 0;
    for (m.plots.items) |*s| {
        if (cfg.legend and s.name.len > 0) {
            s.legend = try Label.make(a, s.name, 14, width * 0.3, 0);
            legend_space = @max(legend_space, s.legend.w + 44);
            legend_height += @max(26, s.legend.h + 6);
        }
        for (s.data) |d| {
            point_width = @max(point_width, c.width(d.label, 12, 0));
            if (hor and cfg.values and s.bar) value_width = @max(value_width, c.width(try decimal(a, d.value), 12, 0));
        }
    }
    const slot = 1 / c.f(m.count);
    const inset = if (m.x == null or m.bars > 0) slot / 2 else 0;
    const lc = if (hor) cfg.x else cfg.y;
    const bc = if (hor) cfg.y else cfg.x;
    const lt = try Label.make(a, if (!lc.title) "" else if (hor) m.xt else m.yt, 14, height * 0.8, 0);
    const bt = try Label.make(a, if (!bc.title) "" else if (hor) m.yt else m.xt, 14, width * 0.8, 0);
    const l_tick: f64 = if (lc.tick) 4 else 0;
    const b_tick: f64 = if (bc.tick) 4 else 0;
    const wrap = if (hor) width * 0.3 else @max(48, (width - 80 - legend_space) * slot - 8);
    var bands = Bands{ .labels = &.{} };
    if (cfg.x.labels) {
        const labels = try a.alloc(Label, m.categories.len);
        for (labels, m.categories) |*l, name| {
            l.* = try Label.make(a, name, 14, wrap, 0);
            bands.width = @max(bands.width, l.w);
            bands.height = @max(bands.height, l.h);
        }
        bands.labels = labels;
    }
    const bh: f64 = if (!bc.labels) 0 else if (hor or m.x != null) 21 else bands.height;
    const bottom_space = b_tick + (if (bh > 0) bh + 4 else 0) + (if (bt.h > 0) bt.h + 4 else 0);
    const headroom: f64 = if (hor) 0 else if (point_width > 0 or cfg.values) 22 else if (lc.labels) 10.5 else 0;
    const top = 8 + (if (title.h > 0) title.h + 12 else 0) + headroom;
    const h = @max(1, height - 8 - bottom_space - top);
    const bottom = top + h;
    var yr = m.valueRange();
    const expand = m.y == null or m.y.?.lo == m.y.?.hi;
    const lm = if (hor) try bands.marks(a, m, h, inset) else try ticks(a, &yr, h, 56, 0, expand);
    var lw: f64 = 0;
    if (lc.labels) {
        for (lm) |mark| lw = @max(lw, mark.label.w);
    }
    const left = 8 + (if (lt.h > 0) lt.h + 6 else 0) + (if (lw > 0) lw + 6 else 0) + l_tick;
    const beside = @max(if (point_width > 0) point_width + 12 else 0, if (value_width > 0) value_width + 8 else 0);
    const reach = if (hor) @min(width * 0.25, beside) else 0;
    var w = @max(1, width - 8 - left - legend_space - reach);
    const bm = if (hor) try ticks(a, &yr, w, 80, 0, expand) else try bands.marks(a, m, w, inset);
    if (bc.labels and legend_space + reach == 0) {
        var over: f64 = 0;
        for (bm) |mark| over = @max(over, mark.at * w + mark.label.w / 2 - w);
        w = @max(1, w - over);
    }
    const right = left + w;
    const p = Plot{ .horizontal = hor, .left = left, .top = top, .w = w, .h = h, .slot = slot, .inset = inset, .x = m.x, .y = yr };
    const meta = try in.begin(out, "xychart", width, height, false);
    try title.draw(out, width / 2, 8 + title.h / 2, .title);
    const grid = if (hor) bm else lm;
    if (grid.len > 0) {
        try out.writeAll("<path class=\"pele-grid\" d=\"");
        for (grid) |mark| try p.rule(out, mark.at);
        try out.writeAll("\" stroke=\"var(--_a)\"/>");
    }
    const base = std.math.clamp(yr.at(0), 0, 1);
    var values = W.Allocating.init(a);
    var points = W.Allocating.init(a);
    try out.writeAll("<g class=\"pele-plot\">");
    var bar: usize = 0;
    for ([_]bool{ true, false }) |bars| {
        for (m.plots.items, 0..) |s, i| {
            if (s.bar != bars) continue;
            try out.writeAll(if (bars) "<g class=\"pele-series pele-bars\"" else "<g class=\"pele-series pele-line\"");
            if (s.name.len > 0) {
                try out.writeAll(" data-id=\"");
                try svg.escape(out, s.name);
                try out.writeByte('"');
            }
            try out.writeAll(" fill=\"");
            try c.series(out, i);
            try out.writeAll("\">");
            const data = s.data[0..@min(s.data.len, m.count)];
            if (bars) {
                try drawBars(a, out, p, data, bar, m.bars, base, if (cfg.values) &values.writer else null);
                bar += 1;
            } else try drawLine(a, out, p, data, i, &points.writer);
            try out.writeAll("</g>");
        }
    }
    try out.writeAll("</g>");
    var axis = W.Allocating.init(a);
    var labels = W.Allocating.init(a);
    if (lc.line) try coords(&axis.writer, "M#,#V#", .{ left, top, bottom });
    if (bc.line) try coords(&axis.writer, "M#,#H#", .{ left, bottom, right });
    for (lm) |mark| {
        const y = if (hor) top + mark.at * h else bottom - mark.at * h;
        if (lc.tick) try coords(&axis.writer, "M#,#h-4", .{ left, y });
        if (lc.labels) try aligned(&labels.writer, mark.label, left - l_tick - 6, y, "end");
    }
    for (bm) |mark| {
        const x = left + mark.at * w;
        if (bc.tick) try coords(&axis.writer, "M#,#v4", .{ x, bottom });
        if (bc.labels) try aligned(&labels.writer, mark.label, x, bottom + b_tick + 4 + mark.label.h / 2, "middle");
    }
    if (m.bars > 0 and base > 0 and base < 1) try p.rule(&axis.writer, base);
    if (axis.written().len > 0) {
        try out.writeAll("<path class=\"pele-axis\" d=\"");
        try out.writeAll(axis.written());
        try out.writeAll("\" fill=\"none\" stroke=\"var(--_b)\"/>");
    }
    try group(out, "axis-labels", 14, &labels);
    if (lt.h + bt.h > 0) {
        try out.writeAll("<g class=\"pele-axis-titles\" font-size=\"14\">");
        if (lt.h > 0) {
            try coords(out, "<g transform=\"translate(#,#) rotate(-90)\">", .{ 8 + lt.h / 2, top + h / 2 });
            try lt.draw(out, 0, 0, .axis);
            try out.writeAll("</g>");
        }
        try bt.draw(out, left + w / 2, height - 8 - bt.h / 2, .axis);
        try out.writeAll("</g>");
    }
    try group(out, "data-labels", 12, &values);
    try group(out, "point-labels", 12, &points);
    var legend = W.Allocating.init(a);
    const l = &legend.writer;
    var ly = top + @max(0, (h - legend_height) / 2);
    const lx = right + reach + 24;
    for (m.plots.items, 0..) |s, i| {
        if (s.legend.h == 0) continue;
        const row = @max(26, s.legend.h + 6);
        if (ly + row > height) break;
        const y = ly + row / 2;
        try l.writeAll("<g class=\"pele-legend-item\" data-id=\"");
        try svg.escape(l, s.name);
        try l.writeAll("\">");
        if (s.bar) try coords(l, "<rect x=\"#\" y=\"#\" width=\"12\" height=\"12\" rx=\"2\" fill=\"", .{ lx, y - 6 }) else try coords(l, "<path d=\"M#,#h12\" stroke=\"", .{ lx, y });
        try c.series(l, i);
        try l.writeAll(if (s.bar) "\"/>" else "\" stroke-width=\"2\" stroke-linecap=\"round\"/>");
        try s.legend.draw(l, lx + 20 + s.legend.w / 2, y, .axis);
        try l.writeAll("</g>");
        ly += row;
    }
    try group(out, "legend", 14, &legend);
    try out.writeAll("</svg>");
    return meta;
}
fn drawBars(a: A, out: *W, p: Plot, data: []const Datum, index: usize, bars: usize, base: f64, labels: ?*W) !void {
    const thickness = p.span() * 0.7 / c.f(bars);
    const gap = if (bars > 1) @min(2, thickness * 0.2) else 0;
    const offset = (c.f(index) - c.f(bars - 1) / 2) * thickness - (thickness - gap) / 2;
    for (data, 0..) |d, i| {
        const t = p.place(i, data.len);
        const v = std.math.clamp(p.y.at(d.value), 0, 1);
        const from = @min(base, v);
        const to = @max(base, v);
        const x = if (p.horizontal) p.px(t, from) else p.px(t, 0) + offset;
        const y = if (p.horizontal) p.py(t, 0) + offset else p.py(t, to);
        const w = if (p.horizontal) (to - from) * p.w else thickness - gap;
        const h = if (p.horizontal) thickness - gap else (to - from) * p.h;
        try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"/>", .{ x, y, w, h });
        if (labels) |l| {
            const label = try Label.make(a, try decimal(a, d.value), 12, 4000, 0);
            if (p.horizontal) {
                if (h < 12) continue;
                try aligned(l, label, if (v >= base) x + w + 6 else x - 6, y + h / 2, if (v >= base) "start" else "end");
            } else {
                if (label.w + 2 > p.span() / c.f(bars)) continue;
                try aligned(l, label, x + w / 2, if (v >= base) y - 11 else y + h + 11, "middle");
            }
        }
    }
}
fn drawLine(a: A, out: *W, p: Plot, data: []const Datum, index: usize, labels: *W) !void {
    var path = W.Allocating.init(a);
    var dots = W.Allocating.init(a);
    var prev_t: f64 = 0;
    var prev_v: f64 = 0;
    var pen = false;
    for (data, 0..) |d, i| {
        const t = p.place(i, data.len);
        const v = p.y.at(d.value);
        const visible = v >= 0 and v <= 1;
        if (i == 0) {
            if (visible) try coords(&path.writer, "M#,#", .{ p.px(t, v), p.py(t, v) });
        } else {
            // Intersect the segment with both ends of the value axis.
            const dv = v - prev_v;
            var start: f64 = 0;
            var end: f64 = 1;
            if (dv != 0) {
                const low = -prev_v / dv;
                const high = (1 - prev_v) / dv;
                start = @max(0, @min(low, high));
                end = @min(1, @max(low, high));
            } else if (!visible) start = 2;
            if (start <= end) {
                const t0 = prev_t + (t - prev_t) * start;
                const v0 = prev_v + dv * start;
                const t1 = prev_t + (t - prev_t) * end;
                const v1 = prev_v + dv * end;
                if (!pen or start > 0) try coords(&path.writer, "M#,#", .{ p.px(t0, v0), p.py(t0, v0) });
                try coords(&path.writer, "L#,#", .{ p.px(t1, v1), p.py(t1, v1) });
            }
        }
        pen = visible;
        prev_t = t;
        prev_v = v;
        if (!visible) continue;
        const x = p.px(t, v);
        const y = p.py(t, v);
        if (p.span() >= 12) try coords(&dots.writer, "<circle cx=\"#\" cy=\"#\" r=\"3\"/>", .{ x, y });
        if (d.label.len > 0) {
            const label = try Label.make(a, d.label, 12, 4000, 0);
            const half = label.w / 2;
            if (p.horizontal) try aligned(labels, label, x + 10, y, "start") else try aligned(labels, label, @max(@min(x, p.left + p.w - half), p.left + half), y - 6 - label.h / 2, "middle");
        }
    }
    if (path.written().len > 0) {
        try out.writeAll("<path d=\"");
        try out.writeAll(path.written());
        try out.writeAll("\" fill=\"none\" stroke=\"");
        try c.series(out, index);
        try out.writeAll("\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>");
    }
    try out.writeAll(dots.written());
}

test "XY chart clips out-of-range lines and draws bars first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = W.fixed(&buf);
    _ = try render(arena.allocator(), "xychart horizontal\nx-axis [A,B]\ny-axis 0 --> 2\nline \"A & B\" [-1,3]\nbar [1,2]", &out);
    const s = out.buffered();
    const bar = std.mem.find(u8, s, "pele-bars") orelse return error.MissingBars;
    const line = std.mem.find(u8, s, "pele-line\" data-id=\"A &amp; B\"") orelse return error.MissingLine;
    try std.testing.expect(bar < line);
    try std.testing.expect(std.mem.find(u8, s, "<circle") == null);
    try std.testing.expect(std.mem.find(u8, s[line..], "<path d=\"M") != null);
    try std.testing.expectError(bad, render(arena.allocator(), "xychart\nline [1,]", &out));
}

test "XY chart resumes chart options after an axis section" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = W.fixed(&buf);
    const meta = try render(arena.allocator(), "---\nconfig:\n  xyChart:\n    xAxis:\n      showTick: false\n    showLegend: false\n    width: 550\n---\nxychart-beta\nbar \"Sales\" [2,3]", &out);
    try std.testing.expectEqual(@as(f64, 550), meta.width);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-legend") == null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "v4") == null);
}
