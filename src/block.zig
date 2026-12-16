const std = @import("std");
const svg = @import("svg.zig");
const Label = @import("modeling_label.zig");
const common = @import("chart_common.zig");
const trim = common.trim;
const eq = common.eq;
const f = common.f;
const coords = svg.coords;
const Str = []const u8;
const W = std.Io.Writer;
const Allocator = std.mem.Allocator;
const bad = error.UnsupportedSyntax;
const Shape = enum { cluster, space, rect, rounded, stadium, @"fr-rect", cyl, circle, @"dbl-circ", diam, hex, odd, @"lean-r", @"lean-l", @"trap-b", @"trap-t", @"block-arrow" };
const Cell = struct {
    id: Str = "",
    text: Str = "",
    shape: Shape = .rect,
    mask: u8 = 0,
    children: std.ArrayList(*Cell) = .empty,
    columns: usize = 0,
    span: usize = 1,
    row: usize = 0,
    col: usize = 0,
    cols: usize = 0,
    heights: []f64 = &.{},
    head: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    nw: f64 = 0,
    nh: f64 = 0,
    dx: f64 = 0,
    dy: f64 = 0,
    label: Label = .{},
    classes: std.ArrayList(Str) = .empty,
    parent: ?*Cell = null,
    depth: usize = 0,
    gaps: std.ArrayList(Extra) = .empty,
    attrs: Str = "",
    line: Str = "",
    label_attrs: Str = "",
    has_fill: bool = false,

    fn radius(c: *const Cell) bool {
        return c.shape == .cluster or c.shape == .rect or c.shape == .@"fr-rect";
    }
    fn fixed(c: *const Cell) bool {
        return c.shape == .circle or c.shape == .@"dbl-circ" or c.shape == .diam;
    }
};
const Rules = std.StringHashMapUnmanaged(Str);
const Graph = struct {
    a: Allocator,
    root: Cell = .{ .shape = .cluster },
    ids: std.StringHashMapUnmanaged(*Cell) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    defs: Rules = .empty,
    styles: Rules = .empty,
    classes: std.StringHashMapUnmanaged(std.ArrayList(Str)) = .empty,
    generated: usize = 0,
    count: usize = 0,
    fn add(g: *Graph, parent: *Cell, value: Cell) !*Cell {
        if (g.count >= 16384) return bad;
        g.count += 1;
        const c = try g.a.create(Cell);
        c.* = value;
        c.parent = parent;
        c.depth = parent.depth + 1;
        try parent.children.append(g.a, c);
        if (c.id.len > 0) try g.ids.put(g.a, c.id, c);
        return c;
    }
    fn node(g: *Graph, parent: *Cell, s: *Str, cluster: bool) !*Cell {
        const id = try nodeId(s);
        var v = Cell{ .id = id, .text = if (cluster) "" else id };
        const openers = [_]Str{ "(((", "((", "([", "[[", "[(", "{{", "[/", "[\\", "<[", "(", "[", "{", ">" };
        const closers = [_]Str{ ")))", "))", "])", "]]", ")]", "}}", "/]", "\\]", "]>", ")", "]", "}", "]" };
        const shapes = [_]Shape{ .@"dbl-circ", .circle, .stadium, .@"fr-rect", .cyl, .hex, .@"lean-r", .@"lean-l", .@"block-arrow", .rounded, .rect, .diam, .odd };
        var explicit = false;
        for (openers, closers, shapes) |op, cl, shape| {
            if (!take(s, op)) continue;
            explicit = true;
            v.shape = shape;
            const text = try quoted(g.a, s);
            if (text.len > 0) v.text = text;
            if (!take(s, cl)) {
                if (shape == .@"lean-r" and take(s, "\\]")) v.shape = .@"trap-b" else if (shape == .@"lean-l" and take(s, "/]")) v.shape = .@"trap-t" else return bad;
            }
            if (shape == .@"block-arrow") {
                if (!take(s, "(")) return bad;
                const end = std.mem.findScalar(u8, s.*, ')') orelse return bad;
                var dirs = std.mem.tokenizeAny(u8, s.*[0..end], ", \t");
                while (dirs.next()) |d| v.mask |= if (eq(d, "right")) @as(u8, 1) else if (eq(d, "left")) @as(u8, 2) else if (eq(d, "up")) @as(u8, 4) else if (eq(d, "down")) @as(u8, 8) else if (eq(d, "x")) @as(u8, 3) else if (eq(d, "y")) @as(u8, 12) else return bad;
                if (v.mask == 0) return bad;
                s.* = s.*[end + 1 ..];
            }
            break;
        }
        if (take(s, ":")) v.span = @min(1000, try countValue(s));
        if (g.ids.get(id)) |old| {
            if (cluster or (explicit and old.shape == .cluster)) return bad;
            if (explicit) {
                old.shape = v.shape;
                if (!eq(id, v.text)) old.text = v.text;
            }
            return old;
        }
        if (cluster) v.shape = .cluster;
        return g.add(parent, v);
    }
    fn parse(g: *Graph, in: *common.Input) !void {
        var stack: [129]*Cell = undefined;
        stack[0] = &g.root;
        var depth: usize = 0;
        while (in.line()) |raw| {
            var s = trim(raw);
            if (std.mem.startsWith(u8, s, "%%")) continue;
            if (std.mem.count(u8, s, "\"") % 2 != 0) {
                var lines = W.Allocating.init(g.a);
                try lines.writer.writeAll(raw);
                while (in.line()) |next| {
                    try lines.writer.writeByte('\n');
                    try lines.writer.writeAll(next);
                    if (std.mem.count(u8, next, "\"") % 2 != 0) break;
                } else return bad;
                s = trim(lines.written());
            }
            while (s.len > 0) {
                const parent = stack[depth];
                if (take(&s, "%%")) break;
                if (keyword(&s, "columns")) {
                    parent.columns = if (keyword(&s, "auto")) 0 else try countValue(&s);
                } else if (keyword(&s, "space")) {
                    const n = if (take(&s, ":")) try countValue(&s) else 1;
                    if (n > 16384 - g.count) return bad;
                    g.generated += 1;
                    for (0..n) |_| _ = try g.add(parent, .{ .shape = .space });
                } else if (keyword(&s, "block")) {
                    if (depth == 128) return bad;
                    depth += 1;
                    stack[depth] = if (take(&s, ":")) try g.node(parent, &s, true) else try g.add(parent, .{ .shape = .cluster });
                } else if (keyword(&s, "end")) {
                    if (depth == 0 or parent.children.items.len == 0) return bad;
                    g.generated += 1;
                    if (parent.id.len == 0) parent.id = try std.fmt.allocPrint(g.a, "id-{d}", .{g.generated});
                    depth -= 1;
                } else if (keyword(&s, "classDef")) {
                    const name = try identifier(&s);
                    if (s.len > 4096) return bad;
                    try g.defs.put(g.a, name, trim(s));
                    break;
                } else if (keyword(&s, "style")) {
                    const name = try identifier(&s);
                    try g.styles.put(g.a, name, trim(s));
                    break;
                } else if (keyword(&s, "class")) {
                    var names: std.ArrayList(Str) = .empty;
                    while (true) {
                        try names.append(g.a, try identifier(&s));
                        s = trim(s);
                        if (!take(&s, ",")) break;
                        s = trim(s);
                    }
                    const class = try identifier(&s);
                    if (class.len > 128) return bad;
                    for (names.items) |name| {
                        const entry = try g.classes.getOrPut(g.a, name);
                        if (!entry.found_existing) entry.value_ptr.* = .empty;
                        try entry.value_ptr.append(g.a, class);
                    }
                } else if (!take(&s, ";")) {
                    var from = try g.node(parent, &s, false);
                    while (true) {
                        s = trim(s);
                        var label: Label = .{};
                        if (std.mem.startsWith(u8, s, "--") or std.mem.startsWith(u8, s, "==") or std.mem.startsWith(u8, s, "-.")) {
                            var rest = trim(s[2..]);
                            if (std.mem.startsWith(u8, rest, "\"")) {
                                label = try Label.init(g.a, try quoted(g.a, &rest), 14, 200, 0);
                                s = trim(rest);
                            }
                        }
                        const link = linkToken(&s) orelse {
                            if (label.h > 0) return bad;
                            break;
                        };
                        s = trim(s);
                        const to = try g.node(parent, &s, false);
                        if (g.edges.items.len >= 2048) return bad;
                        try g.edges.append(g.a, .{ .src = from, .dst = to, .label = label, .link = link });
                        from = to;
                    }
                }
                s = trim(s);
            }
        }
        if (depth != 0 or g.count == 0) return bad;
    }
};
fn take(s: *Str, p: Str) bool {
    if (!std.mem.startsWith(u8, s.*, p)) return false;
    s.* = s.*[p.len..];
    return true;
}
fn keyword(s: *Str, p: Str) bool {
    if (s.len > p.len and std.mem.findScalar(u8, " \t:;", s.*[p.len]) == null) return false;
    if (!take(s, p)) return false;
    s.* = trim(s.*);
    return true;
}
fn nodeId(s: *Str) !Str {
    const n = std.mem.findAny(u8, s.*, " \t\n\r()[]{}<>-:=;\"") orelse s.len;
    if (n == 0 or n > 1024) return bad;
    const id = s.*[0..n];
    s.* = s.*[n..];
    return id;
}
fn identifier(s: *Str) !Str {
    var n: usize = 0;
    for (s.*) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-' and ch < 128) break;
        n += 1;
    }
    if (n == 0 or n > 1024) return bad;
    const result = s.*[0..n];
    s.* = s.*[n..];
    return result;
}
fn countValue(s: *Str) !usize {
    var n: usize = 0;
    while (n < s.len and std.ascii.isDigit(s.*[n])) n += 1;
    const v = std.fmt.parseInt(usize, s.*[0..n], 10) catch return bad;
    if (v == 0 or v > 100000) return bad;
    s.* = s.*[n..];
    return v;
}
fn quoted(a: Allocator, s: *Str) !Str {
    if (!take(s, "\"")) return bad;
    const end = std.mem.findScalar(u8, s.*, '"') orelse return bad;
    var text = s.*[0..end];
    s.* = s.*[end + 1 ..];
    for ([_]Str{ "&nbsp;", "&lt;", "&gt;", "&quot;", "&amp;" }, [_]Str{ "\u{a0}", "<", ">", "\"", "&" }) |key, value| {
        if (std.mem.find(u8, text, key) != null) text = try std.mem.replaceOwned(u8, a, text, key, value);
    }
    return text;
}
fn linkToken(s: *Str) ?Str {
    const orig = s.*;
    var rest = orig;
    _ = take(&rest, "<");
    if (rest.len == 0) return null;
    const ch = rest[0];
    if (ch == '.' or std.mem.startsWith(u8, rest, "-.")) {
        _ = take(&rest, "-");
        while (take(&rest, ".")) {}
        if (!take(&rest, "-")) return null;
        _ = take(&rest, ">") or take(&rest, "x") or take(&rest, "o");
    } else {
        if (ch != '-' and ch != '=') return null;
        var len: usize = 0;
        while (len < rest.len and rest[len] == ch) len += 1;
        if (len < 2) return null;
        rest = rest[len..];
        if (!(take(&rest, ">") or take(&rest, "x") or take(&rest, "o")) and len < 3) return null;
    }
    s.* = rest;
    return orig[0 .. orig.len - rest.len];
}

