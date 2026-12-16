const ht = @import("hierarchy_text.zig");
const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const S = []const u8;
const A = std.mem.Allocator;
const W = std.Io.Writer;
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: S, b: S) bool {
    return std.mem.startsWith(u8, a, b);
}
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \t\r");
}
fn num(i: usize) f64 {
    return @floatFromInt(i);
}
const Shape = enum { stadium, rect, rounded, circle, hex, cloud, bang, text, branch };
const Line = struct { start: usize, end: usize };
const Label = struct {
    text: S,
    styles: S,
    lines: []Line,
    width: f64,
    bold: bool,
    fn init(a: A, s: S, wrap: f64) !Label {
        const text = try a.alloc(u8, s.len);
        const styles = try a.alloc(u8, s.len);
        var style: u8 = 0;
        var bold = false;
        var len: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const t = s[i..];
            if (t[0] == '*') {
                const count: usize = if (starts(t, "**")) 2 else 1;
                const bit: u8 = if (count == 2) 1 else 2;
                if (style & bit == 0 and std.mem.find(u8, t[count..], t[0..count]) == null) {
                    text[len] = '*';
                    styles[len] = style;
                    len += 1;
                    i += 1;
                    continue;
                }
                style ^= bit;
                i += count;
                continue;
            }
            var n: usize = 1;
            if (starts(t, "<br/>")) n = 5 else if (starts(t, "<br>")) n = 4 else if (starts(t, "<br />")) n = 6;
            text[len] = if (n > 1) '\n' else t[0];
            styles[len] = style;
            if (style & 1 != 0) bold = true;
            len += 1;
            i += n;
        }
        var lines: std.ArrayList(Line) = .empty;
        var width: f64 = 0;
        var start: usize = 0;
        var w: f64 = 0;
        i = 0;
        while (i < len) {
            if (text[i] == '\n') {
                try lines.append(a, .{ .start = start, .end = i });
                width = @max(width, w);
                i += 1;
                start = i;
                w = 0;
                continue;
            }
            const spaces = i;
            while (i < len and text[i] == ' ') i += 1;
            const word = i;
            var ww: f64 = 0;
            while (i < len and text[i] != ' ' and text[i] != '\n') {
                const k = i;
                while (i < len and text[i] != ' ' and text[i] != '\n' and styles[i] == styles[k]) i += 1;
                ww += metrics.width(text[k..i], 16, styles[k]);
            }
            const gap = metrics.width(text[spaces..word], 16, 0);
            if (spaces > start and w + gap + ww > wrap) {
                try lines.append(a, .{ .start = start, .end = spaces });
                width = @max(width, w);
                start = word;
                w = ww;
            } else w += gap + ww;
        }
        if (start < len) try lines.append(a, .{ .start = start, .end = len });
        return .{ .text = text[0..len], .styles = styles[0..len], .lines = lines.items, .width = @max(width, w), .bold = bold };
    }
    fn draw(l: Label, out: *W) !void {
        if (l.lines.len == 0) return;
        if (l.lines.len == 1 and std.mem.allEqual(u8, l.styles, 0)) {
            try out.writeAll("<text class=\"pele-label\" x=\"0\" y=\"5.6\" text-anchor=\"middle\">");
            try svg.escape(out, l.text);
        } else {
            var common: u8 = 3;
            for (l.styles) |flag| common &= flag;
            try out.writeAll("<text class=\"pele-label\"");
            if (common & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
            if (common & 2 != 0) try out.writeAll(" font-style=\"italic\"");
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            for (l.lines, 0..) |line, k| {
                var i = line.start;
                while (i < line.end) {
                    const start = i;
                    const style = l.styles[i];
                    while (i < line.end and l.styles[i] == style) i += 1;
                    try out.writeAll("<tspan");
                    if (start == line.start) try svg.coords(out, " x=\"0\" y=\"#\"", .{5.6 + (num(k) - num(l.lines.len - 1) / 2) * 21});
                    if (style & ~common & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
                    if (style & ~common & 2 != 0) try out.writeAll(" font-style=\"italic\"");
                    try out.writeByte('>');
                    try svg.escape(out, l.text[start..i]);
                    try out.writeAll("</tspan>");
                }
            }
        }
        try out.writeAll("</text>");
    }
};
const Node = struct {
    id: S,
    label: Label,
    level: usize,
    shape: Shape,
    cls: S = "",
    parent: usize = 0,
    children: std.ArrayList(usize) = .empty,
    w: f64 = 0,
    h: f64 = 0,
    extent: f64 = 0,
    rel: f64 = 0,
    own: f64 = 0,
    kids: f64 = 0,
    band: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    side: f64 = 1,
    fn size(n: *Node) void {
        const tw = n.label.width;
        const th = @max(24, num(n.label.lines.len) * 21);
        n.h = th + 24;
        n.w = tw + 36;
        switch (n.shape) {
            .text => {
                n.w = tw + 12;
                n.h = th;
            },
            .branch => {
                n.w = tw + 24;
                n.h = th + 6;
            },
            .rect, .rounded => n.w = @max(48, n.w),
            .stadium => n.w += n.h / 2 - 8,
            .hex => n.w += n.h / 2,
            .circle => {
                n.w = @max(44, @sqrt(tw * tw + th * th) + 16);
                n.h = n.w;
            },
            .cloud, .bang => {
                n.w += if (n.shape == .cloud) @as(f64, 32) else 28;
                n.h += 24;
            },
        }
        n.extent = n.h;
    }
    fn inset(n: Node) f64 {
        return switch (n.shape) {
            .cloud => 2,
            .bang => 3,
            else => 0,
        };
    }
    fn draw(n: Node, out: *W, color: S) !void {
        try out.print("<g class=\"pele-node pele-shape-{s}", .{@tagName(n.shape)});
        if (color.len == 0) try out.writeAll(" pele-root");
        var classes = std.mem.tokenizeAny(u8, n.cls, " \t");
        while (classes.next()) |cls| {
            try out.writeByte(' ');
            try svg.escape(out, cls);
        }
        try out.writeAll("\" data-id=\"");
        try svg.escape(out, n.id);
        try svg.coords(out, "\" transform=\"translate(#,#)\">", .{ n.x, n.y + n.h / 2 });
        const x = n.w / 2;
        const y = n.h / 2;
        switch (n.shape) {
            .text => {},
            .circle => try svg.coords(out, "<circle r=\"#\"", .{x}),
            .hex => {
                const m = y / 2;
                try svg.coords(out, "<polygon points=\"#,# #,# #,0 #,# #,# #,0\"", .{ -x + m, -y, x - m, -y, x, x - m, y, -x + m, y, -x });
            },
            .bang => {
                try out.writeAll("<polygon points=\"");
                for (0..28) |i| {
                    if (i != 0) try out.writeByte(' ');
                    const angle = std.math.pi * num(i) / 14 - std.math.pi / 2.0;
                    const k: f64 = if (i % 2 == 0) 1 else 0.82;
                    try svg.coords(out, "#,#", .{ @cos(angle) * x * k, @sin(angle) * y * k });
                }
                try out.writeByte('"');
            },
            .cloud => {
                const r = y * 0.55;
                try svg.coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#Z\"", .{ -x + r, y, r, r, -x + r * 0.6, -y * 0.1, x * 0.42, y * 0.7, -x * 0.1, -y * 0.72, x * 0.4, y * 0.62, x * 0.62, -y * 0.42, r * 1.05, r * 1.05, x - r, y });
            },
            else => {
                try svg.coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -x, -y, n.w, n.h });
                if (n.shape != .rect) try svg.coords(out, " rx=\"#\"", .{if (n.shape == .rounded) @as(f64, 12) else y});
            },
        }
        if (n.shape != .text) {
            if (color.len == 0) try out.writeAll(" fill=\"var(--_s)\" stroke=\"var(--_b)\"") else try out.print(" fill=\"{s}\" fill-opacity=\"0.22\" stroke=\"{s}\"", .{ color, color });
            if (n.shape == .rect) try out.writeAll(" style=\"rx:var(--_r)\"");
            try out.writeAll("/>");
        }
        try n.label.draw(out);
        try out.writeAll("</g>");
    }
};
const Stack = struct { height: f64, mid: f64 };
fn stack(nodes: []Node, ids: []const usize, gap: f64) Stack {
    var y: f64 = 0;
    for (ids, 0..) |id, i| {
        const n = &nodes[id];
        if (i != 0) y += if (n.children.items.len > 0 or nodes[ids[i - 1]].children.items.len > 0) @max(gap, 18) else gap;
        n.rel = y;
        y += n.extent;
    }
    const a = nodes[ids[0]];
    const b = nodes[ids[ids.len - 1]];
    return .{ .height = y, .mid = (a.own + a.h / 2 + b.rel + b.own + b.h / 2) / 2 };
}
fn layout(nodes: []Node) void {
    var i = nodes.len;
    while (i > 0) {
        i -= 1;
        const n = &nodes[i];
        const ids = n.children.items;
        if (n.shape == .text and ids.len != 0) n.shape = .branch;
        n.size();
        if (i == 0 or ids.len == 0) continue;
        const st = stack(nodes, ids, 8);
        const top = st.mid - n.h / 2;
        n.kids = @max(0, -top);
        n.own = @max(top, 0);
        n.extent = @max(st.height, top + n.h) + n.kids;
    }
    const ids = nodes[0].children.items;
    var total: f64 = 0;
    for (ids) |id| total += nodes[id].extent;
    var right: f64 = 0;
    var best = std.math.inf(f64);
    var split = ids.len;
    for (ids, 1..) |id, k| {
        if (k == ids.len) break;
        right += nodes[id].extent;
        const diff = @abs(2 * right - total + (2 * num(k) - num(ids.len)) * 28);
        if (diff < best) {
            best = diff;
            split = k;
        }
    }
    for ([_][]const usize{ ids[0..split], ids[split..] }, 0..) |part, j| {
        if (part.len == 0) continue;
        const st = stack(nodes, part, 28);
        for (part) |id| {
            nodes[id].band = nodes[id].rel - st.mid;
            nodes[id].side = if (j == 0) 1 else -1;
        }
    }
    nodes[0].y = -nodes[0].h / 2;
    for (nodes[1..]) |*n| {
        const p = nodes[n.parent];
        if (n.parent != 0) {
            n.side = p.side;
            n.band = p.band + p.kids + n.rel;
        }
        n.y = n.band + n.own;
        n.x = p.x + n.side * (p.w / 2 + @as(f64, if (n.parent == 0) 52 else 36) + n.w / 2);
    }
}
fn parse(a: A, source: S, title: *S) ![]Node {
    var list: std.ArrayList(Node) = .empty;
    var header = false;
    var yaml = false;
    var wrap: f64 = 200;
    var left = source;
    while (left.len != 0) {
        var end = std.mem.findScalar(u8, left, '\n') orelse left.len;
        var s = trim(left[0..end]);
        const level = @intFromPtr(s.ptr) - @intFromPtr(left.ptr);
        if (header and std.mem.find(u8, s, "\"`") != null and std.mem.find(u8, s, "`\"") == null) {
            const close = std.mem.findPos(u8, left, end, "`\"") orelse return error.UnsupportedSyntax;
            end = std.mem.findScalarPos(u8, left, close, '\n') orelse left.len;
            s = trim(left[0..end]);
        }
        left = left[@min(end + 1, left.len)..];
        if (s.len == 0 or starts(s, "%%")) continue;
        if (!header) {
            if (eq(s, "---")) {
                yaml = !yaml;
                continue;
            }
            if (yaml) {
                if (starts(s, "maxNodeWidth:")) {
                    const v = std.fmt.parseFloat(f64, trim(s[13..])) catch return error.UnsupportedSyntax;
                    if (v > 0) wrap = @min(2000, v);
                } else if (starts(s, "title:")) title.* = try ht.decode(a, std.mem.trim(u8, trim(s[6..]), "'\""));
                continue;
            }
            if (!std.ascii.eqlIgnoreCase(s, "mindmap")) return error.UnsupportedSyntax;
            header = true;
            continue;
        }
        const i = list.items.len;
        if (starts(s, "::icon(") and std.mem.endsWith(u8, s, ")")) continue;
        if (starts(s, ":::")) {
            if (i != 0) list.items[i - 1].cls = trim(s[3..]);
            continue;
        }
        if (i >= 10000) return error.UnsupportedSyntax;
        var shape: Shape = if (i == 0) .stadium else .text;
        var id = s;
        var text = s;
        if (std.mem.findAny(u8, s, "[(){")) |pos| {
            id = trim(s[0..pos]);
            const t = s[pos..];
            const Pair = struct { S, S, Shape };
            const pairs = [_]Pair{ .{ "((", "))", .circle }, .{ "))", "((", .bang }, .{ "{{", "}}", .hex }, .{ "[", "]", .rect }, .{ "(", ")", .rounded }, .{ ")", "(", .cloud } };
            for (pairs) |pair| {
                if (starts(t, pair[0]) and std.mem.endsWith(u8, t, pair[1]) and t.len >= pair[0].len + pair[1].len) {
                    shape = pair[2];
                    text = trim(t[pair[0].len .. t.len - pair[1].len]);
                    break;
                }
            } else return error.UnsupportedSyntax;
            if (text.len >= 4 and starts(text, "\"`") and std.mem.endsWith(u8, text, "`\"")) text = text[2 .. text.len - 2] else if (text.len >= 2 and text[0] == '"' and text[text.len - 1] == '"') text = text[1 .. text.len - 1];
            if (id.len == 0) id = text;
        }
        var p: usize = 0;
        if (i != 0) {
            p = i - 1;
            while (list.items[p].level >= level) {
                if (p == 0) return error.UnsupportedSyntax;
                p = list.items[p].parent;
            }
            try list.items[p].children.append(a, i);
        }
        try list.append(a, .{ .id = try ht.decode(a, id), .label = try Label.init(a, try ht.decode(a, text), wrap), .shape = shape, .level = level, .parent = p });
    }
    if (!header or list.items.len == 0) return error.UnsupportedSyntax;
    return list.items;
}
pub fn render(a: A, source: S, out: *W) !@import("root.zig").Metadata {
    var title: S = "";
    const nodes = try parse(a, source, &title);
    layout(nodes);
    var minx: f64 = 0;
    var miny: f64 = 0;
    var maxx: f64 = 0;
    var maxy: f64 = 0;
    var style = svg.Style{};
    for (nodes) |n| {
        minx = @min(minx, n.x - n.w / 2);
        maxx = @max(maxx, n.x + n.w / 2);
        miny = @min(miny, n.y);
        maxy = @max(maxy, n.y + n.h);
        if (n.shape == .rect) style.radius = true;
        if (n.label.bold) style.bold = true;
    }
    style.title = title.len != 0;
    const th: f64 = if (style.title) 40 else 0;
    const span = @max(maxx - minx, metrics.width(title, 16, 1));
    const width = @ceil(span + 16);
    const height = @ceil(maxy - miny + 16 + th);
    try svg.begin(out, "mindmap", width, height, style);
    if (style.title) {
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{width / 2});
        try svg.escape(out, title);
        try out.writeAll("</tspan></text>");
    }
    try svg.coords(out, "<g transform=\"translate(#,#)\">", .{ 8 - minx + (span - maxx + minx) / 2, 8 + th - miny });
    const palette = [_]S{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    const ids = nodes[0].children.items;
    for (ids, 0..) |start, j| {
        const section = j % 11;
        const index = section % 8;
        var buf: [64]u8 = undefined;
        const color = try std.fmt.bufPrint(&buf, "var(--pele-series-{d},{s})", .{ index + 1, palette[index] });
        const end = if (j + 1 < ids.len) ids[j + 1] else nodes.len;
        try out.print("<g class=\"pele-branch pele-section-{d}\"><g class=\"pele-edges\" fill=\"none\" stroke=\"{s}\" stroke-width=\"1.5\">", .{ section, color });
        for (nodes[start..end]) |n| {
            const p = nodes[n.parent];
            const x1 = p.x + n.side * (p.w / 2 - p.inset());
            const y1 = p.y + p.h / 2;
            const x2 = n.x - n.side * n.w / 2 + n.side * n.inset();
            const y2 = n.y + n.h / 2;
            const mid = (x1 + x2) / 2;
            try svg.coords(out, "<path class=\"pele-edge\" d=\"M#,#C#,# #,# #,#\"/>", .{ x1, y1, mid, y1, mid, y2, x2, y2 });
        }
        try out.writeAll("</g>");
        for (nodes[start..end]) |n| try n.draw(out, color);
        try out.writeAll("</g>");
    }
    try nodes[0].draw(out, "");
    try out.writeAll("</g></svg>");
    return .{ .type = "mindmap", .mermaidType = "mindmap", .width = width, .height = height };
}
test "mindmap rejects multiple roots and escapes labels on both sides" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [4096]u8 = undefined;
    var w = W.fixed(&buf);
    try std.testing.expectError(error.UnsupportedSyntax, render(a, "mindmap\na\nb", &w));
    const m = try render(a, "mindmap\na\n  b\n  c&d", &w);
    try std.testing.expectEqual(64, m.height);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "c&amp;d") != null);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "pele-section-1") != null);
}

test "mindmap centers a frontmatter title over a fully emphasized label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    const m = try render(arena.allocator(), "---\ntitle: A &amp; B\n---\nmindmap\n  **ABC**", &out);
    try std.testing.expectEqual(104, m.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "A &amp; B</tspan>") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "class=\"pele-label\" font-weight=\"var(--_w)\"") != null);
}
