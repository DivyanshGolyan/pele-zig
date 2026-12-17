const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const width = @import("metrics.zig").width;
const coords = svg.coords;
const esc = svg.escape;
const Writer = std.Io.Writer;
const Alloc = std.mem.Allocator;
const S = []const u8;
const List = std.ArrayList;
const fmt = std.fmt.allocPrint;
const invalid = error.UnsupportedSyntax;
const root = std.math.maxInt(usize);

fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn starts(a: S, b: S) bool {
    return std.mem.startsWith(u8, a, b);
}

fn ends(a: S, b: S) bool {
    return std.mem.endsWith(u8, a, b);
}

fn trim(a: S) S {
    return std.mem.trim(u8, a, " \t\r\n");
}

fn find(a: S, b: S) ?usize {
    return std.mem.find(u8, a, b);
}

fn num(n: usize) f64 {
    return @floatFromInt(n);
}

fn take(s: *S, n: usize) S {
    const a = s.*[0..n];
    s.* = trim(s.*[n..]);
    return a;
}

fn quoted(s: *S) !S {
    if (s.len < 2) return invalid;
    const i = std.mem.findScalar(u8, s.*[1..], s.*[0]) orelse return invalid;
    return take(s, i + 2)[1 .. i + 1];
}

fn word(s: *S) !S {
    if (starts(s.*, "`")) return quoted(s);
    const n = std.mem.findAny(u8, s.*, " \t[{:~\"") orelse s.len;
    if (n == 0) return invalid;
    return take(s, n);
}

fn typeParameters(rest: *S) !S {
    if (!starts(rest.*, "~")) return "";
    const end = std.mem.findScalarPos(u8, rest.*, 1, '~') orelse return invalid;
    return take(rest, end + 1)[1..end];
}

fn generic(a: Alloc, s: S) !S {
    if (std.mem.countScalar(u8, s, '~') < 2) return s;
    const buf = try a.dupe(u8, s);
    var pos: usize = 0;
    while (pos < buf.len) {
        var end = std.mem.findScalarPos(u8, buf, pos, ',') orelse buf.len;
        if (end < buf.len and std.mem.countScalar(u8, buf[pos..end], '~') == 1) end = std.mem.findScalarPos(u8, buf, end + 1, ',') orelse buf.len;
        var lo = pos;
        var hi = end;
        if (buf[pos] == '~' and std.mem.countScalar(u8, buf[pos..end], '~') % 2 == 1) lo += 1;
        while (lo < hi) {
            const l = std.mem.findScalarPos(u8, buf[0..hi], lo, '~') orelse break;
            const r = std.mem.findScalarLast(u8, buf[0..hi], '~').?;
            if (l >= r) break;
            buf[l] = '<';
            buf[r] = '>';
            lo = l + 1;
            hi = r;
        }
        pos = end + 1;
    }
    return buf;
}
const Member = struct { text: S, mark: u8 = 0 };
const Kind = enum { group, box, note, interface };
const Node = struct {
    id: S,
    label: S,
    kind: Kind = .box,
    parameters: S = "",
    parent: usize = root,
    css: S = "",
    style: S = "",
    tooltip: S = "",
    link: S = "",
    target: S = "_blank",
    click: bool = false,
    annotations: List(S) = .empty,
    attrs: List(Member) = .empty,
    methods: List(Member) = .empty,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    title: f64 = 0,
    attr_h: f64 = 0,
    rank: usize = 0,
    crossed: bool = false,
    hidden: bool = false,
    loops: usize = 0,
    extra: f64 = 0,
    fn member(n: *Node, a: Alloc, raw: S) !void {
        if (raw.len == 0) return invalid;
        if (starts(raw, "<<") and ends(raw, ">>") and raw.len >= 4) {
            try n.annotations.append(a, try fmt(a, "«{s}»", .{trim(raw[2 .. raw.len - 2])}));
            return;
        }
        var text = raw;
        var mark: u8 = 0;
        if (ends(text, "$") or ends(text, "*")) {
            mark = text[text.len - 1];
            text = trim(text[0 .. text.len - 1]);
        }
        if (std.mem.findScalarLast(u8, text, ')')) |close| if (std.mem.findScalarLast(u8, text[0..close], '(')) |open| {
            var result = text[close + 1 ..];
            if (starts(result, "$") or starts(result, "*")) {
                mark = result[0];
                result = result[1..];
            }
            result = trim(result);
            const display = try fmt(a, "{s}({s}){s}{s}", .{ try generic(a, trim(text[0..open])), try generic(a, trim(text[open + 1 .. close])), if (result.len > 0) @as(S, " : ") else "", try generic(a, result) });
            try n.methods.append(a, .{ .text = display, .mark = mark });
            return;
        };
        try n.attrs.append(a, .{ .text = try generic(a, text), .mark = mark });
    }
    fn measure(n: *Node, hide: bool) void {
        if (n.kind == .group) return;
        if (n.kind != .box) {
            var it = std.mem.splitScalar(u8, n.label, '\n');
            var count: usize = 0;
            while (it.next()) |line| {
                count += 1;
                n.w = @max(n.w, width(line, 14, 0));
            }
            n.h = if (count == 1) 21 else num(count) * 18;
            if (n.kind == .note) {
                n.w = @max(n.w + 24, 40);
                n.h += 16;
            } else n.w = @max(n.w, 12) + 4;
            return;
        }
        var inner = width(n.label, 16, 1);
        for (n.annotations.items) |label| inner = @max(inner, width(label, 13, 0));
        for ([_]List(Member){ n.attrs, n.methods }) |list| for (list.items) |m| {
            inner = @max(inner, width(m.text, 14, 0));
        };
        n.w = @max(inner + 24, 64);
        n.title = 40 + 18 * num(n.annotations.items.len);
        n.h = n.title;
        if (hide and n.attrs.items.len + n.methods.items.len == 0) return;
        n.attr_h = section(n.attrs.items.len);
        n.h += n.attr_h + section(n.methods.items.len);
    }
    fn section(count: usize) f64 {
        return if (count == 0) 10 else 12 + 21 * num(count);
    }
};
const Marker = enum {
    none,
    arrow,
    diamond,
    solid,
    triangle,
    ring,
    fn distance(m: Marker) f64 {
        return switch (m) {
            .none => 0,
            .arrow => 7,
            .diamond, .solid => 16,
            .triangle => 12,
            .ring => 10,
        };
    }
};
const End = struct { node: usize, marker: Marker = .none, card: S = "", offset: f64 = 0, after: bool = true };
const Edge = struct {
    from: End,
    to: End,
    id: S,
    label: S = "",
    dashed: bool = false,
    note: bool = false,
    x: f64 = 0,
    y: f64 = 0,
    depth: f64 = 0,
    loop: usize = 0,
    fn labelWidth(e: Edge) f64 {
        return if (e.label.len == 0) 0 else width(e.label, 14, 0) + 12;
    }
};

