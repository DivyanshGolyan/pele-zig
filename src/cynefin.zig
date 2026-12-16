const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Label = @import("modeling_label.zig");
const f = Label.f;
const trim = Label.trim;
const Str = []const u8;
const A = std.mem.Allocator;
const W = std.Io.Writer;
const starts = std.mem.startsWith;
const names = [_]Str{ "complex", "complicated", "chaotic", "clear", "confusion" };
const titles = [_]Str{ "Complex", "Complicated", "Chaotic", "Clear", "Confusion" };
const actions = [_]Str{ "Probe → Sense → Respond", "Sense → Analyse → Respond", "Act → Sense → Respond", "Sense → Categorise → Respond", "" };
const practices = [_]Str{ "Emergent Practices", "Good Practices", "Novel Practices", "Best Practices", "Disorder" };
const colors = [_]Str{ "var(--pele-series-1,#4c78a8)", "var(--pele-series-2,#f58518)", "var(--pele-series-4,#e45756)", "var(--pele-series-3,#54a24b)", "var(--pele-series-5,#72b7b2)" };
const Transition = struct { from: usize, to: usize, text: Str };
const Config = struct { width: f64 = 640, height: f64 = 440, amplitude: f64 = 8, seed: u32 = 0, descriptions: bool = true };
fn configure(source: Str, m: *Model) !Str {
    if (!starts(u8, source, "---")) return source;
    var lines = std.mem.splitScalar(u8, source, '\n');
    _ = lines.next();
    while (lines.next()) |raw| {
        const line = trim(raw);
        if (std.mem.eql(u8, line, "---")) return lines.rest();
        if (line.len == 0 or std.mem.eql(u8, line, "config:") or std.mem.eql(u8, line, "cynefin:")) continue;
        const colon = std.mem.findScalar(u8, line, ':') orelse return error.UnsupportedSyntax;
        const key = line[0..colon];
        const value = trim(line[colon + 1 ..]);
        if (std.mem.eql(u8, key, "title")) {
            m.title = std.mem.trim(u8, value, "\"'");
            continue;
        }
        if (std.mem.eql(u8, key, "showDomainDescriptions")) {
            m.cfg.descriptions = !std.mem.eql(u8, value, "false");
            continue;
        }
        const v = std.fmt.parseFloat(f64, value) catch return error.UnsupportedSyntax;
        if (std.mem.eql(u8, key, "width")) {
            if (v >= 100 and v <= 10000) m.cfg.width = v;
        } else if (std.mem.eql(u8, key, "height")) {
            if (v >= 100 and v <= 10000) m.cfg.height = v;
        } else if (std.mem.eql(u8, key, "boundaryAmplitude")) {
            if (v >= 0 and v <= 50) m.cfg.amplitude = v;
        } else if (std.mem.eql(u8, key, "seed")) {
            if (@abs(v) <= 1e15) m.cfg.seed = @intFromFloat(@mod(@trunc(v), 4294967296));
        } else return error.UnsupportedSyntax;
    }
    return error.UnsupportedSyntax;
}
const Model = struct {
    cfg: Config = .{},
    title: Str = "",
    accTitle: Str = "",
    accDescr: Str = "",
    items: [5]std.ArrayList(Str) = @splat(.empty),
    edges: std.ArrayList(Transition) = .empty,
};
fn domain(line: *Str) !usize {
    for (names, 0..) |name, i| if (starts(u8, line.*, name)) {
        line.* = trim(line.*[name.len..]);
        return i;
    };
    return error.UnsupportedSyntax;
}
fn quoted(a: A, line: *Str) !Str {
    const s = line.*;
    if (s.len == 0 or (s[0] != '\'' and s[0] != '"')) return error.UnsupportedSyntax;
    var bytes: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    var start = i;
    while (i < s.len) : (i += 1) {
        if (s[i] == s[0]) {
            line.* = trim(s[i + 1 ..]);
            if (start == 1) return s[1..i];
            try bytes.appendSlice(a, s[start..i]);
            return bytes.items;
        }
        if (s[i] != '\\') continue;
        try bytes.appendSlice(a, s[start..i]);
        i += 1;
        if (i == s.len) return error.UnsupportedSyntax;
        try bytes.append(a, switch (s[i]) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'b' => 8,
            'f' => 12,
            'v' => 11,
            '0' => 0,
            else => s[i],
        });
        start = i + 1;
    }
    return error.UnsupportedSyntax;
}
fn parse(a: A, source: Str) !Model {
    if (source.len > 2 * 1024 * 1024) return error.UnsupportedSyntax;
    var m = Model{};
    const input = try Label.input(try configure(source, &m));
    if (!starts(u8, input.body, "cynefin-beta")) return error.UnsupportedSyntax;
    var lines = std.mem.splitScalar(u8, input.body[if (starts(u8, input.body, "cynefin-beta:")) @as(usize, 13) else 12..], '\n');
    var current: ?usize = null;
    var count: usize = 0;
    while (lines.next()) |raw| {
        var line = trim(raw);
        while (line.len > 0 and !starts(u8, line, "%%")) {
            count += 1;
            if (count > 16384) return error.UnsupportedSyntax;
            if (line[0] == '"' or line[0] == '\'') {
                const index = current orelse return error.UnsupportedSyntax;
                try m.items[index].append(a, try quoted(a, &line));
                continue;
            }
            current = null;
            if (starts(u8, line, "title ") or starts(u8, line, "title\t")) {
                m.title = trim(line[6..]);
                break;
            }
            if (starts(u8, line, "accTitle:")) {
                m.accTitle = trim(line[9..]);
                break;
            }
            if (starts(u8, line, "accDescr:")) {
                m.accDescr = trim(line[9..]);
                break;
            }
            const from = try domain(&line);
            if (!starts(u8, line, "-->")) {
                current = from;
                m.items[from].clearRetainingCapacity();
                continue;
            }
            line = trim(line[3..]);
            const to = try domain(&line);
            var text: Str = "";
            if (starts(u8, line, ":")) {
                line = trim(line[1..]);
                text = try quoted(a, &line);
            }
            if (line.len != 0 and !starts(u8, line, "%%")) return error.UnsupportedSyntax;
            if (from != to) try m.edges.append(a, .{ .from = from, .to = to, .text = text });
            break;
        }
    }
    return m;
}
const Badge = struct { text: Str, label: Label, w: f64, h: f64, overflow: bool };
const Point = struct { x: f64, y: f64 };
const Block = struct {
    index: usize,
    title: Label,
    sub: [2]Label,
    badges: []Badge,
    w: f64 = 0,
    h: f64 = 0,
    center: Point = undefined,
    fn include(b: *Block, l: Label) void {
        b.w = @max(b.w, l.w);
        b.h += l.h;
    }
    fn init(a: A, i: usize, items: []const Str, descriptions: bool) !Block {
        const n = if (i == 4) @min(4, items.len) else items.len;
        var b = Block{ .index = i, .title = try Label.init(a, titles[i], 16, 4000, 1), .sub = .{ try Label.init(a, actions[i], 13, 4000, 2), try Label.init(a, practices[i], 13, 4000, 2) }, .badges = try a.alloc(Badge, n) };
        if (!descriptions) b.sub = @splat(.{});
        b.include(b.title);
        for (b.sub) |s| b.include(s);
        if (n > 0) b.h += 4;
        for (b.badges, 0..) |*badge, j| {
            const overflow = i == 4 and j == 3;
            const text = if (overflow) try std.fmt.allocPrint(a, "+{d} more", .{items.len - 3}) else items[j];
            const label = try Label.init(a, text, 14, 200, 0);
            badge.* = .{ .text = try Label.decode(a, text), .label = label, .w = label.w + 20, .h = @max(label.h, 21) + 8, .overflow = overflow };
            b.w = @max(b.w, badge.w);
            b.h += 6 + badge.h;
        }
        return b;
    }
    fn draw(b: Block, o: *W) !void {
        const x = b.center.x;
        var y = b.center.y - b.h / 2;
        try o.print("<g class=\"pele-cynefin-domain\" data-id=\"{s}\">", .{names[b.index]});
        try b.title.draw(o, x, y + b.title.h / 2, " class=\"pele-label\" font-weight=\"var(--_hw)\"");
        y += b.title.h;
        for (b.sub) |s| {
            try s.draw(o, x, y + s.h / 2, " class=\"pele-cynefin-subtitle\" font-size=\"13\" font-style=\"italic\" fill=\"var(--_m)\"");
            y += s.h;
        }
        y += 4;
        for (b.badges) |item| {
            y += 6;
            if (item.overflow) try o.writeAll("<g class=\"pele-node pele-cynefin-overflow\">") else {
                try o.writeAll("<g class=\"pele-node\" data-id=\"");
                try svg.escape(o, item.text);
                try o.writeAll("\">");
            }
            try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_bg)\" stroke=\"var(--_b)\"", .{ x - item.w / 2, y, item.w, item.h });
            if (item.overflow) try o.writeAll(" stroke-dasharray=\"3 2\"");
            try o.writeAll(" style=\"rx:var(--_r)\"/>");
            const attrs = " class=\"pele-label\" font-size=\"14\"";
            try item.label.draw(o, x, y + item.h / 2, if (item.overflow) attrs ++ " fill=\"var(--_m)\"" else attrs);
            try o.writeAll("</g>");
            y += item.h;
        }
        try o.writeAll("</g>");
    }
};
fn random(seed: u32) f64 {
    var t = seed +% 0x6d2b79f5;
    t = (t ^ (t >> 15)) *% (t | 1);
    t ^= t +% ((t ^ (t >> 7)) *% (t | 61));
    return f(t ^ (t >> 14)) / 4294967296;
}
fn orient(along: f64, across: f64, vertical: bool) Point {
    return if (vertical) .{ .x = across, .y = along } else .{ .x = along, .y = across };
}
fn wave(from: f64, to: f64, center: f64, seed: u32, vertical: bool, pin_start: bool, amp: f64) [13]Point {
    var points: [13]Point = undefined;
    var prev: f64 = 0;
    var last: f64 = 0;
    for (0..5) |i| {
        const j: u32 = @intCast(i);
        const along = from + f(i) * ((to - from) / 4);
        const across = if ((i == 0 and pin_start) or (i == 4 and !pin_start)) center else center + random(seed +% j * @as(u32, if (vertical) 17 else 23)) * amp * 2 - amp;
        points[i * 3] = orient(along, across, vertical);
        if (i > 0) {
            const offset = @as(f64, if (i % 2 == 1) 1.5 else -1.5) * amp * random(seed +% (j - 1) * @as(u32, if (vertical) 31 else 37) +% @as(u32, if (vertical) 7 else 11));
            const mid = (last + along) / 2;
            points[i * 3 - 2] = orient(mid, prev + offset, vertical);
            points[i * 3 - 1] = orient(mid, across - offset, vertical);
        }
        prev = across;
        last = along;
    }
    return points;
}
fn at(o: *W, command: u8, p: Point) !void {
    try o.writeByte(command);
    try coords(o, "#,#", .{ p.x, p.y });
}
fn cubic(o: *W, points: []const Point, reverse: bool) !void {
    for (1..points.len) |i| try at(o, if (i % 3 == 1) 'C' else ' ', points[if (reverse) points.len - 1 - i else i]);
}
fn regions(o: *W, cfg: Config, mid: Point, y: f64, w: f64, h: f64, rx: f64, ry: f64) !void {
    var seed: u32 = 0;
    for ("pele") |ch| seed = seed *% 31 +% ch;
    if (cfg.seed != 0) seed = cfg.seed;
    const x = mid.x;
    const cy = mid.y;
    const right = 8 + 2 * w;
    const bottom = y + 2 * h;
    const fold = wave(y, cy, x, seed, true, false, cfg.amplitude);
    const west = wave(8, x, cy, seed +% 100, false, false, cfg.amplitude);
    const east = wave(x, right, cy, seed +% 200, false, true, cfg.amplitude);
    const amp = 2 * w * 0.03;
    const dh = bottom - cy;
    const drop = [_]Point{ mid, .{ .x = x + amp, .y = cy + dh * 0.2 }, .{ .x = x - amp * 1.5, .y = cy + dh * 0.55 }, .{ .x = x + amp * 0.5, .y = cy + dh * 0.75 }, .{ .x = x - amp, .y = cy + dh * 0.85 }, .{ .x = x + amp * 0.3, .y = cy + dh * 0.95 }, .{ .x = x, .y = bottom } };
    try o.writeAll("<g class=\"pele-cynefin-regions\">");
    for (0..4) |i| {
        try o.print("<path class=\"pele-cynefin-region\" data-id=\"{s}\" d=\"", .{names[i]});
        switch (i) {
            0 => {
                try coords(o, "M8,#", .{y});
                try at(o, 'L', fold[0]);
                try cubic(o, &fold, false);
                try cubic(o, &west, true);
            },
            1 => {
                try at(o, 'M', fold[0]);
                try coords(o, "L#,#", .{ right, y });
                try at(o, 'L', east[12]);
                try cubic(o, &east, true);
                try cubic(o, &fold, true);
            },
            2 => {
                try at(o, 'M', west[0]);
                try cubic(o, &west, false);
                try cubic(o, &drop, false);
                try coords(o, "L8,#", .{bottom});
            },
            else => {
                try at(o, 'M', east[0]);
                try cubic(o, &east, false);
                try coords(o, "L#,#", .{ right, bottom });
                try at(o, 'L', drop[6]);
                try cubic(o, &drop, true);
            },
        }
        try o.print("Z\" fill=\"{s}\" fill-opacity=\"0.14\"/>", .{colors[i]});
    }
    try o.writeAll("</g><g class=\"pele-cynefin-boundaries\" fill=\"none\" stroke=\"var(--_b)\" stroke-dasharray=\"6 3\">");
    for ([_][]const Point{ &fold, &west, &east }) |points| {
        try o.writeAll("<path d=\"");
        try at(o, 'M', points[0]);
        try cubic(o, points, false);
        try o.writeAll("\"/>");
    }
    try o.writeAll("<path class=\"pele-cynefin-cliff\" d=\"");
    try at(o, 'M', mid);
    try cubic(o, &drop, false);
    try o.writeAll("\" stroke=\"var(--_l)\" stroke-width=\"2\" stroke-dasharray=\"none\" stroke-linecap=\"round\"/></g>");
    for (0..2) |i| {
        try o.writeAll(if (i == 0) "<path d=\"" else "<path class=\"pele-cynefin-region\" data-id=\"confusion\" d=\"");
        try coords(o, "M#,#A#,# 0 1,1 #,#A#,# 0 1,1 #,#Z", .{ x - rx, cy, rx, ry, x + rx, cy, rx, ry, x - rx, cy });
        if (i == 0) try o.writeAll("\" fill=\"var(--_bg)\"/>") else try o.print("\" fill=\"{s}\" fill-opacity=\"0.18\" stroke=\"var(--_b)\" stroke-dasharray=\"4 2\"/>", .{colors[4]});
    }
}
fn sq(x: f64) f64 {
    return x * x;
}
fn length(x: f64, y: f64) f64 {
    const n = @sqrt(x * x + y * y);
    return if (n == 0) 1 else n;
}
const Curve = struct {
    start: Point,
    control: Point,
    end: Point,
    rx: f64,
    ry: f64,
    fn eval(c: Curve, t: f64, u: f64) Point {
        const left = (1 - t) * (1 - u);
        const right = t * u;
        const middle = (1 - t) * u + t * (1 - u);
        return .{ .x = left * c.start.x + middle * c.control.x + right * c.end.x, .y = left * c.start.y + middle * c.control.y + right * c.end.y };
    }
    fn inside(c: Curve, b: Block, t: f64) bool {
        const p = c.eval(t, t);
        const x = p.x - b.center.x;
        const y = p.y - b.center.y;
        if (b.index == 4) return sq(x / (c.rx + 4)) + sq(y / (c.ry + 4)) <= 1;
        return @abs(x) <= b.w / 2 + 8 and @abs(y) <= b.h / 2 + 8;
    }
    fn crossing(c: Curve, b: Block, index: *usize, leaving: bool) ?f64 {
        while (index.* <= 48 and c.inside(b, f(index.*) / 48) == leaving) index.* += 1;
        if (index.* > 48) return null;
        var lo = f(index.* - 1) / 48;
        var hi = f(index.*) / 48;
        for (0..16) |_| {
            const mid = (lo + hi) / 2;
            if (c.inside(b, mid) == leaving) lo = mid else hi = mid;
        }
        return (lo + hi) / 2;
    }
};
fn transitions(a: A, o: *W, blocks: *const [5]Block, edges: []const Transition, rx: f64, ry: f64) !void {
    var seen: [5][5]usize = @splat(@splat(0));
    var started = false;
    const center = blocks[4].center;
    for (edges) |edge| {
        const from = blocks[edge.from];
        const to = blocks[edge.to];
        const repeat = &seen[@min(edge.from, edge.to)][@max(edge.from, edge.to)];
        const dx = to.center.x - from.center.x;
        const dy = to.center.y - from.center.y;
        const len = length(dx, dy);
        const mx = (to.center.x + from.center.x) / 2;
        const my = (to.center.y + from.center.y) / 2;
        const outward: f64 = if (-dy * (mx - center.x) + dx * (my - center.y) >= 0) 1 else -1;
        const nx = -dy / len * outward;
        const ny = dx / len * outward;
        const diagonal = edge.from != 4 and edge.to != 4 and @abs(dx) > 1 and @abs(dy) > 1;
        const bow = (if (diagonal) 2 * (length(rx * nx, ry * ny) + 16) else len * 0.15) + f(repeat.*) * 56;
        repeat.* += 1;
        const curve = Curve{ .start = from.center, .end = to.center, .control = .{ .x = mx + nx * bow, .y = my + ny * bow }, .rx = rx, .ry = ry };
        var step: usize = 1;
        const t = curve.crossing(from, &step, true) orelse continue;
        const u = curve.crossing(to, &step, false) orelse 1;
        const p = curve.eval(t, t);
        const q = curve.eval(t, u);
        const end = curve.eval(u, u);
        const el = length(end.x - q.x, end.y - q.y);
        const ux = (end.x - q.x) / el;
        const uy = (end.y - q.y) / el;
        if (!started) try o.writeAll("<g class=\"pele-edges\">");
        started = true;
        try o.print("<g class=\"pele-edge\" data-id=\"{s}-{s}\">", .{ names[edge.from], names[edge.to] });
        try coords(o, "<path d=\"M#,#Q#,# #,#\" fill=\"none\" stroke=\"var(--_l)\"/>", .{ p.x, p.y, q.x, q.y, end.x - ux * 7, end.y - uy * 7 });
        try Label.marker(o, end.x, end.y, ux, uy);
        if (edge.text.len > 0) {
            const l = try Label.init(a, edge.text, 13, 200, 0);
            const mid = curve.eval((t + u) / 2, (t + u) / 2);
            const away = @abs(nx) * l.w / 2 + @abs(ny) * l.h / 2 + 6;
            const half = l.w / 2 + 4;
            const tx = @min(@max(mid.x + nx * away, 8 + half), @max(center.x * 2 - 8 - half, 8 + half));
            try l.draw(o, tx, mid.y + ny * away, " class=\"pele-edge-label\" font-size=\"13\"");
        }
        try o.writeAll("</g>");
    }
    if (started) try o.writeAll("</g>");
}
pub fn render(temp: A, source: Str, out: *W) !@import("root.zig").Metadata {
    const m = try parse(temp, source);
    var blocks: [5]Block = undefined;
    var rounded = false;
    for (&blocks, 0..) |*b, i| {
        b.* = try Block.init(temp, i, m.items[i].items, m.cfg.descriptions);
        rounded = rounded or b.badges.len > 0;
    }
    const rx = @max(88, blocks[4].w * 0.71 + 8);
    const ry = @max(64, blocks[4].h * 0.71 + 6);
    var w = m.cfg.width / 2;
    var h = m.cfg.height / 2;
    for (blocks[0..4]) |b| {
        w = @max(w, b.w + 40);
        h = @max(h, b.h + 40);
    }
    for (blocks[0..4]) |b| {
        if (sq((w - b.w) / 2 / (rx + 10)) + sq((h - b.h) / 2 / (ry + 10)) >= 1) continue;
        const wider = b.w + 2 * (rx + 10);
        const taller = b.h + 2 * (ry + 10);
        if (wider * h <= w * taller) w = @max(w, wider) else h = @max(h, taller);
    }
    const title = try Label.init(temp, m.title, 16, 4000, 1);
    const y = if (title.h > 0) title.h + 20 else 8;
    const width = @ceil(@max(2 * w, title.w) + 16);
    const height = @ceil(2 * h + y + 8);
    const mid = Point{ .x = 8 + w, .y = y + h };
    blocks[4].center = mid;
    for (blocks[0..4], 0..) |*b, i| b.center = .{ .x = 8 + w * (f(i % 2) + 0.5), .y = y + h * (f(i / 2) + 0.5) };
    try Label.begin(out, "cynefin", try Label.decode(temp, m.accTitle), try Label.decode(temp, m.accDescr), width, height, .{ .title = title.h > 0, .heading = true, .radius = rounded });
    try title.draw(out, mid.x, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    try regions(out, m.cfg, mid, y, w, h, rx, ry);
    for (blocks) |b| try b.draw(out);
    try transitions(temp, out, &blocks, m.edges.items, rx, ry);
    try out.writeAll("</svg>");
    return .{ .type = "cynefin", .mermaidType = "cynefin", .width = width, .height = height };
}
test "later declarations replace items and self transitions disappear" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try parse(a, "cynefin-beta:\nclear 'old'\nclear 'new'\nclear --> clear\nclear --> chaotic");
    try std.testing.expectEqual(1, m.items[3].items.len);
    try std.testing.expectEqualStrings("new", m.items[3].items[0]);
    try std.testing.expectEqual(1, m.edges.items.len);
    try std.testing.expectError(error.UnsupportedSyntax, parse(a, "cynefin-beta\nclear 'broken"));
}

test "fourth confusion item becomes an overflow count" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const block = try Block.init(arena.allocator(), 4, &.{ "a", "b", "c", "d" }, true);
    try std.testing.expect(block.badges[3].overflow);
    try std.testing.expectEqualStrings("+1 more", block.badges[3].text);
}
