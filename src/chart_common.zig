const std = @import("std");
const svg = @import("svg.zig");
const W = std.Io.Writer;
pub const Text = []const u8;
pub const width = @import("metrics.zig").width;
pub fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}
pub fn trim(a: Text) Text {
    return std.mem.trim(u8, a, " \r\t\n");
}
pub fn f(i: usize) f64 {
    return @floatFromInt(i);
}
pub fn take(s: *Text, word: Text) bool {
    if (!std.mem.startsWith(u8, s.*, word)) return false;
    s.* = trim(s.*[word.len..]);
    return true;
}
pub fn quoted(a: std.mem.Allocator, s: *Text) !Text {
    const t = s.*;
    if (t.len == 0 or (t[0] != '"' and t[0] != '\'')) return error.UnsupportedSyntax;
    var i: usize = 1;
    var start: usize = 1;
    var buf: std.ArrayList(u8) = .empty;
    while (i < t.len) : (i += 1) {
        if (t[i] == t[0]) {
            s.* = trim(t[i + 1 ..]);
            if (start == 1) return t[1..i];
            try buf.appendSlice(a, t[start..i]);
            return buf.items;
        }
        if (t[i] == '\\') {
            try buf.appendSlice(a, t[start..i]);
            i += 1;
            if (i == t.len) return error.UnsupportedSyntax;
            try buf.append(a, switch (t[i]) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'b' => 8,
                'f' => 12,
                'v' => 11,
                '0' => 0,
                else => t[i],
            });
            start = i + 1;
        }
    }
    return error.UnsupportedSyntax;
}
pub fn number(s: Text) !f64 {
    if (s.len == 0 or s.len > 320 or s[0] == '.' or s[s.len - 1] == '.' or std.mem.startsWith(u8, s, "-.")) return error.UnsupportedSyntax;
    for (s, 0..) |ch, i| if (!std.ascii.isDigit(ch) and ch != '.' and !(i == 0 and ch == '-')) return error.UnsupportedSyntax;
    const v = std.fmt.parseFloat(f64, s) catch return error.UnsupportedSyntax;
    if (!std.math.isFinite(v)) return error.UnsupportedSyntax;
    return v;
}
fn single(a: std.mem.Allocator, raw: Text) !Text {
    const s = trim(raw[0 .. std.mem.find(u8, raw, "%%") orelse raw.len]);
    var words = std.mem.tokenizeAny(u8, s, " \t");
    var result: std.ArrayList(u8) = .empty;
    while (words.next()) |part| {
        if (result.items.len > 0) try result.append(a, ' ');
        try result.appendSlice(a, part);
    }
    return decode(a, result.items);
}
fn entity(name: Text, numeric: bool) ?u21 {
    if (numeric) {
        const cp = std.fmt.parseInt(u21, name, 10) catch return null;
        if (cp == 0 or cp > 0x10ffff or (cp >= 0xd800 and cp <= 0xdfff)) return null;
        return cp;
    }
    for ([_]Text{ "amp", "lt", "gt", "quot", "apos", "nbsp", "copy", "reg", "ndash", "mdash", "hellip" }, [_]u21{ '&', '<', '>', '"', 39, 160, 169, 174, 8211, 8212, 8230 }) |key, cp| if (eq(key, name)) return cp;
    return null;
}
pub fn decode(a: std.mem.Allocator, s: Text) !Text {
    if (std.mem.findAny(u8, s, "&#") == null) return s;
    var result: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const marker = s[i];
        i += 1;
        if (marker != '&' and marker != '#') {
            try result.append(a, marker);
            continue;
        }
        var end = i;
        var numeric = marker == '#';
        while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '_')) : (end += 1) {
            numeric = numeric and std.ascii.isDigit(s[end]);
        }
        if (end == i or end == s.len or s[end] != ';') {
            try result.append(a, marker);
            continue;
        }
        // Mermaid expands #name; before decoding entities, even after an ampersand.
        if (entity(s[i..end], numeric)) |cp| {
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch return error.UnsupportedSyntax;
            try result.appendSlice(a, buf[0..n]);
        } else {
            try result.append(a, '&');
            if (numeric) try result.append(a, '#');
            try result.appendSlice(a, s[i .. end + 1]);
        }
        i = end + 1;
    }
    return result.items;
}
pub const Input = struct {
    allocator: std.mem.Allocator,
    body: Text,
    pending: Text = "",
    title: Text = "",
    acc: Text = "",
    desc: Text = "",
    options: std.StringHashMapUnmanaged(Text) = .empty,
    colors: [8]Text = @splat(""),
    pub fn init(a: std.mem.Allocator, source: Text, kind: Text) !Input {
        if (source.len > 1024 * 1024) return error.UnsupportedSyntax;
        var in = Input{ .body = source, .allocator = a };
        if (std.mem.startsWith(u8, source, "---")) {
            _ = in.line();
            var section: Text = "";
            var parent: Text = "";
            while (true) {
                const raw = in.line() orelse return error.UnsupportedSyntax;
                const l = trim(raw);
                if (eq(l, "---")) break;
                if (l.len == 0 or l[0] == '#') continue;
                const sep = std.mem.findScalar(u8, l, ':') orelse return error.UnsupportedSyntax;
                const key = trim(l[0..sep]);
                var val = trim(l[sep + 1 ..]);
                if (val.len >= 2 and (val[0] == '"' or val[0] == '\'') and val[val.len - 1] == val[0]) val = val[1 .. val.len - 1];
                if (raw[0] != ' ') {
                    section = "";
                    parent = key;
                    if (eq(key, "title")) in.title = val;
                    continue;
                }
                if (!eq(parent, "config")) continue;
                if (val.len == 0) {
                    section = key;
                    continue;
                }
                if (eq(section, kind)) try in.options.put(a, key, val);
                if (!eq(kind, "packet") and eq(section, "themeVariables")) {
                    const prefix: Text = if (eq(kind, "pie")) "pie" else "cScale";
                    var tail = key;
                    if (!take(&tail, prefix)) continue;
                    const idx = std.fmt.parseInt(usize, tail, 10) catch continue;
                    const base: usize = if (eq(kind, "pie")) 1 else 0;
                    if (idx < base or idx >= base + 8) continue;
                    if ((val.len != 4 and val.len != 7) or val[0] != '#') return error.UnsupportedSyntax;
                    for (val[1..]) |c| if (!std.ascii.isHex(c)) return error.UnsupportedSyntax;
                    in.colors[idx - base] = val;
                }
            }
        }
        const header = try in.next() orelse return error.UnsupportedSyntax;
        var rest = header;
        if (!take(&rest, kind)) return error.UnsupportedSyntax;
        if (eq(kind, "radar") and !take(&rest, "-beta")) return error.UnsupportedSyntax;
        if (eq(kind, "packet") or eq(kind, "block") or eq(kind, "architecture")) _ = take(&rest, "-beta");
        if (eq(kind, "radar")) _ = take(&rest, ":");
        in.pending = rest;
        return in;
    }
    pub fn line(in: *Input) ?Text {
        if (in.pending.len > 0) {
            const t = in.pending;
            in.pending = "";
            return t;
        }
        if (in.body.len == 0) return null;
        const s = in.body;
        const end = std.mem.findScalar(u8, s, '\n') orelse s.len;
        in.body = s[@min(s.len, end + 1)..];
        return s[0..end];
    }
    pub fn next(in: *Input) !?Text {
        const a = in.allocator;
        while (in.line()) |raw| {
            var s = trim(raw);
            if (s.len == 0 or std.mem.startsWith(u8, s, "%%")) continue;
            if (std.mem.startsWith(u8, s, "title") and (s.len == 5 or std.ascii.isWhitespace(s[5]))) {
                const title = try single(a, s[5..]);
                if (title.len > 0) in.title = title;
                continue;
            }
            if (take(&s, "accTitle")) {
                if (!take(&s, ":")) return error.UnsupportedSyntax;
                in.acc = try single(a, s);
                continue;
            }
            if (take(&s, "accDescr")) {
                if (take(&s, ":")) {
                    in.desc = try single(a, s);
                    continue;
                }
                if (!take(&s, "{")) return error.UnsupportedSyntax;
                var desc: std.ArrayList(u8) = .empty;
                while (true) {
                    const end = std.mem.findScalar(u8, s, '}');
                    const lineText = try single(a, s[0 .. end orelse s.len]);
                    if (lineText.len > 0) {
                        if (desc.items.len > 0) try desc.append(a, '\n');
                        try desc.appendSlice(a, lineText);
                    }
                    if (end) |idx| {
                        if (trim(s[idx + 1 ..]).len > 0) return error.UnsupportedSyntax;
                        break;
                    }
                    s = in.line() orelse return error.UnsupportedSyntax;
                }
                in.desc = desc.items;
                continue;
            }
            return s;
        }
        return null;
    }
    pub fn option(in: *const Input, key: Text, default: Text) Text {
        return in.options.get(key) orelse default;
    }
    pub fn num(in: *const Input, key: Text, default: f64, min: f64, max: f64) f64 {
        const v = number(in.option(key, "")) catch return default;
        return if (v < min) default else @min(max, v);
    }
    pub fn begin(in: *const Input, out: *W, kind: Text, w: f64, h: f64, radius: bool) !@import("root.zig").Metadata {
        var buf: [1200]u8 = undefined;
        var head = W.fixed(&buf);
        try svg.begin(&head, kind, w, h, .{ .radius = radius, .title = in.title.len > 0 });
        const root = head.buffered();
        const pos = std.mem.find(u8, root, "\" fill=").?;
        try out.writeAll(root[0..pos]);
        for (in.colors, 1..) |color, i| if (color.len > 0) try out.print(";--pele-series-{d}:{s}", .{ i, color });
        try out.writeAll(root[pos .. root.len - 1]);
        if (in.acc.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
        if (in.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
        try out.writeByte('>');
        if (in.acc.len > 0) {
            try out.writeAll("<title id=\"pele-title\">");
            try svg.escape(out, in.acc);
            try out.writeAll("</title>");
        }
        if (in.desc.len > 0) {
            try out.writeAll("<desc id=\"pele-desc\">");
            try svg.escape(out, in.desc);
            try out.writeAll("</desc>");
        }
        return .{ .width = w, .height = h, .type = kind, .mermaidType = kind };
    }
    pub fn drawTitle(in: *const Input, out: *W, x: f64, y: f64) !void {
        if (in.title.len == 0) return;
        try svg.coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"#\">", .{ x, y + 5.6 });
        try svg.escape(out, in.title);
        try out.writeAll("</tspan></text>");
    }
};
pub fn series(out: *W, i: usize) !void {
    const colors = [_]Text{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    try out.print("var(--pele-series-{d},{s})", .{ i % 8 + 1, colors[i % 8] });
}
pub fn label(out: *W, text: Text, x: f64, y: f64) !void {
    if (text.len == 0) return;
    try svg.coords(out, "<text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + 4.9 });
    try svg.escape(out, text);
    try out.writeAll("</text>");
}
pub fn legend(out: *W, id: Text, text: Text, i: usize, x: f64, y: f64, radar: bool, text_width: f64) !void {
    try out.writeAll("<g class=\"pele-legend-item\" data-id=\"");
    try svg.escape(out, id);
    try svg.coords(out, "\"><rect x=\"#\" y=\"#\" width=\"12\" height=\"12\" rx=\"2\" fill=\"", .{ x, y - 6 });
    try series(out, i);
    if (radar) {
        try out.writeAll("\" fill-opacity=\"0.4\" stroke=\"");
        try series(out, i);
    }
    try out.writeAll("\"/>");
    try label(out, text, x + 20 + text_width / 2, y);
    try out.writeAll("</g>");
}

test "Mermaid codes expand before HTML entities and remain single-pass" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const actual = try decode(arena.allocator(), "#65; &amp;lt; &#x41; #128640;");
    try std.testing.expectEqualStrings("A &lt; &&x41; 🚀", actual);
}