const Model = struct {
    a: Alloc,
    nodes: List(Node) = .empty,
    edges: List(Edge) = .empty,
    defs: std.StringHashMapUnmanaged(S) = .empty,
    title: S = "",
    hide: bool = false,
    flat: bool = false,
    side: bool = false,
    reverse: bool = false,
    sep: f64 = 40,
    gap: f64 = 0,
    notes: usize = 0,
    interfaces: usize = 0,
    fn add(g: *Model, n: Node) !usize {
        if (g.nodes.items.len >= 512 or n.id.len > 512) return invalid;
        try g.nodes.append(g.a, n);
        return g.nodes.items.len - 1;
    }
    fn lookup(g: *Model, id: S, kind: Kind) ?usize {
        for (g.nodes.items, 0..) |n, i| if (n.kind == kind and eq(n.id, id)) return i;
        return null;
    }
    fn box(g: *Model, id: S, parent: usize) !usize {
        if (id.len == 0) return invalid;
        if (g.lookup(id, .box)) |i| {
            if (parent != root) g.nodes.items[i].parent = parent;
            return i;
        }
        return g.add(.{ .id = id, .label = id, .parent = parent });
    }
    fn typedBox(g: *Model, id: S, parent: usize, parameters: S) !usize {
        const before = g.nodes.items.len;
        const i = try g.box(id, parent);
        if (i == before) g.nodes.items[i].parameters = parameters;
        return i;
    }
    fn group(g: *Model, raw: S, parent: usize) !usize {
        const full = if (parent == root) raw else try fmt(g.a, "{s}.{s}", .{ g.nodes.items[parent].id, raw });
        if (full.len > 512 or std.mem.countScalar(u8, full, '.') > 24) return invalid;
        var p: usize = root;
        var at: usize = 0;
        while (true) {
            const end = std.mem.findScalarPos(u8, full, at, '.') orelse full.len;
            if (end == at) return invalid;
            const id = full[0..end];
            p = g.lookup(id, .group) orelse try g.add(.{ .kind = .group, .id = id, .label = if (g.flat) id else full[at..end], .parent = if (g.flat) root else p, .hidden = g.flat });
            if (end == full.len) {
                g.nodes.items[p].hidden = false;
                return p;
            }
            at = end + 1;
        }
    }
    fn interface(g: *Model, label: S, parent: usize) !usize {
        const id = try fmt(g.a, "interface{d}", .{g.interfaces});
        g.interfaces += 1;
        return g.add(.{ .kind = .interface, .id = id, .label = label, .parent = parent });
    }
    fn relation(g: *Model, line: S, parent: usize) !void {
        var quoted_by: u8 = 0;
        var at: usize = 0;
        while (at + 1 < line.len) : (at += 1) {
            const c = line[at];
            if (quoted_by != 0) {
                if (c == quoted_by) quoted_by = 0;
                continue;
            }
            if (c == '`' or c == '"') {
                quoted_by = c;
                continue;
            }
            if ((c == '-' or c == '.') and line[at + 1] == c) break;
            if (c == ':') {
                var part = trim(line[0..at]);
                const id = try word(&part);
                if (part.len != 0) return invalid;
                const idx = try g.box(id, parent);
                return g.nodes.items[idx].member(g.a, trim(line[at + 1 ..]));
            }
        }
        if (at + 1 >= line.len) return invalid;
        var left = line[0..at];
        var right = line[at + 2 ..];
        var m: Marker = .none;
        var t: Marker = .none;
        const types = [_]Marker{ .triangle, .ring, .diamond, .solid, .arrow };
        for ([_]S{ "<|", "()", "o", "*", "<" }, types) |token, k| if (ends(left, token)) {
            if (k == .diamond and left.len > 1 and std.ascii.isAlphanumeric(left[left.len - 2])) continue;
            m = k;
            left = left[0 .. left.len - token.len];
            break;
        };
        for ([_]S{ "|>", "()", "o", "*", ">" }, types) |token, k| if (starts(right, token)) {
            if (k == .diamond and right.len > 1 and std.ascii.isAlphanumeric(right[1])) continue;
            t = k;
            right = right[token.len..];
            break;
        };
        left = trim(left);
        right = trim(right);
        const first = try word(&left);
        const first_type = try typeParameters(&left);
        const c1 = if (starts(left, "\"")) try quoted(&left) else "";
        const c2 = if (starts(right, "\"")) try quoted(&right) else "";
        const last = try word(&right);
        const last_type = try typeParameters(&right);
        if (left.len != 0 or (right.len != 0 and !starts(right, ":"))) return invalid;
        const src = if (m == .ring and t == .none) try g.interface(first, parent) else try g.typedBox(first, parent, first_type);
        const dst = if (t == .ring and m == .none) try g.interface(last, parent) else try g.typedBox(last, parent, last_type);
        const id = try fmt(g.a, "id_{s}_{s}_{d}", .{ g.nodes.items[src].id, g.nodes.items[dst].id, g.edges.items.len + 1 });
        try g.edges.append(g.a, .{ .id = id, .from = .{ .node = src, .marker = m, .card = c1 }, .to = .{ .node = dst, .marker = t, .card = c2 }, .label = if (right.len == 0) "" else trim(right[1..]), .dashed = line[at] == '.' });
    }
};

fn option(line: S) !f64 {
    const val = std.fmt.parseFloat(f64, trim(line)) catch return invalid;
    if (!std.math.isFinite(val) or val <= 0) return invalid;
    return @min(2000, val);
}

