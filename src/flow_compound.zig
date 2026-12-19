const std = @import("std");
const f = @import("flowchart.zig");
const flat = @import("layout.zig");
const shapes = @import("flow_shapes.zig");
const text = @import("flow_text.zig");
const Allocator = std.mem.Allocator;
const Point = f.Point;
const Bounds = struct { w: f64, h: f64 };
const Kind = enum { node, entry, exit, bend };
const Vertex = struct {
    id: ?usize = null,
    kind: Kind = .node,
    w: f64 = 0,
    h: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    rank: usize = 0,
    pos: usize = 0,
    span: f64 = 0,
    adj: [2]std.ArrayList(Neighbour) = .{ .empty, .empty },
    order: f64 = 0,
    state: enum { fresh, active, done } = .fresh,
    fn room(v: Vertex) f64 {
        return v.w / 2 + @as(f64, if (v.kind == .node) 20 else 8);
    }
};
const Arc = struct {
    edge: usize,
    from: usize,
    to: usize,
    reverse: bool = false,
    inner: bool,
    dx: [2]f64 = .{ 0, 0 },
    fixed: [2]bool = .{ false, false },
    chain: []usize = &.{},
    path: []Point = &.{},
    label: Point = .{ .x = 0, .y = 0 },
    fn flip(e: *Arc) void {
        std.mem.swap(usize, &e.from, &e.to);
        e.reverse = true;
    }
};
const Rank = struct {
    items: std.ArrayList(usize) = .empty,
    depth: f64 = 0,
    head: f64 = 0,
    bottom: f64 = 0,
};
fn num(n: usize) f64 {
    return @floatFromInt(n);
}
fn sideways(d: f.Direction) bool {
    return d == .left_right or d == .right_left;
}
const Level = struct {
    dir: f.Direction,
    parent: ?usize,
    vs: std.ArrayList(Vertex) = .empty,
    arcs: std.ArrayList(Arc) = .empty,
    ranks: []Rank = &.{},
    stride: usize = 1,
    low: f64 = 0,
    length: f64 = 0,
    pad: Point = .{ .x = 0, .y = 0 },
    fn passThrough(l: *const Level, v: Vertex) bool {
        return v.kind == .bend and v.w == 0 and (v.rank % l.stride != 0 or l.ranks[v.rank].depth == 0);
    }
    fn project(l: *const Level, x: f64, y: f64) Point {
        const along = if (l.dir == .bottom_up or l.dir == .right_left) l.length - y else y;
        const across = x - l.low;
        return .{ .x = l.pad.x + if (sideways(l.dir)) along else across, .y = l.pad.y + if (sideways(l.dir)) across else along };
    }
    fn visit(l: *Level, v: usize, queue: *std.ArrayList(usize)) void {
        l.vs.items[v].state = .active;
        for (l.arcs.items) |*e| {
            if (e.from != v or e.reverse) continue;
            switch (l.vs.items[e.to].state) {
                .fresh => l.visit(e.to, queue),
                .active => e.flip(),
                .done => {},
            }
        }
        l.vs.items[v].state = .done;
        queue.appendAssumeCapacity(v);
    }
};
const World = struct {
    a: Allocator,
    g: f.Graph,
    levels: []Level,
    boxes: []f.Box,
    backward: []bool,
    budget: usize = 8192,
    fn owner(w: World, node: usize, parent: ?usize) ?usize {
        var id = node;
        while (w.g.nodes[id].parent != parent) id = w.g.nodes[id].parent orelse return null;
        return id;
    }
    fn build(w: *World, l: *Level) (Allocator.Error || error{ LimitExceeded, UnsupportedSyntax })!Bounds {
        const a = w.a;
        const g = w.g;
        const index = try a.alloc(usize, g.nodes.len);
        for (g.nodes, 0..) |node, i| if (node.parent == l.parent) {
            var order = i;
            if (node.cluster) for (0..g.nodes.len) |j| {
                if (!g.nodes[j].cluster and w.owner(j, l.parent) == i) {
                    order = j;
                    break;
                }
            };
            try l.vs.append(a, .{ .id = i, .order = num(order) });
        };
        if (l.vs.items.len == 0) return error.UnsupportedSyntax;
        const count = l.vs.items.len;
        std.mem.sort(Vertex, l.vs.items, {}, struct {
            fn less(_: void, x: Vertex, y: Vertex) bool {
                return x.order < y.order;
            }
        }.less);
        for (l.vs.items, 0..) |v, i| index[v.id.?] = i;
        for (g.edges, 0..) |edge, i| {
            const source = w.owner(edge.from, l.parent);
            const target = w.owner(edge.to, l.parent);
            if (source == target) continue;
            if (source == null or target == null) {
                const start = (source == null) != w.backward[i];
                try l.vs.append(a, .{ .kind = if (start) .entry else .exit, .order = num(i) });
            }
            var arc = Arc{ .edge = i, .from = if (source) |id| index[id] else l.vs.items.len - 1, .to = if (target) |id| index[id] else l.vs.items.len - 1, .inner = source != null and target != null };
            if (!arc.inner and w.backward[i]) arc.flip();
            try l.arcs.append(a, arc);
        }
        var queue: std.ArrayList(usize) = try .initCapacity(a, l.vs.items.len);
        for (0..l.vs.items.len) |i| if (l.vs.items[i].state == .fresh) l.visit(i, &queue);
        for (l.arcs.items) |arc| if (arc.inner) {
            w.backward[arc.edge] = arc.reverse;
        };
        const side = sideways(l.dir);
        for (l.vs.items[0..count]) |*v| {
            const id = v.id.?;
            const node = g.nodes[id];
            var size = flat.nodeSize(node);
            if (node.collapsed) {
                const title = text.measure(node.label, 16);
                size.w = title.w + 44;
                size.h = @max(56, title.h + 32);
            } else if (node.cluster) {
                var dir = node.direction orelse l.dir;
                for (l.arcs.items) |arc| {
                    const edge = g.edges[arc.edge];
                    if ((w.owner(edge.from, l.parent) == id and edge.from != id) or (w.owner(edge.to, l.parent) == id and edge.to != id)) dir = l.dir;
                }
                const child = &w.levels[id];
                child.* = .{ .dir = dir, .parent = id };
                const bounds = try w.build(child);
                size.w = bounds.w;
                size.h = bounds.h;
            }
            v.w = if (side) size.h else size.w;
            v.h = if (side) size.w else size.h;
        }
        for (l.arcs.items) |*arc| for ([_]usize{ arc.from, arc.to }, 0..) |v, k| {
            const id = l.vs.items[v].id orelse continue;
            if (!g.nodes[id].cluster or g.nodes[id].collapsed) continue;
            for (w.levels[id].arcs.items) |sub| if (sub.edge == arc.edge) {
                const pt = if (k == 0) sub.path[sub.path.len - 1] else sub.path[0];
                arc.dx[k] = (if (side) pt.y else pt.x) - l.vs.items[v].w / 2;
                arc.fixed[k] = true;
            };
        };
        try w.rank(l, queue.items);
        return w.place(l);
    }
    fn rank(w: *World, l: *Level, queue: []usize) !void {
        const a = w.a;
        for (l.arcs.items, 0..) |arc, i| {
            if (arc.inner and w.g.edges[arc.edge].label.len > 0) l.stride = 2;
            for (l.arcs.items[0..i]) |prev| if (prev.from == arc.from and prev.to == arc.to) {
                l.stride = 2;
            };
        }
        var first: usize = 0;
        var last: usize = 0;
        var end = false;
        for (l.vs.items) |v| {
            if (v.kind == .entry) first = 1;
            if (v.kind == .exit) end = true;
        }
        std.mem.reverse(usize, queue);
        for (queue) |id| {
            const v = &l.vs.items[id];
            if (v.kind != .node) continue;
            v.rank = @max(v.rank, first);
            last = @max(last, v.rank);
            for (l.arcs.items) |arc| if (arc.from == id and arc.inner) {
                const dst = &l.vs.items[arc.to];
                dst.rank = @max(dst.rank, v.rank + w.g.edges[arc.edge].minlen);
            };
        }
        if (end) last += 1;
        last *= l.stride;
        for (l.vs.items) |*v| v.rank *= l.stride;
        if (last > 2048) return error.LimitExceeded;
        for (l.vs.items) |*v| if (v.kind == .exit) {
            v.rank = last;
        };
        l.ranks = try a.alloc(Rank, last + 1);
        @memset(l.ranks, .{});
        // Keep transit lanes on the outside of a fan, in port declaration order.
        var entry: ?usize = null;
        var exit: ?usize = null;
        var exits: usize = 0;
        for (l.arcs.items) |arc| {
            if (l.vs.items[arc.from].kind == .entry) {
                if (entry == null) entry = arc.from else l.vs.items[arc.to].order += num(w.g.nodes.len);
            }
            if (l.vs.items[arc.to].kind == .exit) {
                if (exit == null) exit = arc.to;
                exits += 1;
            }
        }
        for (l.arcs.items) |*arc| {
            const src = l.vs.items[arc.from];
            const dst = l.vs.items[arc.to];
            if (dst.rank <= src.rank) return error.UnsupportedSyntax;
            const span = dst.rank - src.rank;
            if (span > w.budget) return error.LimitExceeded;
            w.budget -= span;
            arc.chain = try a.alloc(usize, span + 1);
            arc.chain[0] = arc.from;
            arc.chain[span] = arc.to;
            const edge = w.g.edges[arc.edge];
            const label = edge.labelSize();
            const labeled = arc.inner and edge.label.len > 0;
            const across = if (sideways(l.dir)) label.h + 4 else label.w + 12;
            const along = if (sideways(l.dir)) label.w + 12 else label.h + 4;
            var middle_rank = span / 2;
            if (l.stride == 2 and span >= 4 and middle_rank % 2 == 1) middle_rank = if (arc.reverse) middle_rank + 1 else middle_rank - 1;
            if (labeled and span == 2) l.ranks[src.rank + 1].head = if (arc.reverse) 3.5 else -3.5;
            for (1..span) |step| {
                const middle = labeled and step == middle_rank;
                arc.chain[step] = l.vs.items.len;
                const order = if (entry == arc.from or (exits > 1 and exit == arc.to)) -1 else num(w.g.nodes.len + arc.edge);
                try l.vs.append(a, .{ .kind = .bend, .rank = src.rank + step, .order = order, .w = if (middle) across else 0, .h = if (middle) along else 0 });
            }
        }
        const vs = l.vs.items;
        for (vs, 0..) |v, i| {
            const r = &l.ranks[v.rank];
            r.depth = @max(r.depth, v.h);
            try r.items.append(a, i);
        }
        for (l.ranks) |*r| {
            const ids = r.items.items;
            std.mem.sort(usize, ids, vs, struct {
                fn less(items: []Vertex, i: usize, j: usize) bool {
                    return items[i].order < items[j].order;
                }
            }.less);
            for (ids, 0..) |id, j| {
                vs[id].pos = j;
                vs[id].x = num(j);
            }
        }
    }
    fn place(w: *World, l: *Level) !Bounds {
        const vs = l.vs.items;
        const side = sideways(l.dir);
        for (vs, 0..) |*v, i| if (v.id) |id| {
            const node = w.g.nodes[id];
            v.span = if (node.cluster) @max(0, v.w - 40) else shapes.span(node.shape, if (side) v.h else v.w, if (side) v.w else v.h, side);
            for (0..2) |k| try w.spread(l, i, k, v.span);
        };
        try balance(w.a, l);
        alignChains(l);
        try settle(w.a, l);
        var low = std.math.inf(f64);
        var high = -low;
        for (vs) |v| {
            if (l.passThrough(v)) continue;
            low = @min(low, v.x - v.w / 2);
            high = @max(high, v.x + v.w / 2);
        }
        l.low = low;
        for (l.ranks, 0..) |*r, k| {
            const ids = r.items.items;
            r.bottom = l.length + r.depth;
            var gap: f64 = 48;
            for (ids) |id| {
                const v = &vs[id];
                v.y = l.length + if (k == 0 and l.ranks.len > 1) r.depth - v.h / 2 else if (k > 0 and k + 1 == l.ranks.len) v.h / 2 else r.depth / 2;
                if (v.kind == .entry) gap = 20;
            }
            l.length = r.bottom;
            if (k + 1 < l.ranks.len) {
                for (l.ranks[k + 1].items.items) |id| if (vs[id].kind == .exit) {
                    gap = 20;
                };
                l.length += gap / num(l.stride) + l.ranks[k + 1].head - r.head;
            }
        }
        const content = Bounds{ .w = if (side) l.length else high - low, .h = if (side) high - low else l.length };
        var bounds = content;
        if (l.parent) |id| {
            const label = w.g.nodes[id].label;
            const title = text.measure(label, 16);
            bounds.w = @max(content.w + 40, title.w + 28);
            l.pad = .{ .x = (bounds.w - content.w) / 2, .y = @max(20, title.h + 16) };
            bounds.h += l.pad.y + 20;
        } else l.pad = .{ .x = 8, .y = 8 };
        for (vs) |v| if (v.id) |id| {
            const center = l.project(v.x, v.y);
            w.boxes[id] = .{ .x = center.x, .y = center.y, .width = if (side) v.h else v.w, .height = if (side) v.w else v.h };
        };
        for (l.arcs.items) |*arc| {
            var points: std.ArrayList(Point) = .empty;
            const src = vs[arc.from];
            const dst = vs[arc.to];
            const start = w.endpoint(l, src, arc.dx[0], true, bounds);
            const finish = w.endpoint(l, dst, arc.dx[1], false, bounds);
            try points.append(w.a, start);
            for (arc.chain[1 .. arc.chain.len - 1]) |id| {
                const v = vs[id];
                if (l.passThrough(v)) continue;
                const r = l.ranks[v.rank];
                try points.append(w.a, l.project(v.x, r.bottom - r.depth));
                if (r.depth > 0) try points.append(w.a, l.project(v.x, r.bottom));
                if (v.w > 0) arc.label = l.project(v.x, r.bottom - r.depth / 2);
            }
            try points.append(w.a, finish);
            arc.path = points.items;
        }
        return bounds;
    }
    fn offset(arc: Arc, idx: usize) f64 {
        return if (idx == 0) arc.dx[0] else if (idx + 1 == arc.chain.len) arc.dx[1] else 0;
    }
    fn spread(w: World, l: *Level, id: usize, k: usize, span: f64) !void {
        const Link = struct {
            arc: *Arc,
            x: f64,
            fn less(_: void, a: @This(), b: @This()) bool {
                return a.x < b.x;
            }
        };
        var links: std.ArrayList(Link) = .empty;
        const vs = l.vs.items;
        for (l.arcs.items) |*arc| {
            if ((if (k == 0) arc.from else arc.to) != id or arc.fixed[k]) continue;
            const j = if (k == 0) 1 else arc.chain.len - 2;
            try links.append(w.a, .{ .arc = arc, .x = vs[arc.chain[j]].x });
        }
        if (links.items.len < 2) return;
        std.mem.sort(Link, links.items, {}, Link.less);
        const intervals = num(links.items.len - 1);
        const pitch = @min(16, span / intervals);
        for (links.items, 0..) |link, j| link.arc.dx[k] = (num(j) - intervals / 2) * pitch;
    }
    fn endpoint(w: World, l: *Level, v: Vertex, dx: f64, forward: bool, bounds: Bounds) Point {
        const flip = l.dir == .bottom_up or l.dir == .right_left;
        const positive = forward != flip;
        const side = sideways(l.dir);
        if (v.id) |id| {
            const box = w.boxes[id];
            const face: shapes.Side = if (side) (if (positive) .right else .left) else (if (positive) .bottom else .top);
            const inset = shapes.inset(w.g.nodes[id].shape, box.width, box.height, face, dx);
            return l.project(v.x + dx, v.y + if (forward) v.h / 2 - inset else inset - v.h / 2);
        }
        var p = l.project(v.x, v.y);
        if (side) p.x = if (positive) 0 else bounds.w else p.y = if (positive) 0 else bounds.h;
        return p;
    }
    fn shift(w: World, l: *Level, x: f64, y: f64) void {
        for (l.vs.items) |v| if (v.id) |id| {
            const b = &w.boxes[id];
            b.x += x;
            b.y += y;
            if (w.g.nodes[id].cluster and !w.g.nodes[id].collapsed) w.shift(&w.levels[id], b.x - b.width / 2, b.y - b.height / 2);
        };
        for (l.arcs.items) |*arc| {
            for (arc.path) |*p| {
                p.x += x;
                p.y += y;
            }
            arc.label.x += x;
            arc.label.y += y;
        }
    }
};

