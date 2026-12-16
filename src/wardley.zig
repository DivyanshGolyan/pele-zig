const std = @import("std");
const c = @import("chart_common.zig");
const svg = @import("svg.zig");
const Label = @import("modeling_label.zig");
const S = c.Text;
const A = std.mem.Allocator;
const W = std.Io.Writer;
const coords = svg.coords;
const esc = svg.escape;
const take = c.take;
const trim = c.trim;
const eq = c.eq;
const bad = error.UnsupportedSyntax;
const Point = struct { x: f64, y: f64 };
const Offset = struct { x: f64, y: f64 };
const Strategy = enum { build, buy, outsource, market };
const Node = struct {
    id: S,
    name: S,
    p: Point,
    offset: ?Offset = null,
    anchor: bool = false,
    strategy: ?Strategy = null,
    inertia: bool = false,
    original_y: f64 = 0,
    parent: bool = false,
    child: bool = false,
    busy: u8 = 0,
    label: Label = .{},

    fn occupy(n: *Node, x: f64, y: f64) void {
        if (@abs(x) < 0.25 or @abs(y) < 0.25) return;
        n.busy |= if (x > 0) @as(u8, if (y < 0) 1 else 2) else @as(u8, if (y < 0) 4 else 8);
    }

    fn reach(n: Node, x: f64, y: f64) f64 {
        if (n.anchor) return 1 / std.math.hypot(x / (n.label.w / 2 + 5), y / 10.4);
        return if (n.parent) 10.0 / std.math.sqrt2 else if (n.strategy != null) 12 else 6;
    }
};
const Stage = struct { name: S, end: ?f64 = null };
const Flow = enum { forward, backward, both };
const Edge = struct { from: S, to: S, flow: ?Flow = null, dashed: bool = false, label: S = "" };
const Item = struct { name: S, p: Point };
const Annotation = struct {
    num: u32,
    p: Point,
    text: S,
    row: Label = .{},

    fn less(_: void, l: Annotation, r: Annotation) bool {
        return l.num < r.num;
    }
};
const Pipeline = struct { parent: S, children: std.ArrayList(Node) = .empty };
const Trend = struct { id: S, x: f64 };
const Map = struct {
    nodes: std.ArrayList(Node) = .empty,
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    labels: std.StringHashMapUnmanaged(usize) = .empty,
    stages: std.ArrayList(Stage) = .empty,
    pipelines: std.ArrayList(Pipeline) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    trends: std.ArrayList(Trend) = .empty,
    notes: std.ArrayList(Item) = .empty,
    forces: [2]std.ArrayList(Item) = .{ .empty, .empty },
    annotations: std.ArrayList(Annotation) = .empty,
    box: ?Point = null,

    fn add(m: *Map, a: A, n: Node) !void {
        const entry = try m.ids.getOrPut(a, n.id);
        if (entry.found_existing) {
            const old = &m.nodes.items[entry.value_ptr.*];
            const offset = n.offset orelse old.offset;
            old.* = n;
            old.offset = offset;
        } else {
            entry.value_ptr.* = m.nodes.items.len;
            try m.nodes.append(a, n);
        }
    }

    fn resolve(m: *Map, key: S) ?*Node {
        const i = m.ids.get(key) orelse m.labels.get(key) orelse return null;
        return &m.nodes.items[i];
    }
};

fn before(s: *S, delimiter: u8) !S {
    const end = std.mem.findScalar(u8, s.*, delimiter) orelse return bad;
    const t = trim(s.*[0..end]);
    s.* = trim(s.*[end + 1 ..]);
    return t;
}

fn name(a: A, s: *S) !S {
    if (s.len == 0) return bad;
    if (s.*[0] == '"' or s.*[0] == '\'') return c.quoted(a, s);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const b = s.*[i];
        if (b == '-' and i + 1 < s.len and (s.*[i + 1] == '>' or s.*[i + 1] == '.' or s.*[i + 1] == '-')) break;
        if (!std.ascii.isAlphanumeric(b) and std.mem.findScalar(u8, "_()&- \t", b) == null) break;
        if ((b == ' ' or b == '\t') and i + 1 < s.len and std.ascii.isDigit(s.*[i + 1])) break;
    }
    const t = trim(s.*[0..i]);
    if (t.len == 0) return bad;
    s.* = trim(s.*[i..]);
    return t;
}
const Numeric = enum { decimal, integer, coordinate, signed };