fn ink(fill: Str) !Str {
    const light = " fill=\"var(--pele-fg-on-light,#1f1f1f)\"";
    const dark = " fill=\"var(--pele-fg-on-dark,#fff)\"";
    if (fill.len == 0 or eq(fill, "none") or eq(fill, "transparent")) return "";
    if (fill[0] != '#') {
        for ([_]Str{ "black", "green", "blue", "purple", "navy", "teal", "indigo", "maroon", "brown", "darkgreen", "darkred", "darkblue", "olive" }) |color| if (std.ascii.eqlIgnoreCase(fill, color)) return dark;
        return light;
    }
    if (fill.len != 4 and fill.len != 7) return bad;
    const len = (fill.len - 1) / 3;
    var lum: f64 = 0;
    for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
        const v = std.fmt.parseInt(u8, fill[1 + i * len ..][0..len], 16) catch return bad;
        const channel = f(v) / @as(f64, if (len == 1) 15 else 255);
        lum += weight * if (channel <= 0.04045) channel / 12.92 else std.math.pow(f64, (channel + 0.055) / 1.055, 2.4);
    }
    return if (lum > @sqrt(1.05 * (std.math.pow(f64, (31.0 / 255.0 + 0.055) / 1.055, 2.4) + 0.05)) - 0.05) light else dark;
}
const Style = struct {
    const keys = [_]Str{ "fill", "stroke", "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-linecap", "stroke-linejoin", "stroke-opacity", "fill-opacity", "opacity", "color", "font-size", "font-weight", "font-style", "font-family" };
    const Prop = struct { key: Str, value: Str };
    props: [keys.len]Prop = undefined,
    n: usize = 0,
    fn apply(st: *Style, s: Str) !void {
        var parts = std.mem.tokenizeAny(u8, s, ",;");
        while (parts.next()) |part| {
            const at = std.mem.findScalar(u8, part, ':') orelse continue;
            const k = trim(part[0..at]);
            var val = trim(part[at + 1 ..]);
            if (std.mem.endsWith(u8, val, "!important")) val = trim(val[0 .. val.len - 10]);
            if (val.len == 0) continue;
            if (val.len > 128) return bad;
            for (val) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, "#.% -_", ch) == null) return bad;
            for (keys) |key| {
                if (!std.ascii.eqlIgnoreCase(key, k)) continue;
                for (st.props[0..st.n]) |*p| {
                    if (eq(key, p.key)) {
                        p.value = val;
                        break;
                    }
                } else {
                    st.props[st.n] = .{ .key = key, .value = val };
                    st.n += 1;
                }
                break;
            }
        }
    }
};
fn prepare(g: *Graph, c: *Cell) !void {
    if (c.shape == .space) return;
    var st = Style{};
    c.classes = g.classes.get(c.id) orelse .empty;
    if (c.classes.items.len > 32) return bad;
    if (c.classes.items.len == 0) try st.apply(g.defs.get("default") orelse "");
    for (c.classes.items) |name| try st.apply(g.defs.get(name) orelse "");
    try st.apply(g.styles.get(c.id) orelse "");
    var shape = W.Allocating.init(g.a);
    var line = W.Allocating.init(g.a);
    var text = W.Allocating.init(g.a);
    if (c.radius()) try shape.writer.writeAll("rx:var(--_r)");
    var flags: u8 = 0;
    var size: f64 = 16;
    var fill: Str = "";
    var colored = false;
    for (st.props[0..st.n]) |p| {
        const k = p.key;
        const v = p.value;
        if (eq(k, "color") or std.mem.startsWith(u8, k, "font-")) {
            try text.writer.print("{s}:{s};", .{ if (eq(k, "color")) "fill" else k, v });
            if (eq(k, "color")) colored = true;
            if (eq(k, "font-weight") and (eq(v, "bold") or eq(v, "bolder") or (std.fmt.parseInt(u16, v, 10) catch 0) >= 600)) flags |= 1;
            if (eq(k, "font-style") and eq(v, "italic")) flags |= 2;
            if (eq(k, "font-size")) {
                size = try common.number(std.mem.trimEnd(u8, v, "px"));
                if (!(size > 0 and size <= 200)) return bad;
            }
        } else {
            if (c.radius() and shape.written().len == "rx:var(--_r)".len) try shape.writer.writeByte(';');
            try shape.writer.print("{s}:{s};", .{ k, v });
            if (eq(k, "fill")) fill = v else if (!eq(k, "fill-opacity")) try line.writer.print("{s}:{s};", .{ k, v });
        }
    }
    c.has_fill = fill.len != 0;
    if (shape.written().len != 0) c.attrs = try std.fmt.allocPrint(g.a, " style=\"{s}\"", .{shape.written()});
    if (line.written().len != 0) c.line = try std.fmt.allocPrint(g.a, " style=\"{s}\"", .{line.written()});
    const cluster = c.shape == .cluster;
    var attrs = W.Allocating.init(g.a);
    try attrs.writer.writeAll(if (cluster) " class=\"pele-cluster-label\"" else " class=\"pele-label\"");
    const contrast: Str = if (colored) "" else try ink(fill);
    try attrs.writer.writeAll(if (cluster and contrast.len == 0) " fill=\"var(--_m)\"" else contrast);
    if (text.written().len != 0) try attrs.writer.print(" style=\"{s}\"", .{text.written()});
    if (flags & 1 != 0) try attrs.writer.writeAll(" font-weight=\"var(--_w)\"");
    if (flags & 2 != 0) try attrs.writer.writeAll(" font-style=\"italic\"");
    c.label_attrs = attrs.written();
    const blank = trim(c.text).len == 0 and c.text.len > 0;
    c.label = if (blank) .{ .lines = &.{""}, .h = @round(size * 1.5), .size = size } else try Label.init(g.a, trim(c.text), size, if (cluster) 4000 else 200, flags);
}
fn bit(mask: u8, flag: u8) f64 {
    return if (mask & flag == 0) 0 else 1;
}
fn natural(c: *Cell) void {
    const tw = c.label.w;
    const th = c.label.h;
    const h = th + 24;
    c.nh = h;
    switch (c.shape) {
        .space => c.nh = 0,
        .cluster => unreachable,
        .rect, .rounded => c.nw = @max(48, tw + 36),
        .stadium => c.nw = tw + h / 2 + 28,
        .@"fr-rect" => c.nw = tw + 52,
        .cyl => {
            c.nw = @max(56, tw + 36);
            c.nh = h + 2 * std.math.clamp(c.nw / 14, 8, 12);
        },
        .circle, .@"dbl-circ" => {
            c.nw = @max(@sqrt(tw * tw + th * th) + 16, 44) + @as(f64, if (c.shape == .circle) 0 else 10);
            c.nh = c.nw;
        },
        .diam => {
            c.nw = tw + 16 + 1.6 * (th + 8);
            c.nh = (tw + 16) / 1.6 + th + 8;
        },
        .hex, .@"lean-r", .@"lean-l", .@"trap-b", .@"trap-t" => c.nw = tw + 36 + h / 2,
        .odd => c.nw = tw + 36 + h / 4,
        .@"block-arrow" => {
            const m = c.mask;
            const l = bit(m, 2);
            const r = bit(m, 1);
            const u = bit(m, 4);
            const d = bit(m, 8);
            const blank = std.mem.trim(u8, c.text, " \t\xc2\xa0").len == 0;
            const w0 = if (blank) 0 else tw;
            const h0 = if (blank) 0 else th;
            if (m & 12 == 0) {
                c.nh = @max(h0 + 8, 14) + 14;
                const depth = @min(20, c.nh / 2);
                c.nw = @max(w0 + 12, 16) + depth * (l + r);
                c.dx = (l - r) * depth / 2;
            } else if (m & 3 == 0) {
                c.nw = w0 + 30;
                const depth = @min(20, c.nw / 2);
                c.nh = @max(h0 + 8, 16) + depth * (u + d);
                c.dy = (u - d) * depth / 2;
            } else {
                c.nw = @max(w0 + 16, 24) + 12 * (l + r);
                c.nh = @max(h0 + 8, 24) + 12 * (u + d);
                c.dx = (l - r) * 6;
                c.dy = (u - d) * 6;
            }
        },
    }
}
fn measure(a: Allocator, c: *Cell, gap: f64, inset: f64) !void {
    if (c.shape != .cluster) return natural(c);
    c.head = if (c.label.h > 0) c.label.h + 4 else 0;
    const heights = try a.alloc(f64, c.children.items.len);
    @memset(heights, 0);
    var pos: usize = 0;
    var rows: usize = 0;
    var cw: f64 = 0;
    var tallest: f64 = 0;
    for (c.children.items) |v| {
        v.col = if (c.columns == 0) pos else pos % c.columns;
        v.row = if (c.columns == 0) 0 else pos / c.columns;
        if (c.columns != 0) v.span = @min(v.span, c.columns - v.col);
        pos += v.span;
        c.cols = @max(c.cols, v.col + v.span);
        rows = v.row + 1;
        const rh = &heights[v.row];
        if (v.shape != .cluster) rh.* = -1 else if (rh.* >= 0) rh.* = @max(rh.*, v.nh);
        if (v.shape == .space) continue;
        cw = @max(cw, (v.nw - gap * f(v.span - 1)) / f(v.span));
        tallest = @max(tallest, v.nh);
    }
    c.heights = heights[0..rows];
    c.nh = f(rows - 1) * gap + extra(c, true, rows);
    for (c.heights) |*rh| {
        if (rh.* < 0) rh.* = tallest;
        c.nh += rh.*;
    }
    c.nh += 2 * inset + c.head;
    c.nw = @max(c.label.w, f(c.cols) * cw + f(c.cols - 1) * gap + extra(c, false, c.cols)) + 2 * inset;
}
fn place(c: *Cell, gap: f64, inset: f64) void {
    if (c.shape != .cluster) {
        if (c.fixed() or (c.shape == .@"block-arrow" and c.span == 1)) c.w = c.nw;
        switch (c.shape) {
            .rect, .rounded, .@"fr-rect", .cyl, .space => {},
            else => c.h = c.nh,
        }
        if (c.shape == .cyl) c.dy = std.math.clamp(c.w / 14, 6, 12) / 2;
        return;
    }
    const cw = (c.w - 2 * inset - f(c.cols - 1) * gap - extra(c, false, c.cols)) / f(c.cols);
    const room = c.h - 2 * inset - c.head - f(c.heights.len - 1) * gap - extra(c, true, c.heights.len);
    var need: f64 = 0;
    for (c.heights) |rh| need += rh;
    const scale = if (need > 0) room / need else 0;
    const share = if (need > 0) 0 else room / f(c.heights.len);
    var y = c.y - c.h / 2 + inset + c.head;
    var row: usize = 0;
    for (c.children.items) |v| {
        if (row != v.row) {
            y += c.heights[row] * scale + share + gap + extra(c, true, v.row) - extra(c, true, row);
            row = v.row;
        }
        const before = extra(c, false, v.col);
        v.w = cw * f(v.span) + gap * f(v.span - 1) + extra(c, false, v.col + v.span - 1) - before;
        v.h = c.heights[row] * scale + share;
        v.x = c.x - c.w / 2 + inset + f(v.col) * (cw + gap) + before + v.w / 2;
        v.y = y + v.h / 2;
    }
}

