const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const Label = @import("modeling_label.zig");
const trim = Label.trim;
const f = Label.f;
const Str = []const u8;
const Writer = std.Io.Writer;
const Alloc = std.mem.Allocator;
const fmt = std.fmt.allocPrint;
const eq = std.ascii.eqlIgnoreCase;
const bad = error.UnsupportedSyntax;
const keys = [_]Str{ "ID", "Text", "Risk", "Verification", "Type", "Doc Ref" };
const kinds = [_]Str{ "Requirement", "Functional Requirement", "Performance Requirement", "Interface Requirement", "Physical Requirement", "Design Constraint", "Element" };
const Node = struct {
    id: Str,
    kind: Str,
    element: bool,
    fields: [6]Str = @splat(""),
    classes: std.ArrayList(Str) = .empty,
    css: Css = .{},
    name: Text = .{},
    stereotype: Text = .{},
    values: [6]Text = @splat(.{}),
    labels: [6]Text = @splat(.{}),
    w: f64 = 120,
    h: f64 = 0,
    head: f64 = 0,
    keyWidth: f64 = 0,
};
const Edge = struct {
    src: usize,
    dst: usize,
    id: Str,
    label: Str,
    width: f64,
    contains: bool,
    dummy: usize = 0,
    flipped: bool = false,
    center: Point = .{},
};
const Direction = enum { TB, BT, LR, RL };
const Diagram = struct {
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    dir: Direction = .TB,
    title: Str = "",
    acc: Str = "",
    desc: Str = "",
    fn find(self: Diagram, id: Str) ?usize {
        for (self.nodes.items, 0..) |n, i| if (std.mem.eql(u8, n.id, id)) return i;
        return null;
    }
};
fn unquote(s: Str) !Str {
    if (s.len == 0 or s.len > 8192 or std.mem.find(u8, s, "$$") != null) return bad;
    if (s[0] != '"') return s;
    if (s.len < 2 or s[s.len - 1] != '"') return bad;
    return s[1 .. s.len - 1];
}
fn keyword(s: Str, options: []const Str) !Str {
    for (options) |word| if (eq(s, word)) return word;
    return bad;
}
fn split(s: Str, sep: Str) ![2]Str {
    const cut = std.mem.find(u8, s, sep) orelse return bad;
    return .{ trim(s[0..cut]), trim(s[cut + sep.len ..]) };
}
fn token(s: Str) ![2]Str {
    if (s.len == 0) return bad;
    const end = if (s[0] == '"') (std.mem.findScalarPos(u8, s, 1, '"') orelse return bad) + 1 else std.mem.findAny(u8, s, " \t") orelse s.len;
    return .{ s[0..end], trim(s[end..]) };
}
const Css = struct {
    declarations: std.ArrayList(Def) = .empty,
    applied_bytes: usize = 0,
    shape: Str = "",
    line: Str = "",
    text: Str = "",
    ink: Str = "",
    color: bool = false,
    bits: u8 = 0,
    size: ?f64 = null,
    fn apply(self: *Css, a: Alloc, raw: Str) !void {
        self.applied_bytes += raw.len;
        if (self.applied_bytes > 16384) return bad;
        var parts = std.mem.tokenizeScalar(u8, raw, ',');
        while (parts.next()) |part| {
            const k, const v = (try split(trim(part), ":"));
            if (v.len == 0 or v.len > 64) return bad;
            for (v) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "#.-% ", c) == null) return bad;
            const key = try keyword(k, &.{ "fill", "stroke", "stroke-width", "stroke-dasharray", "color", "font-weight", "font-style", "font-size" });
            for (self.declarations.items) |*old| {
                if (!eq(old.name, key)) continue;
                old.style = v;
                break;
            } else try self.declarations.append(a, .{ .name = key, .style = v });
        }
    }
    fn resolve(self: *Css, a: Alloc) !void {
        for (self.declarations.items) |entry| {
            const k = entry.name;
            const v = entry.style;
            const shape = eq(k, "fill") or std.mem.startsWith(u8, k, "stroke");
            const decl = try fmt(a, "{s}:{s};", .{ if (eq(k, "color")) "fill" else k, v });
            const dst = if (shape) &self.shape else &self.text;
            dst.* = try std.mem.concat(a, u8, &.{ dst.*, decl });
            if (std.ascii.startsWithIgnoreCase(k, "stroke")) self.line = try std.mem.concat(a, u8, &.{ self.line, decl });
            if (eq(k, "color")) self.color = true;
            if (eq(k, "fill")) self.ink = try contrastInk(v);
            if (eq(k, "font-weight") and (eq(v, "bold") or eq(v, "bolder") or (std.fmt.parseInt(u16, v, 10) catch 0) >= 600)) self.bits |= 1;
            if (eq(k, "font-style") and eq(v, "italic")) self.bits |= 2;
            if (eq(k, "font-size")) {
                const size = std.fmt.parseInt(u8, if (std.mem.endsWith(u8, v, "px")) v[0 .. v.len - 2] else v, 10) catch return bad;
                if (size == 0) return bad;
                self.size = f(size);
            }
        }
    }
    fn contrastInk(v: Str) !Str {
        var dark = false;
        if (v[0] == '#') {
            if (v.len != 4 and v.len != 7) return bad;
            const step = (v.len - 1) / 3;
            var lum: f64 = 0;
            for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
                const c = f(std.fmt.parseInt(u8, v[1 + i * step ..][0..step], 16) catch return bad) / @as(f64, if (step == 1) 15 else 255);
                lum += weight * if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4);
            }
            const gray = std.math.pow(f64, (31.0 / 255.0 + 0.055) / 1.055, 2.4);
            dark = lum <= @sqrt(1.05 * (gray + 0.05)) - 0.05;
        } else if (eq(v, "transparent") or eq(v, "none")) return "" else {
            for ([_]Str{ "black", "blue", "purple", "navy", "green", "teal", "maroon", "indigo", "brown", "darkgreen", "darkblue", "darkred" }) |name| if (eq(name, v)) {
                dark = true;
                break;
            };
        }
        return if (dark) " fill=\"var(--pele-fg-on-dark,#fff)\"" else " fill=\"var(--pele-fg-on-light,#1f1f1f)\"";
    }
};
const Def = struct { name: Str, style: Str };
fn addClasses(a: Alloc, n: *Node, defs: []const Def, list: Str) !void {
    var names = std.mem.tokenizeScalar(u8, list, ',');
    while (names.next()) |name| {
        if (n.classes.items.len >= 32 or name.len > 128) return bad;
        for (trim(name)) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return bad;
        try n.classes.append(a, trim(name));
        for (defs) |d| if (std.mem.eql(u8, d.name, trim(name))) try n.css.apply(a, d.style);
    }
}
fn parse(a: Alloc, source: Str) !Diagram {
    if (source.len > 256 * 1024) return bad;
    var g: Diagram = .{};
    var defs: std.ArrayList(Def) = .empty;
    var relations: std.ArrayList(Str) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var header = false;
    var front = false;
    var active: ?Node = null;
    var inline_classes: Str = "";
    var reqs: usize = 0;
    var work: usize = 0;
    while (lines.next()) |raw| {
        const line = trim(raw);
        if (line.len == 0 or line[0] == '%' or line[0] == '#') continue;
        if (active == null and std.ascii.startsWithIgnoreCase(line, "accTitle:")) {
            g.acc = trim(line[9..]);
            continue;
        }
        if (active == null and std.ascii.startsWithIgnoreCase(line, "accDescr:")) {
            g.desc = trim(line[9..]);
            continue;
        }
        if (active == null and std.ascii.startsWithIgnoreCase(line, "accDescr") and std.mem.startsWith(u8, trim(line[8..]), "{")) {
            var desc = Writer.Allocating.init(a);
            var part = trim(line[8..])[1..];
            while (true) {
                const end = std.mem.findScalar(u8, part, '}');
                const text = trim(part[0 .. end orelse part.len]);
                if (text.len > 0) {
                    if (desc.written().len > 0) try desc.writer.writeByte('\n');
                    try desc.writer.writeAll(text);
                }
                if (end) |k| {
                    if (trim(part[k + 1 ..]).len > 0) return bad;
                    break;
                }
                part = lines.next() orelse return bad;
            }
            g.desc = desc.written();
            continue;
        }
        if (!header) {
            if (eq(line, "---")) {
                front = !front;
                continue;
            }
            if (front) {
                if (std.mem.startsWith(u8, line, "title:")) g.title = try unquote(trim(line[6..])) else if (!eq(line, "config:") and !eq(line, "theme: default") and !eq(line, "look: classic") and !eq(line, "layout: dagre")) return bad;
                continue;
            }
            if (!eq(line, "requirementDiagram")) return bad;
            header = true;
            continue;
        }
        if (active) |*n| {
            if (eq(line, "}")) {
                const group = if (n.element) g.nodes.items[reqs..] else g.nodes.items[0..reqs];
                for (group) |prior| {
                    if (std.mem.eql(u8, prior.id, n.id)) break;
                } else {
                    if (g.nodes.items.len >= 256) return bad;
                    if (n.element) {
                        try g.nodes.append(a, n.*);
                    } else {
                        try g.nodes.insert(a, reqs, n.*);
                        reqs += 1;
                    }
                }
                if (inline_classes.len > 0) try addClasses(a, &g.nodes.items[g.find(n.id).?], defs.items, inline_classes);
                active = null;
                continue;
            }
            const key, const val = try split(line, ":");
            const names = [_]Str{ "id", "text", "risk", "verifymethod", "type", "docref" };
            for (names, 0..) |name, i| {
                if (!eq(name, key)) continue;
                if ((i >= 4) != n.element) return bad;
                const value = switch (i) {
                    2 => try keyword(val, &.{ "Low", "Medium", "High" }),
                    3 => try keyword(val, &.{ "Analysis", "Demonstration", "Inspection", "Test" }),
                    else => try unquote(val),
                };
                if (n.fields[i].len == 0) n.fields[i] = value;
                break;
            } else return bad;
            continue;
        }
        const command, const arg = (try token(line));
        if (eq(command, "direction")) {
            for ([_]Direction{ .TB, .BT, .LR, .RL }) |dir| if (eq(@tagName(dir), arg)) {
                g.dir = dir;
            };
            if (!eq(@tagName(g.dir), arg)) return bad;
        } else if (eq(command, "style") or eq(command, "class") or eq(command, "classDef")) {
            const ids, const style = (try token(arg));
            if (style.len == 0 or style.len > 1024) return bad;
            var names = std.mem.tokenizeScalar(u8, ids, ',');
            while (names.next()) |name| {
                work += 1;
                if (work > 2048) return bad;
                const id = try unquote(name);
                if (eq(command, "classDef")) {
                    if (defs.items.len >= 128) return bad;
                    try defs.append(a, .{ .name = id, .style = style });
                    for (g.nodes.items) |*n| {
                        var matches = eq(id, "default");
                        for (n.classes.items) |class| if (std.mem.eql(u8, class, id)) {
                            matches = true;
                        };
                        if (matches) try n.css.apply(a, style);
                    }
                } else if (g.find(id)) |i| {
                    if (eq(command, "style")) try g.nodes.items[i].css.apply(a, style) else try addClasses(a, &g.nodes.items[i], defs.items, style);
                } else if (eq(command, "style")) break;
            }
        } else if (std.mem.endsWith(u8, line, "{")) {
            if (arg.len < 2) return bad;
            const types = [_]Str{ "requirement", "functionalRequirement", "performanceRequirement", "interfaceRequirement", "physicalRequirement", "designConstraint", "element" };
            const decl = trim(arg[0 .. arg.len - 1]);
            const sep = std.mem.find(u8, decl, ":::") orelse decl.len;
            inline_classes = if (sep == decl.len) "" else trim(decl[sep + 3 ..]);
            const id = try unquote(trim(decl[0..sep]));
            if (id.len == 0) return bad;
            for (types, 0..) |name, i| {
                if (!eq(command, name)) continue;
                active = .{ .id = id, .kind = kinds[i], .element = i == 6 };
                break;
            } else return bad;
        } else if (std.mem.find(u8, line, ":::") != null) {
            const name, const classes = (try split(line, ":::"));
            if (g.find(try unquote(name))) |i| try addClasses(a, &g.nodes.items[i], defs.items, classes);
        } else {
            if (relations.items.len >= 512) return bad;
            try relations.append(a, line);
        }
    }
    if (active != null or !header) return bad;
    for (relations.items, 0..) |line, i| {
        const start = if (line[0] == '"') (std.mem.findScalarPos(u8, line, 1, '"') orelse return bad) + 1 else 0;
        const sep = std.mem.findAny(u8, line[start..], "<-") orelse return bad;
        const lhs = trim(line[0 .. start + sep]);
        const suffix = line[start + sep ..];
        const reverse = std.mem.startsWith(u8, suffix, "<-");
        if (!reverse and suffix[0] != '-') return bad;
        const rest = trim(suffix[if (reverse) @as(usize, 2) else 1..]);
        const rel, const rhs = (try split(rest, if (reverse) "-" else "->"));
        const kind = try keyword(rel, &.{ "contains", "copies", "derives", "satisfies", "verifies", "refines", "traces" });
        const src = try unquote(if (reverse) rhs else lhs);
        const dst = try unquote(if (reverse) lhs else rhs);
        const label = try fmt(a, "«{s}»", .{kind});
        const from = g.find(src) orelse continue;
        const to = g.find(dst) orelse continue;
        try g.edges.append(a, .{ .src = from, .dst = to, .id = try fmt(a, "{s}-{s}-{d}", .{ src, dst, i }), .label = label, .width = metrics.width(label, 14, 0), .contains = eq(kind, "contains") });
    }
    return g;
}

