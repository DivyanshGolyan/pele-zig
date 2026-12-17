const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const metric = @import("metrics.zig").width;
const Writer = std.Io.Writer;
const Alloc = std.mem.Allocator;
const Str = []const u8;
const bad = error.UnsupportedSyntax;
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

fn starts(a: Str, b: Str) bool {
    return std.mem.startsWith(u8, a, b);
}

fn trim(a: Str) Str {
    return std.mem.trim(u8, a, " \t\r;");
}

fn num(i: usize) f64 {
    return @floatFromInt(i);
}

fn split(s: Str, sep: Str) ?[2]Str {
    const i = std.mem.find(u8, s, sep) orelse return null;
    return .{ trim(s[0..i]), trim(s[i + sep.len ..]) };
}
const Label = struct {
    lines: std.ArrayList(Str) = .empty,
    w: f64 = 0,
    h: f64 = 0,
    size: f64 = 16,
    style: u8 = 0,
    fn make(a: Alloc, s: Str, size: f64, style: u8, limit: f64) !Label {
        var l = Label{ .size = size, .style = style };
        if (s.len == 0) return l;
        var lines = std.mem.splitScalar(u8, s, '\n');
        while (lines.next()) |raw| {
            const line = trim(raw);
            var words = std.mem.tokenizeAny(u8, line, " \t");
            var first: usize = 0;
            var width: f64 = 0;
            while (words.next()) |word| {
                const w = metric(word, size, style);
                const next = width + metric(" ", size, style) + w;
                if (width == 0) width = w else if (next <= limit) width = next else {
                    const at = @intFromPtr(word.ptr) - @intFromPtr(line.ptr);
                    try l.lines.append(a, trim(line[first..at]));
                    l.w = @max(l.w, width);
                    width = w;
                    first = at;
                }
            }
            try l.lines.append(a, line[first..]);
            l.w = @max(l.w, width);
        }
        l.h = if (l.lines.items.len == 1) size * 1.5 else num(l.lines.items.len) * @round(size * 1.3);
        return l;
    }

    fn draw(l: Label, out: *Writer, x: f64, y: f64, attrs: Str) !void {
        if (l.h == 0) return;
        try out.writeAll("<text");
        try out.writeAll(attrs);
        if (l.style == 0 and l.lines.items.len == 1) {
            try coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + l.size * 0.35 });
            try svg.escape(out, l.lines.items[0]);
        } else {
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            for (l.lines.items, 0..) |line, i| {
                try coords(out, "<tspan x=\"#\" y=\"#\">", .{ x, y + l.size * 0.35 + (num(i) - (num(l.lines.items.len) - 1) / 2) * @round(l.size * 1.3) });
                try svg.escape(out, line);
                try out.writeAll("</tspan>");
            }
        }
        try out.writeAll("</text>");
    }
};

const Kind = enum { root, state, start, end, choice, fork, join, group, region, note };

const Dir = enum {
    TB,
    BT,
    LR,
    RL,
    fn side(d: Dir) bool {
        return d == .LR or d == .RL;
    }

    fn sign(d: Dir) f64 {
        return if (d == .RL or d == .BT) -1 else 1;
    }
};

const Node = struct {
    id: Str,
    parent: ?*Node = null,
    kind: Kind = .state,
    dir: Dir = .TB,
    raw: Str = "",
    label: Label = .{},
    desc: std.ArrayList(Label) = .empty,
    classes: std.ArrayList(Str) = .empty,
    shape: Str = "",
    attrs: Str = "",
    style: u8 = 0,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    left: f64 = 0,
    right: f64 = 0,
    note_extent: f64 = 0,
    rank: usize = 0,
    depth: usize = 0,
    seq: usize = 65535,
    owner: ?*Node = null,
    noteLeft: bool = false,
    seen: bool = false,
    fn cross(n: *Node) f64 {
        return if (n.parent.?.dir.side()) n.h else n.w;
    }

    fn along(n: *Node) f64 {
        return if (n.parent.?.dir.side()) n.w else n.h;
    }

    fn center(n: *Node) f64 {
        return if (n.parent.?.dir.side()) n.y else n.x;
    }

    fn axis(n: *Node) f64 {
        return if (n.parent.?.dir.side()) n.x else n.y;
    }

    fn place(n: *Node, c: f64, t: f64) void {
        if (n.parent.?.dir.side()) {
            n.x = t;
            n.y = c;
        } else {
            n.x = c;
            n.y = t;
        }
    }

    fn before(_: void, a: *Node, b: *Node) bool {
        if ((a.kind == .start) != (b.kind == .start)) return a.kind == .start;
        return a.seq < b.seq;
    }
};

const Edge = struct {
    src: *Node,
    dst: *Node,
    id: Str,
    label: Label = .{},
    note: bool = false,
    back: bool = false,
    lx: f64 = 0,
    ly: f64 = 0,
    lane: ?f64 = null,
    aligned_port: ?f64 = null,
    near: f64 = 0,
    far: f64 = 0,
    fn low(e: Edge) *Node {
        return if (e.back) e.dst else e.src;
    }

    fn high(e: Edge) *Node {
        return if (e.back) e.src else e.dst;
    }
};
fn linear(channel: f64) f64 {
    return if (channel <= 0.04045) channel / 12.92 else std.math.pow(f64, (channel + 0.055) / 1.055, 2.4);
}

