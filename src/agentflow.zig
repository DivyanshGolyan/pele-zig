const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Label = @import("modeling_label.zig");
const width = @import("metrics.zig").width;
const Writer = std.Io.Writer;
const Text = []const u8;
const Allocator = std.mem.Allocator;
const unsupported = error.UnsupportedSyntax;
const Kind = enum { tool, task, decision, input, refdoc, connector, action, flow, collapsed };
const EdgeKind = enum { sequence, reference, failure };
const Node = struct {
    id: Text,
    label: Text,
    parent: usize,
    kind: Kind = .task,
    rounded_input: bool = false,
    global: bool = false,
    hidden: bool = false,
    text: Label = .{},
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    rank: usize = 0,
    loops: usize = 0,
    extra: f64 = 0,
    fn geometry(n: Node) Kind {
        return if (n.rounded_input) .task else n.kind;
    }
    fn group(n: Node) bool {
        return n.kind == .flow or n.kind == .collapsed;
    }
};
const Edge = struct {
    from: usize,
    to: usize,
    id: Text,
    kind: EdgeKind,
    label: Text,
    measured: f64 = 0,
    a: usize = 0,
    b: usize = 0,
    reverse: bool = false,
    lx: f64 = 0,
    ly: f64 = 0,
    lane: ?f64 = null,
    loop: usize = 0,
};
const Graph = struct {
    host_limit: usize = 1024,
    temp: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    order: std.ArrayList(usize) = .empty,
    sideways: bool = false,
    reverse: bool = false,
    sep: f64 = 40,
    gap: f64 = 48,
    minimum: f64 = 120,
    wrap: f64 = 120,
    title: Text = "",
    fn node(g: *Graph, s: *Text, parent: usize, global: bool, kind: Kind) !usize {
        var len: usize = 0;
        while (len < s.len) : (len += 1) {
            const c = s.*[len];
            if (c == '-' and (starts(s.*[len..], "--") or starts(s.*[len..], "-."))) break;
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c < 128) break;
        }
        if (len == 0 or len > 512) return unsupported;
        const id = s.*[0..len];
        s.* = trim(s.*[len..]);
        var i: usize = 1;
        while (i < g.nodes.items.len and !eq(g.nodes.items[i].id, id)) i += 1;
        if (i == g.nodes.items.len) {
            if (i > 512) return unsupported;
            try g.nodes.append(g.temp, .{ .id = id, .label = if (kind == .flow) "" else id, .parent = parent, .global = global, .kind = kind });
        } else {
            const old = &g.nodes.items[i];
            if (kind == .flow) return unsupported;
            if (parent != 0 and !old.global and !old.group() and (old.parent == 0 or g.nodes.items[parent].parent == old.parent)) old.parent = parent;
        }
        const n = &g.nodes.items[i];
        const delim = [_]struct { open: Text, close: Text, kind: ?Kind }{
            .{ .open = "[[", .close = "]]", .kind = .tool },   .{ .open = "[/", .close = "/]", .kind = .input },
            .{ .open = "[", .close = "]", .kind = null },      .{ .open = "{{", .close = "}}", .kind = .action },
            .{ .open = "{", .close = "}", .kind = .decision }, .{ .open = "(", .close = ")", .kind = .task },
        };
        for (delim) |d| {
            if (!take(s, d.open)) continue;
            if (d.kind) |k| {
                if (n.group()) return unsupported;
                n.kind = k;
                n.rounded_input = k == .input;
            }
            if (starts(s.*, "\"")) n.label = try value(s, d.close) else {
                const end = std.mem.find(u8, s.*, d.close) orelse return unsupported;
                n.label = trim(s.*[0..end]);
                s.* = s.*[end..];
            }
            if (!take(s, d.close)) return unsupported;
            break;
        }
        if (take(s, "@{")) {
            while (!take(s, "}")) {
                const colon = std.mem.findScalar(u8, s.*, ':') orelse return unsupported;
                const key = trim(s.*[0..colon]);
                s.* = trim(s.*[colon + 1 ..]);
                const v = try value(s, ",}");
                if (eq(key, "shape")) {
                    if (n.group()) return unsupported;
                    n.kind = try shapeKind(v);
                    n.rounded_input = false;
                } else if (eq(key, "label")) n.label = v else if (eq(key, "view") and eq(v, "collapsed")) {
                    if (!n.group()) return unsupported;
                    n.kind = .collapsed;
                }
                if (!take(s, ",") and !starts(s.*, "}")) return unsupported;
            }
        }
        return i;
    }
    fn operands(g: *Graph, s: *Text, parent: usize, global: bool, kind: Kind) ![]const usize {
        var list: std.ArrayList(usize) = .empty;
        while (true) {
            if (list.items.len >= 512) return unsupported;
            try list.append(g.temp, try g.node(s, parent, global, kind));
            if (!take(s, "&")) return list.items;
        }
    }
    fn owner(g: Graph, i: usize) usize {
        var cur = i;
        var result = i;
        while (cur != 0) {
            cur = g.nodes.items[cur].parent;
            if (g.nodes.items[cur].kind == .collapsed) result = cur;
        }
        return result;
    }
    fn parse(g: *Graph, source: Text) !void {
        if (source.len > 262144) return unsupported;
        try g.nodes.append(g.temp, .{ .id = "", .label = "", .kind = .flow, .parent = 0 });
        var lines = std.mem.splitScalar(u8, source, '\n');
        var header = false;
        var front = false;
        var parent: usize = 0;
        var global = false;
        var depth: usize = 0;
        var labelBytes: usize = 0;
        while (lines.next()) |raw| {
            var s = trim(raw);
            if (s.len == 0 or starts(s, "%%")) continue;
            if (!header) {
                if (eq(s, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    const pos = std.mem.findScalar(u8, s, ':') orelse return unsupported;
                    const k = trim(s[0..pos]);
                    const v = trim(s[pos + 1 ..]);
                    if (eq(k, "title")) {
                        g.title = unquote(v);
                        continue;
                    }
                    const opt = if (eq(k, "nodeSpacing")) &g.sep else if (eq(k, "rankSpacing")) &g.gap else if (eq(k, "wrappingWidth")) &g.wrap else if (eq(k, "minNodeWidth")) &g.minimum else continue;
                    const f = std.fmt.parseFloat(f64, v) catch return unsupported;
                    if (f > 0) opt.* = @min(2000, f);
                    continue;
                }
                const name = "agentflow-beta";
                if (s.len > name.len and !std.ascii.isWhitespace(s[name.len])) return unsupported;
                if (!take(&s, name)) return unsupported;
                g.sideways = eq(s, "LR") or eq(s, "RL");
                g.reverse = eq(s, "BT") or eq(s, "RL");
                if (!g.sideways and !g.reverse and s.len != 0 and !eq(s, "TB") and !eq(s, "TD")) return unsupported;
                header = true;
                continue;
            }
            if (eq(s, "global")) {
                if (global or parent != 0) return unsupported;
                global = true;
                continue;
            }
            if (eq(s, "end")) {
                if (parent != 0) {
                    try g.order.append(g.temp, parent);
                    parent = g.nodes.items[parent].parent;
                    depth -= 1;
                } else if (global) global = false else return unsupported;
                continue;
            }
            if (take(&s, "flow ")) {
                if (global or depth >= 32) return unsupported;
                parent = try g.node(&s, parent, false, .flow);
                depth += 1;
                if (s.len != 0) return unsupported;
                continue;
            }
            const kind: Kind = if (take(&s, "connector ")) .connector else .task;
            var sources = try g.operands(&s, parent, global, kind);
            while (s.len != 0 and !starts(s, "%%")) {
                if (take(&s, ";")) {
                    if (s.len == 0 or starts(s, "%%")) break;
                    sources = try g.operands(&s, parent, global, .task);
                    continue;
                }
                var label: Text = "";
                var ek: EdgeKind = .sequence;
                if (take(&s, "-.-")) {
                    ek = .reference;
                } else if (take(&s, "--x")) {
                    ek = .failure;
                } else if (!take(&s, "-->")) {
                    if (!take(&s, "--")) return unsupported;
                    const end = std.mem.find(u8, s, "--") orelse return unsupported;
                    label = unquote(trim(s[0..end]));
                    s = s[end..];
                    if (take(&s, "--x")) ek = .failure else if (!take(&s, "-->")) return unsupported;
                }
                if (take(&s, "|")) {
                    label = try value(&s, "|");
                    if (!take(&s, "|")) return unsupported;
                }
                const targets = try g.operands(&s, parent, global, .task);
                const count = sources.len * targets.len;
                if (g.edges.items.len + count > g.host_limit) return diag.limit(.edges, g.host_limit);
                if (g.edges.items.len + count > 1024) return error.LimitExceeded;
                labelBytes += count * label.len;
                if (labelBytes > 262144) return unsupported;
                for (sources) |from| for (targets) |to| {
                    var ordinal: usize = 0;
                    for (g.edges.items) |e| {
                        if (e.from == from and e.to == to) ordinal += 1;
                    }
                    const id = try std.fmt.allocPrint(g.temp, "L_{s}_{s}_{d}", .{ g.nodes.items[from].id, g.nodes.items[to].id, if (ordinal == 0) 0 else ordinal + 1 });
                    try g.edges.append(g.temp, .{ .from = from, .to = to, .label = label, .kind = ek, .id = id });
                };
                sources = targets;
            }
        }
        if (!header or parent != 0 or global) return unsupported;
        std.mem.reverse(usize, g.order.items);
        for (g.nodes.items[1..], 1..) |*n, i| {
            n.hidden = g.owner(i) != i;
            if (!n.group()) try g.order.append(g.temp, i);
        }
        var kept: usize = 0;
        for (g.edges.items) |raw| {
            var e = raw;
            e.measured = width(e.label, 14, 0);
            e.from = g.owner(raw.from);
            e.to = g.owner(raw.to);
            if (e.from == e.to) {
                if (raw.from != raw.to) continue;
                const n = &g.nodes.items[e.from];
                e.loop = n.loops;
                n.loops += 1;
                n.extra += 26 + if (e.label.len == 0) @as(f64, 0) else if (g.sideways) @as(f64, 29) else e.measured + 12;
            }
            g.edges.items[kept] = e;
            kept += 1;
        }
        g.edges.items.len = kept;
    }
};
fn shapeKind(v: Text) !Kind {
    if (eq(v, "decision") or eq(v, "diamond")) return .decision;
    if (eq(v, "tool") or eq(v, "subroutine") or eq(v, "subprocess") or eq(v, "subproc") or eq(v, "framed-rectangle")) return .tool;
    if (eq(v, "action") or eq(v, "hexagon") or eq(v, "hex")) return .action;
    if (eq(v, "input") or eq(v, "lean-right")) return .input;
    if (eq(v, "refdoc") or eq(v, "lin-doc") or eq(v, "lined-document")) return .refdoc;
    if (eq(v, "task") or eq(v, "round") or eq(v, "rect") or eq(v, "roundedRect")) return .task;
    return unsupported;
}
fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: Text, b: Text) bool {
    return std.mem.startsWith(u8, a, b);
}
fn trim(s: Text) Text {
    return std.mem.trim(u8, s, " \t\r");
}
fn take(s: *Text, prefix: Text) bool {
    if (!starts(s.*, prefix)) return false;
    s.* = trim(s.*[prefix.len..]);
    return true;
}
fn unquote(s: Text) Text {
    return if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') s[1 .. s.len - 1] else s;
}
fn value(s: *Text, stop: Text) !Text {
    const quoted = starts(s.*, "\"");
    const t = if (quoted) s.*[1..] else s.*;
    const i = std.mem.findAny(u8, t, if (quoted) "\"" else stop) orelse return unsupported;
    s.* = trim(t[i + @as(usize, @intFromBool(quoted)) ..]);
    return trim(t[0..i]);
}

