const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const metrics = @import("metrics.zig");
const measure = metrics.width;
const Text = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;
const Buffer = Writer.Allocating;
const unsupported = error.UnsupportedSyntax;
const inf = std.math.inf(f64);
const none = std.math.maxInt(usize);
const round = " style=\"rx:var(--_r)\"";
const shape = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const line_style = " fill=\"none\" stroke=\"var(--_b)\"";
const dash = " stroke-dasharray=\"4 4\"";
fn trim(s: Text) Text {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn eq(a: Text, b: Text) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn starts(a: Text, b: Text) bool {
    return std.mem.startsWith(u8, a, b);
}

fn float(n: usize) f64 {
    return @floatFromInt(n);
}

fn word(s: Text) Text {
    return s[0 .. std.mem.findAny(u8, s, " \t") orelse s.len];
}

fn attr(w: *Writer, comptime name: Text, s: Text) !void {
    if (s.len == 0) return;
    try w.writeAll(" " ++ name ++ "=\"");
    try svg.escape(w, s);
    try w.writeByte('"');
}

fn rect(w: *Writer, x: f64, y: f64, width: f64, h: f64) !void {
    try coords(w, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, y, width, h });
}

const Span = struct { offset: usize, style: u8 };
fn spanStyle(w: *Writer, style: u8) !void {
    if (style & 1 != 0) try w.writeAll(" font-weight=\"var(--_w)\"");
    if (style & 2 != 0) try w.writeAll(" font-style=\"italic\"");
    if (style & 4 != 0) try w.writeAll(" font-family=\"var(--_fm)\"");
    if (style & 32 != 0) try w.writeAll(" text-decoration=\"underline\"");
    if (style & 8 != 0) try w.writeAll(" baseline-shift=\"sub\" font-size=\"smaller\"");
    if (style & 16 != 0) try w.writeAll(" baseline-shift=\"super\" font-size=\"smaller\"");
}

fn tagStyle(tag: Text) u8 {
    if (named(tag, "b strong")) return 1;
    if (named(tag, "i em")) return 2;
    if (eq(tag, "code")) return 4;
    if (eq(tag, "sub")) return 8;
    if (eq(tag, "sup")) return 16;
    if (eq(tag, "u")) return 32;
    return 0;
}
const Label = struct {
    spans: []const Span = &.{},
    source: Text = "",
    wrapped: Text = "",
    shared: u8 = 0,
    lines: []const Text = &.{},
    width: f64 = 0,
    h: f64 = 0,
    size: f64 = 14,
    bold: bool = false,
    fn styled(a: Alloc, raw: Text, size: f64, limit: f64) !Label {
        var text: std.ArrayList(u8) = .empty;
        var spans: std.ArrayList(Span) = .empty;
        var style: u8 = 0;
        var shared: u8 = 7;
        var i: usize = 0;
        var start: usize = 0;
        while (i <= raw.len) : (i += 1) {
            var end = i;
            var next = style;
            if (i < raw.len) {
                if (raw[i] != '<') continue;
                end = i + (std.mem.findScalar(u8, raw[i..][0..@min(raw.len - i, 256)], '>') orelse continue);
                var tag = word(raw[i + 1 .. end]);
                const closing = starts(tag, "/");
                if (closing) tag = tag[1..];
                if (tag.len == 0 or !std.ascii.isAlphabetic(tag[0]) or named(tag, "br br/")) continue;
                const bit = tagStyle(tag);
                next = if (closing) style & ~bit else style | bit;
            }
            if (start < i) {
                const piece = try normalize(a, raw[start..i]);
                if (spans.items.len == 0 or spans.items[spans.items.len - 1].style != style) try spans.append(a, .{ .offset = text.items.len, .style = style });
                shared &= style;
                try text.appendSlice(a, piece);
            }
            style = next;
            start = end + 1;
            i = end;
        }
        if (spans.items.len == 0 or (spans.items.len == 1 and spans.items[0].style == 0)) return make(a, text.items, size, false, limit);
        var l = try make(a, text.items, size, false, limit);
        l.source = text.items;
        l.spans = spans.items;
        l.shared = shared;
        l.width = 0;
        var cursor: usize = 0;
        for (l.lines) |line| {
            var width: f64 = 0;
            var off = @intFromPtr(line.ptr) - @intFromPtr(l.source.ptr);
            const end = off + line.len;
            while (off < end) {
                while (cursor + 1 < l.spans.len and l.spans[cursor + 1].offset <= off) cursor += 1;
                const stop = if (cursor + 1 < l.spans.len) @min(end, l.spans[cursor + 1].offset) else end;
                width += measure(l.source[off..stop], size, l.spans[cursor].style);
                off = stop;
            }
            l.width = @max(l.width, width);
        }
        return l;
    }

    fn make(a: Alloc, s: Text, size: f64, bold: bool, limit: f64) !Label {
        var l: Label = .{ .size = size, .bold = bold };
        if (s.len == 0) return l;
        var lines: std.ArrayList(Text) = .empty;
        var rest = s;
        while (true) {
            const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
            var part = trim(rest[0..end]);
            if (limit != inf) {
                var words = std.mem.tokenizeAny(u8, part, " \t");
                var width: f64 = 0;
                var offset: usize = 0;
                while (words.next()) |p| {
                    const pw = measure(p, size, @intFromBool(bold));
                    const space = measure(" ", size, 0);
                    if (width > 0 and width + space + pw > limit) {
                        const idx = @intFromPtr(p.ptr) - @intFromPtr(part.ptr);
                        try lines.append(a, trim(part[offset..idx]));
                        offset = idx;
                        width = 0;
                    }
                    width += if (width == 0) pw else space + pw;
                }
                part = part[offset..];
            }
            try lines.append(a, part);
            if (end == rest.len) break;
            rest = rest[end + 1 ..];
        }
        l.lines = lines.items;
        for (l.lines) |p| l.width = @max(l.width, measure(p, size, @intFromBool(bold)));
        l.h = float(l.lines.len) * @round(size * (if (l.lines.len == 1) @as(f64, 1.5) else 1.3));
        return l;
    }

    fn draw(l: Label, w: *Writer, x: f64, y: f64, attrs: Text, fill: Text) !void {
        if (l.lines.len == 0) return;
        try w.writeAll("<text");
        try w.writeAll(attrs);
        try attr(w, "fill", fill);
        const shift = l.size * 0.35;
        if (l.lines.len == 1 and !l.bold and l.spans.len == 0) {
            try coords(w, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + shift });
            try svg.escape(w, l.lines[0]);
        } else {
            try spanStyle(w, l.shared);
            var cursor: usize = 0;
            try w.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            const lh = l.h / float(l.lines.len);
            for (l.lines, 0..) |p, i| {
                try coords(w, "<tspan x=\"#\" y=\"#\"", .{ x, y - l.h / 2 + (float(i) + 0.5) * lh + shift });
                if (l.spans.len == 0 or p.len == 0) {
                    try w.writeByte('>');
                    try svg.escape(w, if (p.len == 0) " " else p);
                } else {
                    var off = @intFromPtr(p.ptr) - @intFromPtr(l.source.ptr);
                    const end = off + p.len;
                    while (off < end) {
                        while (cursor + 1 < l.spans.len and l.spans[cursor + 1].offset <= off) cursor += 1;
                        const stop = if (cursor + 1 < l.spans.len) @min(end, l.spans[cursor + 1].offset) else end;
                        try spanStyle(w, l.spans[cursor].style & ~l.shared);
                        try w.writeByte('>');
                        try svg.escape(w, l.source[off..stop]);
                        off = stop;
                        if (off < end) try w.writeAll("</tspan><tspan");
                    }
                }
                try w.writeAll("</tspan>");
            }
        }
        try w.writeAll("</text>");
    }
};

const Kind = enum {
    participant,
    actor,
    boundary,
    control,
    entity,
    database,
    collections,
    queue,
    fn figure(k: Kind) bool {
        return k != .participant and k != .collections and k != .queue;
    }
};

const Actor = struct {
    id: Text,
    kind: Kind = .participant,
    label: Label,
    box: usize = none,
    create: usize = none,
    destroy: usize = none,
    x: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    top: f64 = 0,
    end: f64 = -1,
    active: std.ArrayList(f64) = .empty,
    fn edge(c: Actor, right: bool, extra: usize) f64 {
        const n = c.active.items.len + extra;
        return if (n == 0) c.x else if (right) c.x + 5 + 4 * float(n - 1) else c.x - 5;
    }
};

const Bounds = struct {
    lo: f64 = inf,
    hi: f64 = -inf,
    fn add(b: *Bounds, l: f64, r: f64) void {
        b.lo = @min(b.lo, l);
        b.hi = @max(b.hi, r);
    }
};

const Box = struct { first: usize, last: usize, name: Text, label: Label, fill: Text, grow: f64 = 0, bounds: Bounds = .{} };

const Marker = enum { arrow, cross, open, plain, half, stick };

const Arrow = struct { marker: Marker = .arrow, dotted: bool = false, both: bool = false, reverse: bool = false, bottom: bool = false, from_circle: bool = false, to_circle: bool = false };

