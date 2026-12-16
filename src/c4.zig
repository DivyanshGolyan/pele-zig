const std = @import("std");
const svg = @import("svg.zig");
const root = @import("root.zig");
const Label = @import("modeling_label.zig");
const geo = @import("c4_route.zig");
const Box = geo.Box;
const V = geo.V;
const Str = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;
const trim = Label.trim;
const fmt = std.fmt.allocPrint;
const coords = svg.coords;
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}

fn one(s: Str, set: Str) bool {
    var it = std.mem.tokenizeScalar(u8, set, ' ');
    while (it.next()) |k| if (eq(k, s)) return true;
    return false;
}

fn integer(s: Str) i32 {
    var n: usize = if (s.len > 0 and (s[0] == '-' or s[0] == '+')) 1 else 0;
    while (n < s.len and std.ascii.isDigit(s[n])) n += 1;
    return std.fmt.parseInt(i32, s[0..n], 10) catch 0;
}

const Attr = struct { key: Str = "", value: Str };
const Fields = struct {
    label: Str = "",
    techn: Str = "",
    descr: Str = "",
    sprite: Str = "",
    tags: Str = "",
    shape: Str = "",
    link: Str = "",
    type: Str = "",
    bgColor: Str = "",
    fontColor: Str = "",
    borderColor: Str = "",
    textColor: Str = "",
    lineColor: Str = "",
    offsetX: Str = "",
    offsetY: Str = "",
    fn assign(self: *Fields, args: []const Attr, slots: Str) !void {
        var names = std.mem.tokenizeScalar(u8, slots, ' ');
        for (args) |arg| {
            const name = names.next() orelse break;
            const key = if (arg.key.len > 0) arg.key else name;
            inline for (@typeInfo(Fields).@"struct".field_names) |field| {
                if (eq(field, key)) {
                    if (std.mem.endsWith(u8, key, "Color")) {
                        if (arg.value.len > 32) return error.UnsupportedSyntax;
                        for (arg.value) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '#') return error.UnsupportedSyntax;
                    }
                    @field(self, field) = arg.value;
                }
            }
        }
    }
};
const Element = struct {
    id: Str,
    parent: ?*Element = null,
    kind: Str = "",
    deployment: bool = false,
    data: Fields = .{},
    box: Box = .{},
    labels: [4]Label = @splat(.{}),
    text_h: f64 = 0,
    head_w: f64 = 0,
    head_x: f64 = 16,
    kids_top: f64 = 0,
    kids: std.ArrayList(*Element) = .empty,
    nodes: std.ArrayList(*Element) = .empty,
};
const Rel = struct {
    from: Str,
    to: Str,
    data: Fields = .{},
    start: bool = false,
    end: bool = true,
    route: geo.Route = undefined,
};
const Db = struct {
    a: Alloc,
    title: Str = "",
    description: Str = "",
    dynamic: bool = false,
    per_row: usize = 4,
    group_row: usize = 2,
    elements: std.ArrayList(*Element) = .empty,
    rels: std.ArrayList(Rel) = .empty,
    order: std.ArrayList(*Element) = .empty,
    nodes: std.ArrayList(*Box) = .empty,
    fn find(d: *Db, id: Str, group: bool) ?*Element {
        for (d.elements.items) |e| if ((e.kind.len == 0) == group and eq(id, e.id)) return e;
        return null;
    }

    fn get(d: *Db, id: Str) ?*Element {
        return d.find(id, false) orelse d.find(id, true);
    }

    fn pair(d: *Db, x: Str, y: Str) ?*Rel {
        for (d.rels.items) |*r| if (eq(x, r.from) and eq(y, r.to)) return r;
        return null;
    }

    fn call(d: *Db, cur: *Element, name: Str, input: []const Attr) !?*Element {
        const args = if (eq(name, "RelIndex")) input[1..] else input;
        if (eq(name, "UpdateLayoutConfig")) {
            for (args[0..@min(args.len, 2)], 0..) |arg, i| {
                const n = integer(arg.value);
                if (n > 0) {
                    if (i == 0) d.per_row = @intCast(n) else d.group_row = @intCast(n);
                }
            }
            return null;
        }
        if (args.len == 0 or args[0].key.len > 0 or args[0].value.len == 0) return error.UnsupportedSyntax;
        const id = args[0].value;
        if (eq(name, "UpdateElementStyle")) {
            if (d.get(id)) |e| try e.data.assign(args[1..], "bgColor fontColor borderColor shadowing shape sprite techn legendText legendSprite");
            return null;
        }
        if (one(name, "Rel RelIndex BiRel Rel_Back Rel_U Rel_Up Rel_D Rel_Down Rel_L Rel_Left Rel_R Rel_Right UpdateRelStyle")) {
            if (args.len < 2 or args[1].key.len > 0) return error.UnsupportedSyntax;
            const to = args[1].value;
            const known = d.pair(id, to);
            if (eq(name, "UpdateRelStyle")) {
                if (known) |r| try r.data.assign(args[2..], "textColor lineColor offsetX offsetY");
                return null;
            }
            if (args.len < 3) return error.UnsupportedSyntax;
            const r = known orelse blk: {
                if (d.rels.items.len >= 512) return error.UnsupportedSyntax;
                const r = try d.rels.addOne(d.a);
                r.* = .{ .from = id, .to = to };
                break :blk r;
            };
            r.start = one(name, "BiRel Rel_Back");
            r.end = !eq(name, "Rel_Back");
            r.data.label = "";
            try r.data.assign(args[2..], "label techn descr sprite tags link");
            return null;
        }
        const deploy = one(name, "Node Node_L Node_R Deployment_Node");
        const group = deploy or one(name, "Enterprise_Boundary Container_Boundary System_Boundary Boundary");
        const e = d.find(id, group) orelse blk: {
            if (d.elements.items.len >= 1024) return error.UnsupportedSyntax;
            const e = try d.a.create(Element);
            e.* = .{ .id = id };
            try d.elements.append(d.a, e);
            break :blk e;
        };
        e.parent = cur;
        e.data.label = "";
        if (group) {
            e.deployment = deploy;
            if (one(name, "Enterprise_Boundary Container_Boundary System_Boundary")) {
                e.data.type = if (eq(name, "Enterprise_Boundary")) "ENTERPRISE" else if (eq(name, "Container_Boundary")) "CONTAINER" else "SYSTEM";
                try e.data.assign(args[1..], "label tags link");
            } else {
                if (args.len < 3) e.data.type = if (deploy) "node" else "system";
                try e.data.assign(args[1..], if (deploy) "label type descr sprite tags link" else "label type tags link");
            }
            return e;
        }
        const ext = std.mem.endsWith(u8, name, "_Ext");
        const raw = if (ext) name[0 .. name.len - 4] else name;
        const names = [_]Str{ "Person", "System", "SystemDb", "SystemQueue", "Container", "ContainerDb", "ContainerQueue", "Component", "ComponentDb", "ComponentQueue" };
        const kinds = [_]Str{ "person", "system", "system_db", "system_queue", "container", "container_db", "container_queue", "component", "component_db", "component_queue" };
        for (names, kinds, 0..) |key, kind, i| if (eq(raw, key)) {
            e.kind = if (ext) try fmt(d.a, "external_{s}", .{kind}) else kind;
            try e.data.assign(args[1..], if (i < 4) "label descr sprite tags link" else "label techn descr sprite tags link");
            return null;
        };
        return error.UnsupportedSyntax;
    }

    fn parse(d: *Db, src: Str) !void {
        if (src.len > 512 * 1024) return error.UnsupportedSyntax;
        const input = try Label.input(src);
        d.title = input.title;
        var lines = std.mem.splitScalar(u8, input.body, '\n');
        const header = trim(lines.next().?);
        if (!one(header, "C4Context C4Container C4Component C4Dynamic C4Deployment")) return error.UnsupportedSyntax;
        d.dynamic = eq(header, "C4Dynamic");
        const top = try d.a.create(Element);
        top.* = .{ .id = "" };
        try d.order.append(d.a, top);
        var stack: [128]*Element = undefined;
        var depth: usize = 0;
        var cur = top;
        var brace = false;
        var count: usize = 0;
        while (lines.next()) |raw| {
            const line = trim(raw);
            if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
            count += 1;
            if (line.len > 32768 or count > 4096) return error.UnsupportedSyntax;
            if (brace) {
                if (!eq(line, "{")) return error.UnsupportedSyntax;
                brace = false;
                continue;
            }
            if (eq(line, "}")) {
                if (depth == 0) return error.UnsupportedSyntax;
                depth -= 1;
                cur = stack[depth];
                continue;
            }
            if (std.mem.startsWith(u8, line, "accTitle:")) {
                d.title = trim(line[9..]);
                continue;
            }
            if (std.mem.startsWith(u8, line, "accDescr:")) {
                d.description = trim(line[9..]);
                continue;
            }
            if (std.mem.startsWith(u8, line, "accDescription ")) {
                d.description = trim(line[15..]);
                continue;
            }
            if (std.mem.startsWith(u8, line, "accDescr") and std.mem.startsWith(u8, trim(line[8..]), "{")) {
                var rest = trim(line[8..])[1..];
                var parts: std.ArrayList(Str) = .empty;
                while (true) {
                    if (std.mem.findScalar(u8, rest, '}')) |end| {
                        if (trim(rest[end + 1 ..]).len != 0) return error.UnsupportedSyntax;
                        try parts.append(d.a, trim(rest[0..end]));
                        break;
                    }
                    try parts.append(d.a, trim(rest));
                    rest = lines.next() orelse return error.UnsupportedSyntax;
                }
                d.description = trim(try std.mem.join(d.a, "\n", parts.items));
                continue;
            }
            if (eq(line, "title") or std.mem.startsWith(u8, line, "title ")) {
                d.title = trim(line[5..]);
                continue;
            }
            if (std.mem.startsWith(u8, line, "direction ") and one(trim(line[10..]), "TB BT LR RL")) continue;
            const open = std.mem.findScalar(u8, line, '(') orelse return error.UnsupportedSyntax;
            var buf: [32]Attr = undefined;
            var n: usize = 0;
            var quoted = false;
            var pos = open + 1;
            var closed = false;
            for (line[pos..], pos..) |ch, i| {
                if (ch == '"') quoted = !quoted;
                if (quoted or (ch != ',' and ch != ')')) continue;
                if (n == buf.len) return error.UnsupportedSyntax;
                var val = trim(line[pos..i]);
                var key: Str = "";
                if (std.mem.startsWith(u8, val, "$")) {
                    const sep = std.mem.findScalar(u8, val, '=') orelse return error.UnsupportedSyntax;
                    key = trim(val[1..sep]);
                    val = trim(val[sep + 1 ..]);
                }
                if (val.len >= 2 and val[0] == '"' and val[val.len - 1] == '"') val = trim(val[1 .. val.len - 1]);
                buf[n] = .{ .key = key, .value = val };
                n += 1;
                pos = i + 1;
                if (ch == ')') {
                    closed = true;
                    break;
                }
            }
            if (!closed or n == 0) return error.UnsupportedSyntax;
            const tail = trim(line[pos..]);
            if (try d.call(cur, trim(line[0..open]), buf[0..n])) |g| {
                if (depth == stack.len) return error.UnsupportedSyntax;
                stack[depth] = cur;
                cur = g;
                depth += 1;
                brace = tail.len == 0;
                if (!brace and !eq(tail, "{")) return error.UnsupportedSyntax;
            } else if (tail.len > 0 and !std.mem.startsWith(u8, tail, "%%")) return error.UnsupportedSyntax;
        }
        if (depth != 0) return error.UnsupportedSyntax;
    }
    // Measure from the leaves inward, then translate child coordinates in parent-first order.
    fn layout(d: *Db) !void {
        for (d.elements.items) |e| {
            const parent = e.parent.?;
            if (e.kind.len == 0) try parent.kids.append(d.a, e) else try parent.nodes.append(d.a, e);
            try measure(d.a, e);
        }
        var i: usize = 0;
        while (i < d.order.items.len) : (i += 1) {
            const g = d.order.items[i];
            try d.order.appendSlice(d.a, g.kids.items);
            for (g.nodes.items) |e| try d.nodes.append(d.a, &e.box);
        }
        if (d.order.items.len + d.nodes.items.len != d.elements.items.len + 1) return error.UnsupportedSyntax;
        while (i > 0) {
            i -= 1;
            const g = d.order.items[i];
            const frame: f64 = if (i == 0) 0 else 28;
            const grid = rows(g.nodes.items, d.per_row, 120, 88, true);
            const kids = rows(g.kids.items, d.group_row, 48, 48, false);
            g.kids_top = grid[1] + @as(f64, if (grid[1] > 0 and kids[1] > 0) 48 else 0);
            g.box.w = @max(grid[0], kids[0], g.head_w + 32 - 2 * frame) + 2 * frame;
            g.box.h = g.text_h + g.kids_top + kids[1] + frame;
        }
        for (d.order.items, 0..) |g, j| {
            const left = g.box.x + @as(f64, if (j == 0) 0 else 28);
            const top = g.box.y + g.text_h;
            for (g.nodes.items) |e| {
                e.box.x += left;
                e.box.y += top;
            }
            for (g.kids.items) |e| {
                e.box.x += left;
                e.box.y += top + g.kids_top;
            }
        }
    }
};
fn rows(items: []*Element, per: usize, gap: f64, dy: f64, stretch: bool) V {
    var width: f64 = 0;
    var y: f64 = 0;
    var start: usize = 0;
    while (start < items.len) : (start += per) {
        const row = items[start..@min(items.len, start + per)];
        var h: f64 = 0;
        var x: f64 = 0;
        for (row) |e| h = @max(h, e.box.h);
        for (row) |e| {
            e.box.x = x;
            e.box.y = y;
            if (stretch) e.box.h = h;
            x += e.box.w + gap;
        }
        width = @max(width, x - gap);
        y += h + dy;
    }
    return .{ width, @max(0, y - dy) };
}

