const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const coords = svg.coords;
const S = []const u8;
const W = std.Io.Writer;
const invalid = error.UnsupportedSyntax;
const Syntax = enum { ebnf, abnf, peg, ir };
const Kind = enum { terminal, nonterminal, special, sequence, choice, bypass, loop };
const Box = struct { kind: Kind, kids: []const Box = &.{}, text: S = "", width: f64 = 0, up: f64 = 0, down: f64 = 0, reach: f64 = 0, depth: usize = 1 };
const Rule = struct { name: S, box: Box };
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn trim(a: S) S {
    return std.mem.trim(u8, a, " \t\r\n");
}
fn even(v: f64) f64 {
    return 2 * @ceil(v / 2);
}
const Style = struct {
    size: f64 = 14,
    head: f64 = 16,
    pad: f64 = 12,
    height: f64 = 30,
    gap: f64 = 16,
    sep: f64 = 10,
    arc: f64 = 10,
    radius: f64 = 4,
    stroke: f64 = 0,
    fn below(m: Style, offset: f64, prev: Box, next: Box) f64 {
        return @max(offset + prev.down + m.sep + next.up, 2 * m.arc);
    }
    fn strokeAttr(m: Style, w: *W) !void {
        if (m.stroke > 0) try coords(w, " stroke-width=\"#\"", .{m.stroke});
    }
};
const labels = @import("git_railroad_text.zig");
const Parser = struct {
    acc: labels.Accessible = .{},
    leaves: usize = 0,
    a: std.mem.Allocator,
    s: S,
    syntax: Syntax = .ebnf,
    m: Style = .{},
    title: S = "",
    rules: std.ArrayList(Rule) = .empty,
    rounded: bool = false,
    fn skip(p: *Parser) void {
        while (true) {
            p.s = std.mem.trimStart(u8, p.s, " \t\r\n");
            const abnf_comment = p.syntax == .abnf and p.s.len > 1 and p.s[0] == ';' and p.s[1] != '\n' and p.s[1] != '\r';
            if (abnf_comment or std.mem.startsWith(u8, p.s, "%%")) {
                p.s = p.s[std.mem.findScalar(u8, p.s, '\n') orelse p.s.len ..];
                continue;
            }
            if (p.syntax == .ebnf and std.mem.startsWith(u8, p.s, "(*")) {
                const end = std.mem.findPos(u8, p.s, 2, "*)") orelse return;
                p.s = p.s[end + 2 ..];
                continue;
            }
            break;
        }
    }
    fn peek(p: *Parser) u8 {
        p.skip();
        return if (p.s.len > 0) p.s[0] else 0;
    }
    fn eat(p: *Parser, t: S) bool {
        p.skip();
        if (!std.mem.startsWith(u8, p.s, t)) return false;
        p.s = p.s[t.len..];
        return true;
    }
    fn expect(p: *Parser, t: S) !void {
        if (!p.eat(t)) return invalid;
    }
    fn name(p: *Parser) !S {
        const first = p.peek();
        if (!std.ascii.isAlphabetic(first) and first != '_') return invalid;
        const start = p.s;
        while (p.s.len > 0 and (std.ascii.isAlphanumeric(p.s[0]) or p.s[0] == '-' or p.s[0] == '_')) p.s = p.s[1..];
        return start[0 .. start.len - p.s.len];
    }
    fn quoted(p: *Parser) !S {
        const q = p.peek();
        if (q != '"' and q != '\'') return invalid;
        p.s = p.s[1..];
        var buf: std.ArrayList(u8) = .empty;
        while (p.s.len > 0) {
            var c = p.s[0];
            p.s = p.s[1..];
            if (c == q) return labels.decode(p.a, buf.items, false);
            if (c == '\\' and p.syntax != .abnf) {
                if (p.s.len == 0) return invalid;
                c = p.s[0];
                p.s = p.s[1..];
                if (c == 't' or c == 'r' or c == 'n') try buf.append(p.a, '\\');
            }
            switch (c) {
                '\r' => try buf.appendSlice(p.a, "\\r"),
                '\t' => try buf.appendSlice(p.a, "\\t"),
                '\n' => try buf.appendSlice(p.a, "\\n"),
                else => try buf.append(p.a, c),
            }
        }
        return invalid;
    }
    fn leaf(p: *Parser, kind: Kind, value: S) !Box {
        p.leaves += 1;
        if (p.leaves > 16384) return invalid;
        const m = p.m;
        var text = value;
        if (kind == .terminal and value.len > 0 and std.mem.trim(u8, value, " ").len == 0) {
            const visible = try p.a.alloc(u8, value.len * 3);
            for (0..value.len) |i| @memcpy(visible[i * 3 ..][0..3], "␣");
            text = visible;
        }
        const label = if (kind == .special) try std.fmt.allocPrint(p.a, "? {s} ?", .{text}) else text;
        const width = @max(m.height, even(metrics.width(label, m.size, if (kind == .terminal) 4 else 0) + 2 * m.pad));
        return .{ .kind = kind, .text = text, .up = m.height / 2, .down = m.height / 2, .width = width };
    }
    fn group(p: *Parser, kind: Kind, kids: []const Box) !Box {
        if (kids.len == 0) return invalid;
        if (kids.len == 1) return kids[0];
        const m = p.m;
        var box = Box{ .kind = kind, .kids = kids };
        var offset: f64 = 0;
        for (kids, 0..) |kid, i| {
            box.depth = @max(box.depth, kid.depth + 1);
            if (box.depth > 128) return invalid;
            if (kind == .sequence) {
                if (i > 0) box.width += m.gap;
                box.width += kid.width;
                box.up = @max(box.up, kid.up);
                box.down = @max(box.down, kid.down);
            } else {
                if (i > 0) offset = m.below(offset, kids[i - 1], kid);
                box.width = @max(box.width, kid.width);
                box.down = offset + kid.down;
            }
        }
        if (kind == .choice) {
            box.up = kids[0].up;
            box.width += 4 * m.arc;
        }
        return box;
    }
    fn wrap(p: *Parser, kid: Box, kind: Kind, count: S) !Box {
        if (kid.depth >= 128) return invalid;
        const m = p.m;
        const kids = try p.a.dupe(Box, &.{kid});
        if (kind == .bypass) {
            const reach = @max(kid.up + m.sep, 2 * m.arc);
            return .{ .kind = kind, .kids = kids, .width = kid.width + 4 * m.arc, .up = reach, .down = kid.down, .reach = reach, .depth = kid.depth + 1 };
        }
        const reach = @max(kid.down + m.sep, 2 * m.arc);
        return .{ .kind = kind, .kids = kids, .width = @max(kid.width, even(metrics.width(count, 12, 0))) + 2 * m.arc, .up = kid.up, .down = reach + @as(f64, if (count.len == 0) 4.5 else 18), .reach = reach, .text = count, .depth = kid.depth + 1 };
    }
    fn repeat(p: *Parser, kid: Box, min: u32, max: ?u32) !Box {
        if (min == 1 and max == 1) return kid;
        if (min == 0 and max == 1) return p.wrap(kid, .bypass, "");
        const count: S = if (max) |n| if (n == min) try std.fmt.allocPrint(p.a, "{d}×", .{n}) else if (min == 0) try std.fmt.allocPrint(p.a, "≤{d}×", .{n}) else try std.fmt.allocPrint(p.a, "{d}–{d}×", .{ min, n }) else if (min > 1) try std.fmt.allocPrint(p.a, "≥{d}×", .{min}) else "";
        const loop = try p.wrap(kid, .loop, count);
        return if (min == 0) p.wrap(loop, .bypass, "") else loop;
    }
    fn number(p: *Parser) !?u32 {
        const start = p.s;
        while (p.s.len > 0 and std.ascii.isDigit(p.s[0])) p.s = p.s[1..];
        if (start.len == p.s.len) return null;
        return std.fmt.parseInt(u32, start[0 .. start.len - p.s.len], 10) catch return invalid;
    }
    fn ir(p: *Parser, depth: usize) anyerror!Box {
        if (depth > 64) return invalid;
        const op = try p.name();
        try p.expect("(");
        var kid: Box = undefined;
        if (eq(op, "terminal") or eq(op, "nonterminal") or eq(op, "special")) kid = try p.leaf(std.meta.stringToEnum(Kind, op) orelse return invalid, try p.quoted()) else if (eq(op, "sequence") or eq(op, "choice")) {
            var children: std.ArrayList(Box) = .empty;
            while (true) {
                try children.append(p.a, try p.ir(depth + 1));
                if (!p.eat(",")) break;
            }
            kid = try p.group(if (eq(op, "sequence")) .sequence else .choice, children.items);
        } else {
            const child = try p.ir(depth + 1);
            kid = if (eq(op, "optional")) try p.wrap(child, .bypass, "") else if (eq(op, "zeroOrMore")) try p.repeat(child, 0, null) else if (eq(op, "oneOrMore")) try p.repeat(child, 1, null) else return invalid;
        }
        try p.expect(")");
        return kid;
    }
    fn specialEnd(p: *Parser) ?usize {
        if (p.syntax != .ebnf or p.peek() != '?') return null;
        const end = 1 + (std.mem.findAny(u8, p.s[1..], "?;") orelse return null);
        if (p.s[end] != '?' or trim(p.s[1..end]).len == 0) return null;
        return end;
    }
    fn primary(p: *Parser, depth: usize) anyerror!Box {
        const c = p.peek();
        if (c == '"' or c == '\'') return p.leaf(.terminal, try p.quoted());
        if (c == '(' or (c == '[' and p.syntax != .peg) or (c == '{' and p.syntax == .ebnf)) {
            p.s = p.s[1..];
            const child = try p.expr(depth + 1);
            try p.expect(if (c == '(') ")" else if (c == '[') "]" else "}");
            return if (c == '(') child else if (c == '[') p.wrap(child, .bypass, "") else p.repeat(child, 0, null);
        }
        if (p.syntax == .peg and p.eat(".")) return p.leaf(.special, ".");
        if (p.specialEnd()) |end| {
            const text = trim(p.s[1..end]);
            p.s = p.s[end + 1 ..];
            return p.leaf(.special, text);
        }
        if (p.syntax == .abnf and c == '%') {
            if (p.s.len < 3 or std.mem.findScalar(u8, "xXdDbB", p.s[1]) == null or !std.ascii.isHex(p.s[2])) return invalid;
            const start = p.s;
            p.s = p.s[2..];
            while (true) {
                while (p.s.len > 0 and std.ascii.isHex(p.s[0])) p.s = p.s[1..];
                if (p.s.len < 2 or (p.s[0] != '.' and p.s[0] != '-') or !std.ascii.isHex(p.s[1])) break;
                p.s = p.s[1..];
            }
            return p.leaf(.terminal, start[0 .. start.len - p.s.len]);
        }
        return p.leaf(.nonterminal, try p.name());
    }
    fn term(p: *Parser, depth: usize) !Box {
        const prefix = p.peek();
        if (p.syntax == .abnf) {
            const low = try p.number();
            const star = p.eat("*");
            const high = if (star) try p.number() else low;
            const child = try p.primary(depth);
            return if (star or low != null) p.repeat(child, low orelse 0, high) else child;
        }
        const pred = p.syntax == .peg and (prefix == '!' or prefix == '&');
        if (pred) p.s = p.s[1..];
        var kid = try p.primary(depth);
        while (true) {
            if (p.specialEnd() != null) break;
            if (p.eat("?")) kid = try p.wrap(kid, .bypass, "") else if (p.eat("+")) kid = try p.repeat(kid, 1, null) else if (p.eat("*")) kid = try p.repeat(kid, 0, null) else if (p.syntax == .ebnf and p.eat("-")) kid = try p.group(.sequence, try p.a.dupe(Box, &.{ kid, try p.leaf(.terminal, "-"), try p.primary(depth) })) else break;
            if (p.syntax == .peg) break;
        }
        if (pred) {
            const label = switch (kid.kind) {
                .terminal => try std.fmt.allocPrint(p.a, "\"{s}\"", .{kid.text}),
                .nonterminal, .special => kid.text,
                else => "(...)",
            };
            return p.leaf(.special, try std.fmt.allocPrint(p.a, "{c}{s}", .{ prefix, label }));
        }
        return kid;
    }
    fn expr(p: *Parser, depth: usize) anyerror!Box {
        if (depth > 64) return invalid;
        var choices: std.ArrayList(Box) = .empty;
        while (true) {
            var seq: std.ArrayList(Box) = .empty;
            while (true) {
                try seq.append(p.a, try p.term(depth));
                if (p.syntax == .ebnf and p.eat(",")) continue;
                if (std.mem.findScalar(u8, ";)]}|/\x00", p.peek()) != null) break;
            }
            try choices.append(p.a, try p.group(.sequence, seq.items));
            if (!p.eat(if (p.syntax == .ebnf) "|" else "/")) break;
        }
        return p.group(.choice, choices.items);
    }
    fn line(p: *Parser) S {
        const end = std.mem.findScalar(u8, p.s, '\n') orelse p.s.len;
        const result = trim(p.s[0..end]);
        p.s = p.s[end..];
        return result;
    }
    fn config(p: *Parser) !void {
        var padding = false;
        var markers = true;
        while (p.peek() != 0) {
            const raw = p.line();
            if (eq(raw, "---")) break;
            const i = std.mem.findScalar(u8, raw, ':') orelse return invalid;
            const key = trim(raw[0..i]);
            const val = std.mem.trim(u8, raw[i + 1 ..], " \t'\"");
            if (eq(key, "title")) p.title = val;
            if (eq(key, "showMarkers")) markers = !eq(val, "false");
            const v = std.fmt.parseFloat(f64, val) catch continue;
            if (!std.math.isFinite(v) or v < 0) continue;
            const m = &p.m;
            if (eq(key, "fontSize") and v > 0) {
                m.size = @min(v, 200);
                m.head = m.size;
            } else if (eq(key, "padding")) {
                m.pad = @min(v, 200);
                padding = true;
            } else if (eq(key, "arcRadius")) m.arc = @min(v, 200) else if (eq(key, "horizontalSeparation")) m.gap = @min(v, 500) else if (eq(key, "verticalSeparation")) m.sep = @min(v, 500) else if (eq(key, "markerRadius")) m.radius = @min(v, 50) else if (eq(key, "strokeWidth")) m.stroke = @min(v, 20);
        }
        if (!markers) p.m.radius = 0;
        p.m.height = even(@round(p.m.size * 1.5) + if (padding) 2 * p.m.pad else @as(f64, 9));
    }
    fn parse(p: *Parser) !void {
        if (p.s.len > 512 * 1024) return invalid;
        if (p.eat("---")) try p.config();
        const header = try p.name();
        p.syntax = if (std.ascii.eqlIgnoreCase(header, "railroad-beta")) .ir else if (std.ascii.eqlIgnoreCase(header, "railroad-ebnf-beta")) .ebnf else if (std.ascii.eqlIgnoreCase(header, "railroad-abnf-beta")) .abnf else if (std.ascii.eqlIgnoreCase(header, "railroad-peg-beta")) .peg else return invalid;
        while (p.peek() != 0) {
            if (try p.acc.parse(p.a, &p.s)) continue;
            const id = try p.name();
            if (eq(id, "title")) {
                const t = p.line();
                p.title = if (t.len >= 2 and (t[0] == '"' or t[0] == '\'') and t[0] == t[t.len - 1]) t[1 .. t.len - 1] else t;
                continue;
            }
            if (p.syntax == .peg) try p.expect("<-") else if (p.syntax != .ebnf or !p.eat("::=")) try p.expect("=");
            const box = if (p.syntax == .ir) try p.ir(0) else try p.expr(0);
            try p.expect(";");
            try p.rules.append(p.a, .{ .name = id, .box = box });
        }
        if (p.s.len > 0) return invalid;
    }
};
const Painter = struct {
    track: *W,
    nodes: *W,
    arrows: *W,
    m: Style,
    rounded: *bool,
    fn line(d: Painter, x: f64, y: f64, end: f64) !void {
        if (end > x) try coords(d.track, "M#,#H#", .{ x, y, end });
    }
    const Turn = enum { east_south, south_east, east_north, north_east, loop_down, loop_up };
    fn turn(d: Painter, t: Turn) !void {
        const a = d.m.arc;
        const w = d.track;
        try coords(w, "a#,# 0 0 ", .{ a, a });
        try w.writeAll(if (t == .east_south or t == .north_east) "1 " else "0 ");
        if (t == .loop_down or t == .loop_up) try w.writeByte('-');
        try coords(w, "#,", .{a});
        if (t == .east_north or t == .north_east or t == .loop_up) try w.writeByte('-');
        try coords(w, "#", .{a});
    }
    fn leaf(d: Painter, box: Box, x: f64, y: f64) !void {
        const w = d.nodes;
        const m = d.m;
        const half = m.height / 2;
        const terminal = box.kind == .terminal;
        const special = box.kind == .special;
        try w.print("<g class=\"pele-node pele-{s}\"", .{@tagName(box.kind)});
        if (box.kind == .nonterminal) {
            try w.writeAll(" data-id=\"");
            try svg.escape(w, box.text);
            try w.writeByte('"');
        }
        try coords(w, "><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y - half, box.width, m.height });
        if (terminal) try coords(w, " rx=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\"", .{half}) else try w.writeAll(" fill=\"var(--_bg)\" stroke=\"var(--_b)\"");
        if (special) try w.writeAll(" stroke-dasharray=\"4 3\"");
        try m.strokeAttr(w);
        if (!terminal) {
            d.rounded.* = true;
            try w.writeAll(" style=\"rx:var(--_r)\"");
        }
        try coords(w, "/><text x=\"#\" y=\"#\"", .{ x + box.width / 2, y + m.size * 0.35 });
        if (!eq(trim(box.text), box.text) or std.mem.find(u8, box.text, "  ") != null or (special and box.text.len == 0)) try w.writeAll(" xml:space=\"preserve\"");
        try w.writeAll(if (terminal) " font-family=\"var(--_fm)\">" else if (special) " font-style=\"italic\"><tspan fill=\"var(--_m)\">? </tspan>" else ">");
        try svg.escape(w, box.text);
        if (special) try w.writeAll("<tspan fill=\"var(--_m)\"> ?</tspan>");
        try w.writeAll("</text></g>");
    }
    fn place(d: Painter, box: Box, x: f64, y: f64) anyerror!void {
        const m = d.m;
        const a = m.arc;
        const right = x + box.width;
        const kids = box.kids;
        const w = d.track;
        switch (box.kind) {
            .sequence => {
                var kx = right;
                var i = kids.len;
                while (i > 0) {
                    i -= 1;
                    kx -= kids[i].width;
                    if (i > 0) try d.line(kx - m.gap, y, kx);
                    kx -= m.gap;
                }
                kx = x;
                for (kids) |kid| {
                    try d.place(kid, kx, y);
                    kx += kid.width + m.gap;
                }
            },
            .choice => {
                // Emit all branch tracks before their children, in source order.
                for ([_]bool{ false, true }) |children| {
                    var offset: f64 = 0;
                    for (kids, 0..) |kid, i| {
                        if (i > 0) offset = m.below(offset, kids[i - 1], kid);
                        const ky = y + offset;
                        const kx = x + 2 * a + (box.width - 4 * a - kid.width) / 2;
                        const last = i == kids.len - 1;
                        if (children) {
                            try d.place(kid, kx, ky);
                            continue;
                        }
                        if (i == 0) {
                            try d.line(x, y, kx);
                            try d.line(kx + kid.width, y, right);
                            continue;
                        }
                        if (last) {
                            try coords(w, "M#,#", .{ x, y });
                            try d.turn(.east_south);
                            try coords(w, "V#", .{ky - a});
                        } else try coords(w, "M#,#", .{ x + a, ky - a });
                        try d.turn(.south_east);
                        if (kx > x + a + a) try coords(w, "H#", .{kx});
                        try coords(w, "M#,#", .{ kx + kid.width, ky });
                        if (kx > x + a + a) try coords(w, "H#", .{right - a - a});
                        try d.turn(.east_north);
                        if (last) {
                            try coords(w, "V#", .{y + a});
                            try d.turn(.north_east);
                        }
                    }
                }
            },
            .bypass, .loop => {
                const kid = kids[0];
                const kx = x + (box.width - kid.width) / 2;
                try d.line(x, y, kx);
                try d.line(kx + kid.width, y, right);
                if (box.kind == .bypass) {
                    try coords(w, "M#,#", .{ x, y });
                    try d.turn(.east_north);
                    try coords(w, "V#", .{y - box.reach + a});
                    try d.turn(.north_east);
                    try coords(w, "H#", .{right - 2 * a});
                    try d.turn(.east_south);
                    try coords(w, "V#", .{y - a});
                    try d.turn(.south_east);
                } else {
                    const ly = y + box.reach;
                    const mid = x + box.width / 2;
                    try coords(w, "M#,#", .{ x + a, y });
                    try d.turn(.loop_down);
                    try coords(w, "V#", .{ly - a});
                    try d.turn(.south_east);
                    try coords(w, "H#", .{right - a});
                    try d.turn(.east_north);
                    try coords(w, "V#", .{y + a});
                    try d.turn(.loop_up);
                    try coords(d.arrows, "M#,#l7,-3.5v7z", .{ mid - 3.5, ly });
                    if (box.text.len > 0) {
                        try coords(d.nodes, "<text class=\"pele-edge-label pele-count\" x=\"#\" y=\"#\" font-size=\"12\" fill=\"var(--_m)\">", .{ mid, ly + 15 });
                        try svg.escape(d.nodes, box.text);
                        try d.nodes.writeAll("</text>");
                    }
                }
                try d.place(kid, kx, y);
            },
            else => try d.leaf(box, x, y),
        }
    }
};
fn drawRule(p: *Parser, w: *W, rule: Rule, top: f64, base: f64, end: f64) !void {
    const m = p.m;
    const radius = m.radius;
    const left = 20 + 2 * radius;
    const head_height = @round(m.head * 1.5);
    try w.writeAll("<g class=\"pele-rule\" data-id=\"");
    try svg.escape(w, rule.name);
    try coords(w, "\"><text class=\"pele-rule-name\" x=\"8\" y=\"#\" font-size=\"#\" font-weight=\"var(--_hw)\" text-anchor=\"start\">", .{ top + head_height / 2 + m.head * 0.35, m.head });
    try svg.escape(w, rule.name);
    try w.writeAll("</text><path class=\"pele-edge pele-track\" d=\"");
    var nodes = W.Allocating.init(p.a);
    var arrows = W.Allocating.init(p.a);
    const d = Painter{ .track = w, .nodes = &nodes.writer, .arrows = &arrows.writer, .m = m, .rounded = &p.rounded };
    try d.line(left - 12, base, left);
    try d.line(left + rule.box.width, base, end);
    try d.place(rule.box, left, base);
    try w.writeAll("\" fill=\"none\" stroke=\"var(--_l)\"");
    try m.strokeAttr(w);
    try w.writeAll("/>");
    if (arrows.written().len > 0) try w.print("<path class=\"pele-marker\" d=\"{s}\" fill=\"var(--_l)\"/>", .{arrows.written()});
    if (radius > 0) try coords(w, "<circle class=\"pele-marker pele-start\" cx=\"#\" cy=\"#\" r=\"#\" fill=\"var(--_l)\"/><circle class=\"pele-marker pele-end\" cx=\"#\" cy=\"#\" r=\"#\" fill=\"var(--_l)\"/>", .{ 8 + radius, base, radius, end + radius, base, radius });
    try w.writeAll(nodes.written());
    try w.writeAll("</g>");
}
pub fn render(temp: std.mem.Allocator, source: S, out: *W) !@import("root.zig").Metadata {
    var p = Parser{ .a = temp, .s = source };
    try p.parse();
    const m = p.m;
    const title = p.title.len > 0;
    const rules = p.rules.items.len > 0;
    var top: f64 = if (title) 48 else 8;
    var bottom: f64 = if (title) 32 else 8;
    var width = metrics.width(p.title, 16, 1);
    var body = W.Allocating.init(temp);
    for (p.rules.items) |rule| {
        const base = top + @round(m.head * 1.5) + 6 + rule.box.up;
        const end = 32 + 2 * m.radius + rule.box.width;
        try drawRule(&p, &body.writer, rule, top, base, end);
        width = @max(width, end + 2 * m.radius - 8, metrics.width(rule.name, m.head, 1));
        bottom = base + rule.box.down;
        top = bottom + m.sep + 18;
    }
    width = @ceil(width + 16);
    const height = @ceil(bottom + 8);
    var header_buffer: [2048]u8 = undefined;
    var header = W.fixed(&header_buffer);
    try svg.begin(&header, "railroad", width, height, .{ .radius = p.rounded, .title = title, .heading = rules });
    try p.acc.finish(out, header.buffered());
    if (title) {
        try coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{width / 2});
        try svg.escape(out, p.title);
        try out.writeAll("</tspan></text>");
    }
    if (rules) {
        try coords(out, "<g class=\"pele-rules\" transform=\"translate(0.5,0.5)\" font-size=\"#\" text-anchor=\"middle\">", .{m.size});
        try out.writeAll(body.written());
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return .{ .type = "railroad", .mermaidType = switch (p.syntax) {
        .ebnf => "railroadEbnf",
        .peg => "railroadPeg",
        .abnf => "railroadAbnf",
        .ir => "railroad",
    }, .width = width, .height = height };
}

test "nested choices draw tracks, visible spaces and escaped terminals" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    const meta = try render(a, "railroad-ebnf-beta\nx ::= { ( \"<&>\" | \" \" ) , [ y ] } ;", &out.writer);
    try std.testing.expectEqualStrings("railroadEbnf", meta.mermaidType);
    for ([_]S{ "␣", "&lt;&amp;&gt;", "pele-node pele-nonterminal", "l7,-3.5v7z" }) |part| try std.testing.expect(std.mem.find(u8, out.written(), part) != null);
}
test "ABNF bounded counts use a single loop with a count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    _ = try render(a, "railroad-abnf-beta\n; comment\nx = 2*50000DIGIT ;", &out.writer);
    try std.testing.expect(std.mem.find(u8, out.written(), ">2–50000×</text>") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, out.written(), "pele-node"));
}
test "reject incomplete rules, unterminated strings and excessive nesting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = W.Allocating.init(a);
    for ([_]S{ "railroad-beta\nx = choice() ;", "railroad-peg-beta\nx <- \"missing ;", "railroad-ebnf-beta\nx = " ++ @as([80]u8, @splat('(')) ++ "a" ++ @as([80]u8, @splat(')')) ++ " ;", "railroad-ebnf-beta\nx = a" ++ @as([180]u8, @splat('+')) ++ " ;" }) |source| try std.testing.expectError(invalid, render(a, source, &out.writer));
}
