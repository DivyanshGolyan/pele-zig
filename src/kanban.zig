const std = @import("std");
const root = @import("root.zig");
const svg = @import("svg.zig");
const coords = svg.coords;
const l = @import("timeline_label.zig");
const f = l.f;
const trim = l.trim;
const Text = []const u8;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;
const Priority = struct { name: Text, css: Text, stroke: Text };
const critical = "stroke=\"var(--pele-critical,#e45756)\"";
const muted = "stroke=\"var(--_m)\"";
const half = " opacity=\"0.5\"";
const priorities = [_]Priority{
    .{ .name = "very high", .css = " pele-priority-very-high", .stroke = critical },
    .{ .name = "high", .css = " pele-priority-high", .stroke = critical ++ half },
    .{ .name = "low", .css = " pele-priority-low", .stroke = muted ++ half },
    .{ .name = "very low", .css = " pele-priority-very-low", .stroke = muted },
};
const Node = struct { id: Text, name: Text, assigned: Text = "", ticket: Text = "", priority: ?Priority = null, classes: Text = "", label: l.Label = .{} };
const Card = struct { node: Node, ticket: l.Label, assigned: l.Label, meta: f64, height: f64, href: ?Text };
const Column = struct { node: Node, cards: std.ArrayList(Card) = .empty, height: f64 = 0 };
fn unquote(s: Text) Text {
    const v = trim(s);
    if (v.len >= 2 and (v[0] == '\'' or v[0] == '"') and v[v.len - 1] == v[0]) return v[1 .. v.len - 1];
    return v;
}
fn metadata(n: *Node, data: Text) !void {
    var rest = trim(data);
    while (rest.len > 0) {
        const sep = std.mem.findScalar(u8, rest, ':') orelse return error.UnsupportedSyntax;
        const key = unquote(rest[0..sep]);
        rest = trim(rest[sep + 1 ..]);
        if (rest.len == 0) break;
        const end = if (rest[0] == '\'' or rest[0] == '"') (std.mem.findScalarPos(u8, rest, 1, rest[0]) orelse return error.UnsupportedSyntax) + 1 else std.mem.findAny(u8, rest, ",\n") orelse rest.len;
        const value = unquote(rest[0..end]);
        rest = std.mem.trimStart(u8, rest[end..], " ,\r\n\t");
        if (value.len == 0) continue;
        if (std.mem.eql(u8, key, "assigned")) n.assigned = value else if (std.mem.eql(u8, key, "ticket")) n.ticket = value else if (std.mem.eql(u8, key, "label")) n.name = value else if (std.mem.eql(u8, key, "priority")) {
            for (priorities) |p| if (std.ascii.eqlIgnoreCase(p.name, trim(value))) {
                n.priority = p;
                break;
            };
        } else if (std.mem.eql(u8, key, "icon")) return error.UnsupportedSyntax;
    }
}
fn parseNode(line: Text) !Node {
    const meta = std.mem.find(u8, line, "@{") orelse line.len;
    const raw = trim(line[0..meta]);
    if (raw.len == 0) return error.UnsupportedSyntax;
    var n = Node{ .id = raw, .name = raw };
    if (std.mem.findAny(u8, raw, "[({")) |start| {
        const open = raw[start];
        const close: u8 = switch (open) {
            '[' => ']',
            '(' => ')',
            else => '}',
        };
        const count: usize = if (start + 1 < raw.len and raw[start + 1] == open) 2 else 1;
        if (raw.len <= start + 2 * count) return error.UnsupportedSyntax;
        for (raw[raw.len - count ..]) |c| if (c != close) return error.UnsupportedSyntax;
        n.name = unquote(raw[start + count .. raw.len - count]);
        if (n.name.len >= 2 and n.name[0] == '`' and n.name[n.name.len - 1] == '`') n.name = n.name[1 .. n.name.len - 1];
        n.id = if (start > 0) trim(raw[0..start]) else n.name;
    }
    if (meta != line.len) {
        if (line[line.len - 1] != '}') return error.UnsupportedSyntax;
        try metadata(&n, line[meta + 2 .. line.len - 1]);
    }
    if (std.mem.find(u8, n.name, "$$") != null) return error.UnsupportedSyntax;
    return n;
}
fn ticketLink(a: Allocator, base: Text, ticket: Text) !?Text {
    if (base.len == 0 or ticket.len == 0) return null;
    if (base.len > 2048 or ticket.len > 4096) return error.UnsupportedSyntax;
    const marker = "#TICKET#";
    const url = if (std.mem.find(u8, base, marker)) |i| try std.mem.concat(a, u8, &.{ base[0..i], ticket, base[i + marker.len ..] }) else base;
    for (url) |c| if (c < 32 or c == 127 or c == '\\') return error.UnsupportedSyntax;
    if (std.ascii.startsWithIgnoreCase(url, "https://") or std.ascii.startsWithIgnoreCase(url, "http://")) return url;
    if (std.mem.startsWith(u8, url, "/") and !std.mem.startsWith(u8, url, "//") and std.mem.findScalar(u8, url, '%') == null) return url;
    return error.UnsupportedSyntax;
}
fn fitLabel(a: Allocator, text: Text, size: f64, room: f64, bold: bool) !l.Label {
    var label = try l.fit(a, text, size, room, bold, false);
    if (label.width <= room) return label;
    const lh = label.lh;
    label = try l.fit(a, text, size, room, bold, true);
    label.lh = lh;
    label.height = lh * f(label.lines.len);
    return label;
}
fn textBlock(out: *Writer, label: l.Label, x: f64, top: f64, attrs: Text, end: bool) !void {
    for (label.lines, 0..) |line, i| {
        if (line.len == 0) continue;
        try out.print("<text{s}", .{attrs});
        try coords(out, " x=\"#\" y=\"#\"", .{ x, top + (f(i) + 0.5) * label.lh + label.size * 0.35 });
        try out.writeAll(if (end) " text-anchor=\"end\">" else ">");
        try svg.escape(out, line);
        try out.writeAll("</text>");
    }
}
fn openGroup(out: *Writer, n: Node, kind: Text, x: f64, y: f64, card: bool) !void {
    try out.print("<g class=\"{s}", .{kind});
    if (card) if (n.priority) |p| {
        try out.writeAll(p.css);
    };
    var space = true;
    for (n.classes) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '-') {
            if (space) try out.writeByte(' ');
            space = false;
            try out.writeByte(c);
        } else space = true;
    }
    try out.writeAll("\" data-id=\"");
    try svg.escape(out, n.id);
    try coords(out, "\" transform=\"translate(#,#)\"", .{ x, y });
    try out.writeAll(if (card) " font-size=\"14\">" else ">");
}
fn drawCard(out: *Writer, card: Card, y: f64, width: f64) !void {
    try openGroup(out, card.node, "pele-node pele-card", 8, y, true);
    try coords(out, "<rect width=\"#\" height=\"#\" fill=\"var(--_bg)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ width, card.height });
    if (card.node.priority) |priority| {
        try coords(out, "<path class=\"pele-priority\" d=\"M2.5,5V#\" fill=\"none\" ", .{card.height - 5});
        try out.print("{s} stroke-width=\"3\" stroke-linecap=\"round\"/>", .{priority.stroke});
    }
    try textBlock(out, card.node.label, 10, 10, if (card.node.label.bold) " class=\"pele-label\" font-weight=\"var(--_w)\"" else " class=\"pele-label\"", false);
    const bottom = card.height - 10;
    if (card.href) |href| {
        try out.writeAll("<a href=\"");
        try svg.escape(out, href);
        try out.writeAll("\" target=\"_blank\" rel=\"noopener\">");
    }
    try textBlock(out, card.ticket, 10, bottom - card.meta, if (card.href != null) " class=\"pele-ticket\" fill=\"var(--_c)\"" else " class=\"pele-ticket\" fill=\"var(--_m)\"", false);
    if (card.href != null) try out.writeAll("</a>");
    try textBlock(out, card.assigned, width - 10, bottom - card.assigned.height, " class=\"pele-assigned\" fill=\"var(--_m)\"", true);
    try out.writeAll("</g>");
}
pub fn render(a: Allocator, source: Text, out: *Writer) !root.Metadata {
    if (source.len > 200000) return error.UnsupportedSyntax;
    var columns: std.ArrayList(Column) = .empty;
    var links: std.ArrayList(root.Link) = .empty;
    var titleText: Text = "";
    var base: Text = "";
    var colW: f64 = 200;
    var first: usize = 0;
    var front = false;
    var head = false;
    var count: usize = 0;
    var bold = false;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (true) {
        const start = source.len - lines.rest().len;
        const raw = lines.next() orelse break;
        var line = trim(raw);
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!head and std.mem.eql(u8, line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (std.mem.startsWith(u8, line, "title:")) titleText = unquote(line[6..]);
            if (std.mem.startsWith(u8, line, "ticketBaseUrl:")) base = unquote(line[14..]);
            if (std.mem.startsWith(u8, line, "sectionWidth:")) {
                const width = std.fmt.parseFloat(f64, trim(line[13..])) catch return error.UnsupportedSyntax;
                if (width > 0) colW = std.math.clamp(width, 80, 2000);
            }
            continue;
        }
        if (!head) {
            if (!std.ascii.eqlIgnoreCase(line, "kanban")) return error.UnsupportedSyntax;
            head = true;
            continue;
        }
        if (std.mem.startsWith(u8, line, ":::")) {
            if (columns.items.len == 0) continue;
            const col = &columns.items[columns.items.len - 1];
            if (col.cards.items.len == 0) col.node.classes = line[3..] else col.cards.items[col.cards.items.len - 1].node.classes = line[3..];
            continue;
        }
        if (std.mem.startsWith(u8, line, "::icon")) return error.UnsupportedSyntax;
        const level = raw.len - std.mem.trimStart(u8, raw, " \t").len;
        if (std.mem.find(u8, line, "@{") != null and line[line.len - 1] != '}') {
            while (lines.next()) |next| {
                if (std.mem.endsWith(u8, trim(next), "}")) {
                    line = trim(source[start .. source.len - lines.rest().len]);
                    break;
                }
            }
        }
        var node = try parseNode(line);
        count += 1;
        if (count > 4096) return error.UnsupportedSyntax;
        if (columns.items.len == 0) first = level;
        if (level == first) {
            try columns.append(a, .{ .node = node });
            continue;
        }
        if (level < first) return error.UnsupportedSyntax;
        const col = &columns.items[columns.items.len - 1];
        const room = colW - 36;
        const strong = node.name.len > 4 and std.mem.startsWith(u8, node.name, "**") and std.mem.endsWith(u8, node.name, "**");
        bold = bold or strong;
        node.label = try fitLabel(a, if (strong) node.name[2 .. node.name.len - 2] else node.name, 14, room, strong);
        const ticket = try fitLabel(a, node.ticket, 14, room, false);
        const assigned = try fitLabel(a, node.assigned, 14, room, false);
        const meta = if (ticket.width + assigned.width + 8 > room) ticket.height + assigned.height else @max(ticket.height, assigned.height);
        const h = 20 + @max(21, node.label.height) + if (meta > 0) meta + 4 else @as(f64, 0);
        const href = try ticketLink(a, base, node.ticket);
        if (href) |url| try links.append(a, .{ .id = node.id, .href = url, .internal = false });
        try col.cards.append(a, .{ .node = node, .ticket = ticket, .assigned = assigned, .meta = meta, .height = h, .href = href });
        col.height += h + 8;
    }
    if (!head or columns.items.len == 0) return error.UnsupportedSyntax;
    var header: f64 = 40;
    var tallest: f64 = 8;
    for (columns.items) |*col| {
        var buf: [24]u8 = undefined;
        const number = try std.fmt.bufPrint(&buf, "{d}", .{col.cards.items.len});
        const reserved = @import("metrics.zig").width(number, 14, 0);
        col.node.label = try fitLabel(a, col.node.name, 16, colW - 36 - reserved, true);
        header = @max(header, 16 + col.node.label.height);
        tallest = @max(tallest, col.height);
    }
    const board = f(columns.items.len) * (colW + 12) - 12;
    const title = try l.fit(a, titleText, 16, 4000, true, false);
    const width = @max(board, title.width);
    const left = 8 + (width - board) / 2;
    const w = @ceil(width + 16);
    const height = @ceil(header + tallest + title.top() + 8);
    try svg.begin(out, "kanban", w, height, .{ .radius = true, .title = title.height > 0, .heading = true, .bold = bold });
    try title.title(out, w);
    for (columns.items, 0..) |col, i| {
        try openGroup(out, col.node, "pele-cluster pele-column", left + f(i) * (colW + 12), title.top(), false);
        try coords(out, "<rect width=\"#\" height=\"#\" fill=\"var(--_s)\" style=\"rx:var(--_r)\"/>", .{ colW, header + tallest });
        try textBlock(out, col.node.label, 12, 8, " class=\"pele-cluster-label\" font-weight=\"var(--_hw)\"", false);
        try coords(out, "<text class=\"pele-count\" x=\"#\" y=\"24.9\" text-anchor=\"end\" font-size=\"14\" fill=\"var(--_m)\">", .{colW - 12});
        try out.print("{d}</text>", .{col.cards.items.len});
        var y = header;
        for (col.cards.items) |card| {
            try drawCard(out, card, y, colW - 16);
            y += card.height + 8;
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return .{ .type = "kanban", .mermaidType = "kanban", .width = w, .height = height, .links = links.items };
}
test "kanban keeps ordered ticket links and refuses unsafe schemes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    const result = try render(a, "---\nconfig:\n  kanban:\n    ticketBaseUrl: https://example.org/#TICKET#\n---\nkanban\nTodo\n  a[One]@{ticket: X}\n  b[Two]@{ticket: Y}", &out);
    try std.testing.expectEqual(2, result.links.len);
    try std.testing.expectEqualStrings("https://example.org/Y", result.links[1].href);
    try std.testing.expectError(error.UnsupportedSyntax, ticketLink(a, "javascript:#TICKET#", "x"));
}