fn measure(g: Graph, n: *Node) !void {
    n.text = try Label.init(g.temp, n.label, 16, g.wrap, 0);
    const widest = n.text.w;
    const h = n.text.h;
    n.w = @max(g.minimum, widest) + 36;
    n.h = h + 24;
    switch (n.geometry()) {
        .tool => n.w += 16,
        .input, .action => n.w += n.h / 2,
        .refdoc => {
            n.w += 8;
            n.h += 10;
        },
        .collapsed => n.h += 14,
        .decision => {
            n.w = widest + 16 + 1.6 * (h + 8);
            n.h = (widest + 16) / 1.6 + h + 8;
        },
        else => {},
    }
}
fn float(i: usize) f64 {
    return @floatFromInt(i);
}
fn cross(g: Graph, n: Node) f64 {
    return (if (g.sideways) n.h else n.w) + 2 * n.extra;
}
fn alongSize(g: Graph, n: Node) f64 {
    return if (g.sideways) n.w else n.h;
}
fn child(nodes: []Node, parent: usize, id: usize) usize {
    var i = id;
    while (i != 0 and nodes[i].parent != parent) i = nodes[i].parent;
    return i;
}
const Row = struct { span: f64 = 0, size: f64 = 0, gap: f64 = 0, count: usize = 0 };
fn labelSpan(e: Edge) f64 {
    return if (e.label.len == 0) 0 else e.measured + 12;
}
const Visit = enum { unseen, active, done };
fn orient(i: usize, edges: []*Edge, state: []Visit) void {
    state[i] = .active;
    for (edges) |e| {
        if (e.a != i or e.reverse) continue;
        switch (state[e.b]) {
            .unseen => orient(e.b, edges, state),
            .active => {
                std.mem.swap(usize, &e.a, &e.b);
                e.reverse = true;
            },
            .done => {},
        }
    }
    state[i] = .done;
}
fn level(g: Graph, p: usize) (Allocator.Error || error{UnsupportedSyntax})!void {
    const nodes = g.nodes.items;
    const container = &nodes[p];
    var items: std.ArrayList(usize) = .empty;
    for (nodes[1..], 1..) |*n, i| {
        if (n.parent != p or n.hidden) continue;
        if (n.kind == .flow) try level(g, i) else try measure(g, n);
        try items.append(g.temp, i);
    }
    var incoming = false;
    var outgoing = false;
    var local: std.ArrayList(*Edge) = .empty;
    for (g.edges.items) |*e| {
        if (e.from == e.to) continue;
        const a = child(nodes, p, e.from);
        const b = child(nodes, p, e.to);
        if (a == b) continue;
        if (a == 0) {
            incoming = true;
            continue;
        }
        if (b == 0) {
            outgoing = true;
            continue;
        }
        e.a = a;
        e.b = b;
        try local.append(g.temp, e);
    }
    const state = try g.temp.alloc(Visit, nodes.len);
    @memset(state, .unseen);
    for (items.items) |i| {
        if (state[i] == .unseen) orient(i, local.items, state);
    }
    var maxRank: usize = 0;
    for (0..items.items.len) |_| {
        var changed = false;
        for (local.items) |e| {
            const rank = nodes[e.a].rank + 1;
            if (nodes[e.b].rank < rank) {
                if (rank >= items.items.len) return unsupported;
                nodes[e.b].rank = rank;
                maxRank = @max(maxRank, rank);
                changed = true;
            }
        }
        if (!changed) break;
    }
    const rows = try g.temp.alloc(Row, maxRank + 1);
    @memset(rows, .{});
    var span: f64 = 0;
    var widest: usize = 0;
    for (items.items) |i| {
        const n = &nodes[i];
        const row = &rows[n.rank];
        if (row.count != 0) row.span += g.sep;
        n.x = row.span + cross(g, n.*) / 2;
        row.span += cross(g, n.*);
        row.count += 1;
        row.size = @max(row.size, alongSize(g, n.*));
        if (row.span > span) {
            span = row.span;
            widest = n.rank;
        }
    }
    for (local.items) |e| {
        if (nodes[e.a].rank + 1 != nodes[e.b].rank) {
            if (e.label.len != 0) return unsupported;
            continue;
        }
        const row = &rows[nodes[e.a].rank];
        if (e.label.len > 0) row.gap = @max(row.gap, if (g.sideways) labelSpan(e.*) else 25);
    }
    var length: f64 = if (incoming) 20 else 0;
    for (rows, 0..) |row, r| {
        for (items.items) |i| {
            const n = &nodes[i];
            if (n.rank == r) {
                n.y = length + row.size / 2;
                n.x += (span - row.span) / 2;
            }
        }
        length += row.size;
        if (r < maxRank) length += g.gap + row.gap;
    }
    if (outgoing) length += 20;
    // Align sparse ranks with the midpoint of their neighbours in the denser rank.
    for (0..maxRank) |step| {
        const before = step < widest;
        const r = if (before) widest - step - 1 else step + 1;
        if (rows[r].count != 1) continue;
        for (items.items) |i| {
            const n = &nodes[i];
            if (n.rank != r) continue;
            var lo: f64 = std.math.inf(f64);
            var hi: f64 = -lo;
            var labelTotal: f64 = 0;
            var feedback: ?usize = null;
            for (local.items) |e| {
                if ((if (before) e.a else e.b) != i) continue;
                const other = if (before) e.b else e.a;
                lo = @min(lo, nodes[other].x);
                hi = @max(hi, nodes[other].x);
                if (e.reverse) feedback = other;
                labelTotal += labelSpan(e.*);
            }
            if (lo <= hi) {
                var x = (lo + hi) / 2;
                if (feedback) |other| {
                    if (lo != hi) x += (8 + labelTotal / 4) * @as(f64, if (nodes[other].x == hi) 1 else -1);
                }
                n.x = x;
            }
        }
    }
    // A long edge runs beside the intermediate ranks. Keep half a node gap
    // and half the 16px edge separation between it and the nearest box.
    var laneRight: f64 = 0;
    for (local.items) |e| {
        const a = &nodes[e.a];
        const b = &nodes[e.b];
        if (b.rank == a.rank + 1) continue;
        var right: f64 = 0;
        for (items.items) |i| {
            const n = nodes[i];
            if (n.rank > a.rank and n.rank < b.rank) right = @max(right, n.x + cross(g, n) / 2);
        }
        laneRight = @max(laneRight + 16, right + g.sep / 2 + 8);
        e.lx = laneRight;
        if (rows[a.rank].count == 1) a.x = (a.x + laneRight) / 2;
        if (rows[b.rank].count == 1) b.x = (b.x + laneRight) / 2;
    }
    var left: f64 = 0;
    for (items.items) |i| {
        const n = nodes[i];
        left = @min(left, n.x - cross(g, n) / 2);
        span = @max(span, n.x + cross(g, n) / 2);
    }
    span -= left;
    for (items.items) |i| nodes[i].x -= left;
    const pad: f64 = if (p == 0) 0 else 20;
    const top: f64 = if (container.label.len == 0) pad else 40;
    const innerW = if (g.sideways) length else span;
    container.w = @max(innerW + 2 * pad, if (p == 0) 0 else width(container.label, 16, 0) + 28);
    container.h = (if (g.sideways) span else length) + top + pad;
    for (local.items) |e| {
        const a = nodes[e.a];
        const b = nodes[e.b];
        const row = rows[a.rank];
        if (b.rank > a.rank + 1) {
            const first = a.y + row.size / 2 + g.gap;
            const last = b.y - rows[b.rank].size / 2 - g.gap;
            e.ly = (first + last) / 2;
            e.lane = (last - first) / 2;
            e.lx -= left;
        } else {
            e.ly = a.y + row.size / 2 + (g.gap + row.gap) / 2;
            e.lx = if (row.count > rows[b.rank].count) a.x else b.x;
            var firstCenter: f64 = 0;
            var lastCenter: f64 = 0;
            var total: f64 = 0;
            var offset: f64 = 0;
            var parallel: usize = 0;
            for (local.items) |pair| {
                if (pair.a != e.a or pair.b != e.b) continue;
                lastCenter = total + labelSpan(pair.*) / 2;
                if (parallel == 0) firstCenter = lastCenter;
                if (pair == e) offset = lastCenter;
                total += labelSpan(pair.*) + 16;
                parallel += 1;
            }
            if (parallel > 1) {
                const shift = offset - (firstCenter + lastCenter) / 2;
                if (a.x == b.x) e.lx = a.x + shift else if (row.gap > 0) e.lx = if (e.reverse) b.x + shift else a.x else e.lx = (a.x + b.x) / 2 + shift - 8;
                e.lane = if (e.label.len > 0 or row.gap == 0) 0 else row.gap / 4;
            }
        }
        if (g.reverse) e.ly = length - e.ly;
        if (g.sideways) std.mem.swap(f64, &e.lx, &e.ly);
        e.lx += (container.w - innerW) / 2;
        e.ly += top;
    }
    for (items.items) |i| {
        const n = &nodes[i];
        if (g.reverse) n.y = length - n.y;
        if (g.sideways) std.mem.swap(f64, &n.x, &n.y);
        n.x += (container.w - innerW) / 2;
        n.y += top;
    }
}
fn place(g: Graph, x: f64, y: f64) void {
    const nodes = g.nodes.items;
    nodes[0].x = x + nodes[0].w / 2;
    nodes[0].y = y + nodes[0].h / 2;
    // Groups precede descendants even when an earlier declaration moves into a flow.
    for (g.order.items) |i| {
        const n = &nodes[i];
        const parent = nodes[n.parent];
        n.x += parent.x - parent.w / 2;
        n.y += parent.y - parent.h / 2;
    }
    for (g.edges.items) |*e| {
        const parent = nodes[nodes[e.a].parent];
        e.lx += parent.x - parent.w / 2;
        e.ly += parent.y - parent.h / 2;
    }
}