fn form(e: *Element) geo.Form {
    for ([_]Str{ e.data.shape, e.data.sprite, e.data.tags }) |raw| {
        var parts = std.mem.splitScalar(u8, raw, ',');
        while (parts.next()) |s| {
            const names = [_]Str{ "person", "box", "rounded", "component", "cylinder", "database", "db", "queue", "pipe" };
            const forms = [_]geo.Form{ .person, .rect, .rect, .rect, .cyl, .cyl, .cyl, .queue, .queue };
            for (names, forms) |key, f| if (std.ascii.eqlIgnoreCase(trim(s), key)) return f;
        }
    }
    if (std.mem.endsWith(u8, e.kind, "person")) return .person;
    if (std.mem.endsWith(u8, e.kind, "_db")) return .cyl;
    if (std.mem.endsWith(u8, e.kind, "_queue")) return .queue;
    return .rect;
}

fn layoutLabel(a: Alloc, raw: Str, size: f64, max: f64, weight: u8) !Label {
    var text = raw;
    if (std.mem.findAny(u8, raw, "<\\\n") != null) {
        var parts: std.ArrayList(Str) = .empty;
        var start: usize = 0;
        var i: usize = 0;
        while (i < raw.len) {
            var next = i + 1;
            if (std.ascii.startsWithIgnoreCase(raw[i..], "<br")) {
                next = i + 3;
                while (next < raw.len and std.ascii.isWhitespace(raw[next])) next += 1;
                if (next < raw.len and raw[next] == '/') next += 1;
                if (next == raw.len or raw[next] != '>') {
                    i += 1;
                    continue;
                }
                next += 1;
            } else if (std.ascii.startsWithIgnoreCase(raw[i..], "\\n")) {
                next += 1;
            } else if (raw[i] != '\n') {
                i += 1;
                continue;
            }
            try parts.append(a, trim(raw[start..i]));
            start = next;
            i = next;
        }
        if (start != 0) {
            try parts.append(a, trim(raw[start..]));
            text = try std.mem.join(a, "\n", parts.items);
        }
    }
    return Label.init(a, text, size, max, weight);
}