fn scalar(t: S, kind: Numeric) !f64 {
    var raw = t;
    if (kind == .signed and take(&raw, "-")) return -try scalar(raw, .integer);
    if (raw.len == 0 or !std.ascii.isDigit(raw[0]) or !std.ascii.isDigit(raw[raw.len - 1])) return bad;
    if (raw.len > 1 and raw[0] == '0' and std.mem.findScalar(u8, raw, '.') == null) return bad;
    const dot = std.mem.findScalar(u8, raw, '.') != null;
    if ((kind == .decimal and !dot) or ((kind == .integer or kind == .signed) and dot)) return bad;
    return c.number(raw);
}

fn fraction(v: f64) !f64 {
    if (v > 100 or v < 0) return bad;
    return (if (v <= 1) v * 100 else v) / 100;
}

fn pair(s: *S, comptime kind: Numeric) !Point {
    if (!take(s, "[")) return bad;
    const x = try scalar(try before(s, ','), kind);
    const y = try scalar(try before(s, ']'), kind);
    if (kind == .integer or kind == .signed) return .{ .x = x, .y = y };
    return .{ .x = try fraction(y), .y = try fraction(x) };
}

fn component(a: A, s: *S, child: bool) !Node {
    const id = try name(a, s);
    var n = Node{ .id = id, .name = id, .child = child, .p = if (child) blk: {
        if (!take(s, "[")) return bad;
        break :blk .{ .x = try fraction(try scalar(try before(s, ']'), .decimal)), .y = 0 };
    } else try pair(s, .decimal) };
    if (take(s, "label")) {
        const p = try pair(s, .signed);
        n.offset = .{ .x = std.math.clamp(p.x, -5000, 5000), .y = std.math.clamp(p.y, -5000, 5000) };
    }
    if (child) return n;
    if (take(s, "(")) {
        const word = try before(s, ')');
        if (eq(word, "inertia")) {
            n.inertia = true;
            return n;
        }
        n.strategy = std.meta.stringToEnum(Strategy, word) orelse return bad;
    }
    if (take(s, "(")) {
        if (!eq(try before(s, ')'), "inertia")) return bad;
        n.inertia = true;
    } else n.inertia = take(s, "inertia");
    return n;
}

fn port(s: *S) ?Flow {
    if (take(s, "<>")) return .both;
    if (take(s, "<")) return .backward;
    if (take(s, ">")) return .forward;
    return null;
}

fn edge(a: A, s: *S) !Edge {
    var e = Edge{ .from = try name(a, s), .to = "" };
    if (std.mem.startsWith(u8, s.*, "+") and !std.mem.startsWith(u8, s.*, "+'")) {
        _ = take(s, "+");
        e.flow = port(s) orelse return bad;
    }
    var arrow: ?Flow = null;
    if (take(s, "+'")) {
        e.label = try before(s, '\'');
        arrow = port(s) orelse return bad;
    } else if (take(s, "-.->")) e.dashed = true else _ = take(s, "-->") or take(s, "->") or take(s, ">");
    e.to = try name(a, s);
    if (take(s, "+")) {
        const end = port(s) orelse return bad;
        if (e.flow == null) e.flow = end;
    }
    if (e.flow == null) e.flow = arrow;
    if (take(s, ";")) {
        if (arrow == null) e.label = s.*;
        s.* = "";
    }
    return e;
}

