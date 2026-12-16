const std = @import("std");
const mem = std.mem;
const flow = @import("flowchart.zig");
const svg = @import("svg.zig");
const coords = svg.coords;
const metrics = @import("metrics.zig");
const Writer = std.Io.Writer;
const Allocator = mem.Allocator;
const Text = []const u8;
const Point = flow.Point;
const zero = point(0, 0);
const Ids = std.ArrayList(usize);
const limit = 512;
fn point(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
}
fn num(n: usize) f64 {
    return @floatFromInt(n);
}
fn trimText(s: Text) Text {
    return mem.trim(u8, s, " \t\r");
}
fn eq(a: Text, b: Text) bool {
    return mem.eql(u8, a, b);
}
fn unquote(s: Text) Text {
    return if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') s[1 .. s.len - 1] else s;
}
const Lane = struct { id: Text, label: Text, start: f64 = 0, size: f64 = 0 };
const Style = struct { name: Text = "", shape: Text = "", text: Text = "" };
fn style(a: Allocator, name: Text, source: Text) !Style {
    var s: Style = .{ .name = name };
    var parts = mem.splitScalar(u8, source, ',');
    var shape: Writer.Allocating = .init(a);
    while (parts.next()) |part| {
        const pair = trimText(part);
        const i = mem.findScalar(u8, pair, ':') orelse return error.UnsupportedSyntax;
        const key = pair[0..i];
        const value = trimText(pair[i + 1 ..]);
        if (value.len == 0 or value.len > 32) return error.UnsupportedSyntax;
        for (value) |c| if (!std.ascii.isAlphanumeric(c) and c != '#') return error.UnsupportedSyntax;
        if (eq(key, "color")) s.text = value else if (eq(key, "fill") or eq(key, "stroke")) try shape.writer.print("{s}:{s};", .{ key, value }) else return error.UnsupportedSyntax;
    }
    if (shape.written().len > 512) return error.UnsupportedSyntax;
    s.shape = shape.written();
    return s;
}
// Coordinates stay across (x) and along (y) the flow until SVG projection.
const Item = struct {
    lane: usize,
    size: Point,
    rank: usize = 0,
    loop_pad: f64 = 0,
    pos: Point = zero,
    order: f64 = 0,
    key: f64 = 0,
    up: Ids = .empty,
    down: Ids = .empty,
    fn less(items: []Item, a: usize, b: usize) bool {
        const x = items[a];
        const y = items[b];
        if (x.lane != y.lane) return x.lane < y.lane;
        if (x.key != y.key) return x.key < y.key;
        return a < b;
    }
};
const Edge = struct {
    from: usize,
    to: usize,
    minlen: usize = 1,
    loop_index: usize = 0,
    rev: bool = false,
    plain: bool = false,
    routed: bool = false,
    size: Point = zero,
    label: Point = zero,
    first: usize = 0,
    count: usize = 0,
    route: []Point = &.{},
    fn start(e: Edge) usize {
        return if (e.rev) e.to else e.from;
    }
    fn end(e: Edge) usize {
        return if (e.rev) e.from else e.to;
    }
};
const Diagram = struct {
    graph: flow.Graph,
    lanes: []Lane,
    nodes: []Item,
    edges: []Edge,
    styles: []Style,
    title: Text = "",
    desc: Text = "",
    side: bool = false,
    flip: bool = false,
    head: f64 = 34,
    step: usize = 1,
    length: f64 = 0,
    breadth: f64 = 0,
    node_sep: f64 = 40,
    rank_sep: f64 = 48,
    fn axes(d: Diagram, x: f64, y: f64) Point {
        return if (d.side) point(y, x) else point(x, y);
    }
    fn project(d: Diagram, p: Point) Point {
        return d.orient(d.screen(p));
    }
    fn orient(d: Diagram, p: Point) Point {
        return d.axes(p.x, p.y);
    }
    fn screen(d: Diagram, p: Point) Point {
        return point(p.x + 8, 8 + if (d.flip) d.head + d.length - p.y else p.y);
    }
};
fn parse(a: Allocator, source: Text) !Diagram {
    if (source.len > 256 * 1024) return error.UnsupportedSyntax;
    var lanes: std.ArrayList(Lane) = .empty;
    var membership: std.StringHashMapUnmanaged(usize) = .empty;
    var classes: std.StringHashMapUnmanaged(Text) = .empty;
    var defs: std.StringHashMapUnmanaged(Style) = .empty;
    var body: Writer.Allocating = .init(a);
    var active: ?usize = null;
    var front = false;
    var header = false;
    var title: Text = "";
    var desc: Text = "";
    var node_sep: f64 = 40;
    var rank_sep: f64 = 48;
    var lines = mem.splitScalar(u8, source, '\n');
    var lengths: Ids = .empty;
    var count: usize = 0;
    while (lines.next()) |raw| {
        const line = trimText(mem.trimEnd(u8, raw, " \t\r;"));
        if (line.len == 0 or mem.startsWith(u8, line, "%%")) continue;
        if (!header and eq(line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (eq(line, "config:") or eq(line, "theme: default") or eq(line, "look: classic") or eq(line, "flowchart:") or eq(line, "swimlane:")) continue;
            const i = mem.findScalar(u8, line, ':') orelse return error.UnsupportedSyntax;
            const v = std.fmt.parseFloat(f64, trimText(line[i + 1 ..])) catch return error.UnsupportedSyntax;
            if (!(v > 0 and v <= 2000)) return error.UnsupportedSyntax;
            if (eq(line[0..i], "nodeSpacing")) node_sep = v else if (eq(line[0..i], "rankSpacing")) rank_sep = v else return error.UnsupportedSyntax;
            continue;
        }
        var words = mem.tokenizeAny(u8, line, " \t");
        const key = words.next() orelse continue;
        const rest = trimText(line[key.len..]);
        if (!header) {
            if (!eq(key, "swimlane-beta")) return error.UnsupportedSyntax;
            try body.writer.print("flowchart {s}\n", .{rest});
            header = true;
            continue;
        }
        if (eq(key, "accTitle:")) {
            title = rest;
            continue;
        }
        if (eq(key, "accDescr:")) {
            desc = rest;
            continue;
        }
        if (eq(key, "subgraph")) {
            if (active != null or rest.len == 0 or lanes.items.len >= limit) return error.UnsupportedSyntax;
            const open = mem.findScalar(u8, rest, '[') orelse rest.len;
            const id = unquote(trimText(rest[0..open]));
            if (id.len == 0 or (open < rest.len and rest[rest.len - 1] != ']')) return error.UnsupportedSyntax;
            for (lanes.items) |l| if (eq(l.id, id)) return error.UnsupportedSyntax;
            active = lanes.items.len;
            try lanes.append(a, .{ .id = id, .label = if (open == rest.len) id else unquote(trimText(rest[open + 1 .. rest.len - 1])) });
            continue;
        }
        if (eq(line, "end")) {
            if (active == null) return error.UnsupportedSyntax;
            active = null;
            continue;
        }
        if (eq(key, "direction") and active != null) continue;
        if (eq(key, "classDef")) {
            const name = words.next() orelse return error.UnsupportedSyntax;
            if (name.len > 128) return error.UnsupportedSyntax;
            try defs.put(a, name, try style(a, name, trimText(rest[name.len..])));
            continue;
        }
        if (eq(key, "class")) {
            const ids = words.next() orelse return error.UnsupportedSyntax;
            const name = words.next() orelse return error.UnsupportedSyntax;
            if (name.len > 128) return error.UnsupportedSyntax;
            var it = mem.splitScalar(u8, ids, ',');
            while (it.next()) |id| try classes.put(a, id, name);
            continue;
        }
        count += 1;
        if (count > 2048) return error.UnsupportedSyntax;
        // The shared parser handles ordinary flow syntax. Strip excess dashes
        // only on single extended links, retaining their requested rank span.
        var statement = line;
        var minlen: usize = 1;
        if (mem.find(u8, line, "--->")) |i| {
            var start = i;
            while (start > 0 and line[start - 1] == '-') start -= 1;
            if (mem.findAny(u8, line[0..start], "[({|\"") == null) {
                minlen = i - start + 2;
                if (minlen > 32) return error.UnsupportedSyntax;
                statement = try mem.concat(a, u8, &.{ line[0..start], line[i + 1 ..] });
            }
        }
        const chunk = try std.fmt.allocPrint(a, "flowchart\n{s}", .{statement});
        const part = try @import("parser.zig").parse(a, chunk);
        if (lengths.items.len + part.edges.len > limit or (minlen > 1 and part.edges.len != 1)) return error.UnsupportedSyntax;
        for (part.edges) |_| try lengths.append(a, minlen);
        for (part.nodes) |node| {
            if (node.id.len > 1024) return error.UnsupportedSyntax;
            if (active) |lane| if (!membership.contains(node.id)) {
                if (membership.count() >= limit) return error.UnsupportedSyntax;
                try membership.put(a, node.id, lane);
            };
        }
        try body.writer.print("{s}\n", .{statement});
    }
    if (active != null or !header) return error.UnsupportedSyntax;
    const graph = try @import("parser.zig").parse(a, body.written());
    if (graph.nodes.len > limit or graph.edges.len != lengths.items.len) return error.UnsupportedSyntax;
    const loose = for (graph.nodes) |node| {
        if (!membership.contains(node.id)) break true;
    } else false;
    if (loose) try lanes.insert(a, 0, .{ .id = "__swimlane_default__", .label = "" });
    var d: Diagram = .{
        .graph = graph,
        .lanes = lanes.items,
        .nodes = try a.alloc(Item, graph.nodes.len),
        .edges = try a.alloc(Edge, graph.edges.len),
        .styles = try a.alloc(Style, graph.nodes.len),
        .title = title,
        .desc = desc,
        .node_sep = node_sep,
        .rank_sep = rank_sep,
        .side = graph.direction == .left_right or graph.direction == .right_left,
        .flip = graph.direction == .bottom_up or graph.direction == .right_left,
    };
    for (d.lanes) |lane| if (lane.label.len > 0) {
        d.head = 40;
    };
    for (graph.nodes, d.nodes, d.styles) |node, *item, *s| {
        for (d.lanes) |lane| if (eq(node.id, lane.id)) return error.UnsupportedSyntax;
        s.* = if (classes.get(node.id)) |name| defs.get(name) orelse Style{ .name = name } else .{};
        if (s.shape.len > 0 and !usesRadius(node.shape) and node.shape != .rounded and node.shape != .stadium) return error.UnsupportedSyntax;
        const size = try nodeSize(node);
        item.* = .{ .lane = if (membership.get(node.id)) |l| l + @as(usize, @intFromBool(loose)) else 0, .size = d.axes(size.w, size.h) };
    }
    for (graph.edges, d.edges, 0..) |link, *e, i| {
        e.* = .{ .from = link.from, .to = link.to, .minlen = lengths.items[i] };
        if (link.label.len > 0) {
            const w = metrics.width(link.label, 14, 0);
            if (w > metrics.flowchartWrap()) return error.UnsupportedSyntax;
            e.size = d.axes(w + 12, 25);
            if (e.from != e.to) d.step = 2;
        }
        if (e.from == e.to) {
            for (d.edges[0..i]) |prev| if (prev.from == e.from and prev.to == e.to) {
                e.loop_index += 1;
            };
            const pad = 26 + e.size.x + @as(f64, if (d.side and e.size.x > 0) 4 else 0);
            d.nodes[e.from].loop_pad += pad;
            d.nodes[e.from].size.x += 2 * pad;
            continue;
        }
        for (d.edges[0..i]) |prev| if ((prev.from == e.from and prev.to == e.to) or (prev.from == e.to and prev.to == e.from)) {
            d.step = 2;
        };
    }
    return d;
}

// Reverse DFS back edges for ranking, then restore the original route direction.
fn visit(edges: []Edge, state: []u8, v: usize) void {
    state[v] = 1;
    for (edges) |*e| if (e.from == v and e.from != e.to) {
        if (state[e.to] == 1) e.rev = true else if (state[e.to] == 0) visit(edges, state, e.to);
    };
    state[v] = 2;
}
fn rank(d: Diagram) void {
    var state: [limit]u8 = @splat(0);
    for (0..d.nodes.len) |i| if (state[i] == 0) {
        visit(d.edges, &state, i);
    };
    var pending: [limit]usize = @splat(0);
    var topo: [limit]usize = undefined;
    var n: usize = 0;
    for (d.edges) |e| if (e.from != e.to) {
        pending[e.end()] += 1;
    };
    for (0..d.nodes.len) |i| if (pending[i] == 0) {
        topo[n] = i;
        n += 1;
    };
    var q: usize = 0;
    while (q < n) : (q += 1) {
        const v = topo[q];
        for (d.edges) |e| if (e.from != e.to and e.start() == v) {
            const w = e.end();
            d.nodes[w].rank = @max(d.nodes[w].rank, d.nodes[v].rank + d.step * e.minlen);
            pending[w] -= 1;
            if (pending[w] == 0) {
                topo[n] = w;
                n += 1;
            }
        };
    }
    for (0..8) |_| {
        var changed = false;
        for (0..n) |k| {
            const v = topo[n - 1 - k];
            var balance: isize = 0;
            var lo: usize = 0;
            var hi: usize = 64 * limit;
            for (d.edges) |e| {
                if (e.from == e.to) continue;
                if (e.start() == v) {
                    balance += 1;
                    hi = @min(hi, d.nodes[e.end()].rank - d.step * e.minlen);
                } else if (e.end() == v) {
                    balance -= 1;
                    lo = @max(lo, d.nodes[e.start()].rank + d.step * e.minlen);
                }
            }
            const next = if (balance > 0) hi else if (balance < 0) lo else continue;
            if (next != d.nodes[v].rank) changed = true;
            d.nodes[v].rank = next;
        }
        if (!changed) break;
    }
}
const Row = struct { ids: Ids = .empty, depth: f64 = 0, sep: f64 = 0, start: f64 = 0, end: f64 = 0 };
fn gap(d: Diagram, u: usize, v: usize) f64 {
    return if (u >= d.nodes.len or v >= d.nodes.len) 16 else d.node_sep;
}
fn runs(d: Diagram, items: []Item, row: []usize, mode: enum { measure, center, adjust }) void {
    var start: usize = 0;
    while (start < row.len) {
        const lane = items[row[start]].lane;
        const l = &d.lanes[lane];
        var end = start + 1;
        var width = items[row[start]].size.x;
        while (end < row.len and items[row[end]].lane == lane) : (end += 1) width += gap(d, row[end - 1], row[end]) + items[row[end]].size.x;
        if (mode == .measure) l.size = @max(l.size, width + 48) else {
            var at = l.start + 24;
            if (mode == .center) at = l.start + (l.size - width) / 2;
            for (start..end) |k| {
                const t = &items[row[k]];
                t.pos.x = at + t.size.x / 2;
                if (mode == .adjust) t.pos.x = @max(t.pos.x, t.key);
                if (k + 1 < end) at = t.pos.x + t.size.x / 2 + gap(d, row[k], row[k + 1]);
            }
            if (mode == .adjust) {
                at = l.start + l.size - 24;
                var k = end;
                while (k > start) {
                    k -= 1;
                    const t = &items[row[k]];
                    t.pos.x = @min(t.pos.x, at - t.size.x / 2);
                    if (k > start) at = t.pos.x - t.size.x / 2 - gap(d, row[k - 1], row[k]);
                }
            }
        }
        start = end;
    }
}
fn settle(items: []Item, row: []usize) void {
    mem.sort(usize, row, items, Item.less);
    for (row, 0..) |id, k| items[id].order = num(k);
}
fn connect(a: Allocator, items: []Item, u: usize, v: usize) !void {
    try items[u].down.append(a, v);
    try items[v].up.append(a, u);
}

// Reserve an item in each intervening rank until a handoff can bypass it.
fn place(a: Allocator, d: *Diagram) !usize {
    var max: usize = 0;
    var total = d.nodes.len;
    var compact = false;
    for (d.nodes) |t| max = @max(max, t.rank);
    for (d.edges) |*e| {
        if (e.from == e.to) continue;
        e.routed = false;
        e.first = total;
        e.count = if (e.plain) 0 else d.nodes[e.end()].rank - d.nodes[e.start()].rank - 1;
        compact = compact or e.plain;
        total += e.count;
    }
    if (total > 20000) return error.UnsupportedSyntax;
    const items = try a.alloc(Item, total);
    @memcpy(items[0..d.nodes.len], d.nodes);
    const rows = try a.alloc(Row, max + 1);
    const full = d.rank_sep / num(d.step);
    @memset(rows, Row{ .sep = if (compact) full / 3 else full });
    for (d.edges) |e| {
        if (e.from == e.to) continue;
        const u = items[e.start()];
        const v = items[e.end()];
        const span = v.rank - u.rank;
        var mid = u.rank + span / 2;
        if (d.step == 2 and mid % 2 == 0 and mid > 0) mid -= 1;
        var prev = e.start();
        for (0..e.count) |k| {
            const i = e.first + k;
            const r = u.rank + 1 + k;
            const lane = num(u.lane) + @floor((num(v.lane) - num(u.lane)) * num(k + 1) / num(span) + 0.5);
            items[i] = .{ .lane = @intFromFloat(lane), .rank = r, .size = if (r == mid) e.size else zero };
            try connect(a, items, prev, i);
            prev = i;
        }
        try connect(a, items, prev, e.end());
    }
    for (items, 0..) |t, i| {
        try rows[t.rank].ids.append(a, i);
        rows[t.rank].depth = @max(rows[t.rank].depth, t.size.y);
    }
    for (rows) |row| settle(items, row.ids.items);
    for (d.lanes) |*l| l.size = @max(48, metrics.width(l.label, 16, 0) + 28);
    // Eight sweeps order neighbours. Four more align centers within each lane.
    for (0..12) |pass| {
        if (pass == 8) {
            for (rows) |row| runs(d.*, items, row.ids.items, .measure);
            d.breadth = 0;
            for (d.lanes) |*l| {
                l.start = d.breadth;
                d.breadth += l.size;
            }
            for (rows) |row| runs(d.*, items, row.ids.items, .center);
        }
        const down = pass % 2 == 0;
        for (1..rows.len) |s| {
            const row = rows[if (down) s else max - s].ids.items;
            for (row) |id| {
                const t = &items[id];
                var sum: f64 = 0;
                var n: usize = 0;
                for (if (down) t.up.items else t.down.items) |other| {
                    if (pass >= 8 and items[other].lane != t.lane) continue;
                    sum += if (pass < 8) items[other].order else items[other].pos.x;
                    n += 1;
                }
                t.key = if (n > 0) sum / num(n) else if (pass < 8) t.order else t.pos.x;
            }
            if (pass < 8) settle(items, row) else runs(d.*, items, row, .adjust);
        }
    }
    if (compact) for (d.edges) |e| {
        if (e.from == e.to) continue;
        const u = items[e.start()];
        const v = items[e.end()];
        const span = v.rank - u.rank;
        if (e.plain) {
            if (e.size.y <= 0 or span > d.step) continue;
            const room = @min(full, (e.size.y + 40 - @min(u.size.y, v.size.y) / 2) / num(span));
            for (rows[u.rank..v.rank]) |*row| row.sep = @max(row.sep, room);
        } else if (span <= d.step * e.minlen) {
            for (rows[u.rank..v.rank]) |*row| row.sep = full;
        } else {
            var prev = u;
            for (0..span) |j| {
                const t = if (j == e.count) v else items[e.first + j];
                if (t.lane != prev.lane or @abs(t.pos.x - prev.pos.x) >= 0.5) rows[prev.rank].sep = full;
                prev = t;
            }
        }
    };
    var at = d.head + 24;
    for (rows, 0..) |*row, i| {
        row.start = at;
        row.end = at + row.depth;
        for (row.ids.items) |id| items[id].pos.y = (row.start + row.end) / 2;
        at += row.depth + if (i == max) 0 else row.sep;
    }
    d.length = at + 24;
    for (d.nodes, 0..) |*t, i| t.pos = items[i].pos;
    var points: usize = 0;
    for (d.edges) |*e| {
        if (e.from == e.to) continue;
        const u = items[e.start()];
        const v = items[e.end()];
        const path = try a.alloc(Point, e.count * 2 + 2);
        var n: usize = 1;
        const first_band = rows[u.rank];
        const last_band = rows[v.rank];
        path[0] = point(u.pos.x, first_band.end - (first_band.end - first_band.start - u.size.y) / 2);
        const last = point(v.pos.x, last_band.start + (last_band.end - last_band.start - v.size.y) / 2);
        e.label = midpoint(path[0], last);
        for (items[e.first..][0..e.count]) |t| {
            const depth = rows[t.rank].depth;
            path[n] = point(t.pos.x, rows[t.rank].start);
            n += 1;
            if (depth > 0) {
                path[n] = point(t.pos.x, rows[t.rank].end);
                n += 1;
            }
            if (t.size.x > 0) e.label = t.pos;
        }
        path[n] = last;
        e.route = path[0 .. n + 1];
        if (e.rev) mem.reverse(Point, e.route);
        points += n + 1;
    }
    const work = d.edges.len * (d.nodes.len + d.edges.len + points);
    if (work <= 2000000) for (d.edges) |*e| try handoff(a, d.*, e, work <= 250000);
    return work;
}

fn layout(a: Allocator, d: *Diagram) !void {
    rank(d.*);
    for (0..4) |round| {
        if (try place(a, d) > 250000 or round == 3) break;
        var changed = false;
        for (d.edges) |*e| {
            const next = e.routed and (round == 0 or e.plain);
            changed = changed or next != e.plain;
            e.plain = next;
        }
        if (!changed) return;
    }
    for (d.edges) |e| if (e.plain and !e.routed) {
        for (d.edges) |*v| v.plain = false;
        _ = try place(a, d);
        break;
    };
}
fn midpoint(u: Point, v: Point) Point {
    return point((u.x + v.x) / 2, (u.y + v.y) / 2);
}
fn move(p: Point, dir: Point, dist: f64) Point {
    return point(p.x + dir.x * dist, p.y + dir.y * dist);
}
fn unit(u: Point, v: Point) Point {
    return if (@abs(v.x - u.x) < 0.01 or @abs(v.y - u.y) >= 0.01) point(0, std.math.sign(v.y - u.y)) else point(std.math.sign(v.x - u.x), 0);
}
fn distance(u: Point, v: Point) f64 {
    return @abs(u.x - v.x) + @abs(u.y - v.y);
}
const Rect = struct {
    left: f64,
    right: f64,
    top: f64,
    bottom: f64,
    fn line(u: Point, v: Point, m: f64) Rect {
        return .{ .left = @min(u.x, v.x) - m, .right = @max(u.x, v.x) + m, .top = @min(u.y, v.y) - m, .bottom = @max(u.y, v.y) + m };
    }
    fn box(p: Point, size: Point, m: f64) Rect {
        return line(move(p, size, -0.5), move(p, size, 0.5), m);
    }
    fn overlaps(r: Rect, b: Rect) bool {
        return r.right > b.left and r.left < b.right and r.bottom > b.top and r.top < b.bottom;
    }
    fn clear(r: Rect, d: Diagram, e: *Edge, ends: bool) bool {
        for (d.nodes, 0..) |t, i| if ((ends or (i != e.from and i != e.to)) and r.overlaps(box(t.pos, t.size, 4))) return false;
        for (d.edges) |*o| if (o != e and o.from != o.to and o.size.x > 0 and r.overlaps(box(o.label, o.size, 0))) return false;
        return true;
    }
    fn crossings(r: Rect, d: Diagram, e: *Edge) f64 {
        var n: f64 = 0;
        for (d.edges) |*o| {
            if (o == e or o.from == o.to) continue;
            for (o.route[1..], 0..) |v, i| if (r.overlaps(line(o.route[i], v, 0))) {
                n += 1;
                break;
            };
        }
        return n;
    }
};
fn retraces(d: Diagram, e: *Edge, u: Point, v: Point) bool {
    const vert = @abs(u.x - v.x) < 0.5;
    const r = Rect.line(u, v, 0);
    for (d.edges) |o| {
        if (o.from == o.to or o.from == e.from or o.to == e.to) continue;
        for (o.route[1..], 0..) |p, i| {
            const b = Rect.line(o.route[i], p, 0);
            if (vert) {
                if (@abs(b.left - u.x) < 4 and @abs(b.right - u.x) < 4 and @min(r.bottom, b.bottom) - @max(r.top, b.top) > 1) return true;
            } else if (@abs(b.top - u.y) < 4 and @abs(b.bottom - u.y) < 4 and @min(r.right, b.right) - @max(r.left, b.left) > 1) return true;
        }
    }
    return false;
}
fn attempt(a: Allocator, d: Diagram, e: *Edge, path: []const Point) !bool {
    var longest: f64 = -1;
    var label = zero;
    for (path[1..], 0..) |v, i| {
        const u = path[i];
        if (!Rect.line(u, v, if (path.len == 3) 2 else 1).clear(d, e, false) or retraces(d, e, u, v)) return false;
        if (e.size.x == 0) continue;
        const run = distance(u, v);
        if (run <= longest or run < 8 + if (u.x != v.x) e.size.x else e.size.y) continue;
        const p = midpoint(u, v);
        const r = Rect.box(p, e.size, 0);
        if (r.left < 0 or r.right > d.breadth or r.top < 0 or r.bottom > d.length or !r.clear(d, e, true) or r.crossings(d, e) > 0) continue;
        longest = run;
        label = p;
    }
    if (e.size.x > 0 and longest < 0) return false;
    e.label = label;
    e.routed = true;
    const way = try a.alloc(Point, path.len * 3);
    way[0] = path[0];
    var n: usize = 1;
    for (path[1..], 0..) |v, i| {
        const u = path[i];
        const dir = unit(u, v);
        const first: f64 = if (i > 0) 20 else 0;
        const last: f64 = if (i + 2 < path.len) 20 else 0;
        if (distance(u, v) > first + last + 1) {
            if (first > 0) {
                way[n] = move(u, dir, 20);
                n += 1;
            }
            if (last > 0) {
                way[n] = move(v, dir, -20);
                n += 1;
            }
        }
        way[n] = v;
        n += 1;
    }
    e.route = way[0..n];
    return true;
}
fn meets(d: Diagram, e: *Edge, p: Point) f64 {
    var n: f64 = 0;
    for (d.edges) |*o| {
        if (e == o or o.from == o.to) continue;
        for ([_]Point{ o.route[0], o.route[o.route.len - 1] }) |q| if (@abs(q.x - p.x) < 1 and @abs(q.y - p.y) < 1) {
            n += 1;
            break;
        };
    }
    return n;
}

// Prefer a single corner. If blocked, compare routes along both lane margins.
fn handoff(a: Allocator, d: Diagram, e: *Edge, around: bool) !void {
    const src = d.nodes[e.from];
    const dst = d.nodes[e.to];
    const u = src.pos;
    const v = dst.pos;
    if (src.lane == dst.lane or @abs(v.x - u.x) < 1) return;
    const dx = std.math.sign(v.x - u.x);
    const dy = std.math.sign(v.y - u.y);
    if (try attempt(a, d, e, &.{ point(u.x + dx * src.size.x / 2, u.y), point(v.x, u.y), point(v.x, v.y - dy * dst.size.y / 2) })) return;
    if (try attempt(a, d, e, &.{ point(u.x, u.y + dy * src.size.y / 2), point(u.x, v.y), point(v.x - dx * dst.size.x / 2, v.y) }) or !around) return;
    const Way = struct {
        cost: f64,
        path: [4]Point,
        fn less(_: void, l: @This(), r: @This()) bool {
            return l.cost < r.cost;
        }
    };
    var ways: [4]Way = undefined;
    var n: usize = 0;
    for ([_]usize{ @max(src.lane, dst.lane), @min(src.lane, dst.lane) }) |k| {
        const lane = d.lanes[k];
        for ([_]f64{ lane.start + 10, lane.start + lane.size - 10 }) |x| {
            if (@abs(x - u.x) < src.size.x / 2 + 4 or @abs(x - v.x) < dst.size.x / 2 + 4) continue;
            const path = [_]Point{ point(u.x + std.math.sign(x - u.x) * src.size.x / 2, u.y), point(x, u.y), point(x, v.y), point(v.x + std.math.sign(x - v.x) * dst.size.x / 2, v.y) };
            var cost = (meets(d, e, path[0]) + meets(d, e, path[3])) * 1e6;
            for (path[1..], 0..) |p, i| cost += Rect.line(path[i], p, 0).crossings(d, e) * 1e6 + distance(path[i], p);
            ways[n] = .{ .cost = cost, .path = path };
            n += 1;
        }
    }
    mem.sort(Way, ways[0..n], {}, Way.less);
    for (ways[0..n]) |way| if (try attempt(a, d, e, &way.path)) return;
}

const Shape = enum { rect, rounded, stadium, circle, diamond, hexagon, double_circle, subroutine, cylinder, square };
fn localShape(shape: flow.Shape) ?Shape {
    return std.meta.stringToEnum(Shape, @tagName(shape));
}
const Size = struct { w: f64, h: f64 };
fn cap(w: f64) f64 {
    return @min(12, @max(6, w / 14));
}
fn nodeSize(node: flow.Node) !Size {
    const text = Size{ .w = metrics.width(node.label, 16, 0), .h = 24 };
    if (text.w > metrics.flowchartWrap()) return error.UnsupportedSyntax;
    const w = text.w + 36;
    const h = text.h + 24;
    return switch (localShape(node.shape) orelse return error.UnsupportedSyntax) {
        .rect, .rounded, .square => .{ .w = @max(48, w), .h = h },
        .stadium => .{ .w = w + h / 2 - 8, .h = h },
        .subroutine => .{ .w = w + 16, .h = h },
        .hexagon => .{ .w = w + h / 2, .h = h },
        .cylinder => .{ .w = @max(w, 56), .h = h + 2 * cap(@max(w, 56)) },
        .diamond => .{ .w = text.w + 16 + 1.6 * (text.h + 8), .h = (text.w + 16) / 1.6 + text.h + 8 },
        .circle, .double_circle => blk: {
            const extra: f64 = if (node.shape == .circle) 16 else 26;
            const d = @max(28, @sqrt(text.w * text.w + text.h * text.h)) + extra;
            break :blk .{ .w = d, .h = d };
        },
    };
}

const surface = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const outline = " fill=\"none\" stroke=\"var(--_b)\"/>";

fn usesRadius(shape: flow.Shape) bool {
    return shape == .rect or shape == .square or shape == .subroutine;
}

fn shapeName(shape: flow.Shape) []const u8 {
    return switch (localShape(shape) orelse unreachable) {
        .square, .rect => "rect",
        .rounded => "rounded",
        .stadium => "stadium",
        .circle => "circle",
        .double_circle => "dbl-circ",
        .diamond => "diam",
        .hexagon => "hex",
        .subroutine => "fr-rect",
        .cylinder => "cyl",
    };
}

fn shapeSvg(out: *Writer, shape: flow.Shape, box: flow.Box, css: Text) !void {
    const x = box.width / 2;
    const y = box.height / 2;
    switch (localShape(shape) orelse unreachable) {
        .circle, .double_circle => {
            try coords(out, "<circle r=\"#\"" ++ surface ++ "/>", .{x});
            if (shape == .double_circle) try coords(out, "<circle r=\"#\"" ++ outline, .{x - 5});
        },
        .diamond => try coords(out, "<polygon points=\"0,# #,0 0,# #,0\"" ++ surface ++ "/>", .{ -y, x, y, -x }),
        .hexagon => try coords(out, "<polygon points=\"#,# #,# #,0 #,# #,# #,0\"" ++ surface ++ "/>", .{ 12 - x, -y, x - 12, -y, x, x - 12, y, 12 - x, y, -x }),
        .cylinder => {
            const r = cap(box.width);
            const h = y - r;
            try coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#V#A#,# 0 0 1 #,#Z\"" ++ surface ++ "/>", .{ -x, -h, x, r, x, -h, h, x, r, -x, h });
            try coords(out, "<path d=\"M#,#A#,# 0 0 0 #,#\"" ++ outline, .{ -x, -h, x, r, x, -h });
        },
        .rect, .square, .subroutine, .rounded, .stadium => {
            try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -x, -y, box.width, box.height });
            if (!usesRadius(shape)) try coords(out, " rx=\"#\"", .{if (shape == .rounded) y / 2 else y});
            try out.writeAll(surface);
            if (usesRadius(shape) or css.len > 0) {
                try out.writeAll(" style=\"");
                if (usesRadius(shape)) try out.writeAll("rx:var(--_r)");
                if (css.len > 0) {
                    if (usesRadius(shape)) try out.writeByte(';');
                    try svg.escape(out, css);
                }
                try out.writeByte('"');
            }
            try out.writeAll("/>");
            if (shape == .subroutine) try coords(out, "<path d=\"M#,#V#M#,#V#\"" ++ outline, .{ 8 - x, -y, y, x - 8, -y, y });
        },
    }
}