fn bracket(a: Alloc, s: Str) !Str {
    return if (s.len == 0) "" else try fmt(a, "[{s}]", .{s});
}

fn measure(a: Alloc, e: *Element) !void {
    const f = e.data;
    const group = e.kind.len == 0;
    if (!group) e.box.form = form(e);
    const cap: f64 = if (e.box.form == .queue) 36 else 0;
    const room: f64 = if (group) 4000 else 188 - cap;
    if (!group) {
        const text = try fmt(a, "«{s}»", .{e.kind});
        for (text) |*c| {
            if (c.* == '_') c.* = ' ';
        }
        e.labels[0] = try layoutLabel(a, text, 12, room, 0);
    }
    e.labels[1] = try layoutLabel(a, f.label, 16, room, 1);
    e.labels[2] = try layoutLabel(a, try bracket(a, if (group) f.type else f.techn), 13, room, 0);
    e.labels[3] = try layoutLabel(a, f.descr, 13, room, 0);
    for (e.labels) |l| {
        e.text_h += l.h;
        e.head_w = @max(e.head_w, l.w);
    }
    if (group) {
        e.text_h = if (e.text_h > 0) e.text_h + 36 else 28;
    } else {
        if (e.labels[3].h > 0) e.text_h += 4;
        e.box.w = @max(216, e.head_w + 28 + cap);
        e.box.h = @max(64, e.text_h + 24 + @as(f64, switch (e.box.form) {
            .person => 26,
            .cyl => 24,
            else => 0,
        }));
    }
}

