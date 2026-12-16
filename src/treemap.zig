const ht = @import("hierarchy_text.zig");
const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const A = std.mem.Allocator;
const W = std.Io.Writer;
const S = []const u8;
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \r\t");
}
fn starts(s: S, p: S) bool {
    return std.mem.startsWith(u8, s, p);
}
fn eq(s: S, p: S) bool {
    return std.mem.eql(u8, s, p);
}
fn num(i: usize) f64 {
    return @floatFromInt(i);
}
fn round(x: f64) f64 {
    return @floor(x + 0.5);
}
const Style = struct {
    shape: S = "",
    color: S = "",
    fill: S = "",
    ink: S = "",
    fn init(a: A, s: S) !Style {
        if (s.len > 512) return error.UnsupportedSyntax;
        var st = Style{};
        var parts = std.mem.tokenizeAny(u8, s, ",;");
        var shape = std.Io.Writer.Allocating.init(a);
        while (parts.next()) |part| {
            const i = std.mem.findScalar(u8, part, ':') orelse return error.UnsupportedSyntax;
            const key = trim(part[0..i]);
            const v = trim(part[i + 1 ..]);
            for (v) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, "#.-%", ch) == null) return error.UnsupportedSyntax;
            if (eq(key, "color")) {
                st.color = v;
                continue;
            }
            if (eq(key, "fill")) st.fill = v else if (!eq(key, "stroke") and !eq(key, "stroke-width")) return error.UnsupportedSyntax;
            try shape.writer.print("{s}:{s};", .{ key, v });
        }
        st.shape = shape.written();
        if (st.color.len == 0 and starts(st.fill, "#") and (st.fill.len == 4 or st.fill.len == 7)) {
            const len = (st.fill.len - 1) / 3;
            var lum: f64 = 0;
            for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
                const v = std.fmt.parseInt(u8, st.fill[1 + i * len ..][0..len], 16) catch return error.UnsupportedSyntax;
                const f = num(v) / @as(f64, if (len == 1) 15 else 255);
                lum += weight * if (f <= 0.04045) f / 12.92 else std.math.pow(f64, (f + 0.055) / 1.055, 2.4);
            }
            st.ink = if (lum > @sqrt(1.05 * (std.math.pow(f64, (31.0 / 255.0 + 0.055) / 1.055, 2.4) + 0.05)) - 0.05) " fill=\"var(--pele-fg-on-light,#1f1f1f)\"" else " fill=\"var(--pele-fg-on-dark,#fff)\"";
        }
        return st;
    }
    fn text(st: Style, out: *W, muted: bool, s: S) !void {
        if (st.ink.len != 0) try out.writeAll(st.ink) else if (muted) try out.writeAll(" fill=\"var(--_m)\"");
        if (st.color.len != 0) try out.print(" style=\"fill:{s};\"", .{st.color});
        try out.writeByte('>');
        try svg.escape(out, s);
        try out.writeAll("</text>");
    }
};
const Config = struct {
    acc: ht.Accessibility = .{},
    pad: f64 = 8,
    width: f64 = 640,
    height: f64 = 400,
    gap: ?f64 = null,
    show: bool = true,
    format: S = ",",
    title: S = "",
    styles: std.StringHashMapUnmanaged(Style) = .empty,
    leaves: usize = 0,
    fn setting(c: *Config, s: S) !void {
        const pos = std.mem.findScalar(u8, s, ':') orelse return error.UnsupportedSyntax;
        const key = trim(s[0..pos]);
        const v = std.mem.trim(u8, trim(s[pos + 1 ..]), "'\"");
        if (eq(key, "title")) c.title = v else if (eq(key, "showValues")) c.show = !eq(v, "false") else if (eq(key, "valueFormat")) {
            if (v.len > 48) return error.UnsupportedSyntax;
            c.format = v;
        } else {
            const n = std.fmt.parseFloat(f64, v) catch return;
            if (eq(key, "diagramPadding") and n >= 0) c.pad = @min(n, 2000);
            if (eq(key, "nodeWidth") and n >= 1) c.width = round(@min(n, 400) * 10);
            if (eq(key, "nodeHeight") and n >= 1) c.height = round(@min(n, 400) * 10);
            if (eq(key, "padding") and n >= 0) c.gap = @min(n, 200);
        }
    }
};
const Box = struct {
    name: S = "",
    cls: S = "",
    parent: usize = 0,
    series: usize = 0,
    level: usize = 0,
    leaf: bool = false,
    value: f64 = 0,
    children: std.ArrayList(usize) = .empty,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    header: f64 = 0,
    fn larger(boxes: []Box, a: usize, b: usize) bool {
        return boxes[a].value > boxes[b].value;
    }
};
fn parse(a: A, source: S, c: *Config) ![]Box {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var yaml = false;
    var header = false;
    var list: std.ArrayList(Box) = .empty;
    try list.append(a, .{});
    var p: usize = 0;
    while (lines.next()) |raw| {
        const s = trim(raw);
        if (s.len == 0 or starts(s, "%%")) continue;
        if (!header) {
            if (eq(s, "---")) {
                yaml = !yaml;
                continue;
            }
            if (yaml) {
                try c.setting(s);
                continue;
            }
            if (!eq(s, "treemap-beta") and !eq(s, "treemap")) return error.UnsupportedSyntax;
            header = true;
            continue;
        }
        if (try c.acc.consume(a, s)) continue;
        if (starts(s, "title ")) {
            c.title = trim(s[6..]);
            continue;
        }
        if (starts(s, "classDef ")) {
            const rest = trim(s[9..]);
            const at = std.mem.findAny(u8, rest, " \t") orelse return error.UnsupportedSyntax;
            try c.styles.put(a, rest[0..at], try Style.init(a, rest[at + 1 ..]));
            continue;
        }
        if (s[0] != '"' and s[0] != '\'') return error.UnsupportedSyntax;
        const end = std.mem.findScalarPos(u8, s, 1, s[0]) orelse return error.UnsupportedSyntax;
        const level = @intFromPtr(s.ptr) - @intFromPtr(raw.ptr);
        while (p != 0 and list.items[p].level >= level) p = list.items[p].parent;
        const parent = &list.items[p];
        var b = Box{ .name = try ht.decode(a, s[1..end]), .level = level, .parent = p, .series = if (p == 0) parent.children.items.len else parent.series };
        var tail = trim(s[end + 1 ..]);
        if (std.mem.find(u8, tail, ":::")) |at| {
            b.cls = trim(tail[at + 3 ..]);
            tail = trim(tail[0..at]);
        }
        if (tail.len != 0) {
            if (tail[0] != ':' and tail[0] != ',') return error.UnsupportedSyntax;
            const digits = try std.mem.replaceOwned(u8, a, trim(tail[1..]), ",", "");
            for (digits) |ch| if (!std.ascii.isDigit(ch) and ch != '.') return error.UnsupportedSyntax;
            b.value = std.fmt.parseFloat(f64, digits) catch return error.UnsupportedSyntax;
            if (!std.math.isFinite(b.value)) return error.UnsupportedSyntax;
            b.leaf = true;
            if (b.value > 0) c.leaves += 1;
        }
        const id = list.items.len;
        if (id > 10000) return error.UnsupportedSyntax;
        try parent.children.append(a, id);
        if (!b.leaf) p = id;
        try list.append(a, b);
    }
    if (!header) return error.UnsupportedSyntax;
    var i = list.items.len;
    while (i > 1) {
        i -= 1;
        const b = list.items[i];
        list.items[b.parent].value += b.value;
    }
    return list.items;
}
fn place(a: A, boxes: []Box, placed: *std.ArrayList(usize), parent: usize, side: f64, gap: f64) !void {
    const p = boxes[parent];
    const ids = p.children.items;
    std.mem.sort(usize, ids, boxes, Box.larger);
    var count: usize = 0;
    var rest: f64 = 0;
    for (ids) |id| {
        if (boxes[id].value <= 0) break;
        count += 1;
        rest += boxes[id].value;
    }
    if (count == 0) return;
    if (!std.math.isFinite(rest)) return error.UnsupportedSyntax;
    const x0 = p.x + side;
    const y0 = p.y + p.header;
    const xmax = p.x + p.w - side;
    const ymax = p.y + p.h - side;
    const g = gap / 2;
    var x = x0 - g;
    var y = y0 - g;
    var w = xmax - x0 + gap;
    var h = ymax - y0 + gap;
    var from: usize = 0;
    while (from < count) {
        const scale = w * h / rest;
        const small = @min(w, h);
        var sum = boxes[ids[from]].value * scale;
        const largest = sum;
        var worst = @max(small * small * largest / (sum * sum), (sum * sum) / (small * small * largest));
        var to = from + 1;
        while (to < count) : (to += 1) {
            const smallest = boxes[ids[to]].value * scale;
            const next = sum + smallest;
            const ratio = @max(small * small * largest / (next * next), next * next / (small * small * smallest));
            if (ratio > worst) break;
            worst = ratio;
            sum = next;
        }
        const thickness = sum / small;
        if (!std.math.isFinite(thickness)) return error.UnsupportedSyntax;
        var offset: f64 = 0;
        for (ids[from..to], from..) |id, i| {
            const b = &boxes[id];
            const length = if (i + 1 == to) small - offset else b.value * scale / thickness;
            const bx = if (w >= h) x else x + offset;
            const by = if (w >= h) y + offset else y;
            const bw = if (w >= h) thickness else length;
            const bh = if (w >= h) length else thickness;
            const gx = if (round(bx + bw - g) > round(bx + g)) g else 0;
            const gy = if (round(by + bh - g) > round(by + g)) g else 0;
            b.x = std.math.clamp(round(bx + gx), x0, xmax);
            b.y = std.math.clamp(round(by + gy), y0, ymax);
            b.w = std.math.clamp(round(bx + bw - gx), b.x, xmax) - b.x;
            b.h = std.math.clamp(round(by + bh - gy), b.y, ymax) - b.y;
            offset += length;
            rest -= b.value;
            try placed.append(a, id);
        }
        if (w >= h) {
            x += thickness;
            w -= thickness;
        } else {
            y += thickness;
            h -= thickness;
        }
        from = to;
    }
}
fn layout(a: A, boxes: []Box, c: Config) ![]usize {
    const crowd = std.math.clamp(@log10(c.width * c.height / num(@max(1, c.leaves)) / 800), 0, 1);
    const side = round(3 + 3 * crowd);
    const gap = c.gap orelse round(2 + 2 * crowd);
    var placed: std.ArrayList(usize) = .empty;
    boxes[0].w = c.width;
    boxes[0].h = c.height;
    try place(a, boxes, &placed, 0, 0, gap);
    var i: usize = 0;
    while (i < placed.items.len) : (i += 1) {
        const id = placed.items[i];
        const b = &boxes[id];
        if (b.leaf) continue;
        const top: f64 = if (b.h - 28 - side >= 12) 28 else 18;
        if (b.w > 24 and b.h - top - side >= 8) b.header = top;
        try place(a, boxes, &placed, id, if (b.header > 0) side else 0, gap);
    }
    return placed.items;
}
fn formatValue(a: A, value: f64, c: Config) !S {
    if (!c.show) return "";
    const spec = c.format;
    const last = if (spec.len == 0) 0 else spec[spec.len - 1];
    const percent = last == '%';
    const v = if (percent) value * 100 else value;
    if (v > 1e20) return error.UnsupportedSyntax;
    var places: usize = 6;
    if (std.mem.findScalar(u8, spec, '.')) |dot| {
        var end = dot + 1;
        while (end < spec.len and std.ascii.isDigit(spec[end])) end += 1;
        places = @min(20, std.fmt.parseInt(usize, spec[dot + 1 .. end], 10) catch return error.UnsupportedSyntax);
    }
    const fixed = percent or last == 'f' or last == 'd';
    if (last == 'd') places = 0;
    if (!fixed) {
        if (last == 'e') return error.UnsupportedSyntax;
        places = @intFromFloat(std.math.clamp(11 - @floor(@log10(v)), 0, 20));
    }
    var buf: [128]u8 = undefined;
    var body: S = try std.fmt.bufPrint(&buf, "{d:.[1]}", .{ v, places });
    if ((!fixed or std.mem.findScalar(u8, spec, '~') != null) and std.mem.findScalar(u8, body, '.') != null) body = std.mem.trimEnd(u8, std.mem.trimEnd(u8, body, "0"), ".");
    var result = std.Io.Writer.Allocating.init(a);
    const out = &result.writer;
    if (starts(spec, "+")) try out.writeByte('+');
    if (std.mem.findScalar(u8, spec, '$') != null) try out.writeByte('$');
    const group = std.mem.findScalar(u8, spec, ',') != null;
    const end = std.mem.findScalar(u8, body, '.') orelse body.len;
    for (body, 0..) |ch, i| {
        if (group and i != 0 and i < end and (end - i) % 3 == 0) try out.writeByte(',');
        try out.writeByte(ch);
    }
    if (percent) try out.writeByte('%');
    return result.written();
}
const Label = struct { text: S = "", size: f64 = 0 };
fn fit(a: A, s: S, room: f64, max: f64, min: f64, flags: u8) !Label {
    if (s.len == 0 or room <= 0 or max < min) return .{};
    var size = max;
    while (size >= min) : (size -= 1) if (metrics.width(s, size, flags) <= room) return .{ .text = s, .size = size };
    var low: usize = 0;
    var high = s.len - 1;
    while (low < high) {
        const mid = (low + high + 1) / 2;
        var cut = mid;
        while (cut > 0 and s[cut] & 0xc0 == 0x80) cut -= 1;
        if (metrics.width(trim(s[0..cut]), min, flags) + metrics.width("…", min, flags) <= room) low = mid else high = mid - 1;
    }
    while (low > 0 and s[low] & 0xc0 == 0x80) low -= 1;
    if (low == 0) return .{};
    return .{ .text = try std.mem.concat(a, u8, &.{ trim(s[0..low]), "…" }), .size = min };
}
fn tooltip(out: *W, boxes: []Box, b: Box, label: Label, budget: *usize) !void {
    var path: [256]S = undefined;
    var n: usize = 0;
    var p = b.parent;
    while (p != 0 and boxes[p].header == 0) {
        if (n == path.len) return error.UnsupportedSyntax;
        const name = trim(boxes[p].name);
        if (name.len > budget.*) return error.UnsupportedSyntax;
        budget.* -= name.len;
        path[n] = name;
        n += 1;
        p = boxes[p].parent;
    }
    const name = trim(b.name);
    if (n == 0 and eq(name, label.text)) return;
    try out.writeAll("<title>");
    var sep = false;
    while (n > 0) {
        n -= 1;
        if (path[n].len == 0) continue;
        if (sep) try out.writeAll(" › ");
        try svg.escape(out, path[n]);
        sep = true;
    }
    if (sep and name.len > 0) try out.writeAll(" › ");
    try svg.escape(out, name);
    try out.writeAll("</title>");
}
fn draw(a: A, out: *W, boxes: []Box, b: Box, c: Config, left: f64, top: f64, budget: *usize) !bool {
    const palette = [_]S{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    var buf: [64]u8 = undefined;
    const k = b.series % 8;
    const color = try std.fmt.bufPrint(&buf, "var(--pele-series-{d},{s})", .{ k + 1, palette[k] });
    const st = c.styles.get(b.cls) orelse Style{};
    const value = try formatValue(a, b.value, c);
    const name = trim(b.name);
    const x = left + b.x;
    const y = top + b.y;
    const room = b.w - @as(f64, if (b.leaf) 8 else 16);
    const short = b.header < 28;
    const size: f64 = if (short) 12 else 14;
    const vw = metrics.width(value, 12, 0);
    const show = !short and vw > 0 and room - vw - 12 >= 3 * size;
    const label: Label = if (b.leaf) try fit(a, name, room, @min(16, @floor((b.h - 4) / 1.25)), 9, 0) else if (b.header > 0) try fit(a, name, if (show) room - vw - 12 else room, size, size, 1) else .{};
    try out.print("<g class=\"pele-node pele-{s}", .{if (b.leaf) "leaf" else "section"});
    if (b.cls.len != 0) {
        try out.writeByte(' ');
        try svg.escape(out, b.cls);
    }
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, b.name);
    try out.writeAll("\">");
    try tooltip(out, boxes, b, label, budget);
    try svg.coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, b.w, b.h });
    if (!b.leaf and b.header == 0) {
        try out.writeAll(" fill=\"none\"/></g>");
        return false;
    }
    try out.print(" fill=\"{s}\"", .{color});
    if (!b.leaf) {
        if (st.fill.len == 0) try out.writeAll(" fill-opacity=\"0.12\"");
        try out.print(" stroke=\"{s}\"", .{color});
    }
    const cap = @min(b.w, b.h) / 4;
    try out.writeAll(" style=\"rx:");
    if (cap < 4) try svg.coords(out, "min(var(--_r),#px)", .{cap}) else try out.writeAll("var(--_r)");
    if (st.shape.len != 0) try out.print(";{s}", .{st.shape});
    try out.writeAll("\"/>");
    if (!b.leaf) {
        const baseline = y + b.header / 2 + 1;
        if (label.size != 0) {
            try svg.coords(out, "<text x=\"#\" y=\"#\" font-weight=\"var(--_hw)\"", .{ x + 8, baseline + size * 0.35 });
            if (short) try out.writeAll(" font-size=\"12\"");
            try st.text(out, false, label.text);
        }
        if (show) {
            try svg.coords(out, "<text class=\"pele-value\" x=\"#\" y=\"#\" font-size=\"12\" text-anchor=\"end\"", .{ x + b.w - 8, baseline + 12 * 0.35 });
            try st.text(out, true, value);
        }
    } else if (label.size > 0) {
        const cx = x + b.w / 2;
        const cy = y + b.h / 2;
        const vs = @max(9, round(label.size * 0.8));
        const lines = (label.size + vs) * 1.25;
        const both = value.len != 0 and lines <= b.h - 4 and metrics.width(value, vs, 0) <= room;
        const first = if (both) cy - lines / 2 + label.size * 1.25 / 2 else cy;
        try svg.coords(out, "<text x=\"#\" y=\"#\" font-size=\"#\"", .{ cx, first + label.size * 0.35, label.size });
        try st.text(out, false, label.text);
        if (both) {
            const second = cy + lines / 2 - vs * 1.25 / 2;
            try svg.coords(out, "<text class=\"pele-value\" x=\"#\" y=\"#\" font-size=\"#\"", .{ cx, second + vs * 0.35, vs });
            try st.text(out, false, value);
        }
    }
    try out.writeAll("</g>");
    return !b.leaf and label.size > 0;
}
pub fn render(a: A, source: S, out: *W) !@import("root.zig").Metadata {
    var c = Config{};
    const boxes = try parse(a, source, &c);
    const ids = try layout(a, boxes, c);
    c.title = try ht.decode(a, c.title);
    const title = metrics.width(c.title, 16, 1);
    const th: f64 = if (c.title.len > 0) 32 else 0;
    const left = c.pad + @max(0, (title - c.width) / 2);
    const width = @ceil(@max(title, c.width) + 2 * c.pad);
    const height = @ceil(c.height + th + 2 * c.pad);
    var content = std.Io.Writer.Allocating.init(a);
    const body = &content.writer;
    var heading = false;
    var budget: usize = 1000000;
    for ([_]bool{ false, true }) |leaf| {
        var open = false;
        for (ids) |id| {
            const b = boxes[id];
            if (b.leaf != leaf) continue;
            if (!open) {
                try body.writeAll(if (leaf) "<g class=\"pele-leaves\" text-anchor=\"middle\" fill=\"var(--_bg)\">" else "<g class=\"pele-sections\" font-size=\"14\">");
                open = true;
            }
            if (try draw(a, body, boxes, b, c, left, c.pad + th, &budget)) heading = true;
        }
        if (open) try body.writeAll("</g>");
    }
    try c.acc.begin(out, "treemap", width, height, .{ .radius = ids.len > 0, .heading = heading, .title = th > 0 });
    if (th > 0) {
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"#\">", .{ width / 2, c.pad + 17.6 });
        try svg.escape(out, c.title);
        try out.writeAll("</tspan></text>");
    }
    try out.writeAll(content.written());
    try out.writeAll("</svg>");
    return .{ .type = "treemap", .mermaidType = "treemap", .width = width, .height = height };
}
test "treemap filters zero area and sums descendants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    const m = try render(arena.allocator(), "treemap\n\"A&B\"\n  \"skip\":0\n  \"a\":900\n  \"b\":300", &out);
    try std.testing.expectEqual(656, m.width);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "A&amp;B") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), ">1,200</text>") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "skip") == null);
}