const paint = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const outline = " fill=\"none\" stroke=\"var(--_b)\"";
fn arrow(out: *W, m: u8, x: f64, y: f64) !void {
    if (m & 12 == 0) {
        const depth = @min(20, y);
        const s = y - 7;
        const a = -x + depth * bit(m, 2);
        const b = x - depth * bit(m, 1);
        try coords(out, "#,# #,#", .{ a, -s, b, -s });
        if (m & 1 != 0) try coords(out, " #,# #,0 #,#", .{ b, -y, x, b, y });
        try coords(out, " #,# #,#", .{ b, s, a, s });
        if (m & 2 != 0) try coords(out, " #,# #,0 #,#", .{ a, y, -x, a, -y });
    } else if (m & 3 == 0) {
        const depth = @min(20, x);
        const s = x - 7;
        const a = -y + depth * bit(m, 4);
        const b = y - depth * bit(m, 8);
        try coords(out, "#,# #,#", .{ s, a, s, b });
        if (m & 8 != 0) try coords(out, " #,# 0,# #,#", .{ x, b, y, -x, b });
        try coords(out, " #,# #,#", .{ -s, b, -s, a });
        if (m & 4 != 0) try coords(out, " #,# 0,# #,#", .{ -x, a, -y, x, a });
    } else {
        const l = -x + 12 * bit(m, 2);
        const r = x - 12 * bit(m, 1);
        const t = -y + 12 * bit(m, 4);
        const b = y - 12 * bit(m, 8);
        const cx = (l + r) / 2;
        const cy = (t + b) / 2;
        const kx = @min(10, (r - l) / 2);
        const ky = @min(10, (b - t) / 2);
        try coords(out, "#,#", .{ l, t });
        if (m & 4 != 0) try coords(out, " #,# #,# #,#", .{ cx - kx, t, cx, -y, cx + kx, t });
        try coords(out, " #,#", .{ r, t });
        if (m & 1 != 0) try coords(out, " #,# #,# #,#", .{ r, cy - ky, x, cy, r, cy + ky });
        try coords(out, " #,#", .{ r, b });
        if (m & 8 != 0) try coords(out, " #,# #,# #,#", .{ cx + kx, b, cx, y, cx - kx, b });
        try coords(out, " #,#", .{ l, b });
        if (m & 2 != 0) try coords(out, " #,# #,# #,#", .{ l, cy + ky, -x, cy, l, cy - ky });
    }
    try out.writeAll("\" stroke-linejoin=\"round");
}
fn drawShape(out: *W, c: *Cell) !void {
    const x = c.w / 2;
    const y = c.h / 2;
    const k = x - y / 2;
    switch (c.shape) {
        .space, .cluster => unreachable,
        .rect, .rounded, .stadium, .@"fr-rect" => {
            try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -x, -y, c.w, c.h });
            if (!c.radius()) try coords(out, " rx=\"#\"", .{if (c.shape == .stadium) y else @min(12, y)});
        },
        .circle, .@"dbl-circ" => try coords(out, "<circle r=\"#\"", .{x}),
        .cyl => {
            const ry = 2 * c.dy;
            const b = y - ry;
            try coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#V#A#,# 0 0 1 #,#Z\"", .{ -x, -b, x, ry, x, -b, b, x, ry, -x, b });
        },
        else => {
            try out.writeAll("<polygon points=\"");
            switch (c.shape) {
                .diam => try coords(out, "0,# #,0 0,# #,0", .{ -y, x, y, -x }),
                .hex => try coords(out, "#,# #,# #,0 #,# #,# #,0", .{ -k, -y, k, -y, x, k, y, -k, y, -x }),
                .odd => try coords(out, "#,# #,# #,# #,# #,0", .{ -x, -y, x, -y, x, y, -x, y, -k }),
                .@"lean-r" => try coords(out, "#,# #,# #,# #,#", .{ -k, -y, x, -y, k, y, -x, y }),
                .@"lean-l" => try coords(out, "#,# #,# #,# #,#", .{ -x, -y, k, -y, x, y, -k, y }),
                .@"trap-b" => try coords(out, "#,# #,# #,# #,#", .{ -k, -y, k, -y, x, y, -x, y }),
                .@"trap-t" => try coords(out, "#,# #,# #,# #,#", .{ -x, -y, x, -y, k, y, -k, y }),
                .@"block-arrow" => try arrow(out, c.mask, x, y),
                else => unreachable,
            }
            try out.writeByte('"');
        },
    }
    try out.print(paint ++ "{s}/>", .{c.attrs});
    switch (c.shape) {
        .@"dbl-circ" => try coords(out, "<circle r=\"#\"", .{x - 5}),
        .@"fr-rect" => try coords(out, "<path d=\"M#,#V#M#,#V#\"", .{ 8 - x, -y, y, x - 8, -y, y }),
        .cyl => {
            const ry = 2 * c.dy;
            const t = ry - y;
            try coords(out, "<path d=\"M#,#A#,# 0 0 0 #,#\"", .{ -x, t, x, ry, x, t });
        },
        else => return,
    }
    try out.print(outline ++ "{s}/>", .{c.line});
}
fn drawCell(out: *W, c: *Cell, gap: f64) !void {
    const cluster = c.shape == .cluster;
    if (cluster) try out.writeAll("<g class=\"pele-cluster") else try out.print("<g class=\"pele-node pele-shape-{s}", .{@tagName(c.shape)});
    for (c.classes.items) |cl| {
        try out.writeByte(' ');
        try svg.escape(out, cl);
    }
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, c.id);
    if (cluster) {
        const top = c.y - c.h / 2;
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\"", .{ c.x - c.w / 2, top, c.w, c.h });
        if (!c.has_fill) try out.writeAll(" fill-opacity=\"0.5\"");
        try out.print(" stroke=\"var(--_b)\"{s}/>", .{c.attrs});
        try c.label.draw(out, c.x, top + (c.head + gap) / 2 + 2, c.label_attrs);
    } else {
        try coords(out, "\" transform=\"translate(#,#)\">", .{ c.x, c.y });
        try drawShape(out, c);
        try c.label.draw(out, c.dx, c.dy, c.label_attrs);
    }
    try out.writeAll("</g>");
}