fn lightFill(value: Str) !?bool {
    if (eq(value, "none") or eq(value, "transparent")) return null;
    if (starts(value, "#")) {
        if (value.len != 4 and value.len != 7) return bad;
        const digits = (value.len - 1) / 3;
        var luminance: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
            const c = std.fmt.parseInt(u8, value[1 + i * digits ..][0..digits], 16) catch return bad;
            luminance += weight * linear(num(c) / (if (digits == 1) @as(f64, 15) else 255));
        }
        return luminance >= @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05;
    }
    for ([_]Str{ "black", "green", "darkgreen", "blue", "navy", "teal", "purple", "brown", "indigo", "maroon", "darkblue", "darkred", "olive" }) |color| if (std.ascii.eqlIgnoreCase(color, value)) return false;
    for ([_]Str{ "white", "red", "yellow", "pink", "lime", "gray", "grey", "orange", "cyan", "gold", "silver", "lightblue", "lightgreen", "magenta" }) |color| if (std.ascii.eqlIgnoreCase(color, value)) return true;
    return bad;
}
const Graph = struct {
    a: Alloc,
    nodes: std.ArrayList(*Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    defs: std.StringHashMapUnmanaged(Str) = .empty,
    title: Str = "",
    acc: Str = "",
    descr: Str = "",
    bold: bool = false,
    seq: usize = 0,
    fn get(g: *Graph, p: *Node, id: Str) !*Node {
        if (id.len == 0 or id.len > 256 or eq(id, "root") or std.mem.findAny(u8, id, " \t{}<>:\"") != null) return bad;
        for (g.nodes.items) |n| if (eq(id, n.id)) {
            if (p.kind != .root) n.parent = p;
            return n;
        };
        if (g.nodes.items.len >= 512) return bad;
        const n = try g.a.create(Node);
        n.* = .{ .id = id, .parent = p };
        try g.nodes.append(g.a, n);
        return n;
    }

    fn ref(g: *Graph, p: *Node, s: Str, initial: bool) !*Node {
        if (eq(s, "[*]")) {
            const n = try g.get(p, try std.fmt.allocPrint(g.a, "{s}_{s}", .{ p.id, if (initial) @as(Str, "start") else "end" }));
            n.kind = if (initial) .start else .end;
            return n;
        }
        if (split(s, ":::")) |pair| {
            const n = try g.get(p, pair[0]);
            try n.classes.append(g.a, pair[1]);
            return n;
        }
        return g.get(p, s);
    }

    fn region(g: *Graph, p: *Node, i: usize) !*Node {
        const n = try g.get(p, try std.fmt.allocPrint(g.a, "divider-id-{d}", .{i}));
        n.kind = .region;
        return n;
    }

    fn parse(g: *Graph, root: *Node, source: Str) !void {
        var p = root;
        var header = false;
        var front = false;
        var div: usize = 0;
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |raw| {
            const line = trim(if (split(raw, "%%")) |pair| pair[0] else raw);
            if (line.len == 0) continue;
            if (!header) {
                if (eq(line, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    if (starts(line, "title:")) g.title = trim(line[6..]) else if (!eq(line, "config:") and !eq(line, "theme: default") and !eq(line, "look: classic") and !eq(line, "layout: dagre")) return bad;
                    continue;
                }
                if (!eq(line, "stateDiagram") and !eq(line, "stateDiagram-v2")) return bad;
                header = true;
                continue;
            }
            if (eq(line, "stateDiagram") or eq(line, "stateDiagram-v2")) return bad;
            if (starts(line, "direction ")) {
                p.dir = std.meta.stringToEnum(Dir, trim(line[10..])) orelse return bad;
                continue;
            }
            if (starts(line, "accTitle:")) {
                g.acc = trim(line[9..]);
                continue;
            }
            if (starts(line, "accDescr:")) {
                g.descr = trim(line[9..]);
                continue;
            }
            if (starts(line, "classDef ")) {
                const pair = split(trim(line[9..]), " ") orelse return bad;
                try g.defs.put(g.a, pair[0], pair[1]);
                continue;
            }
            if (starts(line, "class ")) {
                const i = std.mem.findScalarLast(u8, line, ' ') orelse return bad;
                if (i <= 6) return bad;
                var ids = std.mem.splitScalar(u8, line[6..i], ',');
                while (ids.next()) |id| for (g.nodes.items) |n| {
                    if (eq(n.id, trim(id))) try n.classes.append(g.a, line[i + 1 ..]);
                };
                continue;
            }
            if (eq(line, "}")) {
                if (p.kind == .region) p = p.parent.?;
                p = p.parent orelse return bad;
                continue;
            }
            if (eq(line, "--")) {
                if (p.kind == .region) p = p.parent.? else {
                    div += 1;
                    const first = try g.region(p, div);
                    for (g.nodes.items) |n| {
                        if (n != first and n.parent == p) {
                            n.parent = first;
                            if (n.kind == .start or n.kind == .end) n.id = try std.fmt.allocPrint(g.a, "{s}_{s}", .{ first.id, if (n.kind == .start) @as(Str, "start") else "end" });
                        }
                    }
                }
                div += 1;
                p = try g.region(p, div);
                continue;
            }
            if (g.edges.items.len >= 1024) return bad;
            if (starts(line, "note ")) {
                const left = starts(line, "note left of ");
                if (!left and !starts(line, "note right of ")) return bad;
                const rest = trim(line[if (left) @as(usize, 13) else 14..]);
                const pair = split(rest, ":");
                const owner = try g.get(p, if (pair) |v| v[0] else rest);
                const note = try g.get(p, try std.fmt.allocPrint(g.a, "{s}----note-{d}", .{ owner.id, g.edges.items.len }));
                note.kind = .note;
                note.owner = owner;
                note.noteLeft = left;
                if (pair) |v| note.raw = v[1] else {
                    var buf = Writer.Allocating.init(g.a);
                    while (lines.next()) |s| {
                        if (eq(trim(s), "end note")) break;
                        if (buf.written().len > 0) try buf.writer.writeByte('\n');
                        try buf.writer.writeAll(trim(s));
                    } else return bad;
                    note.raw = buf.written();
                }
                const src = if (left) note else owner;
                const dst = if (left) owner else note;
                try g.edges.append(g.a, .{ .src = src, .dst = dst, .id = try std.fmt.allocPrint(g.a, "{s}-{s}", .{ src.id, dst.id }), .note = true });
                continue;
            }
            if (starts(line, "state ")) {
                var rest = trim(line[6..]);
                if (rest.len == 0) return bad;
                const group = rest[rest.len - 1] == '{';
                if (group) rest = trim(rest[0 .. rest.len - 1]);
                var label: Str = "";
                if (starts(rest, "\"")) {
                    const pair = split(rest[1..], "\" as ") orelse return bad;
                    label = pair[0];
                    rest = pair[1];
                }
                const tag = split(rest, "<<");
                const n = try g.ref(p, if (tag) |t| t[0] else rest, false);
                if (label.len > 0) n.raw = label;
                if (tag) |t| {
                    n.kind = if (eq(t[1], "choice>>")) .choice else if (eq(t[1], "fork>>")) .fork else if (eq(t[1], "join>>")) .join else return bad;
                }
                if (group) {
                    if (n.kind != .state) return bad;
                    n.kind = .group;
                    p = n;
                }
                continue;
            }
            if (split(line, "-->")) |ends| {
                const at = std.mem.find(u8, ends[1], ":::");
                const cut = std.mem.findScalarPos(u8, ends[1], if (at) |i| i + 3 else 0, ':');
                const src = try g.ref(p, ends[0], true);
                const dst = try g.ref(p, trim(ends[1][0 .. cut orelse ends[1].len]), false);
                for ([_]*Node{ src, dst }) |n| {
                    if (n.seq == 65535) {
                        n.seq = g.seq;
                        g.seq += 1;
                    }
                }
                const label = if (cut) |i| trim(ends[1][i + 1 ..]) else "";
                try g.edges.append(g.a, .{
                    .src = src,
                    .dst = dst,
                    .id = try std.fmt.allocPrint(g.a, "edge{d}", .{g.edges.items.len}),
                    .label = try Label.make(g.a, label, 14, 0, 200),
                });
                continue;
            }
            if (std.mem.find(u8, line, ":::") != null) {
                _ = try g.ref(p, line, false);
                continue;
            }
            if (split(line, ":")) |pair| {
                const n = try g.get(p, pair[0]);
                if (n.raw.len == 0) n.raw = pair[1] else try n.desc.append(g.a, try Label.make(g.a, pair[1], 14, 0, 200));
            } else _ = try g.ref(p, line, false);
        }
        if (p != root) {
            diag.syntax(null, "Expecting 'STRUCT_STOP', 'NL', 'ID', 'HIDE_EMPTY', 'scale', 'COMPOSIT_STATE', 'STATE_DESCR', 'FORK', 'JOIN', 'CHOICE', 'CONCURRENT', 'note', 'acc_title', 'acc_descr', 'acc_descr_multiline_value', 'CLICK', 'classDef', 'style', 'class', 'direction_tb', 'direction_bt', 'direction_rl', 'direction_lr', 'EDGE_STATE', got '$end'");
            return bad;
        }
        if (!header) return bad;
    }

    fn styleNode(g: *Graph, n: *Node) !void {
        var shape = Writer.Allocating.init(g.a);
        var text = Writer.Allocating.init(g.a);
        var light: ?bool = null;
        var colored = false;
        for (n.classes.items) |class| {
            if (n.classes.items.len > 32 or class.len > 128) return bad;
            for (class) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return bad;
            const definition = g.defs.get(class) orelse continue;
            if (definition.len + shape.written().len + text.written().len > 4096) return bad;
            var props = std.mem.splitScalar(u8, definition, ',');
            while (props.next()) |prop| {
                const pair = split(prop, ":") orelse return bad;
                const k = pair[0];
                const v = pair[1];
                for (v) |c| if (!std.ascii.isAlphanumeric(c) and c != '#' and c != '.' and c != '-') return bad;
                if (eq(k, "fill") or eq(k, "stroke") or eq(k, "stroke-width")) {
                    try shape.writer.print("{s}:{s};", .{ k, v });
                    if (eq(k, "fill")) light = try lightFill(v);
                } else if (eq(k, "color")) {
                    colored = true;
                    try text.writer.print("fill:{s};", .{v});
                } else if (eq(k, "font-weight") or eq(k, "font-style")) {
                    if (eq(v, "bold")) {
                        n.style |= 1;
                        g.bold = true;
                    }
                    if (eq(v, "italic")) n.style |= 2;
                    try text.writer.print("{s}:{s};", .{ k, v });
                } else return bad;
            }
        }
        if (shape.written().len > 0) n.shape = try std.fmt.allocPrint(g.a, " style=\"{s}\"", .{shape.written()});
        var attrs = Writer.Allocating.init(g.a);
        try attrs.writer.writeAll(if (n.kind == .group) " class=\"pele-cluster-label\"" else " class=\"pele-label\"");
        if (light != null and !colored) try attrs.writer.writeAll(if (light.?) " fill=\"var(--pele-fg-on-light,#1f1f1f)\"" else " fill=\"var(--pele-fg-on-dark,#fff)\"");
        if (text.written().len > 0) try attrs.writer.print(" style=\"{s}\"", .{text.written()});
        if (n.style & 1 != 0) try attrs.writer.writeAll(" font-weight=\"var(--_w)\"");
        if (n.style & 2 != 0) try attrs.writer.writeAll(" font-style=\"italic\"");
        n.attrs = attrs.written();
    }

    fn measure(g: *Graph, n: *Node) !void {
        try g.styleNode(n);
        const note = n.kind == .note;
        n.label = try Label.make(g.a, if (n.raw.len > 0) n.raw else n.id, if (note) 14 else 16, n.style, if (note) 320 else if (n.kind == .group) 4000 else 200);
        switch (n.kind) {
            .state => {
                n.w = @max(n.label.w + 32, 56);
                n.h = n.label.h + 20;
                if (n.desc.items.len > 0) n.h += 14;
                for (n.desc.items) |l| {
                    n.h += l.h;
                    n.w = @max(n.w, l.w + 32);
                }
            },
            .start, .end, .choice => {
                n.w = if (n.kind == .start) 14 else if (n.kind == .end) 18 else 30;
                n.h = n.w;
            },
            .fork, .join => {
                var incoming: usize = 0;
                var outgoing: usize = 0;
                for (g.edges.items) |e| {
                    if (e.src == n) outgoing += 1;
                    if (e.dst == n) incoming += 1;
                }
                const len = std.math.clamp(40 * num(@max(incoming, outgoing)) + 16, 72, 320);
                n.w = if (n.parent.?.dir.side()) 8 else len;
                n.h = if (n.w == 8) len else 8;
            },
            .note => {
                n.w = n.label.w + 24;
                n.h = n.label.h + 16;
            },
            else => {},
        }
    }

    fn visit(g: *Graph, n: *Node, active: *std.AutoHashMapUnmanaged(*Node, void)) !void {
        n.seen = true;
        try active.put(g.a, n, {});
        for (g.edges.items) |*e| {
            if (e.note or e.src != n or e.src == e.dst) continue;
            if (active.contains(e.dst)) e.back = true else if (!e.dst.seen) try g.visit(e.dst, active);
        }
        _ = active.remove(n);
    }
    const Row = struct { size: f64 = 0, gap: f64 = 0, at: f64 = 0, span: f64 = 0, count: usize = 0, offset: f64 = 0 };
    fn arrange(g: *Graph, p: *Node) !void {
        var kids: std.ArrayList(*Node) = .empty;
        for (g.nodes.items) |n| {
            if (n.parent == p and n.kind != .note) try kids.append(g.a, n);
        }
        std.mem.sort(*Node, kids.items, {}, Node.before);
        var edges: std.ArrayList(*Edge) = .empty;
        var active: std.AutoHashMapUnmanaged(*Node, void) = .empty;
        for (kids.items) |n| if (!n.seen) try g.visit(n, &active);
        for (g.edges.items) |*e| {
            if (e.src.parent != p) continue;
            if (e.note) {
                const note = if (e.src.kind == .note) e.src else e.dst;
                const owner = note.owner orelse return bad;
                if (owner.kind == .note or owner.parent != p) return bad;
                const extra = if (note.noteLeft) &owner.left else &owner.right;
                if (extra.* != 0) return bad;
                extra.* = note.cross() + 44;
                owner.note_extent = @max(owner.note_extent, note.along());
                continue;
            }
            if (e.src == e.dst) {
                const room = 26 + if (p.dir.side()) e.label.h + 1 else if (e.label.w > 0) e.label.w + 12 else 0;
                if (e.src.left != 0 or e.src.right != 0) return bad;
                e.src.left = room;
                e.src.right = room;
                continue;
            }
            try edges.append(g.a, e);
        }
        var max: usize = 0;
        for (0..kids.items.len) |_| {
            var moved = false;
            for (edges.items) |e| {
                if (e.high().rank <= e.low().rank) {
                    e.high().rank = e.low().rank + 1;
                    max = @max(max, e.high().rank);
                    moved = true;
                }
            }
            if (!moved) break;
        }
        if (max >= kids.items.len and kids.items.len > 0) return bad;
        const rows = try g.a.alloc(Row, max + 1);
        @memset(rows, .{});
        for (kids.items) |n| {
            const r = &rows[n.rank];
            r.size = @max(r.size, n.along(), n.note_extent);
            if (r.count != 0) r.span += 40;
            n.place(r.span + n.left + n.cross() / 2, 0);
            r.span += n.left + n.cross() + n.right;
            r.count += 1;
        }
        // Center the adjacent ranks on the outer child centers, even if the children differ in width.
        for (rows, 0..) |*r, i| {
            r.offset = -r.span / 2;
            if (r.count < 2) continue;
            var first: f64 = r.span;
            var last: f64 = 0;
            for (kids.items) |n| {
                if (n.rank == i) {
                    first = @min(first, n.center());
                    last = @max(last, n.center());
                }
            }
            r.offset = -(first + last) / 2;
        }
        var min: f64 = 0;
        var high: f64 = 0;
        for (edges.items) |e| {
            const lo = e.low().rank;
            const hi = e.high().rank;
            const label = if (e.label.w == 0) 0 else if (p.dir.side()) e.label.h + 4 else e.label.w + 12;
            if (hi == lo + 1) {
                if (label > 0) rows[lo].gap = @max(rows[lo].gap, if (p.dir.side()) e.label.w + 12 else e.label.h + 4);
                continue;
            }
            var span: f64 = 0;
            for (rows[lo + 1 .. hi]) |r| span = @max(span, r.span);
            const distance = span / 2 + 28 + label / 2;
            const direction: f64 = if (e.back or e.dst.seq > e.src.seq + 1) 1 else -1;
            const offset = -direction * distance / 2;
            for (rows[lo + 1 .. hi]) |*r| r.offset += offset;
            e.lane = direction * distance / 2;
            // When a bypass shares its source with a pair of opposite transitions,
            // allow space for the extra port on the side facing the pair.
            var pairs: usize = 0;
            for (edges.items) |other| {
                if (other.low() == e.low() and other.high().rank == lo + 1) pairs += 1;
            }
            if (pairs > 1 and e.low().kind == .state) {
                const half = (e.low().cross() - 24) / 2;
                const offset_high = half / 2 - 2.5;
                var free: f64 = 0;
                for (edges.items) |other| {
                    if (other.low() == e.low() and other.high().rank == lo + 1) free = @max(0, (other.high().cross() - 24) / 2 - 16);
                }
                const offset_low = @max(offset_high, distance / 2 - half - free);
                for (rows[0 .. lo + 1]) |*r| {
                    if (r.count == 1) r.offset -= direction * offset_low;
                }
                rows[hi].offset -= direction * (offset_high - 4);
            }
            min = @min(min, e.lane.? - label / 2);
            high = @max(high, e.lane.? + label / 2);
        }
        var total: f64 = 0;
        for (rows, 0..) |*r, i| {
            if (i != 0) total += 44 + rows[i - 1].gap;
            r.at = total + r.size / 2;
            total += r.size;
        }
        for (kids.items) |n| {
            const r = rows[n.rank];
            var shift = r.offset;
            if (r.count == 1 and (n.left != 0 or n.right != 0)) shift = -n.center();
            n.place(n.center() + shift, if (p.dir.sign() > 0) r.at else total - r.at);
            min = @min(min, n.center() - n.cross() / 2 - n.left);
            high = @max(high, n.center() + n.cross() / 2 + n.right);
        }
        for (edges.items) |e| {
            const lo = e.low().rank;
            const hi = e.high().rank;
            const l = e.label;
            if (hi > lo + 1) {
                e.near = rows[lo + 1].at - rows[lo + 1].size / 2;
                e.far = rows[hi - 1].at + rows[hi - 1].size / 2;
                if (p.dir.sign() < 0) {
                    e.near = total - e.near;
                    e.far = total - e.far;
                }
                e.lx = e.lane.?;
                e.ly = (e.near + e.far) / 2;
                continue;
            }
            if (l.w == 0) continue;
            const breadth = if (p.dir.side()) l.h + 4 else l.w + 12;
            var lane = if (rows[lo].count > rows[hi].count) e.low().center() else e.high().center();
            var same: usize = 0;
            for (edges.items) |other| {
                if (other.low() == e.low() and other.high() == e.high()) {
                    same += 1;
                }
            }
            if (same > 1) {
                var total_distance: f64 = 0;
                var before: f64 = 0;
                var previous: ?f64 = null;
                for (edges.items) |other| {
                    if (other.low() != e.low() or other.high() != e.high()) continue;
                    const width = if (other.label.w == 0) 0 else if (p.dir.side()) other.label.h + 4 else other.label.w + 12;
                    if (previous) |prev| total_distance += (prev + width) / 2 + 16;
                    if (other == e) before = total_distance;
                    previous = width;
                }
                lane += before - total_distance / 2;
                // A bare transition can run past a label with half the usual gap.
                if (same == 2 and e.low().kind == .state and e.high().kind == .state and e.low().center() == e.high().center()) {
                    for (edges.items) |other| {
                        if (other.low() != e.low() or other.high() != e.high() or other.label.w != 0) continue;
                        const room = (@min(e.low().cross(), e.high().cross()) - 24) / 2;
                        const dir: f64 = if (before > 0) 1 else -1;
                        const clearance = breadth / 2 + 8;
                        const center = e.low().center();
                        const lean = if (breadth / 4 <= room) @max(8, breadth / 4) else 8;
                        const shift = if (clearance - lean <= room + 0.01) lean else if (total_distance / 2 - 8 <= room) total_distance / 4 + 4 else 8;
                        other.aligned_port = -dir * shift;
                        lane = center + dir * (clearance - shift);
                        e.aligned_port = if (clearance - shift <= room + 0.01) dir * (clearance - shift) else dir * (16 - shift);
                    }
                }
            }
            min = @min(min, lane - breadth / 2);
            high = @max(high, lane + breadth / 2);
            e.lx = lane;
            var heads: u2 = 0;
            for (edges.items) |other| {
                if (other.low().rank == lo and other.high().rank == hi and other.label.w > 0) heads |= if (other.back) @as(u2, 2) else 1;
            }
            const head_room: f64 = switch (heads) {
                1 => -3.5,
                2 => 3.5,
                else => 0,
            };
            const mid = rows[lo].at + rows[lo].size / 2 + 22 + rows[lo].gap / 2 + head_room;
            e.ly = if (p.dir.sign() > 0) mid else total - mid;
            e.near = e.ly - p.dir.sign() * rows[lo].gap / 2;
            e.far = e.ly + p.dir.sign() * rows[lo].gap / 2;
            e.lane = lane;
        }
        const pad: f64 = if (p.kind == .region) 10 else if (p.kind == .group) 16 else 0;
        const title = if (p.kind == .group) p.label.h + 12 else 0;
        const span = high - min;
        p.w = (if (p.dir.side()) total else span) + 2 * pad;
        p.h = (if (p.dir.side()) span else total) + 2 * pad + title;
        if (p.kind == .group) p.w = @max(p.w, p.label.w + 32);
        const cx = if (p.dir.side()) pad + title - min else (p.w - span) / 2 - min;
        const cy = if (p.dir.side()) (p.w - total) / 2 else title + pad;
        for (kids.items) |n| n.place(n.center() + cx, n.axis() + cy);
        for (g.nodes.items) |n| {
            if (n.parent != p or n.kind != .note) continue;
            const owner = n.owner orelse return bad;
            n.place(owner.center() + (if (n.noteLeft) @as(f64, -1) else 1) * (owner.cross() / 2 + 44 + n.cross() / 2), owner.axis());
        }
        for (edges.items) |e| {
            if (e.lane) |lane| e.lane = lane + cx;
            e.near += cy;
            e.far += cy;
            e.lx += cx;
            e.ly += cy;
        }
    }

    fn layout(g: *Graph, root: *Node) !void {
        var depth: usize = 0;
        for (g.nodes.items) |n| {
            var p = n.parent;
            while (p) |ancestor| {
                if (ancestor.kind != .root and ancestor.kind != .region and ancestor.kind != .group) return bad;
                n.depth += 1;
                if (n.depth > 32) return bad;
                p = ancestor.parent;
            }
            depth = @max(depth, n.depth);
            try g.measure(n);
        }
        for (g.edges.items) |e| {
            if (e.src.parent != e.dst.parent) return bad;
            if (!e.note and (e.src.kind == .note or e.dst.kind == .note)) return bad;
        }
        // Compute each group's bounds before arranging its parent, then project
        // every local center into document coordinates in the opposite order.
        var level = depth;
        while (level > 0) : (level -= 1) {
            for (g.nodes.items) |n| if (n.depth == level and (n.kind == .group or n.kind == .region)) try g.arrange(n);
        }
        try g.arrange(root);
        root.x = 8 + root.w / 2;
        root.y = 8 + root.h / 2;
        for (1..depth + 1) |d| for (g.nodes.items) |n| {
            if (n.depth != d) continue;
            const p = n.parent.?;
            n.x += p.x - p.w / 2;
            n.y += p.y - p.h / 2;
        };
        for (g.edges.items) |*e| {
            const p = e.src.parent.?;
            const x = p.x - p.w / 2;
            const y = p.y - p.h / 2;
            const cx = if (p.dir.side()) y else x;
            const cy = if (p.dir.side()) x else y;
            if (e.lane) |lane| e.lane = lane + cx;
            e.near += cy;
            e.far += cy;
            e.lx += cx;
            e.ly += cy;
            if (p.dir.side()) std.mem.swap(f64, &e.lx, &e.ly);
        }
    }

    fn port(g: *Graph, e: *Edge, n: *Node) f64 {
        if (e.aligned_port) |offset| return n.center() + offset;
        const first = e.low() == n;
        const target = e.lane orelse if (first) e.high().center() else e.low().center();
        const c = n.center();
        if (n.kind == .fork or n.kind == .join) return std.math.clamp(target, c - n.cross() / 2 + 6, c + n.cross() / 2 - 6);
        if (n.kind != .state) return c;
        var count: usize = 0;
        var index: usize = 0;
        var seen = false;
        for (g.edges.items) |*other| {
            if (other.note or other.src == other.dst or (if (first) other.low() else other.high()) != n) continue;
            const point = other.lane orelse if (first) other.high().center() else other.low().center();
            if (other == e) seen = true;
            if (point < target or (point == target and !seen)) index += 1;
            count += 1;
        }
        if (count <= 1) return c;
        const span = n.cross() - 24;
        const pitch = @min(16, span / num(count - 1));
        if (e.lane == null) {
            const other = if (first) e.high() else e.low();
            var parallel: usize = 0;
            var prior: usize = 0;
            var past = false;
            for (g.edges.items) |*link| {
                if (link == e) past = true;
                if (link.low() == e.low() and link.high() == e.high()) {
                    parallel += 1;
                    if (!past) prior += 1;
                }
            }
            if (parallel > 1 and other.kind == .state and @abs(c - other.center()) > 0.01) {
                const left = if (c < other.center()) n else other;
                const right = if (c < other.center()) other else n;
                const end = left.center() + (left.cross() - 24) / 2;
                const begin = end - pitch * num(parallel - 1);
                if (begin >= right.center() - (right.cross() - 24) / 2 - 0.01) return begin + num(prior) * pitch;
            }
        }
        if (count > 2 and @abs(target - c) > span / 2) return c + span / 2 - pitch * (num(count) - 1 - num(index));
        const lean = @max(0, span / 2 - 40);
        const delta = target - c;
        if (@abs(delta) <= span / 2 + 0.01 and @abs(delta) >= pitch / 2) return target;
        if (lean > pitch / 2) return c + std.math.clamp(delta, -lean, lean);
        return c + (num(index) - (num(count) - 1) / 2) * pitch;
    }

    fn edge(g: *Graph, out: *Writer, e: *Edge) !void {
        const a = e.src;
        const b = e.dst;
        const side = a.parent.?.dir.side();
        try out.writeAll(if (e.note) "<g class=\"pele-edge pele-note-edge\" stroke=\"var(--_b)\" stroke-dasharray=\"3 4\" data-id=\"" else "<g class=\"pele-edge pele-transition\" data-id=\"");
        try svg.escape(out, e.id);
        try out.writeAll("\"><path d=\"M");
        if (e.note) {
            if (side) try coords(out, "#,#L#,#", .{ a.x, a.y + a.h / 2, b.x, b.y - b.h / 2 }) else try coords(out, "#,#L#,#", .{ a.x + a.w / 2, a.y, b.x - b.w / 2, b.y });
            try out.writeAll("\"/></g>");
            return;
        }
        if (a == b) {
            const spread = @max(2, @min(a.along() / 2 - 4, 8));
            const reach: f64 = 26;
            const len = @sqrt(reach * reach + spread * spread);
            const x = a.center() + a.cross() / 2;
            const y = a.axis();
            const tip = Point.of(side, x, y + spread);
            try Point.of(side, x, y - spread).write(out);
            try out.writeByte('C');
            try Point.of(side, x + reach, y - 2 * spread).write(out);
            try out.writeByte(' ');
            try Point.of(side, x + reach, y + 2 * spread).write(out);
            try out.writeByte(' ');
            try Point.of(side, x + reach * 7 / len, y + spread + spread * 7 / len).write(out);
            try marker(out, tip, Point.of(side, -reach / len, -spread / len));
            e.lx = if (side) a.x else x + 30 + (e.label.w + 12) / 2;
            e.ly = if (side) x + 23.5 + e.label.h / 2 else a.y;
            return;
        }
        const sign = a.parent.?.dir.sign() * (if (e.back) @as(f64, -1) else 1);
        const start = a.axis() + a.along() / 2 * sign;
        const end = b.axis() - b.along() / 2 * sign;
        const x = g.port(e, a);
        const z = g.port(e, b);
        const lane = e.lane orelse z;
        const near = if (e.lane == null) end else if (e.back) e.far else e.near;
        const far = if (e.lane == null) start else if (e.back) e.near else e.far;
        var shared = false;
        for (g.edges.items) |other| {
            if (other.dst == a and !other.note and other.back != e.back) shared = true;
        }
        var y = start;
        try Point.of(side, x, y).write(out);
        if (shared and @abs(x - lane) > 0.01) {
            const run = @abs(near - start);
            const room = @min(7, run / 4);
            y += sign * (room + @min(13 - room, (run - room) / 4));
            try out.writeByte('L');
            try Point.of(side, x, y).write(out);
        }
        const stop = end - sign * 7;
        const approach = if (@abs((if (e.lane != null) lane else x) - z) > 0.01) stop - sign * @min(6, @abs(stop - far) / 4) else stop;
        if (e.lane != null) {
            if (@abs(x - lane) > 0.01) {
                try curve(out, side, x, y, lane, near);
                y = near;
            }
            if (@abs(z - lane) > 0.01) {
                if (@abs(far - y) > 0.01) try curve(out, side, lane, y, lane, far);
                try curve(out, side, lane, far, z, approach);
            } else try curve(out, side, lane, y, z, approach);
        } else try curve(out, side, x, y, z, approach);
        if (approach != stop) {
            try out.writeByte('L');
            try Point.of(side, z, stop).write(out);
        }
        try marker(out, Point.of(side, z, end), Point.of(side, 0, sign));
    }
};

const Point = struct {
    x: f64,
    y: f64,
    fn of(side: bool, x: f64, y: f64) Point {
        return if (side) .{ .x = y, .y = x } else .{ .x = x, .y = y };
    }

    fn write(p: Point, out: *Writer) !void {
        try coords(out, "#,#", .{ p.x, p.y });
    }
};
fn curve(out: *Writer, side: bool, x: f64, y: f64, z: f64, t: f64) !void {
    if (@abs(x - z) < 0.01) {
        try out.writeByte('L');
    } else {
        try out.writeByte('C');
        try Point.of(side, x, (y + t) / 2).write(out);
        try out.writeByte(' ');
        try Point.of(side, z, (y + t) / 2).write(out);
        try out.writeByte(' ');
    }
    try Point.of(side, z, t).write(out);
}

fn marker(out: *Writer, p: Point, d: Point) !void {
    try coords(out, "\"/><path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_l)\" stroke=\"none\"/></g>", .{ p.x, p.y, p.x - 8 * d.x - 3.36 * d.y, p.y - 8 * d.y + 3.36 * d.x, p.x - 8 * d.x + 3.36 * d.y, p.y - 8 * d.y - 3.36 * d.x });
}
const surface = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const rule = " fill=\"none\" stroke=\"var(--_b)\"";
fn rect(out: *Writer, x: f64, y: f64, w: f64, h: f64) !void {
    try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, w, h });
}