const colors = [_]Text{ "var(--pele-series-1,#4c78a8)", "var(--pele-series-2,#f58518)", "var(--pele-series-3,#54a24b)", "var(--pele-series-4,#e45756)", "var(--pele-series-5,#72b7b2)", "var(--pele-series-6,#eeca3b)", "var(--pele-series-7,#b279a2)", "var(--pele-series-8,#9d755d)" };
fn tint(out: *Writer, n: Node) !void {
    const c = colors[@min(7, @backingInt(n.kind))];
    try out.print(" fill=\"{s}\" fill-opacity=\"{s}\" stroke=\"{s}\"", .{ c, if (n.group()) @as(Text, "0.06") else "0.14", c });
    if (n.group() or n.kind == .tool) try out.writeAll(" style=\"rx:var(--_r)\"");
    try out.writeAll("/>");
}
fn shape(out: *Writer, n: Node) !void {
    const x = n.w / 2;
    const y = n.h / 2;
    const s = y / 2;
    switch (n.geometry()) {
        .input => try coords(out, "<polygon points=\"#,# #,# #,# #,#\"", .{ -x + s, -y, x, -y, x - s, y, -x, y }),
        .decision => try coords(out, "<polygon points=\"0,# #,0 0,# #,0\"", .{ -y, x, y, -x }),
        .action => try coords(out, "<polygon points=\"#,# #,# #,0 #,# #,# #,0\"", .{ -x + s, -y, x - s, -y, x, x - s, y, -x + s, y, -x }),
        .refdoc => try coords(out, "<path d=\"M#,#H#V#q#,-12 #,0t#,0Z\"", .{ -x, -y, x, y - 10, -x / 2, -x, -x }),
        else => {
            try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -x, -y, n.w, n.h });
            if (n.geometry() == .task or n.kind == .connector) try out.writeAll(" rx=\"12\"");
        },
    }
    try tint(out, n);
    switch (n.geometry()) {
        .tool => try coords(out, "<path d=\"M#,#V#M#,#V#\"", .{ -x + 8, -y, y, x - 8, -y, y }),
        .refdoc => try coords(out, "<path d=\"M#,#V#\"", .{ -x + 8, -y, y - 6 }),
        .collapsed => try coords(out, "<path d=\"M#,#H#\"", .{ -x + 10, y - 16, x - 10 }),
        else => return,
    }
    const color = colors[@min(7, @backingInt(n.kind))];
    try out.print(" fill=\"none\" stroke=\"{s}\"", .{color});
    if (n.kind == .collapsed) {
        try out.writeAll(" stroke-dasharray=\"3 3\"/><path class=\"pele-collapsed-mark\" d=\"");
        for (0..3) |i| try coords(out, "M#,#a1.75,1.75 0 1 0 3.5,0a1.75,1.75 0 1 0 -3.5,0Z", .{ float(i) * 9 - 10.75, y - 8 });
        try out.print("\" fill=\"{s}\" stroke=\"none\"", .{color});
    }
    try out.writeAll("/>");
}
fn drawNode(out: *Writer, n: Node) !void {
    const names = [_]Text{ "fr-rect", "rounded", "diam", "lean-r", "lin-doc", "rounded", "hex", "group", "collapsed" };
    try out.print("<g class=\"pele-node pele-shape-{s}", .{names[@backingInt(n.geometry())]});
    if (!n.group()) try out.print(" pele-kind-{s}", .{@tagName(n.kind)});
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, n.id);
    try coords(out, "\" transform=\"translate(#,#)\">", .{ n.x, n.y });
    try shape(out, n);
    const offset: f64 = switch (n.geometry()) {
        .refdoc => -5,
        .collapsed => -7,
        else => 0,
    };
    try n.text.draw(out, 0, offset, " class=\"pele-label\"");
    try out.writeAll("</g>");
}
fn cluster(out: *Writer, n: Node) !void {
    const x = n.x - n.w / 2;
    const y = n.y - n.h / 2;
    try out.writeAll("<g class=\"pele-cluster pele-flow\" data-id=\"");
    try svg.escape(out, n.id);
    try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, n.w, n.h });
    try tint(out, n);
    if (n.label.len > 0) {
        try coords(out, "<text class=\"pele-cluster-label\" fill=\"var(--_m)\" x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x + 14 + width(n.label, 16, 0) / 2, y + 25.6 });
        try svg.escape(out, n.label);
        try out.writeAll("</text>");
    }
    try out.writeAll("</g>");
}
const flow = @import("flowchart.zig");
const Point = flow.Point;
fn aligned(a: Point, b: Point) bool {
    return @abs(a.x - b.x) < 0.01 or @abs(a.y - b.y) < 0.01;
}