const Point = struct {
    x: f64,
    y: f64,
    fn add(p: Point, d: Point, k: f64) Point {
        return .{ .x = p.x + d.x * k, .y = p.y + d.y * k };
    }
    fn sub(p: Point, q: Point) Point {
        return .{ .x = p.x - q.x, .y = p.y - q.y };
    }
    fn len(p: Point) f64 {
        return @sqrt(p.x * p.x + p.y * p.y);
    }
    fn unit(p: Point) Point {
        const n = p.len();
        return if (n == 0) p else .{ .x = p.x / n, .y = p.y / n };
    }
    fn move(p: Point, offset: Point) Point {
        return p.add(offset, 1);
    }
};
fn center(c: *Cell) Point {
    return .{ .x = c.x, .y = c.y };
}
fn reach(c: *Cell, vertical: bool, at: f64, dir: f64) Point {
    const size = if (vertical) c.h / 2 else c.w / 2;
    const delta = @abs(at - if (vertical) c.x else c.y);
    var r = size;
    switch (c.shape) {
        .circle, .@"dbl-circ" => r = @sqrt(@max(0, size * size - delta * delta)),
        .diam => r *= @max(0, 1 - delta / if (vertical) (c.w / 2) else (c.h / 2)),
        .odd => if (!vertical and dir < 0) {
            r -= c.h / 4;
        },
        .@"lean-r", .@"lean-l", .@"trap-b", .@"trap-t" => if (!vertical) {
            r -= c.h / 8;
        },
        .@"block-arrow" => if ((vertical and c.mask & 12 == 0) or (!vertical and c.mask & 3 == 0)) {
            r -= 7;
        },
        else => {},
    }
    return if (vertical) .{ .x = at, .y = c.y + dir * r } else .{ .x = c.x + dir * r, .y = at };
}
fn border(c: *Cell, t: *Cell) Point {
    const d = center(t).sub(center(c));
    const x = @abs(d.x) / (c.w / 2);
    const y = @abs(d.y) / (c.h / 2);
    const factor = switch (c.shape) {
        .circle, .@"dbl-circ" => c.w / 2 / d.len(),
        .diam => 1 / (x + y),
        else => 1 / @max(x, y),
    };
    return center(c).add(d, factor);
}
fn crosses(a: Point, b: Point, c: *Cell) bool {
    const hw = c.w / 2 - 1;
    const hh = c.h / 2 - 1;
    if (@max(a.x, b.x) < c.x - hw or @min(a.x, b.x) > c.x + hw or @max(a.y, b.y) < c.y - hh or @min(a.y, b.y) > c.y + hh) return false;
    const d = b.sub(a);
    return @abs(d.x * (c.y - a.y) - d.y * (c.x - a.x)) <= @abs(d.x) * hh + @abs(d.y) * hw;
}
const Route = struct {
    start: Point,
    end: Point,
    bend: ?Point = null,
    fn hits(path: Route, e: *Edge, cells: []const *Cell) usize {
        var n: usize = 0;
        for (cells) |c| {
            if (e.skip(c)) continue;
            if (crosses(path.start, path.bend orelse path.end, c) or (path.bend != null and crosses(path.bend.?, path.end, c))) n += 1;
        }
        return n;
    }
};
fn route(e: *Edge, shift: f64, cells: []const *Cell) Route {
    const a = e.src;
    const b = e.dst;
    const l = @max(a.x - a.w / 2, b.x - b.w / 2);
    const r = @min(a.x + a.w / 2, b.x + b.w / 2);
    const t = @max(a.y - a.h / 2, b.y - b.h / 2);
    const bottom = @min(a.y + a.h / 2, b.y + b.h / 2);
    const right: f64 = if (b.x > a.x) 1 else -1;
    const down: f64 = if (b.y > a.y) 1 else -1;
    if (r - l > 6 and bottom - t > 6) {
        const i = if (a.w * a.h <= b.w * b.h) a else b;
        const o = if (i == a) b else a;
        const gaps = [_]f64{ o.y + o.h / 2 - (i.y + i.h / 2), i.y - i.h / 2 - (o.y - o.h / 2), o.x + o.w / 2 - (i.x + i.w / 2), i.x - i.w / 2 - (o.x - o.w / 2) };
        var side: usize = 0;
        for (gaps, 0..) |g, j| if (g < gaps[side]) {
            side = j;
        };
        const dir: f64 = if (side % 2 == 0) 1 else -1;
        const p = reach(i, side < 2, if (side < 2) i.x else i.y, dir);
        const q = reach(o, side < 2, if (side < 2) i.x else i.y, dir);
        return if (i == a) .{ .start = p, .end = q } else .{ .start = q, .end = p };
    }
    if (r - l > 6 or bottom - t > 6) {
        const vertical = r - l > 6;
        const lo = if (vertical) l else t;
        const hi = if (vertical) r else bottom;
        const margin = @min(6, (hi - lo) / 2);
        const at = @min(@max((lo + hi) / 2 + shift, lo + margin), hi - margin);
        const dir = if (vertical) down else right;
        return .{ .start = reach(a, vertical, at, dir), .end = reach(b, vertical, at, -dir) };
    }
    const across = Route{ .start = reach(a, false, a.y, right), .bend = .{ .x = b.x, .y = a.y }, .end = reach(b, true, b.x, -down) };
    const along = Route{ .start = reach(a, true, a.x, down), .bend = .{ .x = a.x, .y = b.y }, .end = reach(b, false, b.y, -right) };
    const wide = @abs(b.x - a.x) >= @abs(b.y - a.y);
    var best = if (wide) across else along;
    var score = best.hits(e, cells);
    if (score == 0) return best;
    const other = if (wide) along else across;
    const count = other.hits(e, cells);
    if (count < score) {
        best = other;
        score = count;
    }
    if (score == 0) return best;
    const direct = Route{ .start = border(a, b), .end = border(b, a) };
    return if (direct.hits(e, cells) < score) direct else best;
}
const Loop = struct {
    p: Point,
    r: f64,
    from: f64,
    to: f64,
    fn point(loop: Loop, angle: f64) Point {
        return loop.p.add(.{ .x = @cos(angle), .y = @sin(angle) }, loop.r);
    }
    fn init(c: *Cell, index: usize) Loop {
        const w = c.w / 2;
        const h = c.h / 2;
        const r = @max(1, @min(10 + 5 * f(index), w, h));
        const pi = std.math.pi;
        if (c.shape == .diam) {
            const slope = std.math.atan2(h, w);
            return .{ .p = .{ .x = c.x + w / 2, .y = c.y - h / 2 }, .r = r, .from = slope + pi, .to = slope };
        }
        if (c.shape == .circle or c.shape == .@"dbl-circ") {
            const k = w * @sqrt(0.5);
            const half = 2 * std.math.asin(@min(1, r / (2 * w)));
            const a = pi / 4.0 + half;
            const b = pi / 4.0 - half;
            return .{ .p = .{ .x = c.x + k, .y = c.y - k }, .r = r, .from = std.math.atan2(k - w * @sin(a), w * @cos(a) - k), .to = std.math.atan2(k - w * @sin(b), w * @cos(b) - k) };
        }
        return .{ .p = .{ .x = c.x + w, .y = c.y - h }, .r = r, .from = pi, .to = pi / 2.0 };
    }
};
const Bounds = struct {
    l: f64 = 0,
    t: f64 = 0,
    r: f64,
    b: f64,
    fn grow(b: *Bounds, p: Point, w: f64, h: f64) void {
        b.l = @min(b.l, p.x - w / 2);
        b.r = @max(b.r, p.x + w / 2);
        b.t = @min(b.t, p.y - h / 2);
        b.b = @max(b.b, p.y + h / 2);
    }
};
const Edge = struct {
    src: *Cell,
    dst: *Cell,
    label: Label,
    link: Str,
    id: Str = "",
    path: Route = undefined,
    loop: ?Loop = null,
    at: Point = undefined,
    leg: Route = undefined,
    grouped: bool = false,
    pending: Point = undefined,
    fn skip(e: *const Edge, c: *Cell) bool {
        return c.shape == .cluster or c.shape == .space or c == e.src or c == e.dst;
    }
    fn layout(e: *Edge, a: Allocator, edges: []Edge, cells: []const *Cell, bounds: *Bounds) !void {
        var total: usize = 0;
        var seen: usize = 0;
        var serial: usize = 0;
        var labelled = false;
        var before = true;
        for (edges) |*other| {
            if (other == e) before = false;
            const same = other.src == e.src and other.dst == e.dst;
            if (!same and !(other.src == e.dst and other.dst == e.src)) continue;
            if (before) {
                seen += 1;
                if (same) serial += 1;
            }
            total += 1;
            labelled = labelled or other.label.w > 0;
        }
        if (e.id.len == 0) e.id = try std.fmt.allocPrint(a, "{d}-{s}-{s}", .{ serial + 1, e.src.id, e.dst.id });
        if (e.src == e.dst) {
            const loop = Loop.init(e.src, seen);
            e.loop = loop;
            e.at = .{ .x = loop.p.x + loop.r + 6 + e.label.w / 2, .y = loop.p.y - loop.r / 2 };
            bounds.grow(loop.p, 2 * loop.r + 2, 2 * loop.r + 2);
        } else {
            const step: f64 = if (labelled) 23 else 14;
            e.path = route(e, (f(seen) - f(total - 1) / 2) * step, cells);
            if (e.label.w == 0) return;
            var start = e.path.start;
            var end = e.path.end;
            if (e.path.bend) |mid| {
                if (end.sub(mid).len() > mid.sub(start).len()) start = mid else end = mid;
            }
            e.leg = .{ .start = start, .end = end };
            e.at = start.add(end.sub(start), 0.5);
            spots: for ([_]f64{ 0.5, 0.3, 0.7, 0.15, 0.85 }) |spot| {
                const p = start.add(end.sub(start), spot);
                for (cells) |c| if (!e.skip(c) and @abs(p.x - c.x) < (e.label.w + 8 + c.w) / 2 and @abs(p.y - c.y) < (e.label.h + c.h) / 2) continue :spots;
                e.at = p;
                break;
            }
        }
    }
    fn draw(e: *const Edge, out: *W, offset: Point) !void {
        try out.writeAll("<g class=\"pele-edge\" data-id=\"");
        try svg.escape(out, e.id);
        try out.writeAll("\"><path d=\"");
        const left = e.link[0];
        const right = e.link[e.link.len - 1];
        var ta = markerTrim(left);
        var tb = markerTrim(right);
        var p: Point = undefined;
        var q: Point = undefined;
        var da: Point = undefined;
        var db: Point = undefined;
        if (e.loop) |loop| {
            const from = loop.from + ta / loop.r;
            const to = loop.to - tb / loop.r;
            const sweep = @mod(to - from, 2 * std.math.pi);
            const u = loop.point(from).move(offset);
            const v = loop.point(to).move(offset);
            p = loop.point(loop.from).move(offset);
            q = loop.point(loop.to).move(offset);
            da = p.sub(u).unit();
            db = q.sub(v).unit();
            try coords(out, "M#,#A#,# 0 # 1 #,#", .{ u.x, u.y, loop.r, loop.r, @as(f64, if (sweep == 0 or sweep > std.math.pi) 1 else 0), v.x, v.y });
        } else {
            p = e.path.start.move(offset);
            q = e.path.end.move(offset);
            const first = p.sub(if (e.path.bend) |m| m.move(offset) else q);
            const last = q.sub(if (e.path.bend) |m| m.move(offset) else p);
            da = first.unit();
            db = last.unit();
            if (e.path.bend == null and ta + tb > first.len()) {
                const scale = first.len() / (ta + tb);
                ta *= scale;
                tb *= scale;
            }
            ta = @min(ta, first.len());
            tb = @min(tb, last.len());
            const u = p.add(da, -ta);
            const v = q.add(db, -tb);
            try coords(out, "M#,#", .{ u.x, u.y });
            if (e.path.bend) |mid| {
                const m = mid.move(offset);
                const r = @max(0, @min(8, first.len() - ta, last.len() - tb));
                const a = m.add(da, r);
                const b = m.add(db, r);
                try coords(out, "L#,#Q#,# #,#", .{ a.x, a.y, m.x, m.y, b.x, b.y });
            }
            try coords(out, "L#,#", .{ v.x, v.y });
        }
        try out.writeByte('"');
        if (std.mem.find(u8, e.link, "==") != null) try out.writeAll(" stroke-width=\"2.5\"");
        if (std.mem.find(u8, e.link, ".-") != null) try out.writeAll(" stroke-dasharray=\"3 4\"");
        try out.writeAll("/>");
        try marker(out, left, p, da);
        try marker(out, right, q, db);
        try out.writeAll("</g>");
    }
};
fn markerTrim(ch: u8) f64 {
    return switch (ch) {
        '<', '>' => 7,
        'x' => 4,
        'o' => 8,
        else => 0,
    };
}
fn marker(out: *W, ch: u8, p: Point, d: Point) !void {
    const b = p.add(d, -4);
    switch (ch) {
        '<', '>' => try Label.marker(out, p.x, p.y, d.x, d.y),
        'o' => try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ b.x, b.y }),
        'x' => {
            const u = (d.x - d.y) * 3.5;
            const v = (d.x + d.y) * 3.5;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ b.x - u, b.y - v, b.x + u, b.y + v, b.x - v, b.y + u, b.x + v, b.y - u });
        },
        else => {},
    }
}