fn parse(g: *Model, source: S) !void {
    if (source.len > 200000) return invalid;
    var front = starts(source, "---");
    var seen = false;
    var parent: usize = root;
    var stack: [25]usize = undefined;
    var depth: usize = 0;
    var current: usize = root;
    var notes: List(struct { idx: usize, target: S, number: usize }) = .empty;
    var lines = std.mem.tokenizeAny(u8, source, "\n;");
    while (lines.next()) |raw| {
        var s = trim(raw);
        if (s.len == 0 or starts(s, "%%")) continue;
        if (s.len > 4096 or g.edges.items.len >= 1024) return invalid;
        if (front) {
            if (eq(s, "---")) {
                if (raw.ptr != source.ptr) front = false;
                continue;
            }
            if (starts(s, "title:")) g.title = std.mem.trim(u8, trim(s[6..]), "\"'");
            if (starts(s, "hideEmptyMembersBox:")) g.hide = ends(s, "true");
            if (starts(s, "hierarchicalNamespaces:")) g.flat = ends(s, "false");
            if (starts(s, "nodeSpacing:")) g.sep = try option(s[12..]);
            if (starts(s, "rankSpacing:")) g.gap = try option(s[12..]);
            continue;
        }
        if (!seen) {
            if (!eq(s, "classDiagram") and !eq(s, "classDiagram-v2")) return invalid;
            seen = true;
            continue;
        }
        if (eq(s, "}")) {
            if (current != root) current = root else if (depth > 0) {
                depth -= 1;
                parent = stack[depth];
            } else return invalid;
            continue;
        }
        if (current != root) {
            try g.nodes.items[current].member(g.a, s);
            continue;
        }
        if (starts(s, "direction ")) {
            const dir = trim(s[10..]);
            g.side = eq(dir, "LR") or eq(dir, "RL");
            g.reverse = eq(dir, "RL") or eq(dir, "BT");
            if (!g.side and !g.reverse and !eq(dir, "TB") and !eq(dir, "TD")) return invalid;
            continue;
        }
        if (starts(s, "class ") or starts(s, "namespace ")) {
            const ns = starts(s, "namespace ");
            _ = try word(&s);
            const id = try word(&s);
            const i = if (ns) try g.group(id, parent) else try g.typedBox(id, parent, try typeParameters(&s));
            const n = &g.nodes.items[i];
            if (starts(s, "[\"")) {
                _ = take(&s, 1);
                n.label = try quoted(&s);
                if (!starts(s, "]")) return invalid;
                _ = take(&s, 1);
            }
            if (starts(s, ":::")) {
                _ = take(&s, 3);
                n.css = try word(&s);
            }
            if (starts(s, "<<")) {
                const end = find(s, ">>") orelse return invalid;
                try n.member(g.a, take(&s, end + 2));
            }
            if (ns) {
                if (!eq(s, "{") or depth == stack.len) return invalid;
                stack[depth] = parent;
                depth += 1;
                parent = i;
            } else if (eq(s, "{")) current = i else if (starts(s, "{") and ends(s, "}")) {
                const inner = trim(s[1 .. s.len - 1]);
                if (inner.len > 0) try n.member(g.a, inner);
            } else if (s.len != 0) return invalid;
            continue;
        }
        if (starts(s, "<<")) {
            const end = find(s, ">>") orelse return invalid;
            const ann = take(&s, end + 2);
            const i = try g.box(try word(&s), parent);
            if (s.len != 0) return invalid;
            try g.nodes.items[i].member(g.a, ann);
            continue;
        }
        if (starts(s, "note ")) {
            _ = try word(&s);
            var target: S = "";
            if (starts(s, "for ")) {
                _ = try word(&s);
                target = try word(&s);
            }
            if (!starts(s, "\"")) return invalid;
            var label = try quoted(&s);
            if (s.len != 0) return invalid;
            for ([_]S{ "<br>", "<br/>", "<br />", "\\n" }) |br| if (find(label, br) != null) {
                label = try std.mem.replaceOwned(u8, g.a, label, br, "\n");
            };
            const idx = try g.add(.{ .kind = .note, .id = try fmt(g.a, "note{d}", .{g.notes}), .label = label, .parent = parent });
            if (target.len > 0) try notes.append(g.a, .{ .idx = idx, .target = target, .number = g.notes });
            g.notes += 1;
            continue;
        }
        if (starts(s, "style ") or starts(s, "classDef ")) {
            const def = eq(try word(&s), "classDef");
            const id = try word(&s);
            if (def) try g.defs.put(g.a, id, s) else {
                const i = g.lookup(id, .box) orelse return invalid;
                g.nodes.items[i].style = s;
            }
            continue;
        }
        if (starts(s, "click ") or starts(s, "callback ") or starts(s, "link ")) {
            var op = try word(&s);
            const id = try word(&s);
            const n = &g.nodes.items[g.lookup(id, .box) orelse return invalid];
            n.click = true;
            if (eq(op, "click")) op = try word(&s);
            if (eq(op, "href") or eq(op, "link")) {
                const url = try quoted(&s);
                if (starts(url, "https://") or starts(url, "http://")) {
                    const host = url[(find(url, "://").? + 3)..];
                    if (host.len == 0 or std.mem.findAny(u8, host, " \t\\?#") != null) return invalid;
                    n.link = if (find(host, "/") == null) try fmt(g.a, "{s}/", .{url}) else url;
                } else if (starts(url, "#")) n.link = url else return invalid;
            } else if (eq(op, "callback")) {
                _ = try quoted(&s);
            } else if (eq(op, "call")) {
                _ = try word(&s);
            } else return invalid;
            if (starts(s, "\"")) n.tooltip = try quoted(&s);
            if (s.len > 0) {
                if (!eq(s, "_blank") and !eq(s, "_self") and !eq(s, "_parent") and !eq(s, "_top")) return invalid;
                n.target = s;
            }
            continue;
        }
        try g.relation(s, parent);
    }
    if (current != root) {
        diag.syntax(null, "Expecting 'STRUCT_STOP', 'MEMBER', got 'EOF_IN_STRUCT'");
        return invalid;
    }
    if (!seen or depth != 0) return invalid;
    var all: List(Edge) = .empty;
    for (notes.items) |note| if (g.lookup(note.target, .box)) |to| {
        try all.append(g.a, .{ .from = .{ .node = note.idx }, .to = .{ .node = to }, .id = try fmt(g.a, "edgeNote{d}", .{note.number}), .note = true });
    };
    try all.appendSlice(g.a, g.edges.items);
    g.edges = all;
}
const Size = struct { w: f64, h: f64 };
const Row = struct { items: List(usize) = .empty, span: f64 = 0, depth: f64 = 0, label: f64 = 0, gap: f64 = 0 };
const Arc = struct { src: usize, dst: usize, edge: *Edge };

fn child(nodes: []Node, i: usize, p: usize) ?usize {
    var v = i;
    while (v != root and nodes[v].parent != p) v = nodes[v].parent;
    return if (v == root) null else v;
}

fn span(n: Node, side: bool) f64 {
    return if (side) n.h else n.w + n.extra;
}

fn depthOf(n: Node, side: bool) f64 {
    return if (side) n.w + n.extra else n.h;
}

fn order(nodes: []Node, i: usize, j: usize) bool {
    return nodes[i].x < nodes[j].x;
}

