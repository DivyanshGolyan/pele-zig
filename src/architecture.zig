const std = @import("std");
const svg = @import("svg.zig");
const Label = @import("architecture_label.zig");
const Plain = @import("modeling_label.zig");
const common = @import("chart_common.zig");
const take = common.take;
const trim = common.trim;
const eq = common.eq;
const Str = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;
const bad = error.UnsupportedSyntax;
const Side = enum {
    L,
    R,
    T,
    B,
    fn axis(s: Side) usize {
        return @backingInt(s) / 2;
    }
    fn sign(s: Side) f64 {
        return switch (s) {
            .L, .T => -1,
            else => 1,
        };
    }
};
const End = struct { id: Str, node: usize = 0, side: Side, via: bool = false, arrow: bool = false };
const Edge = struct { a: End, b: End, text: Str = "", label: Label = .{} };
const Link = struct { from: End, to: End, other: usize };
const Kind = enum { service, junction, group };
const Item = struct {
    kind: Kind,
    id: Str,
    owner: Str = "",
    icon: Str = "",
    glyph: Str = "",
    text: Str = "",
    label: Label = .{},
    parent: usize = 0,
    depth: usize = 0,
    kids: std.ArrayList(usize) = .empty,
    hints: std.ArrayList(Link) = .empty,
    links: std.ArrayList(Link) = .empty,
    cell: [2]i32 = .{ 0, 0 },
    span: [2]i32 = .{ 1, 1 },
    placed: bool = false,
    first: [2]usize = .{ 0, 0 },
    last: [2]usize = .{ 0, 0 },
    lo: Point = .{ 0, 0 },
    hi: Point = .{ 0, 0 },
    size: Point = .{ 0, 0 },
    center: Point = .{ 0, 0 },
};
fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
fn ident(s: *Str) !Str {
    var n: usize = 0;
    while (n < s.len and (word(s.*[n]) or s.*[n] == '-')) n += 1;
    while (n > 0 and s.*[n - 1] == '-') n -= 1;
    if (n == 0 or !word(s.*[0]) or n > 256) return bad;
    const result = s.*[0..n];
    s.* = trim(s.*[n..]);
    return result;
}
fn id(s: *Str) !Str {
    const name = try ident(s);
    if (std.mem.findScalar(u8, "LRTB", name[0]) != null) return bad;
    for ([_]Str{ "group", "service", "junction", "row", "column", "in", "align", "architecture-beta" }) |k| if (eq(name, k)) return bad;
    return name;
}
fn label(a: Alloc, s: *Str) !Str {
    if (!take(s, "[")) return "";
    if (s.len > 0 and (s.*[0] == '\'' or s.*[0] == '"')) {
        const t = try common.quoted(a, s);
        if (!take(s, "]")) return bad;
        return trim(t);
    }
    const end = std.mem.findAny(u8, s.*, "[]") orelse return bad;
    if (s.*[end] != ']' or end == 0) return bad;
    const t = trim(s.*[0..end]);
    s.* = trim(s.*[end + 1 ..]);
    return t;
}
fn direction(s: *Str) !Side {
    if (s.len == 0) return bad;
    const i = std.mem.findScalar(u8, "LRTB", s.*[0]) orelse return bad;
    s.* = trim(s.*[1..]);
    return @fromBackingInt(@intCast(i));
}
fn parse(a: Alloc, in: *common.Input, edges: *std.ArrayList(Edge), hints: *std.ArrayList(Edge)) ![]Item {
    var items: std.ArrayList(Item) = .empty;
    while (in.line()) |raw| {
        const line = trim(raw);
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (std.mem.startsWith(u8, line, "title") and (line.len == 5 or std.ascii.isWhitespace(line[5]))) {
            const title = trim(line[5 .. std.mem.find(u8, line, "%%") orelse line.len]);
            if (title.len > 0) in.title = title;
            continue;
        }
        if (std.mem.startsWith(u8, line, "accTitle:") or std.mem.startsWith(u8, line, "accDescr:")) {
            const value = trim(line[9 .. std.mem.find(u8, line, "%%") orelse line.len]);
            if (line[3] == 'T') in.acc = value else in.desc = value;
            continue;
        }
        if (std.mem.startsWith(u8, line, "accDescr")) {
            var part = trim(line[8..]);
            if (take(&part, "{")) {
                var desc: std.ArrayList(u8) = .empty;
                while (true) {
                    const end = std.mem.findScalar(u8, part, '}');
                    var words = std.mem.tokenizeAny(u8, part[0 .. end orelse part.len], " \t\r");
                    var first = true;
                    while (words.next()) |token| {
                        if (desc.items.len > 0) try desc.append(a, if (first) '\n' else ' ');
                        try desc.appendSlice(a, token);
                        first = false;
                    }
                    if (end) |idx| {
                        if (trim(part[idx + 1 ..]).len > 0) return bad;
                        break;
                    }
                    part = in.line() orelse return bad;
                }
                in.desc = desc.items;
                continue;
            }
        }
        if (items.items.len >= 1024 or edges.items.len >= 4096 or hints.items.len >= 4096) return bad;
        var s = line;
        const k = try ident(&s);
        const kind: ?Kind = if (eq(k, "service")) .service else if (eq(k, "junction")) .junction else if (eq(k, "group")) .group else null;
        if (kind) |tag| {
            var item = Item{ .kind = tag, .id = try id(&s) };
            if (tag != .junction) {
                if (take(&s, "(")) {
                    const end = std.mem.findScalar(u8, s, ')') orelse return bad;
                    if (end == 0) return bad;
                    item.icon = s[0..end];
                    for (item.icon) |c| if (!word(c) and c != '-' and c != ':') return bad;
                    s = trim(s[end + 1 ..]);
                } else if (tag == .service and s.len > 0 and (s[0] == '"' or s[0] == '\'')) item.glyph = try common.quoted(a, &s);
                item.text = try label(a, &s);
            }
            if (std.mem.startsWith(u8, s, "in") and s.len > 2 and std.ascii.isWhitespace(s[2])) {
                s = trim(s[2..]);
                item.owner = try id(&s);
            }
            try items.append(a, item);
        } else if (eq(k, "align")) {
            const dir = try ident(&s);
            const row = eq(dir, "row");
            if (!row and !eq(dir, "column")) return bad;
            var seen: std.StringHashMapUnmanaged(void) = .empty;
            var prev = try id(&s);
            try seen.put(a, prev, {});
            while (true) {
                const next = try id(&s);
                if (hints.items.len >= 4096 or (try seen.getOrPut(a, next)).found_existing) return bad;
                try hints.append(a, .{ .a = .{ .id = prev, .side = if (row) .R else .B }, .b = .{ .id = next, .side = if (row) .L else .T } });
                prev = next;
                if (s.len == 0 or std.mem.startsWith(u8, s, "%%")) break;
            }
        } else {
            const via = take(&s, "{group}");
            if (!take(&s, ":")) return bad;
            const left = try direction(&s);
            const into = take(&s, "<") or take(&s, ">");
            var text: Str = "";
            if (!take(&s, "--")) {
                if (!take(&s, "-") or !std.mem.startsWith(u8, s, "[")) return bad;
                text = try label(a, &s);
                if (!take(&s, "-")) return bad;
            }
            const arrow = take(&s, "<") or take(&s, ">");
            const right = try direction(&s);
            if (!take(&s, ":")) return bad;
            const dest = try id(&s);
            try edges.append(a, .{ .a = .{ .id = k, .side = left, .via = via, .arrow = into }, .b = .{ .id = dest, .side = right, .via = take(&s, "{group}"), .arrow = arrow }, .text = text });
        }
        if (s.len > 0 and !std.mem.startsWith(u8, s, "%%")) return bad;
    }
    // Services precede junctions regardless of declaration order. The last slot owns the top-level items.
    const all = try a.alloc(Item, items.items.len + 1);
    const root = all.len - 1;
    all[root] = .{ .kind = .group, .id = "" };
    var ids: std.StringHashMapUnmanaged(usize) = .empty;
    var n: usize = 0;
    for ([_]Kind{ .service, .junction, .group }) |tag| {
        for (items.items) |item| {
            if (item.kind != tag) continue;
            const slot = try ids.getOrPut(a, item.id);
            if (slot.found_existing) return bad;
            slot.value_ptr.* = n;
            all[n] = item;
            n += 1;
        }
    }
    for (all[0..root], 0..) |*item, i| {
        const p = if (item.owner.len == 0) root else ids.get(item.owner) orelse return bad;
        if (all[p].kind != .group or (item.kind == .group and p != root and p >= i)) return bad;
        item.parent = p;
        item.depth = all[p].depth + 1;
        try all[p].kids.append(a, i);
    }
    for ([_]std.ArrayList(Edge){ hints.*, edges.* }, 0..) |list, l| {
        for ([_]bool{ false, true }) |like| {
            for (list.items) |*e| {
                if ((e.a.side == e.b.side) != like) continue;
                const x = ids.get(e.a.id) orelse return bad;
                const y = ids.get(e.b.id) orelse return bad;
                if (all[x].kind == .group or all[y].kind == .group) return bad;
                if ((e.a.via or e.b.via) and all[x].parent != root and all[x].parent == all[y].parent) return bad;
                e.a.node = x;
                e.b.node = y;
                if (x == y) continue;
                var u = x;
                var v = y;
                // Link sibling blocks at the lowest common ancestor, retaining the original ports.
                while (all[u].parent != all[v].parent) {
                    if (all[all[u].parent].depth >= all[all[v].parent].depth) u = all[u].parent else v = all[v].parent;
                }
                const one = if (l == 0) &all[u].hints else &all[u].links;
                const two = if (l == 0) &all[v].hints else &all[v].links;
                try one.append(a, .{ .from = e.a, .to = e.b, .other = v });
                try two.append(a, .{ .from = e.b, .to = e.a, .other = u });
            }
        }
    }
    return all;
}

