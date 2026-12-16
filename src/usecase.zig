const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Label = @import("modeling_label.zig");
const trim = Label.trim;
const f = Label.f;
const Str = []const u8;
const A = std.mem.Allocator;
const Writer = std.Io.Writer;
const fmt = std.fmt.allocPrint;
const bad = error.UnsupportedSyntax;
const node_limit = 256;
const edge_limit = 512;

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: Str, b: Str) bool {
    return std.mem.startsWith(u8, a, b);
}
fn find(a: Str, b: Str) ?usize {
    return std.mem.find(u8, a, b);
}
fn quoted(s: Str) Str {
    return if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') s[1 .. s.len - 1] else s;
}
fn word(s: Str) Str {
    return s[0 .. std.mem.findAny(u8, s, " \t([@:<") orelse s.len];
}
fn decode(a: A, s: Str) !Str {
    if (find(s, "#") == null) return s;
    var buf: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '#') if (find(s[i..@min(i + 10, s.len)], ";")) |n| {
            if (n > 1) {
                const code = s[i + 1 .. i + n];
                const value: u21 = if (eq(code, "quot")) 34 else if (eq(code, "amp")) 38 else if (eq(code, "lt")) 60 else if (eq(code, "gt")) 62 else std.fmt.parseInt(u21, code, 10) catch 0;
                if (value > 0x10ffff) return bad;
                if (value != 0) {
                    var bytes: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(value, &bytes) catch return bad;
                    try buf.appendSlice(a, bytes[0..len]);
                    i += n;
                    continue;
                }
            }
        };
        try buf.append(a, s[i]);
    }
    return buf.items;
}
// Plain use-case labels preserve markup and backslash escapes literally.
fn literal(a: A, s: Str, size: f64, wrap: f64, base: u8) !Label {
    if (std.mem.findAny(u8, s, "<\\") == null) return Label.init(a, s, size, wrap, base);
    const measure = @import("metrics.zig").width;
    var words = std.mem.tokenizeAny(u8, s, " \t");
    var lines: std.ArrayList(Str) = .empty;
    var start: usize = 0;
    var prev: usize = 0;
    var w: f64 = 0;
    var widest: f64 = 0;
    while (words.next()) |part| {
        const next = w + measure(s[prev..words.index], size, base);
        if (w > 0 and next > wrap) {
            try lines.append(a, s[start..prev]);
            widest = @max(widest, w);
            w = measure(part, size, base);
            start = words.index - part.len;
        } else w = next;
        prev = words.index;
    }
    try lines.append(a, s[start..]);
    return .{ .lines = lines.items, .size = size, .style = base, .w = @max(widest, w), .h = f(lines.items.len) * @round(size * @as(f64, if (lines.items.len == 1) 1.5 else 1.3)) };
}
const Text = struct {
    label: Label = .{},
    styles: []const u8 = "",
    bold: bool = false,
    fn make(a: A, raw: Str, size: f64, wrap: f64, base: u8) !Text {
        const s = try decode(a, quoted(raw));
        if (s.len < 2 or s[0] != '`' or s[s.len - 1] != '`') return .{ .label = try literal(a, s, size, wrap, base) };
        const plain = try a.alloc(u8, s.len);
        const styles = try a.alloc(u8, s.len);
        var len: usize = 0;
        var style: u8 = 0;
        var i: usize = 1;
        var bold = false;
        while (i < s.len - 1) : (i += 1) {
            if (s[i] == '*') {
                if (s[i + 1] == '*') {
                    style ^= 1;
                    i += 1;
                    bold = true;
                } else style ^= 2;
                continue;
            }
            plain[len] = s[i];
            styles[len] = style;
            len += 1;
        }
        if (style != 0) return bad;
        var label = try Label.init(a, plain[0..len], size, wrap, 0);
        label.w = 0;
        for (label.lines) |line| {
            const off = @intFromPtr(line.ptr) - @intFromPtr(plain.ptr);
            var w: f64 = 0;
            var j: usize = 0;
            while (j < line.len) {
                const start = j;
                while (j < line.len and styles[off + j] == styles[off + start]) j += 1;
                w += @import("metrics.zig").width(line[start..j], size, styles[off + start]);
            }
            label.w = @max(label.w, w);
        }
        return .{ .label = label, .styles = styles[0..len], .bold = bold };
    }
    fn draw(t: Text, o: *Writer, x: f64, y: f64, attrs: Str) !void {
        const l = t.label;
        if (t.styles.len == 0 or std.mem.allEqual(u8, t.styles, 0)) return l.draw(o, x, y, attrs);
        try o.writeAll("<text");
        try o.writeAll(attrs);
        const fixed = if (std.mem.allEqual(u8, t.styles, t.styles[0])) t.styles[0] else 0;
        try font(o, fixed);
        try o.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        var off: usize = 0;
        for (l.lines, 0..) |line, k| {
            if (k > 0) off += @intFromPtr(line.ptr) - @intFromPtr(l.lines[k - 1].ptr);
            var j: usize = 0;
            while (j < line.len) {
                const start = j;
                while (j < line.len and t.styles[off + j] == t.styles[off + start]) j += 1;
                try o.writeAll("<tspan");
                if (start == 0) try coords(o, " x=\"#\" y=\"#\"", .{ x, y - l.h / 2 + (f(k) + 0.5) * l.h / f(l.lines.len) + l.size * 0.35 });
                if (fixed == 0) try font(o, t.styles[off + start]);
                try o.writeAll(">");
                try svg.escape(o, line[start..j]);
                try o.writeAll("</tspan>");
            }
        }
        try o.writeAll("</text>");
    }
    fn font(o: *Writer, style: u8) !void {
        if (style & 1 != 0) try o.writeAll(" font-weight=\"var(--_w)\"");
        if (style & 2 != 0) try o.writeAll(" font-style=\"italic\"");
    }
};
const Style = struct {
    classes: std.ArrayList(Str) = .empty,
    stroke: Str = "",
    thickness: Str = "",
    fill: Str = "",
    direct: Str = "",
    fn add(s: *Style, a: A, names: Str) !void {
        var parts = std.mem.tokenizeAny(u8, names, ", \t");
        while (parts.next()) |name| {
            for (s.classes.items) |existing| {
                if (eq(existing, name)) break;
            } else {
                if (s.classes.items.len >= 32 or name.len > 128) return bad;
                try s.classes.append(a, name);
            }
        }
    }
    fn apply(s: *Style, raw: Str) !void {
        var parts = std.mem.tokenizeScalar(u8, raw, ',');
        while (parts.next()) |part| {
            const colon = find(part, ":") orelse return bad;
            const key = trim(part[0..colon]);
            const val = trim(part[colon + 1 ..]);
            if (val.len > 64 or val.len == 0) return bad;
            for (val) |c| if (!std.ascii.isAlphanumeric(c) and c != '#' and c != '.') return bad;
            if (eq(key, "stroke")) s.stroke = val else if (eq(key, "stroke-width")) s.thickness = val else if (eq(key, "fill")) s.fill = val else return bad;
        }
    }
    fn write(s: Style, o: *Writer, round: bool, line: bool) !void {
        if (!round and s.stroke.len == 0 and s.thickness.len == 0 and (line or s.fill.len == 0)) return;
        try o.writeAll(" style=\"");
        if (round) try o.writeAll("rx:var(--_r)");
        var sep = round;
        inline for (.{ "fill", "stroke", "stroke-width" }, .{ if (line) @as(Str, "") else s.fill, s.stroke, s.thickness }) |key, val| {
            if (val.len > 0) {
                if (sep) try o.writeAll(";");
                sep = false;
                try o.print(key ++ ":{s};", .{val});
            }
        }
        try o.writeAll("\"");
    }
    fn ink(s: Style, comptime attrs: Str) Str {
        if (s.fill.len == 0 or s.fill[0] != '#' or (s.fill.len != 4 and s.fill.len != 7)) return attrs;
        const stride = (s.fill.len - 1) / 3;
        var lum: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
            const at = 1 + i * stride;
            const value = std.fmt.parseInt(u8, s.fill[at .. at + stride], 16) catch return attrs;
            const c = f(value) / @as(f64, if (stride == 1) 15 else 255);
            lum += weight * linear(c);
        }
        return if (lum < @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05) attrs ++ " fill=\"var(--pele-fg-on-dark,#fff)\"" else attrs ++ " fill=\"var(--pele-fg-on-light,#1f1f1f)\"";
    }
    fn linear(c: f64) f64 {
        return if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4);
    }
    fn writeNames(s: Style, o: *Writer) !void {
        for (s.classes.items) |name| {
            try o.writeAll(" ");
            try svg.escape(o, name);
        }
    }
};
const Kind = enum { actor, ellipse, rect, note, json, boundary };
const Row = struct { key: Label, value: Label, h: f64 };
const Node = struct {
    id: Str,
    raw: Str,
    kind: Kind = .ellipse,
    parent: ?usize = null,
    style: Style = .{},
    actor: enum { normal, hollow, awesome, icon } = .normal,
    icon: Str = "",
    business: bool = false,
    package: bool = false,
    stereo: Label = .{},
    text: Text = .{},
    rows: std.ArrayList(Row) = .empty,
    key: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    rank: usize = 0,
    loop_pad: f64 = 0,
    loops: usize = 0,
    order: usize = 0,
    caption: ?f64 = null,
    fn group(n: Node) usize {
        return switch (n.kind) {
            .actor => 0,
            .ellipse, .rect => 1,
            .note => 2,
            .json => 3,
            .boundary => 4,
        };
    }
    fn size(n: *Node, a: A) !void {
        n.text = try Text.make(a, n.raw, if (n.kind == .note) 14 else 16, switch (n.kind) {
            .actor => 140,
            .boundary, .json => 4000,
            else => 180,
        }, @intFromBool(n.kind == .json));
        const l = n.text.label;
        const w = @max(l.w, n.stereo.w);
        const h = l.h + n.stereo.h;
        switch (n.kind) {
            .actor => {
                n.w = @max(40, w);
                n.h = h + 66;
            },
            .ellipse => {
                n.w = @max(88, w + @as(f64, if (n.business) 56 else 44));
                n.h = @max(48, h + 28);
            },
            .rect => {
                n.w = @max(80, w + 32);
                n.h = @max(44, h + 24);
            },
            .note => {
                n.w = w + 26;
                n.h = h + 18;
            },
            .json => {
                var value: f64 = 0;
                for (n.rows.items) |row| {
                    n.key = @max(n.key, row.key.w);
                    value = @max(value, row.value.w);
                    n.h += row.h;
                }
                if (n.key > 0) n.key += 20;
                n.w = @max(72, w + 20, n.key + value + 20);
                n.h += @max(24, h) + 8;
            },
            .boundary => {},
        }
    }
    fn flatten(n: *Node, a: A, v: std.json.Value, path: Str, depth: usize) anyerror!void {
        if (depth > 24 or path.len > 512 or n.rows.items.len >= 1024) return bad;
        const val: Str = switch (v) {
            .object => |obj| blk: {
                if (obj.count() == 0) break :blk "{}";
                var it = obj.iterator();
                while (it.next()) |kv| {
                    const k = kv.key_ptr.*;
                    try n.flatten(a, kv.value_ptr.*, if (path.len == 0) k else try fmt(a, "{s}.{s}", .{ path, k }), depth + 1);
                }
                return;
            },
            .array => |arr| blk: {
                if (arr.items.len == 0) break :blk "[]";
                const flat = for (arr.items) |item| {
                    if (item == .array or item == .object) break false;
                } else true;
                for (arr.items, 0..) |item, i| try n.flatten(a, item, if (!flat) try fmt(a, "{s}[{d}]", .{ path, i }) else if (i == 0) path else "", depth + 1);
                return;
            },
            .string => |s| s,
            .number_string => |s| s,
            .integer => |i| try fmt(a, "{d}", .{i}),
            .float => |d| try fmt(a, "{d}", .{d}),
            .null => "null",
            .bool => |b| if (b) "true" else "false",
        };
        const key = try Label.init(a, path, 14, 4000, 0);
        const value = try Label.init(a, val, 14, 260, 0);
        try n.rows.append(a, .{ .key = key, .value = value, .h = @max(21, key.h, value.h) + 8 });
    }
};
const Mark = enum {
    none,
    point,
    extension,
    circle,
    cross,
    fn cut(m: Mark) f64 {
        return switch (m) {
            .none => 0,
            .point => 7,
            .extension => 12,
            .circle => 8,
            .cross => 4,
        };
    }
};
const Point = struct { x: f64 = 0, y: f64 = 0 };
const Edge = struct {
    id: Str,
    from: usize,
    to: usize,
    kind: enum { association, include, extend, generalization, note } = .association,
    start: Mark = .none,
    end: Mark = .point,
    style: Style = .{},
    animation: Str = "",
    len: usize = 1,
    label: Text = .{},
    center: Point = .{},
    left: Point = .{},
    right: Point = .{},
    route: std.ArrayList(Point) = .empty,
    entry: std.ArrayList(Point) = .empty,
    exit: std.ArrayList(Point) = .empty,
    reversed: bool = false,
    loop: ?Loop = null,
};
const Model = struct {
    a: A,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    notes: std.ArrayList(Edge) = .empty,
    defs: std.StringHashMapUnmanaged(Str) = .empty,
    parent: ?usize = null,
    auto_id: usize = 0,
    responsive: bool = true,
    spacing: f64 = 32,
    gap: f64 = 72,
    title: Str = "",
    desc: Str = "",
    heading: Str = "",
    vertical: bool = false,
    reverse: bool = false,
    fn index(m: *Model, id: Str) !usize {
        if (id.len == 0 or id.len > 512) return bad;
        for (m.nodes.items, 0..) |n, i| if (eq(n.id, id)) return i;
        if (m.nodes.items.len >= node_limit) return bad;
        try m.nodes.append(m.a, .{ .id = id, .raw = id, .parent = m.parent });
        return m.nodes.items.len - 1;
    }
    fn edge(m: *Model, id: Str) ?*Edge {
        for (m.edges.items) |*e| if (eq(e.id, id)) return e;
        return null;
    }
    fn relation(m: *Model, src: Str, tail: Str) !void {
        if (m.edges.items.len >= edge_limit) return bad;
        var rest = tail;
        const at = std.mem.findAny(u8, rest, "@ \t") orelse rest.len;
        const id = if (at < rest.len and rest[at] == '@') blk: {
            const name = rest[0..at];
            rest = rest[at + 1 ..];
            break :blk name;
        } else blk: {
            m.auto_id += 1;
            break :blk try fmt(m.a, "edge-{d}", .{m.auto_id - 1});
        };
        if (id.len == 0 or id.len > 512 or m.edge(id) != null) return bad;
        var e = Edge{ .from = try m.index(src), .to = undefined, .id = id };
        var first = std.mem.findAny(u8, rest, " \t") orelse rest.len;
        if (starts(rest, "--")) {
            var end: usize = 2;
            while (end < rest.len and rest[end] == '-') end += 1;
            if (starts(rest[end..], "|>")) end += 2 else if (end < rest.len and std.mem.findScalar(u8, ">ox", rest[end]) != null) end += 1;
            first = end;
        } else if (first > 3) first = 3;
        var op = rest[0..first];
        rest = trim(rest[first..]);
        if (eq(op, "--")) if (std.mem.findLastAny(u8, rest, " \t")) |last| {
            const mid = trim(rest[0..last]);
            const pos = std.mem.findLastAny(u8, mid, " \t") orelse return bad;
            op = mid[pos + 1 ..];
            e.label = try Text.make(m.a, trim(mid[0..pos]), 14, 200, 0);
            rest = trim(rest[last..]);
        };
        if (eq(op, "..>")) {
            if (!starts(rest, ":")) return bad;
            rest = trim(rest[1..]);
            const semantic = word(rest);
            e.kind = if (std.ascii.eqlIgnoreCase(semantic, "include")) .include else if (std.ascii.eqlIgnoreCase(semantic, "extend")) .extend else return bad;
            e.label = try Text.make(m.a, try fmt(m.a, "«{s}»", .{@tagName(e.kind)}), 14, 200, 0);
            rest = trim(rest[semantic.len..]);
        } else if (eq(op, "--|>")) {
            e.kind = .generalization;
            e.end = .extension;
        } else if (eq(op, "--")) e.end = .none else if (eq(op, "<--") or eq(op, "o--") or eq(op, "x--")) {
            e.end = .none;
            e.start = switch (op[0]) {
                '<' => .point,
                'o' => .circle,
                else => .cross,
            };
        } else if (eq(op, "--o")) e.end = .circle else if (eq(op, "--x")) e.end = .cross else if (op.len >= 3 and op.len <= 18 and op[op.len - 1] == '>' and std.mem.allEqual(u8, op[0 .. op.len - 1], '-')) e.len = op.len - 2 else return bad;
        if (!eq(rest, word(rest))) return bad;
        e.to = try m.index(rest);
        try m.edges.append(m.a, e);
    }
    fn statement(m: *Model, line: Str) !void {
        const a = m.a;
        if (eq(line, "end")) {
            if (m.parent == null) return bad;
            m.parent = null;
            return;
        }
        if (starts(line, "direction ")) {
            const dir = trim(line[10..]);
            m.vertical = eq(dir, "TB") or eq(dir, "TD") or eq(dir, "BT");
            m.reverse = eq(dir, "RL") or eq(dir, "BT");
            if (!m.vertical and !m.reverse and !eq(dir, "LR")) return bad;
            return;
        }
        if (starts(line, "accTitle:")) {
            m.title = trim(line[9..]);
            return;
        }
        if (starts(line, "accDescr:")) {
            m.desc = trim(line[9..]);
            return;
        }
        if (starts(line, "accDescr {")) {
            if (line.len < 11 or line[line.len - 1] != '}') return bad;
            var parts = std.mem.splitScalar(u8, trim(line[10 .. line.len - 1]), '\n');
            var buf: std.ArrayList(u8) = .empty;
            while (parts.next()) |p| {
                if (buf.items.len > 0) try buf.append(a, '\n');
                try buf.appendSlice(a, trim(p));
            }
            m.desc = buf.items;
            return;
        }
        if (starts(line, "classDef ") or starts(line, "class ") or starts(line, "style ")) {
            const command = word(line);
            const args = trim(line[command.len..]);
            const ids = word(args);
            const val = trim(args[ids.len..]);
            if (val.len > 2048) return bad;
            var it = std.mem.tokenizeScalar(u8, ids, ',');
            while (it.next()) |id| {
                if (eq(command, "classDef")) {
                    try m.defs.put(a, id, val);
                    continue;
                }
                const style = if (m.edge(id)) |e| &e.style else blk: {
                    const idx = try m.index(id);
                    break :blk &m.nodes.items[idx].style;
                };
                if (eq(command, "style")) style.direct = val else try style.add(a, val);
            }
            return;
        }
        if (starts(line, "note for ")) {
            if (m.notes.items.len >= node_limit or m.parent != null) return bad;
            const args = trim(line[9..]);
            const target = word(args);
            const text = trim(args[target.len..]);
            if (text.len == 0) return bad;
            const id = try fmt(a, "note-{d}", .{m.notes.items.len});
            const idx = try m.index(id);
            m.nodes.items[idx] = .{ .id = id, .raw = text, .kind = .note };
            try m.notes.append(a, .{ .id = try fmt(a, "{s}-edge", .{id}), .kind = .note, .from = idx, .to = try m.index(target), .end = .none });
            return;
        }
        const boundary = starts(line, "systemBoundary ");
        const actor = starts(line, "actor ");
        const json = starts(line, "json ");
        const decl = if (boundary or actor or json) trim(line[word(line).len..]) else line;
        if (decl.len == 0) return bad;
        const bare = decl[0] == '"';
        var close = if (bare) (find(decl[1..], "\"") orelse return bad) + 2 else word(decl).len;
        if (!bare and !actor and !boundary and !json) {
            for ([_]Str{ "--", "..>" }) |op| if (find(decl[0..close], op)) |idx| {
                close = idx;
            };
        }
        const name = decl[0..close];
        var rest = trim(decl[close..]);
        if (!actor and !boundary and !json and rest.len > 0 and (starts(rest, "<--") or std.mem.findScalar(u8, "([@:<", rest[0]) == null)) {
            if (m.parent != null) return bad;
            return m.relation(name, rest);
        }
        if (m.edge(name)) |e| {
            if (!starts(rest, "@{") or rest[rest.len - 1] != '}') return bad;
            const pair = rest[2 .. rest.len - 1];
            const colon = find(pair, ":") orelse return bad;
            const key = trim(pair[0..colon]);
            const value = quoted(trim(pair[colon + 1 ..]));
            if (eq(key, "animation") and (eq(value, "slow") or eq(value, "fast"))) e.animation = value else if (eq(key, "animate") and (eq(value, "true") or eq(value, "false"))) e.animation = if (eq(value, "true")) "fast" else "" else return bad;
            return;
        }
        if (!bare) for (name) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return bad;
        };
        const id = if (bare) try std.mem.replaceOwned(u8, a, quoted(name), " ", "_") else name;
        const idx = try m.index(id);
        const n = &m.nodes.items[idx];
        if (m.parent == idx) return bad;
        if (m.parent != null) n.parent = m.parent;
        if (bare) n.raw = name;
        if (boundary) {
            if (m.parent != null or n.parent != null) return bad;
            n.kind = .boundary;
            m.parent = idx;
        } else if (actor) n.kind = .actor else if (json) n.kind = .json;
        if (rest.len > 0 and (rest[0] == '(' or rest[0] == '[')) {
            const end = std.mem.findScalarLast(u8, rest, if (rest[0] == '(') @as(u8, ')') else ']') orelse return bad;
            if (rest[0] == '[' and n.kind == .ellipse) n.kind = .rect;
            n.raw = trim(rest[1..end]);
            rest = trim(rest[end + 1 ..]);
        }
        if (starts(rest, "@{")) {
            const end = std.mem.findScalarLast(u8, rest, '}') orelse return bad;
            if (json) {
                const v = std.json.parseFromSliceLeaky(std.json.Value, a, rest[1 .. end + 1], .{}) catch |err| return if (err == error.OutOfMemory) err else bad;
                try n.flatten(a, v, "", 0);
            } else {
                var it = std.mem.tokenizeScalar(u8, rest[2..end], ',');
                while (it.next()) |pair| {
                    const colon = find(pair, ":") orelse return bad;
                    const key = trim(pair[0..colon]);
                    const val = quoted(trim(pair[colon + 1 ..]));
                    if (eq(key, "type")) {
                        if (n.kind == .boundary) {
                            if (!eq(val, "rect") and !eq(val, "package")) return bad;
                            n.package = eq(val, "package");
                        } else if (n.kind == .actor) {
                            n.actor = if (eq(val, "awesome")) .awesome else if (eq(val, "hollow")) .hollow else if (eq(val, "normal")) .normal else return bad;
                        } else return bad;
                    } else if (eq(key, "business")) {
                        if (!eq(val, "true") and !eq(val, "false")) return bad;
                        n.business = eq(val, "true");
                    } else if (eq(key, "icon") and n.kind == .actor) {
                        n.actor = .icon;
                        n.icon = val;
                    } else return bad;
                }
            }
            rest = trim(rest[end + 1 ..]);
        } else if (json) return bad;
        if (starts(rest, "<<")) {
            const end = find(rest, ">>") orelse return bad;
            n.stereo = try Label.init(a, try fmt(a, "«{s}»", .{rest[2..end]}), 13, 200, 0);
            rest = trim(rest[end + 2 ..]);
        }
        if (starts(rest, ":::")) try n.style.add(a, rest[3..]) else if (rest.len != 0) return bad;
    }
    fn resolve(m: *Model, s: *Style) !void {
        if (m.defs.get("default")) |d| try s.apply(d);
        for (s.classes.items) |c| if (m.defs.get(c)) |d| try s.apply(d);
        try s.apply(s.direct);
    }
    fn parse(m: *Model, source: Str) !void {
        if (source.len > 256 * 1024) return bad;
        var lines = std.mem.splitScalar(u8, source, '\n');
        var front = false;
        var header = false;
        while (lines.index) |start| {
            const line = trim(lines.next().?);
            if (line.len == 0 or starts(line, "%%")) continue;
            if (!header) {
                if (eq(line, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    if (starts(line, "useMaxWidth:")) m.responsive = !eq(trim(line[12..]), "false");
                    if (starts(line, "title:")) m.heading = quoted(trim(line[6..]));
                    if (starts(line, "nodeSpacing:") or starts(line, "rankSpacing:")) {
                        const val = std.fmt.parseFloat(f64, trim(line[12..])) catch return bad;
                        if (val > 0) {
                            if (line[0] == 'n') m.spacing = @min(val, 2000) else m.gap = @min(val, 2000);
                        }
                    }
                    continue;
                }
                if (!eq(line, "usecase-beta")) return bad;
                header = true;
                continue;
            }
            var brace: usize = 0;
            var quote = false;
            var offset = start;
            while (true) {
                const stop = lines.index orelse source.len;
                for (source[offset..stop], offset..) |c, i| {
                    if (c == '"' and (i == 0 or source[i - 1] != '\\')) quote = !quote;
                    if (!quote) {
                        if (c == '{') brace += 1;
                        if (brace > 32) return bad;
                        if (c == '}') {
                            if (brace == 0) return bad;
                            brace -= 1;
                        }
                    }
                }
                if (brace == 0 and !quote) {
                    try m.statement(trim(source[start..stop]));
                    break;
                }
                offset = stop;
                _ = lines.next() orelse return bad;
            }
        }
        if (!header or m.parent != null) return bad;
        try m.edges.appendSlice(m.a, m.notes.items);
        for (m.nodes.items, 0..) |*n, i| {
            if (n.parent) |p| {
                if (n.kind == .boundary or n.kind == .json or m.nodes.items[p].kind != .boundary) return bad;
            }
            if (n.business and (n.kind == .rect or n.actor == .icon or n.actor == .awesome)) return bad;
            try n.size(m.a);
            try m.resolve(&n.style);
            n.order = n.group() * node_limit + i;
        }
        for (m.edges.items) |*e| {
            const from = m.nodes.items[e.from].kind;
            const to = m.nodes.items[e.to].kind;
            if (from == .boundary or to == .boundary) return bad;
            if ((e.kind == .include or e.kind == .extend) and (from == .actor or to == .actor)) return bad;
            if (e.kind == .generalization and (from == .actor) != (to == .actor)) return bad;
            if ((from == .json or to == .json) and (e.kind != .association or e.start == .circle or e.end == .circle)) return bad;
            try m.resolve(&e.style);
        }
    }
};

