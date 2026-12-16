const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const l = @import("timeline_label.zig");
const f = l.f;
const trim = l.trim;
const Text = []const u8;
const Writer = std.Io.Writer;
const Task = struct { name: Text, score: f64, people: []const Text, label: l.Label, cx: f64 = 0, y: f64 = 0 };
const Run = struct { name: Text, start: usize, count: usize = 0, label: l.Label = .{} };
const Actor = struct {
    name: Text,
    label: l.Label = .{},
    x: f64 = 0,
    y: f64 = 0,
    fn less(_: void, left: Actor, right: Actor) bool {
        return std.mem.lessThan(u8, left.name, right.name);
    }
};
fn face(out: *Writer, t: Task) !void {
    const happy = t.score > 3;
    const sad = t.score < 3;
    try out.print("<g class=\"pele-face pele-face-{s}\"", .{if (happy) "happy" else if (sad) "sad" else "neutral"});
    try coords(out, " transform=\"translate(#,#)\">", .{ t.cx, t.y });
    try out.writeAll("<circle r=\"11\" fill=\"var(--_bg)\" stroke=\"var(--_l)\"/><g fill=\"var(--_l)\"><circle cx=\"-3.6\" cy=\"-2.8\" r=\"1.3\"/><circle cx=\"3.6\" cy=\"-2.8\" r=\"1.3\"/></g><path d=\"");
    try out.writeAll(if (happy) "M-5,2A6,6 0 0 0 5,2" else if (sad) "M-5,6.5A6,6 0 0 1 5,6.5" else "M-4.5,4.5H4.5");
    try out.writeAll("\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\"/></g>");
}
fn chart(out: *Writer, tasks: []Task, left: f64, right: f64, top: f64) !void {
    try out.writeAll("<path class=\"pele-grid\" d=\"");
    for (0..5) |i| try coords(out, "M#,#H#", .{ left - 6, top + f(i) * 26, right });
    try out.writeAll("\" fill=\"none\" stroke=\"var(--_a)\"/><g class=\"pele-scale\" font-size=\"12\" text-anchor=\"end\" fill=\"var(--_m)\">");
    for (0..5) |i| {
        try coords(out, "<text x=\"#\" y=\"#\">", .{ left - 12, top + f(i) * 26 + 4.2 });
        try out.print("{d}</text>", .{5 - i});
    }
    try out.writeAll("</g><path class=\"pele-stems\" d=\"");
    for (tasks) |*t| {
        const level = if (std.math.isNan(t.score)) 3 else std.math.clamp(t.score, 1, 5);
        t.y = top + (5 - level) * 26;
        try coords(out, "M#,#V#", .{ t.cx, top - 27, t.y - 11 });
    }
    try out.writeAll("\" fill=\"none\" stroke=\"var(--_b)\" stroke-dasharray=\"2 3\"/>");
    if (tasks.len > 1) {
        try out.writeAll("<path class=\"pele-edge\" d=\"");
        for (tasks, 0..) |t, i| {
            try out.writeByte(if (i == 0) 'M' else 'L');
            try coords(out, "#,#", .{ t.cx, t.y });
        }
        try out.writeAll("\" fill=\"none\" stroke=\"var(--_l)\" stroke-linejoin=\"round\"/>");
    }
    for (tasks) |t| try face(out, t);
}
fn group(out: *Writer, kind: Text, name: Text) !void {
    try out.print("<g class=\"{s}\" data-id=\"", .{kind});
    try svg.escape(out, name);
    try out.writeAll("\">");
}
fn rect(out: *Writer, x: f64, y: f64, w: f64, h: f64, fill: Text) !void {
    try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, w, h });
    try out.print("{s} style=\"rx:var(--_r)\"/>", .{fill});
}
pub fn render(a: std.mem.Allocator, source: Text, out: *Writer) !@import("root.zig").Metadata {
    if (source.len > 200000) return error.UnsupportedSyntax;
    var tasks: std.ArrayList(Task) = .empty;
    var runs: std.ArrayList(Run) = .empty;
    var actors: std.ArrayList(Actor) = .empty;
    var index: std.StringHashMapUnmanaged(usize) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var head = false;
    var front = false;
    var titleText: Text = "";
    var section: Text = "";
    var widest: f64 = 124;
    var dots: usize = 0;
    while (lines.next()) |raw| {
        const line = trim(raw);
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!head and std.mem.eql(u8, line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (std.mem.startsWith(u8, line, "title:")) titleText = std.mem.trim(u8, trim(line[6..]), "'\"");
            continue;
        }
        if (!head) {
            if (!std.ascii.eqlIgnoreCase(line, "journey")) return error.UnsupportedSyntax;
            head = true;
            continue;
        }
        if (std.ascii.startsWithIgnoreCase(line, "title ")) {
            titleText = trim(line[6..]);
            continue;
        }
        if (std.ascii.eqlIgnoreCase(line, "title")) continue;
        if (std.ascii.startsWithIgnoreCase(line, "section ")) {
            section = trim(line[8..]);
            continue;
        }
        if (std.ascii.startsWithIgnoreCase(line, "accTitle:") or std.ascii.startsWithIgnoreCase(line, "accDescr:")) return error.UnsupportedSyntax;
        var parts = std.mem.splitScalar(u8, line, ':');
        const name = trim(parts.first());
        const number = trim(parts.next() orelse return error.UnsupportedSyntax);
        if (name.len == 0 or tasks.items.len >= 4096) return error.UnsupportedSyntax;
        const score = if (number.len == 0) 0 else std.fmt.parseFloat(f64, number) catch std.math.nan(f64);
        var people: std.ArrayList(Text) = .empty;
        var names = std.mem.splitScalar(u8, parts.next() orelse "", ',');
        while (names.next()) |piece| {
            const person = trim(piece);
            if (person.len == 0) continue;
            if (dots >= 8192) return error.UnsupportedSyntax;
            dots += 1;
            try people.append(a, person);
            if (!(try index.getOrPut(a, person)).found_existing) try actors.append(a, .{ .name = person });
        }
        if (runs.items.len == 0 or !std.mem.eql(u8, runs.items[runs.items.len - 1].name, section)) try runs.append(a, .{ .name = section, .start = tasks.items.len });
        runs.items[runs.items.len - 1].count += 1;
        const label = try l.fit(a, name, 14, 124, false, false);
        widest = @max(widest, label.width);
        try tasks.append(a, .{ .name = name, .people = people.items, .score = score, .label = label });
    }
    if (!head) return error.UnsupportedSyntax;
    const textW = @min(200, @ceil(widest));
    const cardW = textW + 20;
    const pitch = cardW + 12;
    const plot = @max(0, f(tasks.items.len) * pitch - 12);
    const limit = @max(plot, 240);
    std.mem.sort(Actor, actors.items, {}, Actor.less);
    var lx: f64 = 0;
    var ly: f64 = 0;
    var legendW: f64 = 0;
    var legendH: f64 = 0;
    for (actors.items, 0..) |*actor, i| {
        index.getPtr(actor.name).?.* = i;
        actor.label = try l.fit(a, actor.name, 14, limit - 16, false, true);
        const w = 16 + actor.label.width;
        if (lx > 0 and lx + w > limit) {
            lx = 0;
            ly = legendH + 4;
        }
        actor.x = lx;
        const h = @max(actor.label.height, 21);
        actor.y = ly + h / 2;
        lx += w;
        legendW = @max(legendW, lx);
        legendH = @max(legendH, ly + h);
        lx += 20;
    }
    const body: f64 = if (plot > 0) 24 + plot else 0;
    const title = try l.fit(a, titleText, 16, @max(body, 320), true, true);
    const width = @max(body, title.width, if (plot > 0) 24 + legendW else 0);
    const left = 32 + (width - body) / 2;
    const top = title.top();
    var band: f64 = 0;
    for (runs.items) |*run| {
        if (run.name.len == 0) continue;
        run.label = try l.fit(a, run.name, 14, f(run.count) * pitch - 32, true, true);
        band = @max(band, @max(21, run.label.height) + 12);
    }
    var textH: f64 = 21;
    for (tasks.items, 0..) |*t, i| {
        if (textW > 124) t.label = try l.fit(a, t.name, 14, textW, false, true);
        textH = @max(textH, t.label.height);
        t.cx = left + f(i) * pitch + cardW / 2;
    }
    const cardH = textH + @as(f64, if (dots > 0) 32 else 16);
    const cardsY = top + if (band > 0) band + 6 else @as(f64, 0);
    const chartY = cardsY + cardH + 27;
    const legendY = chartY + 131;
    const bottom = if (plot == 0) top else if (dots > 0) legendY + legendH else chartY + 115;
    const w = @ceil(width + 16);
    const height = @ceil(bottom + 8);
    try svg.begin(out, "journey", w, height, .{ .radius = plot > 0, .title = title.height > 0, .heading = band > 0 });
    try title.title(out, width + 16);
    if (plot > 0) try chart(out, tasks.items, left, left + plot, chartY);
    for (runs.items) |run| {
        if (run.name.len > 0) {
            const x = left + f(run.start) * pitch;
            const span = f(run.count) * pitch - 12;
            try group(out, "pele-cluster pele-section", run.name);
            try rect(out, x, top, span, band, " fill=\"var(--_a)\"");
            try run.label.draw(out, x + span / 2, top + band / 2, " font-size=\"14\" font-weight=\"var(--_hw)\"");
        }
        for (tasks.items[run.start..][0..run.count]) |t| {
            try group(out, "pele-node pele-task", t.name);
            try rect(out, t.cx - cardW / 2, cardsY, cardW, cardH, " fill=\"var(--_s)\" stroke=\"var(--_b)\"");
            try t.label.draw(out, t.cx, cardsY + 8 + textH / 2, " font-size=\"14\"");
            const step = @min(13, (cardW - 30) / @max(1, f(t.people.len) - 1));
            for (t.people, 0..) |name, i| {
                try coords(out, "<circle class=\"pele-actor\" cx=\"#\" cy=\"#\"", .{ t.cx + (f(i) - (f(t.people.len) - 1) / 2) * step, cardsY + cardH - 13 });
                try out.print(" r=\"5\" fill=\"{s}\" stroke=\"var(--_s)\"><title>", .{l.series(index.get(name).?)});
                try svg.escape(out, name);
                try out.writeAll("</title></circle>");
            }
            try out.writeAll("</g>");
        }
        if (run.name.len > 0) try out.writeAll("</g>");
    }
    if (dots > 0) {
        try out.writeAll("<g class=\"pele-legend\" font-size=\"14\">");
        for (actors.items, 0..) |actor, i| {
            const x = left + (plot - legendW) / 2 + actor.x;
            const y = legendY + actor.y;
            try group(out, "pele-legend-item", actor.name);
            try coords(out, "<circle cx=\"#\" cy=\"#\"", .{ x + 5, y });
            try out.print(" r=\"5\" fill=\"{s}\"/>", .{l.series(i)});
            try actor.label.draw(out, x + 16 + actor.label.width / 2, y, "");
            try out.writeAll("</g>");
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return .{ .type = "journey", .mermaidType = "journey", .width = w, .height = height };
}
test "journey shows a neutral face and one legend item for repeated actor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    _ = try render(arena.allocator(), "journey\nWait: 3: A&B\nGo: 5: A&B", &out);
    try std.testing.expectEqual(1, std.mem.count(u8, out.buffered(), "pele-legend-item"));
    try std.testing.expectEqual(2, std.mem.count(u8, out.buffered(), "<title>A&amp;B</title>"));
    try std.testing.expect(std.mem.find(u8, out.buffered(), "pele-face-neutral") != null);
}