fn edgeId(out: *Writer, graph: flow.Graph, index: usize) !void {
    const edge = graph.edges[index];
    if (edge.id) |id| return svg.escape(out, id);
    var ordinal: usize = 0;
    for (graph.edges[0..index]) |prior| {
        if (prior.from == edge.from and prior.to == edge.to) ordinal += 1;
    }
    try out.writeAll("L_");
    try svg.escape(out, graph.nodes[edge.from].id);
    try out.writeByte('_');
    try svg.escape(out, graph.nodes[edge.to].id);
    try out.print("_{d}", .{if (ordinal == 0) 0 else ordinal + 1});
}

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

fn trim(marker: flow.Marker) f64 {
    return switch (marker) {
        .none => 0,
        .point => 7,
        .circle => 8,
        .cross => 4,
    };
}

fn markerSvg(out: *Writer, marker: flow.Marker, tip: Point, dx: f64, dy: f64) !void {
    if (marker == .none) return;
    const x = tip.x - 4 * dx;
    const y = tip.y - 4 * dy;
    switch (marker) {
        .none => unreachable,
        .point => {
            const bx = tip.x - 8 * dx;
            const by = tip.y - 8 * dy;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ tip.x, tip.y, bx - dy * 3.36, by + dx * 3.36, bx + dy * 3.36, by - dx * 3.36 });
        },
        .circle => try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ x, y }),
        .cross => {
            const a = (dx - dy) * 3.5;
            const b = (dx + dy) * 3.5;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ x - a, y - b, x + a, y + b, x - b, y + a, x + b, y - a });
        },
    }
}