// Coordinates are along and across the flow until the final projection.
const Link = struct { src: usize, dst: usize, e: *Edge };
fn order(nodes: []Node, i: usize, j: usize) bool {
    return nodes[i].order < nodes[j].order;
}
fn projected(nodes: []Node, id: usize, parent: ?usize) ?usize {
    if (nodes[id].parent == parent) return id;
    return if (parent == null) nodes[id].parent else null;
}
fn level(m: *Model, parent: ?usize) !Point {
    const a = m.a;
    const nodes = m.nodes.items;
    var ids: std.ArrayList(usize) = .empty;
    var links: std.ArrayList(Link) = .empty;
    var before = false;
    var after = false;
    for (nodes, 0..) |n, i| if (n.parent == parent) try ids.append(a, i);
    std.mem.sort(usize, ids.items, nodes, order);
    for (m.edges.items) |*e| {
        const src = projected(nodes, endpoint(e.*, false), parent);
        const dst = projected(nodes, endpoint(e.*, true), parent);
        if (src == null or dst == null) {
            if (src == null and dst == null) continue;
            if (src != null) after = true else before = true;
            continue;
        }
        if (src == dst) continue;
        try links.append(a, .{ .src = src.?, .dst = dst.?, .e = e });
    }
    // Orient back edges with a depth-first traversal, retaining the original marker order.
    var state: [node_limit]u8 = @splat(0);
    for (ids.items) |id| visit(links.items, &state, id);
    for (0..ids.items.len) |_| {
        var changed = false;
        for (links.items) |link| {
            const rank = nodes[link.src].rank + link.e.len;
            if (rank > nodes[link.dst].rank) {
                nodes[link.dst].rank = rank;
                changed = true;
            }
        }
        if (!changed) break;
    }
    for (0..8) |_| {
        for (ids.items) |id| {
            var lo: usize = 0;
            var hi: usize = std.math.maxInt(usize);
            var balance: isize = 0;
            for (links.items) |link| {
                if (link.src == id) {
                    balance += 1;
                    hi = @min(hi, nodes[link.dst].rank -| link.e.len);
                }
                if (link.dst == id) {
                    balance -= 1;
                    lo = @max(lo, nodes[link.src].rank + link.e.len);
                }
            }
            if (balance > 0) nodes[id].rank = hi else if (balance < 0) nodes[id].rank = lo;
        }
    }
    var max: usize = 0;
    for (ids.items) |id| max = @max(max, nodes[id].rank);
    if (max > 1024) return bad;
    var step: usize = 1;
    for (links.items, 0..) |link, i| {
        if (link.e.label.label.w > 0) step = 2;
        for (links.items[0..i]) |other| if (other.src == link.src and other.dst == link.dst) {
            step = 2;
            break;
        };
    }
    const first_rank: usize = if (before) step else 0;
    const last_rank = first_rank + max * step;
    const end_rank = last_rank + if (after) step else @as(usize, 0);
    var graph = try Graph.init(a, end_rank + 1, m.spacing);
    var local: [node_limit]usize = undefined;
    for (ids.items) |id| {
        const n = nodes[id];
        local[id] = try graph.add(.node, first_rank + step * n.rank, n.w, n.h);
    }
    var lines: std.ArrayList(Chain) = .empty;
    for (links.items) |link| {
        const e = link.e;
        const src = endpoint(e.*, false);
        const dst = endpoint(e.*, true);
        if ((src != link.src and e.exit.items.len == 0) or (dst != link.dst and e.entry.items.len == 0)) return bad;
        const dx = if (src == link.src) 0 else e.exit.items[e.exit.items.len - 1].y - nodes[link.src].h / 2;
        const dy = if (dst == link.dst) 0 else e.entry.items[0].y - nodes[link.dst].h / 2;
        try lines.append(a, .{ .from = local[link.src], .to = local[link.dst], .dx = dx, .dy = dy, .edge = e });
    }
    if (parent != null) {
        var ports: std.ArrayList(Chain) = .empty;
        for (m.edges.items) |*e| {
            const src = endpoint(e.*, false);
            const dst = endpoint(e.*, true);
            if ((nodes[src].parent == parent) == (nodes[dst].parent == parent)) continue;
            const incoming = nodes[dst].parent == parent;
            const port = Chain{ .from = if (incoming) 0 else local[src], .to = if (incoming) local[dst] else 0, .edge = e, .port = if (incoming) .entry else .exit };
            var at = ports.items.len;
            if (incoming and nodes[src].kind == .note) {
                for (ports.items, 0..) |other, j| if (other.port == .entry and other.to == port.to) {
                    at = j;
                    break;
                };
            }
            try ports.insert(a, at, port);
        }
        for (ports.items) |*port| {
            if (port.port == .entry) port.from = try graph.add(.port, 0, 0, 0) else port.to = try graph.add(.port, end_rank, 0, 0);
            try lines.append(a, port.*);
        }
    }
    for (lines.items) |*chain| try chain.expand(&graph, m.vertical);
    try graph.position();
    var width: f64 = 0;
    for (graph.bands, 0..) |*b, r| {
        b.x = width + b.depth / 2;
        width += b.depth;
        if (r < end_rank) width += (if (r < first_rank or r >= last_rank) @as(f64, 20) else m.gap) / f(step);
    }
    const vs = graph.vertices.items;
    var low = std.math.inf(f64);
    var high = -low;
    for (vs) |v| {
        low = @min(low, v.y - v.cross / 2);
        high = @max(high, v.y + v.cross / 2);
    }
    if (vs.len == 0) {
        low = 0;
        high = 0;
    }
    var height = high - low;
    var ox: f64 = 0;
    var oy = -low;
    if (parent) |p| {
        const group = &nodes[p];
        const label = group.text.label;
        const top = label.h + @as(f64, if (group.package) 28 else 16);
        if (m.vertical) {
            const extra = @max(0, label.w - height);
            ox = if (m.reverse) 20 else top;
            oy += 20 + extra / 2;
            width += top + 20;
            height += 40 + extra;
        } else {
            const extra = @max(0, label.w - width);
            ox = 20 + extra / 2;
            oy += top;
            width += 40 + extra;
            height += top + 20;
        }
        group.w = width;
        group.h = height;
    }
    for (ids.items) |id| {
        const v = vs[local[id]];
        nodes[id].x = graph.bands[v.rank].x + ox;
        nodes[id].y = v.y + oy;
    }
    for (lines.items) |chain| try chain.route(&graph, ox, oy, width);
    return .{ .x = width, .y = height };
}
const Graph = @import("usecase_layout.zig");
const Chain = struct {
    from: usize,
    to: usize,
    edge: *Edge,
    dx: f64 = 0,
    dy: f64 = 0,
    first: usize = 0,
    last: usize = 0,
    port: enum { entry, exit, none } = .none,
    fn expand(c: *Chain, g: *Graph, vertical: bool) !void {
        const start = g.vertices.items[c.from].rank;
        const end = g.vertices.items[c.to].rank;
        if (end <= start) return bad;
        const label = c.edge.label.label;
        var center = (start + end) / 2;
        if (end - start >= 4 and center % 2 == 1) {
            if (c.edge.reversed) center += 1 else center -= 1;
        }
        c.first = g.vertices.items.len;
        var prev = c.from;
        for (start + 1..end) |rank| {
            const text = rank == center and c.port == .none and label.w > 0;
            const w = if (text) label.w + 12 else 0;
            const h = if (text) label.h + 4 else 0;
            const id = try g.add(if (text) .label else .bend, rank, if (vertical) h else w, if (vertical) w else h);
            try g.connect(prev, id, if (prev == c.from) c.dx else 0, 0);
            prev = id;
        }
        c.last = g.vertices.items.len;
        try g.connect(prev, c.to, if (prev == c.from) c.dx else 0, c.dy);
    }
    fn route(c: Chain, g: *Graph, ox: f64, oy: f64, width: f64) !void {
        const vs = g.vertices.items;
        const out = switch (c.port) {
            .entry => &c.edge.entry,
            .exit => &c.edge.exit,
            .none => &c.edge.route,
        };
        if (c.port == .entry) {
            const y = vs[c.from].y + oy;
            try out.append(g.a, .{ .x = 0, .y = y });
            try out.append(g.a, .{ .x = ox, .y = y });
        }
        for (c.first..c.last) |i| {
            const v = vs[i];
            const b = g.bands[v.rank];
            var y = v.y;
            if (b.empty) {
                // Drop bends in otherwise empty ranks, except where two lines would coincide.
                const from = vs[v.pred.items[0].other].y + v.pred.items[0].other_offset;
                const to = vs[v.succ.items[0].other].y + v.succ.items[0].other_offset;
                var count: usize = 0;
                var at: usize = 0;
                for (b.ids.items) |id| {
                    const u = vs[id];
                    const p = u.pred.items[0];
                    const s = u.succ.items[0];
                    if (@abs(vs[p.other].y + p.other_offset - from) < 1 and @abs(vs[s.other].y + s.other_offset - to) < 1) {
                        if (id == i) at = count;
                        count += 1;
                    }
                }
                if (count <= 1) continue;
                y = (from + to) / 2 + (f(at) - f(count - 1) / 2) * 16;
            } else if (!b.has_node and v.kind == .bend) {
                const from = vs[v.pred.items[0].other].y + v.pred.items[0].other_offset;
                const to = vs[v.succ.items[0].other].y + v.succ.items[0].other_offset;
                for (b.ids.items) |id| {
                    const label = vs[id];
                    if (label.kind == .label and label.y + label.cross / 2 > @min(from, to) - 16 and label.y - label.cross / 2 < @max(from, to) + 16) break;
                } else continue;
            }
            const reach = if (v.kind == .bend and !b.has_node) b.depth / 4 else b.depth / 2;
            if (v.kind == .label) c.edge.center = .{ .x = ox + b.x, .y = oy + y };
            try out.append(g.a, .{ .x = ox + b.x - reach, .y = oy + y });
            if (reach > 0) try out.append(g.a, .{ .x = ox + b.x + reach, .y = oy + y });
        }
        if (c.port == .exit) {
            const y = vs[c.to].y + oy;
            try out.append(g.a, .{ .x = width - ox, .y = y });
            try out.append(g.a, .{ .x = width, .y = y });
        }
    }
};
fn visit(links: []Link, state: *[node_limit]u8, id: usize) void {
    if (state[id] != 0) return;
    state[id] = 1;
    for (links) |*link| {
        if (link.src != id or link.e.reversed) continue;
        if (state[link.dst] == 1) {
            std.mem.swap(usize, &link.src, &link.dst);
            link.e.reversed = true;
        } else visit(links, state, link.dst);
    }
    state[id] = 2;
}
fn shiftPoint(p: *Point, x: f64, y: f64) void {
    p.x += x;
    p.y += y;
}
fn project(p: Point, m: *Model, size: Point, ox: f64, oy: f64) Point {
    const x = if (m.reverse) size.x - p.x else p.x;
    return if (m.vertical) .{ .x = p.y + ox, .y = x + oy } else .{ .x = x + ox, .y = p.y + oy };
}
fn layout(m: *Model) !Point {
    const nodes = m.nodes.items;
    var outer: std.ArrayList(Link) = .empty;
    for (m.edges.items) |*e| {
        const src = nodes[e.from].parent orelse e.from;
        const dst = nodes[e.to].parent orelse e.to;
        if (src != dst) try outer.append(m.a, .{ .src = src, .dst = dst, .e = e });
    }
    var state: [node_limit]u8 = @splat(0);
    for (nodes, 0..) |n, id| if (n.parent == null) visit(outer.items, &state, id);
    if (m.vertical) for (nodes) |*n| {
        std.mem.swap(f64, &n.w, &n.h);
    };
    for (m.edges.items) |e| {
        if (e.from != e.to) continue;
        const n = &nodes[e.from];
        const l = e.label.label;
        n.loop_pad += 2 * (26 + if (l.w == 0) @as(f64, 0) else if (m.vertical) l.w + 12 else l.h + 8);
    }
    for (nodes) |*n| n.h += n.loop_pad;
    for (nodes, 0..) |n, i| if (n.kind == .boundary) {
        _ = try level(m, i);
    };
    const size = try level(m, null);
    for (nodes) |*n| n.h -= n.loop_pad;
    for (nodes) |*n| if (n.parent) |p| {
        n.x += nodes[p].x - nodes[p].w / 2;
        n.y += nodes[p].y - nodes[p].h / 2;
    };
    for (m.edges.items) |*e| {
        for ([_]bool{ false, true }) |right| {
            const id = endpoint(e.*, right);
            const parent = nodes[id].parent orelse continue;
            const group = nodes[parent];
            const section = if (right) e.entry.items else e.exit.items;
            for (section) |*pt| shiftPoint(pt, group.x - group.w / 2, group.y - group.h / 2);
            if (right) try e.route.appendSlice(m.a, section) else try e.route.insertSlice(m.a, 0, section);
        }
        const parent = nodes[e.from].parent;
        if (parent != null and parent == nodes[e.to].parent) {
            const g = nodes[parent.?];
            shiftPoint(&e.center, g.x - g.w / 2, g.y - g.h / 2);
            for (e.route.items) |*pt| shiftPoint(pt, g.x - g.w / 2, g.y - g.h / 2);
        }
    }
    for (m.edges.items, 0..) |*e, i| {
        if (e.from == e.to) continue;
        for ([_]bool{ false, true }) |right| {
            const id = endpoint(e.*, right);
            const n = nodes[id];
            var count: usize = 0;
            var index: usize = 0;
            for (m.edges.items, 0..) |other, j| {
                if (other.from == other.to or endpoint(other, right) != id) continue;
                count += 1;
                const ypos = toward(nodes, other, right);
                const target = toward(nodes, e.*, right);
                if (ypos < target or (ypos == target and j < i)) index += 1;
            }
            const span = if (n.kind == .actor) @as(f64, if (m.vertical) 24 else 30) else if (n.kind == .ellipse) n.h * 0.6 else n.h - 16;
            const offset = if (count <= 1) 0 else (f(index) - f(count - 1) / 2) * @min(14, span / f(count - 1));
            var reach = n.w / 2;
            var y = n.y + offset;
            if (n.kind == .actor) {
                if (m.vertical) reach += 2 else {
                    reach = 23;
                    y += (60 - n.h) / 2;
                }
            } else if (n.kind == .ellipse) reach *= @sqrt(@max(0, 1 - std.math.pow(f64, offset / (n.h / 2), 2)));
            const pt = Point{ .x = n.x + if (right) -reach else reach, .y = y };
            if (right) e.right = pt else e.left = pt;
        }
    }
    return size;
}
fn endpoint(e: Edge, right: bool) usize {
    return if (e.reversed != right) e.to else e.from;
}
fn toward(nodes: []Node, e: Edge, right: bool) f64 {
    const route = e.route.items;
    if (route.len > 0) return route[if (right) route.len - 1 else 0].y;
    return nodes[endpoint(e, !right)].y;
}
const shape = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const lineAttrs = " fill=\"none\" stroke=\"var(--_b)\"";
const stereoAttrs = " class=\"pele-stereotype\" font-size=\"13\" fill=\"var(--_m)\"";
const labelAttrs = " class=\"pele-label\"";
fn finish(o: *Writer, n: Node, round: bool, line: bool) !void {
    try n.style.write(o, round, line);
    try o.writeAll("/>");
}
fn actorFigure(o: *Writer, n: Node) !void {
    switch (n.actor) {
        .normal => {
            try o.writeAll("<circle cy=\"-21\" r=\"9\"" ++ shape);
            try finish(o, n, false, false);
            try o.writeAll("<path d=\"M0,-12V10M-14,-3H14M0,10L-12,30M0,10L12,30\"" ++ lineAttrs);
            try finish(o, n, false, true);
        },
        .hollow => {
            try o.writeAll("<circle cy=\"-21\" r=\"8\" fill=\"var(--_bg)\" stroke=\"var(--_b)\"");
            try finish(o, n, false, false);
            try o.writeAll("<path d=\"M-20,-9H20V0H5.5L20,15.5L12,25.5L0,12L-12,25.5L-20,15.5L-5.5,0H-20Z\" fill=\"var(--_bg)\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"");
            try finish(o, n, false, false);
        },
        .awesome => {
            try o.writeAll("<path d=\"M0,-30A11,11 0 1 1 0,-8A11,11 0 1 1 0,-30ZM-20,25C-20,9 -12,-3 0,-3C12,-3 20,9 20,25C20,28 18,30 15,30H-15C-18,30 -20,28 -20,25Z\" fill=\"var(--_b)\"");
            try finish(o, n, false, false);
        },
        .icon => {
            try o.writeAll("<rect x=\"-22\" y=\"-26\" width=\"44\" height=\"44\"" ++ shape);
            try finish(o, n, true, false);
            try o.writeAll("<svg class=\"pele-icon\" data-icon=\"");
            try svg.escape(o, n.icon);
            try o.writeAll("\" x=\"-14\" y=\"-18\" width=\"28\" height=\"28\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"></svg>");
        },
    }
    if (n.business) {
        const r: f64 = switch (n.actor) {
            .hollow => 8,
            .icon => 12,
            else => 9,
        };
        const y: f64 = if (n.actor == .icon) -14 else -21;
        try coords(o, "<path class=\"pele-business\" d=\"M#,#L#,#\"" ++ lineAttrs, .{ 0.12 * r, y + 0.99 * r, 0.92 * r, y - 0.39 * r });
        try finish(o, n, false, true);
    }
}
fn rect(o: *Writer, x: f64, y: f64, w: f64, h: f64) !void {
    try coords(o, " x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, w, h });
}
// Choose the closest free stretch of the top border, falling back to the widest.
fn captionX(m: *Model, n: Node, ox: f64) !f64 {
    const left = n.x - n.w / 2 + 6;
    const right = n.x + n.w / 2 - 6;
    const need = n.text.label.w / 2 + 6;
    var cuts: std.ArrayList(f64) = .empty;
    for (m.edges.items) |e| {
        const section = if (m.reverse) e.exit.items else e.entry.items;
        if (section.len == 0) continue;
        const port = section[if (m.reverse) section.len - 1 else 0];
        const x = port.y + ox;
        if (x > left and x < right and m.nodes.items[endpoint(e, !m.reverse)].parent != null) {
            const parent = m.nodes.items[endpoint(e, !m.reverse)].parent.?;
            if (eq(m.nodes.items[parent].id, n.id)) try cuts.append(m.a, x);
        }
    }
    if (cuts.items.len == 0) return n.x;
    std.mem.sort(f64, cuts.items, {}, std.sort.asc(f64));
    try cuts.append(m.a, right);
    var best = n.x;
    var off = std.math.inf(f64);
    var widest: f64 = 0;
    var from = left;
    for (cuts.items) |cut| {
        if (cut - from >= 2 * need) {
            const x = std.math.clamp(n.x, from + need, cut - need);
            if (@abs(x - n.x) < off) {
                best = x;
                off = @abs(x - n.x);
            }
        } else if (std.math.isInf(off) and cut - from > widest) {
            best = (from + cut) / 2;
            widest = cut - from;
        }
        from = cut;
    }
    return best;
}
fn drawBoundary(o: *Writer, n: Node) !void {
    const x = n.x - n.w / 2;
    const y = n.y - n.h / 2;
    const l = n.text.label;
    const tab = @min(l.w + 20, n.w);
    const h = if (n.package) l.h + 12 else 0;
    const attrs = " class=\"pele-cluster-label\" fill=\"var(--_m)\"";
    const box = " fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\"";
    if (n.package) {
        try o.writeAll("<rect class=\"pele-boundary-tab\"");
        try rect(o, x, y, tab, h);
        try o.writeAll(box);
        try finish(o, n, false, false);
    }
    try o.writeAll("<rect");
    try rect(o, x, y + h, n.w, n.h - h);
    try o.writeAll(box);
    try finish(o, n, !n.package, false);
    try n.text.draw(o, if (n.package) x + tab / 2 else n.caption orelse n.x, if (n.package) y + h / 2 else y + 8 + l.h / 2, attrs);
}
fn table(o: *Writer, n: Node) !void {
    const x = -n.w / 2;
    const head = @max(24, n.text.label.h) + 8;
    var y = -n.h / 2 + head;
    try coords(o, "<path class=\"pele-json-lines\" d=\"M#,#H#", .{ x, y, x + n.w });
    if (n.key > 0) try coords(o, "M#,#V#", .{ x + n.key, y, n.h / 2 });
    try o.writeAll("\"" ++ lineAttrs);
    try finish(o, n, false, true);
    try n.text.draw(o, 0, y - head / 2, labelAttrs ++ " font-weight=\"var(--_hw)\"");
    try o.writeAll("<g font-size=\"14\">");
    for (n.rows.items) |row| {
        try row.key.draw(o, x + 10 + row.key.w / 2, y + row.h / 2, " class=\"pele-json-key\" fill=\"var(--_m)\"");
        const v = row.value;
        for (v.lines, 0..) |s, k| {
            const w = @import("metrics.zig").width(s, 14, 0);
            const l = Label{ .lines = &.{s}, .size = 14, .w = w, .h = 21 };
            try l.draw(o, x + n.key + 10 + w / 2, y + row.h / 2 - v.h / 2 + (f(k) + 0.5) * v.h / f(v.lines.len), " class=\"pele-json-value\"");
        }
        y += row.h;
    }
    try o.writeAll("</g>");
}
fn drawNode(o: *Writer, n: Node) !void {
    try o.writeAll("<g class=\"");
    switch (n.kind) {
        .actor => try o.print("pele-node pele-actor usecase-actor usecase-actor-{s}", .{@tagName(n.actor)}),
        .ellipse, .rect => try o.print("pele-node pele-usecase usecase-element usecase-{s}", .{@tagName(n.kind)}),
        .note => try o.writeAll("pele-node pele-note usecase-note"),
        .json => try o.writeAll("pele-node pele-json usecase-json-table"),
        .boundary => try o.print("pele-cluster pele-boundary system-boundary system-boundary-{s}", .{if (n.package) @as(Str, "package") else "rect"}),
    }
    if (n.business) try o.writeAll(" usecase-business");
    try n.style.writeNames(o);
    try o.writeAll("\" data-id=\"");
    try svg.escape(o, n.id);
    if (n.kind == .boundary) {
        try o.writeAll("\">");
        try drawBoundary(o, n);
        try o.writeAll("</g>");
        return;
    }
    try coords(o, "\" transform=\"translate(#,#)\">", .{ n.x, n.y });
    const r = n.w / 2;
    const b = n.h / 2;
    switch (n.kind) {
        .boundary => unreachable,
        .actor => {
            try coords(o, "<g class=\"pele-actor-figure\" transform=\"translate(0,#)\">", .{30 - b});
            try actorFigure(o, n);
            try o.writeAll("</g>");
            try n.stereo.draw(o, 0, 66 - b + n.stereo.h / 2, stereoAttrs);
            try n.text.draw(o, 0, b - n.text.label.h / 2, labelAttrs);
        },
        .ellipse => {
            try coords(o, "<ellipse rx=\"#\" ry=\"#\"" ++ shape, .{ r, b });
            try finish(o, n, false, false);
            if (n.business) {
                const from = r - 15;
                const to = r - 5;
                try coords(o, "<path class=\"pele-business\" d=\"M#,#L#,#\"" ++ lineAttrs, .{ from, b * @sqrt(1 - (from / r) * (from / r)), to, -b * @sqrt(1 - (to / r) * (to / r)) });
                try finish(o, n, false, true);
            }
        },
        .note => {
            try coords(o, "<path d=\"M#,#H#L#,#V#H#Z\" fill=\"var(--_a)\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"", .{ -r, -b, r - 9, r, 9 - b, b, -r });
            try finish(o, n, false, false);
            try coords(o, "<path d=\"M#,#V#H#\"" ++ lineAttrs ++ " stroke-linejoin=\"round\"", .{ r - 9, -b, 9 - b, r });
            try finish(o, n, false, true);
        },
        .rect, .json => {
            try o.writeAll("<rect");
            try rect(o, -r, -b, n.w, n.h);
            try o.writeAll(shape);
            try finish(o, n, true, false);
            if (n.kind == .json) try table(o, n);
        },
    }
    if (n.kind != .json and n.kind != .actor) {
        try n.stereo.draw(o, 0, -n.text.label.h / 2, stereoAttrs);
        try n.text.draw(o, 0, n.stereo.h / 2, if (n.kind == .note) labelAttrs ++ " font-size=\"14\"" else n.style.ink(labelAttrs));
    }
    try o.writeAll("</g>");
}
fn marker(o: *Writer, mark: Mark, p: Point, dx: f64, dy: f64, color: Str) !void {
    const x = p.x;
    const y = p.y;
    switch (mark) {
        .none => {},
        .circle => {
            try coords(o, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\"", .{ x - 4 * dx, y - 4 * dy });
            try o.print(" fill=\"{s}\" stroke=\"none\"/>", .{color});
        },
        .point, .extension => {
            const d: f64 = if (mark == .point) 8 else 12;
            const h: f64 = if (mark == .point) 3.36 else 6;
            const bx = x - dx * d;
            const by = y - dy * d;
            try coords(o, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\"", .{ x, y, bx - dy * h, by + dx * h, bx + dy * h, by - dx * h });
            if (mark == .point) try o.print(" fill=\"{s}\" stroke=\"none\"/>", .{color}) else try o.print(" fill=\"var(--_bg)\" stroke=\"{s}\" stroke-linejoin=\"round\"/>", .{color});
        },
        .cross => {
            const u = dx * 3.5;
            const v = dy * 3.5;
            const bx = x - 4 * dx;
            const by = y - 4 * dy;
            try coords(o, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ bx - u + v, by - v - u, bx + u - v, by + v + u, bx - u - v, by - v + u, bx + u + v, by + v - u });
        },
    }
}
fn drawPath(o: *Writer, m: *Model, e: Edge, size: Point, ox: f64, oy: f64) !void {
    const start = if (e.reversed) e.right else e.left;
    const end = if (e.reversed) e.left else e.right;
    const dir: f64 = if (e.reversed) -1 else 1;
    var points: std.ArrayList(Point) = .empty;
    try points.append(m.a, .{ .x = start.x + dir * e.start.cut(), .y = start.y });
    for (0..e.route.items.len) |i| try points.append(m.a, e.route.items[if (e.reversed) e.route.items.len - 1 - i else i]);
    try points.append(m.a, .{ .x = end.x - dir * e.end.cut(), .y = end.y });
    const ps = points.items;
    const last = ps.len - 1;
    const lead = if (e.start != .none and @abs(ps[0].y - ps[1].y) >= 0.01) @min(6, @abs(ps[0].x - ps[1].x) / 4) else 0;
    const tail = if (e.end != .none and @abs(ps[last].y - ps[last - 1].y) >= 0.01) @min(6, @abs(ps[last].x - ps[last - 1].x) / 4) else 0;
    if (tail >= 1) try points.insert(m.a, last, .{ .x = ps[last].x - dir * tail, .y = end.y });
    if (lead >= 1) try points.insert(m.a, 1, .{ .x = points.items[0].x + dir * lead, .y = start.y });
    var prev = points.items[0];
    const first = project(prev, m, size, ox, oy);
    try coords(o, "M#,#", .{ first.x, first.y });
    for (points.items[1..], 1..) |pt, i| {
        const dx = pt.x - prev.x;
        const dy = pt.y - prev.y;
        const dest = project(pt, m, size, ox, oy);
        if (@abs(dy) < 0.01 or @abs(dx) < 0.01) {
            if (@abs(dx) < 0.01 and @abs(dy) < 0.01) continue;
            if (i + 1 < points.items.len and @abs(dy) < 0.01 and @abs(points.items[i + 1].y - pt.y) < 0.01) continue;
            try coords(o, "L#,#", .{ dest.x, dest.y });
        } else {
            const handle = dx * std.math.clamp(4 * @abs(dx) / @abs(dy), 0.25, 0.5);
            const c1 = project(.{ .x = prev.x + handle, .y = prev.y }, m, size, ox, oy);
            const c2 = project(.{ .x = pt.x - handle, .y = pt.y }, m, size, ox, oy);
            try coords(o, "C#,# #,# #,#", .{ c1.x, c1.y, c2.x, c2.y, dest.x, dest.y });
        }
        prev = pt;
    }
}
const Loop = struct {
    a: Point,
    b: Point,
    ux: f64,
    uy: f64,
    spread: f64,
    reach: f64,
    fn init(n: *Node, e: *Edge, vertical: bool) Loop {
        const k = f(n.loops);
        n.loops += 1;
        const along = if (vertical) n.w else n.h;
        const cross = if (vertical) n.h else n.w;
        const span = if (n.kind == .actor) @as(f64, if (vertical) 30 else 24) else if (n.kind == .ellipse) cross * 0.6 else cross - 16;
        const spread = @min(span / 2, 8 + k * 6);
        const reach = 26 + k * 8;
        var radius = along / 2;
        var center = if (vertical) n.y else n.x;
        if (n.kind == .actor) {
            if (vertical) {
                radius = 23;
                center += (60 - n.h) / 2;
            } else radius += 2;
        }
        if (n.kind == .ellipse) {
            const t = spread / (cross / 2);
            radius *= @sqrt(@max(0, 1 - t * t));
        }
        const a = if (vertical) Point{ .x = n.x + radius, .y = center - spread } else Point{ .x = center - spread, .y = n.y + radius };
        const b = if (vertical) Point{ .x = n.x + radius, .y = center + spread } else Point{ .x = center + spread, .y = n.y + radius };
        const len = @sqrt(spread * spread + reach * reach);
        e.center = if (vertical) .{ .x = a.x + reach * 0.75 + 8 + e.label.label.w / 2, .y = n.y } else .{ .x = n.x, .y = a.y + reach * 0.75 + 6 + e.label.label.h / 2 };
        return .{ .a = a, .b = b, .ux = (if (vertical) reach else spread) / len, .uy = (if (vertical) spread else reach) / len, .spread = spread, .reach = reach };
    }
    fn draw(l: Loop, o: *Writer, e: Edge, vertical: bool) !void {
        const sx = l.a.x + if (vertical) l.ux * e.start.cut() else -l.ux * e.start.cut();
        const sy = l.a.y + if (vertical) -l.uy * e.start.cut() else l.uy * e.start.cut();
        try coords(o, "M#,#C#,# #,# #,#", .{ sx, sy, l.a.x + if (vertical) l.reach else -l.spread, l.a.y + if (vertical) -l.spread else l.reach, l.b.x + if (vertical) l.reach else l.spread, l.b.y + if (vertical) l.spread else l.reach, l.b.x + l.ux * e.end.cut(), l.b.y + l.uy * e.end.cut() });
    }
};
fn drawEdge(o: *Writer, m: *Model, e: Edge, size: Point, ox: f64, oy: f64) !void {
    try o.print("<g class=\"pele-edge pele-{s}", .{@tagName(e.kind)});
    try e.style.writeNames(o);
    if (e.animation.len > 0) try o.print(" edge-animation-{s}", .{e.animation});
    try o.writeAll("\" data-id=\"");
    try svg.escape(o, e.id);
    try o.writeAll("\"");
    try e.style.write(o, false, true);
    try o.writeAll("><path d=\"");
    if (e.loop) |l| try l.draw(o, e, m.vertical) else try drawPath(o, m, e, size, ox, oy);
    try o.writeAll("\"");
    const dash: Str = switch (e.kind) {
        .note => "2 3",
        .include, .extend => "5 4",
        else => if (e.animation.len > 0) "9 5" else "",
    };
    if (dash.len > 0) try o.print(" stroke-dasharray=\"{s}\"", .{dash});
    try o.writeAll("/>");
    const color = if (e.style.stroke.len > 0) e.style.stroke else "var(--_l)";
    if (e.loop) |l| {
        try marker(o, e.start, l.a, if (m.vertical) -l.ux else l.ux, if (m.vertical) l.uy else -l.uy, color);
        try marker(o, e.end, l.b, -l.ux, -l.uy, color);
        try o.writeAll("</g>");
        return;
    }
    const dir: f64 = if (m.reverse != e.reversed) -1 else 1;
    const dx = if (m.vertical) 0 else dir;
    const dy = if (m.vertical) dir else 0;
    try marker(o, e.start, project(if (e.reversed) e.right else e.left, m, size, ox, oy), -dx, -dy, color);
    try marker(o, e.end, project(if (e.reversed) e.left else e.right, m, size, ox, oy), dx, dy, color);
    try o.writeAll("</g>");
}
fn begin(o: *Writer, m: *Model, w: f64, h: f64, style: svg.Style) !void {
    if (m.responsive and m.title.len == 0 and m.desc.len == 0) return svg.begin(o, "usecase", w, h, style);
    var buf: [2048]u8 = undefined;
    var head = Writer.fixed(&buf);
    try svg.begin(&head, "usecase", w, h, style);
    const prefix = head.buffered()[0 .. head.end - 1];
    const responsive = "max-width:100%;height:auto;";
    if (svg.presentation.responsive != null or m.responsive) try o.writeAll(prefix) else {
        const start = find(prefix, responsive) orelse return bad;
        try o.writeAll(prefix[0..start]);
        try o.writeAll(prefix[start + responsive.len ..]);
    }
    if (m.title.len > 0) try o.writeAll(" aria-labelledby=\"pele-title\"");
    if (m.desc.len > 0) try o.writeAll(" aria-describedby=\"pele-desc\"");
    try o.writeAll(">");
    if (m.title.len > 0) {
        try o.writeAll("<title id=\"pele-title\">");
        try svg.escape(o, m.title);
        try o.writeAll("</title>");
    }
    if (m.desc.len > 0) {
        try o.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(o, m.desc);
        try o.writeAll("</desc>");
    }
}
pub fn render(temp: A, source: Str, out: *Writer) !@import("root.zig").Metadata {
    var m = Model{ .a = temp };
    try m.parse(source);
    const size = try layout(&m);
    const title = try Label.init(temp, m.heading, 16, 4000, 1);
    const width = if (m.vertical) size.y else size.x;
    const inner = @max(width, title.w);
    const ox = 8 + (inner - width) / 2;
    const oy = if (title.h > 0) title.h + 20 else 8;
    const w = @ceil(inner + 16);
    const h = @ceil((if (m.vertical) size.x else size.y) + oy + 8);
    var style = svg.Style{ .title = title.h > 0 };
    var groups = false;
    var labels = false;
    for (m.nodes.items) |*n| {
        const pt = project(.{ .x = n.x, .y = n.y }, &m, size, ox, oy);
        n.x = pt.x;
        n.y = pt.y;
        if (m.vertical) std.mem.swap(f64, &n.w, &n.h);
        if (n.kind == .rect or n.kind == .json or (n.kind == .boundary and !n.package) or n.actor == .icon) style.radius = true;
        if (n.kind == .boundary) groups = true;
        if (n.kind == .json) style.heading = true;
        if (n.text.bold) style.bold = true;
    }
    for (m.edges.items) |*e| {
        if (e.from == e.to) e.loop = Loop.init(&m.nodes.items[e.from], e, m.vertical);
        if (e.label.label.w > 0) labels = true;
        if (e.label.bold) style.bold = true;
    }
    if (m.vertical) for (m.nodes.items) |*n| {
        if (n.kind == .boundary and !n.package) n.caption = try captionX(&m, n.*, ox);
    };
    try begin(out, &m, w, h, style);
    try title.draw(out, w / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    if (groups) {
        try out.writeAll("<g class=\"pele-clusters\">");
        for (m.nodes.items) |n| if (n.kind == .boundary) try drawNode(out, n);
        try out.writeAll("</g>");
    }
    if (m.edges.items.len > 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (m.edges.items) |e| try drawEdge(out, &m, e, size, ox, oy);
        try out.writeAll("</g>");
    }
    if (labels) {
        try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        for (m.edges.items) |e| {
            const l = e.label.label;
            if (l.w == 0) continue;
            const p = if (e.loop != null) e.center else project(e.center, &m, size, ox, oy);
            try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
            try svg.escape(out, e.id);
            try out.writeAll("\"><rect");
            try rect(out, p.x - l.w / 2 - 4, p.y - l.h / 2, l.w + 8, l.h);
            try out.writeAll(" rx=\"3\" fill=\"var(--_bg)\"/>");
            try e.label.draw(out, p.x, p.y, if (e.kind == .include or e.kind == .extend) " fill=\"var(--_m)\"" else "");
            try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("<g class=\"pele-nodes\">");
    for (0..4) |k| {
        for (m.nodes.items) |n| if (n.group() == k) try drawNode(out, n);
    }
    try out.writeAll("</g></svg>");
    return .{ .type = "usecase", .mermaidType = "usecase", .width = w, .height = h };
}

test "compact associations and self-links keep independent anchors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "usecase-beta\nA(\"one\")\nA -- update --> A\nA-->B", &out);
    try std.testing.expectEqualStrings("usecase", meta.type);
    try std.testing.expectEqual(264, meta.width);
    try std.testing.expectEqual(178, meta.height);
    try std.testing.expect(find(out.buffered(), "M44,114.57C36,140.57 68,140.57 62.06,121.26") != null);
    try std.testing.expect(find(out.buffered(), "M96,89L161,89") != null);
}

test "literal labels escape XML and JSON preserves numeric key order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    _ = try render(arena.allocator(),
        \\usecase-beta
        \\Read("A & B <br> \n #quot;ok#quot;")
        \\json Audit@{"9":"nine", "3":"three", "log":[{"name":"<x>"}]}
        \\Read --> Audit
    , &out);
    const body = out.buffered();
    try std.testing.expect(find(body, "A &amp; B &lt;br&gt; \\n &quot;ok&quot;") != null);
    const first = find(body, ">nine</text>") orelse return error.MissingValue;
    const next = find(body, ">three</text>") orelse return error.MissingValue;
    try std.testing.expect(first < next);
    try std.testing.expect(find(body, ">log[0].name</text>") != null);
    try std.testing.expect(find(body, ">&lt;x&gt;</text>") != null);
}

test "vertical system boundary moves caption around the entry port" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    _ = try render(arena.allocator(), "usecase-beta\ndirection TB\nactor Bob\nsystemBoundary Foo\nA\nend\nBob --> A", &out);
    try std.testing.expect(find(out.buffered(), "x=\"91.78\" y=\"195.6\" text-anchor=\"middle\">Foo") != null);
    try std.testing.expect(find(out.buffered(), "M72,100L72,223") != null);
}

test "reject incomplete or invalid use cases and excessive expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    var many: std.ArrayList(u8) = .empty;
    for (0..513) |_| try many.appendSlice(arena.allocator(), "A --> B\n");
    for ([_]Str{ "end", "systemBoundary Foo\nA", "systemBoundary B\nA --> B\nend", "json X@{\"key\":", "actor Bad(\"open", "actor Staff\nStaff ..> : include Login", "A -->", "A --------------------> B", many.items }) |body| {
        const input = try fmt(arena.allocator(), "usecase-beta\n{s}", .{body});
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), input, &out));
    }
}