const Event = struct {
    tag: enum { msg, note, start, stop, frame, divider, close, skip },
    a: usize = 0,
    b: usize = 0,
    label: Label = .{},
    arrow: Arrow = .{},
    side: enum { left, right, over } = .over,
    number: Text = "",
    badge: f64 = 0,
    kind: Text = "",
    fill: Text = "",
    bounds: Bounds = .{},
    parent: usize = none,
    dividers: std.ArrayList(usize) = .empty,
    tab: f64 = 0,
    top: f64 = 0,
};

const Options = struct {
    margin: f64 = 40,
    min_w: f64 = 64,
    min_h: f64 = 44,
    wrap_w: f64 = 160,
    wrap: ?bool = null,
    hide_unused: bool = false,
    gap: f64 = 14,
    note: f64 = 10,
    box: f64 = 10,
    mirror: bool = true,
    number: bool = false,
    right_angles: bool = false,
    alignment: Text = "center",
    fn set(o: *Options, key: Text, v: Text) !void {
        if (eq(key, "hideUnusedParticipants")) {
            o.hide_unused = eq(v, "true");
            return;
        }
        if (eq(key, "mirrorActors")) {
            o.mirror = !eq(v, "false");
            return;
        }
        if (eq(key, "showSequenceNumbers")) {
            o.number = eq(v, "true");
            return;
        }
        if (eq(key, "rightAngles")) {
            o.right_angles = eq(v, "true");
            return;
        }
        if (eq(key, "wrap")) {
            o.wrap = eq(v, "true");
            return;
        }
        if (eq(key, "messageAlign")) {
            o.alignment = v;
            return;
        }
        const n = std.fmt.parseFloat(f64, v) catch return unsupported;
        if (!(n >= 0 and n <= 2000)) return unsupported;
        if (eq(key, "actorMargin")) {
            o.margin = n;
        } else if (eq(key, "width")) {
            o.min_w = n;
            o.wrap_w = n;
        } else if (eq(key, "height")) {
            o.min_h = n;
        } else if (eq(key, "messageMargin")) {
            o.gap = @max(4, n - 21);
        } else if (eq(key, "noteMargin")) {
            o.note = n;
        } else if (eq(key, "boxMargin")) {
            o.box = n;
        } else return unsupported;
    }
};
fn withoutComment(line: Text) Text {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, line, i, '#')) |hash| {
        i = hash + 1;
        while (i < line.len and (std.ascii.isAlphanumeric(line[i]) or line[i] == '_')) i += 1;
        if (i == hash + 1 or i == line.len or line[i] != ';') return trim(line[0..hash]);
    }
    return line;
}

fn normalize(a: Alloc, s: Text) !Text {
    var buf: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const r = s[i..];
        if (starts(r, "\\n")) {
            try buf.append(a, '\n');
            i += 1;
            continue;
        }
        if (s[i] == '<') {
            var found = false;
            for ([_]Text{ "<br>", "<br/>", "<br />" }) |br| {
                if (r.len >= br.len and eq(r[0..br.len], br)) {
                    try buf.append(a, '\n');
                    i += br.len - 1;
                    found = true;
                    break;
                }
            }
            if (found) continue;
        }
        if (s[i] == '#') {
            if (std.mem.findScalar(u8, r[0..@min(r.len, 18)], ';')) |j| {
                const code = r[1..j];
                const cp = std.fmt.parseInt(u21, code, 10) catch entities.get(code) orelse {
                    try buf.append(a, '&');
                    try buf.appendSlice(a, r[1 .. j + 1]);
                    i += j;
                    continue;
                };
                var utf: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(cp, &utf) catch return unsupported;
                try buf.appendSlice(a, utf[0..len]);
                i += j;
                continue;
            }
        }
        try buf.append(a, s[i]);
    }
    return buf.items;
}

fn splitArrow(src: Text, arrow: *Arrow, left: *Text, right: *Text) !void {
    for (src, 0..) |ch, i| {
        if (ch != '-' and ch != '<' and ch != '/' and ch != '\\') continue;
        var r = src[i..];
        var st: Arrow = .{};
        if (starts(r, "<<")) {
            st.both = true;
            r = r[2..];
        } else if (ch == '/' or ch == '\\') {
            if (r.len < 3 or (r[1] != ch and r[1] != '|') or r[2] != '-') continue;
            st.reverse = true;
            st.bottom = ch == '\\';
            st.marker = if (r[1] == '|') .half else .stick;
            r = r[2..];
        }
        if (!starts(r, "-")) continue;
        st.dotted = starts(r, "--");
        r = r[if (st.dotted) @as(usize, 2) else 1..];
        if (!st.reverse) {
            if (starts(r, ">>")) r = r[2..] else if (st.both) return unsupported else if (starts(r, ">")) {
                st.marker = .plain;
                r = r[1..];
            } else if (starts(r, "x") or starts(r, "X")) {
                st.marker = .cross;
                r = r[1..];
            } else if (starts(r, ")")) {
                st.marker = .open;
                r = r[1..];
            } else if (r.len >= 2 and (r[1] == '/' or r[1] == '\\') and (r[0] == '|' or r[0] == r[1])) {
                st.marker = if (r[0] == '|') .half else .stick;
                st.bottom = r[1] == '/';
                r = r[2..];
            } else continue;
        }
        left.* = trim(src[0..i]);
        right.* = trim(r);
        if (std.mem.endsWith(u8, left.*, "()")) {
            st.from_circle = true;
            left.* = trim(left.*[0 .. left.len - 2]);
        }
        if (starts(right.*, "()")) {
            st.to_circle = true;
            right.* = trim(right.*[2..]);
        }
        arrow.* = st;
        return;
    }
    return unsupported;
}
const dark_colors = "black blue blueviolet brown crimson darkblue darkcyan darkgreen darkmagenta darkolivegreen darkorchid darkred darkslateblue darkslategray darkviolet dimgray firebrick forestgreen green indigo maroon mediumblue mediumslateblue mediumvioletred midnightblue navy olive purple rebeccapurple royalblue saddlebrown seagreen sienna slateblue steelblue teal";
const light_colors = "aliceblue antiquewhite aqua aquamarine azure beige bisque blanchedalmond burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk cyan darkgoldenrod darkgray darkkhaki darkorange darksalmon darkseagreen darkturquoise deeppink deepskyblue dodgerblue floralwhite fuchsia gainsboro ghostwhite gold goldenrod gray greenyellow honeydew hotpink indianred ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightpink lightsalmon lightseagreen lightskyblue lightslategray lightsteelblue lightyellow lime limegreen linen magenta mediumaquamarine mediumorchid mediumpurple mediumseagreen mediumspringgreen mediumturquoise mintcream mistyrose moccasin navajowhite oldlace olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue red rosybrown salmon sandybrown seashell silver skyblue slategray snow springgreen tan thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen";
const dark_ink = "var(--pele-fg-on-dark,#fff)";
const light_ink = "var(--pele-fg-on-light,#1f1f1f)";
fn named(s: Text, list: Text) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |p| {
        if (eq(s, p)) return true;
    }
    return false;
}

fn ink(s: Text) Text {
    if (s.len == 0) return "";
    if (named(s, dark_colors)) return dark_ink;
    if (named(s, light_colors)) return light_ink;
    var rgb: [3]f64 = undefined;
    if ((starts(s, "rgb(") or starts(s, "rgba(")) and s[s.len - 1] == ')') {
        var it = std.mem.tokenizeAny(u8, s[(std.mem.findScalar(u8, s, '(').? + 1) .. s.len - 1], ", ");
        for (&rgb) |*v| v.* = (std.fmt.parseFloat(f64, it.next() orelse return "") catch return "") / 255;
        if (it.next()) |alpha| {
            if ((std.fmt.parseFloat(f64, alpha) catch return "") < 0.5) return "";
        }
    } else return "";
    for (&rgb) |*v| v.* = if (v.* <= 0.04045) v.* / 12.92 else std.math.pow(f64, (v.* + 0.055) / 1.055, 2.4);
    return if (rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722 > @sqrt(1.05 * (std.math.pow(f64, (31.0 / 255.0 + 0.055) / 1.055, 2.4) + 0.05)) - 0.05) light_ink else dark_ink;
}

fn colorPart(s: Text) Text {
    var p = word(s);
    if (starts(s, "rgb(") or starts(s, "rgba(")) {
        const end = std.mem.findScalar(u8, s, ')') orelse return "";
        p = s[0 .. end + 1];
        for (p[if (starts(p, "rgb(")) @as(usize, 4) else 5..end]) |ch| {
            if (!std.ascii.isDigit(ch) and ch != '.' and ch != ',' and ch != ' ') return "";
        }
        return p;
    }
    return if (ink(p).len > 0 or eq(p, "transparent")) p else "";
}

