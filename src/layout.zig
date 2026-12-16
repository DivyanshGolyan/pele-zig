const std = @import("std");
const f = @import("flowchart.zig");
const metrics = @import("metrics.zig");
const Allocator = std.mem.Allocator;

const Size = struct { w: f64, h: f64 };
fn measure(label: []const u8, size: f64) Size {
    if (label.len == 0) return .{ .w = 0, .h = 0 };
    var widest: f64 = 0;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, label, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \r\t");
        const full = metrics.width(trimmed, size, 0);
        if (full <= 200) {
            widest = @max(widest, full);
            count += 1;
            continue;
        }
        var words = std.mem.tokenizeScalar(u8, trimmed, ' ');
        var current: f64 = 0;
        while (words.next()) |word| {
            const w = metrics.width(word, size, 0);
            const next = current + metrics.width(" ", size, 0) + w;
            if (current == 0) current = w else if (next <= 200) current = next else {
                widest = @max(widest, current);
                current = w;
                count += 1;
            }
        }
        widest = @max(widest, current);
        count += 1;
    }
    return .{ .w = widest, .h = if (count == 1) @round(size * 1.5) else @as(f64, @floatFromInt(count)) * @round(size * 1.3) };
}

pub fn cap(w: f64) f64 {
    return @min(12, @max(6, w / 14));
}
fn nodeSize(node: f.Node) Size {
    const text = measure(node.label, 16);
    const w = text.w + 36;
    const h = text.h + 24;
    return switch (node.shape) {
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

// Work in cross-flow and along-flow coordinates until final projection.
const Vertex = struct {
    cross: f64,
    along: f64,
    shape: f.Shape,
    x: f64 = 0,
    left: f64 = 0,
    y: f64 = 0,
    rank: usize = 0,
    incoming: std.ArrayList(usize) = .empty,
    outgoing: std.ArrayList(usize) = .empty,
    pending: usize = 0,
    fn port(v: Vertex, sideways: bool, leaving: bool, index: usize, count: usize) f.Point {
        const span = @max(0, switch (v.shape) {
            .circle, .double_circle, .diamond => v.cross * 0.6,
            .stadium => if (sideways) v.cross * 0.6 else v.cross - v.along,
            .cylinder => if (sideways) v.cross - 36 else v.cross * 0.6,
            .hexagon => if (sideways) v.cross * 0.5 else v.cross - v.along / 2 - 12,
            else => v.cross - 24,
        });
        const intervals: f64 = @floatFromInt(count - 1);
        const pitch = if (count == 1 or span < intervals * @as(f64, if (leaving) 4 else 8)) 0 else @min(16, span / intervals);
        const offset = pitch * (@as(f64, @floatFromInt(index)) - intervals / 2);
        const k = offset * 2 / v.cross;
        const bulge = 1 - @sqrt(1 - k * k);
        const inset = switch (v.shape) {
            .circle, .double_circle => bulge * v.along / 2,
            .diamond => @abs(offset) * v.along / v.cross,
            .hexagon => if (sideways) @abs(offset) / 2 else 0,
            .stadium => if (sideways) bulge * v.cross / 2 else 0,
            .cylinder => if (sideways) 0 else bulge * cap(v.cross),
            else => 0,
        };
        return .{ .x = v.x + offset, .y = v.y + if (leaving) v.along / 2 - inset else inset - v.along / 2 };
    }
};
const Rank = struct {
    ids: std.ArrayList(usize) = .empty,
    depth: f64 = 0,
    width: f64 = 0,
    label_depth: f64 = 0,
    bottom: f64 = 0,
};

fn assignRanks(a: Allocator, vertices: []Vertex, edges: []const f.Edge) ![]Rank {
    for (edges, 0..) |e, i| {
        if (e.from >= vertices.len or e.to >= vertices.len) return error.InvalidDiagram;
        try vertices[e.from].outgoing.append(a, i);
        try vertices[e.to].incoming.append(a, i);
        vertices[e.to].pending += 1;
    }
    var queue: std.ArrayList(usize) = try .initCapacity(a, vertices.len);
    for (vertices, 0..) |v, i| if (v.pending == 0) {
        queue.appendAssumeCapacity(i);
    };
    var highest: usize = 0;
    var q: usize = 0;
    while (q < queue.items.len) : (q += 1) {
        const v = vertices[queue.items[q]];
        highest = @max(highest, v.rank);
        for (v.outgoing.items) |i| {
            const to = edges[i].to;
            const next = &vertices[to];
            next.rank = @max(next.rank, v.rank + 1);
            next.pending -= 1;
            if (next.pending == 0) queue.appendAssumeCapacity(to);
        }
    }
    if (q != vertices.len) return error.UnsupportedSyntax;
    for (0..8) |_| {
        var changed = false;
        q = queue.items.len;
        while (q > 0) {
            q -= 1;
            const v = &vertices[queue.items[q]];
            const old = v.rank;
            if (v.outgoing.items.len > v.incoming.items.len) {
                v.rank = highest;
                for (v.outgoing.items) |i| v.rank = @min(v.rank, vertices[edges[i].to].rank - 1);
            } else if (v.incoming.items.len > v.outgoing.items.len) {
                v.rank = 0;
                for (v.incoming.items) |i| v.rank = @max(v.rank, vertices[edges[i].from].rank + 1);
            }
            changed = changed or old != v.rank;
        }
        if (!changed) break;
    }
    const ranks = try a.alloc(Rank, highest + 1);
    @memset(ranks, .{});
    for (queue.items) |id| {
        const v = vertices[id];
        const r = &ranks[v.rank];
        r.depth = @max(r.depth, v.along);
        if (r.ids.items.len > 0) r.width += 40;
        r.width += v.cross;
        try r.ids.append(a, id);
    }
    for (edges) |e| if (vertices[e.to].rank != vertices[e.from].rank + 1) return error.UnsupportedSyntax;
    return ranks;
}

fn position(ranks: []Rank, vs: []Vertex, edges: []const f.Edge) void {
    var anchor: usize = 0;
    for (ranks, 0..) |r, i| if (r.width > ranks[anchor].width) {
        anchor = i;
    };
    for (0..ranks.len) |step| {
        const rank = if (step <= anchor) anchor - step else step;
        const r = ranks[rank];
        var cursor = -r.width / 2;
        for (r.ids.items) |id| {
            const v = &vs[id];
            v.x = cursor + v.cross / 2;
            cursor += v.cross + 40;
            if (rank == anchor) continue;
            const links = if (rank < anchor) v.outgoing.items else v.incoming.items;
            if (links.len == 0) continue;
            var left = std.math.inf(f64);
            var right = -left;
            for (links) |i| {
                const e = edges[i];
                const x = vs[if (rank < anchor) e.to else e.from].x;
                left = @min(left, x);
                right = @max(right, x);
            }
            v.x = (left + right) / 2;
        }
        // Average left and right compaction so a fork stays centered on its children.
        var left = -std.math.inf(f64);
        for (r.ids.items) |id| {
            const v = &vs[id];
            v.left = @max(v.x, left + v.cross / 2);
            left = v.left + v.cross / 2 + 40;
        }
        var right = std.math.inf(f64);
        var i = r.ids.items.len;
        while (i > 0) {
            i -= 1;
            const v = &vs[r.ids.items[i]];
            const x = @min(v.x, right - v.cross / 2);
            right = x - v.cross / 2 - 40;
            v.x = (v.left + x) / 2;
        }
    }
}

const Projection = struct {
    sideways: bool,
    reverse: bool,
    origin: f64,
    length: f64,
    fn project(p: Projection, pt: f.Point) f.Point {
        const x = pt.x - p.origin + 8;
        const y = 8 + if (p.reverse) p.length - pt.y else pt.y;
        return if (p.sideways) .{ .x = y, .y = x } else .{ .x = x, .y = y };
    }
};

pub fn layout(allocator: Allocator, graph: f.Graph) !f.Layout {
    if (graph.nodes.len == 0) return error.InvalidDiagram;
    const sideways = graph.direction == .left_right or graph.direction == .right_left;
    const vs = try allocator.alloc(Vertex, graph.nodes.len);
    for (graph.nodes, vs) |node, *v| {
        const size = nodeSize(node);
        v.* = .{ .shape = node.shape, .cross = if (sideways) size.h else size.w, .along = if (sideways) size.w else size.h };
    }
    const ranks = try assignRanks(allocator, vs, graph.edges);
    position(ranks, vs, graph.edges);
    var low = std.math.inf(f64);
    var high = -low;
    const paths = try allocator.alloc([]f.Point, graph.edges.len);
    for (graph.edges, paths) |e, *path| {
        path.* = try allocator.alloc(f.Point, if (e.label.len == 0) 2 else 4);
        if (e.label.len == 0) continue;
        const label = measure(e.label, 14);
        const cross = if (sideways) label.h + 4 else label.w + 12;
        const depth = if (sideways) label.w + 12 else label.h + 4;
        const v = vs[e.from];
        const w = vs[e.to];
        const r = &ranks[v.rank];
        r.label_depth = @max(r.label_depth, depth);
        const x = if (v.outgoing.items.len == 1) v.x else w.x;
        path.*[1].x = x;
        path.*[2].x = x;
        low = @min(low, x - cross / 2);
        high = @max(high, x + cross / 2);
    }
    var length: f64 = 0;
    for (ranks, 0..) |*r, rank| {
        r.bottom = length + r.depth;
        var arrives = false;
        var leaves = false;
        for (r.ids.items) |id| {
            arrives = arrives or vs[id].incoming.items.len > 0;
            leaves = leaves or vs[id].outgoing.items.len > 0;
        }
        for (r.ids.items) |id| {
            const v = &vs[id];
            low = @min(low, v.x - v.cross / 2);
            high = @max(high, v.x + v.cross / 2);
            v.y = if (arrives == leaves) length + r.depth / 2 else if (arrives) length + v.along / 2 else r.bottom - v.along / 2;
        }
        length = r.bottom;
        if (rank + 1 < ranks.len) length += 48 + r.label_depth;
    }
    const p = Projection{ .sideways = sideways, .reverse = graph.direction == .bottom_up or graph.direction == .right_left, .origin = low, .length = length };
    const boxes = try allocator.alloc(f.Box, vs.len);
    for (vs, boxes) |v, *box| {
        const center = p.project(.{ .x = v.x, .y = v.y });
        box.* = .{ .x = center.x, .y = center.y, .width = if (sideways) v.along else v.cross, .height = if (sideways) v.cross else v.along };
        for ([_]bool{ false, true }) |leaving| {
            const links = if (leaving) v.outgoing.items else v.incoming.items;
            const Context = struct {
                vertices: []Vertex,
                edges: []const f.Edge,
                out: bool,
                fn other(c: @This(), i: usize) f64 {
                    const e = c.edges[i];
                    return c.vertices[if (c.out) e.to else e.from].x;
                }
                fn less(c: @This(), i: usize, j: usize) bool {
                    return c.other(i) < c.other(j);
                }
            };
            const context = Context{ .vertices = vs, .edges = graph.edges, .out = leaving };
            std.mem.sort(usize, links, context, Context.less);
            for (links, 0..) |i, k| {
                if (k > 0 and context.other(links[k - 1]) == context.other(i)) return error.UnsupportedSyntax;
                const path = paths[i];
                path[if (leaving) 0 else path.len - 1] = p.project(v.port(sideways, leaving, k, links.len));
                if (leaving and path.len == 4) {
                    const rank = ranks[v.rank];
                    path[1] = p.project(.{ .x = path[1].x, .y = rank.bottom + 20.5 });
                    path[2] = p.project(.{ .x = path[2].x, .y = rank.bottom + 20.5 + rank.label_depth });
                }
            }
        }
    }
    const breadth = high - low;
    return .{ .graph = graph, .boxes = boxes, .routes = paths, .width = @ceil(16 + if (sideways) length else breadth), .height = @ceil(16 + if (sideways) breadth else length) };
}

const nodes = [_]f.Node{ .{ .id = "A", .label = "A" }, .{ .id = "B", .label = "B" }, .{ .id = "C", .label = "C" }, .{ .id = "D", .label = "D" } };

test "Pele three-node chain in each direction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]f.Direction{ .top_down, .bottom_up, .left_right, .right_left }, 0..) |dir, i| {
        const l = try layout(arena.allocator(), .{ .nodes = nodes[0..3], .edges = &.{ .{ .from = 0, .to = 1 }, .{ .from = 1, .to = 2 } }, .direction = dir });
        try std.testing.expectEqual(@as(f64, if (i < 2) 64 else 256), l.width);
        try std.testing.expectEqual(@as(f64, if (i < 2) 256 else 64), l.height);
        const start = l.routes[0][0];
        const end = l.routes[1][1];
        try std.testing.expectEqual(@as(f64, if (i % 2 == 0) 56 else 200), if (i < 2) start.y else start.x);
        try std.testing.expectEqual(@as(f64, if (i % 2 == 0) 200 else 56), if (i < 2) end.y else end.x);
    }
}