fn parse(a: A, in: *c.Input, plot: *Plot) !Map {
    var m = Map{};
    var components: std.ArrayList(Node) = .empty;
    var pending: ?*Pipeline = null;
    var count: usize = 0;
    while (in.line()) |raw| {
        const line = trim(raw);
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        count += 1;
        if (count > 4096 or line.len > 8192) return bad;
        var s = line;
        if (pending) |p| {
            if (take(&s, "}")) {
                if (p.children.items.len == 0) return bad;
                pending = null;
            } else {
                if (!take(&s, "component")) return bad;
                try p.children.append(a, try component(a, &s, true));
            }
        } else if (take(&s, "accDescr")) {
            if (take(&s, ":")) {
                in.desc = trim(s[0 .. std.mem.find(u8, s, "%%") orelse s.len]);
                continue;
            }
            if (!take(&s, "{")) return bad;
            var desc: std.ArrayList(u8) = .empty;
            while (true) {
                const end = std.mem.findScalar(u8, s, '}');
                const part = trim(s[0 .. end orelse s.len]);
                if (part.len > 0) {
                    if (desc.items.len > 0) try desc.append(a, '\n');
                    try desc.appendSlice(a, part);
                }
                if (end) |i| {
                    s = trim(s[i + 1 ..]);
                    break;
                }
                s = in.line() orelse return bad;
            }
            in.desc = desc.items;
        } else if (take(&s, "accTitle")) {
            if (!take(&s, ":")) return bad;
            in.acc = trim(s[0 .. std.mem.find(u8, s, "%%") orelse s.len]);
            continue;
        } else if (take(&s, "title ") or take(&s, "title\t")) {
            in.title = trim(s[0 .. std.mem.find(u8, s, "%%") orelse s.len]);
            continue;
        } else if (take(&s, "size")) {
            const dims = try pair(&s, .integer);
            plot.w = dimension(dims.x);
            plot.h = dimension(dims.y);
        } else if (take(&s, "evolution")) {
            m.stages.clearRetainingCapacity();
            while (true) {
                var stage = Stage{ .name = trim(try name(a, &s)) };
                if (take(&s, "@")) {
                    const end = std.mem.findAny(u8, s, " \t/-") orelse s.len;
                    stage.end = try scalar(s[0..end], .decimal);
                    s = trim(s[end..]);
                }
                if (take(&s, "/")) stage.name = try std.fmt.allocPrint(a, "{s} / {s}", .{ stage.name, trim(try name(a, &s)) });
                try m.stages.append(a, stage);
                if (!take(&s, "->")) break;
            }
            if (m.stages.items.len < 2) return bad;
        } else if (take(&s, "anchor")) {
            const id = try name(a, &s);
            try m.add(a, .{ .id = id, .name = id, .anchor = true, .p = try pair(&s, .decimal) });
        } else if (take(&s, "component")) {
            try components.append(a, try component(a, &s, false));
        } else if (take(&s, "pipeline")) {
            const id = try name(a, &s);
            if (!take(&s, "{")) return bad;
            try m.pipelines.append(a, .{ .parent = id });
            pending = &m.pipelines.items[m.pipelines.items.len - 1];
        } else if (take(&s, "evolve")) {
            const id = try name(a, &s);
            const x = try fraction(try scalar(trim(s[0 .. std.mem.find(u8, s, "%%") orelse s.len]), .decimal));
            for (m.trends.items) |*t| {
                if (eq(t.id, id)) {
                    t.x = x;
                    break;
                }
            } else try m.trends.append(a, .{ .id = id, .x = x });
            s = "";
        } else if (take(&s, "note")) {
            const text = try c.quoted(a, &s);
            try m.notes.append(a, .{ .name = text, .p = try pair(&s, .decimal) });
        } else if (take(&s, "annotations")) {
            const box = try pair(&s, .coordinate);
            if (m.box == null) m.box = box;
        } else if (take(&s, "annotation")) {
            const digits = try before(&s, ',');
            _ = try scalar(digits, .integer);
            const num = std.fmt.parseInt(u32, digits, 10) catch return bad;
            const p = try pair(&s, .coordinate);
            try m.annotations.append(a, .{ .num = num, .p = p, .text = try c.quoted(a, &s) });
        } else if (take(&s, "accelerator") or take(&s, "deaccelerator")) {
            const id = try name(a, &s);
            try m.forces[@intFromBool(line[0] == 'd')].append(a, .{ .name = id, .p = try pair(&s, .decimal) });
        } else try m.edges.append(a, try edge(a, &s));
        if (s.len != 0 and !std.mem.startsWith(u8, s, "%%")) return bad;
    }
    if (pending != null) return bad;
    for (components.items) |n| try m.add(a, n);
    // A repeated pipeline replaces its membership but keeps previously created nodes.
    var pipeline_ids: std.StringHashMapUnmanaged(usize) = .empty;
    var expanded: usize = 0;
    for (m.pipelines.items) |p| {
        const idx = m.ids.get(p.parent) orelse return bad;
        const y = m.nodes.items[idx].p.y;
        m.nodes.items[idx].parent = true;
        for (p.children.items) |*child| {
            expanded += p.parent.len + child.name.len;
            if (expanded > 1024 * 1024) return bad;
            child.id = try std.fmt.allocPrint(a, "{s}_{s}", .{ p.parent, child.name });
            child.p.y = y;
            try m.add(a, child.*);
        }
        const entry = try pipeline_ids.getOrPut(a, p.parent);
        if (!entry.found_existing) entry.value_ptr.* = pipeline_ids.count() - 1;
        m.pipelines.items[entry.value_ptr.*] = p;
    }
    m.pipelines.items.len = pipeline_ids.count();
    for (m.nodes.items, 0..) |*n, i| {
        if (!m.labels.contains(n.name)) try m.labels.put(a, n.name, i);
        n.label = try Label.init(a, n.name, 13, 4000, @intFromBool(n.anchor));
        n.p = plot.project(n.p);
        n.original_y = n.p.y;
    }
    if (m.stages.items.len == 0) for ([_]S{ "Genesis", "Custom Built", "Product", "Commodity" }) |stage| try m.stages.append(a, .{ .name = stage });
    return m;
}

