const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const S = []const u8;
const W = std.Io.Writer;
const coords = svg.coords;
const invalid = error.UnsupportedSyntax;
const Kind = enum { normal, reverse, highlight, merge, @"cherry-pick" };
const Lane = struct { name: S, order: i32 = 0, head: ?usize = null, index: usize = 0, lo: f64 = 7, hi: f64 = 7, c: f64 = 0 };
const Commit = struct {
    id: S = "",
    msg: S = "",
    kind: Kind = .normal,
    merge: bool = false,
    label: bool = true,
    lane: usize,
    parents: [2]?usize,
    tags: std.ArrayList(S) = .empty,
    m: f64 = 0,
    half: f64 = 7,
    lead: f64 = 0,
    fn after(self: Commit, p: Commit) f64 {
        return p.m + @max(44, p.half + self.half + 8, if (self.lead > 0) p.half + 36 + self.lead else 0);
    }
};
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \t\r");
}
fn take(allocator: std.mem.Allocator, s: *S) !S {
    const a = s.*;
    if (a.len == 0) return invalid;
    if (a[0] == '"' or a[0] == '\'') {
        var i: usize = 1;
        var start: usize = 1;
        var buf = W.Allocating.init(allocator);
        while (i < a.len and a[i] != a[0]) : (i += 1) {
            if (a[i] != '\\') continue;
            try buf.writer.writeAll(a[start..i]);
            i += 1;
            if (i >= a.len) return invalid;
            try buf.writer.writeByte(switch (a[i]) {
                't' => '\t',
                'n' => '\n',
                'r' => '\r',
                'f' => 12,
                'v' => 11,
                'b' => 8,
                '0' => 0,
                else => a[i],
            });
            start = i + 1;
        }
        if (i >= a.len) return invalid;
        s.* = trim(a[i + 1 ..]);
        if (start == 1) return labels.decode(allocator, a[1..i], true);
        try buf.writer.writeAll(a[start..i]);
        return labels.decode(allocator, buf.written(), true);
    }
    const end = std.mem.findAny(u8, a, " \t:") orelse a.len;
    if (end == 0) return invalid;
    s.* = trim(a[end..]);
    return a[0..end];
}
fn less(_: void, a: Lane, b: Lane) bool {
    return a.order < b.order;
}
const labels = @import("git_railroad_text.zig");
const Graph = struct {
    acc: labels.Accessible = .{},
    lanes: std.ArrayList(Lane) = .empty,
    commits: std.ArrayList(Commit) = .empty,
    palette: [8]S = @splat(""),
    title: S = "",
    vertical: bool = false,
    flip: bool = false,
    branches: bool = true,
    rotate: bool = true,
    labels: bool = true,
    parallel: bool = false,
    fn branch(g: Graph, name: S) ?usize {
        for (g.lanes.items, 0..) |l, i| if (eq(l.name, name)) return i;
        return null;
    }
    fn find(g: Graph, id: S) ?usize {
        for (g.commits.items, 0..) |v, i| if (eq(v.id, id)) return i;
        return null;
    }
    fn parse(g: *Graph, a: std.mem.Allocator, source: S) !void {
        if (source.len > 512 * 1024) return error.LimitExceeded;
        try g.lanes.append(a, .{ .name = "main" });
        var seq: usize = 0;
        var current: usize = 0;
        var yaml = false;
        var started = false;
        var rest = source;
        while (rest.len > 0) {
            rest = std.mem.trimStart(u8, rest, " \t\r\n");
            if (started and try g.acc.parse(a, &rest)) continue;
            const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
            var s = trim(rest[0..end]);
            rest = rest[end..];
            if (s.len == 0 or std.mem.startsWith(u8, s, "%%")) continue;
            if (!started and eq(s, "---")) {
                yaml = !yaml;
                continue;
            }
            const cmd = try take(a, &s);
            if (yaml) {
                if (s.len == 0 or s[0] != ':') return invalid;
                const val = std.mem.trim(u8, s[1..], " \t'\"");
                const yes = eq(val, "true");
                const key = std.mem.trim(u8, cmd, "'\"");
                if (key.len == 4 and std.mem.startsWith(u8, key, "git") and key[3] >= '0' and key[3] <= '7') {
                    if (val.len != 7 or val[0] != '#') return invalid;
                    for (val[1..]) |ch| if (!std.ascii.isHex(ch)) return invalid;
                    g.palette[key[3] - '0'] = val;
                } else if (eq(cmd, "title")) g.title = val else if (eq(cmd, "mainBranchName")) g.lanes.items[0].name = val else if (eq(cmd, "mainBranchOrder")) g.lanes.items[0].order = std.fmt.parseInt(i32, val, 10) catch return invalid else if (eq(cmd, "rotateCommitLabel")) g.rotate = yes else if (eq(cmd, "showBranches")) g.branches = yes else if (eq(cmd, "parallelCommits")) g.parallel = yes else if (eq(cmd, "showCommitLabel")) g.labels = yes;
                continue;
            }
            if (!started) {
                if (!std.ascii.eqlIgnoreCase(cmd, "gitGraph")) return invalid;
                started = true;
                if (s.len > 0 and s[0] != ':') {
                    const dir = try take(a, &s);
                    g.flip = eq(dir, "BT");
                    g.vertical = g.flip or eq(dir, "TB");
                    if (!g.vertical and !eq(dir, "LR")) return invalid;
                    if (!eq(s, ":")) return invalid;
                }
                if (s.len > 0 and !eq(s, ":")) return invalid;
                continue;
            }
            if (eq(cmd, "title")) {
                g.title = s;
                continue;
            }
            const head = g.lanes.items[current].head;
            if (eq(cmd, "branch")) {
                const name = try take(a, &s);
                if (g.branch(name) != null) return diag.semantic("Trying to create an existing branch. (Help: Either use a new name if you want create a new branch or try using \"checkout {s}\")", .{name});
                if (g.lanes.items.len >= 1024) return error.LimitExceeded;
                var order: i32 = 0;
                if (s.len > 0) {
                    if (!std.mem.startsWith(u8, s, "order:")) return invalid;
                    order = std.fmt.parseInt(i32, trim(s[6..]), 10) catch return invalid;
                }
                current = g.lanes.items.len;
                try g.lanes.append(a, .{ .name = name, .head = head, .order = order, .index = current });
                continue;
            }
            if (eq(cmd, "checkout") or eq(cmd, "switch")) {
                const name = try take(a, &s);
                current = g.branch(name) orelse return diag.semantic("Trying to checkout branch which is not yet created. (Help try using \"branch {s}\")", .{name});
                if (s.len > 0) return invalid;
                continue;
            }
            const merge = eq(cmd, "merge");
            const pick = eq(cmd, "cherry-pick");
            if (!merge and !pick and !eq(cmd, "commit")) return invalid;
            var v = Commit{ .lane = current, .parents = .{ head, null }, .merge = merge, .kind = if (merge) .merge else if (pick) .@"cherry-pick" else .normal };
            if (merge) {
                const name = try take(a, &s);
                const branch_name = g.lanes.items[current].name;
                if (head != null and eq(g.lanes.items[g.commits.items[head.?].lane].name, name)) return diag.semantic("Cannot merge branch '{s}' into itself.", .{name});
                if (eq(name, branch_name)) return diag.semantic("Incorrect usage of \"merge\". Cannot merge a branch to itself", .{});
                if (head == null) return diag.semantic("Incorrect usage of \"merge\". Current branch ({s})has no commits", .{branch_name});
                const other = g.branch(name) orelse return diag.semantic("Incorrect usage of \"merge\". Branch to be merged ({s}) does not exist", .{name});
                v.parents[1] = g.lanes.items[other].head orelse return diag.semantic("Incorrect usage of \"merge\". Branch to be merged ({s}) has no commits", .{name});
                if (head == v.parents[1]) return diag.semantic("Incorrect usage of \"merge\". Both branches have same head", .{});
            }
            var parent: S = "";
            var tagged = false;
            while (s.len > 0) {
                if (std.mem.startsWith(u8, s, "%%")) break;
                const quoted = s[0] == '"' or s[0] == '\'';
                const key = if (quoted) "msg" else try take(a, &s);
                if (!quoted) {
                    if (s.len == 0 or s[0] != ':') return invalid;
                    s = trim(s[1..]);
                }
                if (!eq(key, "type") and (s.len == 0 or (s[0] != '"' and s[0] != '\''))) return invalid;
                const val = try take(a, &s);
                if (eq(key, "id")) v.id = val else if (eq(key, "msg") and !merge and !pick) v.msg = val else if (eq(key, "parent") and pick) parent = val else if (eq(key, "tag")) {
                    tagged = true;
                    if (val.len > 0) try v.tags.append(a, val);
                } else if (eq(key, "type") and !pick) v.kind = if (eq(val, "REVERSE")) .reverse else if (eq(val, "HIGHLIGHT")) .highlight else if (eq(val, "NORMAL")) .normal else return invalid else return invalid;
            }
            if (pick) {
                const target = g.find(v.id) orelse return diag.semantic("Incorrect usage of \"cherryPick\". Source commit id should exist and provided", .{});
                const src = g.commits.items[target];
                if (src.lane == current or head == null or (src.merge and parent.len == 0)) return error.SemanticError;
                if (parent.len > 0) {
                    const p = g.find(parent) orelse return error.SemanticError;
                    if (p != src.parents[0] and p != src.parents[1]) return error.SemanticError;
                }
                v.parents[1] = target;
                if (!tagged) try v.tags.append(a, try std.fmt.allocPrint(a, "cherry-pick:{s}{s}{s}", .{ v.id, if (src.merge) "|parent:" else "", if (src.merge) parent else "" }));
                v.id = "";
            }
            v.label = g.labels and !pick and (!merge or v.id.len > 0);
            const k = seq;
            seq += 1;
            if (k >= 4096) return error.LimitExceeded;
            if (v.id.len == 0) {
                var salt: u32 = @intCast(k + 1);
                while (true) : (salt +%= 0x9e3779b1) {
                    v.id = try std.fmt.allocPrint(a, "{d}-{x:0>7}", .{ k, (salt *% 0x9e3779b1) >> 4 });
                    if (g.find(v.id) == null) break;
                }
            } else if (g.find(v.id)) |old| {
                if (merge) return error.SemanticError;
                _ = g.commits.orderedRemove(old);
                const last = g.commits.items.len;
                for (g.commits.items) |*item| {
                    for (&item.parents) |*p| remap(p, old, last);
                }
                for (g.lanes.items) |*l| remap(&l.head, old, last);
                for (&v.parents) |*p| remap(p, old, last);
            }
            try g.commits.append(a, v);
            g.lanes.items[current].head = g.commits.items.len - 1;
        }
        if (!started) return invalid;
        std.mem.sort(Lane, g.lanes.items, {}, less);
        const map = try a.alloc(usize, g.lanes.items.len);
        for (g.lanes.items, 0..) |l, i| map[l.index] = i;
        for (g.commits.items) |*v| v.lane = map[v.lane];
    }
    fn pos(g: Graph, m: f64, c: f64) Point {
        return if (g.vertical) .{ .x = c, .y = if (g.flip) -m else m } else .{ .x = m, .y = c };
    }
    fn busy(g: Graph, lane: usize, from: f64, to: f64) bool {
        for (g.commits.items) |v| if (v.lane == lane and v.m > from and v.m < to) return true;
        return false;
    }
    fn layout(g: Graph) f64 {
        var end: f64 = 0;
        const vs = g.commits.items;
        for (vs, 0..) |*v, i| {
            const l = &g.lanes.items[v.lane];
            var tm: f64 = 0;
            var tc: f64 = 0;
            for (v.tags.items) |tag| {
                const w = 17 + metrics.width(tag, 12, 0);
                tm = @max(tm, if (g.vertical) 18 else w);
                tc += if (g.vertical) w + 4 else 21;
            }
            const tag_side = if (tm > 0) 13 + tc else 7;
            var label_side: f64 = 7;
            v.half = @max(7, tm / 2);
            if (v.label) {
                const w = metrics.width(v.id, 12, 0);
                if (g.rotate) label_side = 10 + half * (w + 18) else {
                    label_side = 13 + if (g.vertical) w else @as(f64, 18);
                    v.half = @max(v.half, if (g.vertical) 9 else w / 2);
                }
            }
            l.lo = @max(l.lo, if (g.vertical) label_side else tag_side);
            l.hi = @max(l.hi, if (g.vertical) tag_side else label_side);
            if (!g.vertical and tm > 0) {
                for (v.parents) |p| if (p != null and vs[p.?].lane < v.lane) {
                    v.lead = tm / 2 + 4;
                };
            }
            if (g.parallel) {
                for (v.parents) |p| if (p) |j| {
                    if (j >= i) continue;
                    v.m = @max(v.m, v.after(vs[j]));
                };
            } else if (i > 0) v.m = v.after(vs[i - 1]);
            end = @max(end, v.m);
        }
        for (g.lanes.items, 0..) |*l, i| {
            if (g.branches) {
                const r = if (g.vertical) metrics.width(l.name, 14, 0) / 2 + 8 else 12.5;
                l.lo = @max(l.lo, r);
                l.hi = @max(l.hi, r);
            }
            if (i > 0) {
                const prev = g.lanes.items[i - 1];
                l.c = prev.c + @max(44, prev.hi + l.lo + 8);
            }
        }
        return end;
    }
};
const half = 0.7071067811865476;
const Point = struct {
    x: f64,
    y: f64,
    fn write(p: Point, w: *W) !void {
        try coords(w, "#,#", .{ p.x, p.y });
    }
};
const Bounds = struct {
    x: f64 = 1e30,
    y: f64 = 1e30,
    r: f64 = -1e30,
    b: f64 = -1e30,
    fn grow(self: *Bounds, x: f64, y: f64, r: f64, b: f64) void {
        self.x = @min(self.x, x);
        self.y = @min(self.y, y);
        self.r = @max(self.r, r);
        self.b = @max(self.b, b);
    }
};
fn color(i: usize) S {
    const colors = [_]S{ "4c78a8", "f58518", "54a24b", "e45756", "72b7b2", "eeca3b", "b279a2", "9d755d" };
    inline for (colors, 1..) |hex, k| if (i % 8 + 1 == k) return std.fmt.comptimePrint("var(--pele-series-{d},#{s})", .{ k, hex });
    unreachable;
}
fn text(w: *W, attr: S, s: S, x: f64, y: f64, size: f64) !void {
    try w.print("<text{s}", .{attr});
    try coords(w, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + size * 0.35 });
    try svg.escape(w, s);
    try w.writeAll("</text>");
}
fn curve(w: *W, g: Graph, mid: f64, a: f64, b: f64, end: f64) !void {
    try w.writeByte('C');
    try g.pos(mid, a).write(w);
    try w.writeByte(' ');
    try g.pos(mid, b).write(w);
    try w.writeByte(' ');
    try g.pos(end, b).write(w);
}
fn line(w: *W, p: Point) !void {
    try w.writeByte('L');
    try p.write(w);
}
fn edges(w: *W, g: Graph) !void {
    var open = false;
    for ([_]bool{ false, true }) |straight| for (g.commits.items, 0..) |v, idx| {
        const l = g.lanes.items[v.lane];
        const b = l.c;
        const n = v.m;
        for (v.parents, 0..) |parent, j| {
            const p = g.commits.items[parent orelse continue];
            if (parent.? == idx) continue;
            if ((p.lane == v.lane) != straight) continue;
            if (!open) {
                open = true;
                try w.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke-width=\"2\" stroke-linecap=\"round\">");
            }
            const merge = !straight and j > 0 and v.merge;
            const pick = !straight and j > 0 and !merge;
            const a = g.lanes.items[p.lane].c;
            const m = p.m;
            try w.print("<path class=\"pele-edge{s}\" d=\"M", .{if (merge) " pele-edge-merge" else if (pick) " pele-edge-cherry-pick" else ""});
            try g.pos(m, a).write(w);
            if (straight) try line(w, g.pos(n, b)) else if (n <= m) try curve(w, g, (m + n) / 2, a, b, n) else if (!merge and !g.busy(v.lane, m, n)) {
                const step = @min(36, n - m);
                try curve(w, g, m + step / 2, a, b, m + step);
                try line(w, g.pos(n, b));
            } else {
                const to = if (p.lane < v.lane and n - v.lead > m) n - v.lead else n;
                var step = @min(36, to - m);
                var along = a;
                if (!merge or g.busy(p.lane, m, n)) {
                    along = if (a > b) b + l.hi + 4 else b - l.lo - 4;
                    step = @min(36, (to - m) / 2);
                    try curve(w, g, m + step / 2, a, along, m + step);
                }
                try line(w, g.pos(to - step, along));
                try curve(w, g, to - step / 2, along, b, to);
                if (to < n) try line(w, g.pos(n, b));
            }
            try w.print("\" stroke=\"{s}\"{s}/>", .{ color(if (merge) p.lane else v.lane), if (pick) " stroke-dasharray=\"4 3\"" else "" });
        }
    };
    if (open) try w.writeAll("</g>");
}
fn symbol(w: *W, v: Commit, x: f64, y: f64) !void {
    const col = color(v.lane);
    if (v.kind == .highlight) {
        try coords(w, "<rect x=\"#\" y=\"#\" width=\"16\" height=\"16\" rx=\"2\"", .{ x - 8, y - 8 });
    } else {
        try coords(w, "<circle cx=\"#\" cy=\"#\"", .{ x, y });
        if (v.kind == .merge) {
            try w.print(" r=\"6\" fill=\"var(--_bg)\" stroke=\"{s}\" stroke-width=\"2\"/>", .{col});
            try coords(w, "<circle cx=\"#\" cy=\"#\" r=\"2.5\"", .{ x, y });
        } else try w.writeAll(" r=\"7\"");
    }
    try w.print(" fill=\"{s}\"/>", .{col});
    if (v.kind == .reverse) try coords(w, "<path d=\"M#,#l6,6M#,#l6,-6\" fill=\"none\" stroke=\"var(--_bg)\" stroke-width=\"1.5\" stroke-linecap=\"round\"/>", .{ x - 3, y - 3, x - 3, y + 3 });
    if (v.kind == .@"cherry-pick") try coords(w, "<path d=\"M#,#L#,#L#,#\" fill=\"none\" stroke=\"var(--_bg)\" stroke-linejoin=\"round\"/><circle cx=\"#\" cy=\"#\" r=\"1.8\" fill=\"var(--_bg)\"/><circle cx=\"#\" cy=\"#\" r=\"1.8\" fill=\"var(--_bg)\"/>", .{ x - 2.6, y + 1, x + 0.8, y - 4.2, x + 2.6, y + 1, x - 2.6, y + 2.2, x + 2.6, y + 2.2 });
}
fn commit(w: *W, g: Graph, v: Commit, b: *Bounds) !void {
    const p = g.pos(v.m, g.lanes.items[v.lane].c);
    const x = p.x;
    const y = p.y;
    b.grow(x - 8, y - 8, x + 8, y + 8);
    try w.print("<g class=\"pele-commit pele-commit-{s}{s}\" data-id=\"", .{ @tagName(v.kind), if (v.merge and v.kind != .merge) " pele-commit-merge" else "" });
    try svg.escape(w, v.id);
    try w.writeAll("\">");
    if (v.msg.len > 0) {
        try w.writeAll("<title>");
        try svg.escape(w, v.msg);
        try w.writeAll("</title>");
    }
    try symbol(w, v, x, y);
    if (v.label) {
        const width = metrics.width(v.id, 12, 0);
        var cx = if (g.vertical) x - 13 - width / 2 else x;
        var cy = if (g.vertical) y else y + 22;
        try w.writeAll("<g class=\"pele-commit-label\"");
        if (g.rotate) {
            const k = 9 * half;
            const ax = if (g.vertical) x - 10 - k else x + 3;
            const ay = if (g.vertical) y else y + 10 + k;
            const reach = half * width + k;
            b.grow(ax - reach, if (g.flip) ay - reach else ay - k, ax + k, if (g.flip) ay + k else ay + reach);
            try w.writeAll(if (g.flip) " transform=\"rotate(45 " else " transform=\"rotate(-45 ");
            try coords(w, "# #)\"", .{ ax, ay });
            cx = ax - width / 2;
            cy = ay;
        } else b.grow(cx - width / 2, cy - 9, cx + width / 2, cy + 9);
        try coords(w, "><rect x=\"#\" y=\"#\" width=\"#\" height=\"14\" rx=\"3\" fill=\"var(--_bg)\"/>", .{ cx - width / 2 - 2, cy - 7, width + 4 });
        try text(w, "", v.id, cx, cy, 12);
        try w.writeAll("</g>");
    }
    var offset: f64 = 13;
    const tags = v.tags.items;
    for (0..tags.len) |i| {
        const tag = tags[if (g.vertical) i else tags.len - i - 1];
        const width = metrics.width(tag, 12, 0) + 17;
        const left = if (g.vertical) x + offset else x - width / 2;
        const cy = if (g.vertical) y else y - offset - 9;
        offset += if (g.vertical) width + 4 else 21;
        b.grow(left, cy - 9, left + width, cy + 9);
        try coords(w, "<g class=\"pele-tag\"><path d=\"M#,#L#,#H#V#H#Z\" fill=\"var(--_s)\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"/><circle cx=\"#\" cy=\"#\" r=\"1.5\" fill=\"var(--_b)\"/>", .{ left, cy, left + 7, cy - 9, left + width, cy + 9, left + 7, left + 7, cy });
        try text(w, " fill=\"var(--_fg)\"", tag, left + 11 + (width - 17) / 2, cy, 12);
        try w.writeAll("</g>");
    }
    try w.writeAll("</g>");
}
pub fn render(temp: std.mem.Allocator, source: S, out: *W) !@import("root.zig").Metadata {
    var g = Graph{};
    try g.parse(temp, source);
    const end = g.layout();
    var b = Bounds{};
    var buf = W.Allocating.init(temp);
    const w = &buf.writer;
    if (g.branches) {
        try w.writeAll("<g class=\"pele-branches\" fill=\"none\" font-size=\"14\">");
        for (g.lanes.items, 0..) |l, i| {
            const width = metrics.width(l.name, 14, 0) + 16;
            const p = g.pos(-20 - (if (g.vertical) 25 else width) / 2, l.c);
            const tail = g.pos(end + 20, l.c);
            b.grow(tail.x, tail.y, tail.x, tail.y);
            b.grow(p.x - width / 2, p.y - 12.5, p.x + width / 2, p.y + 12.5);
            try w.writeAll("<g class=\"pele-branch\" data-id=\"");
            try svg.escape(w, l.name);
            try w.writeAll("\"><path class=\"pele-lane\" d=\"M");
            try g.pos(-20, l.c).write(w);
            try line(w, tail);
            try w.print("\" stroke=\"{s}\" stroke-dasharray=\"2 4\"/>", .{color(i)});
            try coords(w, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"25\"", .{ p.x - width / 2, p.y - 12.5, width });
            try w.print(" fill=\"{s}\" style=\"rx:var(--_r)\"/>", .{color(i)});
            try text(w, try ink(g.palette[i % 8]), l.name, p.x, p.y, 14);
            try w.writeAll("</g>");
        }
        try w.writeAll("</g>");
    }
    try edges(w, g);
    if (g.commits.items.len > 0) {
        try w.writeAll("<g class=\"pele-commits\" font-size=\"12\" fill=\"var(--_m)\">");
        for (g.commits.items) |v| try commit(w, g, v, &b);
        try w.writeAll("</g>");
    }
    if (b.x > b.r) b.grow(0, 0, 0, 0);
    const th: f64 = if (g.title.len > 0) 40 else 0;
    const inner = @max(b.r - b.x, metrics.width(g.title, 16, 1));
    const width = @ceil(inner + 16);
    const height = @ceil(b.b - b.y + th + 16);
    var header: [2048]u8 = undefined;
    var h = W.fixed(&header);
    try svg.begin(&h, "gitGraph", width, height, .{ .radius = g.branches, .title = th > 0 });
    const split = std.mem.find(u8, h.buffered(), "\" fill=") orelse unreachable;
    try out.writeAll(h.buffered()[0..split]);
    for (g.palette, 1..) |col, i| if (col.len > 0) {
        try out.print(";--pele-series-{d}:{s}", .{ i, col });
    };
    try g.acc.finish(out, h.buffered()[split..]);
    if (th > 0) {
        try coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{width / 2});
        try svg.escape(out, g.title);
        try out.writeAll("</tspan></text>");
    }
    try coords(out, "<g transform=\"translate(#,#)\">", .{ 8 - b.x + (inner - (b.r - b.x)) / 2, 8 + th - b.y });
    try out.writeAll(buf.written());
    try out.writeAll("</g></svg>");
    return .{ .type = "gitGraph", .mermaidType = "gitGraph", .width = width, .height = height };
}
fn remap(index: *?usize, old: usize, last: usize) void {
    if (index.*) |i| {
        index.* = if (i == old) last else if (i > old) i - 1 else i;
    }
}
fn linear(v: f64) f64 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}
fn ink(col: S) !S {
    const prefix = " class=\"pele-label\" fill=\"";
    if (col.len == 0) return prefix ++ "var(--_bg)\"";
    var lum: f64 = 0;
    for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
        const channel: f64 = @floatFromInt(try std.fmt.parseInt(u8, col[1 + 2 * i ..][0..2], 16));
        lum += weight * linear(channel / 255);
    }
    return if (lum > @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05) prefix ++ "var(--pele-fg-on-light,#1f1f1f)\"" else prefix ++ "var(--pele-fg-on-dark,#fff)\"";
}

test "branch and merge preserve escaped id and message" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var out = W.Allocating.init(arena.allocator());
    const r = try render(arena.allocator(), "gitGraph BT:\ncommit id:\"a&b\" msg:\"<msg>\"\nbranch dev\ncommit\nswitch main\nmerge dev", &out.writer);
    try std.testing.expect(r.height > r.width);
    try std.testing.expect(std.mem.find(u8, out.written(), "data-id=\"a&amp;b\"><title>&lt;msg&gt;</title>") != null);
    try std.testing.expect(std.mem.find(u8, out.written(), "pele-edge-merge") != null);
    try std.testing.expectError(error.SemanticError, render(arena.allocator(), "gitGraph\nmerge missing", &out.writer));
}