pub fn layout(a: Allocator, input: f.Graph) !f.Layout {
    const nodes = input.nodes;
    if (nodes.len > 512 or input.edges.len > 512) return error.LimitExceeded;
    for (nodes, 0..) |_, i| {
        var cur = nodes[i].parent;
        var depth: usize = 0;
        while (cur) |id| {
            if (id >= nodes.len or depth >= 32 or !nodes[id].cluster) return error.InvalidDiagram;
            cur = nodes[id].parent;
            depth += 1;
        }
    }
    var edges: std.ArrayList(f.Edge) = .empty;
    for (input.edges) |edge| {
        var copy = edge;
        for ([_]*usize{ &copy.from, &copy.to }) |p| {
            if (p.* >= nodes.len) return error.InvalidDiagram;
            var cur = nodes[p.*].parent;
            while (cur) |id| {
                if (nodes[id].collapsed) p.* = id;
                cur = nodes[id].parent;
            }
        }
        if (copy.from == copy.to) {
            if (nodes[copy.from].collapsed) continue;
            return error.UnsupportedSyntax;
        }
        if (copy.minlen == 0 or copy.minlen > 512) return error.LimitExceeded;
        try edges.append(a, copy);
    }
    var g = input;
    g.edges = edges.items;
    var w = World{ .a = a, .g = g, .levels = try a.alloc(Level, nodes.len), .boxes = try a.alloc(f.Box, nodes.len), .backward = try a.alloc(bool, g.edges.len) };
    @memset(w.backward, false);
    @memset(w.boxes, .{ .x = 0, .y = 0, .width = 0, .height = 0 });
    var root = Level{ .parent = null, .dir = g.direction };
    const bounds = try w.build(&root);
    const title_height: f64 = if (g.title.len == 0) 0 else 36;
    const width = @max(bounds.w, if (g.title.len == 0) 0 else @import("metrics.zig").width(g.title, 16, 1));
    w.shift(&root, (width - bounds.w) / 2, title_height);
    const routes = try a.alloc([]const Point, g.edges.len);
    const labels = try a.alloc(Point, g.edges.len);
    const vertical = try a.alloc(bool, g.edges.len);
    for (g.edges, 0..) |edge, i| {
        var path: std.ArrayList(Point) = .empty;
        var level = &root;
        var start: ?usize = null;
        var finish: ?usize = null;
        while (true) {
            start = w.owner(if (w.backward[i]) edge.to else edge.from, level.parent);
            finish = w.owner(if (w.backward[i]) edge.from else edge.to, level.parent);
            if (start != finish) break;
            const id = start orelse return error.InvalidDiagram;
            if (!nodes[id].cluster or nodes[id].collapsed) return error.UnsupportedSyntax;
            level = &w.levels[id];
        }
        for (level.arcs.items) |arc| {
            if (arc.edge != i) continue;
            try path.appendSlice(a, arc.path);
            labels[i] = arc.label;
            vertical[i] = !sideways(level.dir);
            break;
        } else return error.UnsupportedSyntax;
        for ([_]?usize{ start, finish }, 0..) |item, k| {
            var id = item orelse return error.UnsupportedSyntax;
            const target = if ((k == 0) != w.backward[i]) edge.from else edge.to;
            while (id != target) {
                const child = &w.levels[id];
                for (child.arcs.items) |arc| {
                    if (arc.edge != i) continue;
                    if (k == 0) try path.insertSlice(a, 0, arc.path[0 .. arc.path.len - 1]) else try path.appendSlice(a, arc.path[1..]);
                    break;
                } else return error.UnsupportedSyntax;
                id = w.owner(target, id) orelse return error.InvalidDiagram;
            }
        }
        if (w.backward[i]) std.mem.reverse(Point, path.items);
        if (edge.start == .none) for (g.edges, 0..) |other, j| {
            if (other.to == edge.from and other.end == .point and w.backward[j] != w.backward[i]) {
                try sharedLead(a, &path, vertical[i]);
                break;
            }
        };
        routes[i] = path.items;
    }
    return .{ .graph = g, .boxes = w.boxes, .routes = routes, .labels = labels, .vertical = vertical, .width = @ceil(width + 16), .height = @ceil(bounds.h + title_height + 16) };
}

