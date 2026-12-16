const std = @import("std");
const Allocator = std.mem.Allocator;
const Graph = @This();
const Adj = struct { other: usize, offset: f64, other_offset: f64, blocked: bool = false };
const Kind = enum { node, port, bend, label };
const Vertex = struct {
    kind: Kind,
    rank: usize,
    cross: f64,
    pos: usize = 0,
    visited: bool = false,
    key: f64 = 0,
    y: f64 = 0,
    pred: std.ArrayList(Adj) = .empty,
    succ: std.ArrayList(Adj) = .empty,
    fn dummy(v: Vertex) bool {
        return v.kind == .bend or v.kind == .label;
    }
};
const Band = struct { ids: std.ArrayList(usize) = .empty, x: f64 = 0, depth: f64 = 0, empty: bool = true, has_node: bool = false };
const Constraint = struct { to: usize, d: f64 };
const Block = struct { root: usize, shift: f64 = 0, x: f64 = 0, in: usize = 0, out: std.ArrayList(Constraint) = .empty };
a: Allocator,
spacing: f64,
bands: []Band,
vertices: std.ArrayList(Vertex) = .empty,
pub fn init(a: Allocator, count: usize, spacing: f64) !Graph {
    const bands = try a.alloc(Band, count);
    @memset(bands, .{});
    return .{ .a = a, .bands = bands, .spacing = spacing };
}
pub fn add(g: *Graph, kind: Kind, rank: usize, depth: f64, cross: f64) !usize {
    if (rank >= g.bands.len or g.vertices.items.len >= 4096) return error.UnsupportedSyntax;
    const id = g.vertices.items.len;
    try g.vertices.append(g.a, .{ .kind = kind, .rank = rank, .cross = cross });
    const b = &g.bands[rank];
    b.depth = @max(b.depth, depth);
    if (kind != .bend) b.empty = false;
    if (kind == .node) b.has_node = true;
    return id;
}
pub fn connect(g: *Graph, from: usize, to: usize, dx: f64, dy: f64) !void {
    const vs = g.vertices.items;
    if (vs[from].rank + 1 != vs[to].rank) return error.UnsupportedSyntax;
    try vs[from].succ.append(g.a, .{ .other = to, .offset = dx, .other_offset = dy });
    try vs[to].pred.append(g.a, .{ .other = from, .offset = dy, .other_offset = dx });
}
fn byPlace(vs: []Vertex, a: Adj, b: Adj) bool {
    return vs[a.other].pos < vs[b.other].pos;
}
fn byKey(vs: []Vertex, a: usize, b: usize) bool {
    return vs[a].key < vs[b].key;
}
fn place(vs: []Vertex, ids: []usize) void {
    for (ids, 0..) |id, i| vs[id].pos = i;
}
fn f(i: usize) f64 {
    return @floatFromInt(i);
}
fn ordering(g: *Graph) !void {
    const vs = g.vertices.items;
    var stack: std.ArrayList(usize) = .empty;
    for (0..g.bands.len) |r| for (vs, 0..) |v, id| {
        if (v.rank != r or v.visited) continue;
        try stack.append(g.a, id);
        while (stack.pop()) |i| {
            const u = &vs[i];
            if (u.visited) continue;
            u.visited = true;
            const band = &g.bands[u.rank];
            u.pos = band.ids.items.len;
            try band.ids.append(g.a, i);
            var j = u.succ.items.len;
            while (j > 0) {
                j -= 1;
                try stack.append(g.a, u.succ.items[j].other);
            }
        }
    };
    // Fixed boundary offsets distinguish endpoints even when several edges
    // terminate on the same group. Propagate that order back along the paths.
    for (0..g.bands.len) |step| {
        const b = g.bands[g.bands.len - 1 - step];
        if (b.ids.items.len < 2) continue;
        var mixed = false;
        for (b.ids.items) |id| {
            const v = &vs[id];
            v.key = f(v.pos);
            if (v.succ.items.len == 0) continue;
            var key: f64 = 0;
            for (v.succ.items) |edge| {
                const u = vs[edge.other];
                key += f(u.pos) + edge.other_offset / @max(1, u.cross);
                if (edge.other_offset != 0 or u.key != f(u.pos)) mixed = true;
            }
            v.key = key / f(v.succ.items.len);
        }
        if (mixed) {
            std.mem.sort(usize, b.ids.items, vs, byKey);
            place(vs, b.ids.items);
        }
    }
    for (vs) |v| {
        std.mem.sort(Adj, v.pred.items, vs, byPlace);
        std.mem.sort(Adj, v.succ.items, vs, byPlace);
    }
    // A real edge cannot align across an inner segment of a long edge.
    for (g.bands[1..]) |band| {
        var lo: usize = 0;
        var scan: usize = 0;
        for (band.ids.items, 0..) |id, j| {
            const v = vs[id];
            const inner = v.dummy() and vs[v.pred.items[0].other].dummy();
            if (!inner and j + 1 < band.ids.items.len) continue;
            const hi = if (inner) vs[v.pred.items[0].other].pos else vs.len;
            for (band.ids.items[scan .. j + 1]) |cur| for (vs[cur].pred.items) |*e| {
                const u = vs[e.other];
                if ((u.pos < lo or u.pos > hi) and !(u.dummy() and vs[cur].dummy())) {
                    e.blocked = true;
                    for (u.succ.items) |*s| if (s.other == cur) {
                        s.blocked = true;
                    };
                }
            };
            lo = hi;
            scan = j + 1;
        }
    }
}
fn gap(g: Graph, i: usize) f64 {
    const v = g.vertices.items[i];
    return (v.cross + if (v.kind == .node) g.spacing else @as(f64, 16)) / 2;
}
fn compact(g: *Graph, forward: bool, reverse: bool, values: []f64) !void {
    const vs = g.vertices.items;
    const blocks = try g.a.alloc(Block, vs.len);
    for (blocks, 0..) |*b, i| b.* = .{ .root = i };
    for (0..g.bands.len) |step| {
        const ids = g.bands[if (forward) step else g.bands.len - 1 - step].ids.items;
        var next: usize = 0;
        for (0..ids.len) |j| {
            const id = ids[if (reverse) ids.len - 1 - j else j];
            const v = vs[id];
            const adj = if (forward) v.pred.items else v.succ.items;
            if (adj.len == 0) continue;
            for ([_]bool{ false, true }) |second| {
                const edge = adj[if (reverse != second) adj.len / 2 else (adj.len - 1) / 2];
                const other = vs[edge.other];
                const pos = if (reverse) vs.len - 1 - other.pos else other.pos;
                if (edge.blocked or pos < next) continue;
                blocks[id].root = blocks[edge.other].root;
                blocks[id].shift = blocks[edge.other].shift + edge.other_offset - edge.offset;
                next = pos + 1;
                break;
            }
        }
    }
    for (g.bands) |band| {
        const ids = band.ids.items;
        if (ids.len < 2) continue;
        for (ids[0 .. ids.len - 1], ids[1..]) |left, right| {
            const from = blocks[if (reverse) right else left].root;
            const to = blocks[if (reverse) left else right].root;
            const d = g.gap(left) + g.gap(right) + blocks[left].shift - blocks[right].shift;
            try blocks[from].out.append(g.a, .{ .to = to, .d = d });
            blocks[to].in += 1;
        }
    }
    var queue: std.ArrayList(usize) = .empty;
    for (blocks, 0..) |b, i| if (b.root == i and b.in == 0) try queue.append(g.a, i);
    var k: usize = 0;
    while (k < queue.items.len) : (k += 1) {
        const cur = blocks[queue.items[k]];
        for (cur.out.items) |edge| {
            const dest = &blocks[edge.to];
            dest.x = @max(dest.x, cur.x + edge.d);
            dest.in -= 1;
            if (dest.in == 0) try queue.append(g.a, edge.to);
        }
    }
    while (k > 0) {
        k -= 1;
        const b = &blocks[queue.items[k]];
        if (b.out.items.len == 0) continue;
        var least = std.math.inf(f64);
        for (b.out.items) |edge| least = @min(least, blocks[edge.to].x - edge.d);
        b.x = @max(b.x, least);
    }
    for (blocks, values) |b, *x| {
        const pos = blocks[b.root].x;
        x.* = (if (reverse) -pos else pos) + b.shift;
    }
}
pub fn position(g: *Graph) !void {
    const vs = g.vertices.items;
    if (vs.len == 0) return;
    try g.ordering();
    var values: [4][]f64 = undefined;
    var lows: [4]f64 = undefined;
    var highs: [4]f64 = undefined;
    var best: usize = 0;
    for (0..4) |i| {
        values[i] = try g.a.alloc(f64, vs.len);
        try g.compact(i < 2, i % 2 == 1, values[i]);
        lows[i] = std.math.inf(f64);
        highs[i] = -lows[i];
        for (vs, values[i]) |v, x| {
            lows[i] = @min(lows[i], x - v.cross / 2);
            highs[i] = @max(highs[i], x + v.cross / 2);
        }
        if (highs[i] - lows[i] < highs[best] - lows[best]) best = i;
    }
    for (vs, 0..) |*v, i| {
        var xs: [4]f64 = undefined;
        for (0..4) |j| xs[j] = values[j][i] + if (j % 2 == 0) lows[best] - lows[j] else highs[best] - highs[j];
        std.mem.sort(f64, &xs, {}, std.sort.asc(f64));
        v.y = (xs[1] + xs[2]) / 2;
    }
}
