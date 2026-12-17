const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const Str = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn trim(s: Str) Str {
    return std.mem.trim(u8, s, " \t\r");
}
fn f(n: usize) f64 {
    return @floatFromInt(n);
}
const Config = struct {
    w: f64 = 600,
    h: f64 = 400,
    bar: f64 = 10,
    pad: f64 = 12,
    show: bool = true,
    outline: bool = false,
    alignment: Str = "justify",
    link: Str = "gradient",
    prefix: Str = "",
    suffix: Str = "",
    title: Str = "",
    colors: std.StringHashMapUnmanaged(Str) = .empty,
    fn option(c: *Config, a: Alloc, key: Str, v: Str, color: bool) !void {
        if (color) {
            try c.colors.put(a, key, try paint(v));
            return;
        }
        if (eq(key, "showValues")) c.show = !eq(v, "false") else if (eq(key, "labelStyle")) c.outline = eq(v, "outlined") else if (eq(key, "nodeAlignment")) c.alignment = v else if (eq(key, "linkColor")) c.link = if (eq(v, "source") or eq(v, "target") or eq(v, "gradient")) v else try paint(v) else if (eq(key, "prefix")) c.prefix = v else if (eq(key, "suffix")) c.suffix = v else if (eq(key, "title")) c.title = v else if (eq(key, "width") or eq(key, "height") or eq(key, "nodeWidth") or eq(key, "nodePadding")) {
            const x = std.fmt.parseFloat(f64, v) catch return error.UnsupportedSyntax;
            if (!std.math.isFinite(x)) return error.UnsupportedSyntax;
            if (eq(key, "width") and x >= 1) c.w = @min(10000, x);
            if (eq(key, "height") and x >= 1) c.h = @min(10000, x);
            if (eq(key, "nodeWidth") and x >= 1) c.bar = @min(200, x);
            if (eq(key, "nodePadding") and x >= 0) c.pad = @min(200, x);
        }
    }
};
fn paint(v: Str) !Str {
    if (v.len > 64 or v.len == 0) return error.UnsupportedSyntax;
    for (v) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '#') return error.UnsupportedSyntax;
    return v;
}
const Column = std.ArrayList(*Node);
const Node = struct {
    id: Str,
    index: usize,
    edges: [2]std.ArrayList(*Link) = .{ .empty, .empty },
    pending: usize = 0,
    depth: usize = 0,
    reach: usize = 0,
    layer: usize = 0,
    flow: f64 = 0,
    value: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    h: f64 = 0,
    margin: f64 = 0,
    label: Label = undefined,
    fn center(n: *Node) f64 {
        return n.y + n.h / 2;
    }
    fn less(_: void, a: *Node, b: *Node) bool {
        return if (a.center() == b.center()) a.index < b.index else a.center() < b.center();
    }
    fn stack(n: *Node, d: usize) void {
        const edges = n.edges[d].items;
        std.mem.sortUnstable(*Link, edges, 1 - d, Link.less);
        var y: f64 = 0;
        for (edges) |e| {
            e.off[d] = y + e.t / 2;
            y += e.t;
        }
    }
};
const Link = struct {
    ends: [2]*Node,
    index: usize,
    value: f64,
    t: f64 = 0,
    off: [2]f64 = .{ 0, 0 },
    fn less(d: usize, a: *Link, b: *Link) bool {
        const x = a.ends[d].center();
        const y = b.ends[d].center();
        return if (x == y) a.index < b.index else x < y;
    }
};
const Graph = struct {
    a: Alloc,
    c: Config = .{},
    nodes: Column = .empty,
    links: std.ArrayList(*Link) = .empty,
    ids: std.StringHashMapUnmanaged(*Node) = .empty,
    fn node(g: *Graph, id: Str) !*Node {
        if (id.len > 1024) return error.UnsupportedSyntax;
        if (g.ids.get(id)) |n| return n;
        const n = try g.a.create(Node);
        n.* = .{ .id = id, .index = g.nodes.items.len };
        try g.ids.put(g.a, id, n);
        try g.nodes.append(g.a, n);
        return n;
    }
    fn parse(g: *Graph, source: Str) !void {
        if (source.len > 1024 * 1024) return error.UnsupportedSyntax;
        var rest = source;
        var header = false;
        var front = false;
        var colors: ?usize = null;
        while (rest.len > 0) {
            const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
            const line = trim(rest[0..end]);
            if (!header or line.len == 0 or std.mem.startsWith(u8, line, "%%")) {
                const indent = rest.len - std.mem.trimStart(u8, rest, " \t").len;
                rest = rest[@min(end + 1, rest.len)..];
                if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
                if (eq(line, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    const colon = std.mem.findScalar(u8, line, ':') orelse return error.UnsupportedSyntax;
                    const key = std.mem.trim(u8, trim(line[0..colon]), "\"'");
                    const v = std.mem.trim(u8, trim(line[colon + 1 ..]), "\"'");
                    if (colors != null and indent <= colors.?) colors = null;
                    if (eq(key, "nodeColors")) {
                        colors = indent;
                        continue;
                    }
                    try g.c.option(g.a, key, v, colors != null);
                    continue;
                }
                if (!eq(line, "sankey") and !eq(line, "sankey-beta")) return error.UnsupportedSyntax;
                header = true;
                continue;
            }
            if (g.links.items.len >= 8192) return error.UnsupportedSyntax;
            rest = std.mem.trimStart(u8, rest, " \t");
            const from = try g.node(try field(g.a, &rest, ','));
            const to = try g.node(try field(g.a, &rest, ','));
            const raw = try field(g.a, &rest, '\n');
            const value = try numeric(raw);
            const link = try g.a.create(Link);
            link.* = .{ .ends = .{ from, to }, .value = @max(0, value), .index = g.links.items.len };
            try from.edges[0].append(g.a, link);
            try to.edges[1].append(g.a, link);
            try g.links.append(g.a, link);
        }
        if (g.links.items.len == 0 or g.c.prefix.len + g.c.suffix.len > 256) return error.UnsupportedSyntax;
        g.c.bar = @min(g.c.w, g.c.bar);
    }
};
fn field(a: Alloc, rest: *Str, delimiter: u8) !Str {
    const s = rest.*;
    if (s.len == 0) return error.UnsupportedSyntax;
    const quoted = s[0] == '"';
    var i: usize = @intFromBool(quoted);
    while (i < s.len) : (i += 1) {
        if (s[i] == '"') {
            if (!quoted) return error.UnsupportedSyntax;
            if (i + 1 < s.len and s[i + 1] == '"') {
                i += 1;
                continue;
            }
            break;
        }
        if (!quoted and (s[i] == ',' or s[i] == '\n')) break;
    }
    if (quoted and i == s.len) return error.UnsupportedSyntax;
    const text = trim(s[@intFromBool(quoted)..i]);
    i += @intFromBool(quoted);
    if (i < s.len and s[i] == '\r' and delimiter == '\n') i += 1;
    if (i == s.len and delimiter == ',') {
        diag.syntax(null, "Expecting 'COMMA', 'NEWLINE', 'EOF', got 'EOF'");
        return error.UnsupportedSyntax;
    }
    if (if (i == s.len) delimiter != '\n' else s[i] != delimiter) return error.UnsupportedSyntax;
    rest.* = s[@min(i + 1, s.len)..];
    return if (quoted) try std.mem.replaceOwned(u8, a, text, "\"\"", "\"") else text;
}
fn numeric(raw: Str) !f64 {
    var i: usize = 0;
    if (i < raw.len and (raw[i] == '+' or raw[i] == '-')) i += 1;
    while (i < raw.len and std.ascii.isDigit(raw[i])) i += 1;
    if (i < raw.len and raw[i] == '.') {
        i += 1;
        while (i < raw.len and std.ascii.isDigit(raw[i])) i += 1;
    }
    if (i < raw.len and (raw[i] == 'e' or raw[i] == 'E')) {
        var j = i + 1;
        if (j < raw.len and (raw[j] == '+' or raw[j] == '-')) j += 1;
        if (j < raw.len and std.ascii.isDigit(raw[j])) {
            while (j < raw.len and std.ascii.isDigit(raw[j])) j += 1;
            i = j;
        }
    }
    const v = std.fmt.parseFloat(f64, raw[0..i]) catch return error.UnsupportedSyntax;
    if (!std.math.isFinite(v) or @abs(v) > 1e20 or (v > 0 and v < 1e-300)) return error.UnsupportedSyntax;
    return v;
}
fn layout(g: *Graph) !f64 {
    const c = g.c;
    const nodes = g.nodes.items;
    var order: Column = .empty;
    var depth: usize = 0;
    for (nodes) |n| {
        n.pending = n.edges[1].items.len;
        if (n.pending == 0) try order.append(g.a, n);
    }
    var q: usize = 0;
    while (q < order.items.len) : (q += 1) {
        const n = order.items[q];
        for (n.edges[0].items) |e| {
            const t = e.ends[1];
            t.depth = @max(t.depth, n.depth + 1);
            depth = @max(depth, t.depth);
            t.pending -= 1;
            if (t.pending == 0) try order.append(g.a, t);
        }
    }
    if (q != nodes.len) return error.UnsupportedSyntax;
    while (q > 0) {
        q -= 1;
        const n = order.items[q];
        for (n.edges[0].items) |e| n.reach = @max(n.reach, e.ends[1].reach + 1);
    }
    var largest: f64 = 0;
    for (g.links.items) |e| largest = @max(largest, e.value);
    const unit = if (largest > 0) 1 / largest else 0;
    const cols = try g.a.alloc(Column, depth + 1);
    @memset(cols, .empty);
    const step = (c.w - c.bar) / f(depth);
    var tallest: usize = 1;
    for (nodes) |n| {
        n.layer = n.depth;
        if (eq(c.alignment, "right")) n.layer = depth - n.reach else if (eq(c.alignment, "center")) {
            if (n.edges[1].items.len == 0) {
                n.layer = depth;
                for (n.edges[0].items) |e| n.layer = @min(n.layer, e.ends[1].depth - 1);
            }
        } else if (!eq(c.alignment, "left") and n.edges[0].items.len == 0) n.layer = depth;
        for (n.edges) |edges| {
            var flow: f64 = 0;
            var value: f64 = 0;
            for (edges.items) |e| {
                flow += e.value * unit;
                value += e.value;
            }
            n.flow = @max(n.flow, flow);
            n.value = @max(n.value, value);
        }
        n.x = f(n.layer) * step;
        try cols[n.layer].append(g.a, n);
        tallest = @max(tallest, cols[n.layer].items.len);
    }
    const small = @max(10, @min(14, @round(c.h / f(tallest) / 1.8)));
    const gap = @min(c.pad + @as(f64, if (c.show) 15 else 0), c.h / f(@max(1, tallest - 1)));
    var scale = std.math.inf(f64);
    for (cols) |col| {
        var sum: f64 = 0;
        for (col.items) |n| sum += n.flow;
        if (sum > 0) scale = @min(scale, (c.h - f(col.items.len - 1) * gap) / sum);
    }
    if (!std.math.isFinite(scale) or scale < 0) scale = 0;
    var claim = @max(0, small * 1.15 - gap);
    if (claim > 0 and !fits(cols, gap, claim, scale, c.h)) {
        if (fits(cols, gap, claim, 0, c.h)) {
            var low: f64 = 0;
            for (0..40) |_| {
                const mid = (low + scale) / 2;
                if (fits(cols, gap, claim, mid, c.h)) low = mid else scale = mid;
            }
            scale = low;
        } else claim = 0;
    }
    for (g.links.items) |e| e.t = e.value * unit * scale;
    for (cols) |col| {
        var y: f64 = 0;
        for (col.items) |n| {
            n.h = n.flow * scale;
            n.margin = @max(0, claim - n.h) / 2;
            n.y = y + n.margin;
            y += n.h + 2 * n.margin + gap;
        }
        const spare = (c.h - y + gap) / f(col.items.len + 1);
        for (col.items, 1..) |n, i| n.y += spare * f(i);
    }
    stackAll(nodes);
    for (0..6) |pass| {
        const pull = std.math.pow(f64, 0.99, f(pass));
        for (0..depth) |k| settle(cols[depth - 1 - k].items, 0, pull, gap, c.h);
        stackAll(nodes);
        for (cols[1..]) |col| settle(col.items, 1, pull, gap, c.h);
        stackAll(nodes);
    }
    return small;
}
fn fits(cols: []Column, gap: f64, claim: f64, scale: f64, h: f64) bool {
    for (cols) |col| {
        var extent = f(col.items.len - 1) * gap;
        for (col.items) |n| extent += @max(n.flow * scale, claim);
        if (extent > h + 1e-6) return false;
    }
    return true;
}
fn stackAll(nodes: []*Node) void {
    for (nodes) |n| {
        n.stack(0);
        n.stack(1);
    }
}
fn settle(col: []*Node, d: usize, pull: f64, gap: f64, h: f64) void {
    for (col) |n| {
        const edges = n.edges[d].items;
        if (edges.len == 0) continue;
        n.stack(d);
        var weight: f64 = 0;
        var weighted: f64 = 0;
        var plain: f64 = 0;
        for (edges) |e| {
            const other = e.ends[1 - d];
            weighted += (other.y + e.off[1 - d] - e.off[d]) * e.t;
            weight += e.t;
            plain += other.center() - n.h / 2;
        }
        const wanted = if (weight > 0) weighted / weight else plain / f(edges.len);
        n.y += (wanted - n.y) * pull;
    }
    std.mem.sortUnstable(*Node, col, {}, Node.less);
    var y: f64 = 0;
    for (col) |n| {
        if (n.y - n.margin < y) n.y = y + n.margin;
        y = n.y + n.h + n.margin + gap;
    }
    y = h;
    var k = col.len;
    while (k > 0) {
        k -= 1;
        const n = col[k];
        if (n.y + n.h + n.margin > y) n.y = y - n.h - n.margin;
        y = n.y - n.margin - gap;
    }
}
const Label = struct { value: Str, w: f64, after: bool, left: f64, y: f64 };
const Bounds = struct { left: f64 = 0, right: f64, top: f64 = 0, bottom: f64 };
fn overlaps(nodes: []*Node, n: *Node, x: f64, y: f64, line: f64) bool {
    for (nodes) |other| {
        const l = other.label;
        if (other != n and @abs(l.y - y) < line and x < l.left + l.w + 6 and x + n.label.w > l.left - 6) return true;
    }
    return false;
}
fn distance(n: *Node, y: f64) f64 {
    return @max(0, n.y - y, y - n.y - n.h);
}
fn arrange(g: *Graph, small: f64) !Bounds {
    const nodes = g.nodes.items;
    const c = g.c;
    var b = Bounds{ .right = c.w, .bottom = c.h };
    var most: f64 = 0;
    var central: usize = 0;
    for (nodes) |n| if (n.value > most) {
        most = n.value;
        central = n.layer;
    };
    const half = small * 0.75;
    for (nodes) |n| {
        const value = if (c.show) try std.fmt.allocPrint(g.a, "{s}{d}{s}", .{ c.prefix, rounded(n.value), c.suffix }) else "";
        const w = metrics.width(if (c.show) try std.fmt.allocPrint(g.a, "{s} {s}", .{ n.id, value }) else n.id, small, 0);
        const after = if (c.outline) n.layer >= central else n.x < c.w / 2;
        const x = if (after) n.x + c.bar + 6 else n.x - 6 - w;
        const y = n.center();
        b.left = @min(b.left, x);
        b.right = @max(b.right, x + w);
        b.top = @min(b.top, y - half);
        b.bottom = @max(b.bottom, y + half);
        n.label = .{ .value = value, .w = w, .after = after, .left = x, .y = y };
    }
    if (nodes.len <= 300) for (nodes) |n| {
        const l = &n.label;
        if (!overlaps(nodes, n, l.left, l.y, 2 * half)) continue;
        place: for ([_]f64{ 0, -2 * half, 2 * half }) |dy| {
            candidate: for ([_]bool{ l.after, !l.after }) |after| {
                const x = if (after) n.x + c.bar + 6 else n.x - 6 - l.w;
                const y = l.y + dy;
                if (x < b.left or x + l.w > b.right or y - half < b.top or y + half > b.bottom or overlaps(nodes, n, x, y, 2 * half)) continue;
                for (nodes) |other| {
                    if (other == n) continue;
                    if (x < other.x + c.bar + 6 and x + l.w > other.x - 6 and y - half < other.y + other.h and y + half > other.y) continue :candidate;
                    if (other.x == n.x and distance(other, y) <= distance(n, y)) continue :candidate;
                }
                l.left = x;
                l.y = y;
                l.after = after;
                break :place;
            }
        }
    };
    return b;
}
fn rounded(v: f64) f64 {
    return if (v < 1e15) @round(v * 100) / 100 else v;
}
fn fill(out: *Writer, c: Config, n: *Node, link: bool) !void {
    const palette = [_]Str{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    const k = n.index % 8;
    try out.print(" fill=\"var(--pele-series-{d},{s})\"", .{ k + 1, palette[k] });
    const color = if (link and !eq(c.link, "target") and !eq(c.link, "source") and !eq(c.link, "gradient")) c.link else c.colors.get(n.id) orelse return;
    try out.print(" style=\"fill:{s};\"", .{color});
}
fn band(out: *Writer, c: Config, e: *Link) !void {
    const a = e.ends[0];
    const b = e.ends[1];
    const x = a.x + c.bar;
    const z = b.x;
    const mid = (x + z) / 2;
    const half = @max(e.t, 1) / 2;
    const y = a.y + e.off[0];
    const t = b.y + e.off[1];
    try out.writeAll("<path class=\"pele-sankey-link\" data-id=\"");
    try svg.escape(out, a.id);
    try out.writeAll("-&gt;");
    try svg.escape(out, b.id);
    try svg.coords(out, "\" d=\"M#,#C#,# #,# #,#L#,#C#,# #,# #,#Z\"", .{ x, y - half, mid, y - half, mid, t - half, z, t - half, z, t + half, mid, t + half, mid, y + half, x, y + half });
    try fill(out, c, if (eq(c.link, "target")) b else a, true);
    try out.writeAll("><title>");
    try svg.escape(out, a.id);
    try out.writeAll(" → ");
    try svg.escape(out, b.id);
    try out.writeAll(": ");
    try svg.escape(out, c.prefix);
    try out.print("{d}", .{rounded(e.value)});
    try svg.escape(out, c.suffix);
    try out.writeAll("</title></path>");
}
fn drawText(out: *Writer, c: Config, n: *Node, small: f64, outline: bool) !void {
    const l = n.label;
    try svg.coords(out, "<text x=\"#\" y=\"#\" text-anchor=\"", .{ if (l.after) n.x + c.bar + 6 else n.x - 6, l.y + small * 0.35 });
    try out.writeAll(if (l.after) "start\"" else "end\"");
    if (outline) try out.writeAll(" fill=\"none\" stroke=\"var(--_bg)\" stroke-width=\"3\" stroke-linejoin=\"round\"");
    try out.writeByte('>');
    try svg.escape(out, n.id);
    if (c.show) {
        try out.writeByte(' ');
        if (!outline) try out.writeAll("<tspan class=\"pele-sankey-value\" fill=\"var(--_m)\">");
        try svg.escape(out, l.value);
        if (!outline) try out.writeAll("</tspan>");
    }
    try out.writeAll("</text>");
}
pub fn render(temp: Alloc, source: Str, out: *Writer) !@import("root.zig").Metadata {
    var g = Graph{ .a = temp };
    try g.parse(source);
    const c = g.c;
    const small = try layout(&g);
    const bounds = try arrange(&g, small);
    const title = c.title.len > 0;
    const th: f64 = if (title) 36 else 0;
    const inner = @max(bounds.right - bounds.left, metrics.width(c.title, 16, 1));
    const w = @ceil(inner + 16);
    const h = @ceil(bounds.bottom - bounds.top + th + 16);
    try svg.begin(out, "sankey", w, h, .{ .title = title });
    if (title) {
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{w / 2});
        try svg.escape(out, c.title);
        try out.writeAll("</tspan></text>");
    }
    try svg.coords(out, "<g transform=\"translate(#,#)\"><g class=\"pele-sankey-links\" fill-opacity=\"0.4\">", .{ 8 - bounds.left + (inner - (bounds.right - bounds.left)) / 2, 8 + th - bounds.top });
    for (g.links.items) |e| try band(out, c, e);
    try out.writeAll("</g><g class=\"pele-sankey-nodes\">");
    for (g.nodes.items) |n| {
        const height = @max(n.h, 1);
        try out.writeAll("<rect class=\"pele-sankey-node\" data-id=\"");
        try svg.escape(out, n.id);
        try svg.coords(out, "\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"#\"", .{ n.x, n.y, c.bar, height, @min(2, height / 2) });
        try fill(out, c, n, false);
        try out.writeAll("/>");
    }
    try svg.coords(out, "</g><g class=\"pele-labels\" font-size=\"#\">", .{small});
    for (g.nodes.items) |n| {
        try out.writeAll("<g class=\"pele-label\" data-id=\"");
        try svg.escape(out, n.id);
        try out.writeAll("\">");
        if (c.outline) try drawText(out, c, n, small, true);
        try drawText(out, c, n, small, false);
        try out.writeAll("</g>");
    }
    try out.writeAll("</g></g></svg>");
    return .{ .type = "sankey", .mermaidType = "sankey", .width = w, .height = h };
}
test "Sankey joins quoted nodes, rounds flows and rejects cycles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var writer = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "sankey-beta\n\"A,B\",C &,4.123\nC &,D,2", &writer);
    try std.testing.expectEqual(616, meta.width);
    try std.testing.expect(std.mem.find(u8, writer.buffered(), "A,B → C &amp;: 4.12") != null);
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), "sankey\na,b,1\nb,a,1", &writer));
}