const Neighbour = struct {
    id: usize,
    shift: f64,
    fn less(vs: []Vertex, x: Neighbour, y: Neighbour) bool {
        return vs[x.id].pos < vs[y.id].pos;
    }
};
const Constraint = struct { to: usize, distance: f64 };
const Block = struct { root: usize, shift: f64 = 0, x: f64 = 0, incoming: usize = 0, out: std.ArrayList(Constraint) = .empty };

// Brandes-Köpf compaction. A block holds vertices whose edge attachments line up.
fn balance(a: Allocator, l: *Level) !void {
    const vs = l.vs.items;
    for (l.arcs.items) |arc| {
        for (arc.chain[1..], 0..) |b, j| {
            const u = arc.chain[j];
            const diff = World.offset(arc, j) - World.offset(arc, j + 1);
            try vs[u].adj[1].append(a, .{ .id = b, .shift = -diff });
            try vs[b].adj[0].append(a, .{ .id = u, .shift = diff });
        }
    }
    for (vs) |v| for (v.adj) |links| {
        std.mem.sort(Neighbour, links.items, vs, Neighbour.less);
    };
    const blocks = try a.alloc(Block, vs.len);
    const topo = try a.alloc(usize, vs.len);
    const result = try a.alloc([4]f64, vs.len);
    var lo: [4]f64 = undefined;
    var hi: [4]f64 = undefined;
    var best: usize = 0;
    for (0..4) |pass| {
        const right = pass % 2 == 1;
        const down = pass < 2;
        const sign: f64 = if (right) -1 else 1;
        for (blocks, 0..) |*b, i| b.* = .{ .root = i };
        for (0..l.ranks.len) |r| {
            const ids = l.ranks[if (down) r else l.ranks.len - 1 - r].items.items;
            var prev: ?usize = null;
            for (0..ids.len) |i| {
                const id = ids[if (right) ids.len - 1 - i else i];
                const links = vs[id].adj[if (down) 0 else 1].items;
                if (links.len == 0) continue;
                for (0..2) |t| {
                    const link = links[if ((t == 0) != right) (links.len - 1) / 2 else links.len / 2];
                    const p = vs[link.id].pos;
                    if (prev) |old| {
                        if (if (right) p >= old else p <= old) continue;
                    }
                    blocks[id].root = blocks[link.id].root;
                    blocks[id].shift = blocks[link.id].shift + link.shift;
                    prev = p;
                    break;
                }
            }
        }
        for (l.ranks) |r| {
            const ids = r.items.items;
            if (ids.len < 2) continue;
            for (1..ids.len) |j| {
                const u = ids[if (right) j else j - 1];
                const v = ids[if (right) j - 1 else j];
                const from = blocks[u].root;
                const to = blocks[v].root;
                const gap = vs[u].room() + vs[v].room() + sign * (blocks[u].shift - blocks[v].shift);
                try blocks[from].out.append(a, .{ .to = to, .distance = gap });
                blocks[to].incoming += 1;
            }
        }
        var count: usize = 0;
        for (blocks, 0..) |b, i| if (b.root == i and b.incoming == 0) {
            topo[count] = i;
            count += 1;
        };
        var q: usize = 0;
        while (q < count) : (q += 1) {
            const b = blocks[topo[q]];
            for (b.out.items) |c| {
                const next = &blocks[c.to];
                next.x = @max(next.x, b.x + c.distance);
                next.incoming -= 1;
                if (next.incoming == 0) {
                    topo[count] = c.to;
                    count += 1;
                }
            }
        }
        while (q > 0) {
            q -= 1;
            const b = &blocks[topo[q]];
            var limit = std.math.inf(f64);
            for (b.out.items) |c| limit = @min(limit, blocks[c.to].x - c.distance);
            if (b.out.items.len > 0) b.x = @max(b.x, limit);
        }
        lo[pass] = std.math.inf(f64);
        hi[pass] = -lo[pass];
        for (vs, blocks, result) |v, b, *xs| {
            const x = sign * blocks[b.root].x + b.shift;
            xs[pass] = x;
            lo[pass] = @min(lo[pass], x - v.w / 2);
            hi[pass] = @max(hi[pass], x + v.w / 2);
        }
        if (hi[pass] - lo[pass] < hi[best] - lo[best]) best = pass;
    }
    for (vs, result) |*v, *xs| {
        for (0..4) |k| xs[k] += if (k % 2 == 0) lo[best] - lo[k] else hi[best] - hi[k];
        std.mem.sort(f64, xs, {}, std.sort.asc(f64));
        v.x = (xs[1] + xs[2]) / 2;
    }
}