const Links = struct {
    a: Alloc,
    list: std.ArrayList(root.Link) = .empty,
    fn open(self: *Links, o: *Writer, raw: Str, id: Str) !bool {
        if (raw.len == 0) return false;
        var url = raw;
        if (std.mem.startsWith(u8, raw, "https://") or std.mem.startsWith(u8, raw, "http://")) {
            const host = raw[if (raw[4] == 's') @as(usize, 8) else 7..];
            if (host.len == 0) return error.UnsupportedSyntax;
            if (std.mem.findScalar(u8, host, '/') == null) url = try fmt(self.a, "{s}/", .{raw});
        } else {
            if (std.mem.startsWith(u8, raw, "//")) return false;
            const contact = std.mem.startsWith(u8, raw, "mailto:") or std.mem.startsWith(u8, raw, "tel:");
            if (!contact and std.mem.findAny(u8, raw, ":%&") != null) return false;
        }
        for (raw) |ch| if (ch <= 32 or ch == '\\') return error.UnsupportedSyntax;
        try self.list.append(self.a, .{ .id = id, .href = url, .internal = false });
        try o.writeAll("<a href=\"");
        try svg.escape(o, url);
        try o.writeAll("\" rel=\"noopener\">");
        return true;
    }
};
fn textColor(a: Alloc, f: Fields, muted: bool) !Str {
    const base: Str = if (muted) " fill=\"var(--_m)\"" else "";
    if (f.fontColor.len > 0) return fmt(a, "{s} style=\"fill:{s};\"", .{ base, f.fontColor });
    if (f.bgColor.len == 0 or one(f.bgColor, "none transparent currentColor")) return base;
    return fmt(a, " fill=\"{s}\"", .{try ink(f.bgColor)});
}

fn ink(bg: Str) !Str {
    var buf: [32]u8 = undefined;
    const color = std.ascii.lowerString(&buf, bg);
    var dark = one(color, "black blue blueviolet brown crimson darkblue darkcyan darkgreen darkmagenta darkolivegreen darkorchid darkred darkslateblue darkslategray darkslategrey darkviolet dimgray dimgrey firebrick forestgreen green indigo maroon mediumblue mediumslateblue mediumvioletred midnightblue navy olive purple rebeccapurple royalblue saddlebrown seagreen sienna slateblue steelblue teal");
    if (color[0] == '#') {
        if (color.len != 4 and color.len != 7) return error.UnsupportedSyntax;
        const step = (color.len - 1) / 3;
        var lum: f64 = 0;
        for ([_]f64{ 0.2126, 0.7152, 0.0722 }, 0..) |weight, i| {
            const n = std.fmt.parseInt(u8, color[1 + step * i .. 1 + step * (i + 1)], 16) catch return error.UnsupportedSyntax;
            const c = @as(f64, @floatFromInt(n)) / @as(f64, if (step == 1) 15 else 255);
            lum += weight * (if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4));
        }
        dark = lum <= 0.20862557336747306;
    }
    return if (dark) "var(--pele-fg-on-dark,#fff)" else "var(--pele-fg-on-light,#1f1f1f)";
}