const Extra = struct {
    at: usize,
    vertical: bool,
    size: f64 = 0,
    pending: f64 = 0,
};
fn extra(c: *Cell, vertical: bool, before: usize) f64 {
    var length: f64 = 0;
    for (c.gaps.items) |g| if (g.vertical == vertical and g.at <= before) {
        length += g.size;
    };
    return length;
}
fn widen(a: Allocator, e: *Edge, vertical: bool, short: f64) !bool {
    var s = e.src;
    var t = e.dst;
    while (s.depth > t.depth) s = s.parent.?;
    while (t.depth > s.depth) t = t.parent.?;
    if (s == t) return false;
    while (s.parent != t.parent) {
        s = s.parent.?;
        t = t.parent.?;
    }
    const parent = s.parent.?;
    if (vertical and s.row == t.row) return false;
    if (!vertical and s.col < t.col + t.span and t.col < s.col + s.span) return false;
    const at = if (vertical) @max(s.row, t.row) else @max(s.col, t.col);
    for (parent.gaps.items) |*g| {
        if (g.at != at or g.vertical != vertical) continue;
        g.pending = @max(g.pending, short);
        return true;
    }
    try parent.gaps.append(a, .{ .at = at, .vertical = vertical, .pending = short });
    return true;
}
fn overlap(edges: []Edge) f64 {
    var area: f64 = 0;
    for (edges, 0..) |p, i| {
        if (p.label.w == 0) continue;
        for (edges[i + 1 ..]) |q| {
            if (q.label.w == 0) continue;
            const pw = p.label.w / 2 + 4;
            const qw = q.label.w / 2 + 4;
            const w = @min(p.at.x + pw, q.at.x + qw) - @max(p.at.x - pw, q.at.x - qw);
            const h = @min(p.at.y + p.label.h / 2, q.at.y + q.label.h / 2) - @max(p.at.y - p.label.h / 2, q.at.y - q.label.h / 2);
            if (w > 0 and h > 0) area += w * h;
        }
    }
    return area;
}
fn stackLabels(a: Allocator, stack: []*Edge, cells: []const *Cell, gap: f64, grow: bool) !bool {
    const first = stack[0];
    const vertical = first.leg.start.x == first.leg.end.x;
    var lo: f64 = -std.math.inf(f64);
    var hi: f64 = std.math.inf(f64);
    var need: f64 = -4;
    var crowded = false;
    for (stack, 0..) |e, i| {
        const p = e.leg.start;
        const q = e.leg.end;
        if (if (vertical) p.x != q.x else p.y != q.y) return false;
        lo = @max(lo, if (vertical) @min(p.y, q.y) else @min(p.x, q.x));
        hi = @min(hi, if (vertical) @max(p.y, q.y) else @max(p.x, q.x));
        need += if (vertical) e.label.h + 4 else e.label.w + 12;
        for (stack[0..i]) |prev| {
            if (@abs(e.at.x - prev.at.x) < (e.label.w + prev.label.w) / 2 + 8 and @abs(e.at.y - prev.at.y) < (e.label.h + prev.label.h) / 2) crowded = true;
        }
    }
    if (!crowded) return false;
    if (need > hi - lo - 16) return grow and try widen(a, first, vertical, @ceil(need - (hi - lo - 16)));
    var next = (lo + hi - need) / 2;
    for (stack) |e| {
        const size = if (vertical) e.label.h else e.label.w + 8;
        const at = next + size / 2;
        next += size + 4;
        const x = if (vertical) e.at.x else at;
        const y = if (vertical) at else e.at.y;
        for (cells) |c| {
            if (c.head > 0) {
                const cy = c.y - c.h / 2 + (c.head + gap) / 2 + 2;
                if (@abs(x - c.x) < (e.label.w + 8 + c.label.w) / 2 and @abs(y - cy) < (e.label.h + c.label.h) / 2) return false;
            } else if (!e.skip(c) and @abs(x - c.x) < (e.label.w + 8 + c.w) / 2 and @abs(y - c.y) < (e.label.h + c.h) / 2) return false;
        }
        e.pending = .{ .x = x, .y = y };
    }
    for (stack) |e| e.at = e.pending;
    return false;
}
fn layoutGraph(temp: Allocator, order: []*Cell, edges: []Edge, cells: []const *Cell, gap: f64) !Bounds {
    const root = order[0];
    const stack = try temp.alloc(*Edge, edges.len);
    var before: f64 = 0;
    // Initial placement, up to three expansions, and a rollback if overlap did not improve.
    for (0..5) |round| {
        var n = order.len;
        while (n > 0) {
            n -= 1;
            const c = order[n];
            for (c.gaps.items) |*g| {
                g.size += g.pending;
                g.pending = 0;
            }
            try measure(temp, c, gap, if (n == 0) 0 else gap);
            if (c.nw > 1e12 or c.nh > 1e12) return bad;
        }
        root.w = root.nw;
        root.h = root.nh;
        root.x = root.w / 2;
        root.y = root.h / 2;
        for (order) |c| place(c, gap, if (c == root) 0 else gap);
        var bounds = Bounds{ .r = root.w, .b = root.h };
        for (edges) |*e| {
            e.grouped = false;
            try e.layout(temp, edges, cells, &bounds);
        }
        var grown = false;
        for (edges, 0..) |*e, i| {
            if (e.grouped or e.label.w == 0 or e.loop != null) continue;
            var count: usize = 0;
            for (edges[i..]) |*q| {
                if (q.label.w == 0) continue;
                if ((q.src == e.src and q.dst == e.dst) or (q.src == e.dst and q.dst == e.src)) {
                    q.grouped = true;
                    stack[count] = q;
                    count += 1;
                }
            }
            if (count > 1 and try stackLabels(temp, stack[0..count], cells, gap, round < 3 and !std.math.isInf(before) and edges.len * edges.len <= 2000000)) grown = true;
        }
        if (grown) {
            if (round == 0) before = overlap(edges);
            continue;
        }
        if (round > 0 and round < 4 and overlap(edges) > before - 1) {
            for (order) |c| c.gaps.clearRetainingCapacity();
            before = std.math.inf(f64);
            continue;
        }
        for (edges) |e| if (e.label.w > 0) bounds.grow(e.at, e.label.w + 8, e.label.h);
        return bounds;
    }
    unreachable;
}

