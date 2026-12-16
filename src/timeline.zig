const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const l = @import("timeline_label.zig");
const f = l.f;
const trim = l.trim;
const Text = []const u8;
const Writer = std.Io.Writer;
const Label = l.Label;
const Item = struct { raw: Text, label: Label = .{} };
const Period = struct { item: Item, events: std.ArrayList(Item) = .empty };
const Group = struct { name: Text, start: usize, count: usize = 0, label: Label = .{}, width: f64 = 0 };
const Palette = struct {
    colors: [8]Text = @splat(""),
    fn set(self: *Palette, line: Text) !void {
        if (line.len < 8 or !std.ascii.isDigit(line[6]) or line[6] > '7' or line[7] != ':') return;
        const value = std.mem.trim(u8, trim(line[8..]), "'\"");
        if ((value.len != 7 and value.len != 4) or value[0] != '#') return error.UnsupportedSyntax;
        for (value[1..]) |c| if (!std.ascii.isHex(c)) return error.UnsupportedSyntax;
        self.colors[line[6] - '0'] = value;
    }
    fn ink(self: Palette, index: ?usize) Text {
        const value = self.colors[(index orelse return " fill=\"var(--_bg)\"") % 8];
        if (value.len == 0) return " fill=\"var(--_bg)\"";
        const n = (value.len - 1) / 3;
        var lum: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |k, i| {
            const v = f(std.fmt.parseInt(u8, value[1 + i * n ..][0..n], 16) catch unreachable) / @as(f64, if (n == 1) 15 else 255);
            lum += k * (if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4));
        }
        return if (lum > 0.2086) " fill=\"var(--pele-fg-on-light,#1f1f1f)\"" else " fill=\"var(--pele-fg-on-dark,#fff)\"";
    }
    fn begin(self: Palette, out: *Writer, w: f64, h: f64, style: svg.Style) !void {
        var buf: [2048]u8 = undefined;
        var header = Writer.fixed(&buf);
        try svg.begin(&header, "timeline", w, h, style);
        const s = header.buffered();
        const pos = std.mem.find(u8, s, "\" fill=\"") orelse unreachable;
        try out.writeAll(s[0..pos]);
        for (self.colors, 1..) |color, i| if (color.len != 0) {
            try out.print(";--pele-series-{d}:{s}", .{ i, color });
        };
        try out.writeAll(s[pos..]);
    }
};
fn open(out: *Writer, kind: Text, id: Text) !void {
    try out.print("<g class=\"{s}\" data-id=\"", .{kind});
    try svg.escape(out, trim(id));
    try out.writeAll("\">");
}
fn box(out: *Writer, label: Label, x: f64, y: f64, w: f64, h: f64, color: Text, ink: Text) !void {
    try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, w, h });
    try out.print(" fill=\"{s}\"{s} style=\"rx:var(--_r)\"/>", .{ color, if (ink.len == 0) " fill-opacity=\"0.16\"" else "" });
    var buf: [120]u8 = undefined;
    const attrs = if (label.bold) try std.fmt.bufPrint(&buf, " font-weight=\"var(--_hw)\"{s}", .{ink}) else if (ink.len == 0) " font-size=\"14\"" else ink;
    try label.draw(out, x + w / 2, y + h / 2, attrs);
}
fn eventHeight(label: Label) f64 {
    return @max(21, label.height) + 16;
}
fn chip(label: Label) f64 {
    return @max(24, label.height) + 16;
}
pub fn render(a: std.mem.Allocator, source: Text, out: *Writer) !@import("root.zig").Metadata {
    if (source.len > 200000) return error.UnsupportedSyntax;
    var groups: std.ArrayList(Group) = .empty;
    var periods: std.ArrayList(Period) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var front = false;
    var head = false;
    var down = false;
    var titleText: Text = "";
    var palette: Palette = .{};
    var mono = false;
    var sections: usize = 0;
    var events: usize = 0;
    while (lines.next()) |raw| {
        var line = trim(raw);
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!head and std.mem.eql(u8, line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (std.mem.startsWith(u8, line, "cScale")) try palette.set(line);
            if (std.mem.startsWith(u8, line, "disableMulticolor:")) mono = std.mem.eql(u8, trim(line[18..]), "true");
            if (std.mem.startsWith(u8, line, "title:")) titleText = std.mem.trim(u8, trim(line[6..]), "'\"");
            continue;
        }
        if (!head) {
            var words = std.mem.tokenizeAny(u8, line, " \t");
            if (!std.ascii.eqlIgnoreCase(words.next() orelse return error.UnsupportedSyntax, "timeline")) return error.UnsupportedSyntax;
            if (words.next()) |dir| {
                down = std.ascii.eqlIgnoreCase(dir, "TD");
                if (!down and !std.ascii.eqlIgnoreCase(dir, "LR")) return error.UnsupportedSyntax;
            }
            if (words.next() != null) return error.UnsupportedSyntax;
            head = true;
            continue;
        }
        if (std.ascii.startsWithIgnoreCase(line, "title ")) {
            titleText = trim(line[6..]);
            continue;
        }
        if (std.ascii.eqlIgnoreCase(line, "title")) continue;
        if (std.ascii.startsWithIgnoreCase(line, "accTitle:") or std.ascii.startsWithIgnoreCase(line, "accDescr:")) return error.UnsupportedSyntax;
        if (groups.items.len + periods.items.len + events > 8192) return error.UnsupportedSyntax;
        if (std.ascii.startsWithIgnoreCase(line, "section ")) {
            try groups.append(a, .{ .name = trim(line[8..]), .start = periods.items.len });
            sections += 1;
            continue;
        }
        if (line[0] != ':') {
            const end = std.mem.findScalar(u8, line, ':') orelse line.len;
            if (groups.items.len == 0) try groups.append(a, .{ .name = "", .start = 0 });
            groups.items[groups.items.len - 1].count += 1;
            try periods.append(a, .{ .item = .{ .raw = trim(line[0..end]) } });
            line = line[end..];
        }
        while (line.len > 0) {
            if (periods.items.len == 0 or line.len < 3 or !std.ascii.isWhitespace(line[1]) or events >= 8192) return error.UnsupportedSyntax;
            var end: usize = 2;
            while (end < line.len) : (end += 1) {
                if (line[end] == ':' and end + 1 < line.len and std.ascii.isWhitespace(line[end + 1])) break;
            }
            try periods.items[periods.items.len - 1].events.append(a, .{ .raw = trim(line[2..end]) });
            events += 1;
            line = line[end..];
        }
    }
    if (!head) return error.UnsupportedSyntax;
    var tw: f64 = 152;
    var ch: f64 = 0;
    for (0..2) |pass| {
        var widest: f64 = 152;
        ch = 0;
        var overflow = false;
        for (periods.items) |*p| {
            p.item.label = try l.fit(a, p.item.raw, 16, tw, false, pass == 1);
            widest = @max(widest, p.item.label.width);
            ch = @max(ch, chip(p.item.label));
            for (p.events.items) |*e| {
                e.label = try l.fit(a, e.raw, 14, if (down) 264 else tw, false, pass == 1);
                if (!down) widest = @max(widest, e.label.width) else if (e.label.width > 264) {
                    overflow = true;
                }
            }
        }
        if (pass == 1 or (widest <= tw and !overflow)) break;
        tw = @min(216, @ceil(widest));
    }
    const col = tw + 24;
    const pitch = col + 20;
    const ew = if (down) 288 else col;
    const drawn = periods.items.len > 0;
    var slots: usize = 0;
    for (groups.items) |g| slots += @max(g.count, 1);
    const bodyW = if (down) col + @as(f64, if (events > 0) 336 else if (drawn) 32 else 0) else if (slots > 0) f(slots) * pitch - @as(f64, if (drawn) 0 else 20) else 0;
    const title = try l.fit(a, titleText, 16, @max(320, bodyW), true, true);
    const width = @max(bodyW, title.width);
    const left = 8 + (width - bodyW) / 2;
    const top = title.top();
    var hh: f64 = 0;
    var sectionIndex: usize = 0;
    for (groups.items) |*g| {
        g.width = if (down) bodyW else f(@max(1, g.count)) * pitch - 20;
        if (g.name.len == 0) continue;
        g.label = try l.fit(a, g.name, 16, g.width - 24, true, true);
        hh = @max(hh, chip(g.label));
    }
    const py = top + if (hh > 0) hh + 8 else @as(f64, 0);
    const axisY = py + ch + 20;
    const axisX = left + col + 20;
    var bottom = if (drawn) axisY + 12 else top + hh;
    var y = top;
    var gx = left;
    var body = Writer.Allocating.init(a);
    const b = &body.writer;
    for (groups.items) |g| {
        const section = g.name.len != 0;
        if (section) {
            try open(b, "pele-cluster pele-section", g.name);
            const h = if (down) chip(g.label) else hh;
            try box(b, g.label, gx, y, g.width, h, l.series(sectionIndex), palette.ink(sectionIndex));
            if (down) y += h + 12;
        }
        for (periods.items[g.start..][0..g.count], 0..) |p, k| {
            const index: ?usize = if (section) sectionIndex else if (sections != 0) null else if (mono) 0 else k;
            const color = if (index) |i| l.series(i) else "var(--_m)";
            const x = if (down) left else gx + f(k) * pitch;
            const cx = x + col / 2;
            const h = if (down) chip(p.item.label) else ch;
            const cards = p.events.items;
            const first = if (cards.len > 0) eventHeight(cards[0].label) else h;
            const cy = if (down) y + @max(first, h) / 2 else py + h / 2;
            try open(b, "pele-node pele-period", p.item.raw);
            try box(b, p.item.label, x, cy - h / 2, col, h, color, palette.ink(index));
            try b.writeAll("<path class=\"pele-edge\" d=\"");
            const ey0 = if (down) cy - first / 2 else axisY + 20;
            var ey = ey0;
            var last = cy;
            if (down) try coords(b, "M#,#H#", .{ left + col, cy, axisX }) else try coords(b, "M#,#V#", .{ cx, py + h, if (cards.len > 0) ey else axisY });
            for (cards, 0..) |card, i| {
                const eh = eventHeight(card.label);
                last = ey + eh / 2;
                if (down) try coords(b, "M#,#H#", .{ axisX + 14, last, axisX + 28 }) else if (i > 0) try coords(b, "M#,#V#", .{ cx, ey - 8, ey });
                ey += eh + 8;
            }
            if (down and cards.len > 0) try coords(b, "M#,#H#V#", .{ axisX, cy, axisX + 14, last });
            try coords(b, "\" fill=\"none\" stroke=\"var(--_b)\"/><circle class=\"pele-dot\" cx=\"#\" cy=\"#\" r=\"4\"", .{ if (down) axisX else cx, if (down) cy else axisY });
            try b.print(" fill=\"{s}\" stroke=\"var(--_bg)\" stroke-width=\"2\"/>", .{color});
            if (down) y = @max(cy + h / 2, ey - 8) + 20 else bottom = @max(bottom, ey - 8);
            ey = ey0;
            for (cards) |card| {
                const eh = eventHeight(card.label);
                try b.writeAll("<g class=\"pele-node pele-event\">");
                try box(b, card.label, if (down) axisX + 28 else x, ey, ew, eh, color, "");
                try b.writeAll("</g>");
                ey += eh + 8;
            }
            try b.writeAll("</g>");
        }
        if (section) {
            try b.writeAll("</g>");
            sectionIndex += 1;
        }
        if (down) {
            if (g.count == 0) y += 8;
        } else gx += g.width + 20;
    }
    if (down) {
        if (groups.items.len > 0) y -= 20;
        if (drawn) y += 20;
        bottom = y;
    }
    const w = @ceil(width + 16);
    const height = @ceil(@max(16, bottom + 8));
    try palette.begin(out, w, height, .{ .radius = groups.items.len > 0, .title = title.height > 0, .heading = hh > 0 });
    try title.title(out, w);
    if (drawn) {
        const tip = if (down) y else left + bodyW;
        try out.writeAll("<path class=\"pele-axis\" d=\"");
        if (down) try coords(out, "M#,#V#", .{ axisX, top, tip - 7 }) else try coords(out, "M#,#H#", .{ left, axisY, tip - 7 });
        try out.writeAll("\" fill=\"none\" stroke=\"var(--_l)\"/><path class=\"pele-marker\" d=\"");
        if (down) try coords(out, "M#,#L#,#L#,#Z", .{ axisX, tip, axisX - 3.36, tip - 8, axisX + 3.36, tip - 8 }) else try coords(out, "M#,#L#,#L#,#Z", .{ tip, axisY, tip - 8, axisY + 3.36, tip - 8, axisY - 3.36 });
        try out.writeAll("\" fill=\"var(--_l)\" stroke=\"none\"/>");
    }
    try out.writeAll(body.written());
    try out.writeAll("</svg>");
    return .{ .type = "timeline", .mermaidType = "timeline", .width = w, .height = height };
}
test "vertical timeline connects continued events and rejects orphan events" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var w = Writer.fixed(&buf);
    const meta = try render(arena.allocator(), "timeline TD\nNow : A&B\n : later", &w);
    try std.testing.expectEqual(528, meta.width);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "A&amp;B") != null);
    try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), "timeline\n: bad", &w));
}
