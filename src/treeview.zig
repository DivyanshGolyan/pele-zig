const ht = @import("hierarchy_text.zig");
const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const S = []const u8;
const A = std.mem.Allocator;
const Map = std.StringHashMapUnmanaged(S);
fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
fn starts(a: S, b: S) bool {
    return std.mem.startsWith(u8, a, b);
}
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \t\r");
}
const Config = struct {
    acc: ht.Accessibility = .{},
    show: bool = false,
    pack: S = "",
    files: Map = .empty,
    ext: Map = .empty,
    px: f64 = 5,
    py: f64 = 2,
    indent: f64 = 15,
    line: f64 = 1,
    title: S = "",
    fn icon(c: *const Config, a: A, r: Row) !S {
        var key = r.icon;
        if (key.len == 0) {
            if (!c.show) return "";
            if (!r.dir) {
                key = c.files.get(r.name) orelse "";
                if (key.len == 0) if (std.mem.findScalarLast(u8, r.name, '.')) |pos| {
                    if (pos > 0) {
                        const e = try std.ascii.allocLowerString(a, r.name[pos..]);
                        key = c.ext.get(e) orelse c.ext.get(e[1..]) orelse "";
                    }
                };
            }
            if (key.len == 0) key = if (r.dir) "folder" else "file";
        }
        if (eq(key, "none")) return "";
        if (std.mem.findScalar(u8, key, ':') != null) return key;
        const pack = if (c.pack.len == 0 or eq(key, "folder") or eq(key, "file")) "mermaid-treeview" else c.pack;
        if (pack.len + key.len > 512) return error.UnsupportedSyntax;
        return std.fmt.allocPrint(a, "{s}:{s}", .{ pack, key });
    }
};
const Row = struct { name: S = "", dir: bool = false, cls: S = "", desc: S = "", icon: S = "", level: usize = 0, parent: usize = 0, last: usize = 0, next: usize = 0, slot: bool = false, x: f64 = 0, lx: f64 = 0, cy: f64 = 0 };
fn parse(s: S) !Row {
    var r = Row{};
    var rest = s;
    if (s[0] == '"' or s[0] == '\'') {
        const end = std.mem.findScalarPos(u8, s, 1, s[0]) orelse return error.UnsupportedSyntax;
        r.name = s[1..end];
        rest = s[end + 1 ..];
    } else {
        var i: usize = 0;
        while (i < s.len) : (i += 1) {
            if (s[i] != ' ' and s[i] != '\t') continue;
            while (i + 1 < s.len and (s[i + 1] == ' ' or s[i + 1] == '\t')) i += 1;
            const t = s[i + 1 ..];
            if (starts(t, ":::") or starts(t, "##") or starts(t, "icon(")) break;
        }
        r.name = trim(s[0..i]);
        rest = s[i..];
    }
    if (std.mem.endsWith(u8, r.name, "/")) {
        r.dir = true;
        r.name = r.name[0 .. r.name.len - 1];
    }
    rest = trim(rest);
    while (rest.len != 0) {
        if (starts(rest, "##")) {
            r.desc = trim(rest[2..]);
            break;
        }
        if (starts(rest, ":::")) {
            rest = trim(rest[3..]);
            const end = std.mem.findAny(u8, rest, " \t") orelse rest.len;
            r.cls = rest[0..end];
            rest = trim(rest[end..]);
        } else if (starts(rest, "icon(")) {
            const end = std.mem.findScalar(u8, rest, ')') orelse return error.UnsupportedSyntax;
            r.icon = if (end == 5) "none" else rest[5..end];
            rest = trim(rest[end + 1 ..]);
        } else return error.UnsupportedSyntax;
    }
    return r;
}
fn num(i: usize) f64 {
    return @floatFromInt(i);
}
pub fn render(a: A, source: S, out: *std.Io.Writer) !@import("root.zig").Metadata {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var c = Config{};
    var map: ?*Map = null;
    var mapIndent: usize = 0;
    var header = false;
    var yaml = false;
    var rows: std.ArrayList(Row) = .empty;
    try rows.append(a, .{});
    var inset: f64 = 8;
    var segment: usize = 0;
    while (lines.next()) |raw| {
        var s = trim(raw);
        if (s.len == 0 or starts(s, "%%")) continue;
        var level = @intFromPtr(s.ptr) - @intFromPtr(raw.ptr);
        if (!header) {
            if (eq(s, "---")) {
                yaml = !yaml;
                continue;
            }
            if (yaml) {
                const i = std.mem.findScalar(u8, s, ':') orelse return error.UnsupportedSyntax;
                const key = std.mem.trim(u8, trim(s[0..i]), "\"'");
                const v = std.mem.trim(u8, trim(s[i + 1 ..]), "\"'");
                if (level <= mapIndent) map = null;
                if (map) |m| {
                    try m.put(a, key, v);
                } else if (eq(key, "filenameIcons") or eq(key, "extensionIcons")) {
                    map = if (eq(key, "filenameIcons")) &c.files else &c.ext;
                    mapIndent = level;
                } else if (eq(key, "showIcons")) c.show = eq(v, "true") else if (eq(key, "defaultIconPack")) c.pack = v else if (eq(key, "title")) c.title = v else {
                    const n = std.fmt.parseFloat(f64, v) catch continue;
                    if (eq(key, "paddingX") and n >= 0 and n <= 100) c.px = n;
                    if (eq(key, "paddingY") and n >= 0 and n <= 100) c.py = n;
                    if (eq(key, "rowIndent") and n >= 0 and n <= 400) c.indent = n;
                    if (eq(key, "lineThickness") and n >= 0.25 and n <= 12) c.line = n;
                }
                continue;
            }
            if (!eq(s, "treeView-beta")) return error.UnsupportedSyntax;
            header = true;
            continue;
        }
        if (starts(s, "title ") and rows.items.len == 1) {
            c.title = trim(s[6..]);
            continue;
        }
        if (try c.acc.consume(a, s)) continue;
        while (starts(s, "│") or starts(s, "┃")) {
            const tail = trim(s[3..]);
            level += 1 + s.len - 3 - tail.len;
            s = tail;
        }
        if (s.len == 0) continue;
        if (starts(s, "├") or starts(s, "└") or starts(s, "┣") or starts(s, "┗")) {
            if (segment == 0 and level != 0) segment = level;
            level = 4 * (1 + (level + segment / 2) / @max(1, segment));
            s = s[3..];
            while (starts(s, "─") or starts(s, "━")) s = s[3..];
            s = trim(s);
            if (s.len == 0) return error.UnsupportedSyntax;
        }
        const i = rows.items.len;
        if (i > 10000) return error.UnsupportedSyntax;
        var r = try parse(s);
        r.level = level;
        var p = i - 1;
        while (p != 0 and rows.items[p].level >= level) p = rows.items[p].parent;
        r.parent = p;
        r.x = if (p == 0) 0 else rows.items[p].x + c.px + c.indent;
        r.icon = try c.icon(a, r);
        r.name = try ht.decode(a, r.name);
        r.desc = try ht.decode(a, r.desc);
        if (r.icon.len > 512) return error.UnsupportedSyntax;
        if (r.icon.len > 0) rows.items[p].slot = true;
        if (rows.items[p].last != 0) rows.items[rows.items[p].last].next = i;
        rows.items[p].last = i;
        if (eq(r.cls, "highlight")) inset = 12;
        try rows.append(a, r);
    }
    if (!header) return error.UnsupportedSyntax;
    c.title = try ht.decode(a, c.title);
    const list = rows.items[1..];
    const top: f64 = if (c.title.len > 0) 44 else 8;
    const h = 24 + 2 * c.py;
    var right: f64 = 0;
    var desc: f64 = 0;
    var guides = false;
    var heading = false;
    for (list, 0..) |*r, i| {
        r.lx = r.x + @as(f64, if (rows.items[r.parent].slot) 22 else 0);
        r.cy = top + num(i) * h + h / 2;
        right = @max(right, r.lx + metrics.width(r.name, 16, @intFromBool(r.dir)));
        if (r.desc.len > 0) desc = @max(desc, 16 + metrics.width(r.desc, 16, 2));
        if (r.dir and r.name.len > 0) heading = true;
        if (r.last != 0) guides = true;
    }
    const width = @ceil(@max(right + desc, metrics.width(c.title, 16, 1)) + 2 * inset);
    const height = @ceil(top + h * num(list.len) + 8);
    try c.acc.begin(out, "treeView", width, height, .{ .radius = inset == 12, .title = c.title.len > 0, .heading = heading });
    if (c.title.len != 0) {
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{width / 2});
        try svg.escape(out, c.title);
        try out.writeAll("</tspan></text>");
    }
    if (guides) {
        try svg.coords(out, "<g class=\"pele-tree-guides\" fill=\"none\" stroke=\"var(--_b)\" stroke-width=\"#\">", .{c.line});
        for (list, 2..) |r, first| {
            if (r.last == 0) continue;
            const gx = inset + r.x + 7;
            const tick = inset + r.x + c.indent;
            const radius = @min(4, @max(0, tick - gx));
            const last = rows.items[r.last].cy;
            try svg.coords(out, "<path d=\"M#,#V#", .{ gx, r.cy + h / 2 - 2, last - radius });
            if (radius > 0) {
                try svg.coords(out, "Q#,# #,#H#", .{ gx, last, gx + radius, last, tick });
                var child = first;
                while (child != r.last) : (child = rows.items[child].next) try svg.coords(out, "M#,#H#", .{ gx, rows.items[child].cy, tick });
            }
            try out.writeAll("\"/>");
        }
        try out.writeAll("</g>");
    }
    for (list) |r| {
        try out.print("<g class=\"pele-node pele-tree-{s}", .{if (r.dir) "dir" else "file"});
        if (r.cls.len > 0) {
            try out.writeByte(' ');
            try svg.escape(out, r.cls);
        }
        try out.writeAll("\" data-id=\"");
        try svg.escape(out, r.name);
        try out.writeAll("\">");
        const x = inset + r.x;
        if (eq(r.cls, "highlight")) try svg.coords(out, "<rect class=\"pele-tree-highlight\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_c)\" fill-opacity=\"0.14\" style=\"rx:var(--_r)\"/>", .{ x - 4, r.cy - h / 2 + 1, width - inset + 8 - x, h - 2 });
        if (r.icon.len > 0) {
            try out.writeAll("<svg class=\"pele-icon\" data-icon=\"");
            try svg.escape(out, r.icon);
            try svg.coords(out, "\" x=\"#\" y=\"#\" width=\"16\" height=\"16\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><path d=\"", .{ x, r.cy - 8 });
            try out.writeAll(if (eq(r.icon, "mermaid-treeview:folder") or (r.dir and !eq(r.icon, "mermaid-treeview:file"))) "M3 6.5A1.5 1.5 0 0 1 4.5 5h4.6l2.4 2.5h8A1.5 1.5 0 0 1 21 9v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18z" else "M6.5 3h7L19 8.5v11a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 19.5v-15A1.5 1.5 0 0 1 6.5 3zM13.5 3v5.5H19");
            try out.writeAll("\" stroke=\"var(--_m)\" stroke-width=\"1.5\"/></svg>");
        }
        if (r.name.len != 0) {
            try svg.coords(out, "<text class=\"pele-label\" x=\"#\" y=\"#\"", .{ inset + r.lx, r.cy + 5.6 });
            if (r.dir) try out.writeAll(" font-weight=\"var(--_hw)\"");
            try out.writeAll(" xml:space=\"preserve\">");
            try svg.escape(out, r.name);
            try out.writeAll("</text>");
        }
        if (r.desc.len != 0) {
            try svg.coords(out, "<text class=\"pele-tree-description\" x=\"#\" y=\"#\" font-style=\"italic\" fill=\"var(--_m)\" xml:space=\"preserve\">", .{ inset + right + 16, r.cy + 5.6 });
            try svg.escape(out, r.desc);
            try out.writeAll("</text>");
        }
        try out.writeAll("</g>");
    }
    try out.writeAll("</svg>");
    return .{ .type = "treeView", .mermaidType = "treeView", .width = width, .height = height };
}
test "treeview guides and escaped names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    const m = try render(arena.allocator(), "treeView-beta\nroot/\n  a&b", &w);
    try std.testing.expectEqual(72, m.height);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "a&amp;b") != null);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "M15,34V46") != null);
}