fn anchor(items: []Item, node: usize, block: usize, d: usize) i32 {
    var i = node;
    var x: i32 = 0;
    while (i != block) : (i = items[i].parent) x += items[i].cell[d];
    return x;
}
const Grid = struct {
    items: []Item,
    order: []usize,
    count: usize = 0,
    first: usize = 0,
    wanted: []i32,
    budget: usize = 16000000,
    fn put(g: *Grid, i: usize) void {
        g.items[i].placed = true;
        g.order[g.count] = i;
        g.count += 1;
    }
    fn slide(g: *Grid, item: *Item, d: usize, sign: i32) !i32 {
        const t = 1 - d;
        var offset: i32 = 0;
        while (true) {
            const start = item.cell[d] + offset;
            for (g.order[g.first..g.count]) |idx| {
                if (g.budget == 0) return bad;
                g.budget -= 1;
                const b = &g.items[idx];
                if (b.cell[t] >= item.cell[t] + item.span[t] or item.cell[t] >= b.cell[t] + b.span[t]) continue;
                if (b.cell[d] >= start + item.span[d] or start >= b.cell[d] + b.span[d]) continue;
                offset = b.cell[d] - item.cell[d] + (if (sign > 0) b.span[d] else -item.span[d]);
                break;
            } else return offset;
        }
    }
    fn follow(g: *Grid, i: usize, link: Link) !void {
        const src = &g.items[i];
        const dst = &g.items[link.other];
        if (dst.placed) return;
        const s = link.from.side;
        const e = link.to.side;
        const d = if (s == e) 1 - s.axis() else s.axis();
        const t = 1 - d;
        const sign: i32 = if (s == e or s.sign() > 0) 1 else -1;
        dst.cell[d] = src.cell[d] + (if (sign > 0) src.span[d] else -dst.span[d]);
        dst.cell[t] = src.cell[t] + anchor(g.items, link.from.node, i, t) - anchor(g.items, link.to.node, link.other, t);
        if (s.axis() != e.axis()) dst.cell[t] -= @intFromFloat(e.sign());
        if (s != e and s.axis() == e.axis()) {
            var n: usize = 0;
            for (dst.links.items) |l| {
                if (!g.items[l.other].placed or l.from.side != e or l.to.side != s) continue;
                g.wanted[n] = g.items[l.other].cell[t] + anchor(g.items, l.to.node, l.other, t) - anchor(g.items, l.from.node, link.other, t);
                n += 1;
            }
            if (n > 1) {
                std.mem.sort(i32, g.wanted[0..n], {}, std.sort.asc(i32));
                dst.cell[t] = g.wanted[(n - 1) / 2];
            }
            const f = try g.slide(dst, t, 1);
            if (f > 0) {
                const b = try g.slide(dst, t, -1);
                dst.cell[t] += if (f <= -b) f else b;
            }
        } else dst.cell[d] += try g.slide(dst, d, sign);
        g.put(link.other);
    }
    fn container(g: *Grid, a: Alloc, c: *Item) !void {
        if (c.kids.items.len == 0) return;
        const Part = struct { start: usize, end: usize, min: [2]i32, span: [2]i32 };
        var parts: std.ArrayList(Part) = .empty;
        var area: f64 = 0;
        var widest: i32 = 0;
        g.count = 0;
        for (c.kids.items) |start| {
            if (g.items[start].placed) continue;
            g.first = g.count;
            g.put(start);
            var hint = g.first;
            var edge = g.first;
            var k: usize = 0;
            // Drain new alignments before resuming the edge that discovered them.
            while (edge < g.count) {
                if (hint < g.count) {
                    const from = g.order[hint];
                    hint += 1;
                    for (g.items[from].hints.items) |l| try g.follow(from, l);
                    continue;
                }
                const from = g.order[edge];
                const links = g.items[from].links.items;
                if (k == links.len) {
                    edge += 1;
                    k = 0;
                    continue;
                }
                try g.follow(from, links[k]);
                k += 1;
            }
            var part = Part{ .start = g.first, .end = g.count, .min = .{ 0, 0 }, .span = .{ 1, 1 } };
            for (g.order[g.first..g.count]) |i| {
                const b = &g.items[i];
                for (0..2) |d| {
                    part.min[d] = @min(part.min[d], b.cell[d]);
                    part.span[d] = @max(part.span[d], b.cell[d] + b.span[d]);
                }
            }
            for (0..2) |d| part.span[d] -= part.min[d];
            area += @floatFromInt(part.span[0] * part.span[1]);
            widest = @max(widest, part.span[0]);
            try parts.append(a, part);
        }
        const limit = @max(widest, @as(i32, @intFromFloat(@ceil(@sqrt(area * 2)))));
        var pos = [2]i32{ 0, 0 };
        var shelf: i32 = 0;
        for (parts.items) |p| {
            if (pos[0] + p.span[0] > limit) {
                pos[1] += shelf;
                pos[0] = 0;
                shelf = 0;
            }
            for (g.order[p.start..p.end]) |i| {
                for (0..2) |d| g.items[i].cell[d] += pos[d] - p.min[d];
            }
            pos[0] += p.span[0];
            shelf = @max(shelf, p.span[1]);
            c.span[0] = @max(c.span[0], pos[0]);
        }
        c.span[1] = pos[1] + shelf;
    }
};
fn place(a: Alloc, items: []Item, groups: []Item, root: *Item, edges: usize) !void {
    var grid = Grid{ .items = items, .order = try a.alloc(usize, items.len), .wanted = try a.alloc(i32, edges) };
    var i = groups.len;
    while (i > 0) {
        i -= 1;
        try grid.container(a, &groups[i]);
    }
    try grid.container(a, root);
    for (groups) |*group| {
        for (0..2) |d| group.cell[d] += items[group.parent].cell[d];
    }
    for (items[0 .. items.len - groups.len - 1]) |*node| {
        for (0..2) |d| node.cell[d] += items[node.parent].cell[d];
    }
}
const Point = [2]f64;
const Track = struct { width: f64 = 0, before: f64 = 0, after: f64 = 0, gap: f64 = 0, pos: f64 = 0 };
const Settings = struct { icon: f64, size: f64, pad: f64, badge: f64, small: f64 };
fn setting(in: *common.Input, key: Str, default: f64, min: f64, max: f64) f64 {
    return std.math.clamp(common.number(in.option(key, "")) catch default, min, max);
}
fn measure(a: Alloc, items: []Item, groups: []Item, edges: []Edge, c: Settings) !Point {
    const root = &items[items.len - 1];
    const blocks = items[0 .. items.len - 1];
    var tracks: [2][]Track = undefined;
    for (0..2) |d| {
        const rank = try a.alloc(usize, @intCast(root.span[d]));
        @memset(rank, 0);
        for (blocks) |*b| {
            if (b.kids.items.len == 0) rank[@intCast(b.cell[d])] = 1;
        }
        var n: usize = 0;
        for (rank) |*r| {
            if (r.* != 0) {
                r.* = n;
                n += 1;
            }
        }
        tracks[d] = try a.alloc(Track, n);
        @memset(tracks[d], .{ .gap = @max(40, @round(c.icon * 0.75)) });
        for (blocks) |*b| {
            b.first[d] = rank[@intCast(b.cell[d])];
            b.last[d] = rank[@intCast(b.cell[d] + b.span[d] - 1)];
        }
    }
    for (blocks) |*b| {
        b.label = try Label.init(a, b.text, c.size, if (b.kind == .group) 320 else @max(96, c.icon * 2.25));
        if (b.kind == .group) {
            const badge = if (b.icon.len > 0) c.badge else 0;
            b.size = .{ b.label.w + badge + @as(f64, if (badge > 0 and b.label.w > 0) 6 else 0), @max(b.label.h, badge) };
        } else b.size = .{ @max(c.icon, 2 * @ceil(b.label.w / 2)), c.icon + (if (b.label.h > 0) b.label.h + 4 else 0) };
        if (b.kids.items.len > 0) continue;
        for (0..2) |d| {
            const track = &tracks[d][b.first[d]];
            track.width = @max(track.width, if (b.kind == .group) c.icon / common.f(1 + d) else b.size[d]);
        }
    }
    for (edges) |*edge| {
        edge.label = try Label.init(a, edge.text, c.small, 160);
        if (edge.label.w == 0) continue;
        const s = items[edge.a.node].first;
        const e = items[edge.b.node].first;
        const col = &tracks[0][@min(s[0], e[0])];
        if (s[0] != e[0]) col.gap = @max(col.gap, @ceil(edge.label.w) + 28) else {
            col.width = @max(col.width, 2 * @ceil(edge.label.w / 2) + 8);
            if (s[1] != e[1]) {
                const row = &tracks[1][@min(s[1], e[1])];
                row.gap = @max(row.gap, @ceil(edge.label.h) + 24);
            }
        }
    }
    var i = groups.len;
    while (i > 0) {
        i -= 1;
        const b = &groups[i];
        b.lo[0] += c.pad;
        b.lo[1] += if (b.size[1] > 0) @max(c.pad, b.size[1] + 12) else c.pad;
        b.hi[0] += c.pad;
        b.hi[1] += c.pad;
        var inner = b.lo[0] + b.hi[0];
        for (b.first[0]..b.last[0] + 1) |j| {
            const t = tracks[0][j];
            inner += t.width + (if (j < b.last[0]) t.after + t.gap + tracks[0][j + 1].before else 0);
        }
        if (b.size[0] > 0) b.hi[0] += @max(0, @ceil(b.size[0] + 20 - inner));
        for (0..2) |d| {
            const first = &tracks[d][b.first[d]];
            const last = &tracks[d][b.last[d]];
            first.before = @max(first.before, b.lo[d]);
            last.after = @max(last.after, b.hi[d]);
            const p = &items[b.parent];
            if (p == root) continue;
            if (p.first[d] == b.first[d]) p.lo[d] = @max(p.lo[d], b.lo[d]);
            if (p.last[d] == b.last[d]) p.hi[d] = @max(p.hi[d], b.hi[d]);
        }
    }
    var extent = Point{ 0, 0 };
    for (0..2) |d| {
        for (tracks[d], 0..) |*t, j| {
            t.pos = extent[d] + t.before;
            extent[d] = t.pos + t.width + t.after + (if (j + 1 < tracks[d].len) t.gap else 0);
        }
        for (blocks) |*b| {
            const first = tracks[d][b.first[d]];
            const last = tracks[d][b.last[d]];
            if (b.kind == .group) {
                b.lo[d] = first.pos - b.lo[d];
                b.hi[d] += last.pos + last.width;
            } else {
                b.lo[d] = first.pos + (if (d == 0) (first.width - b.size[d]) / 2 else 0);
                b.hi[d] = b.lo[d] + b.size[d];
                b.center[d] = b.lo[d] + (if (d == 0) b.size[d] else c.icon) / 2;
            }
        }
    }
    return extent;
}