fn alignChains(l: *Level) void {
    const vs = l.vs.items;
    for (l.arcs.items) |arc| {
        const src = vs[arc.from];
        const dst = vs[arc.to];
        const chain = arc.chain[1 .. arc.chain.len - 1];
        var low = -std.math.inf(f64);
        var high = -low;
        var first: ?f64 = null;
        for (chain) |id| {
            const v = vs[id];
            if (l.passThrough(v)) continue;
            if (first == null) first = v.x;
            const ids = l.ranks[v.rank].items.items;
            if (v.pos > 0) {
                const u = vs[ids[v.pos - 1]];
                low = @max(low, u.x + clearance(v, u));
            }
            if (v.pos + 1 < ids.len) {
                const u = vs[ids[v.pos + 1]];
                high = @min(high, u.x - clearance(v, u));
            }
        }
        const origin = first orelse continue;
        if (low > high) continue;
        const a = src.x + arc.dx[0];
        const b = dst.x + arc.dx[1];
        const ca = if (arc.fixed[0]) 0 else src.adj[1].items.len;
        const cb = if (arc.fixed[1]) 0 else dst.adj[0].items.len;
        const prefer_a = if (ca != cb) ca < cb else @abs(a - origin) <= @abs(b - origin);
        const x = if (prefer_a) a else b;
        const y = if (prefer_a) b else a;
        const chosen = if (x >= low and x <= high) x else if (y >= low and y <= high) y else std.math.clamp(x, low, high);
        for (chain) |id| vs[id].x = chosen;
    }
}
fn clearance(v: Vertex, u: Vertex) f64 {
    return v.room() + u.room() - @as(f64, if (u.kind == .bend and (v.w == 0) != (u.w == 0)) 8 else 0);
}

