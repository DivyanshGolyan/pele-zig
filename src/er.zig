const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const width = @import("metrics.zig").width;
const Writer = std.Io.Writer;
const S = []const u8;
const bad = error.UnsupportedSyntax;
const root = 0;
const max_nodes = 512;
const Dir = enum {
    TB,
    BT,
    LR,
    RL,
    fn across(d: Dir) bool {
        return d == .LR or d == .RL;
    }
    fn sign(d: Dir) f64 {
        return if (d == .BT or d == .RL) -1 else 1;
    }
    fn point(d: Dir, c: f64, a: f64) Point {
        return if (d.across()) .{ .x = a, .y = c } else .{ .x = c, .y = a };
    }
};
const Point = struct {
    x: f64 = 0,
    y: f64 = 0,
    fn plus(p: Point, q: Point) Point {
        return .{ .x = p.x + q.x, .y = p.y + q.y };
    }
    fn cross(p: Point, d: Dir) f64 {
        return if (d.across()) p.y else p.x;
    }
    fn along(p: Point, d: Dir) f64 {
        return if (d.across()) p.x else p.y;
    }
};
const Card = enum { one, optional, many, some, parent };
const Edge = struct {
    a: usize,
    b: usize,
    start: Card,
    end: Card,
    dashed: bool,
    label: S,
    id: S,
    w: f64 = 0,
    h: f64 = 21,
    pos: Point = .{},
    dir: Dir = .TB,
    band: f64 = 0,
    offset: f64 = 0,
    inner: ?usize = null,
    entry: f64 = 0,
    turn: f64 = 0,
    reversed: bool = false,
    via: f64 = 0,
    lane: f64 = 0,
    fn crossSize(e: *const Edge, d: Dir) f64 {
        return if (e.w == 0) 0 else if (d.across()) e.h + 4 else e.w + 12;
    }
};
const Row = struct { cells: [4]S, height: f64 = 30, top: f64 = 0 };
const Node = struct {
    id: S,
    name: S,
    label: S,
    parent: usize,
    group: bool = false,
    referenced: bool = false,
    dir: Dir = .TB,
    classes: std.ArrayList(S) = .empty,
    style: S = "",
    rows: std.ArrayList(Row) = .empty,
    pos: Point = .{},
    size: Point = .{},
    box: Point = .{},
    cols: [4]f64 = @splat(0),
    rank: usize = 0,
    bold: bool = false,
    head: f64 = 42,
};
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn trim(t: S) S {
    return std.mem.trim(u8, t, " \t\r\n");
}
fn f(n: usize) f64 {
    return @floatFromInt(n);
}
fn take(s: *S, prefix: S) bool {
    if (!std.mem.startsWith(u8, s.*, prefix)) return false;
    s.* = trim(s.*[prefix.len..]);
    return true;
}
fn until(s: *S, end: u8) !S {
    const k = std.mem.findScalar(u8, s.*, end) orelse return bad;
    const t = s.*[0..k];
    s.* = trim(s.*[k + 1 ..]);
    return t;
}
fn word(s: *S, delims: S) !S {
    const n = std.mem.findAny(u8, s.*, delims) orelse s.len;
    if (n == 0 or n > 1024) return bad;
    const t = s.*[0..n];
    s.* = trim(s.*[n..]);
    return t;
}
fn unquote(t: S) !S {
    if (t.len == 0 or t[0] != '"') return t;
    if (t.len < 2 or t[t.len - 1] != '"') return bad;
    return t[1 .. t.len - 1];
}
fn cardinality(s: *S) !Card {
    const patterns = [_]struct { Card, S }{
        .{ .one, "||" },
        .{ .optional, "o|" },
        .{ .optional, "|o" },
        .{ .many, "o{" },
        .{ .many, "}o" },
        .{ .some, "|{" },
        .{ .some, "}|" },
        .{ .optional, "one or zero" },
        .{ .optional, "zero or one" },
        .{ .many, "zero or more" },
        .{ .many, "zero or many" },
        .{ .some, "one or more" },
        .{ .some, "one or many" },
        .{ .one, "only one" },
        .{ .one, "one" },
        .{ .many, "many(0)" },
        .{ .some, "many(1)" },
        .{ .many, "many" },
        .{ .many, "0+" },
        .{ .some, "1+" },
        .{ .one, "1" },
        .{ .parent, "u" },
    };
    for (patterns) |p| {
        if (s.len >= p[1].len and std.ascii.eqlIgnoreCase(s.*[0..p[1].len], p[1])) {
            s.* = trim(s.*[p[1].len..]);
            return p[0];
        }
    }
    return bad;
}
const Graph = struct {
    mem: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    groups: std.ArrayList(usize) = .empty,
    defs: std.StringHashMapUnmanaged(S) = .empty,
    serial: usize = 0,
    row_count: usize = 0,
    title: S = "",
    sep: f64 = 48,
    gap: f64 = 64,
    fn node(g: *Graph, i: usize) *Node {
        return &g.nodes.items[i];
    }
    fn find(g: *Graph, name: S) ?usize {
        for (g.nodes.items[1..], 1..) |n, i| if (eq(n.name, name)) return i;
        return null;
    }
    fn add(g: *Graph, name: S, parent: usize, group: bool) !usize {
        if (name.len == 0 or name.len > 1024 or g.nodes.items.len >= max_nodes) return bad;
        if (g.find(name)) |i| {
            if (group) return bad;
            const n = g.node(i);
            if (n.group and !n.referenced) {
                g.serial += 1;
                n.referenced = true;
            } else if (!n.group and n.parent == root) n.parent = parent;
            return i;
        }
        const id = if (group) name else try std.fmt.allocPrint(g.mem, "entity-{s}-{d}", .{ name, g.serial });
        if (!group) g.serial += 1;
        try g.nodes.append(g.mem, .{ .name = name, .label = name, .id = id, .parent = parent, .group = group, .dir = g.node(parent).dir });
        return g.nodes.items.len - 1;
    }
    fn entity(g: *Graph, s: *S, parent: usize) !usize {
        const name = if (take(s, "\"")) try until(s, '"') else try word(s, " \t[{:|}");
        const i = try g.add(name, parent, false);
        const n = g.node(i);
        if (take(s, "[")) n.label = try unquote(trim(try until(s, ']')));
        while (take(s, ":::")) {
            if (n.classes.items.len >= 16) return bad;
            try n.classes.append(g.mem, try word(s, " \t:{|}"));
        }
        return i;
    }
    fn attributes(g: *Graph, n: *Node, s: *S) !bool {
        while (s.len > 0) {
            if (take(s, "}")) {
                if (s.len > 0) return bad;
                return true;
            }
            var row = [4]S{ try word(s, " \t}"), try word(s, " \t}"), "", "" };
            var keys: std.ArrayList(S) = .empty;
            while (s.len >= 2 and (eq(s.*[0..2], "PK") or eq(s.*[0..2], "FK") or eq(s.*[0..2], "UK")) and (s.len == 2 or std.mem.findScalar(u8, ", \t}\"", s.*[2]) != null)) {
                try keys.append(g.mem, s.*[0..2]);
                s.* = trim(s.*[2..]);
                if (!take(s, ",")) break;
            }
            if (keys.items.len > 0) row[2] = try std.mem.join(g.mem, ", ", keys.items);
            if (take(s, "\"")) row[3] = try until(s, '"');
            for (&row) |*cell| {
                var count = std.mem.countScalar(u8, cell.*, '~');
                if (count < 2) continue;
                const text = try g.mem.dupe(u8, cell.*);
                cell.* = text;
                const skip = count % 2 == 1 and text[0] == '~';
                if (skip) count -= 1;
                var index: usize = 0;
                for (text[@intFromBool(skip)..]) |*ch| {
                    if (ch.* != '~') continue;
                    if (index < count / 2) ch.* = '<' else if (index >= (count + 1) / 2) ch.* = '>';
                    index += 1;
                }
            }
            if (g.row_count >= 4096) return bad;
            g.row_count += 1;
            try n.rows.append(g.mem, .{ .cells = row });
        }
        return false;
    }
    fn parse(g: *Graph, source: S) !void {
        if (source.len > 200000) return bad;
        try g.nodes.append(g.mem, .{ .name = "", .label = "", .id = "", .parent = 0, .group = true });
        var lines = std.mem.splitScalar(u8, source, '\n');
        var header = false;
        var front = false;
        var parent: usize = 0;
        var depth: usize = 0;
        var block: ?usize = null;
        while (lines.next()) |line| {
            var s = trim(line);
            if (s.len == 0 or std.mem.startsWith(u8, s, "%%")) continue;
            if (!header) {
                if (eq(s, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    if (take(&s, "title:")) g.title = try unquote(s) else {
                        const space = take(&s, "nodeSpacing:");
                        if (space or take(&s, "rankSpacing:")) {
                            const v = std.fmt.parseFloat(f64, s) catch return bad;
                            if (!(v > 0)) return bad;
                            if (space) g.sep = @min(2000, v) else g.gap = @min(2000, v);
                        }
                    }
                    continue;
                }
                if (!eq(s, "erDiagram") and !std.mem.startsWith(u8, s, "erDiagram ") and !std.mem.startsWith(u8, s, "erDiagram\t")) return bad;
                _ = take(&s, "erDiagram");
                header = true;
                if (s.len == 0) continue;
            }
            if (block) |i| {
                if (try g.attributes(g.node(i), &s)) block = null;
                continue;
            }
            if (take(&s, "direction ")) {
                g.node(parent).dir = std.meta.stringToEnum(Dir, s) orelse return bad;
                continue;
            }
            if (take(&s, "subgraph ")) {
                if (depth >= 24) return bad;
                const name = if (take(&s, "\"")) try until(&s, '"') else try word(&s, " \t[");
                parent = try g.add(name, parent, true);
                depth += 1;
                if (take(&s, "[")) g.node(parent).label = try unquote(trim(try until(&s, ']')));
                if (s.len > 0) return bad;
                continue;
            }
            if (eq(s, "end")) {
                if (parent == 0) return bad;
                try g.groups.append(g.mem, parent);
                parent = g.node(parent).parent;
                depth -= 1;
                continue;
            }
            const def = take(&s, "classDef ");
            const style = take(&s, "style ");
            if (def or style or take(&s, "class ")) {
                var ids = std.mem.tokenizeScalar(u8, try word(&s, " \t"), ',');
                if (s.len > 512) return bad;
                while (ids.next()) |name| {
                    if (def) try g.defs.put(g.mem, name, s) else if (g.find(name)) |i| {
                        const n = g.node(i);
                        if (style) n.style = s else {
                            if (n.classes.items.len >= 16) return bad;
                            try n.classes.append(g.mem, s);
                        }
                    }
                }
                continue;
            }
            const a = try g.entity(&s, parent);
            if (s.len == 0) continue;
            if (take(&s, "{")) {
                if (!try g.attributes(g.node(a), &s)) block = a;
                continue;
            }
            const start = try cardinality(&s);
            const dashed = take(&s, "..") or take(&s, "-.") or take(&s, ".-") or take(&s, "optionally to");
            if (!dashed and !take(&s, "--") and !take(&s, "to")) return bad;
            const end = try cardinality(&s);
            if (s.len == 0) {
                diag.syntax(s, "Expecting 'UNICODE_TEXT', 'NUM', 'ENTITY_NAME', 'DECIMAL_NUM', 'ENTITY_ONE', got 'NEWLINE'");
                return bad;
            }
            const b = try g.entity(&s, parent);
            if (!take(&s, ":") or g.edges.items.len >= 1024) return bad;
            const label = try unquote(s);
            const id = try std.fmt.allocPrint(g.mem, "id_{s}_{s}_{d}", .{ g.node(a).id, g.node(b).id, g.edges.items.len });
            try g.edges.append(g.mem, .{ .a = a, .b = b, .start = start, .end = end, .dashed = dashed, .id = id, .label = label });
        }
        if (!header or front or block != null or depth != 0) return bad;
    }
};

const Span = struct { text: S, style: u8 };
fn span(s: *S) Span {
    for (0..s.len) |i| {
        const delim: S = if (std.mem.startsWith(u8, s.*[i..], "**")) "**" else if (s.*[i] == '_' and (i == 0 or s.*[i - 1] == ' ')) "_" else continue;
        const j = std.mem.findPos(u8, s.*, i + delim.len, delim) orelse continue;
        if (i > 0) {
            const t = s.*[0..i];
            s.* = s.*[i..];
            return .{ .text = t, .style = 0 };
        }
        const t = s.*[delim.len..j];
        s.* = s.*[j + delim.len ..];
        return .{ .text = t, .style = if (delim.len == 2) 1 else 2 };
    }
    const t = s.*;
    s.* = "";
    return .{ .text = t, .style = 0 };
}
fn labelSize(mem: std.mem.Allocator, text: *S, size: f64, limit: f64, bold: *bool) !Point {
    if (text.len == 0) return .{};
    if (text.len > 4096) return bad;
    var rest = text.*;
    var w: f64 = 0;
    while (rest.len != 0) {
        const part = span(&rest);
        bold.* = bold.* or part.style == 1;
        w += width(part.text, size, part.style);
    }
    const line = @round(size * 1.5);
    if (w <= limit) return .{ .x = w, .y = line };
    const copy = try mem.dupe(u8, text.*);
    text.* = copy;
    var start: usize = 0;
    var widest: f64 = 0;
    var rows: f64 = 1;
    var words = std.mem.tokenizeScalar(u8, copy, ' ');
    while (words.next()) |word_| {
        const end = words.index;
        const begin = end - word_.len;
        if (begin == start or width(copy[start..end], size, 0) <= limit) continue;
        widest = @max(widest, width(copy[start .. begin - 1], size, 0));
        copy[begin - 1] = '\n';
        start = begin;
        rows += 1;
    }
    return .{ .x = @max(widest, width(copy[start..], size, 0)), .y = if (rows == 1) line else rows * @round(size * 1.3) };
}
fn measure(g: *Graph, i: usize) !void {
    const n = g.node(i);
    const d = g.node(n.parent).dir;
    const title = try labelSize(g.mem, &n.label, 16, 240, &n.bold);
    n.head = @max(24, title.y) + 18;
    const w = title.x;
    var bands: f64 = 0;
    var reach: f64 = 0;
    for (g.edges.items) |*e| {
        if (e.a != i or e.b != i) continue;
        e.dir = d;
        e.band = @max(38, if (d.across()) e.w + 12 else e.h + 6);
        e.offset = bands + e.band / 2;
        bands += e.band;
        reach = @max(reach, if (d.across()) e.h else e.w);
    }
    n.box = .{ .x = @max(96, w + 36, if (d.across()) bands + 8 else 0), .y = @max(n.head + 6, if (d.across()) 0 else bands + 8) };
    if (n.rows.items.len != 0) {
        var widths: [4]f64 = @splat(0);
        n.box.y = n.head;
        for (n.rows.items) |*row| {
            row.top = n.box.y;
            for (&row.cells, 0..) |*cell, k| {
                const size = try labelSize(g.mem, cell, if (k == 2) 12 else 14, if (k == 3) 260 else 1e6, &n.bold);
                widths[k] = @max(widths[k], size.x);
                row.height = @max(row.height, size.y + 9);
            }
            n.box.y += row.height;
        }
        var inner: f64 = 0;
        var count: f64 = 0;
        for (widths) |v| {
            if (v == 0) continue;
            inner += v + @as(f64, if (count > 0) 16 else 0);
            count += 1;
        }
        n.box.x = @max(n.box.x, inner + 24);

        var x: f64 = 12;
        for (widths, 0..) |v, k| {
            n.cols[k] = x;
            if (v > 0) x += v + (n.box.x - inner - 24) / count + 16;
        }
    }
    n.size = n.box;
    if (bands != 0) {
        const scale = @min(1, (n.box.cross(d) - 8) / bands);
        for (g.edges.items) |*e| {
            if (e.a == i and e.b == i) {
                e.offset = (e.offset - bands / 2) * scale;
                e.band *= scale;
            }
        }
        n.size = n.size.plus(d.point(2 * (49 + reach), 0));
    }
}
const Rank = struct { count: usize = 0, span: f64 = 0, h: f64 = 0, gap: f64 = 0, center: f64 = 0 };
fn layout(g: *Graph, parent: usize) !void {
    const p = g.node(parent);
    const d = p.dir;
    var local: std.ArrayList(usize) = .empty;
    var edges: std.ArrayList(*Edge) = .empty;
    var entry: ?*Edge = null;
    for (g.nodes.items[1..], 1..) |n, i| {
        if (n.parent == parent) try local.append(g.mem, i);
    }
    for (g.edges.items) |*e| {
        if (e.inner != null and e.b == parent) {
            if (entry != null or d != .TB) return bad;
            entry = e;
        }
        if (e.a == e.b) continue;
        if (g.node(e.a).parent == parent and g.node(e.b).parent == parent) {
            e.dir = d;
            try edges.append(g.mem, e);
        } else if (g.node(e.a).parent != g.node(e.b).parent) return bad;
    }
    // Keep the source order of relationships while breaking cycles for ranking.
    const Set = std.StaticBitSet(max_nodes);
    const reachable = try g.mem.alloc(Set, g.nodes.items.len);
    @memset(reachable, Set.empty);
    for (edges.items) |e| {
        if (reachable[e.b].isSet(e.a)) {
            if (e.inner != null) return bad;
            std.mem.swap(usize, &e.a, &e.b);
            e.reversed = true;
        }
        reachable[e.a].set(e.b);
        reachable[e.a].setUnion(reachable[e.b]);
        for (local.items) |i| {
            if (reachable[i].isSet(e.a)) reachable[i].setUnion(reachable[e.a]);
        }
    }
    // Longest paths assign ranks. Move short incoming branches next to the merge.
    for (0..local.items.len) |pass| {
        var moved = false;
        for (edges.items) |e| {
            const a = g.node(e.a);
            const b = g.node(e.b);
            if (b.rank <= a.rank) {
                b.rank = a.rank + 1;
                moved = true;
            }
        }
        if (!moved) break;
        if (pass + 1 == local.items.len) return bad;
    }
    var last: usize = 0;
    for (local.items) |i| last = @max(last, g.node(i).rank);
    var r = last;
    while (r > 0) {
        r -= 1;
        for (local.items) |i| {
            const n = g.node(i);
            if (n.rank != r) continue;
            var next: usize = last + 1;
            for (edges.items) |e| {
                if (e.a == i) next = @min(next, g.node(e.b).rank);
            }
            if (next <= last) n.rank = next - 1;
        }
    }
    const ranks = try g.mem.alloc(Rank, last + 1);
    @memset(ranks, .{});
    var anchor: usize = 0;
    for (local.items) |i| {
        const n = g.node(i);
        const rank = &ranks[n.rank];
        if (rank.count > 0) rank.span += g.sep;
        const c = n.size.cross(d);
        n.pos = d.point(rank.span + c / 2, 0);
        rank.span += c;
        rank.count += 1;
        rank.h = @max(rank.h, n.size.along(d));
        if (rank.count > ranks[anchor].count) anchor = n.rank;
    }
    for (edges.items) |e| {
        const a = g.node(e.a);
        const rank = &ranks[a.rank];
        const distance = g.node(e.b).rank - a.rank;
        if (distance > 2) return bad;
        if (distance == 2) {
            const middle = &ranks[a.rank + 1];
            const breadth = e.crossSize(d);
            e.lane = middle.span + (g.sep + 20 + breadth) / 2;
            middle.span = e.lane + breadth / 2;
            middle.h = @max(middle.h, if (d.across()) e.w + 12 else e.h + 4);
            e.via = middle.h;
            middle.count += 1;
            if (middle.count > ranks[anchor].count) anchor = a.rank + 1;
            continue;
        }
        if (e.w > 0) rank.gap = @max(rank.gap, if (d.across()) e.w + 12 else e.h + 4);
    }
    // A crossing adds a zero-width port in the rank before the group contents.
    var length: f64 = if (entry == null) 0 else 24;
    for (ranks, 0..) |*rank, k| {
        rank.center = length + rank.h / 2;
        length += rank.h;
        if (k < last) length += g.gap + rank.gap;
    }
    // Align connected ranks to the mean of their neighbours.
    for (0..2) |side| {
        for (1..last + 1) |step| {
            if (side == 0 and step > anchor or side == 1 and step + anchor > last) break;
            const k = if (side == 0) anchor - step else anchor + step;
            var delta: f64 = 0;
            var count: f64 = 0;
            for (edges.items) |e| {
                const a = g.node(if (side == 0) e.a else e.b);
                const b = g.node(if (side == 0) e.b else e.a);
                if (a.rank != k) continue;
                const peer = if (e.via > 0) e.lane else b.pos.cross(d);
                delta += peer - a.pos.cross(d) + (if (side == 0) e.entry else -e.entry);
                count += 1;
            }
            if (count != 0) {
                for (local.items) |i| {
                    const n = g.node(i);
                    if (n.rank == k) n.pos = n.pos.plus(d.point(delta / count, 0));
                }
            }
        }
    }

    // Normalize around the last center before computing the drawing bounds.
    var final: f64 = 0;
    for (local.items) |i| {
        const n = g.node(i);
        if (n.rank == anchor) {
            final = @max(final, n.pos.cross(d));
        }
    }
    for (local.items) |i| {
        const n = g.node(i);
        n.pos = n.pos.plus(d.point(-final, 0));
    }
    var low: f64 = 0;
    if (entry) |e| {
        const target = g.node(e.inner.?);
        if (target.rank > 1) return bad;
        e.entry = target.pos.x;
        if (target.rank > 0) {
            var lane: f64 = std.math.inf(f64);
            const clearance = (g.sep + 20) / 2;
            for (local.items) |i| {
                const n = g.node(i);
                if (n.rank == 0) lane = @min(lane, n.pos.x - n.size.x / 2 - clearance);
            }
            e.entry = lane;
            e.turn = ranks[0].center + ranks[0].h / 2;
            target.pos.x = (target.pos.x + lane) / 2;
        }
        low = @min(low, e.entry);
    }
    var high: f64 = 0;
    for (local.items) |i| {
        const n = g.node(i);
        const c = n.pos.cross(d);
        low = @min(low, c - n.size.cross(d) / 2);
        high = @max(high, c + n.size.cross(d) / 2);
        const center = ranks[n.rank].center;
        n.pos = d.point(c, if (d.sign() > 0) center else length - center);
    }
    for (edges.items) |e| {
        const a = g.node(e.a);
        const b = g.node(e.b);
        if (e.via > 0) {
            const rank = ranks[a.rank + 1];
            e.via = rank.h;
            e.pos = d.point(e.lane - final, if (d.sign() > 0) rank.center else length - rank.center);
            high = @max(high, e.lane - final + e.crossSize(d) / 2);
            continue;
        }
        var outgoing: usize = 0;
        var incoming: usize = 0;
        var total: f64 = 0;
        var before: f64 = 0;
        var parallel: usize = 0;
        for (edges.items) |other| {
            if (other.a == e.a) outgoing += 1;
            if (other.b == e.b) incoming += 1;
            if (other.a == e.a and other.b == e.b) {
                if (parallel != 0) total += 20;
                const v = other.crossSize(d);
                if (other.entry < e.entry or (other.entry == e.entry and @intFromPtr(other) < @intFromPtr(e))) before += v + 20;
                if (other == e) before += v / 2;
                total += v;
                parallel += 1;
            }
        }
        var cross = if (outgoing > incoming) b.pos.cross(d) else a.pos.cross(d);
        if (parallel == 2) cross += (if (before < total / 2) @as(f64, -1) else 1) * (total + 20) / 4 else if (parallel > 1) cross += before - total / 2;
        if (e.w > 0) {
            const half = if (d.across()) (e.h + 4) / 2 else (e.w + 12) / 2;
            low = @min(low, cross - half);
            high = @max(high, cross + half);
        }
        const rank = ranks[a.rank];
        e.pos = d.point(cross, a.pos.along(d) + d.sign() * (rank.h + g.gap + rank.gap) / 2);
    }
    const content = d.point(high - low, length);
    p.size = content;
    var shift = d.point(-low, 0);
    if (parent != 0) {
        p.size = .{ .x = @max(96, content.x + 40, width(p.label, 16, 0) + 28), .y = content.y + 60 };
        shift = shift.plus(.{ .x = (p.size.x - content.x) / 2, .y = 40 });
    }
    if (entry) |e| {
        e.entry += shift.x - p.size.x / 2;
        if (e.turn != 0) e.turn += shift.y;
    }
    p.box = p.size;
    for (local.items) |i| g.node(i).pos = g.node(i).pos.plus(shift);
    for (edges.items) |e| e.pos = e.pos.plus(shift);
}
fn place(g: *Graph, parent: usize, shift: Point) void {
    for (g.edges.items) |*e| {
        if (g.node(e.a).parent == parent) e.pos = e.pos.plus(shift);
    }
    for (g.nodes.items[1..], 1..) |*n, i| {
        if (n.parent != parent) continue;
        n.pos = n.pos.plus(shift);
        if (n.group) place(g, i, .{ .x = n.pos.x - n.size.x / 2, .y = n.pos.y - n.size.y / 2 });
    }
}

const light = "var(--pele-fg-on-light,#1f1f1f)";
const dark = "var(--pele-fg-on-dark,#fff)";
const Style = struct {
    shape: S = "",
    line: S = "",
    fill: S = "",
    stroke: S = "var(--_b)",
    color: S = "",
    ink: S = "",
    properties: usize = 0,
    fn apply(st: *Style, g: *Graph, s: S) !void {
        var parts = std.mem.tokenizeScalar(u8, s, ',');
        while (parts.next()) |part| {
            if (st.properties >= 16) return bad;
            st.properties += 1;
            var raw = part;
            const key = trim(try until(&raw, ':'));
            const val = try std.mem.replaceOwned(u8, g.mem, raw, " ", "");
            if (val.len > 64) return bad;
            for (val) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, "-#.%", ch) == null) return bad;
            if (eq(key, "color")) {
                st.color = val;
                continue;
            }
            if (eq(key, "fill")) {
                st.fill = val;
                st.ink = light;
                if (val.len == 4 or val.len == 7) {
                    if (val[0] == '#') {
                        const step = (val.len - 1) / 3;
                        var lum: f64 = 0;
                        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, k| {
                            const c = f(std.fmt.parseInt(u8, val[1 + k * step ..][0..step], 16) catch return bad) / @as(f64, if (step == 1) 15 else 255);
                            lum += weight * if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4);
                        }
                        if (lum < 0.209) st.ink = dark;
                    }
                }
                if (eq(val, "black") or eq(val, "green") or eq(val, "blue") or eq(val, "navy")) st.ink = dark;
            } else if (eq(key, "stroke") or eq(key, "stroke-width") or eq(key, "stroke-dasharray")) {
                if (eq(key, "stroke")) st.stroke = val;
                st.line = try std.mem.concat(g.mem, u8, &.{ st.line, key, ":", val, ";" });
            } else return bad;
            st.shape = try std.mem.concat(g.mem, u8, &.{ st.shape, key, ":", val, ";" });
        }
    }
    fn text(st: Style, out: *Writer, muted: bool) !void {
        if (st.color.len > 0) try out.print(" style=\"fill:{s};\"", .{st.color}) else if (st.ink.len > 0 or muted) try out.print(" fill=\"{s}\"", .{if (st.ink.len > 0) st.ink else "var(--_m)"});
    }
};
fn rounded(out: *Writer, style: S) !void {
    try out.writeAll(" style=\"rx:var(--_r)");
    if (style.len > 0) {
        try out.writeByte(';');
        try out.writeAll(style);
    }
    try out.writeAll("\"/>");
}
fn rect(out: *Writer, w: f64, h: f64, style: S, fill: S) !void {
    try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -w / 2, -h / 2, w, h });
    try out.print(" fill=\"{s}\" stroke=\"var(--_b)\"", .{fill});
    try rounded(out, style);
}
fn font(out: *Writer, style: u8) !void {
    if (style == 1) try out.writeAll(" font-weight=\"var(--_w)\"") else if (style == 2) try out.writeAll(" font-style=\"italic\"");
}
fn textBody(out: *Writer, text: S, x: f64, baseline: f64, line: f64, center: bool) !void {
    var s = text;
    const part = span(&s);
    const lines = std.mem.countScalar(u8, text, '\n');
    const anchor: S = if (center) " text-anchor=\"middle\"" else "";
    if (lines == 0 and s.len == 0 and part.style == 0) {
        try coords(out, " x=\"#\" y=\"#\"", .{ x, baseline });
        try out.writeAll(anchor);
        try out.writeByte('>');
        try svg.escape(out, text);
    } else {
        const shared = if (s.len == 0) part.style else 0;
        try font(out, shared);
        try out.writeAll(anchor);
        try out.writeAll(" xml:space=\"preserve\">");
        var y = baseline - if (center) line * f(lines) / 2 else @as(f64, 0);
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |row| {
            s = row;
            while (s.len > 0) {
                const initial = s.len == row.len;
                const chunk = span(&s);
                try out.writeAll("<tspan");
                if (initial) try coords(out, " x=\"#\" y=\"#\"", .{ x, y });
                try font(out, chunk.style & ~shared);
                try out.writeByte('>');
                try svg.escape(out, chunk.text);
                try out.writeAll("</tspan>");
            }
            y += line;
        }
    }
    try out.writeAll("</text>");
}
fn nameText(out: *Writer, n: *Node, y: f64, st: Style) !void {
    try out.writeAll("<text class=\"pele-label\"");
    try st.text(out, false);
    try textBody(out, n.label, 0, y, 21, true);
}
fn entitySvg(g: *Graph, out: *Writer, n: *Node) !void {
    var st = Style{};
    try st.apply(g, g.defs.get("default") orelse "");
    try out.writeAll("<g class=\"pele-node pele-entity");
    for (n.classes.items) |class| {
        try out.writeByte(' ');
        try svg.escape(out, class);
        try st.apply(g, g.defs.get(class) orelse "");
    }
    try st.apply(g, n.style);
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, n.name);
    try coords(out, "\" transform=\"translate(#,#)\">", .{ n.pos.x, n.pos.y });
    const w = n.box.x;
    const h = n.box.y;
    try rect(out, w, h, st.shape, "var(--_s)");
    const rows = n.rows.items;
    if (rows.len == 0) {
        try nameText(out, n, 5.6, st);
    } else {
        const divider = n.head - h / 2;
        const shade: S = if (st.ink.len == 0) "var(--_bg)" else if (eq(st.ink, light)) dark else light;
        try out.print("<g class=\"pele-er-stripes\" fill=\"{s}\"{s}>", .{ shade, if (st.fill.len > 0) @as(S, " opacity=\"0.6\"") else "" });
        for (rows, 0..) |_, i| {
            if (i % 2 != 0) continue;
            const y = rows[i].top - h / 2;
            const stripe = "<rect x=\"#\" width=\"#\" y=\"#\" height=\"#\"";
            try coords(out, stripe, .{ -w / 2, w, y, rows[i].height });
            if (i + 1 == rows.len) {
                try rounded(out, "");
                try coords(out, stripe, .{ -w / 2, w, y, rows[i].height / 2 });
            }
            try out.writeAll("/>");
        }
        try coords(out, "</g><path class=\"pele-er-divider\" d=\"M#,#H#\"", .{ -w / 2, divider, w / 2 });
        try out.print(" stroke=\"{s}\"/>", .{st.stroke});
        try rect(out, w, h, st.line, "none");
        try nameText(out, n, n.head / 2 + 5.6 - h / 2, st);
        try out.writeAll("<g class=\"pele-er-attributes\" font-size=\"14\">");
        for (rows) |row| {
            for (row.cells, 0..) |cell, k| {
                if (cell.len == 0) continue;
                const names = [_]S{ "type", "name", "keys", "comment" };
                try out.print("<text class=\"pele-er-{s}\"", .{names[k]});
                if (k == 2) try out.writeAll(" font-size=\"12\"");
                try st.text(out, k != 1);
                try textBody(out, cell, n.cols[k] - w / 2, row.top - h / 2 + 19.9, 18, false);
            }
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</g>");
}
fn cluster(g: *Graph, out: *Writer, n: *Node) !void {
    const x = n.pos.x - n.size.x / 2;
    const y = n.pos.y - n.size.y / 2;
    const half = width(n.label, 16, 0) / 2;
    var title_x = x + 14 + half;
    var best: f64 = -1;
    for ([_]f64{ title_x, n.pos.x, x + n.size.x - 14 - half }) |candidate| {
        var gap: f64 = std.math.inf(f64);
        for (g.edges.items) |e| {
            if (g.node(e.b) == n and e.dir == .TB) gap = @min(gap, @abs(n.pos.x + e.entry - candidate) - half);
        }
        if (gap >= 6 or gap > best + 0.5) {
            title_x = candidate;
            best = gap;
        }
        if (gap >= 6) break;
    }
    try out.writeAll("<g class=\"pele-cluster\" data-id=\"");
    try svg.escape(out, n.id);
    try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/><text class=\"pele-cluster-label\" fill=\"var(--_m)\" x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y, n.size.x, n.size.y, title_x, y + 25.6 });
    try svg.escape(out, n.label);
    try out.writeAll("</text></g>");
}

fn pt(out: *Writer, comptime prefix: S, p: Point) !void {
    try coords(out, prefix ++ "#,#", .{ p.x, p.y });
}
const Marker = struct {
    p: Point,
    v: Point,
    fn at(m: Marker, back: f64, side: f64) Point {
        return .{ .x = m.p.x - m.v.x * back - m.v.y * side, .y = m.p.y - m.v.y * back + m.v.x * side };
    }
    fn bar(m: Marker, out: *Writer, back: f64) !void {
        try pt(out, "M", m.at(back, -5));
        try pt(out, "L", m.at(back, 5));
    }
    fn draw(m: Marker, out: *Writer, card: Card) !void {
        try out.writeAll("<path class=\"pele-marker\" d=\"");
        switch (card) {
            .one, .optional => {
                try m.bar(out, 6);
                if (card == .one) try m.bar(out, 10);
            },
            .many, .some => {
                try pt(out, "M", m.at(0, -6));
                try pt(out, "L", m.at(10, 0));
                try pt(out, "L", m.at(0, 6));
                if (card == .some) try m.bar(out, 13.5);
            },
            .parent => {
                try pt(out, "M", m.p);
                try pt(out, "L", m.at(6, 4));
                try pt(out, "L", m.at(12, 0));
                try pt(out, "L", m.at(6, -4));
                try out.writeAll("Z\" fill=\"var(--_bg)");
            },
        }
        try out.writeAll("\"/>");
        if (card == .many or card == .optional) {
            const c = m.at(if (card == .many) 14 else 13.5, 0);
            try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\" fill=\"var(--_bg)\"/>", .{ c.x, c.y });
        }
    }
};
fn port(g: *Graph, e: *Edge, start: bool) Marker {
    const d = e.dir;
    const i = if (start) e.a else e.inner orelse e.b;
    const n = g.node(i);
    var count: f64 = 0;
    var order: f64 = 0;
    for (g.edges.items) |*other| {
        if (other.a == other.b or (if (start) other.a else other.inner orelse other.b) != i) continue;
        if (other.pos.cross(d) < e.pos.cross(d) or (other.pos.cross(d) == e.pos.cross(d) and @intFromPtr(other) < @intFromPtr(e))) order += 1;
        count += 1;
    }
    const step = if (count <= 1) 0 else @max(0, @min(18, (n.box.cross(d) - 28) / (count - 1)));
    const direction = d.sign() * @as(f64, if (start) 1 else -1);
    return .{ .p = n.pos.plus(d.point((order - (count - 1) / 2) * step, direction * n.box.along(d) / 2)), .v = d.point(0, -direction) };
}
fn curve(out: *Writer, d: Dir, x: f64, y: f64, x2: f64, y2: f64) !void {
    const along = y2 - y;
    const k = along * std.math.clamp(4 * @abs(along) / @abs(x2 - x), 0.25, 0.5);
    try pt(out, "C", d.point(x, y + k));
    try pt(out, " ", d.point(x2, y2 - k));
    try pt(out, " ", d.point(x2, y2));
}
fn route(g: *Graph, out: *Writer, e: *Edge, a: Marker, b: Marker) !void {
    const d = e.dir;
    const s = if (e.reversed) -d.sign() else d.sign();
    const x = a.p.cross(d);
    const y = a.p.along(d);
    const x2 = b.p.cross(d);
    const y2 = b.p.along(d);
    const mid = e.pos.cross(d);
    const center = e.pos.along(d);
    const half = if (e.via > 0) e.via / 2 else if (e.w == 0) 0 else if (d.across()) (e.w + 12) / 2 else (e.h + 4) / 2;
    try pt(out, "M", a.p);
    if (@abs(x - mid) >= 0.01 or @abs(x2 - mid) >= 0.01) {
        try pt(out, "L", a.at(18, 0));
        if (@abs(x - mid) >= 0.01) {
            const end = center - s * half;
            const from = y + s * (18 + @min(6, (@abs(end - y) - 18) / 4));
            try pt(out, "L", d.point(x, from));
            try curve(out, d, x, from, mid, end);
        }
        if (e.inner != null) {
            const box = g.node(e.b);
            const border = box.pos.y - box.size.y / 2;
            const px = box.pos.x + e.entry;
            if (@abs(px - mid) >= 0.01) {
                try pt(out, "L", d.point(mid, center + half));
                try curve(out, d, mid, center + half, px, border);
            }
            if (@abs(x2 - px) >= 0.01) {
                try pt(out, "L", d.point(px, border + e.turn));
                try curve(out, d, px, border + e.turn, x2, y2 - 24);
            }
        } else if (@abs(x2 - mid) >= 0.01) {
            const from = center + s * half;
            const end = y2 - s * (18 + @min(6, (@abs(y2 - from) - 18) / 4));
            if (half > 0 or @abs(x - mid) < 0.01) try pt(out, "L", d.point(mid, from));
            try curve(out, d, mid, from, x2, end);
        }
        try pt(out, "L", b.at(18, 0));
    }
    try pt(out, "L", b.p);
}
fn edgeSvg(g: *Graph, out: *Writer, e: *Edge) !void {
    try out.writeAll("<g class=\"pele-edge pele-er-");
    if (e.dashed) try out.writeAll("non-");
    try out.writeAll("identifying\" data-id=\"");
    try svg.escape(out, e.id);
    try out.writeAll("\"><path d=\"");
    var a: Marker = undefined;
    var b: Marker = undefined;
    if (e.a == e.b) {
        const n = g.node(e.a);
        const d: Dir = if (e.dir.across()) .TB else .LR;
        const x = n.pos.cross(d) + e.offset;
        const y = n.pos.along(d) + n.box.along(d) / 2;
        const spread = std.math.clamp(e.band / 2 - 6, 1, 13);
        a = .{ .p = d.point(x - spread, y), .v = d.point(0, -1) };
        b = .{ .p = d.point(x + spread, y), .v = a.v };
        try pt(out, "M", a.p);
        try out.writeByte(if (d.across()) 'H' else 'V');
        try coords(out, "#", .{y + 18});
        try pt(out, "C", a.at(46, 0));
        try pt(out, " ", b.at(46, 0));
        try pt(out, " ", b.at(18, 0));
        try out.writeByte(if (d.across()) 'H' else 'V');
        try coords(out, "#", .{y});
        e.pos = d.point(x, y + 45 + if (d.across()) e.w / 2 else e.h / 2);
    } else {
        a = port(g, e, true);
        b = port(g, e, false);
        if (e.reversed) std.mem.swap(Marker, &a, &b);
        try route(g, out, e, a, b);
    }
    if (e.dashed) try out.writeAll("\" stroke-dasharray=\"4 3");
    try out.writeAll("\"/>");
    try a.draw(out, e.start);
    try b.draw(out, e.end);
    try out.writeAll("</g>");
}
pub fn render(temp: std.mem.Allocator, source: S, out: *Writer) !@import("root.zig").Metadata {
    var g = Graph{ .mem = temp };
    try g.parse(source);
    for (g.edges.items) |*e| {
        const group = g.node(e.b).parent;
        if (g.node(e.a).parent != group) {
            if (group == 0 or g.node(group).parent != g.node(e.a).parent or e.a == group or g.node(g.node(e.a).parent).dir != .TB) return bad;
            e.inner = e.b;
            e.b = group;
        }
    }
    var bold = false;
    for (g.edges.items) |*e| {
        const size = try labelSize(temp, &e.label, 14, 200, &bold);
        e.w = size.x;
        e.h = size.y;
    }
    for (g.nodes.items[1..], 1..) |*n, i| {
        if (!n.group) try measure(&g, i);
        bold = bold or n.bold;
    }
    for (g.groups.items) |i| try layout(&g, i);
    try layout(&g, root);
    const size = g.node(root).size;
    const inner = @max(size.x, width(g.title, 16, 1));
    const w = @ceil(inner + 16);
    const titled = g.title.len > 0;
    const top: f64 = if (titled) 44 else 8;
    const h = @ceil(size.y + top + 8);
    place(&g, root, .{ .x = 8 + (inner - size.x) / 2, .y = top });
    try svg.begin(out, "er", w, h, .{ .radius = g.nodes.items.len > 1, .title = titled, .bold = bold });
    if (titled) {
        try coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{w / 2});
        try svg.escape(out, g.title);
        try out.writeAll("</tspan></text>");
    }
    if (g.groups.items.len > 0) {
        try out.writeAll("<g class=\"pele-clusters\">");
        var i = g.groups.items.len;
        while (i > 0) {
            i -= 1;
            try cluster(&g, out, g.node(g.groups.items[i]));
        }
        try out.writeAll("</g>");
    }
    if (g.edges.items.len > 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (g.edges.items) |*e| try edgeSvg(&g, out, e);
        try out.writeAll("</g>");
        var labels = false;
        for (g.edges.items) |e| {
            if (e.w == 0) continue;
            if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
            labels = true;
            try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
            try svg.escape(out, e.id);
            try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"3\" fill=\"var(--_bg)\"/><text", .{ e.pos.x - (e.w + 8) / 2, e.pos.y - e.h / 2, e.w + 8, e.h });
            try textBody(out, e.label, e.pos.x, e.pos.y + 4.9, 18, true);
            try out.writeAll("</g>");
        }
        if (labels) try out.writeAll("</g>");
    }
    try out.writeAll("<g class=\"pele-nodes\">");
    for (g.nodes.items[1..]) |*n| {
        if (!n.group) try entitySvg(&g, out, n);
    }
    try out.writeAll("</g></svg>");
    return .{ .type = "er", .mermaidType = "er", .width = w, .height = h };
}