const Port = struct {
    pos: Point,
    lo: Point,
    hi: Point,
    wire: bool = false,
    gap: f64 = 0,
    end: End,
    fn init(items: []Item, end: End, c: Settings) Port {
        const b = &items[end.node];
        const d = end.side.axis();
        const sign = end.side.sign();
        var p = Port{ .pos = b.center, .lo = b.lo, .hi = b.hi, .end = end };
        if (end.via and b.parent != items.len - 1) {
            const group = &items[b.parent];
            p.lo = group.lo;
            p.hi = group.hi;
            p.wire = b.kind == .junction;
            p.pos[d] = if (sign < 0) p.lo[d] else p.hi[d];
        } else if (b.kind == .junction) {
            p.gap = 3;
            p.lo = p.pos;
            p.hi = p.pos;
        } else if (d == 0) p.pos[0] += sign * c.icon / 2 else p.pos[1] = if (sign < 0) b.lo[1] else b.hi[1] + @as(f64, if (b.label.h > 0) 2 else 0);
        return p;
    }
    fn shift(p: Port, amount: f64) Point {
        var v = p.pos;
        v[p.end.side.axis()] += amount * p.end.side.sign();
        return v;
    }
    fn marker(p: Port, out: *Writer) !void {
        if (!p.end.arrow) return;
        const v = p.shift(p.gap);
        var dir = Point{ 0, 0 };
        dir[p.end.side.axis()] = -p.end.side.sign();
        try Plain.marker(out, v[0], v[1], dir[0], dir[1]);
    }
};
const Bounds = struct {
    lo: Point = .{ 0, 0 },
    hi: Point,
    fn include(b: *Bounds, p: Point, half: Point) void {
        for (0..2) |d| {
            b.lo[d] = @min(b.lo[d], p[d] - half[d]);
            b.hi[d] = @max(b.hi[d], p[d] + half[d]);
        }
    }
};
const Run = struct { x: f64, y0: f64, y1: f64 };
const Path = struct {
    points: [8]Point = undefined,
    n: usize = 0,
    fn add(p: *Path, v: Point) void {
        if (p.n > 0) {
            const last = p.points[p.n - 1];
            if (@abs(last[0] - v[0]) < 0.01 and @abs(last[1] - v[1]) < 0.01) return;
            if (p.n >= 2) {
                for (0..2) |d| {
                    if (@abs(v[d] - last[d]) < 0.01 and @abs(p.points[p.n - 2][d] - last[d]) < 0.01) {
                        p.points[p.n - 1] = v;
                        return;
                    }
                }
            }
        }
        p.points[p.n] = v;
        p.n += 1;
    }
    fn bends(p: *Path, s: Port, e: Port) void {
        const d = s.end.side.axis();
        const t = 1 - d;
        const sign = s.end.side.sign();
        var a = s.shift(12);
        var b = e.shift(12);
        if (d != e.end.side.axis()) {
            var corner = s.pos;
            corner[d] = e.pos[d];
            if ((corner[d] - s.pos[d]) * sign > 0 and (corner[t] - e.pos[t]) * e.end.side.sign() > 0) {
                p.add(corner);
                return;
            }
            corner[d] = a[d];
            corner[t] = b[t];
            p.add(a);
            p.add(corner);
            p.add(b);
            return;
        }
        const offset = @abs(e.pos[t] - s.pos[t]);
        if (s.end.side != e.end.side and (e.pos[d] - s.pos[d]) * sign > 0) {
            if (offset < 0.5) return;
            const lo = if (sign > 0) s.hi[d] else e.hi[d];
            const hi = if (sign > 0) e.lo[d] else s.lo[d];
            a[d] = if (lo < hi) (lo + hi) / 2 else (s.pos[d] + e.pos[d]) / 2;
        } else if (s.end.side == e.end.side and offset >= 1) {
            a[d] = if (sign > 0) @max(a[d], b[d]) else @min(a[d], b[d]);
        } else {
            const lane = if (s.hi[t] + 12 <= e.lo[t]) (s.hi[t] + e.lo[t]) / 2 else if (e.hi[t] + 12 <= s.lo[t]) (e.hi[t] + s.lo[t]) / 2 else @max(s.hi[t], e.hi[t]) + 12;
            p.add(a);
            a[t] = lane;
            p.add(a);
            a[d] = b[d];
            p.add(a);
            p.add(b);
            return;
        }
        b[d] = a[d];
        p.add(a);
        p.add(b);
    }
    fn length(a: Point, b: Point) f64 {
        const x = b[0] - a[0];
        const y = b[1] - a[1];
        return @sqrt(x * x + y * y);
    }
    fn toward(a: Point, b: Point, len: f64, r: f64) Point {
        if (len == 0 or r <= 0) return a;
        return .{ a[0] + (b[0] - a[0]) / len * r, a[1] + (b[1] - a[1]) / len * r };
    }
    fn shorten(v: *Point, next: Point, p: Port) void {
        if (p.wire or !p.end.arrow) return;
        const len = length(v.*, next);
        v.* = toward(v.*, next, len, @min(len - 1, 7 + p.gap));
    }
    fn draw(path: *Path, out: *Writer, s: Port, e: Port) !void {
        const pts = path.points[0..path.n];
        const end = pts.len - 1;
        shorten(&pts[0], pts[1], s);
        shorten(&pts[end], pts[end - 1], e);
        try out.print("<g class=\"pele-edge\" data-id=\"{s}-{s}\"><path d=\"", .{ s.end.id, e.end.id });
        try svg.coords(out, "M#,#", pts[0]);
        for (1..end) |i| {
            const v = pts[i];
            const before = length(v, pts[i - 1]);
            const after = length(v, pts[i + 1]);
            const r = @min(6, before / 2, after / 2);
            if (r < 0.5) {
                try svg.coords(out, "L#,#", v);
                continue;
            }
            const a = toward(v, pts[i - 1], before, r);
            const b = toward(v, pts[i + 1], after, r);
            try svg.coords(out, "L#,#Q#,# #,#", .{ a[0], a[1], v[0], v[1], b[0], b[1] });
        }
        try svg.coords(out, "L#,#\"/>", pts[end]);
        try s.marker(out);
        try e.marker(out);
        try out.writeAll("</g>");
    }
};
fn route(a: Alloc, items: []Item, c: Settings, edge: *const Edge, bounds: *Bounds, runs: *std.ArrayList(Run), out: *Writer, labels: *Writer) !void {
    var s = Port.init(items, edge.a, c);
    var e = Port.init(items, edge.b, c);
    if (std.mem.eql(f64, &s.pos, &e.pos) and (s.end.side == e.end.side or (s.end.side.axis() == 1 and e.end.side.axis() == 1))) {
        const t = 1 - s.end.side.axis();
        s.pos[t] -= 8;
        e.pos[t] += 8;
    }
    var path = Path{};
    if (s.wire) path.add(items[edge.a.node].center);
    path.add(s.pos);
    path.bends(s, e);
    path.add(e.pos);
    if (e.wire) path.add(items[edge.b.node].center);
    if (path.n < 2) return;
    const pts = path.points[0..path.n];
    var best: usize = 0;
    var flat: usize = 0;
    var longest: f64 = -1;
    var horizontal: f64 = -1;
    for (pts, 0..) |p, i| {
        bounds.include(p, .{ 4, 4 });
        if (i + 1 == pts.len) break;
        const q = pts[i + 1];
        const len = @abs(q[0] - p[0]) + @abs(q[1] - p[1]);
        if (len > longest) {
            best = i;
            longest = len;
        }
        if (@abs(q[1] - p[1]) < 0.01) {
            if (len > horizontal) {
                horizontal = len;
                flat = i;
            }
        } else try runs.append(a, .{ .x = p[0], .y0 = @min(p[1], q[1]), .y1 = @max(p[1], q[1]) });
    }
    const l = edge.label;
    if (l.w > 0) {
        const at = if (horizontal >= l.w + 8) flat else best;
        const p = pts[at];
        const q = pts[at + 1];
        var v = Point{ (p[0] + q[0]) / 2, (p[1] + q[1]) / 2 };
        const half = Point{ l.w / 2 + 4, l.h / 2 };
        const d: usize = if (@abs(p[0] - q[0]) < 0.01) 0 else 1;
        for ([_]Port{ s, e }) |port| {
            if (v[0] + half[0] <= port.lo[0] or v[0] - half[0] >= port.hi[0] or v[1] + half[1] <= port.lo[1] or v[1] - half[1] >= port.hi[1]) continue;
            v[d] = if (v[d] >= (port.lo[d] + port.hi[d]) / 2) port.hi[d] + half[d] + 4 else port.lo[d] - half[d] - 4;
        }
        bounds.include(v, half);
        try labels.print("<g class=\"pele-edge-label\" data-id=\"{s}-{s}\">", .{ edge.a.id, edge.b.id });
        try svg.coords(labels, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"3\" fill=\"var(--_bg)\"/>", .{ v[0] - half[0], v[1] - half[1], l.w + 8, l.h });
        try l.draw(labels, v[0], v[1], "");
        try labels.writeAll("</g>");
    }
    try path.draw(out, s, e);
}