fn unquote(s: Text) Text {
    return std.mem.trim(u8, s, " \t\"'");
}
const Diagram = struct {
    alloc: Alloc,
    options: Options = .{},
    title: Label = .{},
    acc_title: Text = "",
    acc_desc: Text = "",
    actors: std.ArrayList(Actor) = .empty,
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    events: std.ArrayList(Event) = .empty,
    boxes: std.ArrayList(Box) = .empty,
    bounds: Bounds = .{},
    style: svg.Style = .{},
    fn text(d: *Diagram, s: Text, role: enum { actor, box, note, message }) !Label {
        const size: f64 = if (role == .actor) 16 else 14;
        var t = trim(s);
        var wrap = d.options.wrap;
        if (starts(t, ":wrap:") or starts(t, ":nowrap:")) t = t[1..];
        if (starts(t, "wrap:")) {
            wrap = true;
            t = trim(t[5..]);
        } else if (starts(t, "nowrap:")) {
            wrap = false;
            t = trim(t[7..]);
        }
        if (wrap == null and role == .message) return d.textAt(t, size, metrics.labelWrap() orelse inf);
        if (!(wrap orelse false)) return d.textAt(t, size, inf);
        var label = try d.textAt(t, size, d.options.wrap_w);
        if (label.lines.len > 1) label.wrapped = t;
        return label;
    }

    fn textAt(d: *Diagram, t: Text, size: f64, limit: f64) !Label {
        if (std.mem.findScalar(u8, t, '<') != null) return Label.styled(d.alloc, t, size, limit);
        return Label.make(d.alloc, try normalize(d.alloc, t), size, false, limit);
    }

    fn actor(d: *Diagram, raw: Text) !usize {
        const id = trim(raw);
        if (id.len == 0 or id.len > 1024 or std.mem.findAny(u8, id, "{}:") != null) return unsupported;
        if (d.ids.get(id)) |n| return n;
        const n = d.actors.items.len;
        if (n >= 512) return unsupported;
        try d.actors.append(d.alloc, .{ .id = id, .label = try d.text(id, .actor) });
        try d.ids.put(d.alloc, id, n);
        return n;
    }

    fn declare(d: *Diagram, s: Text, kind: Kind, box: usize, create: bool) !usize {
        const id = s[0 .. std.mem.findAny(u8, s, " \t@") orelse s.len];
        if (create and d.ids.contains(id)) return unsupported;
        const n = try d.actor(id);
        var r = trim(s[id.len..]);
        const c = &d.actors.items[n];
        c.kind = kind;
        if (starts(r, "@{")) {
            const end = std.mem.findScalar(u8, r, '}') orelse return unsupported;
            var it = std.mem.splitScalar(u8, r[2..end], ',');
            while (it.next()) |field| {
                const j = std.mem.findScalar(u8, field, ':') orelse return unsupported;
                const key = unquote(field[0..j]);
                const v = unquote(field[j + 1 ..]);
                if (eq(key, "type")) c.kind = std.meta.stringToEnum(Kind, v) orelse return unsupported else if (eq(key, "alias")) c.label = try d.text(v, .actor) else return unsupported;
            }
            r = trim(r[end + 1 ..]);
        }
        if (r.len > 0) {
            if (!eq(word(r), "as")) return unsupported;
            c.label = try d.text(r[2..], .actor);
        }
        if (box != none) {
            const b = &d.boxes.items[box];
            if (n != b.last) return unsupported;
            b.last += 1;
            c.box = box;
        }
        return n;
    }

    fn parse(d: *Diagram, source: Text) !void {
        if (source.len > 1024 * 1024) return unsupported;
        var it = std.mem.splitScalar(u8, source, '\n');
        var header = false;
        var front = false;
        var box: usize = none;
        var parent: usize = none;
        var create: usize = none;
        var destroy: usize = none;
        var current: f64 = 1;
        var step: f64 = 1;
        var show = false;
        while (it.next()) |raw| {
            var line = trim(raw);
            if (starts(line, "%%{wrap}%%")) {
                d.options.wrap = true;
                continue;
            }
            if (starts(line, "%%{")) return unsupported;
            if (!front) line = withoutComment(line);
            if (line.len == 0 or starts(line, "%%")) continue;
            if (!header and eq(line, "---")) {
                front = !front;
                continue;
            }
            if (front) {
                const j = std.mem.findScalar(u8, line, ':') orelse return unsupported;
                const key = trim(line[0..j]);
                const v = unquote(line[j + 1 ..]);
                if (eq(key, "title")) {
                    d.title = try Label.make(d.alloc, v, 16, true, inf);
                } else if (named(key, "config sequence")) {
                    if (v.len != 0) return unsupported;
                } else if (!named(key, "theme look")) try d.options.set(key, v);
                continue;
            }
            var parts = std.mem.splitScalar(u8, line, ';');
            var start: usize = 0;
            while (parts.next()) |part| {
                const end = @intFromPtr(part.ptr) - @intFromPtr(line.ptr) + part.len;
                if (end < line.len) {
                    if (std.mem.findScalarLast(u8, part, '#')) |j| {
                        if (part.len - j <= 16 and std.mem.findAny(u8, part[j..], " \t") == null) continue;
                    }
                }
                var s = trim(line[start..end]);
                start = end + 1;
                if (s.len == 0 or starts(s, "%%")) continue;
                if (!header) {
                    if (!eq(s, "sequenceDiagram")) return unsupported;
                    header = true;
                    continue;
                }
                if (std.mem.findScalar(u8, s, ':')) |colon| {
                    const field = trim(s[0..colon]);
                    if (eq(field, "accTitle") or eq(field, "accDescr")) {
                        const value = try normalize(d.alloc, trim(s[colon + 1 ..]));
                        if (eq(field, "accTitle")) d.acc_title = value else d.acc_desc = value;
                        continue;
                    }
                }
                const idx = d.events.items.len;
                if (idx >= 16384) return unsupported;
                var key = word(s);
                var rest = trim(s[key.len..]);
                const creating = eq(key, "create");
                if (creating) {
                    s = rest;
                    key = word(s);
                    rest = trim(s[key.len..]);
                    if (!named(key, "actor participant")) return unsupported;
                }
                var e: Event = .{ .tag = .skip };
                var action: u8 = 0;
                if (eq(key, "participant") or eq(key, "actor")) {
                    const n = try d.declare(rest, if (eq(key, "actor")) .actor else .participant, box, creating);
                    if (creating) create = n;
                    continue;
                }
                if (eq(key, "box")) {
                    if (box != none or parent != none or d.boxes.items.len >= 512) return unsupported;
                    box = d.boxes.items.len;
                    const color = colorPart(rest);
                    if (color.len > 128) return unsupported;
                    const name = trim(rest[color.len..]);
                    const n = d.actors.items.len;
                    try d.boxes.append(d.alloc, .{ .first = n, .last = n, .name = name, .label = try d.text(name, .box), .fill = if (eq(color, "transparent")) "" else color });
                    continue;
                }
                if (box != none) {
                    if (!eq(s, "end") or d.boxes.items[box].first == d.boxes.items[box].last) return unsupported;
                    box = none;
                    continue;
                }
                if (named(key, "link links")) continue;
                if (eq(key, "title") or eq(key, "title:")) {
                    d.title = try Label.make(d.alloc, try normalize(d.alloc, rest), 16, true, inf);
                    continue;
                }
                if (eq(key, "destroy")) {
                    destroy = d.ids.get(rest) orelse return unsupported;
                    continue;
                }
                if (eq(key, "autonumber")) {
                    show = !eq(rest, "off");
                    if (show and rest.len != 0) {
                        var nums = std.mem.tokenizeAny(u8, rest, " ,\t");
                        const first = std.fmt.parseFloat(f64, nums.next() orelse return unsupported) catch return unsupported;
                        if (first != 0) current = first;
                        if (nums.next()) |p| {
                            const inc = std.fmt.parseFloat(f64, p) catch return unsupported;
                            if (inc != 0) step = inc;
                        }
                        if (!(@abs(current) < 1e12 and @abs(step) < 1e12)) return unsupported;
                    }
                } else if (named(key, "activate deactivate")) {
                    e.tag = if (eq(key, "activate")) .start else .stop;
                    e.a = try d.actor(rest);
                } else if (named(key, "loop alt opt par par_over critical break rect")) {
                    e.tag = .frame;
                    e.parent = parent;
                    parent = idx;
                    e.kind = if (eq(key, "par_over")) "par" else try std.ascii.allocLowerString(d.alloc, key);
                    if (eq(key, "rect")) {
                        e.fill = colorPart(rest);
                        if (e.fill.len != rest.len or e.fill.len > 128) return unsupported;
                    } else {
                        e.tab = measure(e.kind, 12, 1) + 14;
                        e.label = try d.frameLabel(rest);
                        d.style.heading = true;
                    }
                } else if (named(key, "and else option")) {
                    if (parent == none) return unsupported;
                    const owner = d.events.items[parent].kind;
                    if (eq(key, "and") and !eq(owner, "par")) return unsupported;
                    if (eq(key, "else") and !eq(owner, "alt")) return unsupported;
                    if (eq(key, "option") and !eq(owner, "critical")) return unsupported;
                    e.tag = .divider;
                    e.label = try d.frameLabel(rest);
                    try d.events.items[parent].dividers.append(d.alloc, idx);
                } else if (eq(s, "end")) {
                    if (parent == none) return unsupported;
                    e.tag = .close;
                    e.parent = parent;
                    parent = d.events.items[parent].parent;
                } else {
                    const j = std.mem.findScalar(u8, s, ':') orelse {
                        if (std.mem.findScalar(u8, s, '>') != null) diag.syntax(s[s.len..], "Expecting 'TXT', got 'NEWLINE'");
                        return unsupported;
                    };
                    const head = trim(s[0..j]);
                    if (eq(key, "note")) {
                        if (head.len < 4) return unsupported;
                        e.tag = .note;
                        var p = trim(head[4..]);
                        const pos = word(p);
                        p = trim(p[pos.len..]);
                        if (eq(pos, "left") or eq(pos, "right")) {
                            if (!eq(word(p), "of")) return unsupported;
                            p = trim(p[2..]);
                            e.side = if (eq(pos, "left")) .left else .right;
                        } else if (!eq(pos, "over")) return unsupported;
                        var names = std.mem.splitScalar(u8, p, ',');
                        e.a = try d.actor(names.next() orelse return unsupported);
                        e.b = if (names.next()) |name| try d.actor(name) else e.a;
                        if (names.next() != null) return unsupported;
                    } else {
                        e.tag = .msg;
                        var left: Text = undefined;
                        var right: Text = undefined;
                        try splitArrow(head, &e.arrow, &left, &right);
                        if (right.len > 0 and (right[0] == '+' or right[0] == '-')) {
                            action = right[0];
                            right = trim(right[1..]);
                        }
                        e.a = try d.actor(left);
                        e.b = try d.actor(right);
                        if (create != none) {
                            if (create != e.b) return unsupported;
                            d.actors.items[create].create = idx;
                            create = none;
                        }
                        if (destroy != none) {
                            if (destroy != e.a and destroy != e.b) return unsupported;
                            d.actors.items[destroy].destroy = idx;
                            destroy = none;
                        }
                        if (show or d.options.number) {
                            e.number = try std.fmt.allocPrint(d.alloc, "{d}", .{current});
                            e.badge = @max(16, measure(e.number, 12, 0) + 8);
                        }
                        current = @floor((current + step) * 100 + 0.5) / 100;
                    }
                    e.label = try d.text(s[j + 1 ..], if (e.tag == .msg) .message else .note);
                }
                try d.events.append(d.alloc, e);
                if (action != 0) try d.events.append(d.alloc, .{ .tag = if (action == '+') .start else .stop, .a = if (action == '+') e.b else e.a });
                if (e.arrow.from_circle) try d.events.append(d.alloc, .{ .tag = .skip });
                if (e.arrow.to_circle) try d.events.append(d.alloc, .{ .tag = .skip });
            }
        }
        if (!header or front or box != none or parent != none or create != none or destroy != none) return unsupported;
    }
    // Compact in declaration order, retaining event indices for data-id and lifecycle links.
    fn hideUnused(d: *Diagram) !void {
        const actors = d.actors.items;
        const mapping = try d.alloc.alloc(usize, actors.len + 1);
        @memset(mapping, 0);
        for (d.events.items) |e| switch (e.tag) {
            .msg, .note => {
                mapping[e.a] = 1;
                mapping[e.b] = 1;
            },
            .start, .stop => mapping[e.a] = 1,
            else => {},
        };
        var count: usize = 0;
        for (actors, 0..) |c, i| {
            const keep = mapping[i] != 0;
            mapping[i] = count;
            if (keep) {
                actors[count] = c;
                count += 1;
            }
        }
        mapping[actors.len] = count;
        d.actors.items.len = count;
        for (d.events.items) |*e| switch (e.tag) {
            .msg, .note => {
                e.a = mapping[e.a];
                e.b = mapping[e.b];
            },
            .start, .stop => e.a = mapping[e.a],
            else => {},
        };
        var box_count: usize = 0;
        for (d.boxes.items) |box| {
            const l = mapping[box.first];
            const r = mapping[box.last];
            if (l == r) continue;
            const b = &d.boxes.items[box_count];
            b.* = box;
            b.first = l;
            b.last = r;
            for (d.actors.items[l..r]) |*c| c.box = box_count;
            box_count += 1;
        }
        d.boxes.items.len = box_count;
    }

    fn frameLabel(d: *Diagram, s: Text) !Label {
        if (s.len == 0) return .{};
        return Label.make(d.alloc, try std.fmt.allocPrint(d.alloc, "[{s}]", .{try normalize(d.alloc, s)}), 14, false, 240);
    }
};
fn need(needs: []f64, n: usize, l: usize, r: usize, width: f64) void {
    if (l >= n or r >= n) return;
    const p = &needs[l * n + r];
    p.* = @max(p.*, width);
}