fn style(o: *Writer, f: Fields, rounded: bool, line: bool) !void {
    const fill = if (line) "" else f.bgColor;
    const stroke = f.borderColor;
    if (rounded or fill.len > 0 or stroke.len > 0) {
        try o.writeAll(" style=\"");
        if (rounded) {
            try o.writeAll("rx:var(--_r)");
            if (fill.len + stroke.len > 0) try o.writeByte(';');
        }
        if (fill.len > 0) try o.print("fill:{s};", .{fill});
        if (stroke.len > 0) try o.print("stroke:{s};", .{stroke});
        try o.writeByte('"');
    }
    try o.writeAll("/>");
}

fn boundary(o: *Writer, e: *Element, links: *Links) !void {
    const b = e.box;
    const f = e.data;
    try o.print("<g class=\"pele-cluster pele-c4-{s}\" data-id=\"", .{if (e.deployment) "node" else "boundary"});
    try svg.escape(o, e.id);
    try coords(o, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"none\" stroke=\"var(--_b)\"", .{ b.x, b.y, b.w, b.h });
    if (!e.deployment) try o.writeAll(" stroke-dasharray=\"6 4\"");
    try style(o, f, true, false);
    const linked = try links.open(o, f.link, e.id);
    var y = b.y + 10;
    for (e.labels[1..], [_]Str{ "pele-cluster-label\" font-weight=\"var(--_hw)", "pele-c4-type\" font-size=\"13", "pele-c4-descr\" font-size=\"13" }, 0..) |l, attr, i| {
        if (l.lines.len == 0) continue;
        const h = l.h / Label.f(l.lines.len);
        const color = try textColor(links.a, f, i != 0);
        for (l.lines) |line| {
            if (line.len > 0) {
                try o.print("<text class=\"{s}\"{s}", .{ attr, color });
                try coords(o, " x=\"#\" y=\"#\" text-anchor=\"start\" xml:space=\"preserve\">", .{ b.x + e.head_x, y + h / 2 + l.size * 0.35 });
                try svg.escape(o, line);
                try o.writeAll("</text>");
            }
            y += h;
        }
    }
    if (linked) try o.writeAll("</a>");
    try o.writeAll("</g>");
}

fn node(o: *Writer, e: *Element, links: *Links) !void {
    const a = links.a;
    const f = e.data;
    const b = e.box;
    const external = std.mem.startsWith(u8, e.kind, "external");
    const name = if (b.form == .queue) "h-cyl" else @tagName(b.form);
    try o.print("<g class=\"pele-node pele-shape-{s} pele-c4-{s}{s}\" data-id=\"", .{ name, e.kind, if (external) " pele-c4-external" else "" });
    try svg.escape(o, e.id);
    const w = b.w / 2;
    const h = b.h / 2;
    try coords(o, "\" transform=\"translate(#,#)\">", .{ b.x + w, b.y + h });
    const linked = try links.open(o, f.link, e.id);
    const stroke: Str = if (external) " stroke=\"var(--_b)\" stroke-dasharray=\"4 3\"" else " stroke=\"var(--_b)\"";
    const attrs = try fmt(a, " fill=\"var({s})\"{s}", .{ if (external) "--_bg" else "--_s", stroke });
    switch (b.form) {
        .rect => try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -w, -h, b.w, b.h }),
        .person => {
            try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"12\"", .{ -w, 26 - h, b.w, b.h - 26 });
            try o.writeAll(attrs);
            try style(o, f, false, false);
            try coords(o, "<circle cy=\"#\" r=\"13\"", .{14 - h});
        },
        .cyl => try coords(o, "<path d=\"M#,#A#,12 0 0 1 #,#V#A#,12 0 0 1 #,#Z\"", .{ -w, 12 - h, w, w, 12 - h, h - 12, w, -w, h - 12 }),
        .queue => try coords(o, "<path d=\"M#,#H#A12,# 0 0 1 #,#H#A12,# 0 0 1 #,#Z\"", .{ 12 - w, -h, w - 12, h, w - 12, h, 12 - w, h, 12 - w, -h }),
    }
    try o.writeAll(attrs);
    try style(o, f, b.form == .rect, false);
    if (b.form == .cyl or b.form == .queue) {
        if (b.form == .cyl) try coords(o, "<path d=\"M#,#A#,12 0 0 0 #,#\"", .{ -w, 12 - h, w, w, 12 - h }) else try coords(o, "<path d=\"M#,#A12,# 0 0 0 #,#\"", .{ w - 12, -h, h, w - 12, h });
        try o.writeAll(" fill=\"none\"");
        try o.writeAll(stroke);
        try style(o, f, false, true);
    }
    const color = try textColor(a, f, false);
    const muted = try textColor(a, f, true);
    const x: f64 = if (b.form == .queue) -6 else 0;
    var y = @as(f64, switch (b.form) {
        .person => 13,
        .cyl => 6,
        else => 0,
    }) - e.text_h / 2;
    const attrs_list = [_]Str{ " class=\"pele-c4-type\" font-size=\"12\"", " class=\"pele-label\" font-weight=\"var(--_hw)\"", " class=\"pele-c4-techn\" font-size=\"13\"", " class=\"pele-c4-descr\" font-size=\"13\"" };
    for (e.labels, attrs_list, 0..) |l, attr, i| {
        if (i == 3) y += 4;
        try l.draw(o, x, y + l.h / 2, try fmt(a, "{s}{s}", .{ attr, if (i % 2 == 0) muted else color }));
        y += l.h;
    }
    if (linked) try o.writeAll("</a>");
    try o.writeAll("</g>");
}

