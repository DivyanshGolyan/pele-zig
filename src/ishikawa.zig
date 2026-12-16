const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Label = @import("modeling_label.zig");
const f = Label.f;
const Str = []const u8;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Node = struct {
    text: Str,
    level: usize,
    label: Label,
    children: std.ArrayList(*Node) = .empty,
    rise: f64 = 0,
    at: f64 = 0,
    right: f64 = 0,
    parent: ?*Node = null,
    depth: usize,
    fn row(n: *Node, rise: *f64) void {
        const h = @max(n.label.h, 21) + 6;
        n.rise = rise.* + h / 2;
        rise.* += h;
    }
};
fn parse(a: Allocator, body: Str) !*Node {
    var lines = std.mem.splitScalar(u8, body, '\n');
    const header = lines.next() orelse return error.UnsupportedSyntax;
    var words = std.mem.tokenizeAny(u8, header, " \t\r");
    const kind = words.next() orelse return error.UnsupportedSyntax;
    if (!std.ascii.eqlIgnoreCase(kind, "ishikawa") and !std.ascii.eqlIgnoreCase(kind, "ishikawa-beta")) return error.UnsupportedSyntax;
    var pending: ?Str = header[words.index..];
    var ancestors: [129]*Node = undefined;
    var depth: usize = 0;
    var base: ?usize = null;
    var count: usize = 0;
    while (pending orelse lines.next()) |raw| {
        pending = null;
        const text = Label.trim(raw);
        if (text.len == 0 or std.mem.startsWith(u8, text, "%%")) continue;
        if (count >= 16384 or std.ascii.eqlIgnoreCase(text, "ishikawa")) return error.UnsupportedSyntax;
        count += 1;
        const indent = raw.len - std.mem.trimStart(u8, raw, " \t\r").len;
        if (depth > 0 and base == null) base = indent;
        const level = if (depth == 0) 0 else (indent -| base.?) + 1;
        while (depth > 1 and ancestors[depth - 1].level >= level) depth -= 1;
        if (depth == ancestors.len) return error.UnsupportedSyntax;
        const n = try a.create(Node);
        n.* = .{ .text = try Label.decode(a, text), .level = level, .depth = depth, .label = try Label.init(a, text, if (depth > 1) 14 else 16, if (depth == 1) 180 else 200, @intFromBool(depth == 0)) };
        if (depth > 0) {
            n.parent = ancestors[depth - 1];
            try n.parent.?.children.append(a, n);
        }
        ancestors[depth] = n;
        depth += 1;
    }
    if (depth == 0) return error.UnsupportedSyntax;
    return ancestors[0];
}
const Category = struct {
    node: *Node,
    sign: f64,
    x: f64,
    w: f64,
    h: f64,
    reach: f64,
    rise: f64 = 14,
    bones: std.ArrayList(*Node) = .empty,
    // Level bones take their row before their children, slanted bones after them.
    fn arrange(c: *Category, a: Allocator, parent: *Node) Allocator.Error!void {
        const kids = parent.children.items;
        for (0..kids.len) |slot| {
            const n = kids[if (c.sign < 0) kids.len - slot - 1 else slot];
            try c.bones.append(a, n);
            if (n.depth % 2 == 0) {
                n.at = parent.at;
                n.right = n.at - (if (n.children.items.len > 0) f(n.children.items.len + 1) * 22 else @as(f64, 18)) - 5;
                n.row(&c.rise);
            } else {
                n.at = parent.at - f(kids.len - slot) * 22;
                n.right = n.at - 5;
            }
            c.reach = @max(c.reach, n.label.w - n.right);
            try c.arrange(a, n);
            if (n.depth % 2 == 1) n.row(&c.rise);
        }
    }
    fn draw(c: Category, o: *Writer) !void {
        const len = @sqrt(@as(f64, 1.25));
        const x = c.x - c.rise / 2;
        const y = c.sign * c.rise;
        const mid = y + c.sign * c.h / 2;
        try o.writeAll("<g class=\"pele-ishikawa-category\" data-id=\"");
        try svg.escape(o, c.node.text);
        try coords(o, "\"><path class=\"pele-ishikawa-bones\" d=\"M#,#L#,#", .{ c.x - 3.5 / len, c.sign * 7 / len, x, y });
        for (c.bones.items) |n| {
            const px = c.x + n.at;
            if (n.depth % 2 == 0) try coords(o, "M#,#H#", .{ px - n.rise / 2, c.sign * n.rise, c.x + (n.right + 5) - n.rise / 2 }) else {
                const from = n.parent.?.rise;
                try coords(o, "M#,#L#,#", .{ px - from / 2, c.sign * from, px - n.rise / 2, c.sign * n.rise });
            }
        }
        try o.writeAll("\" fill=\"none\" stroke=\"var(--_l)\"/>");
        try Label.marker(o, c.x, 0, 0.5 / len, -c.sign / len);
        try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ x - c.w / 2, mid - c.h / 2, c.w, c.h });
        try c.node.label.draw(o, x, mid, " class=\"pele-label\"");
        if (c.bones.items.len > 0) {
            try o.writeAll("<g class=\"pele-ishikawa-causes\" font-size=\"14\">");
            for (c.bones.items) |n| try n.label.draw(o, c.x + n.right - n.rise / 2 - n.label.w / 2, c.sign * n.rise, if (n.depth > 2) " fill=\"var(--_m)\"" else "");
            try o.writeAll("</g>");
        }
        try o.writeAll("</g>");
    }
};
pub fn render(temp: Allocator, source: Str, out: *Writer) !@import("root.zig").Metadata {
    const doc = try Label.input(source);
    const root = try parse(temp, doc.body);
    const title = try Label.init(temp, doc.title, 16, 4000, 1);
    const th = if (title.h > 0) title.h + 12 else 0;
    const head = root.label;
    const r = @max(head.h + 24, 48) / 2;
    const end = head.w + 24;
    const cats = try temp.alloc(Category, root.children.items.len);
    var x: f64 = -34;
    var minX = x;
    var maxX = end + r;
    var minY = -r;
    var maxY = r;
    for (cats, root.children.items, 0..) |*c, n, i| {
        const w = n.label.w + 20;
        if (i > 0 and i % 2 == 0) {
            const half = if (i + 1 < cats.len) (root.children.items[i + 1].label.w + 20) / 2 else 0;
            x -= @max(cats[i - 2].reach + w / 2, cats[i - 1].reach + half) + 26;
        }
        c.* = .{ .node = n, .sign = if (i % 2 == 0) -1 else 1, .x = x, .w = w, .h = n.label.h + 10, .reach = w / 2 };
        try c.arrange(temp, n);
        c.rise = @max(c.rise + 8, r + 14);
        for (c.bones.items) |b| minX = @min(minX, x + b.right - b.rise / 2 - b.label.w);
        minX = @min(minX, x - c.rise / 2 - w / 2);
        maxX = @max(maxX, x - c.rise / 2 + w / 2);
        if (c.sign < 0) minY = @min(minY, -c.rise - c.h) else maxY = @max(maxY, c.rise + c.h);
    }
    const tail = if (cats.len > 0) x - 28 else x;
    minX = @min(minX, tail);
    const inner = @max(maxX - minX, title.w);
    const width = @ceil(inner + 16);
    const height = @ceil(maxY - minY + th + 16);
    try svg.begin(out, "ishikawa", width, height, .{ .radius = cats.len > 0, .title = title.h > 0, .heading = true });
    try title.draw(out, width / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    try coords(out, "<g transform=\"translate(#,#)\"><path class=\"pele-ishikawa-spine\" d=\"M#,0H-7\" fill=\"none\" stroke=\"var(--_l)\"/>", .{ 8 + (inner - (maxX - minX)) / 2 - minX, 8 + th - minY, tail });
    try Label.marker(out, 0, 0, 1, 0);
    for (cats) |c| try c.draw(out);
    try out.writeAll("<g class=\"pele-ishikawa-head\" data-id=\"");
    try svg.escape(out, root.text);
    try coords(out, "\"><path d=\"M0,#H#A#,# 0 0 1 #,#H0Z\" fill=\"var(--_s)\" stroke=\"var(--_b)\" stroke-linejoin=\"round\"/>", .{ -r, end, r, r, end, r });
    try head.draw(out, 12 + head.w / 2, 0, " class=\"pele-label\" font-weight=\"var(--_hw)\"");
    try out.writeAll("</g></g></svg>");
    return .{ .type = "ishikawa", .mermaidType = "ishikawa", .width = width, .height = height };
}
test "indentation is relative to the first category" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try parse(a, "ishikawa\n     effect\n A\n   a\n    aa\n B");
    try std.testing.expectEqual(2, root.children.items.len);
    try std.testing.expectEqualStrings("aa", root.children.items[0].children.items[0].children.items[0].text);
    try std.testing.expectError(error.UnsupportedSyntax, parse(a, "ishikawa"));
}
