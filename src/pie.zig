const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const c = @import("chart_common.zig");
const Text = c.Text;
const W = std.Io.Writer;
const pi = std.math.pi;
const Slice = struct { id: Text, text: Text, value: f64, text_width: f64, pct_width: f64 = 0, start: f64 = 0, end: f64 = 0, pct: Text = "", outside: bool = false, x: f64 = 0, y: f64 = 0 };
fn linear(v: f64) f64 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}
fn ink(out: *W, color: Text) !void {
    const n = (color.len - 1) / 3;
    var luminance: f64 = 0;
    for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
        const channel = std.fmt.parseInt(u8, color[1 + i * n .. 1 + (i + 1) * n], 16) catch return error.UnsupportedSyntax;
        luminance += weight * linear(c.f(channel) / @as(f64, if (n == 1) 15 else 255));
    }
    const threshold = @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05;
    try out.writeAll(if (luminance > threshold) " fill=\"var(--pele-fg-on-light,#1f1f1f)\"" else " fill=\"var(--pele-fg-on-dark,#fff)\"");
}
fn ring(out: *W, r: f64, sweep: comptime_int) !void {
    try svg.coords(out, "M0,#A#,# 0 1 # 0,#A#,# 0 1 # 0,#Z", .{ -r, r, r, sweep, r, r, r, sweep, -r });
}
fn arc(out: *W, s: Slice, hole: f64) !void {
    if (s.end - s.start >= 2 * pi - 1e-9) {
        try ring(out, 120, 1);
        if (hole > 0) try ring(out, hole, 0);
        return;
    }
    const large: f64 = if (s.end - s.start > pi) 1 else 0;
    const x = @sin(s.start);
    const y = -@cos(s.start);
    const u = @sin(s.end);
    const v = -@cos(s.end);
    try out.writeAll(if (hole > 0) "M" else "M0,0L");
    try svg.coords(out, "#,#A120,120 0 # 1 #,#", .{ 120 * x, 120 * y, large, 120 * u, 120 * v });
    if (hole > 0) try svg.coords(out, "L#,#A#,# 0 # 0 #,#", .{ hole * u, hole * v, hole, hole, large, hole * x, hole * y });
    try out.writeByte('Z');
}
fn clear(prev: []const Slice, x: f64, y: f64, w: f64) bool {
    for (prev) |p| if (p.outside and @abs(y - p.y) < 16 and @abs(x - p.x) < (w + p.pct_width) / 2 + 2) return false;
    return true;
}
pub fn render(a: std.mem.Allocator, source: Text, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(a, source, "pie");
    const show = c.take(&in.pending, "showData");
    var list: std.ArrayList(Slice) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var sum: f64 = 0;
    var lw: f64 = 0;
    while (try in.next()) |line| {
        var t = line;
        const raw = try c.quoted(a, &t);
        if (!c.take(&t, ":")) return error.UnsupportedSyntax;
        const value = c.number(c.trim(t[0 .. std.mem.find(u8, t, "%%") orelse t.len])) catch |err| {
            if (t.len > 0 and std.ascii.isAlphabetic(t[0])) diag.syntax(t, null);
            return err;
        };
        if (value < 0 or list.items.len >= 10000) return error.UnsupportedSyntax;
        if ((try seen.getOrPut(a, raw)).found_existing) continue;
        const id = try c.decode(a, raw);
        const text = c.trim(if (show) try std.fmt.allocPrint(a, "{s} [{d}]", .{ id, value }) else id);
        const text_width = c.width(text, 14, 0);
        lw = @max(lw, 20 + text_width);
        sum += value;
        try list.append(a, .{ .id = id, .value = value, .text = text, .text_width = text_width });
    }
    if (!std.math.isFinite(sum)) return error.UnsupportedSyntax;
    const pos = in.num("textPosition", 0.75, 0, 2);
    const r: f64 = if (pos <= 1) 120 * pos else 90;
    const hole = in.num("donutHole", 0, 0, 1);
    const slices = list.items;
    const title_width = if (in.title.len == 0) 0 else c.width(in.title, 16, 1);
    var angle: f64 = 0;
    var diameter: f64 = 240;
    for (slices) |*s| {
        if (sum == 0) break;
        const share = s.value / sum;
        if (share * 100 < 1) continue;
        s.start = angle;
        angle += share * pi * 2;
        s.end = angle;
        s.pct = try std.fmt.allocPrint(a, "{d}%", .{@round(share * 100)});
        s.outside = share < 0.5 and 2 * r * @sin(share * pi) < c.width(s.pct, 14, 0) + 6;
    }
    for (slices, 0..) |*s, i| {
        if (s.pct.len == 0) continue;
        var at = (s.start + s.end) / 2;
        if (s.outside) {
            s.pct_width = c.width(s.pct, 14, 0);
            diameter = 296;
            for (0..360) |_| {
                if (clear(slices[0..i], 134 * @sin(at), -134 * @cos(at), s.pct_width)) break;
                at += 2.0 / 134.0;
            }
        }
        const radius = if (s.outside) 134 else r;
        s.x = radius * @sin(at);
        s.y = -radius * @cos(at);
    }
    const place = in.option("legendPosition", "right");
    const left = c.eq(place, "left");
    const right = c.eq(place, "right");
    const center = c.eq(place, "center");
    const top = c.eq(place, "top");
    const stacked = top or c.eq(place, "bottom");
    const lh = c.f(slices.len) * 26;
    const th: f64 = if (in.title.len > 0) 40 else 0;
    var w = diameter;
    var h = diameter;
    if (left or right) {
        if (lw > 0) w += 32 + lw;
        h = @max(h, lh);
    } else if (stacked) {
        w = @max(w, lw);
        if (lh > 0) h += 20 + lh;
    }
    w = @max(w, title_width);
    const cx = 8 + (if (left) lw + 32 + diameter / 2 else if (right) diameter / 2 else w / 2);
    const cy = 8 + th + (if (top) lh + 20 + diameter / 2 else if (stacked) diameter / 2 else h / 2);
    const meta = try in.begin(out, "pie", @ceil(w + 16), @ceil(h + th + 16), false);
    try in.drawTitle(out, meta.width / 2, 20);
    try svg.coords(out, "<g class=\"pele-slices\" transform=\"translate(#,#)\" stroke=\"var(--_bg)\" stroke-width=\"1\" stroke-linejoin=\"round\">", .{ cx, cy });
    for (slices, 0..) |s, i| {
        if (s.pct.len == 0) continue;
        try out.writeAll("<path class=\"pele-slice\" data-id=\"");
        try svg.escape(out, s.id);
        try out.writeAll("\" d=\"");
        try arc(out, s, if (hole <= 0.9) hole * 120 else 0);
        try out.writeAll("\" fill=\"");
        try c.series(out, i);
        try out.writeAll("\"/>");
    }
    if (angle == 0) try out.writeAll("<circle class=\"pele-slice\" r=\"120\" fill=\"none\" stroke=\"var(--_b)\"/>");
    try out.writeAll("</g>");
    for ([_]bool{ false, true }) |outside| {
        var open = false;
        for (slices, 0..) |s, i| {
            if (s.pct.len == 0 or s.outside != outside) continue;
            if (!open) {
                try svg.coords(out, "<g class=\"pele-slice-labels\" transform=\"translate(#,#)\" font-size=\"14\" text-anchor=\"middle\"", .{ cx, cy });
                try out.writeAll(if (outside) ">" else " fill=\"var(--_bg)\">");
                open = true;
            }
            try svg.coords(out, "<text x=\"#\" y=\"#\"", .{ s.x, s.y + 4.9 });
            if (!outside and in.colors[i % 8].len > 0) try ink(out, in.colors[i % 8]);
            try out.writeByte('>');
            try out.print("{s}</text>", .{s.pct});
        }
        if (open) try out.writeAll("</g>");
    }
    if (slices.len > 0) {
        const lx = if (right) cx + diameter / 2 + 32 else if (left) @as(f64, 8) else if (center) cx - lw / 2 else 8 + (w - lw) / 2;
        const ly = if (center) cy - lh / 2 else 8 + th + (if (left or right) (h - lh) / 2 else if (top) 0 else diameter + 20);
        try out.writeAll("<g class=\"pele-legend\" font-size=\"14\">");
        for (slices, 0..) |s, i| try c.legend(out, s.id, s.text, i, lx, ly + c.f(i) * 26 + 13, false, s.text_width);
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return meta;
}
test "duplicate slices use first value and a full ring" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    _ = try render(arena.allocator(), "pie showData\n'A&B':2\n'A&B':5", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "A&amp;B [2]") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "100%") != null);
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), "pie\n'x':-1", &out));
}