fn node(out: *Writer, n: *Node) !void {
    const name: Str = switch (n.kind) {
        .group => "pele-cluster pele-state-composite",
        .note => "pele-note",
        .state => "pele-node pele-state",
        .start => "pele-node pele-state-start",
        .end => "pele-node pele-state-end",
        .fork => "pele-node pele-state-fork",
        .join => "pele-node pele-state-join",
        .choice => "pele-node pele-state-choice",
        else => return,
    };
    try out.print("<g class=\"{s}", .{name});
    for (n.classes.items) |class| try out.print(" {s}", .{class});
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, n.id);
    if (n.kind == .group) try out.writeAll("\">") else try coords(out, "\" transform=\"translate(#,#)\">", .{ n.x, n.y });
    const w = n.w / 2;
    const h = n.h / 2;
    switch (n.kind) {
        .group => {
            const x = n.x - w;
            const y = n.y - h;
            const th = n.label.h + 12;
            try rect(out, x, y, n.w, n.h);
            try out.writeAll(" rx=\"10\" fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\"");
            try out.writeAll(n.shape);
            try coords(out, "/><path d=\"M#,#H#\"" ++ rule ++ "/>", .{ x, y + th, x + n.w });
            try n.label.draw(out, n.x, y + th / 2, n.attrs);
        },
        .start => try out.writeAll("<circle r=\"7\" fill=\"var(--_l)\"/>"),
        .end => try out.writeAll("<circle r=\"8.5\" fill=\"var(--_bg)\" stroke=\"var(--_l)\"/><circle r=\"5\" fill=\"var(--_l)\"/>"),
        .choice => try out.writeAll("<polygon points=\"0,-15 15,0 0,15 -15,0\"" ++ surface ++ "/>"),
        .fork, .join => {
            try rect(out, -w, -h, n.w, n.h);
            try out.writeAll(" rx=\"2\" fill=\"var(--_l)\"/>");
        },
        .note => {
            try coords(out, "<path d=\"M#,#H#L#,#V#H#Z\" fill=\"var(--_bg)\" stroke=\"var(--_b)\"/><path d=\"M#,#V#H#\"" ++ rule ++ "/>", .{ -w, -h, w - 8, w, 8 - h, h, -w, w - 8, -h, 8 - h, w });
            try n.label.draw(out, 0, 0, " class=\"pele-label\" font-size=\"14\" fill=\"var(--_m)\"");
        },
        .state => {
            try rect(out, -w, -h, n.w, n.h);
            try out.writeAll(" rx=\"10\"" ++ surface);
            try out.writeAll(n.shape);
            try out.writeAll("/>");
            var at = 10 - h + n.label.h;
            if (n.desc.items.len != 0) try coords(out, "<path d=\"M#,#H#\"" ++ rule ++ "/>", .{ -w, at + 6, w });
            try n.label.draw(out, 0, at - n.label.h / 2, n.attrs);
            at += 14;
            for (n.desc.items) |l| {
                try l.draw(out, 0, at + l.h / 2, " class=\"pele-state-description\" font-size=\"14\"");
                at += l.h;
            }
        },
        else => return bad,
    }
    try out.writeAll("</g>");
}