fn nextPoint(l: *Level, arc: Arc, k: usize) usize {
    var j: usize = 1;
    while (j + 1 < arc.chain.len) : (j += 1) {
        const v = l.vs.items[arc.chain[if (k == 0) j else arc.chain.len - 1 - j]];
        if (!l.passThrough(v)) break;
    }
    return if (k == 0) j else arc.chain.len - 1 - j;
}
const FanEnd = struct {
    arc: *Arc,
    position: usize,
    fn less(_: void, a: FanEnd, b: FanEnd) bool {
        return a.position < b.position;
    }
};
const Pool = struct {
    sum: f64,
    n: usize,
    fn mean(p: Pool) f64 {
        return p.sum / num(p.n);
    }
};
// Move free ends toward their neighbours while preserving pitch and the order of held ports.
fn settle(a: Allocator, l: *Level) !void {
    const vs = l.vs.items;
    const storage = try a.alloc(FanEnd, l.arcs.items.len);
    const pools = try a.alloc(Pool, l.arcs.items.len);
    for (0..6) |_| {
        var moved = false;
        for (vs, 0..) |v, id| {
            if (v.span <= 0) continue;
            for (0..2) |k| {
                var n: usize = 0;
                var free: usize = 0;
                for (l.arcs.items) |*arc| {
                    if ((if (k == 0) arc.from else arc.to) != id) continue;
                    const j = if (k == 0) 1 else arc.chain.len - 2;
                    storage[n] = .{ .arc = arc, .position = vs[arc.chain[j]].pos };
                    n += 1;
                    if (!arc.fixed[k]) free += 1;
                }
                if (n < 2 or free == 0) continue;
                const pitch = if (free > 1) @min(16, v.span / num(free - 1)) else 0;
                const links = storage[0..n];
                std.mem.sort(FanEnd, links, {}, FanEnd.less);
                var lo = -v.span / 2;
                var start: usize = 0;
                for (0..n + 1) |i| {
                    if (i < n and !links[i].arc.fixed[k]) continue;
                    const hi = if (i < n) links[i].arc.dx[k] - 16 else v.span / 2;
                    if (start < i) {
                        var count: usize = 0;
                        for (links[start..i], 0..) |link, j| {
                            const arc = link.arc.*;
                            const next = nextPoint(l, arc, k);
                            const target = vs[arc.chain[next]].x + World.offset(arc, next) - v.x;
                            const limit = if (@abs(target) <= v.span / 2 + 0.01) v.span / 2 else @max(0, v.span / 2 - 40);
                            const wanted = if (free == 1) 0 else std.math.clamp(target, -limit, limit);
                            pools[count] = .{ .sum = wanted - num(j) * pitch, .n = 1 };
                            count += 1;
                            while (count > 1 and pools[count - 2].mean() > pools[count - 1].mean()) {
                                pools[count - 2].sum += pools[count - 1].sum;
                                pools[count - 2].n += pools[count - 1].n;
                                count -= 1;
                            }
                        }
                        const max = hi - num(i - start - 1) * pitch;
                        var j = start;
                        for (pools[0..count]) |pool| {
                            const base = if (max < lo) (lo + max) / 2 else std.math.clamp(pool.mean(), lo, max);
                            for (0..pool.n) |_| {
                                const dx = &links[j].arc.dx[k];
                                const x = base + num(j - start) * pitch;
                                if (@abs(dx.* - x) > 0.01) moved = true;
                                dx.* = x;
                                j += 1;
                            }
                        }
                    }
                    if (i < n) lo = links[i].arc.dx[k] + 16;
                    start = i + 1;
                }
            }
        }
        if (!moved) break;
    }
    try snap(a, l);
    for (l.arcs.items) |arc| {
        for ([_]usize{ arc.from, arc.to }, 0..) |id, k| {
            if (vs[id].kind == .node) continue;
            const j = nextPoint(l, arc, k);
            vs[id].x = vs[arc.chain[j]].x + World.offset(arc, j);
        }
    }
}