fn dimension(v: f64) f64 {
    return std.math.clamp(v, 200, 10000) - 96;
}
const heading = " font-weight=\"var(--_hw)\"";
const axis = " class=\"pele-wardley-axis-label\" font-size=\"13\"" ++ heading;
const caption = " class=\"pele-label\" font-size=\"13\"";
const Plot = struct {
    a: A,
    o: *W,
    w: f64,
    h: f64,
    left: f64 = -26,
    top: f64 = 0,
    right: f64 = 0,
    bottom: f64 = 0,
    legend: f64 = 0,
    radius: bool = false,

    fn project(b: Plot, p: Point) Point {
        return .{ .x = p.x * b.w, .y = b.h - p.y * b.h };
    }

    fn grow(b: *Plot, l: f64, t: f64, r: f64, d: f64) void {
        b.left = @min(b.left, l);
        b.top = @min(b.top, t);
        b.right = @max(b.right, r);
        b.bottom = @max(b.bottom, d);
    }

    fn center(b: *Plot, l: Label, x: f64, y: f64, attrs: S) !void {
        b.grow(x - l.w / 2, y - l.h / 2, x + l.w / 2, y + l.h / 2);
        try l.draw(b.o, x, y, attrs);
    }

    fn start(b: *Plot, l: Label, x: f64, y: f64, attrs: S) !void {
        b.grow(x, y - l.size, x + l.w, y - l.size + l.h + 4);
        if (l.lines.len == 0) return;
        try b.o.print("<text{s} xml:space=\"preserve\">", .{attrs});
        var baseline = y;
        for (l.lines) |line| {
            if (line.len != 0) {
                try coords(b.o, "<tspan x=\"#\" y=\"#\">", .{ x, baseline });
                try esc(b.o, line);
                try b.o.writeAll("</tspan>");
            }
            baseline += l.h / c.f(l.lines.len);
        }
        try b.o.writeAll("</text>");
    }

    fn frame(b: *Plot, stages: []const Stage, grid: bool) !void {
        const o = b.o;
        try o.writeAll("<g class=\"pele-wardley-frame\" fill=\"none\">");
        var custom = true;
        for (stages) |stage| {
            if (stage.end == null) custom = false;
        }
        var prev: f64 = 0;
        var bottom = b.h;
        const ends = try b.a.alloc(f64, stages.len);
        for (stages, 0..) |stage, i| {
            ends[i] = if (custom) @min(1, stage.end.?) else c.f(i + 1) / c.f(stages.len);
            if (i > 0) try coords(o, "<path class=\"pele-wardley-stage\" d=\"M#,0V#\" stroke=\"var(--_b)\" stroke-dasharray=\"4 4\"/>", .{ ends[i - 1] * b.w, b.h });
        }
        if (grid) for (1..4) |i| {
            try coords(o, "<path class=\"pele-wardley-grid\" d=\"M#,0V#M0,#H#\" stroke=\"var(--_b)\" stroke-dasharray=\"2 6\"/>", .{ b.w * c.f(i) / 4, b.h, b.h * c.f(i) / 4, b.w });
        };
        try coords(o, "<path class=\"pele-wardley-axis\" d=\"M0,0V#H#\" stroke=\"var(--_l)\"/></g>", .{ b.h, b.w });
        for (stages, ends) |stage, end| {
            const l = try Label.init(b.a, stage.name, 13, @max(48, @abs(end - prev) * b.w - 12), 0);
            try b.center(l, (prev + end) / 2 * b.w, b.h + 8 + l.h / 2, " class=\"pele-wardley-stage-label\" font-size=\"13\" fill=\"var(--_m)\"");
            bottom = @max(bottom, b.h + 8 + l.h);
            prev = end;
        }
        try b.center(try Label.init(b.a, "Evolution", 13, 4000, 0), b.w / 2, bottom + 16, axis);
        try coords(o, "<text" ++ axis ++ " transform=\"rotate(-90 -16 #)\" x=\"-16\" y=\"#\" text-anchor=\"middle\">Visibility</text>", .{ b.h / 2, b.h / 2 + 4.55 });
        b.legend = bottom + 36;
    }

    fn group(b: Plot, kind: S, id: S) !void {
        try b.o.print("<g class=\"{s}\" data-id=\"", .{kind});
        try esc(b.o, id);
        try b.o.writeAll("\">");
    }

    fn pipelines(b: *Plot, m: *Map) !void {
        for (m.pipelines.items) |p| {
            var left = b.w;
            var right: f64 = 0;
            const parent = m.resolve(p.parent).?;
            const y = parent.p.y;
            for (p.children.items) |child| {
                const x = m.resolve(child.id).?.p.x;
                left = @min(x, left);
                right = @max(x, right);
            }
            parent.p = .{ .x = (left + right) / 2, .y = y - 12 - 10.0 / 6.0 };
            b.grow(left - 15, y - 12, right + 15, y + 12);
            b.radius = true;
            try b.group("pele-wardley-pipeline", p.parent);
            try coords(b.o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"24\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ left - 15, y - 12, right - left + 30 });
            if (p.children.items.len > 1) try coords(b.o, "<path d=\"M#,#H#\" stroke=\"var(--_l)\" stroke-dasharray=\"4 4\"/>", .{ left, y, right });
            try b.o.writeAll("</g>");
        }
    }

    fn links(b: *Plot, m: *Map) !void {
        const o = b.o;
        var opened = false;
        var bytes: usize = 0;
        outer: for (m.edges.items) |e| {
            const f = m.resolve(e.from) orelse continue;
            const t = m.resolve(e.to) orelse continue;
            if (t.parent and f.child) for (m.pipelines.items) |p| {
                if (eq(p.parent, t.id)) for (p.children.items) |child| {
                    if (eq(child.id, f.id)) continue :outer;
                };
            };
            const dx = t.p.x - f.p.x;
            const dy = t.p.y - f.p.y;
            const d = std.math.hypot(dx, dy);
            if (d < 0.01) continue;
            const x = dx / d;
            const y = dy / d;
            const r1 = f.reach(x, y);
            const r2 = t.reach(x, y);
            if (r1 + r2 >= d) continue;
            bytes += f.id.len + t.id.len;
            if (bytes > 1024 * 1024) return bad;
            f.occupy(x, y);
            t.occupy(-x, -y);
            if (!opened) try o.writeAll("<g class=\"pele-edges\" fill=\"none\">");
            opened = true;
            try o.writeAll(if (e.dashed) "<g class=\"pele-edge pele-wardley-dashed\" data-id=\"" else "<g class=\"pele-edge\" data-id=\"");
            try esc(o, f.id);
            try o.writeByte('-');
            try esc(o, t.id);
            const forward = e.flow == .forward or e.flow == .both;
            const back = e.flow == .backward or e.flow == .both;
            const x1 = f.p.x + x * r1;
            const y1 = f.p.y + y * r1;
            const x2 = t.p.x - x * r2;
            const y2 = t.p.y - y * r2;
            const a1: f64 = if (back) 7 else 0;
            const a2: f64 = if (forward) 7 else 0;
            try coords(o, "\"><path d=\"M#,#L#,#\" stroke=\"var(--_l)\"", .{ x1 + x * a1, y1 + y * a1, x2 - x * a2, y2 - y * a2 });
            if (e.dashed) try o.writeAll(" stroke-dasharray=\"6 6\"");
            try o.writeAll("/>");
            if (forward) try Label.marker(o, x2, y2, x, y);
            if (back) try Label.marker(o, x1, y1, -x, -y);
            if (e.label.len > 0) {
                const l = try Label.init(b.a, e.label, 12, 200, 0);
                const away = (5 + @abs(y) * l.w / 2 + @abs(x) * l.h / 2) * @as(f64, if (x >= 0) 1 else -1);
                try b.center(l, (f.p.x + t.p.x) / 2 + y * away, (f.p.y + t.p.y) / 2 - x * away, " class=\"pele-edge-label\" font-size=\"12\" fill=\"var(--_m)\"");
            }
            try o.writeAll("</g>");
        }
        if (opened) try o.writeAll("</g>");
    }

    fn trends(b: *Plot, m: *Map) !void {
        var opened = false;
        for (m.trends.items) |trend| {
            const n = m.nodes.items[m.ids.get(trend.id) orelse continue];
            if (!opened) try b.o.writeAll("<g class=\"pele-wardley-trends\" fill=\"none\">");
            opened = true;
            try b.group("pele-wardley-trend", n.id);
            const tx = trend.x * b.w;
            const ty = n.original_y;
            const dx = tx - n.p.x;
            const dy = ty - n.p.y;
            const d = std.math.hypot(dx, dy);
            if (d > 0) {
                const x = dx / d;
                const y = dy / d;
                const r = n.reach(x, y);
                if (d > r + 10) {
                    const ex = tx - x * 8;
                    const ey = ty - y * 8;
                    const bx = ex - x * 8;
                    const by = ey - y * 8;
                    try coords(b.o, "<path d=\"M#,#L#,#\" stroke=\"var(--_c)\" stroke-dasharray=\"4 4\"/>", .{ n.p.x + x * r, n.p.y + y * r, ex - x * 7, ey - y * 7 });
                    try coords(b.o, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_c)\" stroke=\"none\"/>", .{ ex, ey, bx - y * 3.36, by + x * 3.36, bx + y * 3.36, by - x * 3.36 });
                }
            }
            b.grow(tx - 6, ty - 6, tx + 6, ty + 6);
            try coords(b.o, "<circle cx=\"#\" cy=\"#\" r=\"6\" fill=\"var(--_bg)\" stroke=\"var(--_c)\"/></g>", .{ tx, ty });
        }
        if (opened) try b.o.writeAll("</g>");
    }

    fn circle(b: Plot, x: f64, y: f64, r: f64) !void {
        try coords(b.o, "<circle cx=\"#\" cy=\"#\" r=\"#\" fill=\"var(--_bg)\" stroke=\"var(--_l)\"/>", .{ x, y, r });
    }

    fn node(b: *Plot, n: Node) !void {
        const o = b.o;
        const x = n.p.x;
        const y = n.p.y;
        try b.group(if (n.anchor) "pele-node pele-wardley-anchor" else if (n.parent) "pele-node pele-wardley-pipeline-parent" else if (n.child) "pele-node pele-wardley-pipeline-component" else "pele-node pele-wardley-component", n.id);
        if (n.strategy) |st| {
            const fill: S = switch (st) {
                .build => "s",
                .buy => "a",
                .outsource => "m",
                .market => "bg",
            };
            try o.print("<circle class=\"pele-wardley-{s}\"", .{@tagName(st)});
            try coords(o, " cx=\"#\" cy=\"#\"", .{ x, y });
            try o.print(" r=\"12\" fill=\"var(--_{s})\" stroke=\"var(--_l)\"/>", .{fill});
        }
        if (n.strategy == .market) {
            const dx = 7.2 * @cos(std.math.pi / 6.0);
            const by = y + 3.6;
            try coords(o, "<path d=\"M#,#L#,#H#Z\" fill=\"none\" stroke=\"var(--_l)\"/>", .{ x, y - 7.2, x - dx, by, x + dx });
            try b.circle(x, y - 7.2, 4.2);
            try b.circle(x - dx, by, 4.2);
            try b.circle(x + dx, by, 4.2);
        } else if (n.parent) try coords(o, "<rect x=\"#\" y=\"#\" width=\"10\" height=\"10\" fill=\"var(--_bg)\" stroke=\"var(--_l)\"/>", .{ x - 5, y - 5 }) else if (!n.anchor) try b.circle(x, y, 6);
        const lift: f64 = if (n.strategy != null) 18 else 8;
        if (n.inertia) try coords(o, "<rect class=\"pele-wardley-inertia\" x=\"#\" y=\"#\" width=\"4\" height=\"12\" fill=\"var(--_l)\"/>", .{ x + lift + @as(f64, if (n.parent) 7 else 8), y - 6 });
        if (n.anchor) try b.center(n.label, x, y - 3, caption ++ heading) else if (n.offset) |off| try b.start(n.label, x + off.x, y + off.y, caption) else if (n.child) try b.center(n.label, x, y + 16 + n.label.h / 2, caption) else {
            const corner: u8 = if (n.busy & 1 == 0) 1 else if (n.busy & 2 == 0) 2 else if (n.busy & 4 == 0) 4 else if (n.busy & 8 == 0) 8 else 1;
            try b.start(n.label, if (corner <= 2) x + lift else x - lift - n.label.w, if (corner == 1 or corner == 4) y - lift else y + lift + 9.75, caption);
        }
        b.grow(x - 12, y - 12, x + 32, y + 12);
        try o.writeAll("</g>");
    }

    fn annotations(b: *Plot, m: *Map) !void {
        var w: f64 = 0;
        var h: f64 = 0;
        for (m.annotations.items) |*ann| {
            const id = try std.fmt.allocPrint(b.a, "{d}", .{ann.num});
            const l = try Label.init(b.a, id, 11, 4000, 1);
            const p = b.project(ann.p);
            const r = @max(10, l.w / 2 + 4);
            b.grow(p.x - r, p.y - r, p.x + r, p.y + r);
            try b.group("pele-wardley-annotation", id);
            try b.circle(p.x, p.y, r);
            try l.draw(b.o, p.x, p.y, " font-size=\"11\"" ++ heading);
            try b.o.writeAll("</g>");
            if (ann.text.len != 0) {
                ann.row = try Label.init(b.a, try std.fmt.allocPrint(b.a, "{s}. {s}", .{ id, ann.text }), 13, 320, 0);
                w = @max(w, ann.row.w);
                h += ann.row.h;
            }
        }
        if (h == 0) return;
        w += 20;
        h += 14;
        b.radius = true;
        std.mem.sort(Annotation, m.annotations.items, {}, Annotation.less);
        var pos = Point{ .x = 0, .y = b.legend };
        if (m.box) |box| {
            pos = b.project(box);
            pos.x = @min(pos.x, @max(0, b.w - w));
            pos.y = @min(pos.y, @max(0, b.h - h));
        }
        b.grow(pos.x, pos.y, pos.x + w, pos.y + h);
        try coords(b.o, "<g class=\"pele-wardley-annotations\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_bg)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ pos.x, pos.y, w, h });
        var y = pos.y + 7;
        for (m.annotations.items) |ann| {
            const l = ann.row;
            if (l.lines.len == 0) continue;
            try b.start(l, pos.x + 10, y + l.h / c.f(l.lines.len) / 2 + 4.55, " font-size=\"13\"");
            y += l.h;
        }
        try b.o.writeAll("</g>");
    }

    fn force(b: *Plot, item: Item, forward: bool) !void {
        const p = b.project(item.p);
        const x = p.x;
        const y = p.y;
        const tip = if (forward) x + 60 else x;
        const tail = if (forward) x else x + 60;
        const neck = if (forward) x + 40 else x + 20;
        b.grow(x, y - 23, x + 60, y + 23);
        try b.group(if (forward) "pele-wardley-accelerator" else "pele-wardley-deaccelerator", item.name);
        try coords(b.o, "<path d=\"M#,#H#V#L#,#L#,#V#H#Z\" fill=\"var(--_s)\" stroke=\"var(--_l)\"/>", .{ tail, y - 15, neck, y - 23, tip, y, neck, y + 23, y + 15, tail });
        try b.center(try Label.init(b.a, item.name, 12, 160, 1), x + 30, y + 35, " font-size=\"12\"" ++ heading);
        try b.o.writeAll("</g>");
    }
};
pub fn render(temp: A, source: S, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(temp, source, "wardley-beta");
    var body = W.Allocating.init(temp);
    var b = Plot{ .a = temp, .o = &body.writer, .w = dimension(in.num("width", 900, 1, 1e6)), .h = dimension(in.num("height", 600, 1, 1e6)) };
    var m = try parse(temp, &in, &b);
    b.right = b.w;
    b.bottom = b.h;
    try b.frame(m.stages.items, eq(in.option("showGrid", "false"), "true"));
    try b.pipelines(&m);
    try b.links(&m);
    try b.trends(&m);
    for (m.nodes.items) |n| try b.node(n);
    try b.annotations(&m);
    for (m.notes.items) |note| {
        const p = b.project(note.p);
        try b.start(try Label.init(temp, note.name, 13, @min(360, b.w * 0.6), 1), p.x, p.y, " class=\"pele-wardley-note\" font-size=\"13\"" ++ heading);
    }
    for (m.forces, 0..) |items, i| {
        for (items.items) |item| try b.force(item, i == 0);
    }
    const title = try Label.init(temp, in.title, 16, 4000, 1);
    const th = if (title.h > 0) title.h + 12 else 0;
    const left = @min(b.left, b.w / 2 - title.w / 2);
    const right = @max(b.right, b.w / 2 + title.w / 2);
    const width = @ceil(right - left + 16);
    const height = @ceil(b.bottom - b.top + th + 16);
    var buf: [1500]u8 = undefined;
    var head = W.fixed(&buf);
    try svg.begin(&head, "wardley", width, height, .{ .heading = true, .title = th > 0, .radius = b.radius });
    const root = head.buffered();
    try out.writeAll(root[0 .. root.len - 1]);
    if (in.acc.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
    if (in.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
    try out.writeByte('>');
    if (in.acc.len > 0) {
        try out.writeAll("<title id=\"pele-title\">");
        try esc(out, in.acc);
        try out.writeAll("</title>");
    }
    if (in.desc.len > 0) {
        try out.writeAll("<desc id=\"pele-desc\">");
        try esc(out, in.desc);
        try out.writeAll("</desc>");
    }
    try title.draw(out, 8 - left + b.w / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    try coords(out, "<g transform=\"translate(#,#)\">", .{ 8 - left, 8 + th - b.top });
    try out.writeAll(body.written());
    try out.writeAll("</g></svg>");
    return .{ .type = "wardley", .mermaidType = "wardley", .width = width, .height = height };
}

test "wardley projects percentages and escapes labels, IDs and accessibility text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    const meta = try render(a,
        \\---
        \\config:
        \\  wardley-beta:
        \\    showGrid: true
        \\---
        \\wardley-beta
        \\accDescr {
        \\  Inputs & outputs
        \\  by visibility
        \\}
        \\component "A & B" [75.0, 0.5] label [-12, 6]
        \\note "a < b" [0.2, 0.3]
    , &out.writer);
    try std.testing.expectEqualStrings("wardley", meta.mermaidType);
    try std.testing.expectEqual(@as(f64, 846), meta.width);
    try std.testing.expectEqual(@as(f64, 574), meta.height);
    const text = out.written();
    try std.testing.expectEqual(3, std.mem.count(u8, text, "pele-wardley-grid"));
    try std.testing.expect(std.mem.find(u8, text, "Inputs &amp; outputs\nby visibility</desc>") != null);
    try std.testing.expect(std.mem.find(u8, text, "data-id=\"A &amp; B\"><circle cx=\"402\" cy=\"126\"") != null);
    try std.testing.expect(std.mem.find(u8, text, "<tspan x=\"390\" y=\"132\">A &amp; B</tspan>") != null);
    try std.testing.expect(std.mem.find(u8, text, "a &lt; b") != null);
}

test "wardley resolves forward links, clips both arrows and preserves pipeline visibility" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    _ = try render(a,
        \\wardley-beta
        \\C +<> A
        \\C -> P
        \\pipeline P {
        \\  component C [0.25]
        \\  component D [0.75]
        \\}
        \\component A [0.5,0.1]
        \\component P [0.5,0.8]
        \\evolve P 0.9
    , &out.writer);
    const text = out.written();
    try std.testing.expect(std.mem.find(u8, text, "data-id=\"P_C-A\"><path d=\"M188,252L93.4,252\"") != null);
    try std.testing.expect(std.mem.find(u8, text, "data-id=\"P_C-P\"") == null);
    try std.testing.expectEqual(3, std.mem.count(u8, text, "pele-marker"));
    try std.testing.expect(std.mem.find(u8, text, "<circle cx=\"723.6\" cy=\"252\"") != null);
}

test "wardley rejects unsupported syntax and excessive expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    for ([_]S{ "component A [0.2,101.0]", "component A [0.5,0.6] (unknown)", "pipeline Missing {\ncomponent A [0.1]\n}", "pipeline A {", "annotation 1,[0,1]", "accDescr { open", "evolution A", "note \"open", "unknown" }) |line| {
        try std.testing.expectError(bad, render(a, try std.fmt.allocPrint(a, "wardley-beta\n{s}", .{line}), &out.writer));
    }
    const parent: [4096]u8 = @splat('A');
    var source = W.Allocating.init(a);
    try source.writer.print("wardley-beta\ncomponent {s} [0.2,0.3]\npipeline {s} {{\n", .{ &parent, &parent });
    for (0..257) |_| try source.writer.writeAll("component C [0.5]\n");
    try source.writer.writeByte('}');
    try std.testing.expectError(bad, render(a, source.written(), &out.writer));
    try std.testing.expectEqual(0, out.written().len);
}