pub fn render(temp: Allocator, source: Str, out: *W) !@import("root.zig").Metadata {
    var in = try common.Input.init(temp, source, "block");
    const gap = in.num("padding", 12, 0, 200);
    var graph = Graph{ .a = temp };
    try graph.parse(&in);
    const root = &graph.root;
    // Children follow their parents for placement and SVG order. Measure in reverse.
    const order = try temp.alloc(*Cell, graph.count + 1);
    order[0] = root;
    var n: usize = 1;
    var clusters = false;
    var radius = false;
    var bold = false;
    var obstacles: usize = 0;
    for (order) |c| {
        if (c != root) {
            try prepare(&graph, c);
            clusters = clusters or c.shape == .cluster;
            radius = radius or c.radius();
            bold = bold or c.label.style & 1 != 0;
            if (c.shape != .cluster and c.shape != .space) obstacles += 1;
        }
        @memcpy(order[n..][0..c.children.items.len], c.children.items);
        n += c.children.items.len;
    }
    const edges = graph.edges.items;
    const cells = if (edges.len * obstacles <= 2000000) order[1..] else order[0..0];
    const bounds = try layoutGraph(temp, order, edges, cells, gap);
    const title = try Label.init(temp, in.title, 16, 4000, 1);
    const title_h = if (title.h == 0) 0 else title.h + 12;
    const inner = @max(bounds.r - bounds.l, title.w);
    const offset = Point{ .x = 8 - bounds.l + (inner - (bounds.r - bounds.l)) / 2, .y = 8 + title_h - bounds.t };
    const width = @ceil(inner + 16);
    const height = @ceil(bounds.b - bounds.t + title_h + 16);
    try svg.begin(out, "block", width, height, .{ .radius = radius, .title = title.h > 0, .bold = bold });
    try title.draw(out, width / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    if (clusters) try out.writeAll("<g class=\"pele-clusters\">");
    for (order[1..]) |c| {
        c.x += offset.x;
        c.y += offset.y;
        if (c.shape == .cluster) try drawCell(out, c, gap);
        if (c.span > 1 and c.label.lines.len > 1 and c.w > c.nw and !c.fixed()) c.label = try Label.init(temp, c.text, c.label.size, c.label.w + (c.w - c.nw), c.label.style);
    }
    if (clusters) try out.writeAll("</g>");
    if (edges.len > 0) {
        try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        for (edges) |*e| try e.draw(out, offset);
        try out.writeAll("</g>");
    }
    try out.writeAll("<g class=\"pele-nodes\">");
    for (order[1..]) |c| if (c.shape != .cluster and c.shape != .space) try drawCell(out, c, gap);
    try out.writeAll("</g>");
    var labels = false;
    for (edges) |e| {
        if (e.label.w == 0) continue;
        if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        labels = true;
        const p = e.at.move(offset);
        const w = e.label.w + 8;
        try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try svg.escape(out, e.id);
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"3\" fill=\"var(--_bg)\"/>", .{ p.x - w / 2, p.y - e.label.h / 2, w, e.label.h });
        try e.label.draw(out, p.x, p.y, "");
        try out.writeAll("</g>");
    }
    if (labels) try out.writeAll("</g>");
    try out.writeAll("</svg>");
    return .{ .type = "block", .mermaidType = "block", .width = width, .height = height };
}