fn document(g: *Graph, root: *Node, out: *Writer) !@import("root.zig").Metadata {
    const title = try Label.make(g.a, g.title, 16, 1, 4000);
    const width = @ceil(@max(root.w, title.w) + 16);
    const shift = if (title.h > 0) title.h + 12 else 0;
    const height = @ceil(root.h + 16 + shift);
    var buf: [2048]u8 = undefined;
    var header = Writer.fixed(&buf);
    try svg.begin(&header, "state", width, height, .{ .title = shift > 0, .bold = g.bold });
    try out.writeAll(header.buffered()[0 .. header.buffered().len - 1]);
    if (g.acc.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
    if (g.descr.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
    try out.writeByte('>');
    if (g.acc.len > 0) {
        try out.writeAll("<title id=\"pele-title\">");
        try svg.escape(out, g.acc);
        try out.writeAll("</title>");
    }
    if (g.descr.len > 0) {
        try out.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(out, g.descr);
        try out.writeAll("</desc>");
    }
    if (shift > 0) {
        try title.draw(out, width / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
        try coords(out, "<g transform=\"translate(#,#)\">", .{ (width - @ceil(root.w + 16)) / 2, shift });
    }
    var queue: std.ArrayList(*Node) = .empty;
    try queue.append(g.a, root);
    var i: usize = 0;
    while (i < queue.items.len) : (i += 1) {
        for (g.nodes.items) |n| if (n.parent == queue.items[i]) try queue.append(g.a, n);
    }
    var groups = false;
    for (queue.items) |n| {
        if (n.kind != .group) continue;
        if (!groups) try out.writeAll("<g class=\"pele-clusters\">");
        groups = true;
        try node(out, n);
    }
    if (groups) try out.writeAll("</g>");
    var divided = false;
    for (queue.items) |p| {
        var last: ?*Node = null;
        for (g.nodes.items) |n| {
            if (n.parent != p or n.kind != .region) continue;
            if (last) |prev| {
                if (!divided) try out.writeAll("<g class=\"pele-dividers\" stroke-dasharray=\"4 4\"" ++ rule ++ ">");
                divided = true;
                const at = (prev.center() + prev.cross() / 2 + n.center() - n.cross() / 2) / 2;
                if (p.dir.side()) try coords(out, "<path class=\"pele-divider\" d=\"M#,#H#\"/>", .{ p.x - p.w / 2, at, p.x + p.w / 2 }) else try coords(out, "<path class=\"pele-divider\" d=\"M#,#V#\"/>", .{ at, p.y - p.h / 2 + p.label.h + 12, p.y + p.h / 2 });
            }
            last = n;
        }
    }
    if (divided) try out.writeAll("</g>");
    if (g.edges.items.len != 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (g.edges.items) |*e| try g.edge(out, e);
        try out.writeAll("</g>");
    }
    var labels = false;
    for (g.edges.items) |e| {
        const l = e.label;
        if (l.w == 0) continue;
        if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        labels = true;
        try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try svg.escape(out, e.id);
        try out.writeAll("\">");
        try rect(out, e.lx - l.w / 2 - 4, e.ly - l.h / 2, l.w + 8, l.h);
        try out.writeAll(" rx=\"3\" fill=\"var(--_bg)\"/>");
        try l.draw(out, e.lx, e.ly, "");
        try out.writeAll("</g>");
    }
    if (labels) try out.writeAll("</g>");
    try out.writeAll("<g class=\"pele-nodes\">");
    // Notes and their owners occupy a hidden extra level in the drawing order.
    for (1..34) |depth| {
        for (queue.items) |n| {
            if (n.kind == .group or n.kind == .note) continue;
            if (n.depth + @as(usize, @intFromBool(n.note_extent > 0)) == depth) try node(out, n);
        }
    }
    for (queue.items) |n| if (n.kind == .note) try node(out, n);
    try out.writeAll("</g>");
    if (shift > 0) try out.writeAll("</g>");
    try out.writeAll("</svg>");
    return .{ .width = width, .height = height, .type = "state", .mermaidType = "stateDiagram" };
}
pub fn render(temp: Alloc, source: Str, out: *Writer) !@import("root.zig").Metadata {
    if (source.len > 200000) return bad;
    var root = Node{ .id = "root", .kind = .root };
    var g = Graph{ .a = temp };
    try g.parse(&root, source);
    try g.layout(&root);
    return document(&g, &root, out);
}

test "state transition reserves room for the label and arrowhead" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "stateDiagram\nA --> B: go", &out);
    try std.testing.expectEqualStrings("stateDiagram", meta.mermaidType);
    try std.testing.expectEqual(72, meta.width);
    try std.testing.expectEqual(173, meta.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M36,52L36,114") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "y=\"87.9\" text-anchor=\"middle\">go</text>") != null);
}