fn marker(o: *Writer, p: V, d: V, color: Str, casing: bool) !void {
    const base = p - geo.scale(d, 8);
    const side = geo.scale(.{ -d[1], d[0] }, 3.36);
    const x = base + side;
    const y = base - side;
    try o.writeAll(if (casing) "<path" else "<path class=\"pele-marker\"");
    try coords(o, " d=\"M#,#L#,#L#,#Z\" fill=\"", .{ p[0], p[1], x[0], x[1], y[0], y[1] });
    try o.writeAll(if (color.len == 0) "var(--_l)" else color);
    try o.writeAll(if (casing) "\" stroke=\"var(--_bg)\"/>" else "\" stroke=\"none\"/>");
}
// An edge touching multiple backgrounds needs a page-colored outline.
fn edgeInk(r: Rel, groups: []*Element) !?Str {
    const path = r.route;
    var best: ?Str = null;
    var area = std.math.inf(f64);
    const inset = V{ 0.5, 0.5 };
    const lo = @min(path.s, path.e, path.from, path.to);
    const hi = @max(path.s, path.e, path.from, path.to);
    for (groups) |g| {
        const bg = g.data.bgColor;
        if (bg.len == 0 or one(bg, "none transparent")) continue;
        const rect = g.box.rect();
        const inner = geo.Rect{ .lo = rect.lo + inset, .hi = rect.hi - inset };
        if (!path.crosses(inner) and !(path.kind == .loop and inner.crosses(&.{ path.s, path.from, path.e }))) continue;
        if (r.data.lineColor.len != 0 or @reduce(.Or, lo < rect.lo) or @reduce(.Or, hi > rect.hi)) return "";
        if (g.box.w * g.box.h < area) {
            area = g.box.w * g.box.h;
            best = try ink(bg);
        }
    }
    return best;
}

fn drawPath(o: *Writer, r: Rel, color: Str, casing: bool) !void {
    const path = r.route;
    try o.writeAll("<path d=\"");
    try path.path(o, r.start, r.end);
    try o.writeAll("\"/>");
    if (r.start) try marker(o, path.s, path.sd, color, casing);
    if (r.end) try marker(o, path.e, path.ed, color, casing);
}

fn edge(o: *Writer, casings: *Writer, r: Rel, groups: []*Element) !void {
    const over = try edgeInk(r, groups);
    const color = r.data.lineColor;
    try o.writeAll("<g class=\"pele-edge\" data-id=\"");
    try svg.escape(o, r.from);
    try o.writeByte('-');
    try svg.escape(o, r.to);
    try o.writeByte('"');
    if (over) |stroke| {
        if (stroke.len > 0) try o.print(" stroke=\"{s}\"", .{stroke}) else if (!one(color, "none transparent")) try drawPath(casings, r, "var(--_bg)", true);
    }
    if (color.len > 0) try o.print(" style=\"stroke:{s};\"", .{color});
    try o.writeByte('>');
    try drawPath(o, r, if (over != null and over.?.len > 0) over.? else color, false);
    try o.writeAll("</g>");
}