fn level(g: *Model, p: usize) !Size {
    const nodes = g.nodes.items;
    const a = g.a;
    const side = g.side;
    var children: List(usize) = .empty;
    for ([_]Kind{ .group, .box, .note, .interface }) |kind| for (nodes, 0..) |n, i| {
        if (!n.hidden and n.parent == p and n.kind == kind) try children.append(a, i);
    };
    if (children.items.len == 0) {
        if (p == root) return invalid;
        return .{ .w = @max(80, width(nodes[p].label, 16, 0) + 40), .h = 64 };
    }
    var arcs: List(Arc) = .empty;
    var enters = false;
    var exits = false;
    for (g.edges.items) |*edge| {
        const src = child(nodes, edge.from.node, p);
        const dst = child(nodes, edge.to.node, p);
        if (src == null and dst != null) enters = true;
        if (src != null and dst == null) exits = true;
        if (src != null and dst != null and src.? != dst.?) try arcs.append(a, .{ .src = src.?, .dst = dst.?, .edge = edge });
    }
    if (side and p != root) return invalid;
    for (children.items) |i| if (nodes[i].kind == .group) {
        const size = try level(g, i);
        nodes[i].w = size.w;
        nodes[i].h = size.h;
    };
    var high: usize = 0;
    for (0..children.items.len) |_| {
        var changed = false;
        for (arcs.items) |e| {
            if (nodes[e.dst].rank <= nodes[e.src].rank) {
                nodes[e.dst].rank = nodes[e.src].rank + 1;
                high = @max(high, nodes[e.dst].rank);
                changed = true;
            }
        }
        if (!changed) break;
        if (high >= children.items.len) return invalid;
    }
    const incoming = try a.alloc(usize, nodes.len);
    const outgoing = try a.alloc(usize, nodes.len);
    @memset(incoming, 0);
    @memset(outgoing, 0);
    for (arcs.items) |e| {
        incoming[e.dst] += 1;
        outgoing[e.src] += 1;
    }
    const rows = try a.alloc(Row, high + 1);
    @memset(rows, .{});
    for (children.items) |i| {
        const n = nodes[i];
        const row = &rows[n.rank];
        try row.items.append(a, i);
        row.depth = @max(row.depth, depthOf(n, side));
    }
    for (arcs.items) |e| {
        const r = nodes[e.src].rank;
        if (nodes[e.dst].rank != r + 1) return invalid;
        if (e.edge.label.len > 0) rows[r].label = @max(rows[r].label, if (side) e.edge.labelWidth() else 25);
    }
    // Order a rank by its predecessors, then align chains while maintaining each row's clearances.
    var anchor: usize = 0;
    for (rows, 0..) |*row, r| {
        if (r > 0) {
            for (row.items.items) |i| {
                var count: usize = 0;
                for (arcs.items) |e| if (e.dst == i) {
                    nodes[i].x += nodes[e.src].x;
                    count += 1;
                };
                if (count == 0) return invalid;
                nodes[i].x /= num(count);
            }
            std.mem.sort(usize, row.items.items, nodes, order);
        }
        for (row.items.items, 0..) |i, k| {
            const half = span(nodes[i], side) / 2;
            nodes[i].x = row.span + half;
            row.span += 2 * half;
            if (k + 1 < row.items.items.len) row.span += g.sep;
        }
        if (row.span > rows[anchor].span) anchor = r;
    }
    for (0..rows.len) |step| {
        const r = if (step <= anchor) anchor - step else step;
        if (r == anchor) continue;
        var right: f64 = -1e20;
        for (rows[r].items.items) |i| {
            var low: f64 = 1e20;
            var max: f64 = -1e20;
            const half = span(nodes[i], side) / 2;
            for (arcs.items) |e| {
                const j = if (r < anchor and e.src == i) e.dst else if (r > anchor and e.dst == i) e.src else continue;
                low = @min(low, nodes[j].x);
                max = @max(max, nodes[j].x);
            }
            nodes[i].x = @max(right + half, if (low <= max) (low + max) / 2 else nodes[i].x);
            right = nodes[i].x + half + g.sep;
        }
    }
    // A note shares its class's column. Centre a fan over its unshared children
    // before aligning the note, so that its class can move clear of the fan.
    for (children.items) |i| {
        if (outgoing[i] < 2) continue;
        var low: f64 = 1e20;
        var upper: f64 = -1e20;
        var shared = false;
        var left_half: f64 = 0;
        for (arcs.items) |e| if (e.src == i) {
            if (incoming[e.dst] > 1) {
                shared = true;
                continue;
            }
            if (nodes[e.dst].x < low) left_half = span(nodes[e.dst], side) / 2;
            low = @min(low, nodes[e.dst].x);
            upper = @max(upper, nodes[e.dst].x);
        };
        if (shared and low <= upper) nodes[i].x = (low + @max(0, span(nodes[i], side) / 2 - left_half) + upper) / 2;
    }
    // One-to-one chains share a column. The larger gap in either row sets the pitch.
    for (0..rows.len) |_| {
        var changed = false;
        for (arcs.items) |e| {
            if (!e.edge.note and (outgoing[e.src] != 1 or incoming[e.dst] != 1)) continue;
            const x = @max(nodes[e.src].x, nodes[e.dst].x);
            if (nodes[e.src].x != x or nodes[e.dst].x != x) changed = true;
            nodes[e.src].x = x;
            nodes[e.dst].x = x;
        }
        for (rows) |row| {
            var right: f64 = -1e20;
            for (row.items.items) |i| {
                const half = span(nodes[i], side) / 2;
                if (nodes[i].x < right + half) {
                    changed = true;
                    nodes[i].x = right + half;
                }
                right = nodes[i].x + half + g.sep;
            }
        }
        if (!changed) break;
    }
    var min: f64 = 1e20;
    var max: f64 = -1e20;
    for (children.items) |i| {
        const n = nodes[i];
        min = @min(min, n.x - span(n, side) / 2);
        max = @max(max, n.x + span(n, side) / 2);
    }
    for (arcs.items) |arc| {
        const from = nodes[arc.src];
        const to = nodes[arc.dst];
        const row = &rows[from.rank];
        const edge = arc.edge;
        const step: f64 = if (row.label > 0) 2 else 1;
        const port_shift = if (from.kind == .group) num(outgoing[arc.src] - 1) * 8 else 0;
        row.gap = @max(row.gap, @min(3 * g.gap / step, (@abs(to.x - from.x) - port_shift) * 0.125), g.gap / step);
        if (edge.label.len > 0) {
            edge.x = if (outgoing[arc.src] == 1) from.x else to.x;
            const half = if (side) @as(f64, 12.5) else edge.labelWidth() / 2;
            min = @min(min, edge.x - half);
            max = @max(max, edge.x + half);
        }
    }
    var breadth = max - min;
    var along: f64 = if (p == root) 0 else if (enters) 60 else 40;
    if (p != root) {
        const w = width(nodes[p].label, 16, 0);
        breadth = @max(breadth + 40, w + 28 + if (nodes[p].crossed) @min(w + 24, 240) else 0);
    }
    const shift = (breadth - (max - min)) / 2 - min;
    for (rows, 0..) |row, r| {
        for (row.items.items) |i| {
            nodes[i].x += shift;
            nodes[i].y = along + row.depth / 2;
        }
        along += row.depth;
        if (r < high) {
            along += row.gap;
            if (row.label > 0) {
                for (arcs.items) |arc| if (nodes[arc.src].rank == r) {
                    arc.edge.x += shift;
                    arc.edge.y = along + row.label / 2;
                    arc.edge.depth = row.label;
                };
                along += row.label + g.gap / 2;
            }
        }
    }
    if (p != root) along += if (exits) @as(f64, 40) else 20;
    for (children.items) |i| {
        const n = &nodes[i];
        if (g.reverse) n.y = along - n.y;
        if (side) std.mem.swap(f64, &n.x, &n.y);
    }
    for (arcs.items) |arc| {
        const e = arc.edge;
        if (g.reverse) e.y = along - e.y;
        if (side) std.mem.swap(f64, &e.x, &e.y);
    }
    return if (side) .{ .w = along, .h = breadth } else .{ .w = breadth, .h = along };
}