test "state notes and nested transitions preserve scoped starts and escape labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    _ = try render(arena.allocator(),
        \\stateDiagram-v2
        \\[*] --> Running
        \\state Running {
        \\  [*] --> Check
        \\  Check --> [*] : x < 2 & y > 5
        \\  note left of Check: validate & stop
        \\}
    , &out.writer);
    for ([_]Str{ "root_start", "Running_start", "Running_end", "x &lt; 2 &amp; y &gt; 5", "validate &amp; stop", "pele-note-edge" }) |fragment| try std.testing.expect(std.mem.find(u8, out.written(), fragment) != null);
}

test "state rejects malformed nesting, excessive expansion and unsafe styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    var oversized = Writer.Allocating.init(arena.allocator());
    for (0..1025) |_| try oversized.writer.writeAll("A --> B\n");
    var repeated = Writer.Allocating.init(arena.allocator());
    try repeated.writer.writeAll("A\n");
    for (0..33) |_| try repeated.writer.writeAll("class A repeated\n");
    for ([_]Str{ "}", "stateDiagram", "A -->", "state P {\nA", "state S {\nS\n}", "note right of A\nunfinished", "classDef bad fill:url(x)\nA:::bad --> B", oversized.written(), repeated.written() }) |body| {
        const source = try std.mem.concat(arena.allocator(), u8, &.{ "stateDiagram-v2\n", body });
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &out.writer));
    }
}