const Scene = struct {
    a: Alloc,
    bounds: geo.Rect,
    taken: std.ArrayList(geo.Rect) = .empty,
    fn grow(self: *Scene, r: geo.Rect) void {
        self.bounds.lo = @min(self.bounds.lo, r.lo);
        self.bounds.hi = @max(self.bounds.hi, r.hi);
    }

    fn reserve(self: *Scene, r: geo.Rect) !void {
        try self.taken.append(self.a, r);
    }

    fn covered(self: *Scene, r: geo.Rect) f64 {
        var area: f64 = 0;
        for (self.taken.items) |other| {
            const delta = @min(r.hi, other.hi) - @max(r.lo, other.lo);
            if (delta[0] > 0 and delta[1] > 0) area += delta[0] * delta[1];
        }
        return area;
    }

    fn heading(self: *Scene, e: *Element, rels: []Rel) !void {
        if (e.head_w == 0) return;
        const b = e.box;
        var fewest: usize = std.math.maxInt(usize);
        var best: geo.Rect = undefined;
        for ([_]f64{ 16, (b.w - e.head_w) / 2, b.w - 16 - e.head_w }) |x| {
            const r = geo.Rect{ .lo = .{ b.x + x - 4, b.y + 10 }, .hi = .{ b.x + x + e.head_w + 4, b.y + e.text_h - 20 } };
            var count: usize = 0;
            for (rels) |rel| {
                if (rel.route.crosses(r)) count += 1;
            }
            if (count < fewest) {
                e.head_x = x;
                best = r;
                fewest = count;
            }
            if (count == 0) break;
        }
        try self.reserve(best);
    }
    // Keep explicit offsets unless a position on the unshifted line covers less content.
    fn place(self: *Scene, r: geo.Route, half: V, f: Fields) !V {
        const beside = @abs(r.n[0]) * half[0] + @abs(r.n[1]) * half[1] + 2;
        const aside = geo.scale(r.n, if (r.lean) std.math.clamp(beside - 14, 0, 30) else beside);
        const offset = V{ @floatFromInt(std.math.clamp(integer(f.offsetX), -2000, 2000)), @floatFromInt(std.math.clamp(integer(f.offsetY), -2000, 2000)) };
        var least = std.math.inf(f64);
        var best: V = undefined;
        search: for ([_]V{ aside + offset, aside }) |shift| {
            for ([_]f64{ 0.5, 0.4, 0.6, 0.3, 0.7, 0.2, 0.8 }) |t| {
                const p = r.from + geo.scale(r.to - r.from, t) + shift;
                const area = self.covered(.{ .lo = p - half, .hi = p + half });
                if (area < least) {
                    best = p;
                    least = area;
                }
                if (area == 0) break :search;
            }
            if (@reduce(.And, shift == aside)) break;
        }
        const rect = geo.Rect{ .lo = best - half, .hi = best + half };
        try self.reserve(rect);
        self.grow(rect);
        return best;
    }

    fn label(self: *Scene, o: *Writer, rel: Rel, index: usize, links: *Links) !void {
        const a = self.a;
        const f = rel.data;
        const r = rel.route;
        const text = if (index == 0) f.label else try fmt(a, "{d}: {s}", .{ index, f.label });
        const l = try layoutLabel(a, text, 13, r.room, 0);
        const tech = try layoutLabel(a, try bracket(a, f.techn), 13, r.room, 2);
        const w = @max(l.w, tech.w) + 8;
        const h = l.h + tech.h;
        if (h == 0) return;
        const p = try self.place(r, .{ w / 2, h / 2 }, f);
        const y = p[1] - h / 2;
        const id = try fmt(a, "{s}-{s}", .{ rel.from, rel.to });
        try o.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try svg.escape(o, id);
        try o.writeAll("\">");
        if (f.descr.len > 0) {
            try o.writeAll("<title>");
            try svg.escape(o, f.descr);
            try o.writeAll("</title>");
        }
        try coords(o, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"3\" fill=\"var(--_bg)\"/>", .{ p[0] - w / 2, y, w, h });
        const linked = try links.open(o, f.link, id);
        const color = if (f.textColor.len > 0) try fmt(a, " style=\"fill:{s};\"", .{f.textColor}) else "";
        try l.draw(o, p[0], y + l.h / 2, color);
        try tech.draw(o, p[0], y + l.h + tech.h / 2, try fmt(a, " class=\"pele-c4-techn\" fill=\"var(--_m)\"{s} font-style=\"italic\"", .{color}));
        if (linked) try o.writeAll("</a>");
        try o.writeAll("</g>");
    }
};
fn layer(o: *Writer, body: Str, attrs: Str) !void {
    if (body.len > 0) try o.print("<g class=\"pele-{s}>{s}</g>", .{ attrs, body });
}

