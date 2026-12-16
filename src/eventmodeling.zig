const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Label = @import("modeling_label.zig");
const measure = @import("metrics.zig").width;
const trim = Label.trim;
const f = Label.f;
const Str = []const u8;
const A = std.mem.Allocator;
const W = std.Io.Writer;
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: Str, b: Str) bool {
    return std.mem.startsWith(u8, a, b);
}
const Kind = enum {
    ui,
    processor,
    command,
    readmodel,
    event,
    fn of(word: Str) ?Kind {
        if (eq(word, "cmd")) return .command;
        if (eq(word, "pcr")) return .processor;
        if (eq(word, "evt")) return .event;
        if (eq(word, "rmo")) return .readmodel;
        return std.meta.stringToEnum(Kind, word);
    }
    fn group(k: Kind) usize {
        return switch (k) {
            .ui, .processor => 0,
            .command, .readmodel => 1,
            .event => 2,
        };
    }
    fn color(k: Kind) ?Str {
        return switch (k) {
            .ui => null,
            .processor => "var(--pele-series-7,#b279a2)",
            .event => "var(--pele-series-2,#f58518)",
            .command => "var(--pele-series-1,#4c78a8)",
            .readmodel => "var(--pele-series-3,#54a24b)",
        };
    }
};
const Lane = struct {
    order: usize,
    text: Str,
    label: Label,
    right: f64 = -std.math.inf(f64),
    y: f64 = 0,
    h: f64 = 0,
    fn before(_: void, l: *Lane, r: *Lane) bool {
        return l.order < r.order;
    }
};
const Frame = struct {
    id: Str,
    kind: Kind,
    reset: bool,
    lane: *Lane,
    name: Str,
    label: Label,
    sources: std.ArrayList(usize) = .empty,
    ref: Str = "",
    data: Str = "",
    rows: Rows = .{},
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
};
const Card = struct { id: Str, text: Str, spec: bool, label: Label = .{}, rows: Rows = .{}, y: f64 = 0, w: f64 = 0, h: f64 = 0 };
const Model = struct {
    frames: std.ArrayList(Frame) = .empty,
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    lanes: std.ArrayList(*Lane) = .empty,
    groups: [3]std.StringHashMapUnmanaged(*Lane) = @splat(.empty),
    next: [3]usize = @splat(1),
    data: std.StringHashMapUnmanaged(Str) = .empty,
    cards: [2]std.ArrayList(Card) = @splat(.empty),
    title: Str = "",
    fn lane(m: *Model, a: A, g: usize, ns: Str) !*Lane {
        const found = try m.groups[g].getOrPut(a, ns);
        if (found.found_existing) return found.value_ptr.*;
        const labels = [_]Str{ "UI/Automation", "Command/Read Model", "Events" };
        const prefixes = [_]Str{ "UI/A: ", "C/RM: ", "Stream: " };
        const name = if (ns.len == 0) labels[g] else try std.mem.concat(a, u8, &.{ prefixes[g], ns });
        const band = try a.create(Lane);
        band.* = .{ .order = g * 100 + (if (ns.len > 0) m.next[g] else 0), .text = name, .label = try Label.init(a, name, 13, 4000, 1) };
        if (ns.len > 0) m.next[g] += 1;
        found.value_ptr.* = band;
        try m.lanes.append(a, band);
        return band;
    }
};
const Cursor = struct {
    rest: Str,
    fn skip(c: *Cursor) !void {
        while (true) {
            c.rest = std.mem.trimStart(u8, c.rest, " \t\r\n");
            if (starts(c.rest, "//") or starts(c.rest, "%%")) c.rest = c.rest[std.mem.findScalar(u8, c.rest, '\n') orelse c.rest.len ..] else if (starts(c.rest, "/*")) {
                const end = std.mem.find(u8, c.rest[2..], "*/") orelse return error.UnsupportedSyntax;
                c.rest = c.rest[end + 4 ..];
            } else break;
        }
    }
    fn take(c: *Cursor, token: Str) !bool {
        try c.skip();
        if (!starts(c.rest, token)) return false;
        c.rest = c.rest[token.len..];
        return true;
    }
    fn expect(c: *Cursor, token: Str) !void {
        if (!try c.take(token)) return error.UnsupportedSyntax;
    }
    fn word(c: *Cursor) !Str {
        try c.skip();
        const s = c.rest;
        if (s.len == 0 or std.ascii.isDigit(s[0])) return error.UnsupportedSyntax;
        var n: usize = 0;
        while (n < s.len and (std.ascii.isAlphanumeric(s[n]) or s[n] == '_')) n += 1;
        if (n == 0) return error.UnsupportedSyntax;
        c.rest = s[n..];
        return s[0..n];
    }
    fn id(c: *Cursor) !Str {
        try c.skip();
        const s = c.rest;
        var n: usize = 0;
        while (n < s.len and std.ascii.isDigit(s[n])) n += 1;
        if (n == 0 or n > 3) return error.UnsupportedSyntax;
        c.rest = s[n..];
        return s[0..n];
    }
    fn qualified(c: *Cursor, a: A) !Str {
        const first = try c.word();
        if (!try c.take(".")) return first;
        var result: std.ArrayList(u8) = .empty;
        try result.appendSlice(a, first);
        while (true) {
            try result.append(a, '.');
            try result.appendSlice(a, try c.word());
            if (!try c.take(".")) break;
        }
        return result.items;
    }
    fn dataType(c: *Cursor) !bool {
        if (!try c.take("`")) return false;
        const typ = try c.word();
        try c.expect("`");
        for ([_]Str{ "json", "jsobj", "figma", "salt", "uri", "md", "html", "text" }) |t| if (eq(t, typ)) return true;
        return error.UnsupportedSyntax;
    }
    fn inlineValue(c: *Cursor) !Str {
        const required = try c.dataType();
        try c.skip();
        const s = c.rest;
        const end: u8 = if (s.len > 0) switch (s[0]) {
            '{' => '}',
            '\'', '"' => s[0],
            else => 0,
        } else 0;
        if (end == 0) {
            if (required) return error.UnsupportedSyntax;
            return "";
        }
        const line = s[0 .. std.mem.findScalar(u8, s, '\n') orelse s.len];
        const close = std.mem.findScalarLast(u8, line, end) orelse return error.UnsupportedSyntax;
        if (close == 0) return error.UnsupportedSyntax;
        c.rest = s[close + 1 ..];
        return trim(line[1..close]);
    }
    fn block(c: *Cursor, a: A) !Str {
        _ = try c.dataType();
        try c.expect("{");
        const start = std.mem.findScalar(u8, c.rest, '\n') orelse return error.UnsupportedSyntax;
        if (trim(c.rest[0..start]).len > 0) return error.UnsupportedSyntax;
        const end = std.mem.find(u8, c.rest, "\n}") orelse return error.UnsupportedSyntax;
        const raw = c.rest[@min(start + 1, end)..end];
        c.rest = c.rest[end + 2 ..];
        var lines = std.mem.splitScalar(u8, raw, '\n');
        var indent = raw.len;
        while (lines.next()) |line| if (trim(line).len > 0) {
            indent = @min(indent, line.len - std.mem.trimStart(u8, line, " \t").len);
        };
        lines.reset();
        var result: std.ArrayList(u8) = .empty;
        while (lines.next()) |line| {
            try result.appendSlice(a, std.mem.trimEnd(u8, line[@min(indent, line.len)..], " \t\r"));
            try result.append(a, '\n');
        }
        return std.mem.trim(u8, result.items, "\n");
    }
    fn statements(c: *Cursor, a: A, result: *std.ArrayList(u8), prefix: Str) !void {
        try result.appendSlice(a, prefix);
        var first = true;
        while (true) {
            var look = c.*;
            const kind = look.word() catch break;
            if (Kind.of(kind) == null) break;
            c.* = look;
            if (!first) try result.appendSlice(a, ", ");
            first = false;
            try result.appendSlice(a, try c.word());
        }
        if (first) return error.UnsupportedSyntax;
    }
};
fn parse(a: A, source: Str) !Model {
    const input = try Label.input(source);
    var m = Model{ .title = input.title };
    var c = Cursor{ .rest = input.body };
    if (!eq(try c.word(), "eventmodeling")) return error.UnsupportedSyntax;
    var count: usize = 0;
    while (true) {
        try c.skip();
        if (c.rest.len == 0) break;
        count += 1;
        if (count > 8192) return error.UnsupportedSyntax;
        const token = try c.word();
        if (eq(token, "entity")) {
            _ = try c.qualified(a);
            continue;
        }
        if (eq(token, "data")) {
            const name = try c.word();
            const data = try c.block(a);
            const entry = try m.data.getOrPut(a, name);
            if (!entry.found_existing) entry.value_ptr.* = data;
            continue;
        }
        if (eq(token, "note") or eq(token, "gwt")) {
            const id = try c.id();
            const spec = eq(token, "gwt");
            var text: Str = undefined;
            if (spec) {
                var result: std.ArrayList(u8) = .empty;
                try c.expect("given");
                try c.statements(a, &result, "Given  ");
                if (try c.take("when")) try c.statements(a, &result, "\nWhen  ");
                try c.expect("then");
                try c.statements(a, &result, "\nThen  ");
                text = result.items;
            } else text = try c.block(a);
            try m.cards[@intFromBool(spec)].append(a, .{ .id = id, .spec = spec, .text = text });
            continue;
        }
        const reset = eq(token, "rf") or eq(token, "resetframe");
        if (!reset and !eq(token, "tf") and !eq(token, "timeframe")) return error.UnsupportedSyntax;
        const id = try c.id();
        if (m.ids.contains(id)) return error.UnsupportedSyntax;
        const kind = Kind.of(try c.word()) orelse return error.UnsupportedSyntax;
        const entity = try c.qualified(a);
        var name = entity;
        var ns: Str = "";
        if (std.mem.findScalar(u8, entity, '.')) |dot| if (std.mem.findScalar(u8, entity[dot + 1 ..], '.') == null) {
            ns = entity[0..dot];
            name = entity[dot + 1 ..];
        };
        const band = try m.lane(a, kind.group(), ns);
        var frame = Frame{ .id = id, .kind = kind, .reset = reset, .lane = band, .name = name, .label = try Label.init(a, name, 14, 4000, 1) };
        var explicit = false;
        // One to three decimal digits, preserving leading zeros.
        var seen: std.bit_set.Static(10 + 100 + 1000) = .empty;
        while (try c.take("->>")) {
            explicit = true;
            if (m.ids.get(try c.id())) |index| seen.set(index);
        }
        if (explicit) {
            var it = seen.iterator(.{});
            while (it.next()) |index| try frame.sources.append(a, index);
        } else if (!reset) {
            var j = m.frames.items.len;
            while (j > 0) {
                j -= 1;
                if (m.frames.items[j].lane != band) {
                    try frame.sources.append(a, j);
                    break;
                }
            }
        }
        if (try c.take("[[")) {
            frame.ref = try c.word();
            try c.expect("]]");
        }
        frame.data = try c.inlineValue();
        try m.ids.put(a, id, m.frames.items.len);
        try m.frames.append(a, frame);
    }
    std.mem.sort(*Lane, m.lanes.items, {}, Lane.before);
    return m;
}
const Rows = struct {
    lines: std.ArrayList(Str) = .empty,
    width: f64 = 0,
    fn append(r: *Rows, a: A, line: Str, mono: bool) !void {
        if (r.lines.items.len >= 16384) return error.UnsupportedSyntax;
        try r.lines.append(a, line);
        r.width = @max(r.width, measure(line, if (mono) 12 else 13, if (mono) 4 else 0));
    }
    fn init(a: A, text: Str, mono: bool) !Rows {
        var r = Rows{};
        const limit: usize = if (mono) 48 else 80;
        var lines = std.mem.splitScalar(u8, try Label.decode(a, text), '\n');
        while (lines.next()) |line| {
            var start: usize = 0;
            var n: usize = 0;
            for (line, 0..) |byte, i| {
                if (byte & 0xc0 == 0x80) continue;
                if (n == limit) {
                    try r.append(a, line[start..i], mono);
                    start = i;
                    n = 0;
                }
                n += 1;
            }
            try r.append(a, line[start..], mono);
        }
        return r;
    }
    fn draw(r: Rows, o: *W, x: f64, y: f64, mono: bool) !void {
        var started = false;
        const step: f64 = if (mono) 17 else 20;
        for (r.lines.items, 0..) |line, i| {
            if (line.len == 0) continue;
            if (!started) {
                try o.writeAll(if (mono) "<text class=\"pele-em-data\" font-family=\"var(--_fm)\" font-size=\"12\" xml:space=\"preserve\">" else "<text font-size=\"13\" xml:space=\"preserve\">");
                started = true;
            }
            try coords(o, "<tspan x=\"#\" y=\"#\">", .{ x, y + f(i) * step });
            try svg.escape(o, line);
            try o.writeAll("</tspan>");
        }
        if (started) try o.writeAll("</text>");
    }
};
const Layout = struct { title: Label, width: f64, height: f64, laneWidth: f64 };
fn layout(a: A, m: *Model) !Layout {
    var column: f64 = 0;
    for (m.lanes.items) |lane| column = @max(column, lane.label.w);
    column += 24;
    var content: f64 = 0;
    // A shared data block or frame name may be expanded many times.
    var budget: usize = 2 * 1024 * 1024;
    var rows: usize = 0;
    for (m.frames.items, 0..) |*item, i| {
        const band = item.lane;
        if (m.data.get(item.ref)) |text| item.data = text;
        if (item.data.len > budget) return error.UnsupportedSyntax;
        budget -= item.data.len;
        if (item.data.len > 0) item.rows = try Rows.init(a, item.data, true);
        rows += item.rows.lines.items.len;
        if (rows > 65536) return error.UnsupportedSyntax;
        item.w = @max(96, @max(item.label.w, item.rows.width) + 24);
        item.h = 20 + item.label.h + (if (item.rows.lines.items.len > 0) 6 + f(item.rows.lines.items.len) * 17 else 0);
        if (i != 0) {
            const previous = m.frames.items[i - 1];
            const stagger = previous.x + @max(previous.w / 2, previous.w - 80);
            item.x = if (previous.lane == band) band.right + 16 else @max(stagger, band.right + 16);
        }
        band.right = item.x + item.w;
        band.h = @max(band.h, item.h);
        content = @max(content, band.right);
    }
    const laneWidth = column + content + 12;
    const title = try Label.init(a, m.title, 16, 4000, 1);
    var bottom: f64 = if (title.h > 0) title.h + 20 else 8;
    var width = title.w;
    if (m.lanes.items.len > 0) width = @max(width, laneWidth);
    for (m.lanes.items, 0..) |lane, i| {
        if (i > 0) bottom += 8;
        lane.y = bottom;
        lane.h += 24;
        bottom += lane.h;
    }
    for (m.frames.items) |*item| {
        item.x += 8 + column;
        item.y = item.lane.y + (item.lane.h - item.h) / 2;
    }
    var gap = m.lanes.items.len > 0;
    for (m.cards) |cards| for (cards.items) |*card| {
        const name = if (m.ids.get(card.id)) |index| m.frames.items[index].name else "";
        if (name.len > budget) return error.UnsupportedSyntax;
        budget -= name.len;
        const heading = try std.mem.concat(a, u8, &.{ if (card.spec) "Given / When / Then" else "Note", " · ", card.id, if (name.len > 0) " " else "", name });
        card.label = try Label.init(a, heading, 13, 4000, 1);
        card.rows = try Rows.init(a, card.text, false);
        card.w = @max(card.label.w, card.rows.width) + 24;
        card.h = 20 + card.label.h + f(card.rows.lines.items.len) * 20;
        if (gap) bottom += 8;
        gap = true;
        card.y = bottom;
        bottom += card.h;
        width = @max(width, card.w);
    };
    return .{ .title = title, .width = @ceil(width + 16), .height = @ceil(bottom + 8), .laneWidth = laneWidth };
}
const rounded = " style=\"rx:var(--_r)\"/>";
fn rect(o: *W, x: f64, y: f64, w: f64, h: f64) !void {
    try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, w, h });
}
fn drawLane(o: *W, lane: *Lane, width: f64) !void {
    try o.writeAll("<g class=\"pele-cluster pele-em-lane\" data-id=\"");
    try svg.escape(o, lane.text);
    try o.writeAll("\">");
    try rect(o, 8, lane.y, width, lane.h);
    try o.writeAll(" fill=\"var(--_s)\"" ++ rounded);
    try lane.label.draw(o, 20 + lane.label.w / 2, lane.y + lane.h / 2, " class=\"pele-cluster-label\" font-size=\"13\" font-weight=\"var(--_hw)\" fill=\"var(--_m)\"");
    try o.writeAll("</g>");
}
fn drawFrame(o: *W, item: Frame) !void {
    try o.print("<g class=\"pele-node pele-em-{s}{s}\" data-id=\"{s}\">", .{ @tagName(item.kind), if (item.reset) " pele-em-reset" else "", item.id });
    try rect(o, item.x, item.y, item.w, item.h);
    if (item.kind.color()) |color| {
        try o.writeAll(" fill=\"var(--_bg)\"" ++ rounded);
        try rect(o, item.x, item.y, item.w, item.h);
        try o.print(" fill=\"{s}\" fill-opacity=\"0.22\" stroke=\"{s}\"" ++ rounded, .{ color, color });
    } else try o.writeAll(" fill=\"var(--_bg)\" stroke=\"var(--_b)\"" ++ rounded);
    try item.label.draw(o, item.x + item.w / 2, item.y + 10 + item.label.h / 2, " class=\"pele-label\" font-size=\"14\" font-weight=\"var(--_hw)\"");
    try item.rows.draw(o, item.x + 12, item.y + 10 + item.label.h + 6 + 8.5 + 12 * 0.35, true);
    try o.writeAll("</g>");
}
fn drawCard(o: *W, card: Card) !void {
    try o.print("<g class=\"pele-em-{s}\" data-id=\"{s}\">", .{ if (card.spec) "specification" else "note", card.id });
    try rect(o, 8, card.y, card.w, card.h);
    try o.writeAll(" fill=\"var(--_bg)\" stroke=\"var(--_b)\"" ++ rounded);
    try card.label.draw(o, 20 + card.label.w / 2, card.y + 10 + card.label.h / 2, " font-size=\"13\" font-weight=\"var(--_hw)\"");
    try card.rows.draw(o, 20, card.y + 10 + card.label.h + 10 + 13 * 0.35, false);
    try o.writeAll("</g>");
}
fn edge(o: *W, s: Frame, t: Frame) !void {
    try o.print("<g class=\"pele-edge\" data-id=\"{s}-{s}\"><path d=\"", .{ s.id, t.id });
    const style = "\" fill=\"none\" stroke=\"var(--_l)\"/>";
    if (s.lane == t.lane) {
        try coords(o, "M#,#L#,#" ++ style, .{ s.x + s.w, s.y + s.h / 2, t.x - 7, t.y + t.h / 2 });
        try Label.marker(o, t.x, t.y + t.h / 2, 1, 0);
    } else {
        const down = t.y > s.y;
        const dir: f64 = if (down) 1 else -1;
        const from = @max(s.x, t.x);
        const to = @min(s.x + s.w, t.x + t.w);
        const sx = if (to - from >= 16) (from + to) / 2 else s.x + s.w - 24;
        const tx = if (to - from >= 16) sx else t.x + 24;
        const sy = if (down) s.y + s.h else s.y;
        const ty = if (down) t.y else t.y + t.h;
        const end = ty - dir * 7;
        const mid = (sy + end) / 2;
        if (sx == tx) try coords(o, "M#,#V#" ++ style, .{ sx, sy, end }) else try coords(o, "M#,#C#,# #,# #,#" ++ style, .{ sx, sy, sx, mid, tx, mid, tx, end });
        try Label.marker(o, tx, ty, 0, dir);
    }
    try o.writeAll("</g>");
}
pub fn render(temp: A, source: Str, out: *W) !@import("root.zig").Metadata {
    var m = try parse(temp, source);
    const box = try layout(temp, &m);
    const has_content = m.lanes.items.len + m.cards[0].items.len + m.cards[1].items.len > 0;
    try svg.begin(out, "eventmodeling", box.width, box.height, .{ .title = box.title.h > 0, .radius = has_content, .heading = has_content });
    try box.title.draw(out, box.width / 2, 8 + box.title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    for (m.lanes.items) |lane| try drawLane(out, lane, box.laneWidth);
    for (m.frames.items) |item| for (item.sources.items) |source_index| {
        try edge(out, m.frames.items[source_index], item);
    };
    for (m.frames.items) |item| try drawFrame(out, item);
    for (m.cards) |cards| for (cards.items) |card| {
        try drawCard(out, card);
    };
    try out.writeAll("</svg>");
    return .{ .type = "eventmodeling", .mermaidType = "eventmodeling", .width = box.width, .height = box.height };
}
test "explicit references follow frame order and suppress implicit edges" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = try parse(a, "eventmodeling\nrf 02 evt A\nrf 01 evt B\ntf 03 ui C ->> 01 ->> 02 ->> 01\ntf 04 cmd D ->> 05");
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, model.frames.items[2].sources.items);
    try std.testing.expectEqual(0, model.frames.items[3].sources.items.len);
    try std.testing.expectError(error.UnsupportedSyntax, parse(a, "eventmodeling tf 1 cmd A tf 1 ui B"));
    try std.testing.expectError(error.UnsupportedSyntax, parse(a, "eventmodeling note 01 {\nunfinished"));
}