const Span = struct { text: Str, bits: u8, line: usize };
const Text = struct {
    spans: std.ArrayList(Span) = .empty,
    w: f64 = 0,
    h: f64 = 0,
    size: f64 = 0,
    step: f64 = 0,
    shared: u8 = 3,
    fn init(a: Alloc, s: Str, size: f64, limit: f64, base: u8) !Text {
        const l = try Label.init(a, s, size, limit, 0);
        var t: Text = .{ .size = size, .h = l.h, .step = if (l.lines.len > 0) l.h / f(l.lines.len) else 0 };
        for (l.lines, 0..) |line, j| {
            var w: f64 = 0;
            var start: usize = 0;
            var pos: usize = 0;
            while (pos < line.len) : (pos += 1) {
                const marker = line[pos];
                if (marker != '*' and marker != '_') continue;
                if (marker == '_' and pos > 0 and std.ascii.isAlphanumeric(line[pos - 1])) continue;
                const len: usize = if (pos + 1 < line.len and line[pos + 1] == marker) 2 else 1;
                const end = std.mem.findPos(u8, line, pos + len, line[pos..][0..len]) orelse continue;
                if (end == pos + len or (marker == '_' and end + len < line.len and std.ascii.isAlphanumeric(line[end + len]))) continue;
                w += try t.add(a, line[start..pos], base, j);
                w += try t.add(a, line[pos + len .. end], base | @as(u8, if (len == 2) 1 else 2), j);
                start = end + len;
                pos = start - 1;
            }
            w += try t.add(a, line[start..], base, j);
            t.w = @max(t.w, w);
        }
        return t;
    }
    fn add(t: *Text, a: Alloc, s: Str, bits: u8, line: usize) !f64 {
        if (s.len == 0) return 0;
        try t.spans.append(a, .{ .text = s, .bits = bits, .line = line });
        t.shared &= bits;
        return metrics.width(s, t.size, bits);
    }
    fn needsBold(t: Text) bool {
        for (t.spans.items) |span| if (span.bits & 1 != 0) return true;
        return false;
    }
    fn emphasis(o: *Writer, bits: u8) !void {
        if (bits & 1 != 0) try o.writeAll(" font-weight=\"var(--_w)\"");
        if (bits & 2 != 0) try o.writeAll(" font-style=\"italic\"");
    }
    const Role = enum { stereotype, label, field, value, title };
    fn draw(t: Text, o: *Writer, x: f64, y: f64, role: Role, css: Css) !void {
        if (t.spans.items.len == 0) return;
        const middle = role != .field and role != .value;
        const heading = role == .label or role == .title;
        try o.print("<text class=\"pele-{s}\"", .{@tagName(role)});
        if (middle and role != .title) try svg.coords(o, " font-size=\"#\"", .{t.size});
        if (heading) try o.writeAll(if (role == .title) " font-weight=\"var(--_tw)\"" else " font-weight=\"var(--_hw)\"");
        if (!css.color and css.ink.len > 0) try o.writeAll(css.ink) else if (role == .stereotype or role == .field) try o.writeAll(" fill=\"var(--_m)\"");
        if (css.text.len > 0) try o.print(" style=\"{s}\"", .{css.text});
        try emphasis(o, if (heading) t.shared & 2 else t.shared);
        if (middle and t.spans.items.len == 1 and t.shared == 0 and t.h == t.step) {
            try svg.coords(o, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + t.step / 2 + t.size * 0.35 });
            try svg.escape(o, t.spans.items[0].text);
        } else {
            try o.print(" text-anchor=\"{s}\" xml:space=\"preserve\">", .{if (middle) "middle" else "start"});
            var prev: ?usize = null;
            for (t.spans.items) |span| {
                try o.writeAll("<tspan");
                if (prev != span.line) try svg.coords(o, " x=\"#\" y=\"#\"", .{ x, y + (f(span.line) + 0.5) * t.step + t.size * 0.35 });
                try emphasis(o, span.bits & ~t.shared);
                try o.writeByte('>');
                try svg.escape(o, span.text);
                try o.writeAll("</tspan>");
                prev = span.line;
            }
        }
        try o.writeAll("</text>");
    }
};
fn measure(a: Alloc, n: *Node) !bool {
    try n.css.resolve(a);
    const size = n.css.size orelse 14;
    const base = n.css.bits;
    n.stereotype = try Text.init(a, try fmt(a, "«{s}»", .{n.kind}), size, 4000, base);
    n.name = try Text.init(a, n.id, n.css.size orelse 16, 280, base | 1);
    n.head = 20 + n.stereotype.h + n.name.h;
    n.w = @max(120, @max(n.name.w, n.stereotype.w) + 28);
    var valueWidth: f64 = 0;
    var body: f64 = 0;
    var bold = base & 1 != 0;
    for (n.fields, 0..) |field, i| {
        if (field.len == 0) continue;
        n.labels[i] = try Text.init(a, keys[i], size, 4000, base);
        n.values[i] = try Text.init(a, field, size, 240, base);
        bold = bold or n.values[i].needsBold();
        n.keyWidth = @max(n.keyWidth, n.labels[i].w);
        valueWidth = @max(valueWidth, n.values[i].w);
        body += @max(n.labels[i].h, n.values[i].h) + 2;
    }
    n.w = @max(n.w, n.keyWidth + 12 + valueWidth + 28);
    n.h = n.head + if (body > 0) body + 18 else 0;
    return bold;
}
fn card(o: *Writer, n: *const Node, p: Point) !void {
    try o.writeAll(if (n.element) "<g class=\"pele-node pele-element" else "<g class=\"pele-node pele-requirement");
    for (n.classes.items) |name| {
        try o.writeByte(' ');
        try svg.escape(o, name);
    }
    try o.writeAll("\" data-id=\"");
    try svg.escape(o, n.id);
    const x = -n.w / 2;
    const y = -n.h / 2;
    try svg.coords(o, "\" transform=\"translate(#,#)\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)", .{ p.x, p.y, x, y, n.w, n.h });
    if (n.css.shape.len > 0) try o.print(";{s}", .{n.css.shape});
    try o.writeAll("\"/>");
    try n.stereotype.draw(o, 0, y + 10, .stereotype, n.css);
    try n.name.draw(o, 0, y + 10 + n.stereotype.h, .label, n.css);
    if (n.h > n.head) {
        try svg.coords(o, "<path class=\"pele-divider\" d=\"M#,#H#\" stroke=\"var(--_b)\"", .{ x, y + n.head, -x });
        if (n.css.line.len > 0) try o.print(" style=\"{s}\"", .{n.css.line});
        try svg.coords(o, "/><g class=\"pele-fields\" font-size=\"#\">", .{n.stereotype.size});
        var top = y + n.head + 10;
        for (n.fields, 0..) |field, i| {
            if (field.len == 0) continue;
            try n.labels[i].draw(o, x + 14, top, .field, n.css);
            try n.values[i].draw(o, x + 14 + n.keyWidth + 12, top, .value, n.css);
            top += @max(n.labels[i].h, n.values[i].h) + 2;
        }
        try o.writeAll("</g>");
    }
    try o.writeAll("</g>");
}