fn icon(out: *Writer, name: Str, x: f64, y: f64, size: f64) !void {
    try out.writeAll("<svg class=\"pele-icon\" data-icon=\"");
    try svg.escape(out, name);
    try svg.coords(out, "\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">", .{ x, y, size, size });
    const paths = [_][2]Str{
        .{ "database", "M4 6a8 3 0 1 0 16 0a8 3 0 1 0-16 0M4 6v12a8 3 0 0 0 16 0V6M4 12a8 3 0 0 0 16 0" },
        .{ "server", "M3 4h18v7H3zM3 13h18v7H3zM7 7.5h.01M7 16.5h.01M11 7.5h6M11 16.5h6" },
        .{ "disk", "M5 3h14v18H5zM12 6.5a4 4 0 1 0 0 8a4 4 0 1 0 0-8M12 10.5h.01M8 18h3" },
        .{ "internet", "M3 12a9 9 0 1 0 18 0a9 9 0 1 0-18 0M3 12h18M12 3a13 13 0 0 0 0 18M12 3a13 13 0 0 1 0 18" },
        .{ "cloud", "M7 18a4 4 0 0 1-.5-7.97A6 6 0 0 1 18 9.5a4.25 4.25 0 0 1-.5 8.5z" },
    };
    for (paths) |pair| {
        if (eq(name, pair[0])) try out.print("<path d=\"{s}\" stroke=\"var(--_fg)\" stroke-width=\"1.5\"/>", .{pair[1]});
    }
    try out.writeAll("</svg>");
}
fn groupSvg(out: *Writer, g: *Item, c: Settings, runs: []Run) !void {
    const x = g.lo[0];
    const y = g.lo[1];
    const w = g.hi[0] - x;
    try out.print("<g class=\"pele-cluster\" data-id=\"{s}\">", .{g.id});
    try svg.coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ x, y, w, g.hi[1] - y });
    if (g.size[0] > 0) {
        var start = x + 10;
        for (runs) |r| {
            if (r.y0 >= y + g.size[1] + 12 or r.y1 <= y or r.x <= x or r.x >= x + w) continue;
            if (r.x - 6 - start >= g.size[0]) break;
            start = @max(start, r.x + 6);
        } else if (x + w - 10 - start < g.size[0]) {
            start = x + 10;
        }
        if (start + g.size[0] > x + w - 4) start = x + 10;
        const cy = y + 6 + g.size[1] / 2;
        if (g.icon.len > 0) {
            try icon(out, g.icon, start, cy - c.badge / 2, c.badge);
            start += c.badge + 6;
        }
        try g.label.draw(out, start + g.label.w / 2, cy, " class=\"pele-cluster-label\" fill=\"var(--_m)\"");
    }
    try out.writeAll("</g>");
}
fn textIcon(a: Alloc, out: *Writer, text: Str, c: Settings) !void {
    const size = @max(6, @round(c.size * 0.75));
    const w = c.icon - 8;
    var l = try Plain.init(a, text, size, w, 0);
    const step = l.h / common.f(l.lines.len);
    const max: usize = @intFromFloat(@max(1, @floor((c.icon - 4) / step)));
    const lines = try a.dupe(Str, l.lines[0..@min(max, l.lines.len)]);
    const width = @import("metrics.zig").width;
    for (lines, 0..) |*line, i| {
        if (width(line.*, size, 0) <= w and !(l.lines.len > max and i + 1 == max)) continue;
        var end: usize = 0;
        while (end < line.len) {
            const next = end + (std.unicode.utf8ByteSequenceLength(line.*[end]) catch return bad);
            if (next > line.len or width(line.*[0..next], size, 0) + width("…", size, 0) > w) break;
            end = next;
        }
        line.* = try std.mem.concat(a, u8, &.{ std.mem.trimEnd(u8, line.*[0..end], " \t"), "…" });
    }
    l.lines = lines;
    l.h = step * common.f(lines.len);
    var buf: [80]u8 = undefined;
    try l.draw(out, 0, c.icon / 2, try std.fmt.bufPrint(&buf, " class=\"pele-icon-text\" font-size=\"{d}\"", .{size}));
}
fn nodeSvg(a: Alloc, out: *Writer, b: *Item, c: Settings) !void {
    const half = c.icon / 2;
    try out.print("<g class=\"pele-node pele-{s}\" data-id=\"{s}\"", .{ @tagName(b.kind), b.id });
    try svg.coords(out, " transform=\"translate(#,#)\">", .{ b.center[0], b.lo[1] });
    if (b.kind == .junction) return svg.coords(out, "<circle cy=\"#\" r=\"3\" fill=\"var(--_l)\"/></g>", .{half});
    try svg.coords(out, "<rect x=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ -half, c.icon, c.icon });
    if (b.icon.len > 0) try icon(out, b.icon, -half / 2, half / 2, half) else if (b.glyph.len > 0) try textIcon(a, out, b.glyph, c);
    try b.label.draw(out, 0, c.icon + 4 + b.label.h / 2, " class=\"pele-label\"");
    try out.writeAll("</g>");
}
fn runLess(_: void, a: Run, b: Run) bool {
    return a.x < b.x;
}
pub fn render(temp: Alloc, source: Str, out: *Writer) !@import("root.zig").Metadata {
    var in = try common.Input.init(temp, source, "architecture");
    var edges: std.ArrayList(Edge) = .empty;
    var hints: std.ArrayList(Edge) = .empty;
    const items = try parse(temp, &in, &edges, &hints);
    const root = &items[items.len - 1];
    var n: usize = 0;
    while (items[n].kind != .group) n += 1;
    const groups = items[n .. items.len - 1];
    const nodes = items[0..n];
    const size = setting(&in, "fontSize", 16, 4, 128);
    const c = Settings{ .icon = setting(&in, "iconSize", 48, 8, 512), .size = size, .pad = setting(&in, "padding", 20, 0, 256), .badge = @round(size * 1.25), .small = @round(size * 0.875) };
    try place(temp, items, groups, root, edges.items.len);
    var bounds = Bounds{ .hi = try measure(temp, items, groups, edges.items, c) };
    var paths = Writer.Allocating.init(temp);
    var labels = Writer.Allocating.init(temp);
    var runs: std.ArrayList(Run) = .empty;
    for (edges.items) |*e| try route(temp, items, c, e, &bounds, &runs, &paths.writer, &labels.writer);
    const title = try Plain.init(temp, in.title, size, 4000, 1);
    const extra = if (title.h > 0) title.h + 12 else 0;
    const w = @ceil(@max(bounds.hi[0] - bounds.lo[0], title.w) + 16);
    const h = @ceil(bounds.hi[1] - bounds.lo[1] + extra + 16);
    const radius = groups.len > 0 or (n > 0 and nodes[0].kind == .service);
    var head = Writer.Allocating.init(temp);
    const meta = try in.begin(&head.writer, "architecture", w, h, radius);
    const pos = std.mem.find(u8, head.written(), "font:16px").?;
    var bold = false;
    for (items) |*b| bold = bold or b.label.bold;
    for (edges.items) |*e| bold = bold or e.label.bold;
    const mono = std.mem.find(u8, head.written(), ";--_fm:").?;
    try out.writeAll(head.written()[0..mono]);
    if (bold) try out.writeAll(";--_w:var(--pele-bold-weight,bold)");
    try out.writeAll(head.written()[mono..pos]);
    try svg.coords(out, "font:#px", .{size});
    try out.writeAll(head.written()[pos + 9 ..]);
    try title.draw(out, w / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    if (items.len > 1) {
        try svg.coords(out, "<g transform=\"translate(#,#)\">", .{ @round((w - (bounds.hi[0] - bounds.lo[0])) / 2 - bounds.lo[0]), @round(8 + extra - bounds.lo[1]) });
        if (groups.len > 0) {
            std.mem.sort(Run, runs.items, {}, runLess);
            try out.writeAll("<g class=\"pele-clusters\">");
            for (groups) |*g| try groupSvg(out, g, c, runs.items);
            try out.writeAll("</g>");
        }
        if (paths.written().len > 0) {
            try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\" stroke-linejoin=\"round\">");
            try out.writeAll(paths.written());
            try out.writeAll("</g>");
        }
        if (labels.written().len > 0) {
            try svg.coords(out, "<g class=\"pele-edge-labels\" font-size=\"#\">", .{c.small});
            try out.writeAll(labels.written());
            try out.writeAll("</g>");
        }
        if (n > 0) {
            try out.writeAll("<g class=\"pele-nodes\">");
            for (nodes) |*b| try nodeSvg(temp, out, b, c);
            try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return meta;
}

test "architecture clips the wire to the arrow and keeps icon labels below the service" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\architecture-beta
        \\service web(server)[Web]
        \\service db(database)[DB]
        \\web:R --> L:db
    , &out.writer);
    try std.testing.expectEqualStrings("architecture", meta.mermaidType);
    try std.testing.expectEqual(152, meta.width);
    try std.testing.expectEqual(92, meta.height);
    for ([_]Str{ "M48,24L81,24", "M88,24L80,27.36L80,20.64Z", "data-icon=\"database\"", "y=\"69.6\" text-anchor=\"middle\">Web" }) |part| try std.testing.expect(std.mem.find(u8, out.written(), part) != null);
}

test "junction wire continues past the group marker and edge text stays clear" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\architecture-beta
        \\group g[Net]
        \\junction j in g
        \\service a[**A** & B]
        \\j{group}:R <-[read]-> L:a
    , &out.writer);
    try std.testing.expectEqual(209, meta.width);
    try std.testing.expectEqual(173, meta.height);
    for ([_]Str{ "M44,60L138,60", "M88,60L96,56.64L96,63.36Z", "font-weight=\"var(--_w)\">A</tspan><tspan> &amp; B", "pele-edge-label\" data-id=\"j-a\"" }) |part| try std.testing.expect(std.mem.find(u8, out.written(), part) != null);
}