fn segment(out: *Writer, a: Point, b: Point, down: bool) !void {
    if (aligned(a, b)) {
        if (@abs(a.x - b.x) >= 0.01 or @abs(a.y - b.y) >= 0.01) try coords(out, "L#,#", .{ b.x, b.y });
        return;
    }
    const along = if (down) b.y - a.y else b.x - a.x;
    const across = if (down) b.x - a.x else b.y - a.y;
    const bend = along * std.math.clamp(4 * @abs(along) / @abs(across), 0.25, 0.5);
    const ux = if (down) 0 else bend;
    const uy = if (down) bend else 0;
    try coords(out, "C#,# #,# #,#", .{ a.x + ux, a.y + uy, b.x - ux, b.y - uy, b.x, b.y });
}

fn markerSvg(out: *Writer, marker: flow.Marker, tip: Point, dx: f64, dy: f64) !void {
    if (marker == .none) return;
    const x = tip.x - 4 * dx;
    const y = tip.y - 4 * dy;
    switch (marker) {
        .none => unreachable,
        .point => try Label.marker(out, tip.x, tip.y, dx, dy),
        .circle => unreachable,
        .cross => {
            const a = (dx - dy) * 3.5;
            const b = (dx + dy) * 3.5;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ x - a, y - b, x + a, y + b, x - b, y + a, x + b, y - a });
        },
    }
}