fn layout(g: *Model) !Size {
    const nodes = g.nodes.items;
    var lettered = false;
    for (nodes) |*n| {
        if (n.parameters.len != 0) n.label = try fmt(g.a, "{s}<{s}>", .{ n.label, n.parameters });
        n.measure(g.hide);
    }
    for (g.edges.items) |*e| {
        const src = &nodes[e.from.node];
        const dst = &nodes[e.to.node];
        if (e.from.card.len + e.to.card.len != 0) lettered = true;
        if (e.from.node == e.to.node) {
            e.loop = src.loops;
            src.loops += 1;
            src.extra += 2 * (26 + e.labelWidth());
        }
        if (src.parent != dst.parent) {
            for ([_]usize{ src.parent, dst.parent }) |p| {
                var i = p;
                while (i != root) : (i = nodes[i].parent) nodes[i].crossed = true;
            }
        }
    }
    if (g.gap == 0) g.gap = if (lettered) 72 else 56;
    if (!g.side) for (nodes, 0..) |*n, i| {
        if (n.kind != .box) continue;
        for ([_]bool{ true, false }) |start| {
            var count: usize = 0;
            var room: f64 = 0;
            for (g.edges.items) |e| {
                const end = if (start) e.from else e.to;
                if (end.node == i and e.from.node != e.to.node) {
                    count += 1;
                    room = @max(room, width(end.card, 13, 0));
                }
            }
            if (count > 1) n.w = @max(n.w, @min(480, num(count - 1) * (if (room > 0) room + 24 else 14) + 24));
        }
    };
    const size = try level(g, root);
    // An edge may introduce a class before the namespace that owns it.
    for ([_]bool{ true, false }) |group_pass| for (nodes) |*n| {
        if ((n.kind == .group) != group_pass) continue;
        if (n.parent == root) {
            n.x += 8;
            n.y += 8;
        } else {
            const group = nodes[n.parent];
            n.x += group.x - group.w / 2;
            n.y += group.y - group.h / 2;
        }
    };
    for (g.edges.items) |*e| {
        const src = nodes[e.from.node];
        var p = src.parent;
        while (p != root and child(nodes, e.to.node, p) == null) p = nodes[p].parent;
        if (p == root) {
            e.x += 8;
            e.y += 8;
        } else {
            e.x += nodes[p].x - nodes[p].w / 2;
            e.y += nodes[p].y - nodes[p].h / 2;
        }
        if (e.from.node == e.to.node) {
            e.x = src.x + src.w / 2 + 30 + num(e.loop) * 8 + e.labelWidth() / 2;
            e.y = src.y;
        }
    }
    return size;
}

const Style = struct {
    const properties = [_]S{ "fill", "stroke", "stroke-width", "stroke-dasharray", "color" };
    values: [properties.len]S = @splat(""),
    keys: [properties.len]usize = undefined,
    count: usize = 0,
    fn apply(st: *Style, styles: S) !void {
        var tokens = std.mem.tokenizeScalar(u8, styles, ',');
        while (tokens.next()) |part| {
            const sep = find(part, ":") orelse return invalid;
            const value = trim(part[sep + 1 ..]);
            if (value.len == 0 or value.len > 80) return invalid;
            for (value) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, " #.-%", c) == null) return invalid;
            for (properties, 0..) |key, i| {
                if (eq(trim(part[0..sep]), key)) {
                    if (st.values[i].len == 0) {
                        st.keys[st.count] = i;
                        st.count += 1;
                    }
                    st.values[i] = value;
                    break;
                }
            } else return invalid;
        }
    }
    fn ink(st: Style) S {
        const fill = st.values[0];
        if (st.values[4].len != 0 or !starts(fill, "#") or (fill.len != 4 and fill.len != 7)) return "";
        const step = (fill.len - 1) / 3;
        var lum: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
            const v = std.fmt.parseInt(u8, fill[1 + i * step ..][0..step], 16) catch return "";
            const c = num(v) / (if (step == 1) @as(f64, 15) else 255);
            lum += weight * (if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4));
        }
        return if (lum > 0.20862557336747306) " fill=\"var(--pele-fg-on-light,#1f1f1f)\"" else " fill=\"var(--pele-fg-on-dark,#fff)\"";
    }
    fn text(st: Style, out: *Writer, under: bool) !void {
        if (st.values[4].len == 0 and !under) return;
        try out.writeAll(" style=\"");
        if (st.values[4].len != 0) try out.print("fill:{s};", .{st.values[4]});
        if (under) try out.writeAll("text-decoration:underline");
        try out.writeByte('"');
    }
};