test "ER aliases, keys, generic types and escaped relationship labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [8192]u8 = undefined;
    var out = Writer.fixed(&buffer);
    const result = try render(arena.allocator(),
        \\erDiagram
        \\Invoice["A & B"] {
        \\    List~int~ ids PK, FK "refs & more"
        \\}
        \\Invoice }o..o| Client : "pays & receives"
    , &out);
    try std.testing.expectEqualStrings("er", result.type);
    for ([_]S{ "A &amp; B", "List&lt;int&gt;", "PK, FK", "refs &amp; more", "pays &amp; receives", "stroke-dasharray=\"4 3\"", "id_entity-Invoice-0_entity-Client-1_0" }) |part| try std.testing.expect(std.mem.find(u8, out.buffered(), part) != null);
    try std.testing.expectEqual(2, std.mem.count(u8, out.buffered(), "<circle class=\"pele-marker\""));
}

test "ER loop reserves room for the label and both ends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var out = Writer.fixed(&buffer);
    const result = try render(arena.allocator(), "erDiagram\nA ||--o{ A : handles", &out);
    try std.testing.expectEqual(309, result.width);
    try std.testing.expectEqual(64, result.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M202.03,19H220.03C248.03,19 248.03,45 220.03,45H202.03") != null);
}

test "ER cycles preserve relationship direction and order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [8192]u8 = undefined;
    var out = Writer.fixed(&buffer);
    _ = try render(arena.allocator(), "erDiagram\nA ||--|| B : x\nB ||--|| C : z\nC ||--|| A : y", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "id_entity-C-2_entity-A-0_2\"><path d=\"M110.75,282L110.75,264") != null);
}

test "ER crossing reserves a group entry and routes into the second rank" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [8192]u8 = undefined;
    var out = Writer.fixed(&buffer);
    const result = try render(arena.allocator(), "erDiagram\nsubgraph G\nB ||--|| C : sees\nend\nA ||--|| C : owns", &out);
    try std.testing.expectEqual(214, result.width);
    try std.testing.expectEqual(422, result.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M56,56L56,74L56,257C56,289.5 88,289.5 88,322") != null);
}

test "ER malformed or excessive syntax returns UnsupportedSyntax" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var large: std.ArrayList(u8) = .empty;
    try large.appendSlice(arena.allocator(), "A {\n");
    for (0..4097) |_| try large.appendSlice(arena.allocator(), "int x\n");
    try large.append(arena.allocator(), '}');
    for ([_]S{ "end", "A { int", "A ||--o{ B", "A[missing", "subgraph G\nX", "A\nstyle A fill:url(external)", large.items }) |body| {
        var out = Writer.fixed(&buffer);
        const src = try std.mem.concat(arena.allocator(), u8, &.{ "erDiagram\n", body });
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), src, &out));
    }
}