// An incoming marker sets the clearance for adjacent curves leaving that side.
fn sharedLead(a: Allocator, path: *std.ArrayList(Point), vertical: bool) !void {
    const start = path.items[0];
    const next = path.items[1];
    if (@abs(start.x - next.x) < 0.01 or @abs(start.y - next.y) < 0.01) return;
    const along = if (vertical) next.y - start.y else next.x - start.x;
    const room = @min(7, @abs(along) / 4);
    const lead = room + @min(13 - room, (@abs(along) - room) / 4);
    if (lead < 1) return;
    var p = start;
    if (vertical) p.y += std.math.sign(along) * lead else p.x += std.math.sign(along) * lead;
    try path.insert(a, 1, p);
}

const Snap = struct {
    u: usize,
    v: usize,
    shift: f64,
    distance: f64,
    fn less(_: void, x: Snap, y: Snap) bool {
        return x.distance < y.distance;
    }
    fn delta(s: Snap, vs: []Vertex) f64 {
        return vs[s.v].x - vs[s.u].x + s.shift;
    }
};
// Nearly straight segments join a block. Move the smaller block only when
// every vertex in it still clears both neighbours on its rank.
fn snap(a: Allocator, l: *Level) !void {
    const vs = l.vs.items;
    const group = try a.alloc(usize, vs.len);
    const sizes = try a.alloc(usize, vs.len);
    for (group, 0..) |*g, i| g.* = i;
    @memset(sizes, 1);
    var near: std.ArrayList(Snap) = .empty;
    for (l.arcs.items) |arc| {
        var start: usize = 0;
        for (arc.chain[1..], 1..) |id, j| {
            const v = vs[id];
            if (l.passThrough(v)) continue;
            var link = Snap{ .u = arc.chain[start], .v = id, .shift = World.offset(arc, j) - World.offset(arc, start), .distance = 0 };
            link.distance = @abs(link.delta(vs));
            if (link.distance <= 24) try near.append(a, link);
            start = j;
        }
    }
    std.mem.sort(Snap, near.items, {}, Snap.less);
    for (near.items) |link| {
        const d = link.delta(vs);
        const u = group[link.u];
        const v = group[link.v];
        if (u == v or @abs(d) > 24) continue;
        const first = if (sizes[u] <= sizes[v]) u else v;
        for ([_]usize{ first, if (first == u) v else u }) |id| {
            const shift = if (id == u) d else -d;
            if (@abs(d) >= 0.01 and !canMove(l, group, id, shift)) continue;
            const keep = if (id == u) v else u;
            for (group, vs) |*g, *node| if (g.* == id) {
                g.* = keep;
                if (@abs(d) >= 0.01) node.x += shift;
            };
            sizes[keep] += sizes[id];
            break;
        }
    }
}
fn canMove(l: *Level, group: []usize, id: usize, shift: f64) bool {
    const vs = l.vs.items;
    for (vs, group) |v, g| {
        if (g != id) continue;
        if (@abs(shift) > 12 and (v.kind != .bend or v.w != 0)) return false;
        const ids = l.ranks[v.rank].items.items;
        if (shift < 0 and v.pos == 0 or shift > 0 and v.pos + 1 == ids.len) continue;
        const other = ids[if (shift < 0) v.pos - 1 else v.pos + 1];
        if (group[other] == id) continue;
        const gap = if (shift < 0) v.x + shift - vs[other].x else vs[other].x - v.x - shift;
        if (gap < v.room() + vs[other].room() - 0.01) return false;
    }
    return true;
}