fn turn(route: []const Point, i: usize) bool {
    if (i == 0 or i + 1 >= route.len) return false;
    const u = route[i - 1];
    const v = route[i];
    const w = route[i + 1];
    return aligned(u, v) and aligned(v, w) and distance(u, v) >= 0.01 and distance(v, w) >= 0.01 and ((@abs(u.x - v.x) < 0.01) != (@abs(v.x - w.x) < 0.01));
}
fn reach(d: Diagram, node: usize, p: Point) f64 {
    var max: f64 = 0;
    for (d.edges, d.graph.edges) |e, link| {
        if (e.from == e.to) continue;
        if (e.from == node and distance(e.route[0], p) < 0.01) max = @max(max, trim(link.start));
        if (e.to == node and distance(e.route[e.route.len - 1], p) < 0.01) max = @max(max, trim(link.end));
    }
    return if (max > 0) max + 6 else 0;
}
fn lead(path: *std.ArrayList(Point), marker: flow.Marker, clearance: f64) void {
    const n = path.items.len;
    const end = path.items[n - 1];
    const prev = path.items[n - 2];
    const dir = unit(prev, end);
    const tip = move(end, dir, -trim(marker));
    path.items[n - 1] = tip;
    if (clearance <= trim(marker) or (aligned(prev, tip) and !turn(path.items, n - 2))) return;
    const length = @abs((tip.x - prev.x) * dir.x) + @abs((tip.y - prev.y) * dir.y);
    const room = @min(@max(0, clearance - 6 - trim(marker)), length / 4);
    const run = room + @min(clearance - trim(marker) - room, (length - room) / 4);
    if (run >= 1) {
        path.items[n - 1] = move(tip, dir, -run);
        path.appendAssumeCapacity(tip);
    }
}
fn writePath(a: Allocator, out: *Writer, d: Diagram, e: Edge, link: flow.Edge) !void {
    var path = try std.ArrayList(Point).initCapacity(a, e.route.len + 2);
    path.appendSliceAssumeCapacity(e.route);
    const last = e.route.len - 1;
    // Routing reserves space around loops. Connect to the actual node inside it.
    for ([_]usize{ e.from, e.to }, [_]usize{ 0, last }) |id, index| {
        const node = d.nodes[id];
        const delta = path.items[index].x - node.pos.x;
        if (@abs(delta) > 0.01) path.items[index].x -= std.math.sign(delta) * node.loop_pad;
    }
    for (path.items) |*p| p.* = d.screen(p.*);
    const end = d.orient(path.items[last]);
    const start = d.orient(path.items[0]);
    const sd = unit(path.items[1], path.items[0]);
    const ed = unit(path.items[last - 1], path.items[last]);
    const s = d.orient(sd);
    const t = d.orient(ed);
    lead(&path, link.end, reach(d, e.to, e.route[last]));
    mem.reverse(Point, path.items);
    lead(&path, link.start, reach(d, e.from, e.route[0]));
    mem.reverse(Point, path.items);
    const route = path.items;
    var at = route[0];
    const begin = d.orient(at);
    try coords(out, "<path d=\"M#,#", .{ begin.x, begin.y });
    for (route[1..], 1..) |p, i| {
        const prev = route[i - 1];
        if (!turn(route, i)) {
            if (i + 1 < route.len and aligned(prev, p) and aligned(p, route[i + 1]) and (p.x - prev.x) * (route[i + 1].x - p.x) + (p.y - prev.y) * (route[i + 1].y - p.y) > 0) continue;
            try segment(out, d.orient(at), d.orient(p), !d.side);
            at = p;
            continue;
        }
        const next = route[i + 1];
        const u = unit(prev, p);
        const v = unit(p, next);
        const before = distance(prev, p) / @as(f64, if (turn(route, i - 1)) 2 else 1);
        const after = distance(p, next) / @as(f64, if (turn(route, i + 1)) 2 else 1);
        try segment(out, d.orient(at), d.orient(move(p, u, -before)), !d.side);
        at = move(p, v, after);
        const q = d.orient(at);
        const c1 = d.orient(move(p, u, -before * 0.38));
        const c2 = d.orient(move(p, v, after * 0.38));
        try coords(out, "C#,# #,# #,#", .{ c1.x, c1.y, c2.x, c2.y, q.x, q.y });
    }
    try strokeEnd(out, link);
    try markerSvg(out, link.start, start, s.x, s.y);
    try markerSvg(out, link.end, end, t.x, t.y);
}
fn strokeEnd(out: *Writer, link: flow.Edge) !void {
    try out.writeByte('"');
    switch (link.stroke) {
        .normal => {},
        .dotted => try out.writeAll(" stroke-dasharray=\"3 4\""),
        .thick => try out.writeAll(" stroke-width=\"2.5\""),
        .invisible => unreachable,
    }
    try out.writeAll("/>");
}
fn writeLoop(out: *Writer, d: Diagram, e: *Edge, link: flow.Edge) !void {
    const node = d.nodes[e.from];
    const size = try nodeSize(d.graph.nodes[e.from]);
    const dims = d.axes(size.w, size.h);
    const spread = @min(dims.y / 2 - 4, 8 + 6 * num(e.loop_index));
    const r = 26 + 8 * num(e.loop_index);
    const len = @sqrt(r * r + spread * spread);
    const base = move(d.project(node.pos), d.axes(1, 0), dims.x / 2);
    const start = move(base, d.axes(0, 1), -spread);
    const end = move(base, d.axes(0, 1), spread);
    const dir = d.axes(-r / len, -spread / len);
    const tip = move(end, dir, -trim(link.end));
    const c1 = move(base, d.axes(r, -2 * spread), 1);
    const c2 = move(base, d.axes(r, 2 * spread), 1);
    e.label = point(node.pos.x + dims.x / 2 + r + 4 + e.size.x / 2, node.pos.y);
    try coords(out, "<path d=\"M#,#C#,# #,# #,#", .{ start.x, start.y, c1.x, c1.y, c2.x, c2.y, tip.x, tip.y });
    try strokeEnd(out, link);
    const sd = d.axes(-1, 0);
    try markerSvg(out, link.start, start, sd.x, sd.y);
    try markerSvg(out, link.end, end, dir.x, dir.y);
}
fn writeEdges(a: Allocator, out: *Writer, d: Diagram) !void {
    var opened = false;
    for (d.edges, d.graph.edges, 0..) |e, link, i| {
        if (link.stroke == .invisible) continue;
        if (!opened) try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        opened = true;
        try out.writeAll("<g class=\"pele-edge\" data-id=\"");
        try edgeId(out, d.graph, i);
        try out.writeAll("\">");
        if (e.from == e.to) try writeLoop(out, d, &d.edges[i], link) else try writePath(a, out, d, e, link);
        try out.writeAll("</g>");
    }
    if (opened) try out.writeAll("</g>");
    opened = false;
    for (d.edges, d.graph.edges, 0..) |e, link, i| {
        if (link.label.len == 0) continue;
        if (!opened) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        opened = true;
        const p = d.project(e.label);
        const w = metrics.width(link.label, 14, 0) + 8;
        try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try edgeId(out, d.graph, i);
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ p.x - w / 2, p.y - 10.5, w, p.x, p.y + 4.9 });
        try svg.escape(out, link.label);
        try out.writeAll("</text></g>");
    }
    if (opened) try out.writeAll("</g>");
}
fn writeLanes(out: *Writer, d: Diagram) !void {
    if (d.lanes.len == 0) return;
    try out.writeAll("<g class=\"pele-clusters\">");
    for (0..d.lanes.len) |i| {
        const l = d.lanes[d.lanes.len - 1 - i];
        const origin = d.axes(l.start + 8, 8);
        const size = d.axes(l.size, d.length);
        const band = d.axes(l.size, d.head);
        const center = move(origin, band, 0.5);
        try out.writeAll("<g class=\"pele-cluster pele-lane\" data-id=\"");
        try svg.escape(out, l.id);
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"none\" stroke=\"var(--_b)\"/>", .{ origin.x, origin.y, size.x, size.y });
        try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\" stroke=\"var(--_b)\"/>", .{ origin.x, origin.y, band.x, band.y });
        if (l.label.len > 0) {
            if (d.side) try coords(out, "<g transform=\"rotate(-90 # #)\">", .{ center.x, center.y });
            try coords(out, "<text class=\"pele-cluster-label\" fill=\"var(--_m)\" x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ center.x, center.y + 5.6 });
            try svg.escape(out, l.label);
            try out.writeAll("</text>");
            if (d.side) try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</g>");
}
fn writeNodes(out: *Writer, d: Diagram) !void {
    if (d.nodes.len == 0) return;
    try out.writeAll("<g class=\"pele-nodes\">");
    for (d.nodes, d.graph.nodes, d.styles) |t, node, s| {
        const p = d.project(t.pos);
        const dims = try nodeSize(node);
        const size = point(dims.w, dims.h);
        try out.print("<g class=\"pele-node pele-shape-{s}", .{shapeName(node.shape)});
        if (s.name.len > 0) {
            try out.writeByte(' ');
            try svg.escape(out, s.name);
        }
        try out.writeAll("\" data-id=\"");
        try svg.escape(out, node.id);
        try coords(out, "\" transform=\"translate(#,#)\">", .{ p.x, p.y });
        try shapeSvg(out, node.shape, .{ .x = p.x, .y = p.y, .width = size.x, .height = size.y }, s.shape);
        try out.writeAll("<text class=\"pele-label\"");
        if (s.text.len > 0) try out.print(" style=\"fill:{s};\"", .{s.text});
        const y = 5.6 + if (node.shape == .cylinder) cap(size.x) / 2 else 0;
        try coords(out, " x=\"0\" y=\"#\" text-anchor=\"middle\">", .{y});
        try svg.escape(out, node.label);
        try out.writeAll("</text></g>");
    }
    try out.writeAll("</g>");
}
pub fn render(temp: Allocator, source: Text, out: *Writer) !@import("root.zig").Metadata {
    var d = parse(temp, source) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.UnsupportedSyntax,
    };
    if (d.lanes.len > 0) try layout(temp, &d);
    const size = d.axes(@ceil(d.breadth + 16), @ceil(d.length + 16));
    const radius = for (d.graph.nodes) |node| {
        if (usesRadius(node.shape)) break true;
    } else false;
    var buf: [2048]u8 = undefined;
    var head = Writer.fixed(&buf);
    try svg.begin(&head, "swimlane", size.x, size.y, .{ .radius = radius });
    try out.writeAll(head.buffered()[0 .. head.end - 1]);
    if (d.title.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
    if (d.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
    try out.writeByte('>');
    if (d.title.len > 0) {
        try out.writeAll("<title id=\"pele-title\">");
        try svg.escape(out, d.title);
        try out.writeAll("</title>");
    }
    if (d.desc.len > 0) {
        try out.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(out, d.desc);
        try out.writeAll("</desc>");
    }
    try writeLanes(out, d);
    try writeEdges(temp, out, d);
    try writeNodes(out, d);
    try out.writeAll("</svg>");
    return .{ .type = "swimlane", .mermaidType = "swimlane", .width = size.x, .height = size.y };
}

test "swimlane assigns loose nodes their own lane and escapes titles and labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(arena.allocator());
    const result = try render(arena.allocator(), "swimlane-beta LR\naccTitle: Eat & drink\nsubgraph Ops [A & B]\nx[Food & drink]\nend\nx -->|ok| y", &out.writer);
    try std.testing.expectEqualStrings("swimlane", result.mermaidType);
    try std.testing.expectEqual(322, result.width);
    try std.testing.expectEqual(208, result.height);
    const text = out.written();
    for ([_]Text{ "__swimlane_default__", ">Eat &amp; drink</title>", ">A &amp; B</text>", ">Food &amp; drink</text>", "rotate(-90 28 152)", "translate(265.49,56)", ">ok</text>" }) |part| try std.testing.expect(mem.find(u8, text, part) != null);
}

test "swimlane reversed cycle leaves space beside a returning marker" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(arena.allocator());
    const result = try render(arena.allocator(), "swimlane-beta BT\nsubgraph Top\na --> b --> c\nc --> a\nend", &out.writer);
    try std.testing.expectEqual(128, result.width);
    try std.testing.expectEqual(344, result.height);
    try std.testing.expect(mem.find(u8, out.written(), "M72,264L72,251C72,240 56,240 56,229L56,223") != null);
    try std.testing.expect(mem.find(u8, out.written(), "L_c_a_0") != null);
}