fn place(cols: []Actor, gaps: []f64) void {
    for (cols, 0..) |*c, i| {
        if (i > 0) c.x = cols[i - 1].x + gaps[i - 1];
    }
}

fn columns(d: *Diagram) !f64 {
    const o = d.options;
    const cols = d.actors.items;
    const n = cols.len;
    const needs = try d.alloc.alloc(f64, n * n);
    @memset(needs, 0);
    const gaps = try d.alloc.alloc(f64, n);
    @memset(gaps, 0);
    var row: f64 = 0;
    for (cols, 0..) |*c, i| {
        if (c.kind.figure()) {
            c.w = @max(40, c.label.width + 8);
            c.h = if (c.label.h > 0) 38 + c.label.h else 34;
        } else {
            c.w = @max(o.min_w, c.label.width + 32);
            c.h = @max(o.min_h, c.label.h + 20);
            if (c.kind == .collections) {
                c.w += 5;
                c.h += 5;
            }
            if (c.kind == .queue) c.w += 12 else d.style.radius = true;
        }
        if (c.create == none) row = @max(row, c.h);
        if (i == 0) continue;
        const prev = cols[i - 1];
        gaps[i - 1] = prev.w / 2 + c.w / 2 + o.margin;
        if (prev.box != c.box) {
            if (c.box != none) gaps[i - 1] += o.box;
            if (prev.box != none) gaps[i - 1] += o.box;
        }
    }
    for (d.events.items, 0..) |e, i| {
        const a = e.a;
        const b = e.b;
        const lo = @min(a, b);
        const hi = @max(a, b);
        switch (e.tag) {
            .note => {
                d.style.radius = true;
                const w = e.label.width + 2 * o.note;
                switch (e.side) {
                    .left => need(needs, n, a -% 1, a, w + 30),
                    .right => need(needs, n, a, a + 1, w + 30),
                    .over => if (a == b) {
                        need(needs, n, a -% 1, a, w / 2 + 10);
                        need(needs, n, a, a + 1, w / 2 + 10);
                    } else need(needs, n, lo, hi, w - 32),
                }
            },
            .msg => {
                if (a == b) need(needs, n, a, a + 1, 62 + e.label.width + e.badge) else {
                    var w = e.label.width + 34 + e.badge;
                    if (cols[b].create == i) w += cols[b].w / 2;
                    if (e.arrow.from_circle or e.arrow.to_circle) w += 16;
                    need(needs, n, lo, hi, w);
                }
            },
            .frame => d.style.radius = true,
            else => {},
        }
    }
    // Apply shorter spans first so wider constraints share the remaining deficit.
    var span: usize = 1;
    while (span < n) : (span += 1) {
        for (0..n - span) |lo| {
            const hi = lo + span;
            const w = needs[lo * n + hi];
            if (w == 0) continue;
            var total: f64 = 0;
            for (gaps[lo..hi]) |g| total += g;
            if (total < w) {
                const share = (w - total) / float(span);
                for (gaps[lo..hi]) |*g| g.* += share;
            }
        }
    }
    place(cols, gaps);
    var title_h: f64 = 0;
    for (d.boxes.items) |*b| {
        d.style.radius = true;
        const l = cols[b.first];
        const r = cols[b.last - 1];
        b.grow = @max(0, (b.label.width - (r.x + r.w / 2 - (l.x - l.w / 2))) / 2);
        if (b.first > 0) gaps[b.first - 1] += b.grow;
        if (b.last < n) gaps[b.last - 1] += b.grow;
        title_h = @max(title_h, b.label.h);
    }
    place(cols, gaps);
    if (d.boxes.items.len > 0) row += o.box;
    if (title_h > 0) row += title_h + 4;
    for (cols) |*c| {
        d.bounds.add(c.x - c.w / 2, c.x + c.w / 2);
        c.top = row - c.h;
    }
    for (d.boxes.items) |*b| {
        const l = cols[b.first];
        const r = cols[b.last - 1];
        b.bounds.add(l.x - l.w / 2 - o.box - b.grow, r.x + r.w / 2 + o.box + b.grow);
        d.bounds.add(b.bounds.lo, b.bounds.hi);
    }
    return row + 6;
}