fn classBody(g: *Model, n: Node, out: *Writer) !void {
    var st: Style = .{};
    try st.apply(g.defs.get("default") orelse "");
    try st.apply(g.defs.get(n.css) orelse "");
    try st.apply(n.style);
    const ink = st.ink();
    const l = -n.w / 2;
    const t = -n.h / 2;
    if (n.link.len > 0) {
        try out.writeAll("<a href=\"");
        try esc(out, n.link);
        try out.print("\" target=\"{s}\" rel=\"noopener\">", .{n.target});
    }
    if (n.tooltip.len > 0) {
        try out.writeAll("<title>");
        try esc(out, n.tooltip);
        try out.writeAll("</title>");
    }
    try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)", .{ l, t, n.w, n.h });
    var first_style = true;
    for (st.keys[0..st.count]) |i| {
        if (i == 4) continue;
        const value = st.values[i];
        if (first_style) try out.writeByte(';');
        first_style = false;
        try out.print("{s}:{s};", .{ Style.properties[i], value });
    }
    try out.writeAll("\"/>");
    const first = t + n.title;
    const second = first + n.attr_h;
    if (n.h > n.title) {
        try coords(out, "<path class=\"pele-divider\" d=\"M#,#H#M#,#H#\" fill=\"none\" stroke=\"var(--_b)\"", .{ l, first, -l, l, second, -l });
        if (st.values[1].len > 0) try out.print(" style=\"stroke:{s}\"", .{st.values[1]});
        try out.writeAll("/>");
    }
    var y = t + 8;
    for (n.annotations.items) |label| {
        try coords(out, "<text class=\"pele-annotation\" x=\"0\" y=\"#\" text-anchor=\"middle\" font-size=\"13\"", .{y + 13.55});
        try out.writeAll(if (ink.len > 0) ink else " fill=\"var(--_m)\"");
        try out.writeByte('>');
        try esc(out, label);
        try out.writeAll("</text>");
        y += 18;
    }
    try out.writeAll("<text class=\"pele-label\" font-weight=\"var(--_hw)\"");
    try out.writeAll(ink);
    try st.text(out, false);
    try coords(out, " text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"0\" y=\"#\">", .{(y + first - 8) / 2 + 5.6});
    try esc(out, n.label);
    try out.writeAll("</tspan></text>");
    if (n.attrs.items.len + n.methods.items.len > 0) {
        try out.print("<g class=\"pele-members\" font-size=\"14\"{s}>", .{ink});
        for ([_]List(Member){ n.attrs, n.methods }, [_]S{ "attribute", "method" }, [_]f64{ first, second }) |list, kind, start| {
            var baseline = start + 21.4;
            for (list.items) |line| {
                try out.print("<text class=\"pele-member pele-{s}", .{kind});
                try out.writeAll(switch (line.mark) {
                    '$' => " pele-static\"",
                    '*' => " pele-abstract\" font-style=\"italic\"",
                    else => "\"",
                });
                try st.text(out, line.mark == '$');
                try coords(out, " x=\"#\" y=\"#\">", .{ l + 12, baseline });
                try esc(out, line.text);
                try out.writeAll("</text>");
                baseline += 21;
            }
        }
        try out.writeAll("</g>");
    }
    if (n.link.len > 0) try out.writeAll("</a>");
}

fn writeNode(g: *Model, n: Node, out: *Writer) !void {
    if (n.kind == .group) {
        const l = n.x - n.w / 2;
        const top = n.y - n.h / 2;
        const tx = if (n.h == 64) n.x else l + 14 + width(n.label, 16, 0) / 2;
        try out.writeAll("<g class=\"pele-cluster pele-namespace\" data-id=\"");
        try esc(out, n.id);
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/><text class=\"pele-cluster-label\" fill=\"var(--_m)\" x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ l, top, n.w, n.h, tx, top + 25.6 });
        try esc(out, n.label);
        try out.writeAll("</text></g>");
        return;
    }
    try out.writeAll("<g class=\"pele-node pele-");
    try out.writeAll(switch (n.kind) {
        .box => "class",
        .interface => "interface",
        .note => "note",
        .group => unreachable,
    });
    if (n.css.len > 0) {
        try out.writeByte(' ');
        try esc(out, n.css);
    }
    if (n.click) try out.writeAll(" clickable");
    try out.writeAll("\" data-id=\"");
    try esc(out, n.id);
    try coords(out, "\" transform=\"translate(#,#)\">", .{ n.x, n.y });
    if (n.kind == .box) try classBody(g, n, out) else {
        if (n.kind == .note) {
            const r = n.w / 2;
            const t = -n.h / 2;
            try coords(out, "<path d=\"M#,#H#L#,#V#H#Z\" fill=\"var(--_a)\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"/><path d=\"M#,#V#H#\" fill=\"none\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"/>", .{ -r, t, r - 8, r, t + 8, -t, -r, r - 8, t, t + 8, r });
        }
        try out.writeAll("<text class=\"pele-label\" font-size=\"14\"");
        const breaks = std.mem.countScalar(u8, n.label, '\n');
        if (breaks == 0) {
            try out.writeAll(" x=\"0\" y=\"4.9\" text-anchor=\"middle\">");
            try esc(out, n.label);
        } else {
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            var it = std.mem.splitScalar(u8, n.label, '\n');
            var y = 4.9 - num(breaks) * 9;
            while (it.next()) |line| {
                try coords(out, "<tspan x=\"0\" y=\"#\">", .{y});
                try esc(out, line);
                try out.writeAll("</tspan>");
                y += 18;
            }
        }
        try out.writeAll("</text>");
    }
    try out.writeAll("</g>");
}
const Point = struct {
    x: f64,
    y: f64,
    fn move(p: Point, delta: Point, dist: f64) Point {
        return .{ .x = p.x + delta.x * dist, .y = p.y + delta.y * dist };
    }
    fn opposite(p: Point) Point {
        return .{ .x = -p.x, .y = -p.y };
    }
};

fn marker(out: *Writer, m: Marker, p: Point, d: Point) !void {
    const x = p.x;
    const y = p.y;
    const dx = d.x;
    const dy = d.y;
    switch (m) {
        .none => {},
        .ring => try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"5\"/>", .{ x - dx * 5, y - dy * 5 }),
        .triangle, .arrow => {
            const b = p.move(d, if (m == .triangle) -12 else -8);
            const h: f64 = if (m == .triangle) 6 else 3.36;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\"", .{ x, y, b.x - dy * h, b.y + dx * h, b.x + dy * h, b.y - dx * h });
            try out.writeAll(if (m == .triangle) " stroke-linejoin=\"round\"/>" else " fill=\"var(--_l)\" stroke=\"none\"/>");
        },
        .diamond, .solid => {
            const b = p.move(d, -8);
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#L#,#Z\" stroke-linejoin=\"round\"", .{ x, y, b.x - dy * 5, b.y + dx * 5, x - dx * 16, y - dy * 16, b.x + dy * 5, b.y - dx * 5 });
            if (m == .solid) try out.writeAll(" fill=\"var(--_l)\"");
            try out.writeAll("/>");
        },
    }
}

fn cross(n: Node, side: bool) f64 {
    return if (side) n.y else n.x;
}
const Port = struct {
    end: *End,
    toward: f64,
    fn less(_: void, a: Port, b: Port) bool {
        return a.toward < b.toward;
    }
};

fn ports(g: *Model) !void {
    var list: List(Port) = .empty;
    for (g.nodes.items, 0..) |n, i| for ([_]bool{ false, true }) |start| {
        list.clearRetainingCapacity();
        for (g.edges.items) |*e| {
            const end = if (start) &e.from else &e.to;
            if (end.node != i or e.from.node == e.to.node) continue;
            const toward = if (e.label.len > 0) (if (g.side) e.y else e.x) else cross(g.nodes.items[if (start) e.to.node else e.from.node], g.side);
            end.after = if (g.side) toward > n.y else toward >= n.x;
            try list.append(g.a, .{ .end = end, .toward = toward });
        }
        if (list.items.len < 2) continue;
        std.mem.sort(Port, list.items, {}, Port.less);
        var total: f64 = 0;
        for (list.items, 0..) |item, j| {
            item.end.offset = total;
            if (j + 1 == list.items.len) break;
            const next = list.items[j + 1].end;
            total += if (g.side) @as(f64, 20) else 24;
            if (item.end.card.len > 0 and item.end.after) total += if (g.side) @as(f64, 24) else width(item.end.card, 13, 0);
            if (next.card.len > 0 and !next.after) total += if (g.side) @as(f64, 24) else width(next.card, 13, 0);
        }
        const scale = std.math.clamp(((if (g.side) n.h else n.w) - 24) / total, 0, 1);
        for (list.items) |item| item.end.offset = (item.end.offset - total / 2) * scale;
    };
}