test "nested grid spans keep children ordered and round the edge bend" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var out = W.fixed(&buffer);
    const result = try render(arena.allocator(),
        \\block-beta
        \\columns 2
        \\block:box["Team"]:2
        \\A B
        \\end
        \\C space
        \\B --> C
    , &out);
    try std.testing.expectEqualStrings("block", result.mermaidType);
    try std.testing.expectEqual(148, result.width);
    try std.testing.expectEqual(228, result.height);
    try std.testing.expectEqual(3, std.mem.count(u8, out.buffered(), "class=\"pele-node "));
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M104,96L104,162Q104,170 96,170L75,170") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "data-id=\"A\" transform=\"translate(44,72)") != null);
}

test "parallel labels add room between rows and circular loops meet the outline" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var out = W.fixed(&buffer);
    const result = try render(arena.allocator(), "block\ncolumns 1\nA B\nA -- \"apple\" --> B\nB -- \"pear\" --> A", &out);
    try std.testing.expectEqual(174, result.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "y=\"79.4\" text-anchor=\"middle\">apple") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "y=\"104.4\" text-anchor=\"middle\">pear") != null);
    out = W.fixed(&buffer);
    _ = try render(arena.allocator(), "block\nA((\"Start\")) --> A", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M48.84,13.27A10,10 0 0 1 66.7,21.57") != null);
}

test "block label markup is escaped and class declarations precede node styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var out = W.fixed(&buffer);
    _ = try render(arena.allocator(), "block\nclassDef dark fill:#111,stroke:#456\nclass X dark\nX[\"A & <tag>\"] Y<[\"go\"]>(x,up)\nstyle X fill:#fff", &out);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "A &amp; &lt;tag&gt;") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "fill:#fff;stroke:#456;") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-shape-block-arrow") != null);
}

test "reject incomplete blocks, unbounded expansion and invalid styles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [4096]u8 = undefined;
    var deep: [130 * 6]u8 = undefined;
    for (0..130) |i| @memcpy(deep[i * 6 ..][0..6], "block\n");
    for ([_]Str{ "block\nend", "block\nblock:x\nA", "block\ncolumns 0\nA", "block\nspace:99999999999999999999999", "block\nA[\"broken\"", "block\nA -->", "block\nA\nstyle A fill:url(x)", &deep }) |source| {
        var out = W.fixed(&buffer);
        try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &out));
    }
}