fn drawActor(w: *Writer, d: *Diagram, c: Actor, y: f64, footer: bool) !void {
    try w.print("<g class=\"pele-node pele-actor pele-actor-{s}{s}\"", .{ @tagName(c.kind), if (footer) " pele-actor-footer" else "" });
    try attr(w, "data-id", c.id);
    try w.writeByte('>');
    const x = c.x;
    const l = x - c.w / 2;
    var cx = x;
    var cy = y + c.h / 2;
    var fill: Text = "";
    if (c.kind.figure()) {
        cy = y + 38 + c.label.h / 2;
        if (c.box != none) fill = ink(d.boxes.items[c.box].fill);
    }
    switch (c.kind) {
        .actor => try coords(w, "<circle cx=\"#\" cy=\"#\" r=\"6\"" ++ shape ++ "/><path d=\"M#,#V#M#,#H#M#,#L#,#L#,#\"" ++ line_style ++ "/>", .{ x, y + 7, x, y + 13, y + 24, x - 10, y + 17, x + 10, x - 8, y + 34, x, y + 24, x + 8, y + 34 }),
        .boundary => try coords(w, "<path d=\"M#,#V#M#,#H#\"" ++ line_style ++ "/><circle cx=\"#\" cy=\"#\" r=\"11\"" ++ shape ++ "/>", .{ x - 19, y + 6, y + 28, x - 19, y + 17, x - 8, x + 3, y + 17 }),
        .control => try coords(w, "<circle cx=\"#\" cy=\"#\" r=\"11\"" ++ shape ++ "/><path d=\"M#,#L#,#L#,#\"" ++ line_style ++ "/>", .{ x, y + 21, x + 5, y + 5, x - 1, y + 10, x + 5, y + 15 }),
        .entity => try coords(w, "<circle cx=\"#\" cy=\"#\" r=\"11\"" ++ shape ++ "/><path d=\"M#,#H#\"" ++ line_style ++ "/>", .{ x, y + 15, x - 11, y + 30, x + 11 }),
        .database => try coords(w, "<path d=\"M#,#V#A14,5 0 0 0 #,#V#A14,5 0 0 0 #,#Z\"" ++ shape ++ "/><path d=\"M#,#A14,5 0 0 0 #,#\"" ++ line_style ++ "/>", .{ x - 14, y + 7, y + 27, x + 14, y + 27, y + 7, x - 14, y + 7, x - 14, y + 7, x + 14, y + 7 }),
        .participant => {
            try rect(w, l, y, c.w, c.h);
            try w.writeAll(shape ++ round ++ "/>");
        },
        .collections => {
            try rect(w, l + 5, y, c.w - 5, c.h - 5);
            try w.writeAll(shape ++ round ++ "/>");
            try rect(w, l, y + 5, c.w - 5, c.h - 5);
            try w.writeAll(shape ++ round ++ "/>");
            cx -= 2.5;
            cy += 2.5;
        },
        .queue => {
            const r = l + c.w - 6;
            const h = c.h / 2;
            try coords(w, "<path d=\"M#,#H#A6,# 0 0 1 #,#H#A6,# 0 0 1 #,#Z\"" ++ shape ++ "/><path d=\"M#,#A6,# 0 0 0 #,#\"" ++ line_style ++ "/>", .{ l + 6, y, r, h, r, y + c.h, l + 6, h, l + 6, y, r, y, h, r, y + c.h });
            cx -= 3;
        },
    }
    try c.label.draw(w, cx, cy, " class=\"pele-label\"", fill);
    try w.writeAll("</g>");
}

fn marker(w: *Writer, st: Arrow, x: f64, y: f64, dir: f64, up: f64, color: Text) !void {
    if (st.marker == .plain) return;
    try w.writeAll("<path class=\"pele-marker\" d=\"M");
    const bx = x - dir * 8;
    switch (st.marker) {
        .plain => unreachable,
        .arrow => try coords(w, "#,#L#,#L#,#Z\"", .{ x, y, bx, y + dir * 3.36, bx, y - dir * 3.36 }),
        .cross => {
            const cx = x - dir * 4;
            const a = dir * 3.5;
            try coords(w, "#,#L#,#M#,#L#,#\"", .{ cx - a, y - a, cx + a, y + a, cx - a, y + a, cx + a, y - a });
        },
        .open => try coords(w, "#,#L#,#L#,#\" stroke-linejoin=\"round\"", .{ bx, y - 4.5, x, y, bx, y + 4.5 }),
        .stick => try coords(w, "#,#L#,#\"", .{ x, y, bx, y + up * 5 }),
        .half => try coords(w, "#,#L#,#V#Z\"", .{ x, y, bx, y + up * 4.5, y }),
    }
    if (st.marker == .arrow or st.marker == .half) {
        try attr(w, "fill", color);
        try w.writeAll(" stroke=\"none\"");
    }
    try w.writeAll("/>");
}

fn circle(w: *Writer, x: f64, y: f64, color: Text) !void {
    try coords(w, "<circle class=\"pele-central\" cx=\"#\" cy=\"#\" r=\"4\"", .{ x, y });
    try attr(w, "fill", color);
    try w.writeAll(" stroke=\"none\"/>");
}

fn badge(w: *Writer, e: Event, x: f64, y: f64) !void {
    try w.writeAll("<g class=\"pele-sequence-number\">");
    try rect(w, x - e.badge / 2, y - 8, e.badge, 16);
    try coords(w, " rx=\"8\" fill=\"var(--_l)\" stroke=\"none\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\" font-size=\"12\" fill=\"var(--_bg)\" stroke=\"none\">", .{ x, y + 4.2 });
    try w.writeAll(e.number);
    try w.writeAll("</text></g>");
}
const Layer = enum { boxes, rects, lifelines, activations, frames, edges, destroys, labels, notes, nodes };