fn expectDiagram(source: []const u8, width: f64, height: f64, fragments: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try @import("parser.zig").parse(arena.allocator(), source);
    const diagram = try flat.layout(arena.allocator(), g);
    try std.testing.expectEqual(width, diagram.width);
    try std.testing.expectEqual(height, diagram.height);
    var buffer: [8192]u8 = undefined;
    var writer = std.Io.Writer.fixed(&buffer);
    try @import("flow_svg.zig").write(&writer, diagram);
    for (fragments) |fragment| try std.testing.expect(std.mem.find(u8, writer.buffered(), fragment) != null);
}

test "a crossing edge enters the group before bending toward its destination" {
    try expectDiagram("graph TD; outside-->last; subgraph section [Other & More]; first-->last; end", 170, 336, &.{
        "x=\"30.79\" y=\"104\" width=\"130.78\" height=\"224\"",
        "Other &amp; More</text>",
        "M51.79,56L51.79,212C51.79,229.5 73.24,229.5 73.24,247L73.24,253",
    });
}

test "return edge keeps its arrow and clears the middle node" {
    try expectDiagram("graph TD; First --> Middle --> Last --> First", 128, 256, &.{
        "data-id=\"L_Last_First_0\"",
        "M92.34,200L92.34,187C92.34,169.5 119.12,169.5 119.12,152L119.12,104C119.12,86.5 92.34,86.5 92.34,69L92.34,63",
    });
}

test "empty ranks add distance without extra bends" {
    try expectDiagram("graph TD; a--->b; b-->c; a-->c", 92, 304, &.{"M50,56C50,97.5 32,97.5 32,139L32,145"});
}

test "reject unclosed groups and bound rank expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parse = @import("parser.zig").parse;
    try std.testing.expectError(error.InvalidDiagram, parse(arena.allocator(), "graph LR; subgraph region; a-->b"));
    var input: [540]u8 = undefined;
    @memset(&input, '-');
    @memcpy(input[0..11], "graph LR; a");
    @memcpy(input[538..], ">b");
    try std.testing.expectError(error.LimitExceeded, parse(arena.allocator(), &input));
}