fn point(side: bool, x: f64, y: f64) Point {
    return if (side) .{ .x = y, .y = x } else .{ .x = x, .y = y };
}
fn port(n: Node, side: bool, sign: f64) Point {
    if (side) return .{ .x = n.x + sign * (n.w / 2 - if (n.geometry() == .input) n.h / 8 else 0), .y = n.y };
    return .{ .x = n.x, .y = n.y + sign * n.h / 2 - if (n.kind == .refdoc and sign > 0) @as(f64, 10) else 0 };
}
fn drawEdge(out: *Writer, g: Graph, e: *Edge) !void {
    const nodes = g.nodes.items;
    const a = nodes[e.from];
    const b = nodes[e.to];
    const side = g.sideways;
    const marker: flow.Marker = switch (e.kind) {
        .sequence => .point,
        .failure => .cross,
        .reference => .none,
    };
    const cut: f64 = switch (e.kind) {
        .sequence => 7,
        .failure => 4,
        .reference => 0,
    };
    try out.print("<g class=\"pele-edge pele-edge-{s}\" data-id=\"", .{@tagName(e.kind)});
    try svg.escape(out, e.id);
    try out.writeAll("\"><path d=\"M");
    var end: Point = undefined;
    var d: Point = undefined;
    if (e.from == e.to) {
        const spread = @min(alongSize(g, a) / 2 - 4, 8 + float(e.loop) * 6);
        const reach = 26 + float(e.loop) * 8;
        const len = @sqrt(reach * reach + spread * spread);
        const x = if (side) a.y + a.h / 2 else a.x + a.w / 2;
        const y = if (side) a.x else a.y;
        const start = point(side, x, y - spread);
        const c1 = point(side, x + reach, y - 2 * spread);
        const c2 = point(side, x + reach, y + 2 * spread);
        end = point(side, x, y + spread);
        d = point(side, -reach / len, -spread / len);
        try coords(out, "#,#C#,# #,# #,#", .{ start.x, start.y, c1.x, c1.y, c2.x, c2.y, end.x - d.x * cut, end.y - d.y * cut });
        const label = point(side, x + reach + 4 + if (side) @as(f64, 12.5) else labelSpan(e.*) / 2, y);
        e.lx = label.x;
        e.ly = label.y;
    } else {
        if (e.a == 0) return unsupported;
        const sign: f64 = if (g.reverse != e.reverse) -1 else 1;
        d = point(side, 0, sign);
        var at = port(a, side, sign);
        end = port(b, side, -sign);
        try coords(out, "#,#", .{ at.x, at.y });
        const tip: Point = .{ .x = end.x - d.x * cut, .y = end.y - d.y * cut };
        const from = if (e.reverse) e.b else e.a;
        const to = if (e.reverse) e.a else e.b;
        if (from != e.from and !aligned(at, tip)) {
            var boundary = port(nodes[from], side, sign);
            if (side) boundary.y = at.y else boundary.x = at.x;
            try segment(out, at, boundary, !side);
            at = boundary;
        }
        if (e.label.len > 0 or e.lane != null) {
            const half = if (e.lane != null and e.label.len == 0) e.lane.? else if (side) labelSpan(e.*) / 2 else @as(f64, 12.5);
            const first: Point = .{ .x = e.lx - half * d.x, .y = e.ly - half * d.y };
            const last: Point = .{ .x = e.lx + half * d.x, .y = e.ly + half * d.y };
            if (!aligned(at, first)) {
                try segment(out, at, first, !side);
                at = first;
            }
            if (!aligned(last, tip)) {
                try segment(out, at, last, !side);
                at = last;
            }
        }
        if (to != e.to and !aligned(at, tip)) {
            var boundary = port(nodes[to], side, -sign);
            if (side) boundary.y = tip.y else boundary.x = tip.x;
            try segment(out, at, boundary, !side);
            at = boundary;
        }
        if (cut > 0 and !aligned(at, tip)) {
            const lead = @min(6, @abs((tip.x - at.x) * d.x + (tip.y - at.y) * d.y) / 4);
            if (lead >= 1) {
                const before: Point = .{ .x = tip.x - d.x * lead, .y = tip.y - d.y * lead };
                try segment(out, at, before, !side);
                at = before;
            }
        }
        try segment(out, at, tip, !side);
    }
    try out.writeAll(if (e.kind == .reference) "\" stroke-dasharray=\"3 4\"/>" else "\"/>");
    try markerSvg(out, marker, end, d.x, d.y);
    try out.writeAll("</g>");
}
fn drawLabel(out: *Writer, e: Edge) !void {
    const w = e.measured + 8;
    try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
    try svg.escape(out, e.id);
    try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ e.lx - w / 2, e.ly - 10.5, w, e.lx, e.ly + 4.9 });
    try svg.escape(out, e.label);
    try out.writeAll("</text></g>");
}
pub fn render(temp: Allocator, source: Text, out: *Writer) !@import("root.zig").Metadata {
    return renderWithLimit(temp, source, out, 1024);
}
pub fn renderWithLimit(temp: Allocator, source: Text, out: *Writer, limit: usize) !@import("root.zig").Metadata {
    var g: Graph = .{ .temp = temp, .host_limit = limit };
    try g.parse(source);
    try level(g, 0);
    const root = g.nodes.items[0];
    const title = try Label.init(temp, g.title, 16, 4000, 1);
    const inner = @max(root.w, title.w);
    const th: f64 = if (title.h == 0) 0 else title.h + 12;
    const w = @ceil(inner + 16);
    const h = @ceil(root.h + 16 + th);
    place(g, 8 + (inner - root.w) / 2, 8 + th);
    var radius = false;
    for (g.nodes.items[1..]) |n| {
        if (!n.hidden and (n.group() or n.kind == .tool)) radius = true;
    }
    try svg.begin(out, "agentflow", w, h, .{ .radius = radius, .title = th > 0 });
    try title.draw(out, w / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    var groups = false;
    for (g.order.items) |i| {
        const n = g.nodes.items[i];
        if (n.hidden or n.kind != .flow) continue;
        if (!groups) try out.writeAll("<g class=\"pele-clusters\">");
        groups = true;
        try cluster(out, n);
    }
    if (groups) try out.writeAll("</g>");
    if (g.edges.items.len > 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (g.edges.items) |*e| try drawEdge(out, g, e);
        try out.writeAll("</g>");
    }
    var labels = false;
    for (g.edges.items) |e| {
        if (e.label.len == 0) continue;
        if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        labels = true;
        try drawLabel(out, e);
    }
    if (labels) try out.writeAll("</g>");
    try out.writeAll("<g class=\"pele-nodes\">");
    for (g.order.items) |i| {
        const n = g.nodes.items[i];
        if (!n.hidden and n.kind != .flow) try drawNode(out, n);
    }
    try out.writeAll("</g></svg>");
    return .{ .type = "agentflow", .mermaidType = "agentflow", .width = w, .height = h };
}

test "agentflow preserves original edge ids through collapsed flows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(),
        \\agentflow-beta TB
        \\flow produce["Plan & <build>"]
        \\  first --> second
        \\end
        \\produce@{ view: "collapsed" }
        \\start --> first
        \\second --> finish
    , &out);
    try std.testing.expectEqual(172, meta.width);
    try std.testing.expectEqual(270, meta.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "L_start_first_0") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "L_first_second_0") == null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "Plan &amp; &lt;build&gt;") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-collapsed-mark") != null);
}

