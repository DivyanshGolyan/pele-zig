const std = @import("std");
const svg = @import("svg.zig");
const width = @import("metrics.zig").width;
const Plain = @import("modeling_label.zig");
const Label = @This();
const Str = []const u8;
const Alloc = std.mem.Allocator;
const Writer = std.Io.Writer;

plain: Plain = .{},
text: Str = "",
styles: Str = "",
shared: u8 = 0,
bold: bool = false,
w: f64 = 0,
h: f64 = 0,

fn tagStyle(tag: Str) ?u8 {
    const tags = [_]Str{ "b strong", "i em cite dfn var", "code kbd samp tt", "sub", "sup", "u ins", "a abbr address article aside audio bdi bdo big blockquote body button caption center col colgroup data dd del details dialog div dl dt embed fieldset figcaption figure font footer form h1 h2 h3 h4 h5 h6 head header hr html iframe img input label legend li link main map mark meta meter nav noscript object ol optgroup option output p picture pre progress q rp rt ruby s script section select small source span strike style summary table tbody td template textarea tfoot th thead time title tr track ul video wbr" };
    for (tags, 0..) |names, i| {
        var it = std.mem.tokenizeScalar(u8, names, ' ');
        while (it.next()) |name| if (std.ascii.eqlIgnoreCase(name, tag)) return if (i == 6) 0 else @as(u8, 1) << @intCast(i);
    }
    return null;
}
fn entity(name: Str) ?u21 {
    if (name.len > 0 and std.ascii.isDigit(name[0])) {
        const value = std.fmt.parseInt(u21, name, 10) catch return null;
        return if (value > 0 and value <= 0x10ffff and (value < 0xd800 or value > 0xdfff)) value else null;
    }
    for ([_]Str{ "amp", "lt", "gt", "quot", "apos", "nbsp", "copy", "reg", "hellip", "ndash", "mdash", "rarr", "larr" }, [_]u21{ '&', '<', '>', '"', '\'', 160, 169, 174, 8230, 8211, 8212, 8594, 8592 }) |key, v| if (std.mem.eql(u8, key, name)) return v;
    return null;
}
fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
pub fn init(a: Alloc, raw: Str, size: f64, limit: f64) !Label {
    if (std.mem.findAny(u8, raw, "<*_&#\\\n") == null) {
        const plain = try Plain.init(a, raw, size, limit, 0);
        return .{ .plain = plain, .w = plain.w, .h = plain.h };
    }
    const buf = try a.alloc(u8, raw.len);
    const styles = try a.alloc(u8, raw.len);
    var n: usize = 0;
    var html: u8 = 0;
    var marks: u8 = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const ch = raw[i];
        const rem = raw[i..];
        if (ch == '<') {
            if (std.mem.findScalar(u8, rem[0..@min(512, rem.len)], '>')) |end| {
                const closing = rem[1] == '/';
                const start: usize = if (closing) 2 else 1;
                var parts = std.mem.tokenizeAny(u8, rem[start..end], " \t/");
                const tag = parts.next() orelse "";
                if (std.ascii.eqlIgnoreCase(tag, "br")) {
                    buf[n] = '\n';
                    styles[n] = 0;
                    n += 1;
                    marks = 0;
                    i += end + 1;
                    continue;
                }
                if (tagStyle(tag)) |bit| {
                    html = if (closing) html & ~bit else html | bit;
                    i += end + 1;
                    continue;
                }
            }
        } else if (ch == '*' or ch == '_') {
            const double = rem.len > 1 and rem[1] == ch;
            const len: usize = if (double) 2 else 1;
            const bit: u8 = if (double) 1 else 2;
            const prev = if (i > 0) raw[i - 1] else ' ';
            const next = if (rem.len > len) rem[len] else ' ';
            const paired = if (marks & bit != 0) !std.ascii.isWhitespace(prev) else !std.ascii.isWhitespace(next) and std.mem.find(u8, rem[len..], rem[0..len]) != null;
            if (paired and !(ch == '_' and word(prev) and word(next))) {
                marks ^= bit;
                i += len;
                continue;
            }
        } else if (ch == '&' or ch == '#') {
            if (std.mem.findScalar(u8, rem[0..@min(20, rem.len)], ';')) |end| {
                const name = rem[1..end];
                var valid = name.len > 0;
                for (name) |c| valid = valid and word(c);
                if (valid and (ch == '#' or !std.ascii.isDigit(name[0]))) {
                    if (entity(name)) |cp| {
                        const len = std.unicode.utf8Encode(cp, buf[n..]) catch return error.UnsupportedSyntax;
                        @memset(styles[n .. n + len], html | marks);
                        n += len;
                        i += end + 1;
                        continue;
                    }
                    if (ch == '#') {
                        buf[n] = '&';
                        styles[n] = html | marks;
                        n += 1;
                        i += 1;
                        continue;
                    }
                }
            }
        }
        if (ch == '\\' and rem.len > 1 and std.ascii.toLower(rem[1]) == 'n') {
            buf[n] = '\n';
            styles[n] = 0;
            n += 1;
            i += 2;
            marks = 0;
            continue;
        }
        buf[n] = ch;
        styles[n] = html | marks;
        n += 1;
        i += 1;
    }
    var write: usize = 0;
    var lineStart: usize = 0;
    for (0..n) |j| {
        if (buf[j] == '\n') {
            while (write > lineStart and std.ascii.isWhitespace(buf[write - 1])) write -= 1;
            lineStart = write + 1;
        } else if (write == lineStart and std.ascii.isWhitespace(buf[j])) continue;
        buf[write] = buf[j];
        styles[write] = styles[j];
        write += 1;
    }
    n = write;
    const text = buf[0..n];
    var shared: u8 = 7;
    var any: u8 = 0;
    for (styles[0..n], text) |style, ch| {
        if (ch == '\n') continue;
        shared &= style;
        any |= style;
    }
    const plain = if (n == 0) Plain{ .lines = &.{""}, .size = size, .h = @round(size * 1.5) } else try Plain.init(a, text, size, limit, if (any == shared) shared else 0);
    var result = Label{ .plain = plain, .text = text, .styles = styles[0..n], .shared = if (any == 0) 0 else shared, .bold = any & 1 != 0, .h = plain.h, .w = plain.w };
    if (any == 0 or any == shared) return result;
    result.w = 0;
    for (plain.lines) |line| {
        var at: usize = 0;
        var total: f64 = 0;
        while (at < line.len) {
            const span = result.run(line, at);
            total += width(line[at..span.end], size, span.style);
            at = span.end;
        }
        result.w = @max(result.w, total);
    }
    return result;
}
const Span = struct { end: usize, style: u8 };
fn run(l: Label, line: Str, at: usize) Span {
    const offset = @intFromPtr(line.ptr) - @intFromPtr(l.text.ptr);
    const style = l.styles[offset + at];
    var end = at + 1;
    while (end < line.len and l.styles[offset + end] == style) end += 1;
    return .{ .end = end, .style = style };
}
fn attrs(out: *Writer, style: u8) !void {
    if (style & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
    if (style & 2 != 0) try out.writeAll(" font-style=\"italic\"");
    if (style & 4 != 0) try out.writeAll(" font-family=\"var(--_fm)\"");
    if (style & 32 != 0) try out.writeAll(" text-decoration=\"underline\"");
    if (style & 8 != 0) try out.writeAll(" baseline-shift=\"sub\" font-size=\"smaller\"") else if (style & 16 != 0) try out.writeAll(" baseline-shift=\"super\" font-size=\"smaller\"");
}
pub fn draw(l: Label, out: *Writer, x: f64, y: f64, extra: Str) !void {
    if (l.plain.lines.len == 0) return;
    if (l.styles.len == 0 and l.plain.lines[0].len > 0) return l.plain.draw(out, x, y, extra);
    if (l.plain.lines.len == 1 and l.styles.len > 0 and std.mem.allEqual(u8, l.styles, 0)) return l.plain.draw(out, x, y, extra);
    try out.writeAll("<text");
    try out.writeAll(extra);
    try attrs(out, l.shared);
    try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
    const step = l.h / Plain.f(l.plain.lines.len);
    var cy = y - l.h / 2 + step / 2 + l.plain.size * 0.35;
    for (l.plain.lines) |line| {
        if (line.len == 0) try svg.coords(out, "<tspan x=\"#\" y=\"#\"> </tspan>", .{ x, cy });
        var at: usize = 0;
        while (at < line.len) {
            const span = l.run(line, at);
            try out.writeAll("<tspan");
            if (at == 0) try svg.coords(out, " x=\"#\" y=\"#\"", .{ x, cy });
            try attrs(out, span.style & ~l.shared);
            try out.writeByte('>');
            try svg.escape(out, line[at..span.end]);
            try out.writeAll("</tspan>");
            at = span.end;
        }
        cy += step;
    }
    try out.writeAll("</text>");
}