test "Pele labeled diamond fork and join" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var example = nodes;
    example[0].shape = .diamond;
    const l = try layout(arena.allocator(), .{ .direction = .top_down, .nodes = &example, .edges = &.{ .{ .from = 0, .to = 1, .label = "yes" }, .{ .from = 0, .to = 2, .label = "no" }, .{ .from = 2, .to = 3 }, .{ .from = 1, .to = 3 } } });
    try std.testing.expectEqual(152.0, l.width);
    try std.testing.expectEqual(282.0, l.height);
    try std.testing.expectApproxEqAbs(51.67, l.routes[0][0].y, 0.005);
    try std.testing.expectApproxEqAbs(77.17, l.routes[0][1].y, 0.005);
    try std.testing.expectEqual(32.0, l.routes[0][1].x);
    try std.testing.expectEqual(84.0, l.routes[2][1].x);
}

test "Pele sideways label reserves measured width" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const l = try layout(arena.allocator(), .{ .direction = .right_left, .nodes = nodes[0..2], .edges = &.{.{ .from = 0, .to = 1, .label = "yes" }} });
    try std.testing.expectEqual(194.0, l.width);
    try std.testing.expectApproxEqAbs(117.28, l.routes[0][1].x, 0.005);
    try std.testing.expectEqual(56.0, l.routes[0][3].x);
}

test "isolated nodes and invalid input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var graph = f.Graph{ .nodes = nodes[0..3], .edges = &.{}, .direction = .top_down };
    const l = try layout(arena.allocator(), graph);
    try std.testing.expectEqual(240.0, l.width);
    try std.testing.expectEqual(208.0, l.boxes[2].x);
    graph.edges = &.{.{ .from = 0, .to = 3 }};
    try std.testing.expectError(error.InvalidDiagram, layout(arena.allocator(), graph));
    graph.edges = &.{ .{ .from = 0, .to = 1 }, .{ .from = 1, .to = 0 } };
    try std.testing.expectError(error.UnsupportedSyntax, layout(arena.allocator(), graph));
}