const Point = struct { x: f64 = 0, y: f64 = 0 };
const Ids = std.ArrayList(usize);
const Vertex = struct {
    cross: f64 = 0,
    along: f64 = 0,
    rank: usize = 0,
    pos: usize = 0,
    bypass: bool = false,
    conflict_before: bool = false,
    conflict_after: bool = false,
    before: Ids = .empty,
    after: Ids = .empty,
    score: f64 = 0,
    variants: [4]f64 = @splat(0),
    x: f64 = 0,
    y: f64 = 0,
    fn byScore(vs: []Vertex, l: usize, r: usize) bool {
        return vs[l].score < vs[r].score;
    }
    fn byPos(vs: []Vertex, l: usize, r: usize) bool {
        return vs[l].pos < vs[r].pos;
    }
};
const Rank = struct { ids: Ids = .empty, depth: f64 = 0, gap: f64 = 28, top: f64 = 0, bottom: f64 = 0 };
fn orient(id: usize, edges: []Edge, state: []u8) void {
    state[id] = 1;
    for (edges) |*e| {
        if (e.src != id or e.src == e.dst) continue;
        if (state[e.dst] == 1) {
            e.flipped = true;
            std.mem.swap(usize, &e.src, &e.dst);
        } else if (state[e.dst] == 0) orient(e.dst, edges, state);
    }
    state[id] = 2;
}
fn rankNodes(a: Alloc, nodes: []Vertex, edges: []Edge) !void {
    const state = try a.alloc(u8, nodes.len);
    @memset(state, 0);
    for (state, 0..) |s, i| if (s == 0) {
        orient(i, edges, state);
    };
    const pending = try a.alloc(usize, nodes.len);
    @memset(pending, 0);
    for (edges) |e| if (e.src != e.dst) {
        pending[e.dst] += 1;
    };
    var queue: Ids = try .initCapacity(a, nodes.len);
    for (pending, 0..) |p, i| if (p == 0) {
        queue.appendAssumeCapacity(i);
    };
    var i: usize = 0;
    while (i < queue.items.len) : (i += 1) {
        const id = queue.items[i];
        for (edges) |e| {
            if (e.src != id or e.dst == id) continue;
            nodes[e.dst].rank = @max(nodes[e.dst].rank, nodes[id].rank + 2);
            pending[e.dst] -= 1;
            if (pending[e.dst] == 0) queue.appendAssumeCapacity(e.dst);
        }
    }
    if (queue.items.len != nodes.len) return bad;
    for (0..8) |_| {
        var changed = false;
        i = nodes.len;
        while (i > 0) {
            i -= 1;
            const id = queue.items[i];
            var delta: i32 = 0;
            var low: usize = 0;
            var high: usize = nodes.len * 2;
            for (edges) |e| {
                if (e.src == e.dst) continue;
                if (e.src == id) {
                    delta += 1;
                    high = @min(high, nodes[e.dst].rank - 2);
                }
                if (e.dst == id) {
                    delta -= 1;
                    low = @max(low, nodes[e.src].rank + 2);
                }
            }
            const next = if (delta > 0) high else if (delta < 0) low else nodes[id].rank;
            changed = changed or nodes[id].rank != next;
            nodes[id].rank = next;
        }
        if (!changed) break;
    }
}
fn connect(a: Alloc, vs: []Vertex, s: usize, d: usize) !void {
    try vs[s].after.append(a, d);
    try vs[d].before.append(a, s);
}
fn inversions(vs: []Vertex, ranks: []Rank, real: usize, declared: bool) usize {
    var count: usize = 0;
    for (ranks) |r| {
        for (r.ids.items, 0..) |u, i| {
            for (r.ids.items[i + 1 ..]) |v| {
                if (declared) {
                    if (u < real and v < u) count += 1;
                } else {
                    for (vs[u].after.items) |p| for (vs[v].after.items) |q| {
                        if (vs[p].pos > vs[q].pos) count += 1;
                    };
                }
            }
        }
    }
    return count;
}
fn positions(vs: []Vertex, ranks: []Rank, snapshot: []usize, save: bool) void {
    for (vs, 0..) |*v, i| {
        if (save) snapshot[i] = v.pos else {
            v.pos = snapshot[i];
            ranks[v.rank].ids.items[v.pos] = i;
        }
    }
}
fn pairCrossings(vs: []Vertex, left: usize, right: usize) usize {
    var count: usize = 0;
    for (vs[left].before.items) |u| for (vs[right].before.items) |v| {
        if (vs[u].pos > vs[v].pos) count += 1;
    };
    for (vs[left].after.items) |u| for (vs[right].after.items) |v| {
        if (vs[u].pos > vs[v].pos) count += 1;
    };
    return count;
}
fn transpose(vs: []Vertex, ranks: []Rank) void {
    for (0..8) |_| {
        var improved = false;
        for (ranks) |rank| {
            const ids = rank.ids.items;
            if (ids.len < 2) continue;
            for (1..ids.len) |i| {
                const left = ids[i - 1];
                const right = ids[i];
                if (pairCrossings(vs, right, left) >= pairCrossings(vs, left, right)) continue;
                std.mem.swap(usize, &ids[i - 1], &ids[i]);
                std.mem.swap(usize, &vs[left].pos, &vs[right].pos);
                improved = true;
            }
        }
        if (!improved) break;
    }
}
fn order(a: Alloc, vs: []Vertex, ranks: []Rank, real: usize) !void {
    const initial = try a.alloc(usize, vs.len);
    const best = try a.alloc(usize, vs.len);
    const moving = try a.alloc(usize, vs.len);
    // Depth-first order keeps subtrees together when no crossings need fixing.
    var stack: Ids = .empty;
    const seen = try a.alloc(bool, vs.len);
    @memset(seen, false);
    var sequence: usize = 0;
    for (ranks) |r| for (r.ids.items) |id| {
        try stack.append(a, id);
        while (stack.pop()) |u| {
            if (seen[u]) continue;
            seen[u] = true;
            vs[u].score = f(sequence);
            sequence += 1;
            const adj = vs[u].after.items;
            for (0..adj.len) |j| try stack.append(a, adj[adj.len - 1 - j]);
        }
    };
    for (ranks) |r| {
        std.mem.sort(usize, r.ids.items, vs, Vertex.byScore);
        for (r.ids.items, 0..) |id, i| vs[id].pos = i;
    }
    positions(vs, ranks, initial, true);
    positions(vs, ranks, best, true);
    const declared = inversions(vs, ranks, real, false);
    const small = vs.len <= 600;
    var crossings = declared;
    var disorder: usize = 0;
    const candidate = try a.alloc(usize, vs.len);
    if (declared != 0) for (0..@as(usize, if (small) 2 else 1)) |attempt| {
        var found = declared;
        @memcpy(candidate, initial);
        positions(vs, ranks, initial, false);
        var stale: usize = 0;
        for (0..24) |pass| {
            if (stale >= 4) break;
            const down = (pass + attempt) % 2 == 0;
            for (0..ranks.len) |i| {
                const ids = ranks[if (down) i else ranks.len - 1 - i].ids.items;
                var len: usize = 0;
                for (ids) |id| {
                    const v = &vs[id];
                    const adj = if (down) v.before.items else v.after.items;
                    v.score = -1;
                    if (adj.len == 0) continue;
                    var sum: f64 = 0;
                    for (adj) |k| sum += f(vs[k].pos);
                    v.score = sum / f(adj.len);
                    moving[len] = id;
                    len += 1;
                }
                if (pass % 4 >= 2) std.mem.reverse(usize, moving[0..len]);
                std.mem.sort(usize, moving[0..len], vs, Vertex.byScore);
                var next: usize = 0;
                for (ids, 0..) |*id, j| {
                    if (vs[id.*].score < 0) continue;
                    id.* = moving[next];
                    next += 1;
                    vs[id.*].pos = j;
                }
            }
            const c = inversions(vs, ranks, real, false);
            stale += 1;
            if (c < found) {
                positions(vs, ranks, candidate, true);
                found = c;
                stale = 1;
                if (c == 0) break;
            }
        }
        positions(vs, ranks, candidate, false);
        if (small and found > 0) {
            transpose(vs, ranks);
            const c = inversions(vs, ranks, real, false);
            if (c < found) {
                found = c;
                positions(vs, ranks, candidate, true);
            }
        }
        const d = if (small) inversions(vs, ranks, real, true) else 0;
        if (attempt == 0 or found < crossings or (found == crossings and d < disorder)) {
            @memcpy(best, candidate);
            crossings = found;
            disorder = d;
        }
    };
    positions(vs, ranks, best, false);
    if (disorder > 0) {
        for (ranks) |r| {
            std.mem.reverse(usize, r.ids.items);
            for (r.ids.items, 0..) |id, i| vs[id].pos = i;
        }
        if (inversions(vs, ranks, real, true) >= disorder) positions(vs, ranks, best, false);
    }
    for (vs) |v| {
        std.mem.sort(usize, v.before.items, vs, Vertex.byPos);
        std.mem.sort(usize, v.after.items, vs, Vertex.byPos);
    }
}
const Constraint = struct { to: usize, gap: f64 };
const Block = struct { root: usize, pending: usize = 0, out: std.ArrayList(Constraint) = .empty, x: f64 = 0 };
// Balance the four Brandes-Köpf sweeps around the narrowest solution.
fn compact(a: Alloc, vs: []Vertex, ranks: []Rank, real: usize) !f64 {
    // An attachment must not align across a segment of a longer edge.
    for (ranks[1..], 1..) |rank, r| {
        const ids = rank.ids.items;
        var start: usize = 0;
        var lo: usize = 0;
        for (ids, 0..) |id, i| {
            const inner = id >= real and vs[id].before.items[0] >= real;
            if (!inner and i + 1 != ids.len) continue;
            const hi = if (inner) vs[vs[id].before.items[0]].pos else ranks[r - 1].ids.items.len;
            for (ids[start .. i + 1]) |v| for (vs[v].before.items) |u| {
                if (vs[u].pos >= lo and vs[u].pos <= hi) continue;
                if (v < real) vs[u].conflict_after = true else if (u < real) vs[v].conflict_before = true;
            };
            start = i + 1;
            lo = hi;
        }
    }
    const blocks = try a.alloc(Block, vs.len);
    var queue: Ids = try .initCapacity(a, vs.len);
    var mins: [4]f64 = @splat(std.math.inf(f64));
    var maxs: [4]f64 = @splat(-std.math.inf(f64));
    var best: usize = 0;
    for (0..4) |k| {
        const down = k < 2;
        const right = k % 2 == 1;
        for (blocks, 0..) |*b, i| b.* = .{ .root = i };
        for (0..ranks.len) |step| {
            const ids = ranks[if (down) step else ranks.len - 1 - step].ids.items;
            var prev: ?usize = null;
            for (0..ids.len) |j| {
                const id = ids[if (right) ids.len - 1 - j else j];
                const adj = if (down) vs[id].before.items else vs[id].after.items;
                if (adj.len == 0) continue;
                for (0..2) |pass| {
                    const other = adj[if ((pass == 0) != right) (adj.len - 1) / 2 else adj.len / 2];
                    const upper = if (down) other else id;
                    const lower = if (down) id else other;
                    if (vs[upper].conflict_after or vs[lower].conflict_before) continue;
                    const pos = if (right) vs.len - vs[other].pos else vs[other].pos;
                    if (prev != null and pos <= prev.?) continue;
                    blocks[id].root = blocks[other].root;
                    prev = pos;
                    break;
                }
            }
        }
        for (ranks) |r| {
            const ids = r.ids.items;
            if (ids.len < 2) continue;
            for (1..ids.len) |j| {
                const u = ids[if (right) j else j - 1];
                const v = ids[if (right) j - 1 else j];
                const gap = vs[u].cross / 2 + @as(f64, if (u < real) 20 else 8) + (vs[v].cross / 2 + @as(f64, if (v < real) 20 else 8));
                const dst = blocks[v].root;
                try blocks[blocks[u].root].out.append(a, .{ .to = dst, .gap = gap });
                blocks[dst].pending += 1;
            }
        }
        queue.clearRetainingCapacity();
        var roots: usize = 0;
        for (blocks, 0..) |b, i| if (b.root == i) {
            roots += 1;
            if (b.pending == 0) queue.appendAssumeCapacity(i);
        };
        var q: usize = 0;
        while (q < queue.items.len) : (q += 1) {
            const b = blocks[queue.items[q]];
            for (b.out.items) |c| {
                const dst = &blocks[c.to];
                dst.x = @max(dst.x, b.x + c.gap);
                dst.pending -= 1;
                if (dst.pending == 0) queue.appendAssumeCapacity(c.to);
            }
        }
        if (q != roots) return bad;
        while (q > 0) {
            q -= 1;
            const b = &blocks[queue.items[q]];
            var min = std.math.inf(f64);
            for (b.out.items) |c| min = @min(min, blocks[c.to].x - c.gap);
            if (b.out.items.len > 0) b.x = @max(b.x, min);
        }
        for (vs, blocks) |*v, b| {
            const x = blocks[b.root].x * @as(f64, if (right) -1 else 1);
            v.variants[k] = x;
            mins[k] = @min(mins[k], x - v.cross / 2);
            maxs[k] = @max(maxs[k], x + v.cross / 2);
        }
        if (maxs[k] - mins[k] < maxs[best] - mins[best]) best = k;
    }
    var lo = std.math.inf(f64);
    var hi = -lo;
    for (vs) |*v| {
        for (&v.variants, 0..) |*x, k| x.* += if (k % 2 == 0) mins[best] - mins[k] else maxs[best] - maxs[k];
        std.mem.sort(f64, &v.variants, {}, std.sort.asc(f64));
        v.x = (v.variants[1] + v.variants[2]) / 2;
        lo = @min(lo, v.x - v.cross / 2);
        hi = @max(hi, v.x + v.cross / 2);
    }
    for (vs) |*v| v.x -= lo;
    return hi - lo;
}