pub fn render(temp: Alloc, source: Str, out: *Writer) !root.Metadata {
    var d = Db{ .a = temp };
    try d.parse(source);
    try d.layout();
    const groups = d.order.items;
    const rels = d.rels.items;
    var scene = Scene{ .a = temp, .bounds = groups[0].box.rect() };
    var router = geo.Router{ .a = temp, .nodes = d.nodes.items };
    var links = Links{ .a = temp };
    const pad = V{ 8, 8 };
    for (d.nodes.items) |box| {
        const r = box.rect();
        try scene.reserve(.{ .lo = r.lo + pad, .hi = r.hi - pad });
    }
    for (groups[1..]) |g| try router.frame(g.box);
    var casings = Writer.Allocating.init(temp);
    var edges = Writer.Allocating.init(temp);
    var labels = Writer.Allocating.init(temp);
    var clusters = Writer.Allocating.init(temp);
    var nodes = Writer.Allocating.init(temp);
    for (rels) |*rel| {
        const a = d.get(rel.from) orelse return error.UnsupportedSyntax;
        const b = d.get(rel.to) orelse return error.UnsupportedSyntax;
        const r = try router.route(&a.box, &b.box, a != b and d.pair(rel.to, rel.from) != null);
        rel.route = r;
        scene.grow(.{ .lo = @min(r.from, r.to), .hi = @max(r.from, r.to) });
        if (rel.start) try scene.reserve(.{ .lo = r.s - pad, .hi = r.s + pad });
        if (rel.end) try scene.reserve(.{ .lo = r.e - pad, .hi = r.e + pad });
        try edge(&edges.writer, &casings.writer, rel.*, groups[1..]);
    }
    for (groups[1..]) |g| try scene.heading(g, rels);
    for (rels, 1..) |r, i| try scene.label(&labels.writer, r, if (d.dynamic) i else 0, &links);
    var flags = svg.Style{ .radius = groups.len > 1 };
    for (groups, 0..) |g, i| {
        if (i > 0) {
            try boundary(&clusters.writer, g, &links);
            flags.heading = flags.heading or g.labels[1].h > 0;
        }
        for (g.nodes.items) |e| {
            try node(&nodes.writer, e, &links);
            flags.radius = flags.radius or e.box.form == .rect;
            flags.heading = flags.heading or e.labels[1].h > 0;
        }
    }
    const title = try layoutLabel(temp, d.title, 16, 4000, 1);
    flags.title = title.h > 0;
    const th = if (flags.title) title.h + 12 else 0;
    const size = scene.bounds.hi - scene.bounds.lo;
    const inner = @max(size[0], title.w);
    const w = @ceil(inner + 16);
    const h = @ceil(size[1] + th + 16);
    if (d.description.len == 0) {
        try svg.begin(out, "c4", w, h, flags);
    } else {
        var header = Writer.Allocating.init(temp);
        try svg.begin(&header.writer, "c4", w, h, flags);
        const bytes = header.written();
        try out.writeAll(bytes[0 .. bytes.len - 1]);
        try out.writeAll(" aria-describedby=\"pele-desc\"><desc id=\"pele-desc\">");
        try svg.escape(out, d.description);
        try out.writeAll("</desc>");
    }
    try title.draw(out, w / 2, 8 + title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    try coords(out, "<g transform=\"translate(#,#)\">", .{ 8 - scene.bounds.lo[0] + (inner - size[0]) / 2, 8 + th - scene.bounds.lo[1] });
    try layer(out, clusters.written(), "clusters\"");
    try layer(out, casings.written(), "casings\" fill=\"none\" stroke=\"var(--_bg)\" stroke-width=\"5\" stroke-linecap=\"round\" stroke-linejoin=\"round\" pointer-events=\"none\"");
    try layer(out, edges.written(), "edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\"");
    try layer(out, nodes.written(), "nodes\"");
    try layer(out, labels.written(), "edge-labels\" font-size=\"13\"");
    try out.writeAll("</g></svg>");
    return .{ .type = "c4", .mermaidType = "c4", .width = w, .height = h, .links = links.list.items };
}

test "C4Dynamic keeps relationship order, link metadata and escaped labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var output = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\C4Dynamic
        \\Person(a, "Reader & <guest>", $link="https://example.com")
        \\SystemDb(b, "Books", "Search <br/> archive")
        \\RelIndex(7,a,b,"Search","HTTP")
        \\Rel_Back(b,a,"Reply")
    , &output.writer);
    try std.testing.expectEqualStrings("c4", meta.mermaidType);
    try std.testing.expectEqual(568, meta.width);
    try std.testing.expectEqual(1, meta.links.len);
    try std.testing.expectEqualStrings("https://example.com/", meta.links[0].href);
    const bytes = output.written();
    for ([_]Str{ "Reader &amp; &lt;guest&gt;", ">Search</tspan>", ">archive</tspan>", "1: Search", "2: Reply", "pele-shape-cyl" }) |expected| try std.testing.expect(std.mem.find(u8, bytes, expected) != null);
}

test "C4 bends around obstacles and draws a marker on a self loop" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var output = Writer.Allocating.init(arena.allocator());
    _ = try render(arena.allocator(),
        \\C4Container
        \\Container(a,"Client")
        \\Container(b,"Middle")
        \\Container(c,"Service")
        \\Rel(a,c,"Fetch")
        \\Rel(c,c,"Retry")
    , &output.writer);
    const bytes = output.written();
    try std.testing.expect(std.mem.find(u8, bytes, "M162,0V-12Q162,-20") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "M888,23C916,13") != null);
    try std.testing.expectEqual(2, std.mem.count(u8, bytes, "class=\"pele-marker\""));
}

test "C4 rejects malformed attributes, cycles, unclosed groups and unknown endpoints" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var output = Writer.Allocating.init(arena.allocator());
    for ([_]Str{ "C4Context\nPerson(a,\"bad)", "C4Component\nBoundary(b,\"X\") {\nBoundary(b,\"Y\") {\n}\n}", "C4Deployment\nNode(g,\"Group\") {", "C4Container\nRel(a,b,\"Use\")", "C4Dynamic\n}", "C4Context\nPerson(a,\"X\",$bgColor=\"red;stroke:none\")" }) |source| try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &output.writer));
}

test "C4Deployment preserves a boundary crossing and drops unsafe links" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var output = Writer.Allocating.init(arena.allocator());
    const meta = try render(arena.allocator(),
        \\C4Deployment
        \\accDescr: Network & clients
        \\Person(a,"User",$link="javascript:bad")
        \\Deployment_Node(g,"Host",$bgColor="#123456") {
        \\Container(b,"Web")
        \\}
        \\Rel(a,b,"Read")
    , &output.writer);
    try std.testing.expectEqual(0, meta.links.len);
    try std.testing.expect(std.mem.find(u8, output.written(), "javascript") == null);
    for ([_]Str{ "Network &amp; clients", "pele-casings", "pele-c4-node", "var(--pele-fg-on-dark,#fff)" }) |expected| try std.testing.expect(std.mem.find(u8, output.written(), expected) != null);
}