fn endpoint(g: *Model, e: Edge, start: bool) Point {
    const end = if (start) e.from else e.to;
    const n = g.nodes.items[end.node];
    const sign: f64 = if (start != g.reverse) 1 else -1;
    if (e.from.node == e.to.node) {
        const spread = @min(n.h / 2 - 4, 8 + num(e.loop) * 6);
        return .{ .x = n.x + n.w / 2, .y = n.y + if (start) -spread else spread };
    }
    return if (g.side) .{ .x = n.x + sign * n.w / 2, .y = n.y + end.offset } else .{ .x = n.x + end.offset, .y = n.y + sign * n.h / 2 };
}

fn cardPosition(g: *Model, e: Edge, start: bool) Point {
    const end = if (start) e.from else e.to;
    var p = endpoint(g, e, start);
    const half = width(end.card, 13, 0) / 2;
    const sign: f64 = if (start != g.reverse) 1 else -1;
    if (e.from.node == e.to.node) {
        p.x += 5 + half;
        p.y += if (start) @as(f64, -16) else 16;
    } else if (g.side) {
        p.x += sign * (5 + half);
        p.y += if (end.after) @as(f64, 16) else -16;
    } else {
        p.x += if (end.after) 9 + half else -9 - half;
        p.y += sign * 12;
    }
    return p;
}

fn card(out: *Writer, g: *Model, e: Edge, start: bool) !void {
    const end = if (start) e.from else e.to;
    if (end.card.len == 0) return;
    const p = cardPosition(g, e, start);
    try coords(out, "<text class=\"pele-cardinality\" x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ p.x, p.y + 4.55 });
    try esc(out, end.card);
    try out.writeAll("</text>");
}

fn lead(end: End, reach: f64, side: bool) f64 {
    const dist = end.marker.distance();
    if (end.card.len > 0) {
        const length = @min(if (side) width(end.card, 13, 0) + 10 else 24, reach * 0.35);
        if (length >= 4) return length;
    }
    const extra = @min(6, (reach - dist) / 4);
    return if (dist > 0 and extra >= 1) dist + extra else dist;
}

fn lineTo(out: *Writer, p: Point, q: Point) !void {
    if (@abs(p.x - q.x) > 0.01 or @abs(p.y - q.y) > 0.01) try coords(out, "L#,#", .{ q.x, q.y });
}

fn edgeSvg(g: *Model, e: Edge, out: *Writer) !void {
    try out.writeAll(if (e.note) "<g class=\"pele-edge pele-note-edge\" data-id=\"" else "<g class=\"pele-edge pele-relation\" data-id=\"");
    try esc(out, e.id);
    const a = endpoint(g, e, true);
    const b = endpoint(g, e, false);
    const loop = e.from.node == e.to.node;
    const sign: f64 = if (g.reverse) -1 else 1;
    const d: Point = if (loop) .{ .x = 1, .y = 0 } else if (g.side) .{ .x = sign, .y = 0 } else .{ .x = 0, .y = sign };
    const start = a.move(d, e.from.marker.distance());
    const end = b.move(d, if (loop) e.to.marker.distance() else -e.to.marker.distance());
    try coords(out, "\"><path d=\"M#,#", .{ start.x, start.y });
    if (loop) {
        const reach = 26 + 8 * num(e.loop);
        try coords(out, "C#,# #,# #,#", .{ start.x + reach, start.y, end.x + reach, end.y, end.x, end.y });
    } else {
        const delta = if (g.side) b.y - a.y else b.x - a.x;
        if (@abs(delta) < 0.01) {
            // When the cardinality leaves less room than a marker needs,
            // the reference keeps the short return segment at the marker.
            if (e.depth > 0) {
                const label = if (g.side) e.x else e.y;
                const first = if (g.side) a.x else a.y;
                const last = if (g.side) b.x else b.y;
                const u = lead(e.from, @abs(first - label) - e.depth / 2, g.side);
                const v = lead(e.to, @abs(last - label) - e.depth / 2, g.side);
                if (u < e.from.marker.distance()) try lineTo(out, start, a.move(d, u));
                if (v < e.to.marker.distance()) try lineTo(out, start, b.move(d, -v));
            }
            try lineTo(out, start, end);
        } else {
            const label = if (g.side) e.x else e.y;
            const first = if (g.side) a.x else a.y;
            const last = if (g.side) b.x else b.y;
            const span1 = if (e.depth > 0) @abs(first - label) - e.depth / 2 else @abs(last - first);
            const span2 = if (e.depth > 0) @abs(last - label) - e.depth / 2 else @abs(last - first);
            const from = g.nodes.items[e.from.node];
            const to = g.nodes.items[e.to.node];
            const out_group = from.parent != root and child(g.nodes.items, e.to.node, from.parent) == null;
            const in_group = to.parent != root and child(g.nodes.items, e.from.node, to.parent) == null;
            const bend_end = e.depth > 0 and @abs((if (g.side) e.y else e.x) - (if (g.side) a.y else a.x)) < 0.01;
            const u = if (bend_end) @abs(last - first) - span2 else if (out_group) 40 else lead(e.from, span1, g.side);
            const v = if (e.depth > 0 and !bend_end) @abs(last - first) - span1 else if (in_group) 60 else lead(e.to, span2, g.side);
            const p = a.move(d, u);
            const q = b.move(d, -v);
            try lineTo(out, start, p);
            const along = @abs(if (g.side) q.x - p.x else q.y - p.y);
            const k = along * std.math.clamp(4 * along / @abs(delta), 0.25, 0.5);
            const c1 = p.move(d, k);
            const c2 = q.move(d, -k);
            try coords(out, "C#,# #,# #,#", .{ c1.x, c1.y, c2.x, c2.y, q.x, q.y });
            const tip = lead(e.to, span2, g.side);
            if (v > tip and tip < e.to.marker.distance()) try lineTo(out, q, b.move(d, -tip));
            try lineTo(out, q, end);
        }
    }
    try out.writeAll(if (e.note) "\" stroke-dasharray=\"2 4\"/>" else if (e.dashed) "\" stroke-dasharray=\"6 4\"/>" else "\"/>");
    try marker(out, e.from.marker, a, d.opposite());
    try marker(out, e.to.marker, b, if (loop) d.opposite() else d);
    try out.writeAll("</g>");
}
const api = @import("root.zig");
pub fn render(temp: Alloc, source: S, out: *Writer) !api.Metadata {
    var g = Model{ .a = temp };
    try parse(&g, source);
    var size = try layout(&g);
    try ports(&g);
    var left: f64 = 0;
    var top: f64 = 0;
    for (g.edges.items) |e| for ([_]bool{ true, false }) |start| {
        const end = if (start) e.from else e.to;
        if (end.card.len == 0) continue;
        const half = width(end.card, 13, 0) / 2;
        const pos = cardPosition(&g, e, start);
        left = @min(left, pos.x - 8 - half);
        top = @min(top, pos.y - 8 - 9);
        size.w = @max(size.w, pos.x - 8 + half);
        size.h = @max(size.h, pos.y - 8 + 9);
    };
    size.w -= left;
    size.h -= top;
    for (g.nodes.items) |*n| {
        n.x -= left;
        n.y -= top;
    }
    for (g.edges.items) |*e| {
        e.x -= left;
        e.y -= top;
    }
    const title = g.title.len > 0;
    const w = @ceil(size.w + 16);
    const full = if (title) @max(w, @ceil(width(g.title, 16, 1) + 16)) else w;
    const h = @ceil(size.h + 16) + if (title) @as(f64, 36) else 0;
    var groups = false;
    var heading = false;
    var labels = false;
    var cards = false;
    var links: List(api.Link) = .empty;
    for (g.nodes.items) |n| {
        groups = groups or n.kind == .group;
        heading = heading or n.kind == .box;
        if (n.link.len > 0) try links.append(temp, .{ .id = n.id, .href = n.link, .internal = false });
    }
    for (g.edges.items) |e| {
        labels = labels or e.label.len > 0;
        cards = cards or e.from.card.len + e.to.card.len != 0;
    }
    try svg.begin(out, "class", full, h, .{ .radius = heading or groups, .title = title, .heading = heading });
    if (title) {
        try coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{full / 2});
        try esc(out, g.title);
        try coords(out, "</tspan></text><g transform=\"translate(#,36)\">", .{(full - w) / 2});
    }
    if (groups) {
        try out.writeAll("<g class=\"pele-clusters\">");
        for (g.nodes.items) |n| if (n.kind == .group and !n.hidden) {
            try writeNode(&g, n, out);
        };
        try out.writeAll("</g>");
    }
    if (g.edges.items.len > 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (g.edges.items) |e| try edgeSvg(&g, e, out);
        try out.writeAll("</g>");
    }
    if (labels) {
        try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        for (g.edges.items) |e| {
            if (e.label.len == 0) continue;
            const box = e.labelWidth() - 4;
            try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
            try esc(out, e.id);
            try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ e.x - box / 2, e.y - 10.5, box, e.x, e.y + 4.9 });
            try esc(out, e.label);
            try out.writeAll("</text></g>");
        }
        try out.writeAll("</g>");
    }
    if (cards) {
        try out.writeAll("<g class=\"pele-cardinalities\" font-size=\"13\" fill=\"var(--_m)\">");
        for (g.edges.items) |e| {
            try card(out, &g, e, true);
            try card(out, &g, e, false);
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("<g class=\"pele-nodes\">");
    for ([_]Kind{ .box, .note, .interface }) |kind| for (g.nodes.items) |n| {
        if (n.kind == kind) try writeNode(&g, n, out);
    };
    try out.writeAll("</g>");
    if (title) try out.writeAll("</g>");
    try out.writeAll("</svg>");
    return .{ .type = "class", .mermaidType = "classDiagram", .width = full, .height = h, .links = links.items };
}

test "class members preserve section order, generic types, classifiers and escaped labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    const result = try render(arena.allocator(),
        \\classDiagram-v2
        \\class Box~T~ {
        \\  +read( T key ) List~int~*
        \\  -x < y & z$
        \\}
    , &out);
    try std.testing.expectEqualStrings("classDiagram", result.mermaidType);
    try std.testing.expectEqual(122, result.height);
    const bytes = out.buffered();
    try std.testing.expect(find(bytes, "Box&lt;T&gt;") != null);
    const attr = find(bytes, "-x &lt; y &amp; z") orelse return error.MissingAttribute;
    const method = find(bytes, "+read(T key) : List&lt;int&gt;") orelse return error.MissingMethod;
    try std.testing.expect(attr < method);
    try std.testing.expect(find(bytes, "pele-static\" style=\"text-decoration:underline") != null);
    try std.testing.expect(find(bytes, "pele-abstract\" font-style=\"italic") != null);
}