const Layout = struct {
    vs: []Vertex,
    ranks: []Rank,
    side: bool,
    reverse: bool,
    cross: f64 = 0,
    length: f64 = 0,
    ox: f64 = 8,
    oy: f64 = 8,
    fn project(l: Layout, x: f64, y: f64) Point {
        const along = if (l.reverse) l.length - y else y;
        return if (l.side) .{ .x = l.ox + along, .y = l.oy + x } else .{ .x = l.ox + x, .y = l.oy + along };
    }
    fn at(l: Layout, id: usize) Point {
        const v = l.vs[id];
        return l.project(v.x, v.y);
    }
};
fn layout(a: Alloc, g: Diagram) !Layout {
    const side = g.dir == .LR or g.dir == .RL;
    const count = g.nodes.items.len;
    const nodes = try a.alloc(Vertex, count);
    for (nodes, g.nodes.items) |*v, n| v.* = .{ .cross = if (side) n.h else n.w, .along = if (side) n.w else n.h };
    try rankNodes(a, nodes, g.edges.items);
    var total = count;
    var last: usize = 0;
    for (nodes) |v| last = @max(last, v.rank);
    for (g.edges.items) |e| {
        if (e.src == e.dst) nodes[e.src].cross += 2 * @as(f64, if (side) 55 else 38 + e.width) else total += nodes[e.dst].rank - nodes[e.src].rank - 1;
    }
    if (total > 4096) return bad;
    const vs = try a.alloc(Vertex, total);
    @memcpy(vs[0..count], nodes);
    const ranks = try a.alloc(Rank, last + 1);
    @memset(ranks, .{});
    var l: Layout = .{ .vs = vs, .ranks = ranks, .side = side, .reverse = g.dir == .RL or g.dir == .BT };
    if (total == 0) return l;
    var next = count;
    for (g.edges.items) |*e| {
        if (e.src == e.dst) continue;
        var prev = e.src;
        const from = vs[e.src].rank;
        const to = vs[e.dst].rank;
        var mid = (from + to) / 2;
        if (to - from >= 4 and mid % 2 == 1) mid = if (e.flipped) mid + 1 else mid - 1;
        for (from + 1..to) |r| {
            vs[next] = .{ .rank = r };
            if (r == mid) {
                e.dummy = next;
                vs[next].cross = if (side) 25 else e.width + 12;
                vs[next].along = if (side) e.width + 12 else 25;
            }
            try connect(a, vs, prev, next);
            prev = next;
            next += 1;
        }
        try connect(a, vs, prev, e.dst);
    }
    for (vs, 0..) |*v, i| {
        const rank = &ranks[v.rank];
        v.pos = rank.ids.items.len;
        try rank.ids.append(a, i);
        rank.depth = @max(rank.depth, v.along);
    }
    try order(a, vs, ranks, count);
    l.cross = try compact(a, vs, ranks, count);
    // Remove a bend when its straight path clears every label on this rank.
    for (vs[count..]) |*d| {
        if (d.along != 0 or d.rank % 2 == 0) continue;
        const from = vs[d.before.items[0]].x;
        const to = vs[d.after.items[0]].x;
        for (ranks[d.rank].ids.items) |other| {
            const label = vs[other];
            if (label.along > 0 and label.x + label.cross / 2 > @min(from, to) - 16 and label.x - label.cross / 2 < @max(from, to) + 16) break;
        } else {
            d.x = from + (to - from) / 2;
            d.bypass = true;
        }
    }
    for (ranks, 0..) |*r, i| {
        r.top = l.length;
        r.bottom = l.length + r.depth;
        for (r.ids.items) |id| {
            const v = &vs[id];
            v.y = (r.top + r.bottom) / 2;
            for (v.after.items) |j| r.gap = @max(r.gap, @min(84, @abs(v.x - vs[j].x) * 0.125));
        }
        l.length += r.depth + if (i < last) r.gap else 0;
    }
    return l;
}
fn spread(v: Vertex, adj: []usize, dummy: usize, span: f64) f64 {
    if (adj.len < 2) return v.x;
    const step = @max(0, @min(28, (span - 28) / f(adj.len - 1)));
    for (adj, 0..) |id, i| if (id == dummy) return v.x + (f(i) - f(adj.len - 1) / 2) * step;
    unreachable;
}
fn lineTo(o: *Writer, p: Point) !void {
    try svg.coords(o, "L#,#", .{ p.x, p.y });
}
fn move(o: *Writer, p: Point) !void {
    try svg.coords(o, "M#,#", .{ p.x, p.y });
}
fn curve(o: *Writer, p: Point, q: Point, end: Point) !void {
    try svg.coords(o, "C#,# #,# #,#", .{ p.x, p.y, q.x, q.y, end.x, end.y });
}
fn offset(p: Point, dx: f64, dy: f64, scale: f64) Point {
    return .{ .x = p.x + dx * scale, .y = p.y + dy * scale };
}
fn drawMarker(o: *Writer, p: Point, dx: f64, dy: f64, contains: bool) !void {
    if (contains) {
        const c = offset(p, dx, dy, -6);
        try svg.coords(o, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"6\"/><path class=\"pele-marker\" d=\"", .{ c.x, c.y });
        try move(o, offset(c, dx, dy, -6));
        try lineTo(o, p);
        try move(o, offset(c, dy, -dx, 6));
        try lineTo(o, offset(c, dy, -dx, -6));
        try o.writeAll("\"/>");
    } else {
        const base = offset(p, dx, dy, -9);
        try o.writeAll("<path class=\"pele-marker\" d=\"");
        try move(o, offset(base, -dy, dx, 4.5));
        try lineTo(o, p);
        try lineTo(o, offset(base, dy, -dx, 4.5));
        try o.writeAll("\" stroke-linejoin=\"round\"/>");
    }
}
fn finish(o: *Writer, contains: bool) !void {
    try o.writeAll(if (contains) "\"/>" else "\" stroke-dasharray=\"5 4\"/>");
}
fn loop(o: *Writer, l: Layout, n: *const Node, e: *Edge, k: f64) !void {
    const c = l.at(e.src);
    const half = (if (l.side) n.w else n.h) / 2;
    const span = @min(half - 4, 12 + k * 6);
    const reach = 26 + k * 8;
    const dx: f64 = if (l.side) 0 else 1;
    const dy = 1 - dx;
    const base = offset(c, dx, dy, (if (l.side) n.h else n.w) / 2);
    const start = offset(base, dy, dx, -span);
    const end = offset(base, dy, dx, span);
    try move(o, offset(start, dx, dy, if (e.contains) 12 else 0));
    try curve(o, offset(start, dx, dy, reach / 0.75), offset(end, dx, dy, reach / 0.75), end);
    try finish(o, e.contains);
    try drawMarker(o, if (e.contains) start else end, -dx, -dy, e.contains);
    e.center = offset(base, dx, dy, reach + 4 + @as(f64, if (l.side) 25 else e.width + 12) / 2);
}
fn route(a: Alloc, o: *Writer, l: Layout, nodes: []const Node, e: *Edge) !void {
    const src = l.vs[e.src];
    const dst = l.vs[e.dst];
    var pts: std.ArrayList(Point) = .empty;
    var id = e.dummy - (l.vs[e.dummy].rank - src.rank - 1);
    const start = spread(src, src.after.items, id, if (l.side) nodes[e.src].h else nodes[e.src].w);
    try pts.append(a, l.project(start, src.y + src.along / 2));
    for (src.rank + 1..dst.rank) |r| {
        const d = l.vs[id];
        id += 1;
        if (d.bypass) continue;
        const half = (l.ranks[r].bottom - l.ranks[r].top) / 2;
        const inset = if (d.along == 0 and r % 2 == 1) half / 2 else 0;
        try pts.append(a, l.project(d.x, l.ranks[r].top + inset));
        if (half > 0) try pts.append(a, l.project(d.x, l.ranks[r].bottom - inset));
    }
    const end = spread(dst, dst.before.items, id - 1, if (l.side) nodes[e.dst].h else nodes[e.dst].w);
    try pts.append(a, l.project(end, dst.y - dst.along / 2));
    if (e.flipped) std.mem.reverse(Point, pts.items);
    const sign: f64 = if (e.flipped != l.reverse) -1 else 1;
    const dx: f64 = if (l.side) sign else 0;
    const dy: f64 = if (l.side) 0 else sign;
    const first = pts.items[0];
    var p = offset(first, dx, dy, if (e.contains) 12 else 0);
    try move(o, p);
    for (pts.items[1..], 1..) |q, i| {
        const across = @abs(if (l.side) q.y - p.y else q.x - p.x);
        if (across < 0.01) {
            if (i + 1 < pts.items.len) {
                const next = pts.items[i + 1];
                if (@abs(if (l.side) next.y - q.y else next.x - q.x) < 0.01) continue;
            }
            try lineTo(o, q);
        } else {
            var run = @abs(if (l.side) q.x - p.x else q.y - p.y);
            if (i == 1 and e.contains) {
                const lead = @min(6, run / 4);
                if (lead >= 1) {
                    p = offset(p, dx, dy, lead);
                    run -= lead;
                    try lineTo(o, p);
                }
            }
            const pull = run * @max(0.25, @min(0.5, 4 * run / across));
            try curve(o, offset(p, dx, dy, pull), offset(q, dx, dy, -pull), q);
        }
        p = q;
    }
    try finish(o, e.contains);
    if (e.contains) try drawMarker(o, first, -dx, -dy, true) else try drawMarker(o, p, dx, dy, false);
    e.center = l.at(e.dummy);
}
fn drawEdges(a: Alloc, o: *Writer, g: Diagram, l: Layout) !void {
    if (g.edges.items.len == 0) return;
    const loops = try a.alloc(usize, g.nodes.items.len);
    @memset(loops, 0);
    try o.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
    for (g.edges.items) |*e| {
        try o.print("<g class=\"pele-edge pele-relationship-{s}\" data-id=\"", .{if (e.contains) "contains" else "arrow"});
        try svg.escape(o, e.id);
        try o.writeAll("\"><path d=\"");
        if (e.src == e.dst) {
            try loop(o, l, &g.nodes.items[e.src], e, f(loops[e.src]));
            loops[e.src] += 1;
        } else try route(a, o, l, g.nodes.items, e);
        try o.writeAll("</g>");
    }
    try o.writeAll("</g><g class=\"pele-edge-labels\" font-size=\"14\" fill=\"var(--_m)\">");
    for (g.edges.items) |e| {
        try o.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try svg.escape(o, e.id);
        const x = e.center.x;
        const y = e.center.y;
        try svg.coords(o, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x - (e.width + 8) / 2, y - 10.5, e.width + 8, x, y + 4.9 });
        try svg.escape(o, e.label);
        try o.writeAll("</text></g>");
    }
    try o.writeAll("</g>");
}
pub fn render(temp: Alloc, source: Str, out: *Writer) !@import("root.zig").Metadata {
    const g = try parse(temp, source);
    var bold = false;
    for (g.nodes.items) |*n| bold = try measure(temp, n) or bold;
    var l = try layout(temp, g);
    const title = try Text.init(temp, g.title, 16, 4000, 1);
    const w = if (l.side) l.length else l.cross;
    const h = if (l.side) l.cross else l.length;
    const inner = @max(w, title.w);
    l.ox += (inner - w) / 2;
    if (title.h > 0) l.oy += title.h + 12;
    const width = @ceil(inner + 16);
    const height = @ceil(h + l.oy + 8);
    var buf: [1200]u8 = undefined;
    var head = Writer.fixed(&buf);
    try svg.begin(&head, "requirement", width, height, .{ .radius = g.nodes.items.len > 0, .heading = g.nodes.items.len > 0, .bold = bold, .title = title.h > 0 });
    const root = head.buffered();
    try out.writeAll(root[0 .. root.len - 1]);
    if (g.acc.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
    if (g.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
    try out.writeByte('>');
    if (g.acc.len > 0) {
        try out.writeAll("<title id=\"pele-title\">");
        try svg.escape(out, g.acc);
        try out.writeAll("</title>");
    }
    if (g.desc.len > 0) {
        try out.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(out, g.desc);
        try out.writeAll("</desc>");
    }
    try title.draw(out, width / 2, 8, .title, .{});
    try drawEdges(temp, out, g, l);
    try out.writeAll("<g class=\"pele-nodes\">");
    for (g.nodes.items, 0..) |*n, i| try card(out, n, l.at(i));
    try out.writeAll("</g></svg>");
    return .{ .type = "requirement", .mermaidType = "requirement", .width = width, .height = height };
}

test "forward containment, escaped labels and first repeated field wins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(),
        \\requirementDiagram
        \\accTitle: Access & safety
        \\"service-a" - contains -> check
        \\requirement check {
        \\id: P1
        \\text: "A < B & **safe**"
        \\risk: low
        \\risk: high
        \\}
        \\element "service-a" {
        \\type: suite
        \\}
    , &out);
    try std.testing.expectEqualStrings("requirement", meta.mermaidType);
    try std.testing.expectEqual(164, meta.width);
    try std.testing.expectEqual(355, meta.height);
    for ([_]Str{
        "<title id=\"pele-title\">Access &amp; safety</title>",
        "data-id=\"service-a-check-0\"><path d=\"M81.5,126L81.5,195\"/>",
        "A &lt; B &amp; </tspan><tspan font-weight=\"var(--_w)\">safe</tspan>",
        ">Low</tspan>",
    }) |expected| try std.testing.expect(std.mem.find(u8, out.buffered(), expected) != null);
}