test "agentflow expands branch bounds around a wider reference document" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(),
        \\agentflow-beta TB
        \\start --> left & right
        \\right -.- details@{shape: refdoc}
    , &out);
    try std.testing.expectEqual(372, meta.width);
    try std.testing.expectEqual(266, meta.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M282,152L282,200") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "translate(282,229)") != null);
}

test "agentflow moves earlier declarations into their nested flow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(),
        \\agentflow-beta TB
        \\flow outer
        \\  source
        \\  flow inner
        \\    source --> sink
        \\  end
        \\end
    , &out);
    try std.testing.expectEqual(252, meta.width);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "translate(126,72)") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M126,96L126,137") != null);
}

test "agentflow feedback uses a separate lane and a cross marker" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "agentflow-beta TB\nstart --> process --> finish --x start", &out);
    try std.testing.expectEqual(225, meta.width);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-edge-failure") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M139,200C139,176 192,176 192,152L192,104") != null);
}

test "agentflow rejects incomplete blocks, labels and excess expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const repeated: [33]Text = @splat("a");
    const many = try std.mem.join(arena.allocator(), " & ", &repeated);
    const expansion = try std.mem.concat(arena.allocator(), u8, &.{ many, " --> ", many });
    const inputs = [_]Text{ "end", "flow a\nfoo", "flow x\nflow x\nend\nend", "a[\"unclosed]", "a@{shape: tool", "a -->" };
    const expanded = try std.mem.concat(arena.allocator(), u8, &.{ "agentflow-beta TB\n", expansion });
    try std.testing.expectError(error.LimitExceeded, render(arena.allocator(), expanded, &out));
    for (inputs) |body| {
        const source = try std.mem.concat(arena.allocator(), u8, &.{ "agentflow-beta TB\n", body });
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &out));
    }
}