test "class branching relations have distinct ports and trimmed arrows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    const result = try render(arena.allocator(), "classDiagram\nA --> B\nA --> C", &out);
    try std.testing.expectEqual(184, result.width);
    try std.testing.expectEqual(192, result.height);
    try std.testing.expect(find(out.buffered(), "M80,68C80,89.5 40,89.5 40,111L40,117") != null);
    try std.testing.expect(find(out.buffered(), "M104,68C104,89.5 144,89.5 144,111L144,117") != null);
}

test "class links correspond to escaped SVG anchors in declaration order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    const result = try render(arena.allocator(),
        \\classDiagram
        \\class Server
        \\class Docs
        \\link Docs "#start"
        \\click Server href "https://example.org" "Docs & API"
    , &out);
    try std.testing.expectEqual(2, result.links.len);
    try std.testing.expectEqualStrings("Server", result.links[0].id);
    try std.testing.expectEqualStrings("https://example.org/", result.links[0].href);
    try std.testing.expectEqualStrings("#start", result.links[1].href);
    try std.testing.expect(find(out.buffered(), "<title>Docs &amp; API</title>") != null);
}

test "class malformed input, oversized expansion and writer failures propagate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [1024]u8 = undefined;
    var out = Writer.fixed(&buf);
    var deep: Writer.Allocating = .init(arena.allocator());
    try deep.writer.writeAll("classDiagram\n");
    for (0..26) |_| try deep.writer.writeAll("namespace A {\n");
    for (0..26) |_| try deep.writer.writeAll("}\n");
    var many: Writer.Allocating = .init(arena.allocator());
    try many.writer.writeAll("classDiagram\n");
    for (0..1025) |_| try many.writer.writeAll("A --> B\n");
    for ([_]S{ "classDiagram\nclass A {", "classDiagram\nA -->", "classDiagram\nclass `unclosed", "classDiagram\nnamespace A {\nclass B", "classDiagram\nclass A\nlink A \"javascript:bad\"", deep.written(), many.written() }) |source| {
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &out));
    }
    var tiny = Writer.fixed(buf[0..1]);
    try std.testing.expectError(error.WriteFailed, render(arena.allocator(), "classDiagram\nclass Box", &tiny));
}