test "architecture preserves title-prefixed edge ids and escapes accessibility text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    _ = try render(arena.allocator(),
        \\architecture-beta
        \\accDescr {
        \\  API   &   client
        \\  <network>
        \\}
        \\service title_api
        \\service front
        \\title_api:L -- R:front
    , &out.writer);
    try std.testing.expect(std.mem.find(u8, out.written(), "API &amp; client\n&lt;network&gt;</desc>") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "data-id=\"title_api-front\"") != null);
}

test "architecture rejects invalid references, repeated ids, malformed ports and oversized input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    inline for ([_]Str{ "group a in b\ngroup b in a", "service a in missing", "service x\njunction x", "service x\nx:L -- R:y", "service x\nservice y\nx:L -- :y", "group a\nservice x in a\nservice y in a\nx{group}:B -- T:y", "service a\nalign row a a", "service a[bad", "accDescr {missing end" }) |body| {
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), "architecture-beta\n" ++ body, &out.writer));
    }
    var large = Writer.Allocating.init(arena.allocator());
    try large.writer.writeAll("architecture-beta\n");
    for (0..1025) |i| try large.writer.print("junction x{d}\n", .{i});
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), large.written(), &out.writer));
    try std.testing.expectEqual(0, out.written().len);
}

test "nested groups align a shared destination with the median source" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\---
        \\title: Example
        \\config:
        \\  architecture:
        \\    iconSize: 32
        \\    padding: 10
        \\---
        \\architecture-beta
        \\group root
        \\group api in root
        \\service a in api
        \\service b in api
        \\service c in api
        \\service d in root
        \\a:R --> L:d
        \\b:R --> L:d
        \\c:R --> L:d
        \\align column c b a
    , &out.writer);
    try std.testing.expectEqual(160, meta.width);
    try std.testing.expectEqual(268, meta.height);
    try std.testing.expect(std.mem.find(u8, out.written(), "data-id=\"b\" transform=\"translate(36,92)") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "data-id=\"d\" transform=\"translate(118,92)") != null);
}