test "right-to-left reverse arrow, self-loop and class definition" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    _ = try render(arena.allocator(),
        \\requirementDiagram
        \\direction RL
        \\functionalRequirement spec:::primary {
        \\verifymethod: inspection
        \\}
        \\element executor {
        \\}
        \\spec <- satisfies - executor
        \\spec - traces -> spec
        \\classDef primary fill:#000,stroke:#eee
    , &out);
    for ([_]Str{
        "executor-spec-0",             "spec-spec-1",
        "«Functional Requirement»",
        "var(--pele-fg-on-dark,#fff)", "pele-requirement primary",
        "Inspection",
    }) |expected| try std.testing.expect(std.mem.find(u8, out.buffered(), expected) != null);
}

test "reject malformed blocks, unknown relationships and unbounded graph expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [512]u8 = undefined;
    var out = Writer.fixed(&buf);
    var large = Writer.Allocating.init(arena.allocator());
    for (0..513) |_| try large.writer.writeAll("x - traces -> x\n");
    for ([_]Str{
        "requirement a {\ntext: unfinished",
        "element a {\nrisk: high\n}",
        "requirement a {\nrisk: arbitrary\n}",
        "a - unknown -> b",
        "direction invalid",
        "element x {\n}\nstyle x fill:url(bad)",
        large.written(),
    }) |body| {
        const source = try fmt(arena.allocator(), "requirementDiagram\n{s}", .{body});
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &out));
        try std.testing.expectEqual(0, out.buffered().len);
    }
}

test "long edges keep room for neighboring labels and containment markers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var result = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\requirementDiagram
        \\direction LR
        \\requirement root {
        \\text: word word word word word word
        \\}
        \\requirement branch {
        \\text: word word word word word
        \\}
        \\requirement mid {
        \\text: word word word
        \\}
        \\requirement join {
        \\text: word word word word word
        \\}
        \\requirement leaf {
        \\text: word word word word
        \\}
        \\requirement end {
        \\text: word word word
        \\}
        \\root - contains -> branch
        \\branch - verifies -> mid
        \\root - verifies -> join
        \\mid - contains -> leaf
        \\join - contains -> end
        \\leaf - traces -> join
        \\branch - traces -> end
    , &result.writer);
    try std.testing.expectEqual(1947, meta.width);
    try std.testing.expectEqual(230, meta.height);
    try std.testing.expect(std.mem.find(u8, result.written(), "M276.72,162.25C344.91,162.25 344.91,209.25 413.09,209.25L1356.59,209.25") != null);
}