const Paint = struct {
    d: *Diagram,
    layers: [groups.len]Buffer,
    active_fill: ?Text = null,
    parent: usize = none,
    activations: std.ArrayList(Text) = .empty,
    rects: std.ArrayList(Text) = .empty,
    fn writer(p: *Paint, k: Layer) *Writer {
        return &p.layers[@backingInt(k)].writer;
    }

    fn under(p: *Paint, l: f64, r: f64) Text {
        if (p.active_fill) |v| return ink(v);
        for (p.d.boxes.items) |b| {
            if (l >= b.bounds.lo and r <= b.bounds.hi) return ink(b.fill);
        }
        return "";
    }

    fn extend(p: *Paint, l: f64, r: f64, pad: f64) void {
        p.d.bounds.add(l, r);
        if (p.parent != none) p.d.events.items[p.parent].bounds.add(l - pad, r + pad);
    }

    fn backed(p: *Paint, w: *Writer, label: Label, x: f64, y: f64, frame: bool) !void {
        if (label.width == 0) return;
        const l = x - label.width / 2;
        const r = l + label.width;
        var fill = p.under(l, r);
        for (p.d.actors.items) |c| {
            if (c.x > l and c.x < r) {
                try rect(w, l - 3, y - label.h / 2 + 2, label.width + 6, label.h - 4);
                try w.writeAll(" rx=\"3\" fill=\"var(--_bg)\" stroke=\"none\"/>");
                fill = "";
                break;
            }
        }
        if (!frame) return label.draw(w, x, y, "", fill);
        const attrs: Text = if (fill.len == 0)
            " class=\"pele-frame-label\" fill=\"var(--_m)\" stroke=\"none\""
        else if (eq(fill, dark_ink))
            " class=\"pele-frame-label\" fill=\"" ++ dark_ink ++ "\" stroke=\"none\""
        else
            " class=\"pele-frame-label\" fill=\"" ++ light_ink ++ "\" stroke=\"none\"";
        try label.draw(w, x, y, attrs, "");
    }

    fn message(p: *Paint, i: usize, e: Event, y: f64) !f64 {
        const d = p.d;
        const o = d.options;
        const a = &d.actors.items[e.a];
        const b = &d.actors.items[e.b];
        const label = e.label;
        const st = e.arrow;
        const bw = e.badge;
        const self = a == b;
        const creating = b.create == i;
        var starting: usize = 0;
        for (d.events.items[i + 1 ..]) |next| {
            if (next.tag == .start) {
                if (next.a == e.b) starting += 1;
            } else if (next.tag != .stop and next.tag != .skip) break;
        }
        const dir: f64 = if (self or a.x < b.x) 1 else -1;
        const up: f64 = if (st.bottom) 1 else -1;
        const cut: f64 = switch (st.marker) {
            .arrow => 7,
            .cross => 4,
            else => 0,
        };
        const at_start = st.both or st.reverse;
        var y0: f64 = undefined;
        var y1: f64 = undefined;
        var x0 = a.edge(dir > 0, 0);
        var x1 = b.edge(self or dir < 0, starting);
        var outer: f64 = 0;
        var fill: Text = undefined;
        var bottom: f64 = undefined;
        if (self) {
            p.extend(a.x, a.x + 46 + label.width + bw, 20);
            y0 = y + o.gap + @max(0, (label.h - 22) / 2);
            y1 = y0 + 22;
            bottom = @max(y1, (y0 + y1) / 2 + label.h / 2);
        } else {
            var l = @min(a.x, b.x);
            var r = @max(a.x, b.x);
            y0 = y + o.gap + @max(if (label.h > 0) label.h + 2 else @as(f64, 6), if (creating) b.h / 2 - o.gap + 6 else 0);
            y1 = y0;
            bottom = y0;
            if (creating) {
                b.top = y0 - b.h / 2;
                x1 = b.x - dir * (if (b.kind.figure()) @as(f64, 18) else b.w / 2 + 1);
                if (dir > 0) r += b.w / 2 else l -= b.w / 2;
                bottom = @max(bottom, y0 + b.h / 2 - 6);
            }
            p.extend(l, r, 20);
        }
        if (st.from_circle) x0 = a.x + dir * 4;
        if (st.to_circle) x1 = if (self) b.x + 4 else b.x - dir * 4;
        if (self) {
            outer = @max(x0, x1) + 28 + bw / 2;
            fill = p.under(a.x, outer);
            d.bounds.add(a.x, outer + 8 + label.width);
        } else fill = p.under(@min(a.x, b.x), @max(a.x, b.x));
        const color: Text = if (fill.len == 0) "var(--_l)" else fill;
        var badge_x: f64 = 0;
        if (bw > 0) {
            if (st.reverse) {
                badge_x = x1;
                if (!self and st.to_circle) badge_x -= dir * (bw / 2 + 2);
                x1 = if (self) badge_x + bw / 2 else badge_x - dir * bw / 2;
            } else {
                badge_x = x0;
                if (!self and st.from_circle) badge_x += dir * (bw / 2 + 2);
                x0 = badge_x + dir * bw / 2;
            }
        }
        const w = p.writer(.edges);
        try w.print("<g class=\"pele-edge pele-message\" data-id=\"i{d}\"", .{i});
        try attr(w, "stroke", fill);
        const from = x0 + if (at_start) dir * cut else 0;
        const to = x1 + if (st.reverse) 0 else if (self) cut else -dir * cut;
        try coords(w, "><path d=\"M#,#H", .{ from, y0 });
        if (self) {
            if (o.right_angles) try coords(w, "#V#H", .{ outer, y1 }) else try coords(w, "#A6,6 0 0 1 #,#V#A6,6 0 0 1 #,#H", .{ outer - 6, outer, y0 + 6, y1 - 6, outer - 6, y1 });
        }
        try coords(w, "#\"", .{to});
        if (st.dotted) try w.writeAll(dash);
        try w.writeAll("/>");
        if (at_start) try marker(w, st, x0, y0, -dir, up * dir, color);
        if (!st.reverse) try marker(w, st, x1, y1, if (self) -1 else dir, if (self) -up else up * dir, color);
        if (st.from_circle) try circle(w, a.x, y0, color);
        if (st.to_circle) try circle(w, b.x, y1, color);
        if (bw > 0) try badge(w, e, badge_x, if (st.reverse) y1 else y0);
        try w.writeAll("</g>");
        if (label.width > 0) {
            const labels = p.writer(.labels);
            try labels.print("<g class=\"pele-edge-label\" data-id=\"i{d}\">", .{i});
            if (self) try label.draw(labels, outer + 8 + label.width / 2, (y0 + y1) / 2, "", p.under(outer + 8, outer + 8 + label.width)) else {
                const l = @min(x0, x1);
                const r = @max(x0, x1);
                const cx = if (eq(o.alignment, "left")) l + 12 + label.width / 2 else if (eq(o.alignment, "right")) r - 12 - label.width / 2 else (l + r) / 2;
                d.bounds.add(cx - label.width / 2, cx + label.width / 2);
                try p.backed(labels, label, cx, y0 - 4 - label.h / 2, false);
            }
            try labels.writeAll("</g>");
        }
        for ([_]*Actor{ a, b }) |c| {
            if (c.destroy != i or c.end >= 0) continue;
            const cy = (if (self) bottom else y1) + 16;
            c.end = cy;
            bottom = @max(bottom, cy + 6);
            const x = c.x;
            const crosses = p.writer(.destroys);
            try crosses.writeAll("<path class=\"pele-destroy\"");
            try attr(crosses, "data-id", c.id);
            try coords(crosses, " d=\"M#,#L#,#M#,#L#,#\"/>", .{ x - 6, cy - 6, x + 6, cy + 6, x + 6, cy - 6, x - 6, cy + 6 });
        }
        return bottom;
    }

    fn note(p: *Paint, e: Event, i: usize, y: f64) !f64 {
        const a = p.d.actors.items[e.a];
        const b = p.d.actors.items[e.b];
        const pad = p.d.options.note;
        var width = e.label.width + 2 * pad;
        const h = e.label.h + 2 * @max(4, pad - 4);
        if (e.side == .over and e.a != e.b) width = @max(width, @abs(a.x - b.x) + 32);
        var x = switch (e.side) {
            .left => a.x - 10 - width,
            .right => a.x + 10,
            .over => (a.x + b.x - width) / 2,
        };
        p.extend(x, x + width, 20);
        if (e.side != .over) x += a.edge(e.side == .right, 0) - a.x;
        p.d.bounds.add(x, x + width);
        const top = y + 10;
        const w = p.writer(.notes);
        try w.print("<g class=\"pele-note\" data-id=\"i{d}\">", .{i});
        try rect(w, x, top, width, h);
        try w.writeAll(round ++ "/>");
        try e.label.draw(w, x + width / 2, top + h / 2, " class=\"pele-label\" stroke=\"none\" fill=\"var(--_fg)\"", "");
        try w.writeAll("</g>");
        return top + h;
    }

    fn stop(p: *Paint, c: *Actor, y: f64) !f64 {
        const start = c.active.pop() orelse return unsupported;
        const bottom = @max(y, start + 14);
        const x = c.x - 5 + float(c.active.items.len) * 4;
        p.d.bounds.add(x, x + 10);
        var buf = Buffer.init(p.d.alloc);
        const w = &buf.writer;
        try w.writeAll("<rect class=\"pele-activation\"");
        try attr(w, "data-id", c.id);
        try coords(w, " x=\"#\" y=\"#\" width=\"10\" height=\"#\" rx=\"2\"/>", .{ x, start, bottom - start });
        try p.activations.append(p.d.alloc, buf.written());
        return bottom;
    }

    fn finishFrame(p: *Paint, f: *Event, bottom: f64) !void {
        const cols = p.d.actors.items;
        const events = p.d.events.items;
        p.parent = f.parent;
        if (f.bounds.lo > f.bounds.hi) {
            if (cols.len == 0) f.bounds.add(0, 120) else f.bounds.add(cols[0].x - 20, cols[cols.len - 1].x + 20);
        }
        const x = f.bounds.lo;
        const top = f.top;
        const h = bottom - top;
        if (eq(f.kind, "rect")) {
            var buf = Buffer.init(p.d.alloc);
            try coords(&buf.writer, "<rect class=\"pele-rect\" x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ x, top, f.bounds.hi - x, h });
            try colored(&buf.writer, f.fill);
            try p.rects.append(p.d.alloc, buf.written());
        } else {
            f.bounds.hi = @max(f.bounds.hi, x + 24 + f.tab + f.label.width);
            for (f.dividers.items) |idx| f.bounds.hi = @max(f.bounds.hi, x + 16 + events[idx].label.width);
            const w = p.writer(.frames);
            try w.print("<g class=\"pele-frame pele-frame-{s}\">", .{f.kind});
            try rect(w, x, top, f.bounds.hi - x, h);
            try w.writeAll(" fill=\"none\"" ++ round ++ "/>");
            for (f.dividers.items) |idx| {
                const part = events[idx];
                try coords(w, "<path d=\"M#,#H#\"" ++ dash ++ "/>", .{ x, part.top, f.bounds.hi });
                try p.backed(w, part.label, x + 8 + part.label.width / 2, part.top + 2 + part.label.h / 2, true);
            }
            try rect(w, x, top, f.tab, 20);
            try coords(w, " fill=\"var(--_s)\"" ++ round ++ "/><text class=\"pele-frame-kind\" x=\"#\" y=\"#\" text-anchor=\"middle\" font-size=\"12\" font-weight=\"var(--_hw)\" fill=\"var(--_m)\" stroke=\"none\">", .{ x + f.tab / 2, top + 10 + 12 * 0.35 });
            try w.writeAll(f.kind);
            try w.writeAll("</text>");
            try p.backed(w, f.label, x + f.tab + 8 + f.label.width / 2, top + @max(20, f.label.h) / 2, true);
            try w.writeAll("</g>");
        }
        p.extend(x, f.bounds.hi, 10);
    }

    fn draw(p: *Paint) !f64 {
        const d = p.d;
        const cols = d.actors.items;
        var y = try columns(d);
        var fills: std.ArrayList(?Text) = .empty;
        for (d.events.items, 0..) |*e, i| {
            if (e.label.wrapped.len != 0 and e.a != e.b and (e.tag == .msg or e.side == .over)) {
                const span = @abs(cols[e.a].x - cols[e.b].x);
                const room = if (e.tag == .msg) span - 34 else span + 32 - 2 * d.options.note;
                if (room > d.options.wrap_w) e.label = try d.textAt(e.label.wrapped, 14, room);
            }
            switch (e.tag) {
                .skip => {},
                .start => try cols[e.a].active.append(d.alloc, y),
                .stop => y = try p.stop(&cols[e.a], y),
                .msg => y = try p.message(i, e.*, y),
                .note => y = try p.note(e.*, i, y),
                .frame => {
                    p.parent = i;
                    try fills.append(d.alloc, p.active_fill);
                    if (eq(e.kind, "rect")) {
                        p.active_fill = e.fill;
                        y += 8;
                        e.top = y;
                    } else {
                        e.top = y + 12;
                        y = e.top + @max(20, e.label.h + 2);
                    }
                },
                .divider => {
                    e.top = y + 12;
                    y = e.top + e.label.h;
                },
                .close => {
                    p.active_fill = fills.pop().?;
                    y += 12;
                    try p.finishFrame(&d.events.items[e.parent], y);
                },
            }
        }
        y += 20;
        var foot: f64 = 0;
        const actors = p.writer(.nodes);
        for (cols) |*c| {
            while (c.active.items.len != 0) {
                _ = try p.stop(c, y);
            }
            if (d.options.mirror and c.end < 0) {
                foot = @max(foot, c.h);
                try drawActor(actors, d, c.*, y, true);
            }
        }
        while (p.rects.pop()) |s| try p.writer(.rects).writeAll(s);
        while (p.activations.pop()) |s| try p.writer(.activations).writeAll(s);
        for (cols) |c| {
            try drawActor(actors, d, c, c.top, false);
            const end = if (c.end >= 0) c.end else y;
            if (end > c.top + c.h) {
                const w = p.writer(.lifelines);
                try w.writeAll("<path class=\"pele-lifeline\"");
                try attr(w, "data-id", c.id);
                try coords(w, " d=\"M#,#V#\"/>", .{ c.x, c.top + c.h, end });
            }
        }
        var bottom = y + foot;
        if (d.boxes.items.len != 0) bottom += d.options.box;
        for (d.boxes.items) |b| {
            const w = p.writer(.boxes);
            try w.writeAll("<g class=\"pele-cluster pele-box\"");
            try attr(w, "data-id", b.name);
            try w.writeByte('>');
            try rect(w, b.bounds.lo, 0, b.bounds.hi - b.bounds.lo, bottom);
            try w.writeAll(" fill=\"var(--_a)\" stroke=\"var(--_b)\"");
            try colored(w, b.fill);
            const color = ink(b.fill);
            try b.label.draw(w, (b.bounds.lo + b.bounds.hi) / 2, d.options.box / 2 + 2 + b.label.h / 2, " class=\"pele-cluster-label\"", if (color.len > 0) color else "var(--_m)");
            try w.writeAll("</g>");
        }
        return bottom;
    }
};
fn colored(w: *Writer, color: Text) !void {
    if (color.len == 0) {
        try w.writeAll(" fill-opacity=\"0.5\"" ++ round ++ "/>");
    } else {
        try w.writeAll(" style=\"rx:var(--_r);fill:");
        try svg.escape(w, color);
        try w.writeAll(";\"/>");
    }
}
const groups = [_]Text{
    "boxes\" font-size=\"14",
    "rects\" fill=\"var(--_a)",
    "lifelines\" fill=\"none\" stroke=\"var(--_b)",
    "activations\" fill=\"var(--_s)\" stroke=\"var(--_b)",
    "frames\" font-size=\"14\" stroke=\"var(--_b)",
    "edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round",
    "destroys\" fill=\"none\" stroke=\"var(--_l)\" stroke-width=\"1.5\" stroke-linecap=\"round",
    "edge-labels\" font-size=\"14",
    "notes\" font-size=\"14\" fill=\"var(--_a)\" stroke=\"var(--_b)",
    "nodes",
};
pub fn render(temp: Alloc, source: Text, out: *Writer) !@import("root.zig").Metadata {
    var d: Diagram = .{ .alloc = temp };
    try d.parse(source);
    if (d.options.hide_unused) try d.hideUnused();
    var p: Paint = .{ .d = &d, .layers = undefined };
    for (&p.layers) |*layer| layer.* = Buffer.init(temp);
    const bottom = try p.draw();
    for (&p.layers) |*layer| {
        if (std.mem.find(u8, layer.written(), "var(--_w)") != null) d.style.bold = true;
    }
    if (d.bounds.lo > d.bounds.hi) d.bounds.add(0, @max(d.title.width, 40));
    const cx = (d.bounds.lo + d.bounds.hi) / 2;
    var title_h: f64 = 0;
    if (d.title.width > 0) {
        d.style.title = true;
        d.bounds.add(cx - d.title.width / 2, cx + d.title.width / 2);
        title_h = d.title.h + 12;
    }
    const width = @ceil(d.bounds.hi - d.bounds.lo + 16);
    const height = @ceil(bottom + title_h + 16);
    if (d.acc_title.len == 0 and d.acc_desc.len == 0) {
        try svg.begin(out, "sequence", width, height, d.style);
    } else {
        var root = Buffer.init(temp);
        try svg.begin(&root.writer, "sequence", width, height, d.style);
        const opening = root.written();
        try out.writeAll(opening[0 .. opening.len - 1]);
        if (d.acc_title.len > 0) try attr(out, "aria-labelledby", "pele-title");
        if (d.acc_desc.len > 0) try attr(out, "aria-describedby", "pele-desc");
        try out.writeByte('>');
        if (d.acc_title.len > 0) {
            try out.writeAll("<title id=\"pele-title\">");
            try svg.escape(out, d.acc_title);
            try out.writeAll("</title>");
        }
        if (d.acc_desc.len > 0) {
            try out.writeAll("<desc id=\"pele-desc\">");
            try svg.escape(out, d.acc_desc);
            try out.writeAll("</desc>");
        }
    }
    try coords(out, "<g transform=\"translate(#,#)\">", .{ 8 - d.bounds.lo, 8 + title_h });
    if (d.style.title) try d.title.draw(out, cx, -title_h + d.title.h / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"", "");
    for (&p.layers, groups) |*layer, group| {
        const contents = layer.written();
        if (contents.len == 0) continue;
        try out.print("<g class=\"pele-{s}\">", .{group});
        try out.writeAll(contents);
        try out.writeAll("</g>");
    }
    try out.writeAll("</g></svg>");
    return .{ .type = "sequence", .mermaidType = "sequence", .width = width, .height = height };
}

// Named character references understood by Pele.
const entities = std.StaticStringMap(u21).initComptime(.{
    .{ "amp", 38 },
    .{ "lt", 60 },
    .{ "gt", 62 },
    .{ "quot", 34 },
    .{ "apos", 39 },
    .{ "nbsp", 160 },
    .{ "shy", 173 },
    .{ "iexcl", 161 },
    .{ "cent", 162 },
    .{ "pound", 163 },
    .{ "curren", 164 },
    .{ "yen", 165 },
    .{ "sect", 167 },
    .{ "copy", 169 },
    .{ "laquo", 171 },
    .{ "not", 172 },
    .{ "reg", 174 },
    .{ "deg", 176 },
    .{ "plusmn", 177 },
    .{ "sup2", 178 },
    .{ "sup3", 179 },
    .{ "micro", 181 },
    .{ "para", 182 },
    .{ "middot", 183 },
    .{ "sup1", 185 },
    .{ "raquo", 187 },
    .{ "frac14", 188 },
    .{ "frac12", 189 },
    .{ "frac34", 190 },
    .{ "iquest", 191 },
    .{ "times", 215 },
    .{ "divide", 247 },
    .{ "ndash", 8211 },
    .{ "mdash", 8212 },
    .{ "lsquo", 8216 },
    .{ "rsquo", 8217 },
    .{ "sbquo", 8218 },
    .{ "ldquo", 8220 },
    .{ "rdquo", 8221 },
    .{ "bdquo", 8222 },
    .{ "dagger", 8224 },
    .{ "Dagger", 8225 },
    .{ "bull", 8226 },
    .{ "hellip", 8230 },
    .{ "permil", 8240 },
    .{ "prime", 8242 },
    .{ "Prime", 8243 },
    .{ "lsaquo", 8249 },
    .{ "rsaquo", 8250 },
    .{ "euro", 8364 },
    .{ "trade", 8482 },
    .{ "larr", 8592 },
    .{ "uarr", 8593 },
    .{ "rarr", 8594 },
    .{ "darr", 8595 },
    .{ "harr", 8596 },
    .{ "lArr", 8656 },
    .{ "uArr", 8657 },
    .{ "rArr", 8658 },
    .{ "dArr", 8659 },
    .{ "hArr", 8660 },
    .{ "forall", 8704 },
    .{ "part", 8706 },
    .{ "exist", 8707 },
    .{ "empty", 8709 },
    .{ "nabla", 8711 },
    .{ "isin", 8712 },
    .{ "notin", 8713 },
    .{ "ni", 8715 },
    .{ "prod", 8719 },
    .{ "sum", 8721 },
    .{ "minus", 8722 },
    .{ "radic", 8730 },
    .{ "infin", 8734 },
    .{ "and", 8743 },
    .{ "or", 8744 },
    .{ "cap", 8745 },
    .{ "cup", 8746 },
    .{ "int", 8747 },
    .{ "there4", 8756 },
    .{ "sim", 8764 },
    .{ "cong", 8773 },
    .{ "asymp", 8776 },
    .{ "ne", 8800 },
    .{ "equiv", 8801 },
    .{ "le", 8804 },
    .{ "ge", 8805 },
    .{ "sub", 8834 },
    .{ "sup", 8835 },
    .{ "sube", 8838 },
    .{ "supe", 8839 },
    .{ "oplus", 8853 },
    .{ "otimes", 8855 },
    .{ "perp", 8869 },
    .{ "sdot", 8901 },
    .{ "loz", 9674 },
    .{ "spades", 9824 },
    .{ "clubs", 9827 },
    .{ "hearts", 9829 },
    .{ "diams", 9830 },
    .{ "check", 10003 },
    .{ "cross", 10007 },
    .{ "AMP", 38 },
    .{ "LT", 60 },
    .{ "GT", 62 },
    .{ "QUOT", 34 },
    .{ "lsqb", 91 },
    .{ "rsqb", 93 },
    .{ "lcub", 123 },
    .{ "rcub", 125 },
    .{ "verbar", 124 },
    .{ "VerticalLine", 124 },
    .{ "midast", 42 },
    .{ "DiacriticalGrave", 96 },
    .{ "Hat", 94 },
    .{ "UnderBar", 95 },
    .{ "equals", 61 },
    .{ "colon", 58 },
    .{ "semi", 59 },
    .{ "num", 35 },
    .{ "percnt", 37 },
    .{ "lpar", 40 },
    .{ "rpar", 41 },
    .{ "lbrack", 91 },
    .{ "rbrack", 93 },
    .{ "lbrace", 123 },
    .{ "rbrace", 125 },
    .{ "vert", 124 },
    .{ "sol", 47 },
    .{ "bsol", 92 },
    .{ "quest", 63 },
    .{ "excl", 33 },
    .{ "ast", 42 },
    .{ "plus", 43 },
    .{ "comma", 44 },
    .{ "period", 46 },
    .{ "dollar", 36 },
    .{ "commat", 64 },
    .{ "grave", 96 },
    .{ "hat", 94 },
    .{ "lowbar", 95 },
    .{ "tilde", 126 },
    .{ "Alpha", 913 },
    .{ "Beta", 914 },
    .{ "Gamma", 915 },
    .{ "Delta", 916 },
    .{ "Epsilon", 917 },
    .{ "Zeta", 918 },
    .{ "Eta", 919 },
    .{ "Theta", 920 },
    .{ "Iota", 921 },
    .{ "Kappa", 922 },
    .{ "Lambda", 923 },
    .{ "Mu", 924 },
    .{ "Nu", 925 },
    .{ "Xi", 926 },
    .{ "Omicron", 927 },
    .{ "Pi", 928 },
    .{ "Rho", 929 },
    .{ "Sigma", 931 },
    .{ "Tau", 932 },
    .{ "Upsilon", 933 },
    .{ "Phi", 934 },
    .{ "Chi", 935 },
    .{ "Psi", 936 },
    .{ "Omega", 937 },
    .{ "alpha", 945 },
    .{ "beta", 946 },
    .{ "gamma", 947 },
    .{ "delta", 948 },
    .{ "epsilon", 949 },
    .{ "zeta", 950 },
    .{ "eta", 951 },
    .{ "theta", 952 },
    .{ "iota", 953 },
    .{ "kappa", 954 },
    .{ "lambda", 955 },
    .{ "mu", 956 },
    .{ "nu", 957 },
    .{ "xi", 958 },
    .{ "omicron", 959 },
    .{ "pi", 960 },
    .{ "rho", 961 },
    .{ "sigmaf", 962 },
    .{ "sigma", 963 },
    .{ "tau", 964 },
    .{ "upsilon", 965 },
    .{ "phi", 966 },
    .{ "chi", 967 },
    .{ "psi", 968 },
    .{ "omega", 969 },
});

test "sequence activation changes endpoints and preserves signal order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = Buffer.init(a);
    const info = try render(a, "sequenceDiagram\nA->>+B: hi\nB-->>-A: bye", &out.writer);
    try std.testing.expectEqualStrings("sequence", info.type);
    try std.testing.expectEqualStrings("sequence", info.mermaidType);
    try std.testing.expectEqual(184, info.width);
    try std.testing.expectEqual(204, info.height);
    const bytes = out.written();
    try std.testing.expect(std.mem.find(u8, bytes, "<rect class=\"pele-activation\" data-id=\"B\" x=\"99\" y=\"87\" width=\"10\" height=\"37\" rx=\"2\"/>") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"i2\"><path d=\"M99,124H7\" stroke-dasharray=\"4 4\"/>") != null);
}