test "swimlane self-loop reserves space for the label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(arena.allocator());
    const result = try render(arena.allocator(), "swimlane-beta\na -->|again| a", &out.writer);
    try std.testing.expectEqual(257, result.width);
    try std.testing.expect(mem.find(u8, out.written(), "M152.24,82C178.24,74 178.24,106 158.93,100.06") != null);
}

test "swimlane rejects malformed groups, extreme spans and unsafe style values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(arena.allocator());
    for ([_]Text{ "subgraph Open\nx", "end", "subgraph missing [title", "A -->", "A -------------------------------------------------------------> B", "classDef bad fill:url(external)\nA\nclass A bad" }) |body| {
        const input = try mem.concat(arena.allocator(), u8, &.{ "swimlane-beta\n", body });
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), input, &out.writer));
    }
    try std.testing.expectEqual(0, out.written().len);
}

test "swimlane handoff leaves the shape inside the loop reserve" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out: Writer.Allocating = .init(arena.allocator());
    const result = try render(arena.allocator(), "swimlane-beta LR\nsubgraph Alpha\na\nend\nsubgraph Beta\nb\nend\na -->|again| a\na --> b", &out.writer);
    try std.testing.expectEqual(318, result.height);
    try std.testing.expect(mem.find(u8, out.written(), "M96,135L96,242C96,254.4 103.6,262 116,262L129,262") != null);
}

test "swimlane mono preview admits node and edge labels within the host wrap width" {
    const a = std.testing.allocator;
    const source =
        \\swimlane-beta LR
        \\subgraph Support
        \\  classify{Can support solve it?}
        \\  respond[Respond to customer]
        \\end
        \\classify -->|Send message to customer| respond
    ;
    const bytes = try @import("root.zig").renderPng(a, a, source, .{ .monospace = true });
    defer a.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n"));
}