test "sequence escaped inline styles, nested frames and actor lifecycle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = Buffer.init(a);
    _ = try render(a,
        \\sequenceDiagram
        \\actor User
        \\autonumber
        \\alt allowed
        \\create participant Job
        \\User->>Job: <b>Start</b> & #lt;run#gt;
        \\loop poll
        \\Job->>Job: retry
        \\end
        \\destroy Job
        \\Job--xUser: gone
        \\else denied
        \\Note left of User: denied
        \\end
    , &out.writer);
    const bytes = out.written();
    const inner = std.mem.find(u8, bytes, "pele-frame-loop") orelse return error.MissingFrame;
    const outer = std.mem.find(u8, bytes, "pele-frame-alt") orelse return error.MissingFrame;
    try std.testing.expect(inner < outer);
    try std.testing.expect(std.mem.find(u8, bytes, "font-weight=\"var(--_w)\">Start</tspan><tspan> &amp; &lt;run&gt;") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "pele-destroy\" data-id=\"Job\"") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "pele-actor-footer\" data-id=\"Job\"") == null);
    try std.testing.expectEqual(3, std.mem.count(u8, bytes, "pele-sequence-number"));
}

test "sequence rejects malformed and excessive source and reports writer exhaustion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var sink: [4]u8 = undefined;
    var w = Writer.fixed(&sink);
    for ([_]Text{ "end", "loop unclosed", "A->>: no recipient", "participant A@{", "create actor A\nB->>C: wrong target", "deactivate A", "rect url(invalid)\nend", "A->>B: #55296;" }) |body| {
        const source = try std.fmt.allocPrint(a, "sequenceDiagram\n{s}", .{body});
        try std.testing.expectError(error.UnsupportedSyntax, render(a, source, &w));
    }
    var oversized = Buffer.init(a);
    try oversized.writer.writeAll("sequenceDiagram\n");
    for (0..513) |i| try oversized.writer.print("participant p{d}\n", .{i});
    try std.testing.expectError(error.UnsupportedSyntax, render(a, oversized.written(), &w));
    try std.testing.expectError(error.WriteFailed, render(a, "sequenceDiagram\nA->>B: hello", &w));
}

test "sequence frontmatter hides unused participants while keeping box and message indices" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = Buffer.init(a);
    _ = try render(a,
        \\---
        \\config:
        \\  sequence:
        \\    hideUnusedParticipants: true
        \\    mirrorActors: false
        \\---
        \\sequenceDiagram
        \\box blue Team
        \\participant Idle
        \\actor Reader
        \\end
        \\participant Spare
        \\Reader->>Server: GET # comment
    , &out.writer);
    const bytes = out.written();
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"Team\"") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"Idle\"") == null);
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"Spare\"") == null);
    try std.testing.expect(std.mem.find(u8, bytes, "pele-actor-footer") == null);
    try std.testing.expect(std.mem.find(u8, bytes, ">GET</text>") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"i0\"") != null);
}

test "sequence adaptive message wrapping respects explicit overrides" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out = Buffer.init(a);
    const source = "sequenceDiagram\nA->>B: ";
    const label = "one two three four five";
    const original = try render(a, source ++ label, &out.writer);
    const scope = metrics.useMeasurer(.{ .label_wrap = 65, .width = struct {
        fn width(_: ?*anyopaque, _: Text, _: f64, _: u8) f64 {
            return -1;
        }
    }.width });
    defer scope.restore();
    const wrapped = try render(a, source ++ label, &out.writer);
    try std.testing.expect(wrapped.width < original.width);
    try std.testing.expect(wrapped.height > original.height);
    for ([_]Text{
        source ++ "nowrap:" ++ label,
        source ++ "wrap:" ++ label,
        "---\nconfig:\n  sequence:\n    wrap: false\n---\n" ++ source ++ label,
    }) |input| {
        const result = try render(a, input, &out.writer);
        try std.testing.expectEqual(original.width, result.width);
        try std.testing.expectEqual(original.height, result.height);
    }
}
